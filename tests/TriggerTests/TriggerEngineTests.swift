import Foundation
import Trigger
import XCTest

/// TriggerEngine behaviour: preferred object trigger, strong-motion fallback, cooldown, modes.
private let fps = 10.0

private func feed(_ engine: TriggerEngine, _ frames: [ImageFrame], t0: Double = 0) throws -> [TriggerDecision] {
    try frames.enumerated().map { try engine.process($0.element, timestamp: t0 + Double($0.offset) / fps) }
}

private func captures(_ decisions: [TriggerDecision]) -> [TriggerDecision] {
    decisions.filter(\.shouldCapture)
}

final class CombinedModeTests: XCTestCase {
    func testStaticSceneNeverRunsTheModel() throws {
        let det = CallbackDetector(ballAtCenter())
        let engine = try TriggerEngine(config: makeConfig(), detector: det, mode: .combined)
        XCTAssertTrue(captures(try feed(engine, Array(repeating: TestFrames.blank(), count: 30))).isEmpty)
        XCTAssertEqual(det.calls, 0, "detector must stay idle without motion (gatekeeper)")
    }

    func testMotionPlusBallFiresObjectTrigger() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(ballAtCenter(confidence: 0.9)), mode: .combined)
        let shots = captures(try feed(engine, TestFrames.smallMotion(5)))
        XCTAssertEqual(shots.count, 1)
        XCTAssertEqual(shots[0].frameIndex, 1)  // frame 0 is the motion warm-up
        XCTAssertEqual(shots[0].reason, .objectDetection)
        XCTAssertEqual(shots[0].roiName, "hoop")
        XCTAssertTrue(shots[0].detectorRan)
    }

    func testMotionWithoutBallDoesNotFire() throws {
        let det = CallbackDetector(nothingDetected)
        let engine = try TriggerEngine(config: makeConfig(), detector: det, mode: .combined)
        XCTAssertTrue(captures(try feed(engine, TestFrames.smallMotion(30))).isEmpty)
        XCTAssertGreaterThan(det.calls, 0)
    }

    func testLowConfidenceAndWrongLabelIgnored() throws {
        for body in [ballAtCenter(confidence: 0.3), ballAtCenter(confidence: 0.95, label: "hoop")] {
            let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(body), mode: .combined)
            XCTAssertTrue(captures(try feed(engine, TestFrames.smallMotion(20))).isEmpty)
        }
    }

    func testTriggerLabelsConfigurable() throws {
        let cfg = try makeConfig(["detection": ["trigger_labels": ["ball", "hoop"]]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(ballAtCenter(confidence: 0.95, label: "hoop")), mode: .combined)
        XCTAssertEqual(captures(try feed(engine, TestFrames.smallMotion(5))).count, 1)
    }

    func testModelCadenceRunEveryNFrames() throws {
        let det = CallbackDetector(nothingDetected)
        let engine = try TriggerEngine(config: makeConfig(["detection": ["run_every_n_frames": 3]]), detector: det, mode: .combined)
        let out = try feed(engine, TestFrames.smallMotion(31))  // 30 frames with motion after warm-up
        XCTAssertEqual(det.calls, 10)
        XCTAssertEqual(engine.stats.detectorRuns, 10)
        XCTAssertEqual(out.filter(\.detectorRan).count, 10)
    }

    func testLightingJumpIsIgnored() throws {
        let det = CallbackDetector(ballAtCenter())
        let engine = try TriggerEngine(config: makeConfig(), detector: det, mode: .combined)
        let frames = Array(repeating: TestFrames.blank(80), count: 3) + Array(repeating: TestFrames.blank(200), count: 3)
        let out = try feed(engine, frames)
        XCTAssertTrue(captures(out).isEmpty)
        XCTAssertTrue(out[3].lightingChange)
        XCTAssertEqual(engine.stats.lightingChanges, 1)
        XCTAssertEqual(det.calls, 0)
    }

    func testDetectionOutsideROIIsDropped() throws {
        let farAway = CallbackDetector { _ in
            [Detection(label: "ball", boundingBox: BoundingBox(x: -500, y: -500, width: 10, height: 10), confidence: 0.99)]
        }
        let engine = try TriggerEngine(config: makeConfig(), detector: farAway, mode: .combined)
        XCTAssertTrue(captures(try feed(engine, TestFrames.smallMotion(10))).isEmpty)
    }
}

