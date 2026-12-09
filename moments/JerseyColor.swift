import Foundation
import Trigger

/// CIE L*a*b* (D65): L 0…100, a/b around 0.
public struct LabColor: Equatable, Codable, Sendable {
    public var l: Double
    public var a: Double
    public var b: Double

    public init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    public init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self = LabColor(r: UInt8(v >> 16 & 0xff), g: UInt8(v >> 8 & 0xff), b: UInt8(v & 0xff))
    }

    public init(r: UInt8, g: UInt8, b: UInt8) {
        let x = 0.4124564 * SRGB.linear[Int(r)] + 0.3575761 * SRGB.linear[Int(g)] + 0.1804375 * SRGB.linear[Int(b)]
        let y = 0.2126729 * SRGB.linear[Int(r)] + 0.7151522 * SRGB.linear[Int(g)] + 0.0721750 * SRGB.linear[Int(b)]
        let z = 0.0193339 * SRGB.linear[Int(r)] + 0.1191920 * SRGB.linear[Int(g)] + 0.9503041 * SRGB.linear[Int(b)]
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x / 0.95047), fy = f(y), fz = f(z / 1.08883)
        self.init(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// Back to "#rrggbb" (clamped to the sRGB gamut) — for a colour picked from the camera.
    public var hex: String {
        let fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func finv(_ t: Double) -> Double { t * t * t > 216.0 / 24389 ? t * t * t : (116 * t - 16) * 27 / 24389 }
        let x = 0.95047 * finv(fx), y = finv(fy), z = 1.08883 * finv(fz)
        let lin = [3.2404542 * x - 1.5371385 * y - 0.4985314 * z,
                   -0.9692660 * x + 1.8760108 * y + 0.0415560 * z,
                   0.0556434 * x - 0.2040259 * y + 1.0572252 * z]
        let bytes = lin.map { v -> Int in
            let c = min(max(v, 0), 1)
            let s = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((s * 255).rounded())
        }
        return String(format: "#%02x%02x%02x", bytes[0], bytes[1], bytes[2])
    }

    public var chroma: Double { (a * a + b * b).squareRoot() }
    /// Hue angle in degrees (0…360).
    public var hue: Double {
        let h = atan2(b, a) * 180 / .pi
        return h < 0 ? h + 360 : h
    }

    /// Shirt-colour distance that survives camera exposure (a phone renders the same shirt much darker or
    /// lighter than its nominal colour, but keeps its hue). Coloured reference → hue (+ penalty when the
    /// sample is nearly grey); achromatic reference (black/white/grey) → low chroma and lightness.
    /// Below ~22 means "same shirt".
    public func teamDistance(to ref: LabColor) -> Double {
        if ref.chroma >= 15 {
            var dh = abs(hue - ref.hue).truncatingRemainder(dividingBy: 360)
            if dh > 180 { dh = 360 - dh }
            return 0.5 * dh + 2.0 * max(0, 14 - chroma)
        }
        return 1.2 * chroma + 0.4 * abs(l - ref.l)
    }
}

enum SRGB {
    static let linear: [Double] = (0..<256).map { i in
        let c = Double(i) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
}

/// Shirt colour of a detected person from a BGRA frame.
public enum JerseySampler {
    /// Median Lab of the more saturated half of the torso pixels (numbers, folds and shadows would pull a
    /// plain median toward grey). Torso = shoulders→hips quad shrunk to 60 % around its centre; falls back
    /// to a band of the box when those joints are not confident. nil when too few pixels.
    public static func sample(_ frame: ImageFrame, person: PersonObservation, minConfidence: Double = 0.3) -> LabColor? {
        guard frame.format == .bgra8 else { return nil }
        let quad = torsoQuad(person, minConfidence: minConfidence)
        let xs = quad.map(\.x), ys = quad.map(\.y)
        let x0 = max(0, Int(xs.min()!.rounded(.down))), x1 = min(frame.width - 1, Int(xs.max()!.rounded(.up)))
        let y0 = max(0, Int(ys.min()!.rounded(.down))), y1 = min(frame.height - 1, Int(ys.max()!.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        var samples: [LabColor] = []
        samples.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
        for y in y0...y1 {
            for x in x0...x1 where inside(Double(x) + 0.5, Double(y) + 0.5, quad) {
                let i = (y * frame.width + x) * 4
                samples.append(LabColor(r: frame.pixels[i + 2], g: frame.pixels[i + 1], b: frame.pixels[i]))
            }
        }
        guard samples.count >= 12 else { return nil }
        samples.sort { $0.chroma < $1.chroma }
        let saturated = samples[(samples.count / 2)...]
        func median(_ v: [Double]) -> Double {
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        return LabColor(l: median(saturated.map(\.l)), a: median(saturated.map(\.a)), b: median(saturated.map(\.b)))
    }

    public static func torsoQuad(_ p: PersonObservation, minConfidence: Double = 0.3) -> [Point] {
        let joints: [Joint] = [.leftShoulder, .rightShoulder, .rightHip, .leftHip]
        let pts = joints.compactMap { p.joint($0, minConfidence: minConfidence) }
        if pts.count == 4 {
            let cx = pts.map(\.x).reduce(0, +) / 4, cy = pts.map(\.y).reduce(0, +) / 4
            return pts.map { Point(x: cx + ($0.x - cx) * 0.6, y: cy + ($0.y - cy) * 0.6) }
        }
        let b = p.box
        return [Point(x: b.x + 0.3 * b.width, y: b.y + 0.22 * b.height), Point(x: b.maxX - 0.3 * b.width, y: b.y + 0.22 * b.height),
                Point(x: b.maxX - 0.3 * b.width, y: b.y + 0.45 * b.height), Point(x: b.x + 0.3 * b.width, y: b.y + 0.45 * b.height)]
    }

    /// Point in a convex quad (either winding).
    static func inside(_ x: Double, _ y: Double, _ q: [Point]) -> Bool {
        var sign = 0.0
        for i in 0..<q.count {
            let a = q[i], b = q[(i + 1) % q.count]
            let cross = (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x)
            if cross != 0 {
                if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
            }
        }
        return true
    }
}
