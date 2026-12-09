import Capture
import Foundation
import XCTest
@testable import Moments

final class HighlightsTests: XCTestCase {
    private let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 9).date!

    private func moment(_ i: Int, t: Double, score: Double) -> SavedMoment {
        SavedMoment(index: i, fileName: String(format: "%04d_x.heic", i), mediaTime: t, candidateTime: t, wallTime: "",
                    reason: "jump", score: score, roiName: nil, region: nil, width: 1, height: 1, bytes: 1,
                    tags: ["jump", RosterPlayer.tag(13)], subjectID: 1)
    }

    private func album(_ n: Int, clips: Bool = true, photos: Bool = true, phone: String? = "050-123-4567") -> PlayerAlbum {
        let ms = (0..<n).map { moment($0 + 1, t: Double($0) * 60, score: Double($0 % 5) / 5) }
        return PlayerAlbum.make(moments: ms, photosKept: photos,
                                clips: clips ? ms.map { ($0.fileName as NSString).deletingPathExtension + ".mov" } : [],
                                roster: [RosterPlayer(number: 13, name: "יואב כהן", parentPhone: phone)])[0]
    }

    func testFewClipsKeepFullLengthInGameOrder() throws {
        let plan = try XCTUnwrap(HighlightPlanner.plan(album(4), clipBefore: 3, clipAfter: 2, gameTitle: "נגד חולון", date: date))
        XCTAssertEqual(plan.segments.map(\.clip), ["0001_x.mov", "0002_x.mov", "0003_x.mov", "0004_x.mov"])
        XCTAssertEqual(plan.segments.map(\.duration), [5, 5, 5, 5])
        XCTAssertEqual(plan.segments[0].start, 0)
        XCTAssertEqual(plan.title, "יואב כהן")
        XCTAssertEqual(plan.subtitle, "#13 · נגד חולון · 9.12.2026")
        XCTAssertEqual(plan.fileName, "highlight_13.mp4")
    }

    func testManyClipsAreTrimmedAroundTheMomentAndFitTheBudget() throws {
        let plan = try XCTUnwrap(HighlightPlanner.plan(album(15), clipBefore: 3, clipAfter: 2, gameTitle: nil, date: date))
        XCTAssertEqual(plan.segments.count, 15)
        XCTAssertEqual(plan.duration, 60, accuracy: 1e-9)
        XCTAssertEqual(plan.segments[0].duration, 4, accuracy: 1e-9)
        XCTAssertEqual(plan.segments[0].start, 3 - 4 * 0.6, accuracy: 1e-9, "moment stays inside: 60% before, 40% after")
    }

    func testTooManyClipsKeepsTheBest() throws {
        let a = album(40)
        let plan = try XCTUnwrap(HighlightPlanner.plan(a, clipBefore: 3, clipAfter: 2, gameTitle: nil, date: date))
        XCTAssertEqual(plan.segments.count, 20, "60 s / 3 s minimum")
        let chosen = Set(plan.segments.map(\.clip))
        let worst = a.moments.filter { $0.score == 0 }.map { ($0.fileName as NSString).deletingPathExtension + ".mov" }
        XCTAssertTrue(chosen.isDisjoint(with: worst), "zero-score moments dropped first")
        XCTAssertEqual(plan.segments.map(\.clip), plan.segments.map(\.clip).sorted(), "game order")
    }

    func testNoClipsNoHighlight() {
        XCTAssertNil(HighlightPlanner.plan(album(3, clips: false), clipBefore: 3, clipAfter: 2, gameTitle: nil))
    }

    func testParentMessage() {
        let m = ParentMessage.make(album: album(14), highlight: "highlight_13.mp4", gameTitle: "נגד חולון", date: date)
        XCTAssertEqual(m.recipient, "0501234567")
        XCTAssertTrue(m.text.contains("יואב (13) מהמשחק נגד חולון, 9.12.2026"))
        XCTAssertTrue(m.text.contains("10 תמונות וסרטון רגעים"))
        XCTAssertEqual(m.attachments.first, "highlight_13.mp4")
        XCTAssertEqual(m.attachments.count, 11, "highlight + best 10 photos")

        let noPhone = ParentMessage.make(album: album(1, phone: "12"), highlight: nil, gameTitle: nil, date: date)
        XCTAssertNil(noPhone.recipient, "invalid number -> share sheet")
        XCTAssertTrue(noPhone.text.contains("תמונה אחת וקליפ אחד"))
        XCTAssertEqual(noPhone.attachments, ["0001_x.mov", "0001_x.heic"])
        XCTAssertEqual(ParentMessage.normalizePhone("+972 50 123 4567"), "+972501234567")
    }

    func testRosterPhoneAndGameTitleRoundTrip() throws {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.roster = [RosterPlayer(number: 13, name: "יואב כהן", parentPhone: "0501234567"), RosterPlayer(number: 7, name: "דנה")]
        s.gameTitle = "נגד חולון"
        let back = try MomentSettings.load(from: s.jsonData())
        XCTAssertEqual(back.roster, s.roster)
        XCTAssertEqual(back.gameTitle, "נגד חולון")
        let old = try MomentSettings.load(from: Data(##"{"subject": {"team": {"color": "#f05121"}}, "roster": [{"number": 4, "name": "x"}]}"##.utf8))
        XCTAssertNil(old.roster[0].parentPhone, "older files without phones still load")
    }
}
