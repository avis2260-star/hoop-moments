import Foundation

/// Fraction of moving pixels in the whole frame and in each ROI.
public struct MotionResult: Equatable, Sendable, Encodable {
    public let globalRatio: Double
    public let roiRatios: [String: Double]
    /// False for the very first frame (nothing to compare against yet).
    public let warmedUp: Bool
    /// ROI names in configuration order (dictionary order is not stable).
    public let roiOrder: [String]

    public init(globalRatio: Double, roiRatios: [String: Double], warmedUp: Bool, roiOrder: [String]) {
        self.globalRatio = globalRatio
        self.roiRatios = roiRatios
        self.warmedUp = warmedUp
        self.roiOrder = roiOrder
    }

    /// Most active ROI (ties resolved by configuration order).
    public var strongestROI: (name: String?, ratio: Double) {
        var best: (String?, Double) = (nil, 0)
        for name in roiOrder {
            let r = roiRatios[name] ?? 0
            if best.0 == nil || r > best.1 { best = (name, r) }
        }
        return best
    }

    /// ROI names whose ratio is >= threshold, most active first.
    public func rois(above threshold: Double) -> [String] {
        roiOrder
            .filter { (roiRatios[$0] ?? 0) >= threshold }
            .enumerated()
            .sorted { lhs, rhs in
                let (a, b) = (roiRatios[lhs.element] ?? 0, roiRatios[rhs.element] ?? 0)
                return a != b ? a > b : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private enum CodingKeys: String, CodingKey { case globalRatio, roiRatios, warmedUp }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(globalRatio, forKey: .globalRatio)
        try c.encode(roiRatios, forKey: .roiRatios)
        try c.encode(warmedUp, forKey: .warmedUp)
    }
}

/// Grey-level difference between consecutive downscaled frames, smoothed and thresholded.
/// Not thread-safe: call `update` from a single serial queue (e.g. the capture delegate queue).
public final class MotionDetector {
    public let processingWidth: Int
    public let processingHeight: Int
    private let blurKernel: Int
    private let threshold: Int
    private let roiNames: [String]
    private let roiRects: [PixelRect]
    private var previous: [UInt8]?
    /// 0/1 mask of the last update at processing resolution (debug / visualisation).
    public private(set) var lastMask: [UInt8]?

    public init(rois: [ROI], width: Int = 320, height: Int = 180, blurKernel: Int = 5, pixelDiffThreshold: Int = 25) {
        precondition(!rois.isEmpty, "MotionDetector needs at least one ROI")
        precondition(width > 0 && height > 0, "processing size must be positive")
        processingWidth = width
        processingHeight = height
        self.blurKernel = blurKernel
        threshold = pixelDiffThreshold
        roiNames = rois.map(\.name)
        roiRects = rois.map { roi in
            let r = roi.box(frameWidth: width, frameHeight: height).integerBounds
            let x1 = max(0, min(r.x1, width - 1)), y1 = max(0, min(r.y1, height - 1))
            return PixelRect(x1: x1, y1: y1, x2: max(x1 + 1, min(r.x2, width)), y2: max(y1 + 1, min(r.y2, height)))
        }
    }

    public convenience init(config: TriggerConfig) {
        self.init(
            rois: config.rois,
            width: config.processing.motionWidth,
            height: config.processing.motionHeight,
            blurKernel: config.motion.blurKernel,
            pixelDiffThreshold: config.motion.pixelDiffThreshold
        )
    }

    public func reset() {
        previous = nil
        lastMask = nil
    }

    /// Grey, downscaled and blurred frame — pure function of the input, so callers that run several
    /// detectors with the same processing settings (e.g. the replay validator) can compute it once.
    public func prepare(_ frame: ImageFrame) -> [UInt8] {
        let small = frame.lumaResized(width: processingWidth, height: processingHeight)
        return ImageOps.gaussianBlur(small, width: processingWidth, height: processingHeight, kernelSize: blurKernel)
    }

    public func update(_ frame: ImageFrame) -> MotionResult {
        update(prepared: prepare(frame))
    }

    public func update(prepared small: [UInt8]) -> MotionResult {
        precondition(small.count == processingWidth * processingHeight, "prepared frame has the wrong size")
        defer { previous = small }
        guard let prev = previous else {
            return MotionResult(
                globalRatio: 0, roiRatios: Dictionary(uniqueKeysWithValues: roiNames.map { ($0, 0.0) }),
                warmedUp: false, roiOrder: roiNames
            )
        }
        let mask = ImageOps.diffMask(small, prev, threshold: threshold)
        lastMask = mask
        var total = 0
        for v in mask { total += Int(v) }

        var ratios: [String: Double] = [:]
        for (name, rect) in zip(roiNames, roiRects) {
            var count = 0
            for y in rect.y1..<rect.y2 {
                let row = y * processingWidth
                for x in rect.x1..<rect.x2 { count += Int(mask[row + x]) }
            }
            ratios[name] = Double(count) / Double(rect.width * rect.height)
        }
        return MotionResult(
            globalRatio: Double(total) / Double(mask.count), roiRatios: ratios, warmedUp: true, roiOrder: roiNames
        )
    }
}
