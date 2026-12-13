import Capture
import Foundation

/// "מי זה?": the parent's corrections of who is in a moment, kept beside the game (`corrections.json`),
/// keyed by the moment's file stem so the photo and its clip move together. Applied whenever the game
/// is opened; the original selection is never rewritten. Also the record a later "learn from corrections"
/// step will read.
public struct PlayerCorrections: Codable, Equatable, Sendable {
    public static let fileName = "corrections.json"
    /// "Not one of ours / nobody in particular": the moment goes to the whole-team album.
    public static let nobody = -1

    /// stem → jersey number (or `nobody`).
    public var byStem: [String: Int] = [:]

    public init(byStem: [String: Int] = [:]) {
        self.byStem = byStem
    }

    public static func stem(_ fileName: String) -> String {
        (fileName as NSString).deletingPathExtension.replacingOccurrences(of: "_full", with: "")
    }

    public mutating func set(_ number: Int?, for fileName: String) {
        byStem[Self.stem(fileName)] = number ?? Self.nobody
    }

    public func apply(_ moments: [SavedMoment]) -> [SavedMoment] {
        moments.map { m in
            guard let n = byStem[Self.stem(m.fileName)] else { return m }
            return m.withJerseyNumber(n == Self.nobody ? nil : n)
        }
    }

    public static func load(from directory: URL) -> PlayerCorrections {
        guard let data = FileManager.default.contents(atPath: directory.appendingPathComponent(fileName).path),
              let c = try? JSONDecoder().decode(PlayerCorrections.self, from: data) else { return PlayerCorrections() }
        return c
    }

    public func save(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

extension SavedMoment {
    /// The same moment with its player replaced (nil = no player).
    public func withJerseyNumber(_ number: Int?) -> SavedMoment {
        var tags = self.tags.filter { !$0.hasPrefix("number:") }
        if let number { tags.append(RosterPlayer.tag(number)) }
        return SavedMoment(index: index, fileName: fileName, mediaTime: mediaTime, candidateTime: candidateTime,
                           wallTime: wallTime, reason: reason, score: score, roiName: roiName, region: region,
                           width: width, height: height, bytes: bytes, tags: tags, subjectID: subjectID)
    }
}
