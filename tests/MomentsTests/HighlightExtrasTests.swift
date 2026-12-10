import Capture
import Trigger
import Foundation
import XCTest
@testable import Moments

final class HighlightExtrasTests: XCTestCase {
    private func moment(_ i: Int, t: Double, basket: Bool) -> SavedMoment {
        let m = SavedMoment(index: i, fileName: String(format: "%04d_x.heic", i), mediaTime: t, candidateTime: t, wallTime: "",
                            reason: "jump", score: 0.5, roiName: nil, region: nil, width: 1, height: 1, bytes: 1,
                            tags: ["jump", RosterPlayer.tag(13)], subjectID: 1)
        return basket ? m.with(score: 1.5, addingTag: BasketLinker.basketTag) : m
    }

    func testBasketPlaysInSlowMotionAndTheEndCardCountsIt() throws {
        let ms = [moment(1, t: 10, basket: false), moment(2, t: 70, basket: true)]
        let album = PlayerAlbum.make(moments: ms, photosKept: true, clips: ms.map { ($0.fileName as NSString).deletingPathExtension + ".mov" },
                                     roster: [RosterPlayer(number: 13, name: "יואב")])[0]
        let plan = try XCTUnwrap(HighlightPlanner.plan(album, clipBefore: 3, clipAfter: 2, gameTitle: nil, music: .upbeat))
        XCTAssertNil(plan.segments[0].slowMotion)
        let slow = try XCTUnwrap(plan.segments[1].slowMotion)
        XCTAssertEqual(slow.lowerBound, 2.0, accuracy: 1e-9, "1 s before the shot (moment at 3 s into the segment)")
        XCTAssertEqual(slow.upperBound, 3.4, accuracy: 1e-9)
        XCTAssertEqual(plan.duration, 5 + 5 + 1.4, accuracy: 1e-9, "the slow part lasts twice as long")
        XCTAssertEqual(plan.endCard, "סל אחד · 2 רגעים 🏀")
        XCTAssertEqual(plan.music, .upbeat)
    }

    func testMusicIsDeterministicAudibleAndFadesOut() {
        for style in [HighlightMusic.upbeat, .calm] {
            let a = MusicSynth.render(style, seconds: 4, sampleRate: 8000)
            XCTAssertEqual(a.count, 32_000)
            XCTAssertEqual(a, MusicSynth.render(style, seconds: 4, sampleRate: 8000), "same music every time")
            let middle = a[12_000..<20_000].map { abs(Int($0)) }.max() ?? 0
            XCTAssertGreaterThan(middle, 3_000, "\(style) is audible")
            XCTAssertLessThan(abs(Int(a.last!)), 200, "fades out")
        }
        XCTAssertTrue(MusicSynth.render(.none, seconds: 4).isEmpty)
    }

    func testWavHeader() {
        let wav = MusicSynth.wav([0, 1000, -1000], sampleRate: 8000)
        XCTAssertEqual(wav.count, 44 + 6)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
    }
}

final class ManualMarkTests: XCTestCase {
    final class Engine: MomentSource {
        var calls = 0
        func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
            calls += 1
            return nil
        }
    }

    func testAMarkBecomesAKeptMoment() throws {
        let engine = Engine()
        let source = ManualMarkSource(inner: engine)
        let tiny = ImageFrame(width: 4, height: 4, color: BGRColor(b: 0, g: 0, r: 0))
        let frame = { (t: Double) in AnalysisFrame(image: tiny, timestamp: t, sourceWidth: 4, sourceHeight: 4, regions: [:]) }
        XCTAssertNil(try source.evaluate(frame(1)))
        source.requestMark()
        source.requestMark()  // twice quickly = one moment
        let c = try XCTUnwrap(try source.evaluate(frame(2)))
        XCTAssertEqual(c.timestamp, 2)
        XCTAssertEqual(c.tags.first, ManualMarkSource.tag)
        XCTAssertNil(try source.evaluate(frame(3)))
        XCTAssertEqual(engine.calls, 3)
        XCTAssertEqual(source.marks, 1)

        // the curator keeps it even with a low score and a full budget
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.photoCount = 2
        s.minGapSeconds = 0
        var moments = (0..<6).map { i in
            SavedMoment(index: i + 1, fileName: "\(i).heic", mediaTime: Double(i) * 30, candidateTime: Double(i) * 30, wallTime: "",
                        reason: "jump", score: 0.9, roiName: nil, region: nil, width: 1, height: 1, bytes: 1, tags: ["jump"], subjectID: i)
        }
        moments.append(SavedMoment(index: 50, fileName: "m.heic", mediaTime: 500, candidateTime: 500, wallTime: "", reason: "manual",
                                   score: 0.1, roiName: nil, region: nil, width: 1, height: 1, bytes: 1, tags: ["manual"], subjectID: nil))
        XCTAssertTrue(GameCurator.plan(moments, settings: s, segmentSeconds: 10).kept.contains { $0.index == 50 })
    }
}
