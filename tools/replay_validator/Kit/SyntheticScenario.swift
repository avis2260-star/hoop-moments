import Foundation
import Trigger

/// Deterministic synthetic "fixed camera" clip with known ground truth (same script as the Python
/// reference), so every trigger path can be exercised without real footage:
///
///     t (s)        what happens                                     expected (combined mode)
///     0.0 - 4.0    quiet break (sensor noise only)                  nothing
///     ~5   - 6.0   shot A: ball arcs into the hoop ROI (event 6.0)  object capture
///     8.0 - 14.0   break: a person walks through the hoop ROI       nothing (no ball)
///     14.5 - 15.5  shot B (event 15.5)                              object capture
///     15.9 - 16.3  tip-in right after B (event 16.3)                held back by cooldown
///     22.0 - 24.0  scramble under the hoop, ball hidden (event 23)  strong-motion fallback
///     25.0 - 31.5  break: lights switch on (28.0) + person walking  nothing (lighting jump ignored)
///     32.0 - 33.0  shot C (event 33.0)                              object capture
///     35.5 - 38.0  quiet break                                      nothing
public struct SyntheticScenario: Sendable {
    public struct Shot: Sendable {
        public let start: Double
        public let originX: Double, originY: Double
        public let duration: Double
        public let arc: Double
        public let dribble: Bool
        public var rimTime: Double { start + duration }
    }

    public struct Walker: Sendable {
        public let start: Double, end: Double, xFrom: Double, xTo: Double
    }

    public static let width = 640
    public static let height = 360
    static let rim = (x: 520.0, y: 120.0)
    static let ballRadius = 9.0
    static let ball = BGRColor(b: 0, g: 120, r: 240)      // orange
    static let person = BGRColor(b: 120, g: 220, r: 120)  // light green: not orange, contrasts with the wall

    /// Hoop ROI used by the scenario (applied as a config override).
    public static let hoopROI: [String: Any] = ["name": "hoop", "x": 0.62, "y": 0.05, "width": 0.33, "height": 0.5]

    public var fps = 15.0
    public var duration = 38.0
    public var shots: [Shot] = [
        Shot(start: 5.0, originX: 180, originY: 250, duration: 1.0, arc: 120, dribble: true),
        Shot(start: 14.5, originX: 200, originY: 240, duration: 1.0, arc: 110, dribble: true),
        Shot(start: 15.9, originX: 470, originY: 205, duration: 0.4, arc: 40, dribble: false),
        Shot(start: 32.0, originX: 250, originY: 240, duration: 1.0, arc: 120, dribble: true),
    ]
    public var walkers: [Walker] = [
        Walker(start: 8.0, end: 14.0, xFrom: 360, xTo: 620),
        Walker(start: 29.0, end: 31.0, xFrom: 620, xTo: 400),
    ]
    public var scramble = (start: 22.0, end: 24.0)
    public var lightsOnAt = 28.0
    public var events: [Double] = [6.0, 15.5, 16.3, 23.0, 33.0]
    public var breaks: [(Double, Double)] = [(0.0, 4.0), (8.0, 14.0), (18.5, 21.5), (25.0, 31.5), (35.5, 38.0)]
    public var seed: UInt64 = 7

    public init() {}

    public var frameCount: Int { Int((duration * fps).rounded()) }

    public var configOverrides: [String: Any] { ["rois": [Self.hoopROI]] }

    public func groundTruth() -> GroundTruth {
        // swiftlint:disable:next force_try
        try! GroundTruth(events: events, breaks: breaks.map { try! .init($0.0, $0.1) }, toleranceBefore: 1.5, toleranceAfter: 1.0)
    }

    public func frames() -> SyntheticFrameSequence { SyntheticFrameSequence(scenario: self) }

