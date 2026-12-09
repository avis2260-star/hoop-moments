import Foundation
import XCTest
@testable import Capture
import Trigger

final class FrameRingBufferTests: XCTestCase {
    func testBoundedByDurationAndCount() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 1.0, maxCount: 5)
        for i in 0..<30 { ring.append(FakeFrame(timestamp: Double(i) / 30, contrast: 10)) }
        XCTAssertEqual(ring.count, 5, "count cap")
        let slow = FrameRingBuffer<FakeFrame>(maxDuration: 1.0, maxCount: 100)
        for i in 0..<30 { slow.append(FakeFrame(timestamp: Double(i) * 0.25, contrast: 10)) }
        XCTAssertEqual(slow.frames(from: 0, to: 100).map(\.timestamp), [6.25, 6.5, 6.75, 7.0, 7.25], "1 s window")
    }

    func testClockResetClearsBuffer() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 5, maxCount: 50)
        ring.append(FakeFrame(timestamp: 100, contrast: 1))
        ring.append(FakeFrame(timestamp: 0.5, contrast: 1))
        XCTAssertEqual(ring.count, 1)
        XCTAssertEqual(ring.latestTimestamp, 0.5)
    }

    func testBestFrameIsTheSharpest() {
        let frames = [FakeFrame(timestamp: 9.7, contrast: 20), FakeFrame(timestamp: 9.8, contrast: 90),
                      FakeFrame(timestamp: 9.9, contrast: 40), FakeFrame(timestamp: 10.0, contrast: 30)]
        XCTAssertEqual(BestFrameSelector.select(from: frames, for: candidate(10.0), window: 0.6)?.timestamp, 9.8,
                       "the peak may be before the trigger: analysis is late")
    }

    func testTimePenaltyBreaksNearTies() {
        let frames = [FakeFrame(timestamp: 9.4, contrast: 50), FakeFrame(timestamp: 10.0, contrast: 48)]
        XCTAssertEqual(BestFrameSelector.select(from: frames, for: candidate(10.0), window: 0.6)?.timestamp, 10.0)
    }

    func testSharpnessOfFlatImageIsZero() {
        XCTAssertEqual(BestFrameSelector.sharpness(ImageFrame(width: 10, height: 10, color: .gray(90), format: .gray8)), 0)
    }
}

final class BufferedFrameCapturerTests: XCTestCase {
    private func makeCapturer(_ ring: FrameRingBuffer<FakeFrame>, encode: @escaping (FakeFrame) throws -> CapturedImage = { f in
        CapturedImage(data: Data([f.contrast]), fileExtension: "heic", timestamp: f.timestamp, width: 64, height: 64)
    }) -> BufferedFrameCapturer<FakeFrame> {
        BufferedFrameCapturer(buffer: ring, lookBefore: 0.6, lookAfter: 0.3, work: ImmediateTaskQueue(), encode: encode)
    }

