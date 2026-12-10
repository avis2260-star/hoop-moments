import Foundation
@testable import Moments
import Trigger
import XCTest

final class SmartFramingTests: XCTestCase {
    let aspect = 16.0 / 9.0

    func testPhotoCloseUpAroundTheSmallPlayer() throws {
        let player = BoundingBox(x: 0.60, y: 0.40, width: 0.04, height: 0.15)
        let c = try XCTUnwrap(SmartFraming.photoCrop(player, frameAspect: aspect))
        XCTAssertEqual(c.height, 0.5, accuracy: 1e-9, "never below half the frame (sharp from 4K)")
        XCTAssertEqual(c.width / c.height * aspect, 0.8, accuracy: 1e-9, "4:5 portrait")
        XCTAssertTrue(c.x <= player.x && c.maxX >= player.maxX && c.y <= player.y && c.maxY >= player.maxY, "the player is inside")
        XCTAssertGreaterThan(player.y - c.y, c.maxY - player.maxY, "more room above (ball, hoop)")
    }

    func testCropStaysInsideTheFrame() throws {
        let corner = BoundingBox(x: 0.95, y: 0.80, width: 0.04, height: 0.18)
        let c = try XCTUnwrap(SmartFraming.photoCrop(corner, frameAspect: aspect))
        XCTAssertGreaterThanOrEqual(c.x, 0)
        XCTAssertLessThanOrEqual(c.maxX, 1 + 1e-9)
        XCTAssertLessThanOrEqual(c.maxY, 1 + 1e-9)
    }

    func testNoZoomWithoutAPlayerOrWhenTheyFillThePicture() {
        XCTAssertNil(SmartFraming.photoCrop(nil, frameAspect: aspect))
        XCTAssertNil(SmartFraming.clipCrop(BoundingBox(x: 0.2, y: 0.05, width: 0.3, height: 0.9), frameAspect: aspect))
    }

    func testClipPushesInBeforeTheMomentAndPullsOutAfter() throws {
        let player = BoundingBox(x: 0.4, y: 0.4, width: 0.05, height: 0.15)
        let m = try XCTUnwrap(SmartFraming.clipMove(player, frameAspect: aspect, momentAt: 3, duration: 5))
        XCTAssertEqual(m.crop.width, m.crop.height, accuracy: 1e-9, "same shape as the video (16:9 of a 16:9 frame)")
        XCTAssertEqual(m.zoomInEnd, 2.5, accuracy: 1e-9, "close half a second before the moment")
        XCTAssertEqual(m.zoomInStart, 1.7, accuracy: 1e-9)
        XCTAssertEqual(m.zoomOutStart, 3.9, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(m.zoomOutEnd, 5 + 1e-9, "back to wide before the clip ends")
        XCTAssertNil(SmartFraming.clipMove(player, frameAspect: aspect, momentAt: 0.5, duration: 1))
    }
}
