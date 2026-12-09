import Foundation
import ReplayValidatorKit
import Trigger
import XCTest

/// End-to-end: synthetic clip with ground truth through all three modes, plus report, frame sources and CLI.
final class SyntheticReplayTests: XCTestCase {
    // Rendering + replaying the 38 s clip once is shared by every test in this class.
    private static var cached: (gt: GroundTruth, config: TriggerConfig, results: [TriggerMode: ModeResult],
                                summaries: [TriggerMode: ModeSummary])?

    private func fixture() throws -> (gt: GroundTruth, config: TriggerConfig, results: [TriggerMode: ModeResult],
                                      summaries: [TriggerMode: ModeSummary]) {
        if let cached = Self.cached { return cached }
        let scenario = SyntheticScenario()
        let gt = scenario.groundTruth()
        let config = try TriggerConfig.withOverrides(scenario.configOverrides)
        let results = try Replay.run(frames: scenario.frames(), config: config)
        let summaries = results.mapValues { Report.summarize($0, groundTruth: gt) }
        Self.cached = (gt, config, results, summaries)
        return Self.cached!
    }

    func testCombinedHitsEveryEventWithoutBreakCaptures() throws {
        let s = try XCTUnwrap(fixture().summaries[.combined])
        XCTAssertEqual(s.eventsHit, s.eventsTotal, "missed: \(s.missedEvents ?? [])")
        XCTAssertEqual(s.capturesInBreaks, 0)
        XCTAssertEqual(s.falseCaptures, 0)
    }

    func testCombinedUsesFallbackForHiddenBall() throws {
        let f = try fixture()
        XCTAssertEqual(f.summaries[.combined]?.capturesByReason["strong_motion_fallback"], 1)
        let fallback = try XCTUnwrap(f.results[.combined]?.captures.first { $0.reason == .strongMotionFallback })
        XCTAssertTrue(f.gt.eventMatches(23.0, capture: fallback.timestamp))
    }

    func testObjectsModeMissesHiddenBallEvent() throws {
        let s = try XCTUnwrap(fixture().summaries[.objects])
        XCTAssertEqual(s.missedEvents, [23.0])
        XCTAssertEqual(s.capturesInBreaks, 0)
    }

    func testMotionOnlyFloodsBreaks() throws {
        let s = try XCTUnwrap(fixture().summaries[.motionOnly])
        XCTAssertGreaterThanOrEqual(s.capturesInBreaks ?? 0, 2)
        XCTAssertGreaterThan(s.falseCaptures ?? 0, 0)
    }

    func testCooldownRespectedInEveryMode() throws {
        let f = try fixture()
        for (mode, s) in f.summaries {
            if let gap = s.minInterval { XCTAssertGreaterThanOrEqual(gap, f.config.cooldownSeconds - 1e-9, "\(mode)") }
        }
    }

    func testTipInAbsorbedByCooldown() throws {
        let f = try fixture()
        let times = f.results[.combined]!.captureTimes
        XCTAssertEqual(times.filter { (14.0...17.5).contains($0) }.count, 1)  // shot B + tip-in -> one capture
        XCTAssertGreaterThan(f.summaries[.combined]!.detectionsSkippedCooldown, 0)
    }

    func testMotionGateSavesModelRuns() throws {
        let s = try fixture().summaries
        XCTAssertLessThan(s[.combined]!.detectorRuns * 2, s[.objects]!.detectorRuns)
    }

    func testLightingJumpCounted() throws {
        XCTAssertEqual(try fixture().summaries[.combined]?.lightingChanges, 1)
    }

    func testReportText() throws {
        let f = try fixture()
        let text = Report.format(results: f.results, summaries: f.summaries, modes: TriggerMode.allCases,
                                 groundTruth: f.gt, cooldownSeconds: f.config.cooldownSeconds)
        XCTAssertTrue(text.contains("Break flooding check"))
        XCTAssertTrue(text.contains("FLOODING"))
        XCTAssertTrue(text.contains("combined       OK"))
    }
}

final class ReportTests: XCTestCase {
    func testMaxInWindow() {
        XCTAssertEqual(Report.maxInWindow([], window: 60), 0)
        XCTAssertEqual(Report.maxInWindow([0, 10, 20, 59.9, 60, 61], window: 60), 5)
    }

    func testSummarizeMetrics() throws {
        let captures = [1.0, 5.0, 9.5].enumerated().map {
            CaptureRecord(frameIndex: $0.offset, timestamp: $0.element, reason: .motion, roi: "hoop", confidence: nil)
        }
        var stats = EngineStats()
        stats.capturesByReason = ["motion": 3]
        let result = ModeResult(mode: .motionOnly, captures: captures, stats: stats, frames: 100, duration: 10)
        let gt = try GroundTruth(events: [5.5, 20.0], breaks: [.init(9.0, 10.0)], toleranceBefore: 1.0, toleranceAfter: 0.5)
        let s = Report.summarize(result, groundTruth: gt)
        XCTAssertEqual(s.eventsHit, 1)
        XCTAssertEqual(s.eventsTotal, 2)
        XCTAssertEqual(s.falseCaptures, 2)
        XCTAssertEqual(s.capturesInBreaks, 1)
        XCTAssertEqual(s.missedEvents, [20.0])
        XCTAssertEqual(s.minInterval ?? 0, 4.0, accuracy: 1e-9)
        XCTAssertEqual(s.precision ?? 0, 1.0 / 3.0, accuracy: 1e-9)
    }

