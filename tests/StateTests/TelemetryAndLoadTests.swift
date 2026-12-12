import Capture
import Foundation
import XCTest
@testable import AppState
import Trigger

final class ManualClock {
    var now: TimeInterval = 1000
    func advance(_ s: TimeInterval) { now += s }
}

final class SessionTelemetryTests: XCTestCase {
    func testStageStatistics() throws {
        let t = SessionTelemetry(window: 100)
        for ms in 1...100 { t.record("motion_ms", milliseconds: Double(ms)) }
        t.record("inference_ms", milliseconds: 20)
        let s = t.snapshot()
        let motion = try XCTUnwrap(s.stages["motion_ms"])
        XCTAssertEqual(motion.mean, 50.5, accuracy: 1e-9)
        XCTAssertEqual(motion.p95, 95)
        XCTAssertEqual(motion.last, 100)
        XCTAssertEqual(s.analysisMillisecondsPerFrame, 70.5, accuracy: 1e-9)
    }

    func testWindowKeepsRecentSamplesOnly() {
        let t = SessionTelemetry(window: 10)
        for _ in 0..<50 { t.record("pose_ms", milliseconds: 100) }
        for _ in 0..<10 { t.record("pose_ms", milliseconds: 10) }
        XCTAssertEqual(t.snapshot().stages["pose_ms"]?.mean, 10)
        t.record("pose_ms", milliseconds: .nan)
        t.record("pose_ms", milliseconds: -1)
        XCTAssertEqual(t.snapshot().stages["pose_ms"]?.samples, 10, "invalid samples ignored")
    }

    func testAnalysisFPS() {
        let clock = ManualClock()
        let t = SessionTelemetry(fpsWindow: 3, clock: { clock.now })
        for _ in 0..<31 {
            t.frameAnalysed()
            clock.advance(0.1)
        }
        clock.advance(-0.1)
        XCTAssertEqual(t.snapshot().analysisFPS, 10, accuracy: 0.01)
        clock.advance(10)
        XCTAssertEqual(t.snapshot().analysisFPS, 0, "no recent frames")
        XCTAssertEqual(t.snapshot().framesAnalysed, 31)
    }

    func testModelRunsVersusPhotosAndCaptureOutcomes() {
        let t = SessionTelemetry()
        t.count("detector_runs", by: 40)
        let c = MomentCandidate(timestamp: 5, reason: "jump")
        t.observe(.accepted(c, id: 1))
        t.observe(.rejected(c, .cooldown))
        t.observe(.rejected(c, .busy))
        t.observe(.saved(SavedMoment(index: 1, fileName: "a", mediaTime: 4.9, candidateTime: 5, wallTime: "", reason: "jump",
                                     score: 1, roiName: nil, region: nil, width: 1, height: 1, bytes: 1)))
        t.observe(.failed(.noFrameAvailable, candidate: c))
        let s = t.snapshot()
        XCTAssertEqual(s.candidates, 3)
        XCTAssertEqual(s.photosSaved, 1)
        XCTAssertEqual(s.captureFailures, 1)
        XCTAssertEqual(s.rejections, [.cooldown: 1, .busy: 1])
        XCTAssertEqual(s.modelRunsPerPhoto, 40)
        XCTAssertEqual(s.lastSavedAt, 4.9)
        XCTAssertEqual(s.lastCandidateAt, 5)
    }

    func testDeviceStorageAndReset() {
        let t = SessionTelemetry()
        t.update(device: DeviceStatus(thermal: .serious, batteryLevel: 0.4, charging: false, lowPowerMode: true))
        t.update(usableStorageBytes: 5_000_000_000)
        t.frameDropped(3)
        XCTAssertEqual(t.snapshot().device.thermal, .serious)
        XCTAssertEqual(t.snapshot().usableStorageBytes, 5_000_000_000)
        XCTAssertEqual(t.snapshot().framesDropped, 3)
        t.reset()
        XCTAssertEqual(t.snapshot().framesDropped, 0)
        XCTAssertTrue(t.snapshot().stages.isEmpty)
    }

    func testConcurrentWriters() {
        let t = SessionTelemetry(window: 10_000)
        DispatchQueue.concurrentPerform(iterations: 1000) { i in
            t.record("pose_ms", milliseconds: Double(i % 10))
            t.count("pose_runs", by: 1)
            t.frameAnalysed()
            _ = t.snapshot()
        }
        XCTAssertEqual(t.snapshot().counters["pose_runs"], 1000)
        XCTAssertEqual(t.snapshot().stages["pose_ms"]?.samples, 1000)
    }
}

final class LoadControllerTests: XCTestCase {
    private func snapshot(ms: Double = 20, thermal: ThermalLevel = .nominal, battery: Double? = 0.8,
                          charging: Bool = false, lowPower: Bool = false) -> SessionTelemetry.Snapshot {
        var s = SessionTelemetry.Snapshot()
        s.stages["pose_ms"] = .init(last: ms, mean: ms, p95: ms, samples: 50)
        s.device = DeviceStatus(thermal: thermal, batteryLevel: battery, charging: charging, lowPowerMode: lowPower)
        return s
    }

