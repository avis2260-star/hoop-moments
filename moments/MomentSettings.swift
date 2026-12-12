import Foundation

/// Everything the user decides before the game. The app then runs unattended and keeps only what matches.
///
/// JSON (snake_case), e.g.
///
///     {"subject": {"team": {"color": "#f05121"}}, "photo_count": 100, "output": "both",
///      "kinds": ["jump", "arms_up", "speed"], "opponent_color": "#1f4fa0"}
public struct MomentSettings: Equatable, Codable, Sendable {
    public enum Subject: Equatable, Codable, Sendable {
        /// Every player wearing this shirt colour.
        case team(color: String)
        /// One player: shirt colour + jersey number (read on device).
        case player(color: String, number: Int)

        public var color: String {
            switch self {
            case let .team(c), let .player(c, _): return c
            }
        }

        public var number: Int? {
            if case let .player(_, n) = self { return n }
            return nil
        }
    }

    public enum Output: String, Codable, Sendable, CaseIterable {
        case photos, clips, both
        public var wantsPhotos: Bool { self != .clips }
        public var wantsClips: Bool { self != .photos }
    }

    /// Which lens / zoom to film with. 2x (main 48 MP camera, sensor crop) suits a tripod at the corner of
    /// the half being played; 4x (telephoto) for a tripod far from the action; 1x when close to a small court.
    public enum Lens: String, Codable, Sendable, CaseIterable {
        case wide = "1x"
        case x2 = "2x"
        case x4 = "4x"

        public var zoom: Double {
            switch self {
            case .wide: return 1
            case .x2: return 2
            case .x4: return 4
            }
        }
    }

    public enum Kind: String, Codable, Sendable, CaseIterable, Hashable {
        case jump
        case armsUp = "arms_up"
        case speed
    }

    public var subject: Subject
    /// Shirt colour of the other team — optional, sharpens the team decision when colours are close.
    public var opponentColor: String?
    /// How many moments to keep at the end of the game.
    public var photoCount = 100
    public var output: Output = .both
    public var kinds: Set<Kind> = Set(Kind.allCases)
    public var lens: Lens = .x2
    /// Marked playing area; nil = whole frame.
    public var court: CourtArea?
    public var clipBefore: Double = 3
    public var clipAfter: Double = 2
    /// Kept moments are at least this far apart.
    public var minGapSeconds: Double = 2.5
    /// Expected game length — paces candidate collection so the budget is not spent in the first quarter.
    public var expectedMinutes: Double = 60
    /// Candidates captured during the game (the best `photoCount` survive); default 3× the count.
    public var candidateBudget: Int?
    /// Keep the full-game recording after the clips are cut.
    public var keepFullRecording = false
    /// Close-ups made after the game: photos cropped around the player, clips that zoom in and out.
    public var smartZoom = true
    /// Team list (number + full name). In team mode the app reads every player's number, tags each moment
    /// with the player, gives every listed player a fair share of the photos and builds personal albums.
    public var roster: [RosterPlayer] = []
    /// Shown in messages and highlight titles, e.g. "נגד חולון".
    public var gameTitle: String?
    /// Hoop tapped at setup: "ball through the net" detection + preference for moments near the basket.
    public var hoop: HoopMark?
    /// The other basket (optional). `hoop` is the one we attack at the start; teams change ends at
    /// half-time, so baskets in each half are told apart by which hoop the ball went through.
    public var hoop2: HoopMark?
    /// Scoreboard boxes: score changes tell when (and for whom) a basket was scored.
    public var scoreboard: ScoreboardMark?

    /// Jersey numbers must be read during the game (one player, or a team with a roster).
    public var wantsJerseyNumbers: Bool { subject.number != nil || !roster.isEmpty }

    public func player(number: Int?) -> RosterPlayer? {
        number.flatMap { n in roster.first { $0.number == n } }
    }

    public init(subject: Subject) {
        self.subject = subject
    }

