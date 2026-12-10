import Capture
import Foundation
@testable import Moments
import Trigger
import XCTest

final class GameArchiveTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func moment(_ i: Int, number: Int) -> SavedMoment {
        SavedMoment(index: i, fileName: String(format: "%04d_jump.heic", i), mediaTime: Double(i), candidateTime: Double(i),
                    wallTime: "", reason: "jump", score: 0.5, roiName: nil, region: BoundingBox(x: 0.1, y: 0.1, width: 0.1, height: 0.2),
                    width: 10, height: 10, bytes: 1, tags: ["jump", RosterPlayer.tag(number)], subjectID: number)
    }

    /// A game folder exactly as the app leaves it (GameCurator.apply + summary.json + files).
    private func makeGame(_ name: String, output: MomentSettings.Output, summary: GameSummary?) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let moments = [moment(1, number: 13), moment(2, number: 7), moment(3, number: 13)]
        for m in moments { try Data([1]).write(to: dir.appendingPathComponent(m.fileName)) }
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.photoCount = 2
        s.minGapSeconds = 0
        s.output = output
        let plan = GameCurator.plan(moments, settings: s, recordingStart: 0)
        try GameCurator.apply(plan, settings: s, in: dir, fileSystem: DiskFileSystem())
        for c in plan.clips { try Data([1]).write(to: dir.appendingPathComponent(c.fileName)) }
        if let summary { try summary.jsonData().write(to: dir.appendingPathComponent(GameSummary.fileName)) }
        return dir
    }

    func testListsGamesNewestFirstWithTheirDetails() throws {
        let roster = [RosterPlayer(number: 13, name: "יואב כהן")]
        let date = try XCTUnwrap(GameArchive.folderDate("2026-12-01_18-00-05"))  // the summary's date wins
        let basket = BasketLinker.Basket(time: 5, side: .ours, points: 2)
        _ = try makeGame("2026-12-01_18-00-00", output: .photos,
                         summary: GameSummary(title: "נגד מכבי", date: date, roster: roster, baskets: [basket]))
        let clipsGame = try makeGame("2026-12-08_17-30-00", output: .both, summary: nil)
        try Data([1]).write(to: clipsGame.appendingPathComponent("highlight_13.mp4"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("2026-12-09_10-00-00"),  // unfinished: skipped
                                                withIntermediateDirectories: true)

        let games = GameArchive.list(root: root)
        XCTAssertEqual(games.map(\.id), ["2026-12-08_17-30-00", "2026-12-01_18-00-00"])
        let older = games[1]
        XCTAssertEqual(older.title, "נגד מכבי")
        XCTAssertEqual(older.date, date)
        XCTAssertEqual(older.roster, roster)
        XCTAssertEqual(older.ourBaskets, 1)
        XCTAssertEqual(older.photos.count, 2)
        XCTAssertTrue(older.clips.isEmpty)
        let newer = games[0]
        XCTAssertNil(newer.title)
        XCTAssertEqual(newer.date, GameArchive.folderDate("2026-12-08_17-30-00"))
        XCTAssertEqual(newer.clips.count, 2)
        XCTAssertEqual(newer.kept.count, 2)
        XCTAssertEqual(newer.highlights, [13: "highlight_13.mp4"])
        XCTAssertEqual(PlayerAlbum.make(moments: newer.kept, photosKept: true, clips: newer.clips, roster: roster).first?.moments.isEmpty, false)
    }

    func testClipsOnlyGameKeepsMomentsForAlbumsAndMissingFilesAreHidden() throws {
        let dir = try makeGame("2026-12-02_18-00-00", output: .clips, summary: nil)
        var game = try XCTUnwrap(GameArchive.load(dir))
        XCTAssertTrue(game.photos.isEmpty)
        XCTAssertEqual(game.kept.count, 2, "clips-only games still know which moments they came from")
        try FileManager.default.removeItem(at: dir.appendingPathComponent(game.clips[0]))
        game = try XCTUnwrap(GameArchive.load(dir))
        XCTAssertEqual(game.clips.count, 1)
        try GameArchive.delete(game)
        XCTAssertTrue(GameArchive.list(root: root).isEmpty)
    }
}

final class UnfinishedGameTests: XCTestCase {
    func testAnUnfinishedGameIsFoundAndRecovered() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unfinished-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var st = StorageService.Settings()
        st.reserveBytes = 0
        let storage = StorageService(root: root, settings: st)
        let session = try storage.beginSession()
        for i in 0..<6 {
            _ = try storage.save(CapturedImage(data: Data([UInt8(i + 1)]), fileExtension: "heic", timestamp: Double(i) * 20, width: 10, height: 10),
                                 for: MomentCandidate(timestamp: Double(i) * 20, reason: "jump", score: 0.5 + Double(i) / 100,
                                                      tags: ["jump"], subjectID: i))
        }
        // the app stopped here: no "finish game"
        XCTAssertEqual(GameArchive.unfinished(root: root, excluding: session.directory).count, 0, "the running game is not offered")
        let found = GameArchive.unfinished(root: root)
        XCTAssertEqual(found.map(\.moments), [6])
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.photoCount = 3
        s.minGapSeconds = 0
        s.output = .both
        let game = try XCTUnwrap(GameArchive.recover(found[0].directory, settings: s))
        XCTAssertEqual(game.photos.count, 3)
        XCTAssertTrue(game.clips.isEmpty)
        XCTAssertEqual(game.title, "שוחזר")
        XCTAssertTrue(GameArchive.unfinished(root: root).isEmpty)
        XCTAssertEqual(GameArchive.list(root: root).count, 1)
    }
}
