import Foundation
@testable import Moments
import Trigger
import XCTest

final class TwoHoopsTests: XCTestCase {
    func testWithoutAPressTheEndsChangeAtHalfTime() {
        var e = GameEvents()
        e.nets = [100, 2500]    // first-half hoop
        e.nets2 = [200, 2600]   // the other hoop
        let b = BasketLinker.baskets(from: e, twoHoops: true, halfTime: 2000)
        XCTAssertEqual(b.map(\.time), [100, 200, 2500, 2600])
        XCTAssertEqual(b.map(\.side), [.ours, .theirs, .theirs, .ours], "after half-time we attack the other hoop")
    }

    func testPressedChangeOfEndsWins() {
        var e = GameEvents()
        e.nets = [100, 1900]
        e.nets2 = [1950]
        e.sideSwaps = [1800]  // the real half-time was earlier than the middle of the recording
        let b = BasketLinker.baskets(from: e, twoHoops: true, halfTime: 2000)
        XCTAssertEqual(b.map(\.side), [.ours, .theirs, .ours])
        XCTAssertEqual(e.attackedHoop(at: 1799, halfTime: 2000), 0)
        XCTAssertEqual(e.attackedHoop(at: 1801, halfTime: 2000), 1)
    }

    func testOneHoopKeepsTheOldBehaviour() {
        var e = GameEvents()
        e.nets = [100]
        XCTAssertEqual(BasketLinker.baskets(from: e).map(\.side), [.unknown])
    }

    func testScoreboardStillDecidesAndUsesEitherNetForTheTime() {
        var e = GameEvents()
        e.nets2 = [97.5]
        e.scores = [ScoreTracker.Change(time: 100, side: .ours, points: 2, score: 2)]
        let b = BasketLinker.baskets(from: e, twoHoops: true, halfTime: 2000)
        XCTAssertEqual(b.first?.side, .ours)
        XCTAssertEqual(b.first?.time, 97.5, "the exact time from the other hoop's net")
    }

    func testSettingsAndOldEventFilesDecode() throws {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.hoop = HoopMark(center: Point(x: 0.2, y: 0.3), width: 0.03)
        s.hoop2 = HoopMark(center: Point(x: 0.8, y: 0.3), width: 0.03)
        XCTAssertEqual(s.eventROIs().map(\.name), ["hoop", "hoop2"])
        let back = try MomentSettings.load(from: JSONEncoder().encode(s))
        XCTAssertEqual(back.hoop2, s.hoop2)
        let old = try JSONDecoder().decode(GameEvents.self, from: Data(#"{"nets":[1],"scores":[]}"#.utf8))
        XCTAssertEqual(old.nets, [1])
        XCTAssertTrue(old.nets2.isEmpty && old.sideSwaps.isEmpty)
    }
}
