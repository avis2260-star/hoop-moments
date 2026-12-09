import Foundation

// MARK: - Colour heuristic

/// Dependency-free fallback: an orange, round blob is reported as "ball".
/// Good enough for plumbing and synthetic replays; NOT a substitute for a trained model on real
/// courts (wooden floors and jerseys can be orange).
public final class ColorBallDetector: ObjectDetector {
    public let confidenceThreshold: Double
    public let labels: Set<String>?
    private let lower: (h: Int, s: Int, v: Int)
    private let upper: (h: Int, s: Int, v: Int)
    private let minArea: Double
    private let maxAreaRatio: Double
    private let minAspect: Double
    private let fillRange: ClosedRange<Double>

    public init(
        hsvLower: (Int, Int, Int) = (5, 120, 90),
        hsvUpper: (Int, Int, Int) = (25, 255, 255),
        minRadius: Double = 3,
        maxAreaRatio: Double = 0.25,
        minAspect: Double = 0.6,
        fillRange: ClosedRange<Double> = 0.55...0.9,   // a disc fills pi/4 ~ 0.785 of its bounding box
        confidenceThreshold: Double = 0,
        labels: Set<String>? = nil
    ) {
        lower = hsvLower
        upper = hsvUpper
        minArea = Double.pi * minRadius * minRadius
        self.maxAreaRatio = maxAreaRatio
        self.minAspect = minAspect
        self.fillRange = fillRange
        self.confidenceThreshold = confidenceThreshold
        self.labels = labels
    }

    public func detectRaw(in image: ImageFrame) throws -> [Detection] {
        guard image.format == .bgra8 else { return [] }  // colour needed
        let w = image.width, h = image.height
        var mask = [UInt8](repeating: 0, count: w * h)
        image.pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) {
                let o = i * 4
                let (hh, s, v) = ImageOps.hsv(b: p[o], g: p[o + 1], r: p[o + 2])
                if hh >= lower.h, hh <= upper.h, s >= lower.s, s <= upper.s, v >= lower.v, v <= upper.v {
                    mask[i] = 1
                }
            }
        }
        mask = ImageOps.morph(ImageOps.morph(mask, width: w, height: h, erode: true), width: w, height: h, erode: false)

        let maxArea = maxAreaRatio * Double(w * h)
        let quarterPi = Double.pi / 4
        return ImageOps.connectedComponents(mask, width: w, height: h).compactMap { c in
            let area = Double(c.area)
            guard area >= minArea, area <= maxArea else { return nil }
            let bw = Double(c.maxX - c.minX + 1), bh = Double(c.maxY - c.minY + 1)
            let aspect = min(bw, bh) / max(bw, bh)
            let fill = area / (bw * bh)
            guard aspect >= minAspect, fillRange.contains(fill) else { return nil }
            let fillScore = max(0, 1 - abs(fill - quarterPi) / quarterPi)
            let confidence = min(1, max(0, 0.5 * aspect + 0.5 * fillScore))
            return Detection(
                label: "ball",
                boundingBox: BoundingBox(x: Double(c.minX), y: Double(c.minY), width: bw, height: bh),
                confidence: confidence
            )
        }
    }
}

// MARK: - YOLO output decoding (shared by the CoreML backend; pure Swift so it is unit-testable)

/// Mapping between an original image and a square, letterboxed model input
/// (what Vision's `.scaleFit` crop-and-scale option produces).
public struct LetterboxTransform: Equatable, Sendable {
    public let scale: Double
    public let padX: Double
    public let padY: Double

    public static let identity = LetterboxTransform(scale: 1, padX: 0, padY: 0)

    public init(scale: Double, padX: Double, padY: Double) {
        self.scale = scale
        self.padX = padX
        self.padY = padY
    }

    public init(sourceWidth: Int, sourceHeight: Int, targetSize: Int) {
        let s = min(Double(targetSize) / Double(sourceWidth), Double(targetSize) / Double(sourceHeight))
        let newW = max(1, Int((Double(sourceWidth) * s).rounded()))
        let newH = max(1, Int((Double(sourceHeight) * s).rounded()))
        self.init(scale: s, padX: Double((targetSize - newW) / 2), padY: Double((targetSize - newH) / 2))
    }

    /// Model-space corners -> original-image box.
    public func toSource(x1: Double, y1: Double, x2: Double, y2: Double) -> BoundingBox {
        .fromCorners(x1: (x1 - padX) / scale, y1: (y1 - padY) / scale, x2: (x2 - padX) / scale, y2: (y2 - padY) / scale)
    }
}

public enum YOLOOutputError: Error, Equatable {
    case unexpectedShape([Int])
    case widthMismatch(width: Int, classes: Int)
    case valueCountMismatch(expected: Int, actual: Int)
}