    func testNormalConditions() {
        let c = LoadController()
        let d = c.evaluate(snapshot(), now: 0)
        XCTAssertEqual(d.level, .normal)
        XCTAssertEqual(d.analysisFPS, 10)
        XCTAssertEqual(d.analysisMaxSide, 1280)
        XCTAssertEqual(d.detectorEveryNFrames, 3)
        XCTAssertFalse(d.analysisPaused)
        XCTAssertTrue(d.reasons.isEmpty)
    }

    func testSlowProcessingStepsDownAfterAStreak() {
        let c = LoadController()  // budget at 10 fps = 70 ms
        XCTAssertEqual(c.evaluate(snapshot(ms: 90), now: 0).level, .normal, "one slow reading is not enough")
        let d = c.evaluate(snapshot(ms: 90), now: 2)
        XCTAssertEqual(d.level, .reduced)
        XCTAssertEqual(d.analysisFPS, 5)
        XCTAssertEqual(d.detectorEveryNFrames, 6, "stage-1 detector runs less often")
        XCTAssertEqual(d.reasons, [.slowProcessing])
        // 90 ms fits the 140 ms budget at 5 fps: stays reduced, does not climb further
        XCTAssertEqual(c.evaluate(snapshot(ms: 90), now: 4).level, .reduced)
        XCTAssertEqual(c.evaluate(snapshot(ms: 200), now: 6).level, .reduced)
        XCTAssertEqual(c.evaluate(snapshot(ms: 200), now: 8).level, .minimal)
        XCTAssertEqual(c.evaluate(snapshot(ms: 400), now: 10).level, .minimal, "processing alone never pauses analysis")
    }

    func testRecoversOnlyAfterACalmPeriod() {
        let c = LoadController()
        _ = c.evaluate(snapshot(ms: 90), now: 0)
        _ = c.evaluate(snapshot(ms: 90), now: 2)
        XCTAssertEqual(c.evaluate(snapshot(ms: 20), now: 4).level, .reduced)
        XCTAssertEqual(c.evaluate(snapshot(ms: 20), now: 20).level, .reduced, "no flapping")
        XCTAssertEqual(c.evaluate(snapshot(ms: 20), now: 34).level, .normal, "30 s of good readings")
    }

    func testHeatSteps() {
        let c = LoadController()
        XCTAssertEqual(c.evaluate(snapshot(thermal: .fair), now: 0).level, .normal)
        let warm = c.evaluate(snapshot(thermal: .serious), now: 1)
        XCTAssertEqual(warm.level, .reduced)
        XCTAssertEqual(warm.reasons, [.warm])
        let hot = c.evaluate(snapshot(thermal: .critical), now: 2)
        XCTAssertEqual(hot.level, .paused)
        XCTAssertTrue(hot.analysisPaused, "critical heat: analysis paused, recording continues")
        XCTAssertEqual(hot.analysisMaxSide, 853)
        XCTAssertEqual(c.evaluate(snapshot(thermal: .nominal), now: 3).level, .normal, "heat level follows the system immediately")
    }

    func testBatteryAndPowerSaving() {
        let c = LoadController()
        XCTAssertEqual(c.evaluate(snapshot(battery: 0.15), now: 0).level, .reduced)
        XCTAssertEqual(c.evaluate(snapshot(battery: 0.05), now: 1).level, .minimal)
        XCTAssertEqual(c.evaluate(snapshot(battery: 0.05, charging: true), now: 2).level, .normal, "plugged in: no saving")
        XCTAssertEqual(c.evaluate(snapshot(battery: nil), now: 3).level, .normal, "unknown battery")
        XCTAssertEqual(c.evaluate(snapshot(lowPower: true), now: 4).reasons, [.lowPowerMode])
    }

    func testEcoModeAndWorstReasonWins() {
        let c = LoadController()
        c.ecoMode = true
        XCTAssertEqual(c.evaluate(snapshot(), now: 0).level, .reduced)
        let d = c.evaluate(snapshot(thermal: .critical, battery: 0.1), now: 1)
        XCTAssertEqual(d.level, .paused)
        XCTAssertEqual(Set(d.reasons), [.critical, .lowBattery, .ecoMode])
    }
}

/// The first real game (2026-12-12): reading the scoreboard (≈143 ms, once a second) was counted as a
/// per-frame cost, so the load controller dropped to 2.5 fps for 82 minutes on a cool phone.
final class ScoreboardDoesNotThrottleTests: XCTestCase {
    func testScoreboardReadingIsNotAPerFrameCost() {
        let t = SessionTelemetry(window: 120)
        for i in 0..<100 {
            t.record("pose_ms", milliseconds: 16)
            t.record("net_ms", milliseconds: 3)
            if i % 10 == 0 { t.record("score_ocr_ms", milliseconds: 150) }
        }
        let s = t.snapshot()
        XCTAssertEqual(s.analysisMillisecondsP95, 19, accuracy: 1e-9)
        XCTAssertEqual(s.analysisMillisecondsPerFrame, 19, accuracy: 1e-9)
        XCTAssertNotNil(s.stages["score_ocr_ms"], "still reported in diagnostics")

        let load = LoadController()
        var decision = load.evaluate(s, now: 0)
        for k in 1...30 { decision = load.evaluate(s, now: Double(k) * 2) }
        XCTAssertEqual(load.processingLevel, .normal, "no throttling for a game-day phone that is cool")
        XCTAssertEqual(decision.analysisFPS, 10)
    }
}
