import Dispatch
import Capture
import Foundation
import Trigger

/// The on-device "nice moment" engine: people + pose → tracks → who matches the settings (shirt colour,
/// jersey number) → moment score → one candidate per action, at its peak.
///
/// Runs on the analysis queue as a `MomentSource` for `CaptureManager`. Frames must be BGRA
/// (`FrameExtractor.Settings.color = .bgra`) for the shirt colour.
public final class PlayerMomentEngine: MomentSource, TimingReporting {
    public struct Tuning: Equatable {
        /// Weakest moment worth a candidate.
        public var minScore = 0.3
        /// An action ends when the score falls below `release` × the threshold, or after `maxEpisode` s.
        public var release = 0.8
        public var maxEpisode: TimeInterval = 0.8
        /// Shirt within this `teamDistance` of the subject colour counts as a vote for the team.
        public var maxTeamDistance = 22.0
        /// Votes needed before a track counts as the subject (and the share of them that must agree).
        public var minVotes = 3
        public var voteShare = 0.6
        public var numberReadInterval: TimeInterval = 1.0
        public var minNumberConfidence = 0.5
        /// Pacing window for the candidate budget.
        public var pacingWindow: TimeInterval = 600
        public init() {}
    }

    public struct TrackInfo: Equatable {
        public var teamVotes = 0
        public var otherVotes = 0
        public var numberVotes: [Int: Double] = [:]
        public var lastNumberRead: TimeInterval = -.infinity

        public var number: Int? {
            guard let best = numberVotes.max(by: { $0.value < $1.value }), best.value >= 1.0 else { return nil }
            let total = numberVotes.values.reduce(0, +)
            return best.value >= 0.6 * total ? best.key : nil
        }
    }

    public let settings: MomentSettings
    public let tuning: Tuning
    public private(set) var trackInfo: [Int: TrackInfo] = [:]
    public private(set) var stats = Stats()
    public weak var timing: TimingSink?

    public struct Stats: Equatable {
        public var frames = 0
        public var people = 0
        public var subjectObservations = 0
        public var episodes = 0
        public var candidates = 0
        public var pacedOut = 0
        public var offCourt = 0
    }

    private let detector: PersonDetector
    private let numberReader: JerseyNumberReader?
    private let tracker: PersonTracker
    private let target: LabColor
    private let opponent: LabColor?
    private var history: [Int: [TrackSample]] = [:]
    private var episodes: [Int: Episode] = [:]
    private var released: Set<Int> = []           // tracks that must fall below release before a new episode
    private var peakLog: [(t: TimeInterval, score: Double)] = []
    private var emittedLog: [TimeInterval] = []

    struct Episode {
        var start: TimeInterval
        var peakTime: TimeInterval
        var peak: MomentScore
        var box: BoundingBox
    }

    public init(settings: MomentSettings, detector: PersonDetector, numberReader: JerseyNumberReader? = nil,
                tuning: Tuning = Tuning(), tracker: PersonTracker = PersonTracker()) throws {
        try settings.validate()
        guard let target = LabColor(hex: settings.subject.color) else { throw MomentSettings.ValidationError.invalid("colour") }
        self.settings = settings
        self.tuning = tuning
        self.detector = detector
        self.numberReader = numberReader
        self.tracker = tracker
        self.target = target
        self.opponent = settings.opponentColor.flatMap(LabColor.init(hex:))
    }

    /// Candidates per pacing window that the budget allows.
    public var allowedPerWindow: Int {
        max(1, Int((Double(settings.effectiveCandidateBudget) * tuning.pacingWindow / (settings.expectedMinutes * 60)).rounded(.up)))
    }

    public func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
        let t = frame.timestamp
        let image = frame.image
        stats.frames += 1
        let (people, poseMs) = try measureMilliseconds { try detector.detect(in: image) }
        timing?.record("pose_ms", milliseconds: poseMs)
        timing?.count("pose_runs", by: 1)
        stats.people += people.count
        let colorStart = DispatchTime.now().uptimeNanoseconds
        defer { timing?.record("color_score_ms", milliseconds: Double(DispatchTime.now().uptimeNanoseconds - colorStart) / 1_000_000) }
        let (ids, ended) = tracker.update(people)

        var emitted: [MomentCandidate] = []
        for id in ended {
            if let e = episodes.removeValue(forKey: id), let c = finish(e, track: id, frame: frame) { emitted.append(c) }
            history[id] = nil
            trackInfo[id] = nil
            released.remove(id)
        }

