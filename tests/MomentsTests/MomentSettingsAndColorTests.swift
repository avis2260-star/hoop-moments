import Foundation
import XCTest
@testable import Moments
import Trigger

final class MomentSettingsTests: XCTestCase {
    func testDecodeWithDefaults() throws {
        let s = try MomentSettings.load(from: Data(##"{"subject": {"team": {"color": "#f05121"}}}"##.utf8))
        XCTAssertEqual(s.subject, .team(color: "#f05121"))
        XCTAssertEqual(s.photoCount, 100)
        XCTAssertEqual(s.output, .both)
        XCTAssertEqual(s.kinds, Set(MomentSettings.Kind.allCases))
        XCTAssertEqual(s.effectiveCandidateBudget, 300)
    }

    func testPlayerSettingsRoundTrip() throws {
        var s = MomentSettings(subject: .player(color: "#f05121", number: 13))
        s.photoCount = 40
        s.output = .clips
        s.kinds = [.jump, .armsUp]
        s.opponentColor = "#1f4fa0"
        let back = try MomentSettings.load(from: s.jsonData())
        XCTAssertEqual(back, s)
        let json = String(decoding: try s.jsonData(), as: UTF8.self)
        XCTAssertTrue(json.contains("\"photo_count\""), json)
        XCTAssertTrue(json.contains("\"arms_up\""), json)
    }

    func testValidation() {
        func invalid(_ edit: (inout MomentSettings) -> Void) {
            var s = MomentSettings(subject: .team(color: "#f05121"))
            edit(&s)
            XCTAssertThrowsError(try s.validate())
        }
        invalid { $0.subject = .team(color: "orange") }
        invalid { $0.subject = .player(color: "#f05121", number: 120) }
        invalid { $0.photoCount = 0 }
        invalid { $0.kinds = [] }
        invalid { $0.clipBefore = 0; $0.clipAfter = 0 }
        invalid { $0.clipBefore = 25; $0.clipAfter = 10 }
        invalid { $0.candidateBudget = 10 }
        invalid { $0.opponentColor = "#12" }
    }
}

final class JerseyColorTests: XCTestCase {
    func testLabReferenceValues() throws {
        let white = try XCTUnwrap(LabColor(hex: "#ffffff"))
        XCTAssertEqual(white.l, 100, accuracy: 0.1)
        XCTAssertEqual(white.chroma, 0, accuracy: 0.1)
        let red = try XCTUnwrap(LabColor(hex: "#ff0000"))
        XCTAssertEqual(red.l, 53.2, accuracy: 0.3)
        XCTAssertEqual(red.a, 80.1, accuracy: 0.3)
        XCTAssertEqual(red.b, 67.2, accuracy: 0.3)
        XCTAssertNil(LabColor(hex: "#12345"))
    }

    func testTeamDistanceSurvivesCameraExposure() throws {
        let orange = LabColor(hex: "#f05121")!, black = LabColor(hex: "#151515")!, white = LabColor(hex: "#f0f0f0")!
        XCTAssertLessThan(LabColor(hex: "#753519")!.teamDistance(to: orange), 10, "GoPro rendering of the orange shirt")
        XCTAssertLessThan(LabColor(hex: "#612b17")!.teamDistance(to: orange), 10)
        XCTAssertLessThan(LabColor(hex: "#2c2e35")!.teamDistance(to: black), 22)
        XCTAssertGreaterThan(black.teamDistance(to: orange), 22)
        XCTAssertGreaterThan(LabColor(hex: "#1f4fa0")!.teamDistance(to: orange), 50, "blue vs orange")
        XCTAssertGreaterThan(LabColor(hex: "#e6c619")!.teamDistance(to: orange), 22, "yellow vs orange")
        XCTAssertGreaterThan(white.teamDistance(to: black), 22)
    }

    func testJerseySampleIgnoresNumberAndShadow() throws {
        let p = person(x: 150)
        var f = frame(width: 300, height: 400, people: [(p, "#753519")])
        // white number + dark shadow on part of the torso
        for y in 160..<175 { for x in 144..<156 { let i = (y * 300 + x) * 4; f.pixels[i] = 240; f.pixels[i + 1] = 240; f.pixels[i + 2] = 240 } }
        for y in 180..<192 { for x in 150..<165 { let i = (y * 300 + x) * 4; f.pixels[i] = 10; f.pixels[i + 1] = 10; f.pixels[i + 2] = 10 } }
        let lab = try XCTUnwrap(JerseySampler.sample(f, person: p))
        XCTAssertLessThan(lab.teamDistance(to: LabColor(hex: "#f05121")!), 12)
    }

    func testFallbackToBoxBandWithoutJoints() throws {
        var p = person(x: 150)
        p.keypoints = [:]
        let f = frame(width: 300, height: 400, people: [(p, "#1f4fa0")])
        let lab = try XCTUnwrap(JerseySampler.sample(f, person: p))
        XCTAssertLessThan(lab.teamDistance(to: LabColor(hex: "#1f4fa0")!), 5)
    }

    func testGreyFrameIsNotSampled() {
        let gray = ImageFrame(width: 100, height: 100, color: .gray(9), format: .gray8)
        XCTAssertNil(JerseySampler.sample(gray, person: person(x: 50, top: 0, h: 90)))
    }
}

final class PersonTrackerTests: XCTestCase {
    func testStableIdsWhilePeopleMove() {
        let tracker = PersonTracker()
        var first: [Int] = []
        for i in 0..<20 {
            let a = person(x: 100 + Double(i) * 6), b = person(x: 500 - Double(i) * 6)
            let ids = tracker.update([a, b]).ids
            if i == 0 { first = ids } else { XCTAssertEqual(ids, first, "frame \(i)") }
        }
        XCTAssertEqual(Set(first).count, 2)
    }

    func testFastCutStaysTheSamePerson() {
        let tracker = PersonTracker()
        let a = tracker.update([person(x: 100)]).ids[0]
        let b = tracker.update([person(x: 200)]).ids[0]  // no overlap, but within 0.6 body heights
        XCTAssertEqual(a, b)
    }

    func testSurvivesShortOcclusionThenEnds() {
        let tracker = PersonTracker(maxMissed: 3)
        let id = tracker.update([person(x: 100)]).ids[0]
        for _ in 0..<3 { XCTAssertTrue(tracker.update([]).ended.isEmpty) }
        XCTAssertEqual(tracker.update([person(x: 100)]).ids[0], id, "back after 3 missed frames")
        for _ in 0..<3 { tracker.update([]) }
        XCTAssertEqual(tracker.update([]).ended, [id])
        XCTAssertNotEqual(tracker.update([person(x: 100)]).ids[0], id)
    }

    func testNewPersonGetsNewId() {
        let tracker = PersonTracker()
        let a = tracker.update([person(x: 100)]).ids
        let ab = tracker.update([person(x: 100), person(x: 700)]).ids
        XCTAssertEqual(ab[0], a[0])
        XCTAssertNotEqual(ab[1], a[0])
    }
}
