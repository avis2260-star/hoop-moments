import Trigger
import XCTest

final class MotionDetectorTests: XCTestCase {
    private var detector: MotionDetector!

    override func setUpWithError() throws {
        let rois = [try ROI(name: "right", x: 0.5, y: 0, width: 0.5, height: 0.5),
                    try ROI(name: "left", x: 0, y: 0, width: 0.4, height: 0.5)]
        detector = MotionDetector(rois: rois, width: 320, height: 180, blurKernel: 5, pixelDiffThreshold: 25)
    }

    func testFirstFrameIsWarmUp() {
        let r = detector.update(TestFrames.blank())
        XCTAssertFalse(r.warmedUp)
        XCTAssertEqual(r.globalRatio, 0)
        XCTAssertEqual(Set(r.roiRatios.keys), ["right", "left"])
    }

    func testStaticSceneHasNoMotion() {
        var r = detector.update(TestFrames.blank())
        for _ in 0..<4 { r = detector.update(TestFrames.blank()) }
        XCTAssertTrue(r.warmedUp)
        XCTAssertEqual(r.globalRatio, 0)
        XCTAssertEqual(r.strongestROI.ratio, 0)
    }

    func testSensorNoiseIsIgnored() {
        var rng = LCG(seed: 3)
        var r: MotionResult?
        for _ in 0..<6 {
            var f = TestFrames.blank()
            for i in 0..<f.pixels.count where i % 4 != 3 {
                f.pixels[i] = UInt8(Int(f.pixels[i]) + Int(rng.next() % 13) - 6)
            }
            r = detector.update(f)
        }
        XCTAssertLessThan(r!.globalRatio, 0.001)
    }

    func testMotionIsAttributedToTheRightROI() {
        _ = detector.update(TestFrames.withSquare(x: 200, y: 30))
        let r = detector.update(TestFrames.withSquare(x: 240, y: 30))
        XCTAssertGreaterThan(r.roiRatios["right"]!, 0.01)
        XCTAssertEqual(r.roiRatios["left"], 0)
        XCTAssertEqual(r.strongestROI.name, "right")
        XCTAssertEqual(r.rois(above: 0.001), ["right"])
    }

    func testMotionOutsideROIs() {
        _ = detector.update(TestFrames.withSquare(x: 150, y: 140))
        let r = detector.update(TestFrames.withSquare(x: 180, y: 140))  // bottom half: no ROI there
        XCTAssertGreaterThan(r.globalRatio, 0)
        XCTAssertEqual(r.roiRatios.values.max(), 0)
    }

    func testResolutionIndependent() {
        var a = ImageFrame(width: 1280, height: 720, color: .gray(80))
        var b = a
        a.fill(PixelRect(x1: 800, y1: 120, x2: 880, y2: 200), .gray(255))  // right ROI in 1280x720 coordinates
        b.fill(PixelRect(x1: 960, y1: 120, x2: 1040, y2: 200), .gray(255))
        _ = detector.update(a)
        let r = detector.update(b)
        XCTAssertGreaterThan(r.roiRatios["right"]!, 0.01)
        XCTAssertEqual(r.roiRatios["left"], 0)
    }

    func testAcceptsGrayFrames() throws {
        let g1 = ImageFrame(width: 320, height: 180, color: .gray(80), format: .gray8)
        var g2 = g1
        g2.fill(PixelRect(x1: 200, y1: 30, x2: 220, y2: 50), .gray(255))
        _ = detector.update(g1)
        XCTAssertGreaterThan(detector.update(g2).globalRatio, 0)
    }

    func testResetAndPreparedPath() {
        _ = detector.update(TestFrames.blank())
        detector.reset()
        XCTAssertFalse(detector.update(TestFrames.blank()).warmedUp)

        // update(prepared:) is equivalent to update(_:)
        let other = MotionDetector(rois: [try! ROI(name: "right", x: 0.5, y: 0, width: 0.5, height: 0.5)])
        let a = TestFrames.withSquare(x: 200, y: 30), b = TestFrames.withSquare(x: 240, y: 30)
        _ = other.update(prepared: other.prepare(a))
        detector.reset()
        _ = detector.update(a)
        XCTAssertEqual(other.update(prepared: other.prepare(b)).roiRatios["right"], detector.update(b).roiRatios["right"])
    }

    func testInvalidFrameRejected() {
        XCTAssertThrowsError(try ImageFrame(width: 0, height: 0, format: .gray8, pixels: []))
        XCTAssertThrowsError(try ImageFrame(width: 2, height: 2, format: .bgra8, pixels: [0, 0, 0]))
    }
}
