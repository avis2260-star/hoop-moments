import Foundation
import Trigger
import XCTest

private let wall = BGRColor(b: 90, g: 80, r: 70)
private let orange = BGRColor(b: 0, g: 120, r: 240)

private func court(width: Int = 320, height: Int = 180) -> ImageFrame {
    ImageFrame(width: width, height: height, color: wall)
}

final class ColorBallDetectorTests: XCTestCase {
    let detector = ColorBallDetector()

    func testFindsOrangeBall() throws {
        var img = court()
        img.fillCircle(cx: 200, cy: 60, radius: 10, orange)
        let dets = try detector.detect(in: img)
        XCTAssertEqual(dets.count, 1)
        XCTAssertEqual(dets[0].label, "ball")
        XCTAssertGreaterThan(dets[0].confidence, 0.7)
        XCTAssertGreaterThan(dets[0].boundingBox.iou(with: BoundingBox(x: 190, y: 50, width: 21, height: 21)), 0.7)
    }

    func testIgnoresNonBallShapesAndColours() throws {
        var img = court()
        img.fillCircle(cx: 60, cy: 60, radius: 10, BGRColor(b: 200, g: 80, r: 30))          // blue ball
        img.fill(PixelRect(x1: 100, y1: 119, x2: 160, y2: 122), BGRColor(b: 0, g: 0, r: 220)) // red rim
        img.fill(PixelRect(x1: 200, y1: 100, x2: 300, y2: 107), orange)                     // orange stripe
        img.fill(PixelRect(x1: 20, y1: 120, x2: 50, y2: 150), orange)                       // orange square
        XCTAssertEqual(try detector.detect(in: img), [])
    }

    func testGrayInputReturnsNothing() throws {
        XCTAssertEqual(try detector.detect(in: ImageFrame(width: 32, height: 32, color: .gray(100), format: .gray8)), [])
    }
}

final class ObjectDetectorInterfaceTests: XCTestCase {
    func testROICropAndCoordinatesMappedBack() throws {
        let det = CallbackDetector { _ in [Detection(label: "ball", boundingBox: BoundingBox(x: 10, y: 10, width: 20, height: 20), confidence: 0.9)] }
        let out = try det.detect(in: court(), roi: BoundingBox(x: 100, y: 50, width: 80, height: 60))
        XCTAssertEqual(det.lastImageSize?.width, 80)   // the backend only saw the crop
        XCTAssertEqual(det.lastImageSize?.height, 60)
        XCTAssertEqual(out.first?.boundingBox, BoundingBox(x: 110, y: 60, width: 20, height: 20))
    }

    func testDownscaleToMaxSideAndBack() throws {
        let det = CallbackDetector { _ in [Detection(label: "ball", boundingBox: BoundingBox(x: 10, y: 10, width: 20, height: 20), confidence: 0.9)] }
        let out = try det.detect(in: ImageFrame(width: 1920, height: 1080, color: .gray(0)), maxSide: 480)
        XCTAssertEqual(det.lastImageSize?.width, 480)
        XCTAssertEqual(out.first?.boundingBox, BoundingBox(x: 40, y: 40, width: 80, height: 80))
    }

    func testThresholdAndLabelFilter() throws {
        let dets = [
            Detection(label: "ball", boundingBox: BoundingBox(x: 0, y: 0, width: 5, height: 5), confidence: 0.3),
            Detection(label: "ball", boundingBox: BoundingBox(x: 5, y: 5, width: 5, height: 5), confidence: 0.8),
            Detection(label: "hoop", boundingBox: BoundingBox(x: 9, y: 9, width: 5, height: 5), confidence: 0.95),
        ]
        let det = CallbackDetector(confidenceThreshold: 0.5, labels: ["ball"]) { _ in dets }
        let out = try det.detect(in: court())
        XCTAssertEqual(out.map(\.label), ["ball"])
        XCTAssertEqual(out.map(\.confidence), [0.8])
    }

    func testROIOutsideFrameReturnsNothing() throws {
        let det = CallbackDetector { _ in [Detection(label: "ball", boundingBox: BoundingBox(x: 0, y: 0, width: 5, height: 5), confidence: 1)] }
        XCTAssertEqual(try det.detect(in: court(), roi: BoundingBox(x: 400, y: 300, width: 50, height: 50)), [])
        XCTAssertEqual(det.calls, 0)
    }

    func testDetectionJSONShape() throws {
        let d = Detection(label: "ball", boundingBox: BoundingBox(x: 1, y: 2, width: 3, height: 4), confidence: 0.5)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as! [String: Any]
        XCTAssertEqual(Set(json.keys), ["label", "boundingBox", "confidence"])
        XCTAssertEqual((json["boundingBox"] as! [String: Double])["width"], 3)
    }
}

