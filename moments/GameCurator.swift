import Capture
import Foundation

/// End of the game: picks the moments to keep from everything captured, plans the clips, and applies it
/// (deletes the rest, writes `selection.json`). No user action needed.
public enum GameCurator {
    public struct ClipRequest: Equatable, Codable, Sendable {
        public let momentIndex: Int
        public let fileName: String
        /// Seconds from the start of the game recording.
        public let start: Double
        public let duration: Double
    }

    public struct Plan: Equatable {
        public var kept: [SavedMoment]
        public var removed: [SavedMoment]
        public var clips: [ClipRequest]
    }

    /// - Parameters:
    ///   - recordingStart: media time of the recording's first frame (nil = no recording → no clips).
    ///   - recordingDuration: its length in seconds.
    public static func plan(_ moments: [SavedMoment], settings: MomentSettings, segmentSeconds: Double = 300,
                            recordingStart: Double? = nil, recordingDuration: Double? = nil) -> Plan {
        let count = settings.photoCount
        guard !moments.isEmpty else { return Plan(kept: [], removed: [], clips: []) }
        let t0 = moments.map(\.mediaTime).min()!, t1 = moments.map(\.mediaTime).max()!
        let segments = max(1, Int(((t1 - t0 + 1e-6) / segmentSeconds).rounded(.up)))
        let segmentCap = max(2, Int((Double(count) / Double(segments) * 2.5).rounded(.up)))
        // identity: the read jersey number when known (survives lost tracks), else the track
        func subject(_ m: SavedMoment) -> Int? { m.jerseyNumber ?? m.subjectID.map { 1000 + $0 } }
        let subjects = Set(moments.compactMap(subject)).count
        let teamMode = settings.subject.number == nil
        // variety between players in team mode; one player = no cap
        let subjectCap = teamMode && subjects > 1 ? max(6, count / 5) : Int.max

        var kept: [SavedMoment] = []
        var perSegment: [Int: Int] = [:]
        var perSubject: [Int: Int] = [:]
        let ranked = moments.sorted(by: { ($0.score, -$0.mediaTime) > ($1.score, -$1.mediaTime) })
        func tryKeep(_ m: SavedMoment, caps: Bool = true) -> Bool {
            if kept.count >= count || kept.contains(where: { $0.index == m.index }) { return false }
            let seg = Int((m.mediaTime - t0) / segmentSeconds)
            if caps && perSegment[seg, default: 0] >= segmentCap { return false }
            if caps, let s = subject(m), perSubject[s, default: 0] >= subjectCap { return false }
            if kept.contains(where: { abs($0.mediaTime - m.mediaTime) < settings.minGapSeconds }) { return false }
            kept.append(m)
            perSegment[seg, default: 0] += 1
            if let s = subject(m) { perSubject[s, default: 0] += 1 }
            return true
        }
        // marked by hand during the game: always
        for m in ranked where m.isManual { _ = tryKeep(m, caps: false) }
        // our baskets first (marked by BasketLinker), up to half of the count
        var basketsKept = 0
        for m in ranked where m.isBasket && basketsKept < max(1, count / 2) {
            if tryKeep(m, caps: false) { basketsKept += 1 }
        }
        // roster: then every listed player gets their best few moments, then the rest by score
        if teamMode && !settings.roster.isEmpty {
            let minimum = max(1, min(5, count / (2 * settings.roster.count)))
            for player in settings.roster {
                var got = 0
                for m in ranked where m.jerseyNumber == player.number {
                    if got >= minimum { break }
                    if tryKeep(m) { got += 1 }
                }
            }
        }
        for m in ranked {
            if kept.count >= count { break }
            _ = tryKeep(m)
        }
        kept.sort { $0.mediaTime < $1.mediaTime }
        let keptIndexes = Set(kept.map(\.index))
        let removed = moments.filter { !keptIndexes.contains($0.index) }

        var clips: [ClipRequest] = []
        if settings.output.wantsClips, let start = recordingStart {
            let end = recordingDuration ?? .infinity
            for m in kept {
                let a = max(0, m.mediaTime - start - settings.clipBefore)
                let b = min(end, m.mediaTime - start + settings.clipAfter)
                guard b - a >= 0.5 else { continue }  // moment outside the recording
                let stem = (m.fileName as NSString).deletingPathExtension
                clips.append(ClipRequest(momentIndex: m.index, fileName: stem + ".mov", start: a, duration: b - a))
            }
        }
        return Plan(kept: kept, removed: removed, clips: clips)
    }

    public struct Selection: Codable, Equatable {
        public let photos: [SavedMoment]
        public let clips: [ClipRequest]
        /// Every kept moment, also when only clips are wanted (per-player albums of past games).
        public var kept: [SavedMoment]?
    }

    /// Deletes the stills that were not kept (or all stills when only clips are wanted) and writes
    /// `selection.json`. Returns the files that could not be deleted (reported, not fatal).
    @discardableResult
    public static func apply(_ plan: Plan, settings: MomentSettings, in directory: URL, fileSystem: FileSystem) throws -> [String] {
        var failures: [String] = []
        let toDelete = settings.output.wantsPhotos ? plan.removed : plan.removed + plan.kept
        for m in toDelete {
            do { try fileSystem.removeItem(at: directory.appendingPathComponent(m.fileName)) } catch { failures.append(m.fileName) }
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let selection = Selection(photos: settings.output.wantsPhotos ? plan.kept : [], clips: plan.clips, kept: plan.kept)
        do {
            try fileSystem.write(try encoder.encode(selection), to: directory.appendingPathComponent("selection.json"))
        } catch {
            throw CaptureError.storageWriteFailed("selection.json: \(error)")
        }
        return failures
    }
}
