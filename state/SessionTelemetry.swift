import Capture
import Dispatch
import Foundation

/// Battery / heat / power-saving state of the phone. On device: `UIDeviceStatusProvider` (AppUI);
/// in tests: a fake. Keeps UIKit out of the state layer.
public struct DeviceStatus: Equatable, Sendable {
    public var thermal: ThermalLevel
    /// 0…1, nil when unknown (simulator, monitoring off).
    public var batteryLevel: Double?
    public var charging: Bool
    public var lowPowerMode: Bool

    public init(thermal: ThermalLevel = .nominal, batteryLevel: Double? = nil, charging: Bool = false, lowPowerMode: Bool = false) {
        self.thermal = thermal
        self.batteryLevel = batteryLevel
        self.charging = charging
        self.lowPowerMode = lowPowerMode
    }
}

public protocol DeviceStatusProvider: AnyObject {
    func current() -> DeviceStatus
}

/// Live measurements of a capture session: per-stage processing time (`motion_ms`, `inference_ms`,
/// `pose_ms`, …), analysed-frame rate, model runs vs photos, capture outcomes, device and storage state.
/// Thread-safe: analysis, capture and UI threads all write/read it.
public final class SessionTelemetry: TimingSink {
    public struct StageStats: Equatable, Sendable {
        public let last: Double
        public let mean: Double
        public let p95: Double
        public let samples: Int
    }

    public struct Snapshot: Equatable, Sendable {
        public var stages: [String: StageStats] = [:]
        /// Analysed frames per second over the last `fpsWindow` seconds.
        public var analysisFPS = 0.0
        public var framesAnalysed = 0
        public var framesDropped = 0
        public var counters: [String: Int] = [:]
        public var candidates = 0
        public var photosSaved = 0
        public var captureFailures = 0
        public var rejections: [CaptureRejection: Int] = [:]
        public var device = DeviceStatus()
        public var usableStorageBytes: Int64?
        /// Media time of the last saved photo and of the last candidate (for the trigger indicator).
        public var lastSavedAt: TimeInterval?
        public var lastCandidateAt: TimeInterval?
        public var elapsed: TimeInterval = 0

        public init() {}

        /// Model runs (pose or object detector) per saved photo — efficiency of the trigger.
        public var modelRunsPerPhoto: Double? {
            let runs = (counters["detector_runs"] ?? 0) + (counters["pose_runs"] ?? 0)
            return photosSaved > 0 ? Double(runs) / Double(photosSaved) : nil
        }

        /// Stages that do not run on every frame (the scoreboard is read once a second, in the background):
        /// they must not count towards the per-frame budget, or the load controller throttles the game for
        /// nothing (the first real game ran at 2.5 fps on a cool phone because of this).
        public static let occasionalStages: Set<String> = ["score_ocr_ms"]

        private var perFrameStages: [StageStats] {
            stages.filter { $0.key.hasSuffix("_ms") && !Self.occasionalStages.contains($0.key) }.map(\.value)
        }

        /// Sum of the mean per-frame stage times = analysis cost of one frame.
        public var analysisMillisecondsPerFrame: Double {
            perFrameStages.map(\.mean).reduce(0, +)
        }

        public var analysisMillisecondsP95: Double {
            perFrameStages.map(\.p95).reduce(0, +)
        }
    }

    public let window: Int
    public let fpsWindow: TimeInterval
    private let lock = NSLock()
    private var samples: [String: [Double]] = [:]
    private var frameTimes: [TimeInterval] = []
    private var snapshotBase = Snapshot()
    private let clock: () -> TimeInterval
    private var started: TimeInterval

    /// - Parameters:
    ///   - window: samples kept per stage for mean/p95.
    ///   - clock: monotonic seconds (injectable for tests).
    public init(window: Int = 120, fpsWindow: TimeInterval = 3,
                clock: @escaping () -> TimeInterval = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }) {
        precondition(window > 0 && fpsWindow > 0)
        self.window = window
        self.fpsWindow = fpsWindow
        self.clock = clock
        started = clock()
    }

    // MARK: - Writing

    public func record(_ stage: String, milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        locked {
            var s = samples[stage, default: []]
            s.append(milliseconds)
            if s.count > window { s.removeFirst(s.count - window) }
            samples[stage] = s
        }
    }

    public func count(_ counter: String, by amount: Int) {
        locked { snapshotBase.counters[counter, default: 0] += amount }
    }

    /// One frame went through analysis.
    public func frameAnalysed() {
        let now = clock()
        locked {
            snapshotBase.framesAnalysed += 1
            frameTimes.append(now)
            frameTimes.removeAll { $0 < now - fpsWindow }
        }
    }

    /// A camera frame was skipped because analysis was still busy.
    public func frameDropped(_ n: Int = 1) {
        locked { snapshotBase.framesDropped += n }
    }

    public func observe(_ event: CaptureEvent) {
        locked {
            switch event {
            case let .accepted(c, _):
                snapshotBase.candidates += 1
                snapshotBase.lastCandidateAt = c.timestamp
            case let .rejected(c, reason):
                snapshotBase.candidates += 1
                snapshotBase.lastCandidateAt = c.timestamp
                snapshotBase.rejections[reason, default: 0] += 1
            case let .saved(m):
                snapshotBase.photosSaved += 1
                snapshotBase.lastSavedAt = m.mediaTime
            case .failed:
                snapshotBase.captureFailures += 1
            case .storageFull, .stateChanged:
                break
            }
        }
    }

    public func update(device: DeviceStatus) {
        locked { snapshotBase.device = device }
    }

    public func update(usableStorageBytes: Int64?) {
        locked { snapshotBase.usableStorageBytes = usableStorageBytes }
    }

    public func reset() {
        locked {
            samples = [:]
            frameTimes = []
            snapshotBase = Snapshot()
            started = clock()
        }
    }

    /// The game really started (camera running): elapsed counts from now.
    public func restartClock() {
        let now = clock()
        locked { started = now }
    }

    // MARK: - Reading

    public func snapshot() -> Snapshot {
        let now = clock()
        return locked {
            var s = snapshotBase
            s.elapsed = now - started
            for (stage, values) in samples where !values.isEmpty {
                let sorted = values.sorted()
                let idx = min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)
                s.stages[stage] = StageStats(last: values.last!, mean: values.reduce(0, +) / Double(values.count),
                                             p95: sorted[max(0, idx)], samples: values.count)
            }
            let recent = frameTimes.filter { $0 >= now - fpsWindow }
            if let first = recent.first, recent.count >= 2, now > first {
                s.analysisFPS = Double(recent.count - 1) / (recent.last! - first)
            }
            return s
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}
