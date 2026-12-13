import Capture
import Foundation
import Moments
import Trigger

/// A small file about one game, to tune detection afterwards. No photos, no names, no phone numbers.
public struct GameDiagnostics: Codable, Equatable {
    public struct Sample: Codable, Equatable {
        public var t: Double            // seconds since the game started
        public var thermal: String
        public var battery: Double?
        public var charging: Bool
        public var analysisFPS: Double
        public var load: String
        public var photos: Int
        public var candidates: Int
        public var freeGB: Double?
        /// Why the load is above normal (slowProcessing, ecoMode, lowPowerMode, warm …).
        public var reasons: [String]? = nil
        /// Analysis milliseconds per frame (p95 of the per-frame stages) at this moment.
        public var p95Ms: Double? = nil
    }

    public struct Interruption: Codable, Equatable {
        public var at: Double
        public var reason: String
        public var seconds: Double?     // nil = not resumed before the game ended
    }

    public var app = ""
    public var device = ""
    public var system = ""
    public var trial = false
    public var settings: [String: String] = [:]
    public var durationSeconds = 0.0
    public var framesAnalysed = 0
    public var framesDropped = 0
    public var candidates = 0
    public var photosSaved = 0
    public var captureFailures = 0
    public var rejections: [String: Int] = [:]
    public var counters: [String: Int] = [:]
    public var stageMeanMs: [String: Double] = [:]
    public var stageP95Ms: [String: Double]? = nil
    public var kept = 0
    public var clips = 0
    public var problems = 0
    /// Tags of the kept moments (jump, arms_up, basket, number:13 …).
    public var keptTags: [String: Int] = [:]
    public var nets = 0
    /// Balls through the second hoop's net (two hoops marked).
    public var nets2: Int? = nil
    /// Seconds since the start of each net / net2 detection, to compare with the video.
    public var netTimes: [Double]? = nil
    public var net2Times: [Double]? = nil
    public var scoreChanges: [String] = []
    public var basketsOurs = 0
    public var basketsTheirs = 0
    public var samples: [Sample] = []
    public var interruptions: [Interruption] = []

    public init() {}

    public static let fileName = "diagnostics.json"

    public func jsonData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// The settings that matter for tuning, without names or phone numbers.
    public static func describe(_ s: MomentSettings) -> [String: String] {
        var d: [String: String] = [
            "subject": s.subject.number.map { "player #\($0) colour \(s.subject.color)" } ?? "team colour \(s.subject.color)",
            "photo_count": "\(s.photoCount)",
            "output": s.output.rawValue,
            "lens": s.lens.rawValue,
            "min_gap_seconds": "\(s.minGapSeconds)",
            "roster_players": "\(s.roster.count)",
            "court_marked": s.court == nil ? "no" : "yes",
            "hoop_marked": s.hoop == nil ? "no" : "yes",
            "scoreboard_marked": s.scoreboard == nil ? "no" : "yes",
        ]
        if s.output.wantsClips { d["clip_seconds"] = "\(s.clipBefore)+\(s.clipAfter)" }
        // where things were marked (normalized 0…1), to check the marks against what the camera read
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        func box(_ b: BoundingBox) -> String { "x=\(f(b.x)) y=\(f(b.y)) w=\(f(b.width)) h=\(f(b.height))" }
        if let h = s.hoop { d["hoop_at"] = "x=\(f(h.center.x)) y=\(f(h.center.y)) w=\(f(h.width))" }
        if let h = s.hoop2 { d["hoop2_at"] = "x=\(f(h.center.x)) y=\(f(h.center.y)) w=\(f(h.width))" }
        if let b = s.scoreboard {
            d["score_ours_at"] = box(b.ours)
            d["score_theirs_at"] = box(b.theirs)
        }
        if let c = s.court { d["court_at"] = c.corners.map { "(\(f($0.x)),\(f($0.y)))" }.joined(separator: " ") }
        return d
    }
}

