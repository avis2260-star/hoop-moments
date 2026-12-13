import Capture
import Foundation

/// What a finished game folder says about itself (`summary.json`, written when the game ends).
public struct GameSummary: Codable, Equatable {
    public var title: String?
    public var date: Date
    public var roster: [RosterPlayer]
    public var baskets: [BasketLinker.Basket]

    public init(title: String?, date: Date, roster: [RosterPlayer], baskets: [BasketLinker.Basket]) {
        self.title = title
        self.date = date
        self.roster = roster
        self.baskets = baskets
    }

    public static let fileName = "summary.json"

    public func jsonData() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    public static func load(from data: Data) throws -> GameSummary {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(GameSummary.self, from: data)
    }
}

/// A finished game on the phone, read back from its folder.
public struct ArchivedGame: Identifiable, Equatable {
    public var id: String { directory.lastPathComponent }
    public let directory: URL
    public let date: Date
    public let title: String?
    /// Kept photos whose files still exist.
    public let photos: [SavedMoment]
    /// Clip files that exist.
    public let clips: [String]
    /// Every kept moment (also for clips-only games) — for per-player albums.
    public let kept: [SavedMoment]
    public let roster: [RosterPlayer]
    public let baskets: [BasketLinker.Basket]
    /// Highlight videos already made: player number → file name.
    public let highlights: [Int: String]

    public var isEmpty: Bool { photos.isEmpty && clips.isEmpty }
    public var ourBaskets: Int { baskets.filter { $0.side != .theirs }.count }
}

/// Lists, opens and deletes finished games (folders under the storage root that have `selection.json`).
public enum GameArchive {
    public static func list(root: URL) -> [ArchivedGame] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        return dirs.compactMap(load).sorted { $0.date > $1.date }
    }

    public static func load(_ directory: URL) -> ArchivedGame? {
        let fm = FileManager.default
        let selectionURL = directory.appendingPathComponent("selection.json")
        guard let data = fm.contents(atPath: selectionURL.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let selection = try? decoder.decode(GameCurator.Selection.self, from: data) else { return nil }
        let summary = fm.contents(atPath: directory.appendingPathComponent(GameSummary.fileName).path)
            .flatMap { try? GameSummary.load(from: $0) }
        let exists = { (name: String) in fm.fileExists(atPath: directory.appendingPathComponent(name).path) }
        var highlights: [Int: String] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] {
            guard name.hasPrefix("highlight_"), name.hasSuffix(".mp4"),
                  let n = Int(name.dropFirst("highlight_".count).dropLast(".mp4".count)) else { continue }
            highlights[n] = name
        }
        return ArchivedGame(directory: directory,
                            date: summary?.date ?? folderDate(directory.lastPathComponent) ?? Date.distantPast,
                            title: summary?.title,
                            photos: selection.photos.filter { exists($0.fileName) },
                            clips: selection.clips.map(\.fileName).filter(exists),
                            kept: PlayerCorrections.load(from: directory).apply(selection.kept ?? selection.photos),
                            roster: summary?.roster ?? [],
                            baskets: summary?.baskets ?? [],
                            highlights: highlights)
    }

    public static func delete(_ game: ArchivedGame) throws {
        try FileManager.default.removeItem(at: game.directory)
    }

    /// Folder names start with "yyyy-MM-dd_HH-mm-ss" (local time).
    public static func folderDate(_ name: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.date(from: String(name.prefix(19)))
    }
}

// MARK: - Games that never finished (app closed, battery died)

extension GameArchive {
    /// Game folders with saved moments but no selection (the app stopped before "finish game").
    public static func unfinished(root: URL, excluding current: URL? = nil) -> [(directory: URL, moments: Int)] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return dirs.compactMap { dir in
            guard dir.standardizedFileURL != current?.standardizedFileURL,
                  !fm.fileExists(atPath: dir.appendingPathComponent("selection.json").path),
                  let moments = try? StorageService.readManifest(in: dir), !moments.isEmpty else { return nil }
            return (dir, moments.count)
        }
        .sorted { $0.directory.lastPathComponent > $1.directory.lastPathComponent }
    }

    /// Chooses the best photos of an unfinished game with these settings (photos only: an unfinished
    /// recording cannot be cut) and makes it a normal finished game.
    @discardableResult
    public static func recover(_ directory: URL, settings: MomentSettings) throws -> ArchivedGame? {
        let saved = try StorageService.readManifest(in: directory)
        var s = settings
        s.output = .photos
        let plan = GameCurator.plan(saved, settings: s)
        try GameCurator.apply(plan, settings: s, in: directory, fileSystem: DiskFileSystem())
        let date = folderDate(directory.lastPathComponent) ?? Date()
        let summary = GameSummary(title: (settings.gameTitle.map { $0 + " · " } ?? "") + "שוחזר", date: date,
                                  roster: settings.roster, baskets: [])
        try summary.jsonData().write(to: directory.appendingPathComponent(GameSummary.fileName))
        return load(directory)
    }
}
