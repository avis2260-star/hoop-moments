import Foundation
import Trigger

/// A downscaled frame handed to analysis, plus optional higher-resolution crops of the ROIs.
public struct AnalysisFrame {
    public let image: ImageFrame
    public let timestamp: TimeInterval
    /// Full camera resolution the analysis frame was scaled from.
    public let sourceWidth: Int
    public let sourceHeight: Int
    /// ROI name -> crop of the expanded ROI at higher resolution than `image` (for detectors that need detail).
    public let regions: [String: ImageFrame]

    public init(image: ImageFrame, timestamp: TimeInterval, sourceWidth: Int, sourceHeight: Int, regions: [String: ImageFrame] = [:]) {
        self.image = image
        self.timestamp = timestamp
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.regions = regions
    }
}

/// Anything that decides "this frame is a moment worth keeping". Called on the analysis queue.
public protocol MomentSource: AnyObject {
    func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate?
}

/// Stage-1 `TriggerEngine` as a `MomentSource`.
///
/// Note: the engine applies its own cooldown when it fires; `CaptureManager` additionally guards
/// against duplicates (capture in progress, cooldown since the last *accepted* capture).
public final class TriggerMomentSource: MomentSource {
    public let engine: TriggerEngine
    public private(set) var lastDecision: TriggerDecision?

    public init(engine: TriggerEngine) {
        self.engine = engine
    }

    public func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
        let decision = try engine.process(frame.image, timestamp: frame.timestamp)
        lastDecision = decision
        guard decision.shouldCapture, let reason = decision.reason else { return nil }

        let w = Double(frame.image.width), h = Double(frame.image.height)
        let labels = Set(engine.config.detection.triggerLabels)
        let best = decision.detections.filter { labels.contains($0.label) }.max { $0.confidence < $1.confidence }
        var region: BoundingBox?
        if let best {
            let b = best.boundingBox
            region = BoundingBox(x: b.x / w, y: b.y / h, width: b.width / w, height: b.height / h)
        } else if let name = decision.roiName, let roi = engine.config.roi(named: name) {
            region = BoundingBox(x: roi.x, y: roi.y, width: roi.width, height: roi.height)
        }
        let score = best?.confidence ?? decision.motion.strongestROI.ratio
        return MomentCandidate(timestamp: decision.timestamp, reason: reason.rawValue, score: score,
                               roiName: decision.roiName, region: region)
    }
}
