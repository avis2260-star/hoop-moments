import Foundation
@testable import Moments
import Trigger
import XCTest

final class CourtSuggesterTests: XCTestCase {
    /// 320×180 frame: dark stands, a wooden floor trapezoid (top y=0.35 from x 0.2–0.8, bottom y=1 from x 0–1),
    /// white court lines and a few dark "players" standing on it.
    private func gym(players: [(x: Double, y: Double)] = [(0.4, 0.6), (0.6, 0.75), (0.25, 0.9)]) -> ImageFrame {
        let w = 320, h = 180
        var px = [UInt8](repeating: 0, count: w * h * 4)
        func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
            guard x >= 0, x < w, y >= 0, y < h else { return }
            let o = (y * w + x) * 4
            px[o] = c.2; px[o + 1] = c.1; px[o + 2] = c.0; px[o + 3] = 255  // BGRA from (r,g,b)
        }
        for y in 0..<h {
            let fy = Double(y) / Double(h)
            for x in 0..<w {
                let fx = Double(x) / Double(w)
                var c: (UInt8, UInt8, UInt8) = ((x * 7 + y * 13) % 3 == 0) ? (70, 60, 80) : (35, 30, 45)  // crowd
                if fy >= 0.35 {
                    let k = (fy - 0.35) / 0.65
                    let l = 0.2 * (1 - k), r = 1 - 0.2 * (1 - k)
                    if fx >= l && fx <= r { c = (196, 140, 82) }  // wood
                }
                set(x, y, c)
            }
        }
        // court lines: half-court line and a key
        for y in Int(0.35 * 180)..<h { set(160, y, (240, 240, 240)); set(161, y, (240, 240, 240)) }
        for x in 100..<220 { set(x, 120, (240, 240, 240)) }
        // players: dark rectangles standing on the floor (feet at y)
        for p in players {
            let fx = Int(p.x * Double(w)), fy = Int(p.y * Double(h))
            for y in (fy - 30)..<fy { for x in (fx - 5)..<(fx + 5) { set(x, y, (20, 30, 120)) } }
        }
        return try! ImageFrame(width: w, height: h, format: .bgra8, pixels: px)
    }

    func testFindsTheFloorTrapezoid() throws {
        let court = try XCTUnwrap(CourtSuggester.suggest(in: gym(), feet: [Point(x: 0.4, y: 0.6), Point(x: 0.6, y: 0.75)]))
        let c = court.corners
        XCTAssertEqual(c[0].y, 0.35, accuracy: 0.05, "top edge")
        XCTAssertEqual(c[0].x, 0.2, accuracy: 0.06, "top left")
        XCTAssertEqual(c[1].x, 0.8, accuracy: 0.06, "top right")
        XCTAssertEqual(c[2].y, 1.0, accuracy: 0.03, "bottom")
        XCTAssertEqual(c[3].x, 0.0, accuracy: 0.06, "bottom left")
        XCTAssertEqual(c[2].x, 1.0, accuracy: 0.06, "bottom right")
        for f in [Point(x: 0.4, y: 0.6), Point(x: 0.6, y: 0.75), Point(x: 0.25, y: 0.9)] {
            XCTAssertTrue(court.contains(f), "players' feet are inside")
        }
        XCTAssertFalse(court.contains(Point(x: 0.5, y: 0.15)), "the stands are outside")
    }

    func testWorksWithoutPlayers() throws {
        XCTAssertNotNil(CourtSuggester.suggest(in: gym(players: [])))
    }

    func testNoFloorNoSuggestion() {
        let noise = try! ImageFrame(width: 64, height: 36, format: .bgra8,
                                    pixels: (0..<(64 * 36 * 4)).map { UInt8(($0 * 7919) % 251) })
        XCTAssertNil(CourtSuggester.suggest(in: noise))
    }
}
