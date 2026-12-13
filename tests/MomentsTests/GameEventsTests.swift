import Capture
import Foundation
import XCTest
@testable import Moments
import Trigger

final class NetMotionDetectorTests: XCTestCase {
    let aspect = 16.0 / 9.0
    let hoop = HoopMark(center: Point(x: 0.5, y: 0.3), width: 0.04)

    /// Grey crop of the hoop region with a bright 6×6 "ball" at normalized frame position `ball`.
    private func crop(ball: (x: Double, y: Double)?, extra: [(Double, Double)] = []) -> ImageFrame {
        let r = hoop.region(aspect: aspect)
        let w = 120, h = Int(Double(w) * r.height / (r.width * aspect))  // keep the frame's pixel aspect
        var px = [UInt8](repeating: 40, count: w * h)
        let radius = w / 3 / 4  // ball diameter ≈ half the rim (crop = 3 rim widths)
        for p in (ball.map { [$0] } ?? []) + extra.map({ (x: $0.0, y: $0.1) }) {
            let cx = Int((p.x - r.x) / r.width * Double(w)), cy = Int((p.y - r.y) / r.height * Double(h))
            for y in max(0, cy - radius)..<min(h, cy + radius) {
                for x in max(0, cx - radius)..<min(w, cx + radius) { px[y * w + x] = 230 }
            }
        }
        return try! ImageFrame(width: w, height: h, format: .gray8, pixels: px)
    }

    func testBallFromAboveThroughTheNet() {
        var d = NetMotionDetector(hoop: hoop)
        let rh = hoop.width * aspect
        // ball comes down above the rim, then into the net
        let path: [Double] = [-1.0, -0.6, -0.3, 0.3, 0.7, 1.1]
        var events: [TimeInterval] = []
        for (i, dy) in path.enumerated() {
            if let e = d.process(crop(ball: (0.5, 0.3 + dy * rh)), aspect: aspect, at: Double(i) * 0.1) { events.append(e) }
        }
        XCTAssertEqual(events.count, 1)
    }

    func testNetMovingWithoutBallAboveIsIgnored() {
        var d = NetMotionDetector(hoop: hoop)
        let rh = hoop.width * aspect
        var events = 0
        for i in 0..<6 {
            // something only inside the net zone (e.g. the net swaying from a hand)
            if d.process(crop(ball: i % 2 == 0 ? (0.5, 0.3 + 0.6 * rh) : nil), aspect: aspect, at: Double(i) * 0.1) != nil { events += 1 }
        }
        XCTAssertEqual(events, 0)
    }

    func testFlickeringStillPictureIsNotABasket() {
        // a still photo on a screen: the textured rim/net area shimmers every frame (refresh, moiré)
        var d = NetMotionDetector(hoop: hoop)
        let base = crop(ball: nil)
        let w = base.width, h = base.height
        var events = 0
        for i in 0..<100 {
            var px = base.pixels
            for y in 0..<h {
                for x in (w / 3)..<(2 * w / 3) where (x + y + i) % 2 == 0 { px[y * w + x] = 200 }
            }
            let frame = try! ImageFrame(width: w, height: h, format: .gray8, pixels: px)
            if d.process(frame, aspect: aspect, at: Double(i) * 0.1) != nil { events += 1 }
        }
        XCTAssertEqual(events, 0)
    }

    func testPlayersAroundTheBasketSuppress() {
        var d = NetMotionDetector(hoop: hoop)
        let rh = hoop.width * aspect, rw = hoop.width
        var events = 0
        let path: [Double] = [-1.0, -0.6, -0.3, 0.3, 0.7, 1.1]
        for (i, dy) in path.enumerated() {
            // arms moving on both sides of the net at the same time (rebound fight)
            let side = i % 2 == 0 ? [(0.5 - 1.1 * rw, 0.3 + 0.5 * rh), (0.5 + 1.1 * rw, 0.3 + 0.5 * rh),
                                     (0.5 - 1.2 * rw, 0.3 + 0.9 * rh), (0.5 + 1.2 * rw, 0.3 + 0.9 * rh)] : []
            if d.process(crop(ball: (0.5, 0.3 + dy * rh), extra: side), aspect: aspect, at: Double(i) * 0.1) != nil { events += 1 }
        }
        XCTAssertEqual(events, 0)
    }
}

final class ScoreTrackerTests: XCTestCase {
    func testStableChangesWithOcrNoise() {
        var t = ScoreTracker()
        var changes: [ScoreTracker.Change] = []
        let readings: [(Int?, Int?)] = [(10, 8), (10, 8), (10, 8), (nil, 8), (12, 8), (12, 8), (12, 8),
                                        (18, 8), (12, 8),            // one misread: ignored
                                        (12, 11), (12, 11), (12, 11)]
        for (i, r) in readings.enumerated() { changes += t.add(ours: r.0, theirs: r.1, at: Double(i)) }
        XCTAssertEqual(changes, [ScoreTracker.Change(time: 4, side: .ours, points: 2, score: 12),
                                 ScoreTracker.Change(time: 9, side: .theirs, points: 3, score: 11)])
        XCTAssertEqual(t.current.ours, 12)
    }