    /// Writes the clip as PPM frames + events.json (to exercise the frame-folder path of the CLI).
    @discardableResult
    public func export(to directory: URL, maxFrames: Int? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var seq = frames()
        var i = 0
        while i < (maxFrames ?? Int.max), let tf = try seq.next() {
            try PNM.encode(tf.frame).write(to: directory.appendingPathComponent(String(format: "frame_%05d.ppm", i)))
            i += 1
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(groundTruth()).write(to: directory.appendingPathComponent("events.json"))
        return directory
    }

    // MARK: rendering

    public func ballPosition(at t: Double) -> (x: Double, y: Double)? {
        let active = shots.filter { ($0.start - ($0.dribble ? 0.5 : 0)) <= t && t < $0.rimTime + 2.0 }
        guard let shot = active.max(by: { $0.start < $1.start }) else { return nil }
        let (rx, ry) = Self.rim
        if t < shot.start {  // dribbling
            return (shot.originX, shot.originY + 30 * abs(sin(2 * .pi * 2 * t)))
        }
        if t < shot.rimTime {  // flight
            let s = (t - shot.start) / shot.duration
            return (shot.originX + (rx - shot.originX) * s,
                    shot.originY + (ry - shot.originY) * s - shot.arc * 4 * s * (1 - s))
        }
        if t < shot.rimTime + 0.4 {  // through the net
            return (rx, ry + 100 * (t - shot.rimTime) / 0.4)
        }
        return (rx - 60 * (t - shot.rimTime - 0.4), 300)  // rolling away on the floor
    }

    func render(t: Double, background: Canvas, noise: [Int8], textures: [Canvas]) -> ImageFrame {
        var c = background
        for shot in shots where shot.dribble && shot.start - 1.5 <= t && t < shot.start + 0.5 {
            c.fillRect(x1: Int(shot.originX - 20), y1: Int(shot.originY - 20),
                       x2: Int(shot.originX + 20), y2: Int(shot.originY + 80), Self.person)
        }
        for w in walkers where w.start <= t && t < w.end {
            let x = Int(w.xFrom + (w.xTo - w.xFrom) * (t - w.start) / (w.end - w.start))
            c.fillRect(x1: x, y1: 130, x2: x + 40, y2: 280, Self.person)
        }
        let hiddenBall = scramble.start <= t && t < scramble.end
        if hiddenBall {
            for (k, tex) in textures.enumerated() {
                let x = Int(430 + 50 * Double(k) + 25 * sin(2 * .pi * 1.5 * t + Double(k)))
                let y = Int(60 + 20 * sin(2 * .pi * 2.0 * t + 2 * Double(k)))
                c.paste(tex, x: x, y: y)
            }
        }
        if !hiddenBall, let b = ballPosition(at: t) {
            c.fillCircle(cx: b.x.rounded(), cy: b.y.rounded(), radius: Self.ballRadius, Self.ball)
        }
        c.addNoise(noise, brightness: t >= lightsOnAt ? 40 : 0)
        return c.frame
    }
}

public struct SyntheticFrameSequence: FrameSequence {
    let scenario: SyntheticScenario
    private var index = 0
    private let background: Canvas
    private let noise: [[Int8]]
    private let textures: [Canvas]

    init(scenario: SyntheticScenario) {
        self.scenario = scenario
        var rng = SplitMix64(seed: scenario.seed)
        let w = SyntheticScenario.width, h = SyntheticScenario.height
        background = Self.makeBackground()
        noise = (0..<6).map { _ in (0..<(w * h)).map { _ in Int8(Int(rng.next() % 7) - 3) } }
        textures = (0..<3).map { _ in Self.makeTexture(&rng, width: 45, height: 130) }
    }

    public mutating func next() throws -> TimedFrame? {
        guard index < scenario.frameCount else { return nil }
        defer { index += 1 }
        let t = Double(index) / scenario.fps
        return TimedFrame(frame: scenario.render(t: t, background: background, noise: noise[index % noise.count],
                                                 textures: textures), timestamp: t)
    }

    static func makeBackground() -> Canvas {
        let w = SyntheticScenario.width, h = SyntheticScenario.height
        var c = Canvas(width: w, height: h, color: BGRColor(b: 110, g: 100, r: 95))  // floor
        c.fillRect(x1: 0, y1: 0, x2: w, y2: 230, BGRColor(b: 90, g: 80, r: 70))     // wall (desaturated)
        c.fillRect(x1: 0, y1: 299, x2: w, y2: 301, .gray(230))                       // court line
        c.fillRect(x1: 495, y1: 70, x2: 546, y2: 116, .gray(230))                    // backboard
        c.strokeRect(x1: 510, y1: 92, x2: 530, y2: 115, BGRColor(b: 40, g: 40, r: 200))
        c.fillRect(x1: 498, y1: 119, x2: 543, y2: 122, BGRColor(b: 0, g: 0, r: 220)) // red rim
        for k in 0..<5 {                                                             // net
            c.drawLine(x0: 500 + 10 * k, y0: 122, x1: 505 + 7 * k, y1: 155, .gray(200))
        }
        return c
    }

