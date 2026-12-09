import Foundation
import Trigger

public struct CaptureRecord: Equatable, Sendable, Codable {
    public let frameIndex: Int
    public let timestamp: Double
    public let reason: CaptureReason
    public let roi: String?
    /// Best trigger-label confidence for object captures, nil for motion-based ones.
    public let confidence: Double?

    public init(frameIndex: Int, timestamp: Double, reason: CaptureReason, roi: String?, confidence: Double?) {
        self.frameIndex = frameIndex
        self.timestamp = timestamp
        self.reason = reason
        self.roi = roi
        self.confidence = confidence
    }
}

public struct ModeResult: Sendable {
    public let mode: TriggerMode
    public internal(set) var captures: [CaptureRecord] = []
    public internal(set) var stats = EngineStats()
    public internal(set) var frames = 0
    public internal(set) var duration = 0.0
    public internal(set) var processingSeconds = 0.0

    public init(mode: TriggerMode, captures: [CaptureRecord] = [], stats: EngineStats = EngineStats(),
                frames: Int = 0, duration: Double = 0, processingSeconds: Double = 0) {
        self.mode = mode
        self.captures = captures
        self.stats = stats
        self.frames = frames
        self.duration = duration
        self.processingSeconds = processingSeconds
    }

    public var captureTimes: [Double] { captures.map(\.timestamp) }
}

public enum Replay {
    /// Feeds every frame to one engine per mode in a single pass. The detector is shared (stateless);
    /// the grey/downscaled motion frame is computed once per frame and shared too.
    public static func run<S: FrameSequence>(
        frames: S,
        config: TriggerConfig,
        modes: [TriggerMode] = TriggerMode.allCases,
        detector: ObjectDetector? = nil
    ) throws -> [TriggerMode: ModeResult] {
        precondition(!modes.isEmpty, "at least one mode is required")
        var frames = frames
        var detector = detector
        if detector == nil && modes.contains(where: { $0 != .motionOnly }) {
            detector = try HoopBallDetector.make(config: config)
        }
        let engines = try modes.map { try TriggerEngine(config: config, detector: detector, mode: $0) }
        var results = Dictionary(uniqueKeysWithValues: modes.map { ($0, ModeResult(mode: $0)) })
        let preparer = MotionDetector(config: config)
        let labels = Set(config.detection.triggerLabels)
        var lastTimestamp = 0.0

        while let timed = try frames.next() {
            lastTimestamp = timed.timestamp
            let t0 = Date()
            let prepared = preparer.prepare(timed.frame)
            let shared = Date().timeIntervalSince(t0) / Double(engines.count)
            for engine in engines {
                let start = Date()
                let d = try engine.process(timed.frame, timestamp: timed.timestamp, preparedMotionFrame: prepared)
                results[engine.mode]!.processingSeconds += Date().timeIntervalSince(start) + shared
                guard d.shouldCapture, let reason = d.reason else { continue }
                let confs = d.detections.filter { labels.contains($0.label) }.map(\.confidence)
                results[engine.mode]!.captures.append(CaptureRecord(
                    frameIndex: d.frameIndex, timestamp: d.timestamp, reason: reason, roi: d.roiName,
                    confidence: reason == .objectDetection ? confs.max() : nil
                ))
            }
        }
        for engine in engines {
            results[engine.mode]!.stats = engine.stats
            results[engine.mode]!.frames = engine.stats.frames
            results[engine.mode]!.duration = lastTimestamp
        }
        return results
    }
}
