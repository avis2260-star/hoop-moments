import XCTest
@testable import Moments
import Trigger

final class SetupCheckTests: XCTestCase {
    private let settings = MomentSettings(subject: .team(color: "#f05121"))

    func testOrangeShirtIsGreenOthersGrey() {
        let a = person(x: 200), b = person(x: 600)
        let image = frame(people: [(a, "#f05121"), (b, "#1030c0")])
        let check = SetupCheck(settings: settings)
        let result = check.analyse(image, people: [a, b], at: 0, reader: nil)
        XCTAssertEqual(result.map(\.team), [true, false])
    }

    func testNumbersReadOnlyOnOurShirtsAndRemembered() {
        let a = person(x: 200), b = person(x: 600)
        let image = frame(people: [(a, "#f05121"), (b, "#1030c0")])
        let reader = FixedNumberReader([200: 7, 600: 12])
        let check = SetupCheck(settings: settings, window: 45)
        let result = check.analyse(image, people: [a, b], at: 10, reader: reader)
        XCTAssertEqual(reader.reads, 1, "the grey player is never read")
        XCTAssertEqual(result[0].number, 7)
        XCTAssertNil(result[1].number)
        XCTAssertEqual(check.seen(at: 20), [7])
        XCTAssertEqual(check.seen(at: 60), [], "forgotten after the window")
    }

    func testCloserToOpponentIsNotOurs() {
        var s = settings
        s.opponentColor = "#e06020"
        let check = SetupCheck(settings: s)
        XCTAssertFalse(check.isTeam(LabColor(hex: "#e06020")!))
        XCTAssertTrue(SetupCheck(settings: settings).isTeam(LabColor(hex: "#f05121")!))
    }

    func testReadsTakeTurnsBetweenFrames() {
        let ps = [person(x: 100), person(x: 350), person(x: 600)]
        let image = frame(people: ps.map { ($0, "#f05121") })
        let reader = FixedNumberReader([100: 4, 350: 5, 600: 6])
        let check = SetupCheck(settings: settings)
        check.readsPerFrame = 1
        for t in 0..<3 { _ = check.analyse(image, people: ps, at: Double(t), reader: reader) }
        XCTAssertEqual(check.seen(at: 3), [4, 5, 6])
    }
}