    func testWaitsForFramesAfterTheTriggerThenPicksSharpest() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 3, maxCount: 100)
        let capturer = makeCapturer(ring)
        for (t, c) in [(9.2, 99), (9.5, 30), (9.8, 60), (10.0, 20)] { ring.append(FakeFrame(timestamp: t, contrast: UInt8(c))) }
        var result: Result<CapturedImage, CaptureError>?
        capturer.capture(for: candidate(10.0)) { result = $0 }
        XCTAssertNil(result, "must wait until 10.3 to see frames after the trigger")
        ring.append(FakeFrame(timestamp: 10.2, contrast: 80)); capturer.framesDidAdvance()
        XCTAssertNil(result)
        ring.append(FakeFrame(timestamp: 10.3, contrast: 10)); capturer.framesDidAdvance()
        XCTAssertEqual(try result?.get().timestamp, 10.2, "9.2 is outside the 0.6 s look-back")
    }

    func testCancelResolvesWithWhatIsBuffered() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 3, maxCount: 100)
        let capturer = makeCapturer(ring)
        ring.append(FakeFrame(timestamp: 10.0, contrast: 50))
        var result: Result<CapturedImage, CaptureError>?
        capturer.capture(for: candidate(10.0)) { result = $0 }
        capturer.cancelPending()
        XCTAssertEqual(try result?.get().timestamp, 10.0)
    }

    func testNoFramesGivesNoFrameAvailable() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 3, maxCount: 100)
        let capturer = makeCapturer(ring)
        var result: Result<CapturedImage, CaptureError>?
        capturer.capture(for: candidate(10.0)) { result = $0 }
        capturer.cancelPending()
        guard case .failure(.noFrameAvailable)? = result else { return XCTFail("\(String(describing: result))") }
    }

    func testEncoderErrorsAreMapped() {
        struct Bad: Error {}
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 3, maxCount: 100)
        let capturer = makeCapturer(ring) { _ in throw Bad() }
        ring.append(FakeFrame(timestamp: 10.0, contrast: 50))
        ring.append(FakeFrame(timestamp: 10.5, contrast: 50))
        var result: Result<CapturedImage, CaptureError>?
        capturer.capture(for: candidate(10.0)) { result = $0 }
        guard case .failure(.encodingFailed)? = result else { return XCTFail("\(String(describing: result))") }
    }

    func testEndToEndWithManager() {
        let ring = FrameRingBuffer<FakeFrame>(maxDuration: 3, maxCount: 100)
        let capturer = makeCapturer(ring)
        let store = FakeStore()
        let m = CaptureManager(policy: .init(cooldown: 1), capturer: capturer, store: store,
                               storageQueue: ImmediateTaskQueue(), callbackQueue: ImmediateTaskQueue())
        m.start()
        var t = 0.0
        func tick() { ring.append(FakeFrame(timestamp: t, contrast: UInt8(Int(t * 30) % 7 * 10))); capturer.framesDidAdvance(); t += 1.0 / 30 }
        for _ in 0..<30 { tick() }
        XCTAssertNil(m.handle(candidate(t)))
        XCTAssertEqual(m.handle(candidate(t + 0.05)), .busy, "still waiting for frames after the trigger")
        for _ in 0..<10 { tick() }
        XCTAssertEqual(store.saved.count, 1)
        XCTAssertEqual(m.capturesInFlight, 0)
    }
}

final class PlaneDownscalerTests: XCTestCase {
    private func plane(_ w: Int, _ h: Int, stride: Int? = nil, _ value: (Int, Int) -> UInt8) -> [UInt8] {
        let s = stride ?? w
        var p = [UInt8](repeating: 255, count: s * h)  // padding bytes = 255 must never be read
        for y in 0..<h { for x in 0..<w { p[y * s + x] = value(x, y) } }
        return p
    }

    func testUniformPlaneWithRowPadding() {
        let p = plane(400, 300, stride: 448) { _, _ in 77 }
        let out = p.withUnsafeBufferPointer { PlaneDownscaler.downscale($0.baseAddress!, bytesPerRow: 448, width: 400, height: 300, maxSide: 100) }
        XCTAssertEqual(out.width, 100)
        XCTAssertEqual(out.height, 75)
        XCTAssertEqual(out.format, .gray8)
        XCTAssertTrue(out.pixels.allSatisfy { $0 == 77 })
    }

    func testAveragesBlocks() {
        // left half 0, right half 200 -> 2x1 output
        let p = plane(8, 4) { x, _ in x < 4 ? 0 : 200 }
        let out = p.withUnsafeBufferPointer { PlaneDownscaler.downscale($0.baseAddress!, bytesPerRow: 8, width: 8, height: 4, maxSide: 2) }
        XCTAssertEqual(out.pixels, [0, 200])
    }

    func testCropAndNoUpscale() {
        let p = plane(100, 100) { x, y in (x >= 50 && y >= 50) ? 10 : 250 }
        let out = p.withUnsafeBufferPointer {
            PlaneDownscaler.downscale($0.baseAddress!, bytesPerRow: 100, width: 100, height: 100,
                                      crop: PixelRect(x1: 50, y1: 50, x2: 90, y2: 70), maxSide: 500)
        }
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 20)
        XCTAssertTrue(out.pixels.allSatisfy { $0 == 10 })
    }

    func testRoiRectWithMargin() throws {
        let roi = try ROI(name: "hoop", x: 0.4, y: 0.1, width: 0.2, height: 0.2)
        XCTAssertEqual(PlaneDownscaler.roiRect(roi, margin: 0.25, width: 1000, height: 1000), PixelRect(x1: 350, y1: 50, x2: 650, y2: 350))
        let edge = try ROI(name: "e", x: 0.0, y: 0.0, width: 0.2, height: 0.2)
        XCTAssertEqual(PlaneDownscaler.roiRect(edge, margin: 0.5, width: 1000, height: 1000), PixelRect(x1: 0, y1: 0, x2: 300, y2: 300))
    }
}