public enum YOLOOutputParser {
    /// Decode a raw YOLO tensor. Supports YOLOv8/v11 `(1, 4+nc, N)` and YOLOv5 `(1, N, 5+nc)`
    /// (objectness * class score). Boxes are returned in original-image pixels.
    public static func parse(
        values: [Float],
        shape: [Int],
        classNames: [String],
        confidenceThreshold: Double = 0.25,
        nmsThreshold: Double = 0.45,
        transform: LetterboxTransform = .identity,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil
    ) throws -> [Detection] {
        var dims = shape
        while dims.count > 2, dims.first == 1 { dims.removeFirst() }
        guard dims.count == 2 else { throw YOLOOutputError.unexpectedShape(shape) }
        guard values.count == dims[0] * dims[1] else {
            throw YOLOOutputError.valueCountMismatch(expected: dims[0] * dims[1], actual: values.count)
        }
        let nc = classNames.count
        let widths = [4 + nc, 5 + nc]
        let transposed = !widths.contains(dims[1]) && widths.contains(dims[0])
        let n = transposed ? dims[1] : dims[0]
        let cols = transposed ? dims[0] : dims[1]
        guard widths.contains(cols) else { throw YOLOOutputError.widthMismatch(width: cols, classes: nc) }
        let hasObjectness = cols == 5 + nc
        let firstClass = hasObjectness ? 5 : 4

        @inline(__always) func value(_ row: Int, _ col: Int) -> Double {
            Double(transposed ? values[col * n + row] : values[row * cols + col])
        }

        struct Candidate { let cls: Int; let score: Double; let x1, y1, x2, y2: Double }
        var candidates: [Candidate] = []
        for i in 0..<n {
            var best = 0, bestScore = -Double.infinity
            for k in 0..<nc {
                let s = value(i, firstClass + k)
                if s > bestScore { bestScore = s; best = k }
            }
            if hasObjectness { bestScore *= value(i, 4) }
            guard bestScore >= confidenceThreshold else { continue }
            let cx = value(i, 0), cy = value(i, 1), w = value(i, 2), h = value(i, 3)
            candidates.append(Candidate(cls: best, score: bestScore, x1: cx - w / 2, y1: cy - h / 2, x2: cx + w / 2, y2: cy + h / 2))
        }

        var detections: [Detection] = []
        for cls in Set(candidates.map(\.cls)).sorted() {
            let group = candidates.filter { $0.cls == cls }
            let boxes = group.map { BoundingBox.fromCorners(x1: $0.x1, y1: $0.y1, x2: $0.x2, y2: $0.y2) }
            for k in nonMaxSuppression(boxes: boxes, scores: group.map(\.score), iouThreshold: nmsThreshold) {
                let c = group[k]
                var box = transform.toSource(x1: c.x1, y1: c.y1, x2: c.x2, y2: c.y2)
                if let imageWidth, let imageHeight { box = box.clipped(width: Double(imageWidth), height: Double(imageHeight)) }
                if box.area > 0 { detections.append(Detection(label: classNames[cls], boundingBox: box, confidence: c.score)) }
            }
        }
        return detections.sorted { $0.confidence > $1.confidence }
    }

    /// Greedy NMS; returns kept indices, highest score first.
    public static func nonMaxSuppression(boxes: [BoundingBox], scores: [Double], iouThreshold: Double) -> [Int] {
        var order = scores.indices.sorted { scores[$0] > scores[$1] }
        var keep: [Int] = []
        while let i = order.first {
            keep.append(i)
            order = order.dropFirst().filter { boxes[i].iou(with: boxes[$0]) <= iouThreshold }
        }
        return keep
    }
}

// MARK: - Facade used by TriggerEngine

public enum HoopBallDetectorError: Error, Equatable, CustomStringConvertible {
    case modelNotFound(String)
    case modelLoaderUnavailable

    public var description: String {
        switch self {
        case let .modelNotFound(path): return "model not found: \(path)"
        case .modelLoaderUnavailable:
            return "backend 'coreml' needs a model loader (use TriggerApple's HoopBallDetector.makeForDevice)"
        }
    }
}

/// Ball/hoop detector: a model backend (CoreML via TriggerApple) when available, else the colour heuristic.
public final class HoopBallDetector: ObjectDetector {
    public enum Backend: String, Sendable { case model, color }

    /// Builds a model-backed detector for a model URL (supplied by TriggerApple on Apple platforms).
    public typealias ModelLoader = (URL, ModelConfig) throws -> ObjectDetector

    public let confidenceThreshold: Double
    public let labels: Set<String>?
    public let backend: Backend
    private let implementation: ObjectDetector

    public init(modelDetector: ObjectDetector? = nil, confidenceThreshold: Double = 0, labels: Set<String>? = nil) {
        implementation = modelDetector ?? ColorBallDetector()
        backend = modelDetector == nil ? .color : .model
        self.confidenceThreshold = confidenceThreshold
        self.labels = labels
    }

    /// Resolve `config.model` -> backend.  `modelBaseURL` is where `model.path` is resolved
    /// (app bundle resources on device, project root in tools/tests).
    public static func make(config: TriggerConfig, modelBaseURL: URL? = nil, modelLoader: ModelLoader? = nil) throws -> HoopBallDetector {
        let url = config.model.resolvedURL(relativeTo: modelBaseURL)
        let exists = FileManager.default.fileExists(atPath: url.path)
        let threshold = config.detection.confidenceThreshold
        switch config.model.backend {
        case .color:
            return HoopBallDetector(confidenceThreshold: threshold)
        case .auto:
            guard let modelLoader, exists else { return HoopBallDetector(confidenceThreshold: threshold) }
            return HoopBallDetector(modelDetector: try modelLoader(url, config.model), confidenceThreshold: threshold)
        case .coreml:
            guard let modelLoader else { throw HoopBallDetectorError.modelLoaderUnavailable }
            guard exists else { throw HoopBallDetectorError.modelNotFound(url.path) }
            return HoopBallDetector(modelDetector: try modelLoader(url, config.model), confidenceThreshold: threshold)
        }
    }

    public func detectRaw(in image: ImageFrame) throws -> [Detection] {
        try implementation.detect(in: image)
    }
}