    func testGroundTruthValidationAndJSON() throws {
        XCTAssertThrowsError(try GroundTruth.Span(5, 1))
        let json = #"{"events": [3, 1], "breaks": [[0, 2]], "tolerance_before": 0.5}"#
        let gt = try JSONDecoder().decode(GroundTruth.self, from: Data(json.utf8))
        XCTAssertEqual(gt.events, [1, 3])
        XCTAssertEqual(gt.toleranceBefore, 0.5)
        XCTAssertEqual(gt.toleranceAfter, 1.0)
        XCTAssertTrue(gt.inBreak(1.5))
        XCTAssertThrowsError(try JSONDecoder().decode(GroundTruth.self, from: Data(#"{"breaks": [[1]]}"#.utf8)))
    }
}

final class FrameSourceAndCommandTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        // Hebrew folder name on purpose: non-ASCII paths must work on every platform.
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("replay-\(UUID().uuidString)/פריימים")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent())
    }

    func testPNMRoundTrip() throws {
        var frame = ImageFrame(width: 3, height: 2, color: BGRColor(b: 1, g: 2, r: 3))
        frame.pixels[4] = 200
        XCTAssertEqual(try PNM.decode(PNM.encode(frame)), frame)
        let gray = ImageFrame(width: 4, height: 1, color: .gray(77), format: .gray8)
        XCTAssertEqual(try PNM.decode(PNM.encode(gray)), gray)
        XCTAssertThrowsError(try PNM.decode(Data("P3\n1 1\n255\n".utf8)))
    }

    func testFrameDirectoryNaturalOrderAndTimestamps() throws {
        for i in [10, 2, 1] {  // natural sort: 1, 2, 10
            let f = ImageFrame(width: 4, height: 3, color: .gray(UInt8(i)))
            try PNM.encode(f).write(to: tmp.appendingPathComponent("f\(i).ppm"))
        }
        try Data("ignore me".utf8).write(to: tmp.appendingPathComponent("notes.txt"))
        var seq = try FrameDirectorySequence(directory: tmp, fps: 10)
        var got: [(UInt8, Double)] = []
        while let tf = try seq.next() { got.append((tf.frame.color(x: 0, y: 0).r, tf.timestamp)) }
        XCTAssertEqual(got.map(\.0), [1, 2, 10])
        XCTAssertEqual(got.map(\.1), [0.0, 0.1, 0.2])
        XCTAssertThrowsError(try FrameDirectorySequence(directory: tmp.appendingPathComponent("missing")))
    }

    func testCommandSyntheticWithJSONOutput() throws {
        let jsonURL = tmp.appendingPathComponent("report.json")
        var output = ""
        let code = ReplayValidatorCommand.run(["--synthetic", "--modes", "combined,motion_only", "--max-frames", "150", "--json-out", jsonURL.path],
                                              out: { output += $0 + "\n" }, err: { _ in })
        XCTAssertEqual(code, 0)
        XCTAssertTrue(output.contains("Replay summary"))
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as! [String: Any]
        let modes = try XCTUnwrap(payload["modes"] as? [String: Any])
        XCTAssertEqual(Set(modes.keys), ["combined", "motion_only"])
        let combined = try XCTUnwrap((modes["combined"] as? [String: Any])?["summary"] as? [String: Any])
        XCTAssertEqual(combined["captures_in_breaks"] as? Int, 0)
    }

    func testCommandOnExportedFrameFolderWithEvents() throws {
        XCTAssertEqual(ReplayValidatorCommand.run(["--export-synthetic", tmp.path, "--max-frames", "120"], out: { _ in }, err: { _ in }), 0)
        var output = ""
        let code = ReplayValidatorCommand.run(
            ["--frames", tmp.path, "--fps", "15", "--events", tmp.appendingPathComponent("events.json").path,
             "--modes", "combined", "--no-timeline", "--max-frames", "120"],
            out: { output += $0 }, err: { XCTFail($0) })
        XCTAssertEqual(code, 0)
        XCTAssertTrue(output.contains("events hit"))
        XCTAssertTrue(output.contains("120 frames"))
    }

    func testCommandRejectsBadInput() {
        var errors = ""
        XCTAssertEqual(ReplayValidatorCommand.run(["--synthetic", "--modes", "turbo"], out: { _ in }, err: { errors += $0 }), 2)
        XCTAssertTrue(errors.contains("unknown mode"))
        XCTAssertEqual(ReplayValidatorCommand.run([], out: { _ in }, err: { _ in }), 2)
        XCTAssertEqual(ReplayValidatorCommand.run(["--synthetic", "--cooldown", "-1"], out: { _ in }, err: { _ in }), 2)
    }
}
