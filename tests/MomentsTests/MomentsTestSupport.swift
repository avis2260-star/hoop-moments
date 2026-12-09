import Capture
import Foundation
@testable import Moments
import Trigger

/// Upright skeleton in a box of height h at centre x; `lift` raises the whole body (a jump).
func person(x: Double, top: Double = 100, h: Double = 200, armsUp: Bool = false, lift: Double = 0) -> PersonObservation {
    func y(_ f: Double) -> Double { top + f * h - lift }
    let pts: [Joint: (Double, Double)] = [
        .nose: (x, y(0.08)),
        .leftShoulder: (x - 20, y(0.22)), .rightShoulder: (x + 20, y(0.22)),
        .leftElbow: (x - 25, y(0.35)), .rightElbow: (x + 25, y(0.35)),
        .leftWrist: (x - 25, armsUp ? y(0.02) : y(0.48)), .rightWrist: (x + 25, armsUp ? y(0.0) : y(0.48)),
        .leftHip: (x - 15, y(0.52)), .rightHip: (x + 15, y(0.52)),
        .leftKnee: (x - 15, y(0.75)), .rightKnee: (x + 15, y(0.75)),
        .leftAnkle: (x - 15, y(0.97)), .rightAnkle: (x + 15, y(0.97)),
    ]
    var k: [Joint: Keypoint] = [:]
    for (j, p) in pts { k[j] = Keypoint(x: p.0, y: p.1, confidence: 0.9) }
    return PersonObservation(box: BoundingBox(x: x - 40, y: top - lift, width: 80, height: h), keypoints: k)
}

func rgb(_ hex: String) -> (UInt8, UInt8, UInt8) {
    let v = UInt32(hex.dropFirst(), radix: 16)!
    return (UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff))
}

/// BGRA frame with each person's torso painted in a shirt colour.
func frame(width: Int = 960, height: Int = 540, people: [(PersonObservation, String)]) -> ImageFrame {
    var f = ImageFrame(width: width, height: height, color: BGRColor(b: 160, g: 170, r: 180))
    for (p, hex) in people { paintTorso(&f, p, hex) }
    return f
}

func paintTorso(_ f: inout ImageFrame, _ p: PersonObservation, _ hex: String) {
    let (r, g, b) = rgb(hex)
    let x0 = Int(p.box.x + 0.15 * p.box.width), x1 = Int(p.box.maxX - 0.15 * p.box.width)
    let y0 = Int(p.box.y + 0.18 * p.box.height), y1 = Int(p.box.y + 0.55 * p.box.height)
    for y in max(0, y0)..<min(f.height, y1) {
        for x in max(0, x0)..<min(f.width, x1) {
            let i = (y * f.width + x) * 4
            f.pixels[i] = b
            f.pixels[i + 1] = g
            f.pixels[i + 2] = r
        }
    }
}

/// Plays back a scripted list of detections, one entry per frame.
final class ScriptedDetector: PersonDetector {
    var script: [[PersonObservation]]
    private(set) var calls = 0
    init(_ script: [[PersonObservation]]) { self.script = script }
    func detect(in frame: ImageFrame) throws -> [PersonObservation] {
        defer { calls += 1 }
        return calls < script.count ? script[calls] : []
    }
}

final class FixedNumberReader: JerseyNumberReader {
    /// Answers by torso centre x: closest key wins.
    var numbers: [Double: Int]
    private(set) var reads = 0
    init(_ numbers: [Double: Int]) { self.numbers = numbers }
    func readNumber(in frame: ImageFrame, torso: BoundingBox) -> (number: Int, confidence: Double)? {
        reads += 1
        guard let best = numbers.min(by: { abs($0.key - torso.centerX) < abs($1.key - torso.centerX) }) else { return nil }
        return (best.value, 0.9)
    }
}

func analysisFrame(_ image: ImageFrame, _ t: TimeInterval) -> AnalysisFrame {
    AnalysisFrame(image: image, timestamp: t, sourceWidth: 3840, sourceHeight: 2160)
}

func saved(_ index: Int, t: Double, score: Double, subject: Int? = nil) -> SavedMoment {
    SavedMoment(index: index, fileName: String(format: "%04d_x.heic", index), mediaTime: t, candidateTime: t, wallTime: "",
                reason: "jump", score: score, roiName: nil, region: nil, width: 3840, height: 2160, bytes: 100,
                tags: ["jump"], subjectID: subject)
}
