import Foundation
import Trigger

/// Suggests the four court corners from one camera frame: the floor is the large area of one colour
/// around the players' feet (and the bottom of the picture). Its left / right edges are fitted with
/// straight lines (perspective makes a trapezoid), from the highest floor row down to the bottom.
/// The user only confirms or nudges the corners.
public enum CourtSuggester {
    public struct Tuning: Equatable {
        /// Working width (the frame is shrunk to this first).
        public var width = 160
        /// Colour distance (0…441) still counted as floor.
        public var tolerance = 48.0
        /// Gaps up to this many pixels inside a floor row are bridged (lines, players).
        public var bridge = 10
        /// A floor row covers at least this share of the width.
        public var minRowShare = 0.22
        public init() {}
    }

    /// - Parameters:
    ///   - feet: feet of the people seen (normalized), the most reliable floor samples; may be empty.
    /// - Returns: nil when no clear floor is found.
    public static func suggest(in image: ImageFrame, feet: [Point] = [], tuning: Tuning = Tuning()) -> CourtArea? {
        guard image.width >= 16, image.height >= 16 else { return nil }
        let w = min(tuning.width, image.width)
        let h = max(8, Int(Double(image.height) * Double(w) / Double(image.width)))
        let small = image.resized(width: w, height: h)

        // floor colour: under the players' feet, else the bottom middle of the picture
        var samples: [BGRColor] = []
        for f in feet where f.x >= 0 && f.x <= 1 && f.y >= 0 && f.y <= 1 {
            let x = min(w - 1, Int(f.x * Double(w))), y = min(h - 1, Int(f.y * Double(h)) + 1)
            samples.append(small.color(x: x, y: min(h - 1, y)))
        }
        if samples.count < 3 {
            for y in Int(Double(h) * 0.78)..<Int(Double(h) * 0.95) {
                for x in stride(from: Int(Double(w) * 0.3), to: Int(Double(w) * 0.7), by: 2) { samples.append(small.color(x: x, y: y)) }
            }
        }
        guard let floor = median(samples) else { return nil }

        // per row: the widest run of floor colour (small gaps bridged)
        var rows: [(y: Int, left: Int, right: Int)] = []
        for y in 0..<h {
            var best: (Int, Int)?
            var runStart: Int?
            var lastFloor = -1_000
            for x in 0..<w {
                guard distance(small.color(x: x, y: y), floor) <= tuning.tolerance else { continue }
                if runStart == nil || x - lastFloor > tuning.bridge { runStart = x }
                lastFloor = x
                if let s = runStart, best == nil || x - s > best!.1 - best!.0 { best = (s, x) }
            }
            if let b = best, Double(b.1 - b.0 + 1) >= Double(w) * tuning.minRowShare { rows.append((y, b.0, b.1)) }
        }
        // the floor is the block of rows reaching down from its top: walk up from the lowest floor row
        guard let bottomRow = rows.last else { return nil }
        var block = [bottomRow]
        for r in rows.dropLast().reversed() {
            guard block.last!.y - r.y <= 4 else { break }  // up to 3 non-floor rows in between (a line, a player)
            block.append(r)
        }
        block.reverse()
        guard block.count >= h / 5 else { return nil }
        let top = Double(block.first!.y), bottom = Double(block.last!.y + 1)

        // straight edges through the run ends (x = a·y + b); ignore the top / bottom few rows (crowd, phone)
        let core = block.count > 10 ? Array(block[2..<(block.count - 2)]) : block
        guard let left = fit(core.map { (Double($0.y), Double($0.left)) }),
              let right = fit(core.map { (Double($0.y), Double($0.right + 1)) }) else { return nil }
        func corner(_ line: (a: Double, b: Double), _ y: Double) -> Point {
            Point(x: min(1, max(0, (line.a * y + line.b) / Double(w))), y: min(1, max(0, y / Double(h))))
        }
        var corners = [corner(left, top), corner(right, top), corner(right, bottom), corner(left, bottom)]
        // everyone's feet inside: raise the top edge above the highest feet if needed
        if let highest = feet.map(\.y).min(), highest < corners[0].y + 0.02 {
            let lift = corners[0].y + 0.03 - highest
            corners[0].y = max(0, corners[0].y - lift)
            corners[1].y = max(0, corners[1].y - lift)
        }
        let area = CourtArea(corners: corners)
        guard area.isValid, polygonArea(corners) >= 0.12 else { return nil }
        return area
    }

    static func distance(_ a: BGRColor, _ b: BGRColor) -> Double {
        let db = Double(a.b) - Double(b.b), dg = Double(a.g) - Double(b.g), dr = Double(a.r) - Double(b.r)
        return (db * db + dg * dg + dr * dr).squareRoot()
    }

    static func median(_ colors: [BGRColor]) -> BGRColor? {
        guard !colors.isEmpty else { return nil }
        func mid(_ v: [UInt8]) -> UInt8 { v.sorted()[v.count / 2] }
        return BGRColor(b: mid(colors.map(\.b)), g: mid(colors.map(\.g)), r: mid(colors.map(\.r)))
    }

    /// Least squares x = a·y + b, after dropping the worst 20% (players at the edge).
    static func fit(_ pts: [(y: Double, x: Double)]) -> (a: Double, b: Double)? {
        func solve(_ p: [(y: Double, x: Double)]) -> (a: Double, b: Double)? {
            guard p.count >= 2 else { return nil }
            let n = Double(p.count)
            let sy = p.reduce(0) { $0 + $1.y }, sx = p.reduce(0) { $0 + $1.x }
            let syy = p.reduce(0) { $0 + $1.y * $1.y }, sxy = p.reduce(0) { $0 + $1.x * $1.y }
            let d = n * syy - sy * sy
            guard abs(d) > 1e-9 else { return nil }
            let a = (n * sxy - sy * sx) / d
            return (a, (sx - a * sy) / n)
        }
        guard let first = solve(pts) else { return nil }
        let kept = pts.sorted { abs($0.x - (first.a * $0.y + first.b)) < abs($1.x - (first.a * $1.y + first.b)) }
            .prefix(max(2, Int(Double(pts.count) * 0.8)))
        return solve(Array(kept))
    }

    static func polygonArea(_ p: [Point]) -> Double {
        var s = 0.0
        for i in p.indices {
            let j = (i + 1) % p.count
            s += p[i].x * p[j].y - p[j].x * p[i].y
        }
        return abs(s) / 2
    }
}