    public var effectiveCandidateBudget: Int { candidateBudget ?? max(photoCount * 3, photoCount + 20) }

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case invalid(String)
        public var description: String {
            if case let .invalid(m) = self { return m }
            return ""
        }
    }

    public func validate() throws {
        func check(_ ok: Bool, _ message: String) throws { if !ok { throw ValidationError.invalid(message) } }
        try check(LabColor(hex: subject.color) != nil, "subject colour must be #rrggbb, got \(subject.color)")
        if let o = opponentColor { try check(LabColor(hex: o) != nil, "opponent_color must be #rrggbb, got \(o)") }
        if let n = subject.number { try check((0...99).contains(n), "jersey number must be 0–99") }
        try check((1...2000).contains(photoCount), "photo_count must be 1–2000")
        try check(!kinds.isEmpty, "choose at least one kind of moment")
        try check(clipBefore >= 0 && clipAfter >= 0 && clipBefore + clipAfter > 0 && clipBefore + clipAfter <= 30,
                  "clip length must be between 0 and 30 s")
        try check(minGapSeconds >= 0, "min_gap_seconds must be >= 0")
        try check(expectedMinutes > 0, "expected_minutes must be > 0")
        try check(effectiveCandidateBudget >= photoCount, "candidate_budget must be >= photo_count")
        if let court { try check(court.isValid, "court needs at least 3 corners inside the frame") }
        try check(roster.count <= 30, "roster: at most 30 players")
        try check(roster.allSatisfy { (0...99).contains($0.number) }, "roster: jersey numbers must be 0–99")
        try check(Set(roster.map(\.number)).count == roster.count, "roster: each number once")
        try check(roster.allSatisfy { $0.name.count <= 60 }, "roster: name too long")
        try check((gameTitle?.count ?? 0) <= 60, "game_title too long")
        if let hoop { try check(hoop.isValid, "hoop mark must be inside the frame") }
        if let hoop2 { try check(hoop2.isValid, "second hoop mark must be inside the frame") }
        if let scoreboard { try check(scoreboard.isValid, "scoreboard boxes must be inside the frame") }
    }

    // MARK: - JSON

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case subject, opponentColor, photoCount, output, kinds, lens, court, clipBefore, clipAfter, minGapSeconds, expectedMinutes,
             candidateBudget, keepFullRecording, roster, gameTitle, hoop, hoop2, scoreboard, smartZoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subject = try c.decode(Subject.self, forKey: .subject)
        opponentColor = try c.decodeIfPresent(String.self, forKey: .opponentColor)
        photoCount = try c.decodeIfPresent(Int.self, forKey: .photoCount) ?? photoCount
        output = try c.decodeIfPresent(Output.self, forKey: .output) ?? output
        kinds = try c.decodeIfPresent(Set<Kind>.self, forKey: .kinds) ?? kinds
        lens = try c.decodeIfPresent(Lens.self, forKey: .lens) ?? lens
        court = try c.decodeIfPresent(CourtArea.self, forKey: .court)
        clipBefore = try c.decodeIfPresent(Double.self, forKey: .clipBefore) ?? clipBefore
        clipAfter = try c.decodeIfPresent(Double.self, forKey: .clipAfter) ?? clipAfter
        minGapSeconds = try c.decodeIfPresent(Double.self, forKey: .minGapSeconds) ?? minGapSeconds
        expectedMinutes = try c.decodeIfPresent(Double.self, forKey: .expectedMinutes) ?? expectedMinutes
        candidateBudget = try c.decodeIfPresent(Int.self, forKey: .candidateBudget)
        keepFullRecording = try c.decodeIfPresent(Bool.self, forKey: .keepFullRecording) ?? keepFullRecording
        smartZoom = try c.decodeIfPresent(Bool.self, forKey: .smartZoom) ?? smartZoom
        roster = try c.decodeIfPresent([RosterPlayer].self, forKey: .roster) ?? []
        gameTitle = try c.decodeIfPresent(String.self, forKey: .gameTitle)
        hoop = try c.decodeIfPresent(HoopMark.self, forKey: .hoop)
        hoop2 = try c.decodeIfPresent(HoopMark.self, forKey: .hoop2)
        scoreboard = try c.decodeIfPresent(ScoreboardMark.self, forKey: .scoreboard)
    }

    public static func load(from data: Data) throws -> MomentSettings {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let settings = try decoder.decode(MomentSettings.self, from: data)
        try settings.validate()
        return settings
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
