import Capture
import Foundation
import Trigger

// MARK: - Marks set at setup

/// The hoop, tapped on the live picture: rim centre and rim width, normalized to the frame (0…1).
public struct HoopMark: Equatable, Codable, Sendable {
    public var center: Point
    /// Rim width as a fraction of the frame width.
    public var width: Double

    public init(center: Point, width: Double) {
        self.center = center
        self.width = width
    }

    public var isValid: Bool { (0...1).contains(center.x) && (0...1).contains(center.y) && (0.005...0.3).contains(width) }

    /// Area analysed for "ball through the net": the rim, a bit above, the net below.
    /// `aspect` = frame width / height.
    public func region(aspect: Double) -> BoundingBox {
        let w = width, h = width * aspect  // rim width in height units
        let x1 = max(0, center.x - 1.5 * w), x2 = min(1, center.x + 1.5 * w)
        let y1 = max(0, center.y - 1.5 * h), y2 = min(1, center.y + 2.0 * h)
        return BoundingBox(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    static let roiName = "hoop"
    static let secondROIName = "hoop2"
}

/// The scoreboard: one box around our team's score, one around the opponent's (normalized).
public struct ScoreboardMark: Equatable, Codable, Sendable {
    public var ours: BoundingBox
    public var theirs: BoundingBox

    public init(ours: BoundingBox, theirs: BoundingBox) {
        self.ours = ours
        self.theirs = theirs
    }

    public var isValid: Bool {
        Self.inside(ours) && Self.inside(theirs)
    }

    static func inside(_ b: BoundingBox) -> Bool {
        let origin = b.x >= 0 && b.y >= 0
        let fits = b.maxX <= 1 && b.maxY <= 1
        let size = b.width > 0.005 && b.height > 0.005
        return origin && fits && size
    }

    static let oursROI = "score_ours"
    static let theirsROI = "score_theirs"
}

extension MomentSettings {
    /// Extra analysis regions the camera crops at higher resolution each analysed frame.
    public func eventROIs(aspect: Double = 16.0 / 9.0) -> [ROI] {
        var rois: [ROI] = []
        for (name, mark) in [(HoopMark.roiName, hoop), (HoopMark.secondROIName, hoop2)] {
            guard let mark, mark.isValid else { continue }
            let r = mark.region(aspect: aspect)
            if let roi = try? ROI(name: name, x: r.x, y: r.y, width: r.width, height: r.height) { rois.append(roi) }
        }
        if let s = scoreboard, s.isValid {
            for (name, b) in [(ScoreboardMark.oursROI, s.ours), (ScoreboardMark.theirsROI, s.theirs)] {
                if let roi = try? ROI(name: name, x: b.x, y: b.y, width: b.width, height: b.height) { rois.append(roi) }
            }
        }
        return rois
    }
}

// MARK: - Ball through the net

/// "Ball went through the net" from motion alone: movement just above the rim, then the net moves,
/// while the sides stay calm (no players under the basket). Works on the hoop crop at analysis rate.
public struct NetMotionDetector {
    public struct Tuning: Equatable {
        /// Grey-level change for a pixel to count as moving.
        public var pixelThreshold = 25
        /// Share of the net zone that must move.
        public var netRatio = 0.12
        /// Movement above the rim this recently before the net moves.
        public var aboveWindow: TimeInterval = 0.8
        public var aboveRatio = 0.04
        /// Sides may move at most this fraction of the net movement (players around = rebound, not a basket).
        public var sideShare = 0.5
        /// One basket per this long.
        public var refractory: TimeInterval = 2.5
        /// The net must have been calm just before (median movement of the last frames below this share of
        /// `netRatio`): a flickering screen, lights or a waving net move all the time, a ball only briefly.
        public var calmShare = 0.5
        public var calmFrames = 8
        public init() {}
    }

    public let hoop: HoopMark
    public let tuning: Tuning
    private var previous: [UInt8]?
    private var previousSize = (0, 0)
    private var lastAbove: TimeInterval?
    private var lastEvent: TimeInterval?
    private var netHistory: [Double] = []

    public init(hoop: HoopMark, tuning: Tuning = Tuning()) {
        self.hoop = hoop
        self.tuning = tuning
    }

    /// - Parameters:
    ///   - crop: the hoop region (`hoop.region(aspect:)`) of the frame, grey or BGRA.
    ///   - aspect: frame width / height.
    /// - Returns: the time of a "ball through the net" event.
    public mutating func process(_ crop: ImageFrame, aspect: Double, at t: TimeInterval) -> TimeInterval? {
        let w = crop.width, h = crop.height
        guard w >= 8, h >= 8 else { return nil }
        let gray = crop.format == .gray8 ? crop.pixels : crop.lumaResized(width: w, height: h)
        defer {
            previous = gray
            previousSize = (w, h)
        }
        guard let prev = previous, previousSize == (w, h) else { return nil }

        // zones in crop pixels (the crop covers region(aspect:))
        let region = hoop.region(aspect: aspect)
        func px(_ nx: Double) -> Int { Int(((nx - region.x) / region.width * Double(w)).rounded()) }
        func py(_ ny: Double) -> Int { Int(((ny - region.y) / region.height * Double(h)).rounded()) }
        let rw = hoop.width, rh = hoop.width * aspect
        let cx = hoop.center.x, cy = hoop.center.y
        let net = PixelRect(x1: px(cx - 0.5 * rw), y1: py(cy + 0.1 * rh), x2: px(cx + 0.5 * rw), y2: py(cy + 1.3 * rh))
        let above = PixelRect(x1: px(cx - 0.6 * rw), y1: py(cy - 1.2 * rh), x2: px(cx + 0.6 * rw), y2: py(cy - 0.1 * rh))
        let left = PixelRect(x1: px(cx - 1.5 * rw), y1: py(cy + 0.1 * rh), x2: px(cx - 0.8 * rw), y2: py(cy + 1.3 * rh))
        let right = PixelRect(x1: px(cx + 0.8 * rw), y1: py(cy + 0.1 * rh), x2: px(cx + 1.5 * rw), y2: py(cy + 1.3 * rh))

        func moving(_ r: PixelRect) -> Double {
            let c = r.clamped(width: w, height: h)
            guard !c.isEmpty else { return 0 }
            var n = 0
            for y in c.y1..<c.y2 {
                let row = y * w
                for x in c.x1..<c.x2 where abs(Int(gray[row + x]) - Int(prev[row + x])) > tuning.pixelThreshold { n += 1 }
            }
            return Double(n) / Double(c.width * c.height)
        }

        if moving(above) >= tuning.aboveRatio { lastAbove = t }
        let netMove = moving(net)
        let before = netHistory.sorted()
        netHistory.append(netMove)
        if netHistory.count > tuning.calmFrames { netHistory.removeFirst(netHistory.count - tuning.calmFrames) }
        // at least a few frames seen (no verdict on the first ones after start)
        let calmBefore = before.count >= 3 && before[before.count / 2] < tuning.calmShare * tuning.netRatio
        guard netMove >= tuning.netRatio, calmBefore,
              let a = lastAbove, t - a <= tuning.aboveWindow, t >= a,
              max(moving(left), moving(right)) <= tuning.sideShare * netMove,
              lastEvent.map({ t - $0 >= tuning.refractory }) ?? true else { return nil }
        lastEvent = t
        return t
    }
}

// MARK: - Scoreboard

public enum TeamSide: String, Codable, Sendable {
    case ours, theirs, unknown
}

/// Stable score changes from noisy OCR readings, one side at a time.
public struct ScoreTracker {
    public struct Change: Equatable, Codable, Sendable {
        public let time: TimeInterval
        public let side: TeamSide
        public let points: Int
        public let score: Int

        public init(time: TimeInterval, side: TeamSide, points: Int, score: Int) {
            self.time = time
            self.side = side
            self.points = points
            self.score = score
        }
    }

    struct Side {
        var stable: Int?
        var candidate: Int?
        var candidateSince: TimeInterval = 0
        var count = 0
    }

    /// Same reading this many times in a row before it counts.
    public var confirmations = 2
    /// An implausible reading (down, or up by more than 3) needs this many to be accepted, silently.
    public var correctionConfirmations = 4
    private var ours = Side()
    private var theirs = Side()

    public init() {}

    public var current: (ours: Int?, theirs: Int?) { (ours.stable, theirs.stable) }

    public mutating func add(ours o: Int?, theirs th: Int?, at t: TimeInterval) -> [Change] {
        var changes: [Change] = []
        if let c = Self.update(&ours, o, t, .ours, confirmations, correctionConfirmations) { changes.append(c) }
        if let c = Self.update(&theirs, th, t, .theirs, confirmations, correctionConfirmations) { changes.append(c) }
        return changes
    }

    private static func update(_ s: inout Side, _ reading: Int?, _ t: TimeInterval, _ side: TeamSide,
                               _ need: Int, _ needCorrection: Int) -> Change? {
        guard let r = reading, (0...300).contains(r) else { return nil }  // unreadable: keep waiting
        if r == s.stable {
            s.candidate = nil
            s.count = 0
            return nil
        }
        if r == s.candidate {
            s.count += 1
        } else {
            s.candidate = r
            s.candidateSince = t
            s.count = 1
        }
        guard let old = s.stable else {
            if s.count >= need { s.stable = r; s.candidate = nil }
            return nil  // first reading of the game: no event
        }
        let delta = r - old
        if (1...3).contains(delta) {
            guard s.count >= need else { return nil }
            s.stable = r
            s.candidate = nil
            return Change(time: s.candidateSince, side: side, points: delta, score: r)
        }
        if s.count >= needCorrection {  // misread earlier, or the board was corrected
            s.stable = r
            s.candidate = nil
        }
        return nil
    }
}

/// Reads a score (0–300) from a crop of the scoreboard. On device: Vision text recognition.
public protocol ScoreReader: AnyObject {
    func readScore(in crop: ImageFrame) -> Int?
}

// MARK: - During the game

/// Everything noticed during the game besides the moments themselves.
public struct GameEvents: Equatable, Codable, Sendable {
    /// Media times of "ball through the net" (the hoop we attack at the start).
    public var nets: [TimeInterval] = []
    /// … through the other hoop, when it is marked.
    public var nets2: [TimeInterval] = []
    public var scores: [ScoreTracker.Change] = []
    /// "Change ends" pressed during the game (media times).
    public var sideSwaps: [TimeInterval] = []
    public init() {}

    private enum CodingKeys: String, CodingKey { case nets, nets2, scores, sideSwaps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nets = try c.decodeIfPresent([TimeInterval].self, forKey: .nets) ?? []
        nets2 = try c.decodeIfPresent([TimeInterval].self, forKey: .nets2) ?? []
        scores = try c.decodeIfPresent([ScoreTracker.Change].self, forKey: .scores) ?? []
        sideSwaps = try c.decodeIfPresent([TimeInterval].self, forKey: .sideSwaps) ?? []
    }

    /// Which hoop we attack at `time`: 0 = `hoop`, 1 = `hoop2`. Pressed swaps win; with none, the ends
    /// change once, at the middle of the game (`halfTime`).
    public func attackedHoop(at time: TimeInterval, halfTime: TimeInterval?) -> Int {
        let swaps = sideSwaps.isEmpty ? (halfTime.map { [$0] } ?? []) : sideSwaps
        return swaps.filter { $0 <= time }.count % 2
    }
}

/// Wraps the moment engine: every analysed frame also goes to the net detector (hoop crop) and, once a
/// second, the scoreboard reader. Candidates come from the wrapped source unchanged.
public final class GameEventMonitor: MomentSource, TimingReporting, DetectorCadenceAdjustable {
    /// A scoreboard crop kept for tuning afterwards (only the board, never people).
    public struct ScoreSample {
        public let time: TimeInterval
        public let side: TeamSide
        public let image: ImageFrame
        public let reading: Int?
    }

    public let inner: MomentSource
    public let settings: MomentSettings
    public var scoreInterval: TimeInterval = 1.0
    /// LED boards flicker: the last few crops (≈ 0.3–0.6 s at 10 fps) are merged before reading.
    public var stackShort = 3
    public var stackLong = 6
    /// A sample every this many seconds (plus one at every score change), at most `maxSamples`.
    public var sampleInterval: TimeInterval = 30
    public var maxSamples = 40
    /// Read the board on a background queue (never holds up the frame); tests read inline.
    public var readsInBackground = true
    private let ocrQueue = DispatchQueue(label: "game.scoreboard", qos: .utility)
    private var ocrBusy = false
    public weak var timing: TimingSink? {
        didSet { (inner as? TimingReporting)?.timing = timing }
    }
    private let scoreReader: ScoreReader?
    private var net: NetMotionDetector?
    private var net2: NetMotionDetector?
    private var pendingSwaps = 0
    private var tracker = ScoreTracker()
    private var lastScoreRead: TimeInterval?
    private var lastSample: TimeInterval?
    private var recent: [TeamSide: [ImageFrame]] = [:]
    private let lock = NSLock()
    private var log = GameEvents()
    private var samples: [ScoreSample] = []

    public init(inner: MomentSource, settings: MomentSettings, scoreReader: ScoreReader?) {
        self.inner = inner
        self.settings = settings
        self.scoreReader = scoreReader
        net = settings.hoop.flatMap { $0.isValid ? NetMotionDetector(hoop: $0) : nil }
        net2 = settings.hoop2.flatMap { $0.isValid ? NetMotionDetector(hoop: $0) : nil }
    }

    /// "Change ends" (button / remote); recorded at the next analysed frame. Thread-safe.
    public func requestSideSwap() {
        lock.lock(); pendingSwaps += 1; lock.unlock()
    }

    public func setDetectorEveryNFrames(_ n: Int?) {
        (inner as? DetectorCadenceAdjustable)?.setDetectorEveryNFrames(n)
    }

    public var events: GameEvents {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    public var scoreSamples: [ScoreSample] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    public func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
        let candidate = try inner.evaluate(frame)
        let aspect = Double(frame.sourceWidth) / Double(max(frame.sourceHeight, 1))
        let t = frame.timestamp
        if var detector = net, let crop = frame.regions[HoopMark.roiName] {
            let (event, ms) = measureMilliseconds { detector.process(crop, aspect: aspect, at: t) }
            net = detector
            timing?.record("net_ms", milliseconds: ms)
            if let e = event { append { $0.nets.append(e) } }
        }
        if var detector = net2, let crop = frame.regions[HoopMark.secondROIName] {
            let (event, ms) = measureMilliseconds { detector.process(crop, aspect: aspect, at: t) }
            net2 = detector
            timing?.record("net2_ms", milliseconds: ms)
            if let e = event { append { $0.nets2.append(e) } }
        }
        lock.lock()
        if pendingSwaps > 0 { log.sideSwaps.append(t); pendingSwaps = 0 }
        lock.unlock()
        guard let reader = scoreReader, settings.scoreboard != nil else { return candidate }
        // every frame: remember the board crops (cheap), to merge LED flicker away
        for (side, roi) in [(TeamSide.ours, ScoreboardMark.oursROI), (.theirs, ScoreboardMark.theirsROI)] {
            guard let crop = frame.regions[roi] else { continue }
            var list = recent[side] ?? []
            if let last = list.last, last.width != crop.width || last.height != crop.height { list = [] }
            list.append(crop)
            if list.count > stackLong { list.removeFirst(list.count - stackLong) }
            recent[side] = list
        }
        if lastScoreRead.map({ t - $0 >= scoreInterval || t < $0 }) ?? true {
            lock.lock()
            let busy = ocrBusy
            if !busy { ocrBusy = true }
            lock.unlock()
            guard !busy else { return candidate }  // the last reading is still running: skip this second
            lastScoreRead = t
            let crops = recent
            let work: () -> Void = { [weak self] in self?.readScoreboard(crops, reader: reader, at: t) }
            if readsInBackground { ocrQueue.async(execute: work) } else { work() }
        }
        return candidate
    }

    private func readScoreboard(_ crops: [TeamSide: [ImageFrame]], reader: ScoreReader, at t: TimeInterval) {
        defer { lock.lock(); ocrBusy = false; lock.unlock() }
        let ((o, th, merged), ms) = measureMilliseconds { () -> (Int?, Int?, [TeamSide: ImageFrame]) in
            var merged: [TeamSide: ImageFrame] = [:]
            func read(_ side: TeamSide) -> Int? {
                guard let list = crops[side], !list.isEmpty else { return nil }
                let short = ImageFrame.maxStack(Array(list.suffix(stackShort)))
                let long = ImageFrame.maxStack(list)
                merged[side] = long
                return Self.vote(short.flatMap(reader.readScore), long.flatMap(reader.readScore))
            }
            return (read(.ours), read(.theirs), merged)
        }
        timing?.record("score_ocr_ms", milliseconds: ms)
        lock.lock(); defer { lock.unlock() }
        let changes = tracker.add(ours: o, theirs: th, at: t)
        log.scores += changes
        if !changes.isEmpty || lastSample.map({ t - $0 >= sampleInterval || t < $0 }) ?? true {
            lastSample = t
            for (side, image) in merged where samples.count < maxSamples {
                samples.append(ScoreSample(time: t, side: side, image: image, reading: side == .ours ? o : th))
            }
        }
    }

    /// Two readings of the same moment (short and long merge): agree → that; one missing → the other;
    /// disagree → nothing (the tracker waits for the next second).
    static func vote(_ a: Int?, _ b: Int?) -> Int? {
        switch (a, b) {
        case let (x?, y?): return x == y ? x : nil
        case let (x?, nil): return x
        case let (nil, y?): return y
        default: return nil
        }
    }

    private func append(_ change: (inout GameEvents) -> Void) {
        lock.lock(); defer { lock.unlock() }
        change(&log)
    }
}

extension ImageFrame {
    /// Per-pixel maximum of same-sized frames: an LED segment lit in any of them is lit in the result.
    public static func maxStack(_ frames: [ImageFrame]) -> ImageFrame? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else { return first }
        var px = first.pixels
        for f in frames.dropFirst() where f.width == first.width && f.height == first.height && f.format == first.format {
            f.pixels.withUnsafeBufferPointer { src in
                for i in 0..<px.count where src[i] > px[i] { px[i] = src[i] }
            }
        }
        return try? ImageFrame(width: first.width, height: first.height, format: first.format, pixels: px)
    }
}

// MARK: - End of the game

/// Turns net / scoreboard events into baskets and marks the moment of each of our baskets
/// (the shot just before the ball went in), so the curator keeps it and albums can say "basket".
public enum BasketLinker {
    public struct Basket: Equatable, Codable, Sendable {
        /// Media time the ball went in (best estimate).
        public let time: TimeInterval
        public let side: TeamSide
        public let points: Int?
        /// Index of the moment marked as this basket's shot.
        public var momentIndex: Int?

