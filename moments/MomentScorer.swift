import Foundation
import Trigger

/// What makes a frame of one player a "nice moment". Causal (uses only the past), so it runs live.
public struct MomentCues: Equatable, Sendable {
    public var jump = 0.0
    public var armsUp = 0.0
    public var speed = 0.0

    public func value(_ kind: MomentSettings.Kind) -> Double {
        switch kind {
        case .jump: return jump
        case .armsUp: return armsUp
        case .speed: return speed
        }
    }

    public func tags(threshold: Double = 0.5) -> [String] {
        MomentSettings.Kind.allCases.filter { value($0) >= threshold }.map(\.rawValue)
    }
}

public struct MomentScore: Equatable, Sendable {
    public var score: Double
    public var action: Double
    public var quality: Double
    public var cues: MomentCues
    /// Strongest enabled cue — becomes the capture reason.
    public var leadingKind: MomentSettings.Kind?
}

/// Recent samples of one track (kept by the engine) — the baseline for jump and speed.
struct TrackSample {
    let t: TimeInterval
    let box: BoundingBox
    let ankleY: Double?
    let hipY: Double?
}

public enum MomentScorer {
    static let weights: [MomentSettings.Kind: Double] = [.jump: 0.9, .armsUp: 0.7, .speed: 0.5]

    /// - Parameters:
    ///   - history: earlier samples of the same track, oldest first (not including this frame).
    ///   - others: boxes of the other people in the frame (occlusion).
    ///   - frameSize: analysis image size; `sourceHeight`: camera frame height (for real pixel size).
    static func score(_ p: PersonObservation, at t: TimeInterval, history: [TrackSample], others: [BoundingBox],
                      kinds: Set<MomentSettings.Kind>, frameWidth: Int, frameHeight: Int, sourceHeight: Int) -> MomentScore {
        let h = max(p.box.height, 1e-6)
        var cues = MomentCues()

        // jump: ankles AND hips above their recent baseline, with a stable body size
        // (a player running away from the camera also moves up the image, but gets smaller)
        let base = history.filter { $0.t >= t - 1.0 && $0.t <= t - 0.15 }
        if base.count >= 3, let ankle = p.ankleY, let hip = p.hipY {
            let bAnkle = median(base.compactMap(\.ankleY)), bHip = median(base.compactMap(\.hipY))
            let bH = median(base.map(\.box.height))
            if let bAnkle, let bHip, let bH, bH > 0 {
                let rise = min((bAnkle - ankle) / h, (bHip - hip) / h + 0.03)
                let stable = 1 - clamp(abs(h - bH) / bH / 0.2)
                cues.jump = clamp(rise / 0.2) * stable  // full score at a rise of 0.2 body heights
            }
        }

        // arms up: wrist above the shoulder, relative to body height
        for (wrist, shoulder) in [(Joint.leftWrist, Joint.leftShoulder), (.rightWrist, .rightShoulder)] {
            if let w = p.joint(wrist), let s = p.joint(shoulder) {
                cues.armsUp = max(cues.armsUp, clamp((s.y - w.y) / (0.30 * h)))
            }
        }

        // speed: feet displacement over the last ~0.3 s, in body heights per second
        if let past = history.last(where: { $0.t <= t - 0.25 && $0.t >= t - 0.6 }) {
            let dx = p.box.centerX - past.box.centerX, dy = p.box.maxY - past.box.maxY
            let d = hypot(dx, dy) / h / (t - past.t)
            cues.speed = clamp((d - 0.8) / 2.0)
        }

        var miss = 1.0
        var leading: (MomentSettings.Kind, Double)?
        for kind in MomentSettings.Kind.allCases where kinds.contains(kind) {
            let v = cues.value(kind) * (weights[kind] ?? 0.5)
            miss *= 1 - v
            if v > (leading?.1 ?? 0) { leading = (kind, v) }
        }
        let action = 1 - miss

        let occlusion = others.map { p.box.iou(with: $0) }.max() ?? 0
        let touchesEdge = p.box.x < 2 || p.box.y < 2 || p.box.maxX > Double(frameWidth) - 2 || p.box.maxY > Double(frameHeight) - 2
        let pixelHeight = h * Double(sourceHeight) / Double(max(frameHeight, 1))
        let size = min(max((pixelHeight - 50) / 150, 0.25), 1)
        let quality = size.squareRoot() * (1 - 0.7 * occlusion) * (touchesEdge ? 0.6 : 1) * (0.5 + 0.5 * p.meanKeypointConfidence)

        return MomentScore(score: action * (0.4 + 0.6 * quality), action: action, quality: quality, cues: cues,
                           leadingKind: leading?.0)
    }

    static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
