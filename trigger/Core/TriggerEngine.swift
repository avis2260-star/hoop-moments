import Foundation

/// Why a capture fires.
public enum CaptureReason: String, Codable, Sendable {
    case objectDetection = "object_detection"
    case strongMotionFallback = "strong_motion_fallback"
    /// `motionOnly` mode.
    case motion
}

public enum BlockReason: String, Codable, Sendable {
    case cooldown
}

public struct TriggerDecision: Sendable, Encodable {
    public let frameIndex: Int
    public let timestamp: TimeInterval
    public let shouldCapture: Bool
    /// Why we capture (nil when not capturing).
    public let reason: CaptureReason?
    /// What would have fired, even if it was blocked.
    public let candidate: CaptureReason?
    /// Set when a candidate or a detector run was held back.
    public let blockedBy: BlockReason?
    public let roiName: String?
    public let detections: [Detection]
    public let motion: MotionResult
    public let detectorRan: Bool
    public let lightingChange: Bool
    public let cooldownRemaining: TimeInterval

    public var suppressed: Bool { candidate != nil && !shouldCapture }
}

public struct EngineStats: Equatable, Sendable, Codable {
    public var frames = 0
    public var captures = 0
    public var capturesByReason: [String: Int] = [:]
    /// Frames in which a confirmed candidate was blocked by the cooldown.
    public var suppressedByCooldown = 0
    /// Detector runs skipped because the cooldown was active.
    public var detectionsSkippedCooldown = 0
    public var detectorRuns = 0
    public var lightingChanges = 0

    public init() {}

    mutating func recordCapture(_ reason: CaptureReason) {
        captures += 1
        capturesByReason[reason.rawValue, default: 0] += 1
    }
}

public enum TriggerEngineError: Error, Equatable, CustomStringConvertible {
    case detectorRequired(TriggerMode)
    case invalidTimestamp

    public var description: String {
        switch self {
        case let .detectorRequired(mode): return "mode '\(mode.rawValue)' requires an ObjectDetector"
        case .invalidTimestamp: return "timestamp must be a finite number of seconds"
        }
    }
}

/// Combines `MotionDetector` + `ObjectDetector` into one capture decision per frame.
///
/// * `.motionOnly` — baseline: any ROI motion above `minMotionRatio` is a candidate.
/// * `.objects`    — detector on every ROI at the model cadence; no motion gate, no fallback.
/// * `.combined`   — preferred: ROI motion opens the gate -> detector on the expanded ROI crop at the
///   model cadence -> a `triggerLabels` detection above `confidenceThreshold` fires. Without a
///   detection, ROI motion above `strongMotionRatio` for `strongMotionConsecutiveFrames` frames fires
///   the strong-motion fallback (which needs the longer `fallbackCooldownSeconds`).
///
/// Every candidate is subject to the cooldown. A whole-frame change above `globalChangeIgnoreRatio`
/// (lights, auto-exposure) never counts as motion.
///
/// Not thread-safe: confine an engine to one serial queue (e.g. the `AVCaptureVideoDataOutput`
/// sample-buffer delegate queue). Timestamps are seconds on any monotonic clock (e.g. the sample
/// buffer presentation time).
public final class TriggerEngine {
    /// Timestamps are floats and camera clocks jitter: "almost exactly the cooldown" counts as elapsed.
    static let timeEpsilon: TimeInterval = 1e-6

    public let config: TriggerConfig
    /// Load policy override of `detection.run_every_n_frames` (nil = config value). Set on the processing thread.
    public var runEveryNFramesOverride: Int?
    private var runEveryN: Int { max(1, runEveryNFramesOverride ?? config.detection.runEveryNFrames) }
    public let mode: TriggerMode
    public let detector: ObjectDetector?
    public let motionDetector: MotionDetector
    public private(set) var stats = EngineStats()
    public private(set) var lastCaptureTimestamp: TimeInterval?

    private let roisByName: [String: ROI]
    private let roiNames: [String]
    private let triggerLabels: Set<String>
    private var frameIndex = 0
    private var strongStreak = 0
    private var framesSinceDetection = 0

    public init(config: TriggerConfig, detector: ObjectDetector?, mode: TriggerMode? = nil, motionDetector: MotionDetector? = nil) throws {
        try config.validate()
        let mode = mode ?? config.mode
        if mode != .motionOnly && detector == nil { throw TriggerEngineError.detectorRequired(mode) }
        self.config = config
        self.mode = mode
        self.detector = detector
        self.motionDetector = motionDetector ?? MotionDetector(config: config)
        roisByName = Dictionary(uniqueKeysWithValues: config.rois.map { ($0.name, $0) })
        roiNames = config.rois.map(\.name)
        triggerLabels = Set(config.detection.triggerLabels)
        reset()
    }

    /// Engine with a `HoopBallDetector` built from the config when the mode needs one
    /// (colour heuristic here; TriggerApple adds a CoreML-backed variant).
    public static func make(config: TriggerConfig = .default, mode: TriggerMode? = nil,
                            detector: ObjectDetector? = nil) throws -> TriggerEngine {
        let resolved = mode ?? config.mode
        var detector = detector
        if detector == nil && resolved != .motionOnly {
            detector = try HoopBallDetector.make(config: config)
        }
        return try TriggerEngine(config: config, detector: detector, mode: resolved)
    }