        let threshold = tuning.minScore
        for (i, person) in people.enumerated() {
            let id = ids[i]
            var info = trackInfo[id] ?? TrackInfo()
            vote(&info, person: person, image: image, at: t)
            trackInfo[id] = info

            let past = history[id] ?? []
            defer {
                var h = past
                h.append(TrackSample(t: t, box: person.box, ankleY: person.ankleY, hipY: person.hipY))
                if let first = h.firstIndex(where: { $0.t >= t - 1.5 }), first > 0 { h.removeFirst(first) }
                history[id] = h
            }
            guard isSubject(info) else { continue }
            if let court = settings.court,
               !court.contains(Point(x: person.box.centerX / Double(image.width), y: person.box.maxY / Double(image.height))) {
                stats.offCourt += 1
                continue
            }
            stats.subjectObservations += 1

            let others = people.enumerated().filter { $0.offset != i }.map(\.element.box)
            let s = MomentScorer.score(person, at: t, history: past, others: others, kinds: settings.kinds,
                                       frameWidth: image.width, frameHeight: image.height, sourceHeight: frame.sourceHeight)
            if var e = episodes[id] {
                if s.score > e.peak.score {
                    e.peak = s
                    e.peakTime = t
                    e.box = person.box
                }
                if s.score < threshold * tuning.release || t - e.start >= tuning.maxEpisode {
                    episodes[id] = nil
                    if s.score >= threshold * tuning.release { released.insert(id) }  // forced end: wait for a dip
                    if let c = finish(e, track: id, frame: frame) { emitted.append(c) }
                } else {
                    episodes[id] = e
                }
            } else if released.contains(id) {
                if s.score < threshold * tuning.release { released.remove(id) }
            } else if s.score >= threshold {
                stats.episodes += 1
                episodes[id] = Episode(start: t, peakTime: t, peak: s, box: person.box)
            }
        }
        // MomentSource gives one candidate per frame: the best (the manager would reject the rest as busy)
        return emitted.max { $0.score < $1.score }
    }

    // MARK: - Subject decision

    private func vote(_ info: inout TrackInfo, person: PersonObservation, image: ImageFrame, at t: TimeInterval) {
        if info.teamVotes + info.otherVotes < 40, let lab = JerseySampler.sample(image, person: person) {
            let d = lab.teamDistance(to: target)
            let closerToOpponent = opponent.map { lab.teamDistance(to: $0) < d } ?? false
            if d <= tuning.maxTeamDistance && !closerToOpponent { info.teamVotes += 1 } else { info.otherVotes += 1 }
        }
        guard settings.wantsJerseyNumbers, let reader = numberReader, isTeam(info),
              t - info.lastNumberRead >= tuning.numberReadInterval else { return }
        info.lastNumberRead = t
        let torso = JerseySampler.torsoQuad(person)
        let xs = torso.map(\.x), ys = torso.map(\.y)
        let box = BoundingBox.fromCorners(x1: xs.min()!, y1: ys.min()!, x2: xs.max()!, y2: ys.max()!).expanded(by: 0.35)
        if let read = reader.readNumber(in: image, torso: box), read.confidence >= tuning.minNumberConfidence {
            info.numberVotes[read.number, default: 0] += read.confidence
        }
    }

    private func isTeam(_ info: TrackInfo) -> Bool {
        let n = info.teamVotes + info.otherVotes
        return n >= tuning.minVotes && Double(info.teamVotes) >= tuning.voteShare * Double(n)
    }

    private func isSubject(_ info: TrackInfo) -> Bool {
        guard isTeam(info) else { return false }
        guard let wanted = settings.subject.number else { return true }
        return info.number == wanted
    }

    // MARK: - Candidates

    private func finish(_ e: Episode, track: Int, frame: AnalysisFrame) -> MomentCandidate? {
        // pacing: within the window keep only as many as the budget allows, the strongest
        // pacing: in any window, a new action must beat the allowed-th best one already seen there,
        // and at most 2× the allowance is emitted — the budget lasts the whole game
        let windowStart = e.peakTime - tuning.pacingWindow
        peakLog.removeAll { $0.t < windowStart }
        emittedLog.removeAll { $0 < windowStart }
        let previous = peakLog.map(\.score)
        peakLog.append((e.peakTime, e.peak.score))
        let allowed = allowedPerWindow
        if previous.count >= allowed, e.peak.score <= previous.sorted(by: >)[allowed - 1] {
            stats.pacedOut += 1
            return nil
        }
        if emittedLog.count >= 2 * allowed {
            stats.pacedOut += 1
            return nil
        }
        emittedLog.append(e.peakTime)
        stats.candidates += 1
        let w = Double(frame.image.width), h = Double(frame.image.height)
        let region = BoundingBox(x: e.box.x / w, y: e.box.y / h, width: e.box.width / w, height: e.box.height / h)
            .clipped(width: 1, height: 1)
        var tags = e.peak.cues.tags()
        if let n = trackInfo[track]?.number { tags.append(RosterPlayer.tag(n)) }
        return MomentCandidate(timestamp: e.peakTime, reason: e.peak.leadingKind?.rawValue ?? "moment", score: e.peak.score,
                               region: region, tags: tags, subjectID: track)
    }
}