    func testCorrectionIsAcceptedSilently() {
        var t = ScoreTracker()
        var changes: [ScoreTracker.Change] = []
        for (i, r) in [20, 20, 2, 2, 2, 2, 4, 4].enumerated() { changes += t.add(ours: r, theirs: nil, at: Double(i)) }
        XCTAssertEqual(changes.map(\.score), [4], "20 was a misread; 2 accepted after 4 readings without an event")
    }
}

final class BasketLinkerTests: XCTestCase {
    private func moment(_ i: Int, t: Double, score: Double, x: Double = 0.5) -> SavedMoment {
        SavedMoment(index: i, fileName: "\(i).heic", mediaTime: t, candidateTime: t, wallTime: "", reason: "jump", score: score,
                    roiName: nil, region: BoundingBox(x: x - 0.02, y: 0.3, width: 0.04, height: 0.2), width: 1, height: 1, bytes: 1,
                    tags: ["jump"], subjectID: 1)
    }

    func testScoreChangeUsesTheNetTimeAndSide() {
        var e = GameEvents()
        e.nets = [100.0, 200.0]
        e.scores = [ScoreTracker.Change(time: 101.5, side: .ours, points: 2, score: 12),
                    ScoreTracker.Change(time: 300, side: .theirs, points: 3, score: 9)]
        let b = BasketLinker.baskets(from: e)
        XCTAssertEqual(b.map(\.time), [100, 298])
        XCTAssertEqual(b.map(\.side), [.ours, .theirs])
        XCTAssertEqual(BasketLinker.baskets(from: GameEvents()).count, 0)
        var netsOnly = GameEvents()
        netsOnly.nets = [5]
        XCTAssertEqual(BasketLinker.baskets(from: netsOnly).first?.side, .unknown)
    }

    func testOurBasketMarksTheShot() {
        let moments = [moment(1, t: 97.0, score: 0.5), moment(2, t: 98.8, score: 0.6), moment(3, t: 99.6, score: 0.4),
                       moment(4, t: 150, score: 0.9, x: 0.1), moment(5, t: 297, score: 0.7)]
        let baskets = [BasketLinker.Basket(time: 100, side: .ours, points: 2),
                       BasketLinker.Basket(time: 298, side: .theirs, points: 3)]
        let hoop = HoopMark(center: Point(x: 0.5, y: 0.3), width: 0.04)
        let (out, linked) = BasketLinker.annotate(moments, baskets: baskets, hoop: hoop)
        XCTAssertEqual(linked[0].momentIndex, 2, "best moment in the 2.5 s before the ball went in")
        XCTAssertNil(linked[1].momentIndex, "their basket marks nothing")
        XCTAssertTrue(out[1].isBasket)
        XCTAssertEqual(out[1].score, 0.6 * 1.15 + 1, accuracy: 1e-9)
        XCTAssertTrue(out[0].tags.contains("near_hoop"))
        XCTAssertFalse(out[3].tags.contains("near_hoop"), "far from the hoop")
        XCTAssertEqual(out.filter(\.isBasket).count, 1)
    }

    func testCuratorKeepsBasketsFirst() {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.photoCount = 3
        s.minGapSeconds = 0
        var moments = (0..<10).map { moment($0 + 1, t: Double($0) * 10, score: 0.9) }
        moments.append(moment(99, t: 500, score: 0.1).with(score: 0.1, addingTag: BasketLinker.basketTag))
        let plan = GameCurator.plan(moments, settings: s, segmentSeconds: 10)
        XCTAssertTrue(plan.kept.contains { $0.index == 99 }, "a basket is kept even with a low pose score")
    }

    func testParentMessageMentionsBaskets() {
        let m = moment(1, t: 1, score: 1).with(score: 2, addingTag: BasketLinker.basketTag)
        let tagged = SavedMoment(index: m.index, fileName: m.fileName, mediaTime: 1, candidateTime: 1, wallTime: "", reason: "jump",
                                 score: 2, roiName: nil, region: nil, width: 1, height: 1, bytes: 1,
                                 tags: m.tags + [RosterPlayer.tag(13)], subjectID: 1)
        let album = PlayerAlbum.make(moments: [tagged], photosKept: true, clips: [], roster: [RosterPlayer(number: 13, name: "יואב כהן")])[0]
        XCTAssertTrue(ParentMessage.make(album: album, highlight: nil, gameTitle: nil).text.contains("כולל סל אחד שקלע"))
    }
}

