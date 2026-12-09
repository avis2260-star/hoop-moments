import Dispatch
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

/// Receives per-stage processing times and counters from the analysis (telemetry listens here).
public protocol TimingSink: AnyObject {
    func record(_ stage: String, milliseconds: Double)
    func count(_ counter: String, by amount: Int)
    /// One frame went through analysis.
    func frameAnalysed()
    /// Analysis slots skipped because the previous frame was still being analysed.
    func frameDropped(_ n: Int)
}

/// A moment source that reports its stage timings.
public protocol TimingReporting: AnyObject {
    var timing: TimingSink? { get set }
}

/// A moment source whose object-detector cadence the load policy can change at runtime.
public protocol DetectorCadenceAdjustable: AnyObject {
    /// Thread-safe; takes effect on the next analysed frame.
    func setDetectorEveryNFrames(_ n: Int?)
}

/// Wall-clock milliseconds of `body`.
@inline(__always)
public func measureMilliseconds<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try body()
    return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
}

/// Anything that decides "this frame is a moment worth keeping". Called on the analysis queue.
public protocol MomentSource: AnyObject {
    func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate?
}

/// Stage-1 `TriggerEngine` as a `MomentSource`.
///
/// Note: the engine applies its own cooldown when it fires; `CaptureManager` additionally guards
/// against duplicates (capture in progress, cooldown since the last *accepted* capture).
public final class TriggerMomentSource: MomentSource, TimingReporting, DetectorCadenceAdjustable {
    public let engine: TriggerEngine
    public private(set) var lastDecision: TriggerDecision?
    public weak var timing: TimingSink?
    private let cadenceLock = NSLock()
    private var pendingCadence: Int?? = .none

    public func setDetectorEveryNFrames(_ n: Int?) {
        cadenceLock.lock(); pendingCadence = .some(n); cadenceLock.unlock()
    }

    public init(engine: TriggerEngine) {
        self.engine = engine
    }

    public func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
        cadenceLock.lock()
        if case let .some(n) = pendingCadence {
            engine.runEveryNFramesOverride = n
            pendingCadence = .none
        }
        cadenceLock.unlock()
        // motion_ms = the motion gate's preparation; inference_ms = the rest (detector when it ran)
        let (prepared, motionMs) = measureMilliseconds { engine.motionDetector.prepare(frame.image) }
        let (decision, restMs) = try measureMilliseconds {
            try engine.process(frame.image, timestamp: frame.timestamp, preparedMotionFrame: prepared)
        }
        lastDecision = decision
        timing?.record("motion_ms", milliseconds: motionMs + (decision.detectorRan ? 0 : restMs))
        if decision.detectorRan {
            timing?.record("inference_ms", milliseconds: restMs)
            timing?.count("detector_runs", by: 1)
        }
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