    public func reset() {
        motionDetector.reset()
        frameIndex = 0
        lastCaptureTimestamp = nil
        strongStreak = 0
        framesSinceDetection = config.detection.runEveryNFrames  // first gated frame runs the model at once
        stats = EngineStats()
    }

    public func process(_ frame: ImageFrame, timestamp: TimeInterval) throws -> TriggerDecision {
        try process(frame, timestamp: timestamp, preparedMotionFrame: nil)
    }

    /// `preparedMotionFrame`: optional output of `motionDetector.prepare(frame)` computed once and
    /// shared between several engines with identical processing settings.
    public func process(_ frame: ImageFrame, timestamp: TimeInterval, preparedMotionFrame: [UInt8]?) throws -> TriggerDecision {
        guard timestamp.isFinite else { throw TriggerEngineError.invalidTimestamp }
        let cfg = config
        let index = frameIndex
        frameIndex += 1
        stats.frames += 1

        if let last = lastCaptureTimestamp, timestamp < last {
            lastCaptureTimestamp = nil  // clock went backwards (new clip / seek): restart cooldown
        }

        // 1) cheap motion gate
        let motion = preparedMotionFrame.map { motionDetector.update(prepared: $0) } ?? motionDetector.update(frame)
        let lighting = motion.warmedUp && motion.globalRatio >= cfg.motion.globalChangeIgnoreRatio
        let strongest = motion.strongestROI
        var active: [String] = []
        if lighting {
            stats.lightingChanges += 1
            strongStreak = 0
        } else {
            active = motion.rois(above: cfg.motion.minMotionRatio)
            strongStreak = strongest.ratio >= cfg.motion.strongMotionRatio ? strongStreak + 1 : 0
        }

        let sinceCapture = lastCaptureTimestamp.map { timestamp - $0 } ?? .infinity
        let inCooldown = sinceCapture + Self.timeEpsilon < cfg.cooldownSeconds
        framesSinceDetection += 1

        var candidate: CaptureReason?
        var roiName: String?
        var detections: [Detection] = []
        var detectorRan = false
        var blockedBy: BlockReason?

        // 2) candidate selection
        if mode == .motionOnly {
            if let first = active.first { candidate = .motion; roiName = first }
        } else {
            let gate = mode == .objects ? roiNames : active
            let due = framesSinceDetection >= runEveryN
            if !gate.isEmpty && due {
                if inCooldown && !cfg.detection.runDuringCooldown {
                    blockedBy = .cooldown
                    stats.detectionsSkippedCooldown += 1
                } else {
                    detectorRan = true
                    framesSinceDetection = 0
                    stats.detectorRuns += 1
                    let (found, hit) = try runDetector(on: frame, rois: gate)
                    detections = found
                    if let hit { candidate = .objectDetection; roiName = hit }
                }
            }
            if candidate == nil && mode == .combined && strongStreak >= cfg.motion.strongMotionConsecutiveFrames {
                candidate = .strongMotionFallback
                roiName = strongest.name
            }
        }

        // 3) cooldown enforcement
        var shouldCapture = false
        if let candidate {
            let required = candidate == .strongMotionFallback ? cfg.fallbackCooldownSeconds : cfg.cooldownSeconds
            if sinceCapture + Self.timeEpsilon < required {
                blockedBy = .cooldown
                stats.suppressedByCooldown += 1
            } else {
                shouldCapture = true
                lastCaptureTimestamp = timestamp
                strongStreak = 0
                stats.recordCapture(candidate)
            }
        }

        let remaining = lastCaptureTimestamp.map { max(0, cfg.cooldownSeconds - (timestamp - $0)) } ?? 0
        return TriggerDecision(
            frameIndex: index, timestamp: timestamp, shouldCapture: shouldCapture,
            reason: shouldCapture ? candidate : nil, candidate: candidate, blockedBy: blockedBy,
            roiName: roiName, detections: detections, motion: motion, detectorRan: detectorRan,
            lightingChange: lighting, cooldownRemaining: remaining
        )
    }

    private func runDetector(on frame: ImageFrame, rois names: [String]) throws -> ([Detection], String?) {
        guard let detector else { return ([], nil) }
        let det = config.detection
        var found: [Detection] = []
        for name in names {
            guard let roi = roisByName[name] else { continue }
            let box = roi.box(frameWidth: frame.width, frameHeight: frame.height)
                .expanded(by: det.roiMargin)
                .clipped(width: Double(frame.width), height: Double(frame.height))
            for d in try detector.detect(in: frame, roi: box, maxSide: config.processing.detectionMaxSide) {
                found.append(d)
                if triggerLabels.contains(d.label), d.confidence >= det.confidenceThreshold,
                   box.contains(x: d.boundingBox.centerX, y: d.boundingBox.centerY) {
                    return (found, name)
                }
            }
        }
        return (found, nil)
    }
}