final class AnalysisPacerTests: XCTestCase {
    private func analysed(_ pacer: inout AnalysisPacer, fps: Double, seconds: Double, busy: (Int) -> Bool = { _ in false }) -> Int {
        var n = 0
        for i in 0..<Int(fps * seconds) where pacer.shouldAnalyse(at: Double(i) / fps, analysisBusy: busy(i)) { n += 1 }
        return n
    }

    func testThirtyFpsCameraTenFpsAnalysis() {
        var p = AnalysisPacer(targetFPS: 10)
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 3), 30)
    }

    func testBusyAnalysisDropsFrames() {
        var p = AnalysisPacer(targetFPS: 30)
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 1) { $0 % 2 == 1 }, 15)
    }

    func testHeatLowersTheRate() {
        var p = AnalysisPacer(targetFPS: 10)
        p.setThermal(.fair)
        XCTAssertEqual(p.effectiveFPS, 10)
        p.setThermal(.serious)
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 2), 10)
        p.reset()
        p.setThermal(.critical)
        XCTAssertEqual(p.effectiveFPS, 2)
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 2), 4)
    }

    func testPausedAnalysesNothing() {
        var p = AnalysisPacer(targetFPS: 10)
        p.paused = true
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 2), 0)
        p.paused = false
        XCTAssertEqual(analysed(&p, fps: 30, seconds: 1), 10)
    }

    func testDroppedSlotsCountedOncePerSlot() {
        var p = AnalysisPacer(targetFPS: 10)
        // analysis takes ~0.25 s: busy for the 7 camera frames after each analysed one
        var busyUntil = -1.0
        var analysedCount = 0
        for i in 0..<30 {
            let t = Double(i) / 30
            if p.shouldAnalyse(at: t, analysisBusy: t < busyUntil) {
                analysedCount += 1
                busyUntil = t + 0.25
            }
        }
        XCTAssertEqual(analysedCount, 4)
        XCTAssertEqual(p.droppedSlots, 7, "missed 10 fps slots (~2 per 0.25 s analysis), not every busy camera frame (~20)")
    }

    func testClockResetDoesNotStall() {
        var p = AnalysisPacer(targetFPS: 10)
        XCTAssertTrue(p.shouldAnalyse(at: 500, analysisBusy: false))
        XCTAssertTrue(p.shouldAnalyse(at: 0, analysisBusy: false))
    }
}

final class TriggerMomentSourceTests: XCTestCase {
    /// Stage-1 engine (motion only) behind the generic `MomentSource`: motion inside the hoop ROI
    /// becomes a candidate whose region is that ROI.
    func testEngineDecisionBecomesCandidate() throws {
        let engine = try TriggerEngine(config: .default, detector: nil, mode: .motionOnly)
        let source = TriggerMomentSource(engine: engine)
        let roi = try XCTUnwrap(engine.config.rois.first)
        var found: MomentCandidate?
        for i in 0..<20 {
            var frame = ImageFrame(width: 320, height: 180, color: .gray(60), format: .gray8)
            if i >= 5 {  // high-contrast blocks flickering inside the ROI only
                let box = roi.box(frameWidth: 320, frameHeight: 180).integerBounds
                for y in box.y1..<box.y2 {
                    for x in box.x1..<box.x2 where ((x / 8) + (y / 8) + i) % 2 == 0 { frame.pixels[y * 320 + x] = 240 }
                }
            }
            if let c = try source.evaluate(AnalysisFrame(image: frame, timestamp: Double(i) / 10, sourceWidth: 3840, sourceHeight: 2160)) {
                found = c
                break
            }
        }
        let c = try XCTUnwrap(found, "motion in the ROI must trigger")
        XCTAssertEqual(c.roiName, roi.name)
        XCTAssertEqual(c.region, BoundingBox(x: roi.x, y: roi.y, width: roi.width, height: roi.height))
        XCTAssertNotNil(source.lastDecision)
    }

    func testStaticSceneGivesNothing() throws {
        let source = TriggerMomentSource(engine: try TriggerEngine(config: .default, detector: nil, mode: .motionOnly))
        let frame = ImageFrame(width: 320, height: 180, color: .gray(60), format: .gray8)
        for i in 0..<10 {
            XCTAssertNil(try source.evaluate(AnalysisFrame(image: frame, timestamp: Double(i) / 10, sourceWidth: 320, sourceHeight: 180)))
        }
    }
}
