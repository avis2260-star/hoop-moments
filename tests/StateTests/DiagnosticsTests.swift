@testable import AppState
import Capture
import Foundation
import Moments
import XCTest

final class DiagnosticsTests: XCTestCase {
    func testSamplesEveryIntervalAndInterruptions() throws {
        let r = DiagnosticsRecorder(interval: 30)
        r.begin(at: 1000)
        var snap = SessionTelemetry.Snapshot()
        for t in stride(from: 1000.0, through: 1100, by: 2) {
            snap.photosSaved = Int(t - 1000) / 10
            r.observe(snap, load: nil, at: t)
        }
        XCTAssertEqual(r.samples.map(\.t), [0, 30, 60, 90])
        r.interrupted("app in background", at: 1040)
        r.interrupted("app in background", at: 1041)  // same interruption
        r.resumed(at: 1052)
        r.interrupted("device too hot", at: 1200)
        XCTAssertEqual(r.interruptions, [.init(at: 40, reason: "app in background", seconds: 12),
                                         .init(at: 200, reason: "device too hot", seconds: nil)])
    }

    func testFileHasNoNamesOrPhones() throws {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.roster = [RosterPlayer(number: 13, name: "יואב כהן", parentPhone: "0501234567")]
        s.gameTitle = "נגד מכבי"
        let r = DiagnosticsRecorder()
        r.begin(at: 0)
        var events = GameEvents()
        events.nets = [10]
        events.scores = [ScoreTracker.Change(time: 11, side: .ours, points: 2, score: 12)]
        let d = r.build(settings: s, final: SessionTelemetry.Snapshot(), kept: [], clips: 0, problems: 0, events: events,
                        baskets: [BasketLinker.Basket(time: 10, side: .ours, points: 2)], trial: true,
                        app: "1.0", device: "iPhone", system: "iOS")
        let text = String(decoding: try d.jsonData(), as: UTF8.self)
        XCTAssertFalse(text.contains("יואב"))
        XCTAssertFalse(text.contains("050"))
        XCTAssertFalse(text.contains("מכבי"))
        XCTAssertEqual(d.settings["roster_players"], "1")
        XCTAssertEqual(d.scoreChanges, ["t=11 ours +2 → 12"])
        XCTAssertEqual(d.basketsOurs, 1)
        XCTAssertTrue(d.trial)
    }
}