final class GameEventMonitorTests: XCTestCase {
    final class Inner: MomentSource {
        var calls = 0
        func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
            calls += 1
            return nil
        }
    }

    /// "Reads" the score written in the crop's first pixel (0 = unreadable).
    final class Reader: ScoreReader {
        var calls = 0
        func readScore(in crop: ImageFrame) -> Int? {
            calls += 1
            return crop.pixels[0] == 0 ? nil : Int(crop.pixels[0])
        }
    }

    private func board(_ value: UInt8) -> ImageFrame {
        try! ImageFrame(width: 4, height: 4, format: .gray8, pixels: [value] + [UInt8](repeating: 0, count: 15))
    }

    private func settings() -> MomentSettings {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.scoreboard = ScoreboardMark(ours: BoundingBox(x: 0.1, y: 0.05, width: 0.05, height: 0.05),
                                      theirs: BoundingBox(x: 0.2, y: 0.05, width: 0.05, height: 0.05))
        return s
    }

    func testReadsTheScoreboardOncePerSecond() throws {
        let s = settings()
        XCTAssertEqual(s.eventROIs().map(\.name), ["score_ours", "score_theirs"])
        let inner = Inner()
        let reader = Reader()
        let monitor = GameEventMonitor(inner: inner, settings: s, scoreReader: reader)
        monitor.readsInBackground = false
        let tiny = ImageFrame(width: 4, height: 4, color: BGRColor(b: 0, g: 0, r: 0))
        for i in 0..<40 {  // 10 fps for 4 s; ours goes 10 → 12 at 1.5 s, theirs stays 8
            let ours: UInt8 = i < 15 ? 10 : 12
            let f = AnalysisFrame(image: tiny, timestamp: Double(i) * 0.1, sourceWidth: 3840, sourceHeight: 2160,
                                  regions: ["score_ours": board(ours), "score_theirs": board(8)])
            _ = try monitor.evaluate(f)
        }
        XCTAssertEqual(inner.calls, 40, "every frame still goes to the moment engine")
        XCTAssertEqual(reader.calls, 4 * 4, "once a second: short + long merge for each side")
        XCTAssertEqual(monitor.events.scores.map(\.points), [2])
        XCTAssertEqual(monitor.events.scores.first?.time ?? 0, 2.0, accuracy: 1e-9)
        XCTAssertFalse(monitor.scoreSamples.isEmpty, "board crops kept for tuning")
        XCTAssertTrue(monitor.scoreSamples.contains { $0.reading == 12 && $0.side == .ours })
    }

    func testFlickeringLedDigitsAreMerged() {
        // three frames, each with a different half of the "segments" lit: merged, all are lit
        let a = try! ImageFrame(width: 4, height: 1, format: .gray8, pixels: [255, 0, 0, 0])
        let b = try! ImageFrame(width: 4, height: 1, format: .gray8, pixels: [0, 255, 0, 40])
        let c = try! ImageFrame(width: 4, height: 1, format: .gray8, pixels: [0, 0, 255, 0])
        XCTAssertEqual(ImageFrame.maxStack([a, b, c])?.pixels, [255, 255, 255, 40])
        XCTAssertNil(ImageFrame.maxStack([]))
        XCTAssertEqual(GameEventMonitor.vote(12, 12), 12)
        XCTAssertEqual(GameEventMonitor.vote(nil, 12), 12)
        XCTAssertNil(GameEventMonitor.vote(12, 18), "disagree: wait for the next second")
    }

    func testScoreboardSamplesAreSavedAsPortableImages() {
        let g = try! ImageFrame(width: 2, height: 1, format: .gray8, pixels: [10, 200])
        XCTAssertEqual(g.pnm, Data("P5\n2 1\n255\n".utf8) + Data([10, 200]))
        let c = try! ImageFrame(width: 1, height: 1, format: .bgra8, pixels: [1, 2, 3, 255])
        XCTAssertEqual(c.pnm, Data("P6\n1 1\n255\n".utf8) + Data([3, 2, 1]))
        let s = GameEventMonitor.ScoreSample(time: 372, side: .ours, image: g, reading: 12)
        XCTAssertEqual(s.fileName(gameStart: 0), "score_ours_0372s_read12.pgm")
    }

    func testSettingsRoundTrip() throws {
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.hoop = HoopMark(center: Point(x: 0.62, y: 0.28), width: 0.035)
        s.scoreboard = ScoreboardMark(ours: BoundingBox(x: 0.1, y: 0.05, width: 0.05, height: 0.05),
                                      theirs: BoundingBox(x: 0.2, y: 0.05, width: 0.05, height: 0.05))
        let back = try MomentSettings.load(from: s.jsonData())
        XCTAssertEqual(back.hoop, s.hoop)
        XCTAssertEqual(back.scoreboard, s.scoreboard)
        XCTAssertEqual(back.eventROIs().map(\.name), ["hoop", "score_ours", "score_theirs"])
        s.hoop = HoopMark(center: Point(x: 1.5, y: 0.2), width: 0.03)
        XCTAssertThrowsError(try s.validate())
    }
}