    /// Blue-ish jersey with coarse light/dark blocks (limbs, folds, numbers): survives downscaling.
    static func makeTexture(_ rng: inout SplitMix64, width w: Int, height h: Int) -> Canvas {
        var c = Canvas(width: w, height: h, color: .gray(0))
        let bw = w / 10 + 1, bh = h / 10 + 1
        let blocks = (0..<(bw * bh)).map { _ in Int(rng.next() % 141) - 90 }
        for y in 0..<h {
            for x in 0..<w {
                let s = blocks[(y / 10) * bw + x / 10]
                c.set(x: x, y: y, BGRColor(b: clamp8(200 + s), g: clamp8(110 + s), r: clamp8(60 + s)))
            }
        }
        return c
    }
}

@inline(__always) func clamp8(_ v: Int) -> UInt8 { UInt8(min(255, max(0, v))) }

/// Deterministic PRNG (same sequence on every platform).
public struct SplitMix64 {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Tiny BGRA drawing surface for the synthetic clip.
struct Canvas {
    private(set) var frame: ImageFrame

    init(width: Int, height: Int, color: BGRColor) {
        frame = ImageFrame(width: width, height: height, color: color, format: .bgra8)
    }

    var width: Int { frame.width }
    var height: Int { frame.height }

    mutating func set(x: Int, y: Int, _ c: BGRColor) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let o = (y * width + x) * 4
        frame.pixels[o] = c.b; frame.pixels[o + 1] = c.g; frame.pixels[o + 2] = c.r
    }

    /// Half-open rect [x1, x2) x [y1, y2), clipped.
    mutating func fillRect(x1: Int, y1: Int, x2: Int, y2: Int, _ c: BGRColor) {
        let r = PixelRect(x1: x1, y1: y1, x2: x2, y2: y2).clamped(width: width, height: height)
        guard !r.isEmpty else { return }
        let w = width
        frame.pixels.withUnsafeMutableBufferPointer { p in
            for y in r.y1..<r.y2 {
                for x in r.x1..<r.x2 {
                    let o = (y * w + x) * 4
                    p[o] = c.b; p[o + 1] = c.g; p[o + 2] = c.r
                }
            }
        }
    }

    mutating func strokeRect(x1: Int, y1: Int, x2: Int, y2: Int, _ c: BGRColor) {
        fillRect(x1: x1, y1: y1, x2: x2 + 1, y2: y1 + 2, c)
        fillRect(x1: x1, y1: y2 - 1, x2: x2 + 1, y2: y2 + 1, c)
        fillRect(x1: x1, y1: y1, x2: x1 + 2, y2: y2 + 1, c)
        fillRect(x1: x2 - 1, y1: y1, x2: x2 + 1, y2: y2 + 1, c)
    }

    mutating func fillCircle(cx: Double, cy: Double, radius r: Double, _ c: BGRColor) {
        let r2 = r * r
        for y in Int(cy - r)...Int(cy + r) {
            for x in Int(cx - r)...Int(cx + r) {
                let dx = Double(x) - cx, dy = Double(y) - cy
                if dx * dx + dy * dy <= r2 { set(x: x, y: y, c) }
            }
        }
    }

    mutating func drawLine(x0: Int, y0: Int, x1: Int, y1: Int, _ c: BGRColor) {
        let steps = max(abs(x1 - x0), abs(y1 - y0), 1)
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            set(x: Int((Double(x0) + Double(x1 - x0) * t).rounded()), y: Int((Double(y0) + Double(y1 - y0) * t).rounded()), c)
        }
    }

    mutating func paste(_ other: Canvas, x: Int, y: Int) {
        for yy in 0..<other.height {
            for xx in 0..<other.width {
                set(x: x + xx, y: y + yy, other.frame.color(x: xx, y: yy))
            }
        }
    }

    /// Per-pixel sensor noise (same offset on B, G, R) plus a global brightness step.
    mutating func addNoise(_ noise: [Int8], brightness: Int) {
        frame.pixels.withUnsafeMutableBufferPointer { p in
            noise.withUnsafeBufferPointer { n in
                for i in 0..<n.count {
                    let d = Int(n[i]) + brightness
                    let o = i * 4
                    p[o] = clamp8(Int(p[o]) + d); p[o + 1] = clamp8(Int(p[o + 1]) + d); p[o + 2] = clamp8(Int(p[o + 2]) + d)
                }
            }
        }
    }
}
