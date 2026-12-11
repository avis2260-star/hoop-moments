import XCTest
@testable import AppState

final class SplashMotionTests: XCTestCase {
    func testSpringOvershootsAndSettles() {
        XCTAssertEqual(SplashMotion.spring(0), 0, accuracy: 1e-9)
        XCTAssertEqual(SplashMotion.spring(1), 1)
        let peak = stride(from: 0.0, through: 1, by: 0.01).map(SplashMotion.spring).max()!
        XCTAssertGreaterThan(peak, 1.02, "a little overshoot")
        XCTAssertLessThan(peak, 1.15, "not cartoonish")
    }

    func testBallFallsBouncesLowerAndRests() {
        let f = SplashMotion.Fall(height: 100)
        XCTAssertEqual(f.state(at: 0).above, 100)
        XCTAssertEqual(f.state(at: f.fallTime).above, 0, accuracy: 1e-6)
        XCTAssertLessThan(f.state(at: f.fallTime).squash, 0.8, "squashes on the floor")
        XCTAssertEqual(f.state(at: f.fallTime / 2).squash, 1, "round in the air")
        let firstUp = stride(from: f.fallTime, through: f.fallTime + 0.6, by: 0.005).map { f.state(at: $0).above }.max()!
        XCTAssertEqual(firstUp, 30, accuracy: 0.5, "first bounce: 30% of the drop")
        XCTAssertEqual(f.state(at: f.settleTime + 0.1).above, 0)
        XCTAssertLessThan(f.settleTime, 1.2, "done before the splash ends")
    }
}
