import Foundation
import Trigger

/// Gives people stable ids across frames (Vision detects each frame independently).
/// Greedy matching on IoU with a constant-velocity prediction, then on centre distance relative to body
/// height, so a fast cut to the basket is still the same person. Unmatched tracks survive `maxMissed`
/// frames (occlusion), unmatched detections start new tracks.
public final class PersonTracker {
    public struct Track: Equatable {
        public let id: Int
        public internal(set) var box: BoundingBox
        public internal(set) var velocity: (dx: Double, dy: Double)
        public internal(set) var missed: Int
        public internal(set) var age: Int

        public static func == (a: Track, b: Track) -> Bool { a.id == b.id && a.box == b.box && a.missed == b.missed && a.age == b.age }

        var predicted: BoundingBox { box.translated(dx: velocity.dx * Double(missed + 1), dy: velocity.dy * Double(missed + 1)) }
    }

    public let maxMissed: Int
    public let minIoU: Double
    /// Centre distance (in body heights) still accepted as the same person.
    public let maxCentreDistance: Double
    public private(set) var tracks: [Track] = []
    private var nextID = 1

    public init(maxMissed: Int = 5, minIoU: Double = 0.2, maxCentreDistance: Double = 0.6) {
        self.maxMissed = maxMissed
        self.minIoU = minIoU
        self.maxCentreDistance = maxCentreDistance
    }

    /// Returns the track id for each observation (same order). Tracks not seen for too long are dropped;
    /// their ids are returned in `ended`.
    @discardableResult
    public func update(_ observations: [PersonObservation]) -> (ids: [Int], ended: [Int]) {
        var ids = [Int?](repeating: nil, count: observations.count)
        var trackTaken = [Bool](repeating: false, count: tracks.count)

        // candidate pairs, best first: IoU pairs, then distance pairs
        var pairs: [(score: Double, t: Int, o: Int)] = []
        for (ti, track) in tracks.enumerated() {
            let p = track.predicted
            for (oi, obs) in observations.enumerated() {
                let iou = p.iou(with: obs.box)
                if iou >= minIoU {
                    pairs.append((1 + iou, ti, oi))
                } else {
                    let h = max(p.height, obs.box.height, 1e-6)
                    let d = hypot(p.centerX - obs.box.centerX, p.maxY - obs.box.maxY) / h
                    let sizeRatio = min(p.height, obs.box.height) / h
                    if d <= maxCentreDistance && sizeRatio > 0.6 { pairs.append((1 - d / maxCentreDistance, ti, oi)) }
                }
            }
        }
        for pair in pairs.sorted(by: { $0.score > $1.score }) where !trackTaken[pair.t] && ids[pair.o] == nil {
            trackTaken[pair.t] = true
            var t = tracks[pair.t]
            let newBox = observations[pair.o].box
            let steps = Double(t.missed + 1)
            let v = ((newBox.centerX - t.box.centerX) / steps, (newBox.centerY - t.box.centerY) / steps)
            t.velocity = (0.5 * t.velocity.dx + 0.5 * v.0, 0.5 * t.velocity.dy + 0.5 * v.1)
            t.box = newBox
            t.missed = 0
            t.age += 1
            tracks[pair.t] = t
            ids[pair.o] = t.id
        }

        var ended: [Int] = []
        var kept: [Track] = []
        for (i, var t) in tracks.enumerated() {
            if !trackTaken[i] {
                t.missed += 1
                if t.missed > maxMissed {
                    ended.append(t.id)
                    continue
                }
            }
            kept.append(t)
        }
        tracks = kept
        for (oi, obs) in observations.enumerated() where ids[oi] == nil {
            let t = Track(id: nextID, box: obs.box, velocity: (0, 0), missed: 0, age: 1)
            nextID += 1
            tracks.append(t)
            ids[oi] = t.id
        }
        return (ids.map { $0! }, ended)
    }

    public func reset() {
        tracks.removeAll()
    }
}