final class FallbackTests: XCTestCase {
    func testStrongMotionFallbackAfterConsecutiveFrames() throws {
        let cfg = try makeConfig(["motion": ["strong_motion_consecutive_frames": 3]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(nothingDetected), mode: .combined)
        let out = try feed(engine, [TestFrames.blank()] + TestFrames.strongMotion(6))
        XCTAssertGreaterThan(out[1].motion.roiRatios["hoop"]!, cfg.motion.strongMotionRatio)
        let shots = captures(out)
        XCTAssertEqual(shots.count, 1)
        XCTAssertEqual(shots[0].reason, .strongMotionFallback)
        XCTAssertEqual(shots[0].frameIndex, 3)  // 3rd consecutive strong frame
    }

    func testShortBurstOfStrongMotionDoesNotFire() throws {
        let cfg = try makeConfig(["motion": ["strong_motion_consecutive_frames": 3]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(nothingDetected), mode: .combined)
        // one textured frame = 2 strong diffs (appear + disappear) < 3 consecutive required
        let quiet = Array(repeating: TestFrames.blank(), count: 3)
        let frames = [TestFrames.blank()] + TestFrames.strongMotion(1) + quiet + TestFrames.strongMotion(1, seed: 5) + quiet
        XCTAssertTrue(captures(try feed(engine, frames)).isEmpty)
    }

    func testObjectTriggerPreferredOverFallback() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(ballAtCenter()), mode: .combined)
        let shots = captures(try feed(engine, [TestFrames.blank()] + TestFrames.strongMotion(6)))
        XCTAssertEqual(shots.first?.reason, .objectDetection)
    }

    func testFallbackUsesLongerCooldown() throws {
        let cfg = try makeConfig(["cooldown_seconds": 1.0, "fallback_cooldown_seconds": 3.0])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(nothingDetected), mode: .combined)
        let times = captures(try feed(engine, [TestFrames.blank()] + TestFrames.strongMotion(80))).map(\.timestamp)  // 8 s scramble
        XCTAssertGreaterThanOrEqual(times.count, 2)
        for (a, b) in zip(times, times.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 3.0 - 1e-9) }
        XCTAssertGreaterThan(engine.stats.suppressedByCooldown, 0)
    }

    func testObjectsModeHasNoFallback() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(nothingDetected), mode: .objects)
        XCTAssertTrue(captures(try feed(engine, [TestFrames.blank()] + TestFrames.strongMotion(20))).isEmpty)
    }
}

final class CooldownTests: XCTestCase {
    func testCooldownBlocksThenAllows() throws {
        let cfg = try makeConfig(["cooldown_seconds": 2.0, "detection": ["run_every_n_frames": 1, "run_during_cooldown": true]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(ballAtCenter()), mode: .combined)
        let out = try feed(engine, TestFrames.smallMotion(61))  // 6 s of ball + motion at 10 fps
        let times = captures(out).map(\.timestamp)
        XCTAssertEqual(times.count, 3)
        for (got, want) in zip(times, [0.1, 2.1, 4.1]) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        let blocked = out.filter(\.suppressed)
        XCTAssertFalse(blocked.isEmpty)
        XCTAssertTrue(blocked.allSatisfy { $0.blockedBy == .cooldown && $0.candidate == .objectDetection })
        XCTAssertEqual(engine.stats.suppressedByCooldown, blocked.count)
        XCTAssertEqual(out[11].cooldownRemaining, 1.0, accuracy: 1e-9)
    }

    func testDetectorSkippedDuringCooldownByDefault() throws {
        let det = CallbackDetector(ballAtCenter())
        let cfg = try makeConfig(["cooldown_seconds": 2.0, "detection": ["run_every_n_frames": 1]])
        let engine = try TriggerEngine(config: cfg, detector: det, mode: .combined)
        let out = try feed(engine, TestFrames.smallMotion(15))  // capture at 0.1 s, cooldown until 2.1 s
        XCTAssertEqual(captures(out).count, 1)
        XCTAssertEqual(det.calls, 1, "model must not run while the cooldown is active")
        XCTAssertEqual(engine.stats.detectionsSkippedCooldown, 13)
    }

    func testCooldownPreventsFloodingInMotionOnly() throws {
        let engine = try TriggerEngine(config: makeConfig(["cooldown_seconds": 2.0]), detector: nil, mode: .motionOnly)
        let shots = captures(try feed(engine, TestFrames.smallMotion(101)))  // 10 s of constant ROI motion
        XCTAssertEqual(shots.count, 5)
        XCTAssertTrue(shots.allSatisfy { $0.reason == .motion })
        let times = shots.map(\.timestamp)
        for (a, b) in zip(times, times.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 2.0 - 1e-9) }
    }

