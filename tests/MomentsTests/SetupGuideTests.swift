import XCTest
@testable import Moments

final class SetupGuideTests: XCTestCase {
    func testTeamGuideWithDefaultLens() {
        let g = SetupGuide(settings: MomentSettings(subject: .team(color: "#f05121")))
        XCTAssertEqual(g.tips.map(\.id), ["place", "height", "lens", "frame", "stable", "power"])
        XCTAssertTrue(g.tips.first { $0.id == "lens" }!.title.contains("2x"))
        XCTAssertTrue(g.reminder.contains("2x"))
        XCTAssertTrue(g.checklist.contains { $0.contains("2x") })
        XCTAssertTrue(g.tips.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty && !$0.symbol.isEmpty })
        XCTAssertTrue(g.tips.last!.body.contains("ג'יגה"), "clips -> storage advice")
    }

    func testPlayerModeAddsNumberTip() {
        var s = MomentSettings(subject: .player(color: "#f05121", number: 13))
        s.lens = .x4
        s.output = .photos
        let g = SetupGuide(settings: s)
        let number = g.tips.first { $0.id == "number" }
        XCTAssertNotNil(number)
        XCTAssertTrue(number!.body.contains("13"))
        XCTAssertTrue(g.tips.first { $0.id == "lens" }!.title.contains("4x"))
        XCTAssertFalse(g.tips.last!.body.contains("ג'יגה"), "photos only: no recording-size advice")
    }

    func testLensSettingRoundTripsAndDefaults() throws {
        XCTAssertEqual(try MomentSettings.load(from: Data(##"{"subject": {"team": {"color": "#f05121"}}}"##.utf8)).lens, .x2)
        let s = try MomentSettings.load(from: Data(##"{"subject": {"team": {"color": "#f05121"}}, "lens": "4x"}"##.utf8))
        XCTAssertEqual(s.lens, .x4)
        XCTAssertEqual(s.lens.zoom, 4)
    }
}