final class HoopBallDetectorTests: XCTestCase {
    func testAutoFallsBackToColorWithoutModelOrLoader() throws {
        var cfg = TriggerConfig()
        cfg.model.path = "models/does_not_exist.mlpackage"
        let det = try HoopBallDetector.make(config: cfg, modelBaseURL: projectRoot) { _, _ in
            XCTFail("loader must not be called for a missing model"); return ColorBallDetector()
        }
        XCTAssertEqual(det.backend, .color)
        XCTAssertEqual(det.confidenceThreshold, cfg.detection.confidenceThreshold)
        var img = court()
        img.fillCircle(cx: 100, cy: 100, radius: 9, orange)
        XCTAssertEqual(try det.detect(in: img).first?.label, "ball")
    }

    func testAutoUsesModelLoaderWhenModelExists() throws {
        var cfg = TriggerConfig()
        cfg.model.path = "config/trigger_defaults.json"  // any existing file stands in for the model
        var loadedURL: URL?
        let det = try HoopBallDetector.make(config: cfg, modelBaseURL: projectRoot) { url, _ in
            loadedURL = url
            return CallbackDetector { _ in [] }
        }
        XCTAssertEqual(det.backend, .model)
        XCTAssertEqual(loadedURL?.lastPathComponent, "trigger_defaults.json")
    }

    func testCoreMLBackendRequiresLoaderAndFile() {
        var cfg = TriggerConfig()
        cfg.model.backend = .coreml
        XCTAssertThrowsError(try HoopBallDetector.make(config: cfg)) {
            XCTAssertEqual($0 as? HoopBallDetectorError, .modelLoaderUnavailable)
        }
        cfg.model.path = "models/missing.mlpackage"
        XCTAssertThrowsError(try HoopBallDetector.make(config: cfg, modelBaseURL: projectRoot) { _, _ in ColorBallDetector() }) {
            guard case HoopBallDetectorError.modelNotFound = $0 else { return XCTFail("\($0)") }
        }
    }
}

final class YOLOParsingTests: XCTestCase {
    let names = ["ball", "hoop"]

    func testYOLOv8LayoutWithNMS() throws {
        // candidates (cx, cy, w, h, score_ball, score_hoop), laid out (1, 6, N) like YOLOv8
        let cands: [[Float]] = [
            [100, 100, 20, 20, 0.90, 0.01],
            [102, 101, 20, 20, 0.80, 0.02],  // duplicate of the first -> removed by NMS
            [300, 80, 60, 40, 0.05, 0.70],   // hoop
            [400, 400, 10, 10, 0.10, 0.10],  // below threshold
        ]
        let values = (0..<6).flatMap { c in cands.map { $0[c] } }  // transpose -> channel-major
        let out = try YOLOOutputParser.parse(values: values, shape: [1, 6, 4], classNames: names)
        XCTAssertEqual(out.map(\.label), ["ball", "hoop"])
        XCTAssertEqual(out[0].confidence, 0.9, accuracy: 1e-6)
        XCTAssertEqual(out[0].boundingBox, BoundingBox(x: 90, y: 90, width: 20, height: 20))
    }

    func testYOLOv5LayoutUsesObjectness() throws {
        let out = try YOLOOutputParser.parse(values: [100, 100, 20, 20, 0.5, 0.9, 0.1], shape: [1, 1, 7], classNames: names)
        XCTAssertEqual(out[0].confidence, 0.45, accuracy: 1e-6)
    }

    func testLetterboxRoundTrip() throws {
        let t = LetterboxTransform(sourceWidth: 640, sourceHeight: 360, targetSize: 320)
        XCTAssertEqual(t.scale, 0.5)
        XCTAssertEqual(t.padX, 0)
        XCTAssertEqual(t.padY, 70)
        // (100, 50, 40, 40) in the original is (50, 95, 20, 20) in model space -> centre (60, 105)
        let out = try YOLOOutputParser.parse(values: [60, 105, 20, 20, 0.9, 0], shape: [1, 6], classNames: names,
                                             transform: t, imageWidth: 640, imageHeight: 360)
        let b = try XCTUnwrap(out.first).boundingBox
        XCTAssertEqual(b.x, 100, accuracy: 1e-3)
        XCTAssertEqual(b.y, 50, accuracy: 1e-3)
        XCTAssertEqual(b.width, 40, accuracy: 1e-3)
    }

    func testBadShapesThrow() {
        XCTAssertThrowsError(try YOLOOutputParser.parse(values: [Float](repeating: 0, count: 45), shape: [1, 9, 5], classNames: names))
        XCTAssertThrowsError(try YOLOOutputParser.parse(values: [0, 1], shape: [1, 6, 4], classNames: names))
    }
}
