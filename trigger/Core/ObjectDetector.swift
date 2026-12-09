import Foundation

public struct Detection: Equatable, Codable, Sendable {
    public let label: String
    public let boundingBox: BoundingBox
    public let confidence: Double

    public init(label: String, boundingBox: BoundingBox, confidence: Double) {
        self.label = label
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

/// Uniform detector interface — no camera SDK and no UI types.
///
/// Backends implement only `detectRaw(in:)` (detections in the coordinates of the image they get).
/// Callers use `detect(in:roi:maxSide:)`, which crops to the ROI, downscales to `maxSide`,
/// maps boxes back to full-frame pixels and applies `confidenceThreshold` / `labels`.
public protocol ObjectDetector: AnyObject {
    var confidenceThreshold: Double { get }
    /// Allowed labels; nil = all.
    var labels: Set<String>? { get }
    func detectRaw(in image: ImageFrame) throws -> [Detection]
}

extension ObjectDetector {
    public func detect(in frame: ImageFrame, roi: BoundingBox? = nil, maxSide: Int? = nil) throws -> [Detection] {
        var crop = frame
        var offsetX = 0.0, offsetY = 0.0
        if let roi {
            let rect = roi.clipped(width: Double(frame.width), height: Double(frame.height)).integerBounds
            guard let c = frame.cropped(to: rect) else { return [] }
            crop = c
            offsetX = Double(rect.clamped(width: frame.width, height: frame.height).x1)
            offsetY = Double(rect.clamped(width: frame.width, height: frame.height).y1)
        }

        var scale = 1.0
        if let maxSide, max(crop.width, crop.height) > maxSide {
            scale = Double(maxSide) / Double(max(crop.width, crop.height))
            crop = crop.resized(
                width: max(1, Int((Double(crop.width) * scale).rounded())),
                height: max(1, Int((Double(crop.height) * scale).rounded()))
            )
        }

        let fw = Double(frame.width), fh = Double(frame.height)
        return try detectRaw(in: crop)
            .compactMap { det -> Detection? in
                guard det.confidence >= confidenceThreshold else { return nil }
                if let labels, !labels.contains(det.label) { return nil }
                let box = det.boundingBox.scaled(by: 1 / scale).translated(dx: offsetX, dy: offsetY).clipped(width: fw, height: fh)
                guard box.area > 0 else { return nil }
                return Detection(label: det.label, boundingBox: box, confidence: det.confidence)
            }
            .sorted { $0.confidence > $1.confidence }
    }
}

/// Wraps a closure `(ImageFrame) throws -> [Detection]`. Used by the tests and for quick plug-ins.
public final class CallbackDetector: ObjectDetector {
    public let confidenceThreshold: Double
    public let labels: Set<String>?
    private let body: (ImageFrame) throws -> [Detection]
    public private(set) var calls = 0
    public private(set) var lastImageSize: (width: Int, height: Int)?

    public init(confidenceThreshold: Double = 0, labels: Set<String>? = nil, _ body: @escaping (ImageFrame) throws -> [Detection]) {
        self.confidenceThreshold = confidenceThreshold
        self.labels = labels
        self.body = body
    }

    public func detectRaw(in image: ImageFrame) throws -> [Detection] {
        calls += 1
        lastImageSize = (image.width, image.height)
        return try body(image)
    }
}