        public init(time: TimeInterval, side: TeamSide, points: Int?, momentIndex: Int? = nil) {
            self.time = time
            self.side = side
            self.points = points
            self.momentIndex = momentIndex
        }
    }

    public static let basketTag = "basket"
    public static let nearHoopTag = "near_hoop"
    /// The scoreboard operator updates a little after the ball goes in.
    public static var scoreboardDelay: TimeInterval = 2.0

    /// - halfTime: media time of the middle of the game; with two hoops and no "change ends" pressed, the
    ///   teams are assumed to change ends there.
    public static func baskets(from events: GameEvents, twoHoops: Bool = false, halfTime: TimeInterval? = nil) -> [Basket] {
        guard !events.scores.isEmpty else {
            guard twoHoops else { return events.nets.map { Basket(time: $0, side: .unknown, points: nil) } }
            // no scoreboard: the hoop tells who scored
            let all = events.nets.map { ($0, 0) } + events.nets2.map { ($0, 1) }
            return all.sorted { $0.0 < $1.0 }.map { time, hoop in
                Basket(time: time, side: events.attackedHoop(at: time, halfTime: halfTime) == hoop ? .ours : .theirs, points: nil)
            }
        }
        let nets = (events.nets + events.nets2).sorted()
        var usedNets = Set<Int>()
        return events.scores.map { change in
            // the net event shortly before the score changed gives the exact time
            let net = nets.enumerated()
                .filter { !usedNets.contains($0.offset) && $0.element <= change.time && change.time - $0.element <= 8 }
                .max { $0.element < $1.element }
            if let net { usedNets.insert(net.offset) }
            return Basket(time: net?.element ?? change.time - scoreboardDelay, side: change.side, points: change.points)
        }
    }

