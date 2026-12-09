import Capture
import Foundation

/// A player on the team list: jersey number + full name. Kept only on the phone (names of minors).
public struct RosterPlayer: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var number: Int
    public var name: String
    /// Parent's phone for "send to the parents" (optional, stays on the phone).
    public var parentPhone: String?
    public var id: Int { number }

    public init(number: Int, name: String, parentPhone: String? = nil) {
        self.number = number
        self.name = name
        self.parentPhone = parentPhone
    }

    /// Tag written on a moment whose player's number was read during the game.
    public static func tag(_ number: Int) -> String { "number:\(number)" }

    /// "יואב כהן · 13"
    public var displayName: String { name.isEmpty ? "#\(number)" : "\(name) · \(number)" }
}

extension SavedMoment {
    /// Jersey number read on device for the player in this moment, if any.
    public var jerseyNumber: Int? {
        tags.lazy.compactMap { $0.hasPrefix("number:") ? Int($0.dropFirst(7)) : nil }.first
    }
}

/// End-of-game "personal album" per player on the roster: their photos and clips, by name.
public struct PlayerAlbum: Equatable, Sendable, Identifiable {
    public let player: RosterPlayer
    /// Every kept moment of this player (also when only clips are kept) — for the highlight video.
    public let moments: [SavedMoment]
    public let photos: [SavedMoment]
    /// Clip file names (same stem as the photo of the moment).
    public let clips: [String]
    public var id: Int { player.number }
    public var isEmpty: Bool { photos.isEmpty && clips.isEmpty }

    /// Albums in roster order (players without moments included, so the UI can say "no moments").
    /// `moments` = every kept moment (also when only clips are kept), `clips` = exported clip file names.
    public static func make(moments: [SavedMoment], photosKept: Bool, clips: [String], roster: [RosterPlayer]) -> [PlayerAlbum] {
        let clipSet = Set(clips)
        return roster.map { player in
            let mine = moments.filter { $0.jerseyNumber == player.number }
            let clipNames = mine.map { ($0.fileName as NSString).deletingPathExtension + ".mov" }.filter(clipSet.contains)
            return PlayerAlbum(player: player, moments: mine, photos: photosKept ? mine : [], clips: clipNames)
        }
    }

    /// Moments whose player was not identified (number not readable) — the "whole team" album.
    public static func unidentified(_ moments: [SavedMoment], roster: [RosterPlayer]) -> [SavedMoment] {
        let numbers = Set(roster.map(\.number))
        return moments.filter { m in m.jerseyNumber.map { !numbers.contains($0) } ?? true }
    }
}