/// Collects samples during a game (every `interval` seconds) and interruptions; builds the file at the end.
public final class DiagnosticsRecorder {
    public let interval: TimeInterval
    private var start: TimeInterval?
    private var lastSample: TimeInterval?
    private(set) public var samples: [GameDiagnostics.Sample] = []
    private(set) public var interruptions: [GameDiagnostics.Interruption] = []

    public init(interval: TimeInterval = 30) {
        self.interval = interval
    }

    public func begin(at now: TimeInterval) {
        start = now
        lastSample = nil
        samples = []
        interruptions = []
    }

    public func observe(_ s: SessionTelemetry.Snapshot, load: LoadController.Decision?, at now: TimeInterval) {
        guard let start else { return }
        if let last = lastSample, now - last < interval { return }
        lastSample = now
        samples.append(.init(t: (now - start).rounded(), thermal: "\(s.device.thermal)", battery: s.device.batteryLevel,
                             charging: s.device.charging, analysisFPS: (s.analysisFPS * 10).rounded() / 10,
                             load: load.map { "\($0.level)" } ?? "normal", photos: s.photosSaved, candidates: s.candidates,
                             freeGB: s.usableStorageBytes.map { (Double($0) / 1e8).rounded() / 10 },
                             reasons: load.map { $0.reasons.map(\.rawValue) }.flatMap { $0.isEmpty ? nil : $0 },
                             p95Ms: (s.analysisMillisecondsP95 * 10).rounded() / 10))
    }

    public func interrupted(_ reason: String, at now: TimeInterval) {
        guard let start else { return }
        if let last = interruptions.last, last.seconds == nil { return }  // already open
        interruptions.append(.init(at: (now - start).rounded(), reason: reason, seconds: nil))
    }

    public func resumed(at now: TimeInterval) {
        guard let start, let i = interruptions.indices.last, interruptions[i].seconds == nil else { return }
        interruptions[i].seconds = ((now - start) - interruptions[i].at).rounded()
    }

    /// The file for a finished game.
    public func build(settings: MomentSettings, final s: SessionTelemetry.Snapshot, kept: [SavedMoment], clips: Int,
                      problems: Int, events: GameEvents?, baskets: [BasketLinker.Basket], trial: Bool,
                      app: String, device: String, system: String) -> GameDiagnostics {
        var d = GameDiagnostics()
        d.app = app
        d.device = device
        d.system = system
        d.trial = trial
        d.settings = GameDiagnostics.describe(settings)
        d.durationSeconds = s.elapsed.rounded()
        d.framesAnalysed = s.framesAnalysed
        d.framesDropped = s.framesDropped
        d.candidates = s.candidates
        d.photosSaved = s.photosSaved
        d.captureFailures = s.captureFailures
        d.rejections = Dictionary(uniqueKeysWithValues: s.rejections.map { ("\($0.key)", $0.value) })
        d.counters = s.counters
        d.stageMeanMs = s.stages.mapValues { ($0.mean * 10).rounded() / 10 }
        d.stageP95Ms = s.stages.mapValues { ($0.p95 * 10).rounded() / 10 }
        d.kept = kept.count
        d.clips = clips
        d.problems = problems
        for tag in kept.flatMap(\.tags) { d.keptTags[tag, default: 0] += 1 }
        d.nets = events?.nets.count ?? 0
        if let events {
            let t0 = start ?? 0
            d.nets2 = events.nets2.count
            d.netTimes = events.nets.map { (($0 - t0) * 10).rounded() / 10 }
            d.net2Times = events.nets2.map { (($0 - t0) * 10).rounded() / 10 }
        }
        d.scoreChanges = (events?.scores ?? []).map { "t=\(Int($0.time)) \($0.side) +\($0.points) → \($0.score)" }
        d.basketsOurs = baskets.filter { $0.side != .theirs }.count
        d.basketsTheirs = baskets.filter { $0.side == .theirs }.count
        d.samples = samples
        d.interruptions = interruptions
        return d
    }
}
