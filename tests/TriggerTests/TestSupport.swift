import Foundation
import Trigger
import XCTest

/// Small synthetic frames + configs with a known ROI (port of the Python tests/helpers.py).
enum TestFrames {
    static let width = 320
    static let height = 180
    static let background: UInt8 = 80

    static func blank(_ value: UInt8 = background) -> ImageFrame {
        ImageFrame(width: width, height: height, color: .gray(value))
    }

    static func withSquare(x: Int, y: Int, size: Int = 20, value: UInt8 = 255, base: ImageFrame? = nil) -> ImageFrame {
        var f = base ?? blank()
        f.fill(PixelRect(x1: x, y1: y, x2: x + size, y2: y + size), .gray(value))
        return f
    }

    /// Square jumping between two spots inside the ROI -> moderate (non-strong) ROI motion.
    static func smallMotion(_ n: Int) -> [ImageFrame] {
        (0..<n).map { withSquare(x: $0 % 2 == 1 ? 200 : 240, y: 30) }
    }

    /// Coarse random black/white blocks redrawn every frame inside the ROI -> strong ROI motion.
    static func strongMotion(_ n: Int, seed: UInt64 = 1) -> [ImageFrame] {
        var rng = LCG(seed: seed)
        return (0..<n).map { _ in
            var f = blank()
            for by in 0..<8 {
                for bx in 0..<10 {
                    let v: UInt8 = rng.next() & 1 == 0 ? 0 : 255
                    f.fill(PixelRect(x1: 180 + bx * 12, y1: 5 + by * 10, x2: 192 + bx * 12, y2: 15 + by * 10), .gray(v))
                }
            }
            return f
        }
    }
}

struct LCG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
}

extension ImageFrame {
    mutating func fill(_ rect: PixelRect, _ c: BGRColor) {
        let r = rect.clamped(width: width, height: height)
        let bpp = format.bytesPerPixel
        for y in r.y1..<r.y2 {
            for x in r.x1..<r.x2 {
                let o = (y * width + x) * bpp
                if format == .gray8 {
                    pixels[o] = c.luma
                } else {
                    pixels[o] = c.b; pixels[o + 1] = c.g; pixels[o + 2] = c.r
                }
            }
        }
    }

    mutating func fillCircle(cx: Int, cy: Int, radius: Int, _ c: BGRColor) {
        for y in (cy - radius)...(cy + radius) {
            for x in (cx - radius)...(cx + radius) where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius {
                fill(PixelRect(x1: x, y1: y, x2: x + 1, y2: y + 1), c)
            }
        }
    }
}

/// ROI "hoop" = top-right quarter: x 160..320, y 0..90 at 320x180.
let testROIOverride: [String: Any] = ["rois": [["name": "hoop", "x": 0.5, "y": 0.0, "width": 0.5, "height": 0.5]]]

func makeConfig(_ overrides: [String: Any] = [:]) throws -> TriggerConfig {
    try TriggerConfig.withOverrides(TriggerConfig.deepMerge(testROIOverride, overrides))
}

/// Detector body that always reports one object in the middle of whatever crop it receives.
func ballAtCenter(confidence: Double = 0.9, label: String = "ball") -> (ImageFrame) -> [Detection] {
    { image in
        [Detection(label: label,
                   boundingBox: BoundingBox(x: Double(image.width) / 2 - 5, y: Double(image.height) / 2 - 5, width: 10, height: 10),
                   confidence: confidence)]
    }
}

let nothingDetected: (ImageFrame) -> [Detection] = { _ in [] }

/// Project root (…/my-new-project), derived from this file's location: tests/TriggerTests/TestSupport.swift.
let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
