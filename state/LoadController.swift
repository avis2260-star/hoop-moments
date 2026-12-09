import Capture
import Foundation

/// The single place that decides how hard the analysis may work — heat, battery, processing time and
/// the user's eco switch all go in, one decision comes out. (The camera still lowers its own frame rate
/// under hardware pressure; that is the system's last line, this policy acts before it.)
///
/// Levels never switch the game engine to "motion only": that would capture anyone who moves,
/// including the other team. Instead: fewer analysed frames → smaller analysis image → analysis paused
/// while recording continues (moments can still be cut from the recording afterwards).
public final class LoadController {
    public enum Level: Int, Comparable, Sendable, CaseIterable {
        case normal, reduced, minimal, paused
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        /// Hebrew label for the status chip.
        public var label: String {
            switch self {
            case .normal: return "רגיל"
            case .reduced: return "חיסכון"
            case .minimal: return "חיסכון מרבי"
            case .paused: return "ניתוח מושהה"
            }
        }
    }

    public enum Reason: String, Equatable, Sendable {
        case slowProcessing, warm, hot, critical, lowBattery, lowPowerMode, ecoMode
    }

    public struct Decision: Equatable, Sendable {
        public var level: Level
        public var analysisFPS: Double
        public var analysisMaxSide: Int
        /// Stage-1 trigger engine: run the object detector every N gated frames.
        public var detectorEveryNFrames: Int
        public var analysisPaused: Bool
        public var reasons: [Reason]
    }

    public struct Settings: Equatable {
        public var baseFPS: Double = 10
        public var baseMaxSide = 1280
        public var baseDetectorEveryN = 3
        /// Analysis may use this share of the frame interval before it counts as "too slow".
        public var budgetShare = 0.7
        /// Bad evaluations in a row before stepping up (one heat step is immediate).
        public var escalateAfter = 2
        /// Seconds of good conditions before stepping down one level.
        public var recoverAfter: TimeInterval = 30
        public var lowBattery = 0.2
        public var criticalBattery = 0.08
        public init() {}
    }

    public let settings: Settings
    /// User's "save heat / battery" switch: never above `reduced` work.
    public var ecoMode = false
    public private(set) var processingLevel: Level = .normal
    private var slowStreak = 0
    private var goodSince: TimeInterval?

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Call every couple of seconds with the latest telemetry; `now` = seconds (monotonic).
    public func evaluate(_ s: SessionTelemetry.Snapshot, now: TimeInterval) -> Decision {
        var reasons: [Reason] = []

        // processing time: escalate after a streak of slow frames, recover only after a calm period
        let budget = 1000 / effectiveFPS(for: processingLevel) * settings.budgetShare
        let p95 = s.analysisMillisecondsP95
        if p95 > budget && processingLevel < .minimal {
            slowStreak += 1
            goodSince = nil
            if slowStreak >= settings.escalateAfter {
                processingLevel = Level(rawValue: processingLevel.rawValue + 1)!
                slowStreak = 0
            }
        } else if p95 > budget {
            goodSince = nil
        } else {
            slowStreak = 0
            if processingLevel > .normal {
                if let since = goodSince {
                    if now - since >= settings.recoverAfter {
                        processingLevel = Level(rawValue: processingLevel.rawValue - 1)!
                        goodSince = now
                    }
                } else {
                    goodSince = now
                }
            }
        }
        var level = processingLevel
        if processingLevel > .normal { reasons.append(.slowProcessing) }

        // heat: immediate, no hysteresis needed (the system state itself changes slowly)
        switch s.device.thermal {
        case .nominal: break
        case .fair: break
        case .serious:
            level = max(level, .reduced)
            reasons.append(.warm)
        case .critical:
            level = max(level, .paused)
            reasons.append(.critical)
        }

        // battery
        if let b = s.device.batteryLevel, !s.device.charging {
            if b <= settings.criticalBattery {
                level = max(level, .minimal)
                reasons.append(.lowBattery)
            } else if b <= settings.lowBattery {
                level = max(level, .reduced)
                reasons.append(.lowBattery)
            }
        }
        if s.device.lowPowerMode {
            level = max(level, .reduced)
            reasons.append(.lowPowerMode)
        }
        if ecoMode {
            level = max(level, .reduced)
            reasons.append(.ecoMode)
        }

        return Decision(level: level, analysisFPS: effectiveFPS(for: level), analysisMaxSide: maxSide(for: level),
                        detectorEveryNFrames: detectorEveryN(for: level), analysisPaused: level == .paused, reasons: reasons)
    }

    public func reset() {
        processingLevel = .normal
        slowStreak = 0
        goodSince = nil
    }

    func effectiveFPS(for level: Level) -> Double {
        switch level {
        case .normal: return settings.baseFPS
        case .reduced: return settings.baseFPS / 2
        case .minimal: return max(1, settings.baseFPS / 4)
        case .paused: return max(1, settings.baseFPS / 4)
        }
    }

    func maxSide(for level: Level) -> Int {
        switch level {
        case .normal, .reduced: return settings.baseMaxSide
        case .minimal, .paused: return max(480, settings.baseMaxSide * 2 / 3)
        }
    }

    func detectorEveryN(for level: Level) -> Int {
        switch level {
        case .normal: return settings.baseDetectorEveryN
        case .reduced: return settings.baseDetectorEveryN * 2
        case .minimal, .paused: return settings.baseDetectorEveryN * 4
        }
    }
}
