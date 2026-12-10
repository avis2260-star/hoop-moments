import Capture
import Foundation

/// A player's personal highlight video: their clips, best first when they don't all fit, played in
/// game order, trimmed around the moment, with a title (name + number) over the opening.
public struct HighlightPlan: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        /// Clip file in the game folder.
        public let clip: String
        /// Seconds into that clip.
        public let start: Double
        public let duration: Double
        /// A made basket: this part (seconds from the segment start) plays at half speed.
        public var slowMotion: ClosedRange<Double>? = nil
        /// Seconds this segment lasts in the video (slow motion makes it longer).
        public var playedDuration: Double {
            guard let s = slowMotion else { return duration }
            return duration + (s.upperBound - s.lowerBound) * (HighlightPlan.slowFactor - 1)
        }
    }

    /// Slow motion plays this many times slower.
    public static let slowFactor = 2.0

    public let title: String
    public let subtitle: String
    public let segments: [Segment]
    /// Seconds the title stays on screen (over the first segment).
    public let titleSeconds: Double
    /// Closing card over the last seconds, e.g. "2 סלים · 9 רגעים".
    public var endCard: String? = nil
    public var endCardSeconds = 2.5
    /// Background music (made by the app, no licence needed).
    public var music: HighlightMusic = .none
    public var duration: Double { segments.map(\.playedDuration).reduce(0, +) }
    /// File name for the finished video, e.g. "highlight_13.mp4".
    public let fileName: String
}

public enum HighlightMusic: String, Codable, CaseIterable, Sendable {
    case upbeat, calm, none

    public var label: String {
        switch self {
        case .upbeat: return "קצבית"
        case .calm: return "רגועה"
        case .none: return "בלי מוזיקה"
        }
    }
}

public enum HighlightPlanner {
    public struct Options: Equatable {
        public var maxSeconds = 60.0
        /// No segment is trimmed below this.
        public var minSegment = 3.0
        public var titleSeconds = 2.5
        public init() {}
    }

    /// - Parameters:
    ///   - album: the player's album (moments + clip names).
    ///   - clipBefore/clipAfter: how the clips were cut around each moment (from the settings).
    /// - Returns: nil when the player has no clips.
    public static func plan(_ album: PlayerAlbum, clipBefore: Double, clipAfter: Double, gameTitle: String?,
                            date: Date = Date(), music: HighlightMusic = .none, options: Options = Options()) -> HighlightPlan? {
        let clipSet = Set(album.clips)
        var items = album.moments.compactMap { m -> (SavedMoment, String)? in
            let clip = (m.fileName as NSString).deletingPathExtension + ".mov"
            return clipSet.contains(clip) ? (m, clip) : nil
        }
        guard !items.isEmpty else { return nil }
        let full = clipBefore + clipAfter
        // too many for the budget even at the minimum length: keep the best-scoring ones
        let fit = max(1, Int(options.maxSeconds / options.minSegment))
        if items.count > fit {
            items = Array(items.sorted { $0.0.score > $1.0.score }.prefix(fit))
        }
        items.sort { $0.0.mediaTime < $1.0.mediaTime }
        let per = min(full, max(options.minSegment, options.maxSeconds / Double(items.count)))
        // keep the moment inside the trimmed part: same before/after ratio as the clip
        let before = full > 0 ? per * clipBefore / full : 0
        let segments = items.map { m, clip -> HighlightPlan.Segment in
            var seg = HighlightPlan.Segment(clip: clip, start: max(0, clipBefore - before), duration: per)
            // a made basket: the shot in slow motion (from just before the moment until just after it)
            if m.isBasket {
                let at = clipBefore - seg.start  // the moment, seconds into the segment
                let lower = max(0, at - 1.0), upper = min(per, at + 0.4)
                if upper - lower >= 0.5 { seg.slowMotion = lower...upper }
            }
            return seg
        }
        var plan = HighlightPlan(title: album.player.name.isEmpty ? "#\(album.player.number)" : album.player.name,
                                 subtitle: subtitle(number: album.player.number, gameTitle: gameTitle, date: date),
                                 segments: segments, titleSeconds: options.titleSeconds,
                                 fileName: "highlight_\(album.player.number).mp4")
        plan.endCard = endCard(baskets: album.moments.filter(\.isBasket).count, moments: album.moments.count)
        plan.music = music
        return plan
    }

    static func endCard(baskets: Int, moments: Int) -> String {
        var parts: [String] = []
        if baskets > 0 { parts.append(baskets == 1 ? "סל אחד" : "\(baskets) סלים") }
        parts.append(moments == 1 ? "רגע אחד" : "\(moments) רגעים")
        return parts.joined(separator: " · ") + " 🏀"
    }

    static func subtitle(number: Int, gameTitle: String?, date: Date) -> String {
        var parts = ["#\(number)"]
        if let g = gameTitle?.trimmingCharacters(in: .whitespaces), !g.isEmpty { parts.append(g) }
        parts.append(ParentMessage.dateText(date))
        return parts.joined(separator: " · ")
    }
}

/// "Send to the parents": the message text, recipient and attachments for one player.
public struct ParentMessage: Equatable, Sendable {
    public let player: RosterPlayer
    /// Normalized phone number (digits, optional leading +), nil = share sheet without a recipient.
    public let recipient: String?
    public let text: String
    /// File names in the game folder, highlight video first.
    public let attachments: [String]

    /// - Parameters:
    ///   - highlight: file name of the player's highlight video, if made.
    ///   - maxPhotos: messages get heavy; the best photos only.
    public static func make(album: PlayerAlbum, highlight: String?, gameTitle: String?, date: Date = Date(),
                            maxPhotos: Int = 10) -> ParentMessage {
        let photos = album.photos.sorted { $0.score > $1.score }.prefix(maxPhotos).sorted { $0.mediaTime < $1.mediaTime }
        let firstName = album.player.name.split(separator: " ").first.map(String.init) ?? "#\(album.player.number)"
        var game = "מהמשחק"
        if let g = gameTitle?.trimmingCharacters(in: .whitespaces), !g.isEmpty { game += " \(g)" }
        var what: [String] = []
        let baskets = album.moments.filter(\.isBasket).count
        if !photos.isEmpty { what.append(photos.count == 1 ? "תמונה אחת" : "\(photos.count) תמונות") }
        if highlight != nil { what.append("סרטון רגעים") }
        else if !album.clips.isEmpty { what.append(album.clips.count == 1 ? "קליפ אחד" : "\(album.clips.count) קליפים") }
        let text = "שלום! הרגעים של \(firstName) (\(album.player.number)) \(game), \(dateText(date)) 🏀\n"
            + (what.isEmpty ? "" : what.joined(separator: " ו") + ".\n")
            + (baskets == 0 ? "" : (baskets == 1 ? "כולל סל אחד שקלע!\n" : "כולל \(baskets) סלים שקלע!\n"))
            + "צולם אוטומטית מהחצובה בצד המגרש."
        var files: [String] = []
        if let highlight { files.append(highlight) } else { files += album.clips.prefix(3) }
        files += photos.map(\.fileName)
        return ParentMessage(player: album.player, recipient: normalizePhone(album.player.parentPhone),
                             text: text, attachments: files)
    }

    /// Digits with an optional leading "+", 9–15 digits; otherwise nil.
    public static func normalizePhone(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter(\.isNumber)
        guard (9...15).contains(digits.count) else { return nil }
        return (trimmed.hasPrefix("+") ? "+" : "") + digits
    }

    static func dateText(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: date)
        return "\(c.day ?? 1).\(c.month ?? 1).\(c.year ?? 2000)"
    }
}