    /// - Parameters:
    ///   - hoop: when marked, moments of players near the basket get a small boost.
    /// - Returns: the moments (score/tags updated) and the baskets with the moment they were linked to.
    public static func annotate(_ moments: [SavedMoment], baskets: [Basket], hoop: HoopMark?,
                                secondHoop: HoopMark? = nil) -> ([SavedMoment], [Basket]) {
        let hoops = [hoop, secondHoop].compactMap { $0 }
        var out = moments.map { m -> SavedMoment in
            guard let r = m.region, hoops.contains(where: { abs(r.centerX - $0.center.x) <= 3 * $0.width }) else { return m }
            return m.with(score: m.score * 1.15, addingTag: nearHoopTag)
        }
        var linked = baskets
        var taken = Set<Int>()
        for (i, b) in baskets.enumerated() where b.side != .theirs {
            // the shot: from ~2.5 s before the ball is in until just after
            let window = (b.time - 2.5)...(b.time + 0.3)
            guard let best = out.indices
                .filter({ window.contains(out[$0].mediaTime) && !taken.contains(out[$0].index) })
                .max(by: { out[$0].score < out[$1].score }) else { continue }
            taken.insert(out[best].index)
            linked[i].momentIndex = out[best].index
            out[best] = out[best].with(score: out[best].score + 1, addingTag: basketTag)
        }
        return (out, linked)
    }
}

extension SavedMoment {
    public var isBasket: Bool { tags.contains(BasketLinker.basketTag) }

