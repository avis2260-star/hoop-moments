@testable import AppState
import XCTest

final class TelemetryClockTests: XCTestCase {
    func testElapsedCountsFromTheRealStart() {
        var now = 100.0
        let t = SessionTelemetry(clock: { now })
        now = 107.5  // app open, setup, camera starting…
        t.reset()
        now = 110.0  // camera running
        t.restartClock()
        XCTAssertEqual(t.snapshot().elapsed, 0, accuracy: 1e-9)
        now = 125.0
        XCTAssertEqual(t.snapshot().elapsed, 15, accuracy: 1e-9)
        t.reset()
        XCTAssertEqual(t.snapshot().elapsed, 0, accuracy: 1e-9, "reset starts the clock again")
    }
}