    func testZeroCooldownAllowsEveryFrame() throws {
        let cfg = try makeConfig(["cooldown_seconds": 0.0, "detection": ["run_every_n_frames": 1]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(ballAtCenter()), mode: .combined)
        XCTAssertEqual(captures(try feed(engine, TestFrames.smallMotion(6))).count, 5)
    }

    func testClockGoingBackwardsResetsCooldown() throws {
        let cfg = try makeConfig(["cooldown_seconds": 5.0, "detection": ["run_every_n_frames": 1]])
        let engine = try TriggerEngine(config: cfg, detector: CallbackDetector(ballAtCenter()), mode: .combined)
        XCTAssertEqual(captures(try feed(engine, TestFrames.smallMotion(3), t0: 100)).count, 1)
        XCTAssertEqual(captures(try feed(engine, TestFrames.smallMotion(3), t0: 0)).count, 1)  // new clip at t=0
    }

    func testResetClearsState() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(ballAtCenter()), mode: .combined)
        _ = try feed(engine, TestFrames.smallMotion(5))
        engine.reset()
        XCTAssertNil(engine.lastCaptureTimestamp)
        XCTAssertEqual(engine.stats.frames, 0)
        XCTAssertEqual(captures(try feed(engine, TestFrames.smallMotion(5))).count, 1)
    }
}

final class ModesAndAPITests: XCTestCase {
    func testObjectsModeRunsWithoutMotion() throws {
        let engine = try TriggerEngine(config: makeConfig(["detection": ["run_every_n_frames": 1]]),
                                       detector: CallbackDetector(ballAtCenter()), mode: .objects)
        let shots = captures(try feed(engine, Array(repeating: TestFrames.blank(), count: 5)))
        XCTAssertEqual(shots.count, 1)
        XCTAssertEqual(shots[0].frameIndex, 0)
        XCTAssertEqual(shots[0].reason, .objectDetection)
    }

    func testMotionOnlyNeedsNoDetectorOthersDo() throws {
        XCTAssertNoThrow(try TriggerEngine(config: makeConfig(), detector: nil, mode: .motionOnly))
        for mode in [TriggerMode.objects, .combined] {
            XCTAssertThrowsError(try TriggerEngine(config: makeConfig(), detector: nil, mode: mode)) {
                XCTAssertEqual($0 as? TriggerEngineError, .detectorRequired(mode))
            }
        }
    }

    func testMakeBuildsDefaultDetector() throws {
        let engine = try TriggerEngine.make(config: makeConfig(["model": ["backend": "color"]]))
        XCTAssertEqual(engine.mode, .combined)
        XCTAssertEqual((engine.detector as? HoopBallDetector)?.backend, .color)
    }

    func testDecisionIsJSONEncodable() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector(ballAtCenter()), mode: .combined)
        let d = try XCTUnwrap(captures(try feed(engine, TestFrames.smallMotion(3))).first)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as! [String: Any]
        XCTAssertEqual(json["reason"] as? String, "object_detection")
        let detections = try XCTUnwrap(json["detections"] as? [[String: Any]])
        XCTAssertEqual(detections.first?["label"] as? String, "ball")
        XCTAssertNotNil(detections.first?["boundingBox"])
    }

    func testInvalidTimestamp() throws {
        let engine = try TriggerEngine(config: makeConfig(), detector: nil, mode: .motionOnly)
        XCTAssertThrowsError(try engine.process(TestFrames.blank(), timestamp: .nan)) {
            XCTAssertEqual($0 as? TriggerEngineError, .invalidTimestamp)
        }
    }

    func testDetectorErrorsPropagate() throws {
        struct Boom: Error {}
        let engine = try TriggerEngine(config: makeConfig(), detector: CallbackDetector { _ in throw Boom() }, mode: .combined)
        _ = try engine.process(TestFrames.smallMotion(2)[0], timestamp: 0)
        XCTAssertThrowsError(try engine.process(TestFrames.smallMotion(2)[1], timestamp: 0.1))
    }
}