    func with(score: Double, addingTag tag: String) -> SavedMoment {
        SavedMoment(index: index, fileName: fileName, mediaTime: mediaTime, candidateTime: candidateTime, wallTime: wallTime,
                    reason: reason, score: score, roiName: roiName, region: region, width: width, height: height, bytes: bytes,
                    tags: tags.contains(tag) ? tags : tags + [tag], subjectID: subjectID)
    }
}

extension ImageFrame {
    /// Crop by a normalized box (0…1 of this image); nil when empty.
    public func cropped(normalized b: BoundingBox) -> ImageFrame? {
        let w = Double(width), h = Double(height)
        let r = PixelRect(x1: Int((b.x * w).rounded(.down)), y1: Int((b.y * h).rounded(.down)),
                          x2: Int((b.maxX * w).rounded(.up)), y2: Int((b.maxY * h).rounded(.up)))
            .clamped(width: width, height: height)
        return r.isEmpty ? nil : cropped(to: r)
    }
}

extension ImageFrame {
    /// Portable pixmap (PGM for gray, PPM for colour): readable anywhere, no image framework needed.
    public var pnm: Data {
        var out = Data((format == .gray8 ? "P5\n\(width) \(height)\n255\n" : "P6\n\(width) \(height)\n255\n").utf8)
        if format == .gray8 {
            out.append(contentsOf: pixels)
        } else {
            var rgb = [UInt8](); rgb.reserveCapacity(width * height * 3)
            for i in stride(from: 0, to: pixels.count, by: 4) { rgb += [pixels[i + 2], pixels[i + 1], pixels[i]] }
            out.append(contentsOf: rgb)
        }
        return out
    }
}

extension GameEventMonitor.ScoreSample {
    /// e.g. "score_ours_0612s_read12.pgm" (minutes·seconds into the game, what was read).
    public func fileName(gameStart: TimeInterval) -> String {
        let s = max(0, Int(time - gameStart))
        let read = reading.map { "read\($0)" } ?? "unread"
        return String(format: "score_%@_%04ds_%@.%@", side == .ours ? "ours" : "theirs", s, read, image.format == .gray8 ? "pgm" : "ppm")
    }
}
