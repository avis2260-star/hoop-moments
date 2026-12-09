import Capture
import Foundation
import XCTest
@testable import Moments

final class RosterTests: XCTestCase {
    private func moment(_ i: Int, t: Double, score: Double, number: Int?) -> SavedMoment {
        SavedMoment(index: i, fileName: String(format: "%04d_x.heic", i), mediaTime: t, candidateTime: t, wallTime: "",
                    reason: "jump", score: score, roiName: nil, region: nil, width: 1, height: 1, bytes: 1,
                    tags: ["jump"] + (number.map { [RosterPlayer.tag($0)] } ?? []), subjectID: number ?? 99)
    }

    func testSettingsRoundTripAndValidation() throws {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.roster = [RosterPlayer(number: 13, name: "יואב כהן"), RosterPlayer(number: 7, name: "דנה לוי")]
        let back = try MomentSettings.load(from: s.jsonData())
        XCTAssertEqual(back.roster, s.roster)
        XCTAssertTrue(back.wantsJerseyNumbers)
        XCTAssertEqual(back.player(number: 7)?.name, "דנה לוי")
        XCTAssertNil(back.player(number: 5))
        XCTAssertFalse(MomentSettings(subject: .team(color: "#f05121")).wantsJerseyNumbers)

        s.roster.append(RosterPlayer(number: 13, name: "כפול"))
        XCTAssertThrowsError(try s.validate(), "duplicate number")
        s.roster = [RosterPlayer(number: 120, name: "x")]
        XCTAssertThrowsError(try s.validate())
    }

    func testEveryRosterPlayerGetsAShare() {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.photoCount = 10
        s.minGapSeconds = 0
        s.roster = [RosterPlayer(number: 13, name: "א"), RosterPlayer(number: 7, name: "ב"), RosterPlayer(number: 4, name: "ג")]
        // the star (#13) has the 20 best moments; #7 and #4 only weak ones
        var moments = (0..<20).map { moment($0 + 1, t: Double($0) * 10, score: 0.9 - Double($0) * 0.001, number: 13) }
        moments += (0..<3).map { moment(100 + $0, t: 1000 + Double($0) * 10, score: 0.3, number: 7) }
        moments += (0..<3).map { moment(200 + $0, t: 2000 + Double($0) * 10, score: 0.2, number: 4) }
        let plan = GameCurator.plan(moments, settings: s, segmentSeconds: 10_000)
        XCTAssertEqual(plan.kept.count, 10)
        let per = Dictionary(grouping: plan.kept, by: { $0.jerseyNumber ?? -1 }).mapValues(\.count)
        XCTAssertEqual(per[4], 1, "the weakest player still gets the minimum (10 / (2×3) = 1)")
        XCTAssertEqual(per[7], 3, "slots left after #13's cap go to the next best")
        XCTAssertEqual(per[13], 6, "subject cap max(6, 10/5) keeps variety")
    }

    func testAlbums() {
        let roster = [RosterPlayer(number: 13, name: "יואב כהן"), RosterPlayer(number: 7, name: "דנה לוי")]
        let kept = [moment(1, t: 1, score: 1, number: 13), moment(2, t: 5, score: 1, number: 13),
                    moment(3, t: 9, score: 1, number: nil), moment(4, t: 12, score: 1, number: 22)]
        let albums = PlayerAlbum.make(moments: kept, photosKept: true, clips: ["0001_x.mov"], roster: roster)
        XCTAssertEqual(albums.map(\.player.number), [13, 7], "roster order")
        XCTAssertEqual(albums[0].photos.map(\.index), [1, 2])
        XCTAssertEqual(albums[0].clips, ["0001_x.mov"])
        XCTAssertTrue(albums[1].isEmpty)
        XCTAssertEqual(PlayerAlbum.unidentified(kept, roster: roster).map(\.index), [3, 4])
        XCTAssertEqual(albums[0].player.displayName, "יואב כהן · 13")
        let clipsOnly = PlayerAlbum.make(moments: kept, photosKept: false, clips: ["0002_x.mov"], roster: roster)
        XCTAssertTrue(clipsOnly[0].photos.isEmpty)
        XCTAssertEqual(clipsOnly[0].clips, ["0002_x.mov"])
    }
}

final class LabHexTests: XCTestCase {
    func testHexRoundTrip() {
        for hex in ["#f05121", "#1f4fa0", "#151515", "#f0f0f0", "#753519", "#000000", "#ffffff"] {
            XCTAssertEqual(LabColor(hex: hex)?.hex, hex)
        }
    }
}
