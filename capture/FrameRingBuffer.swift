import Foundation
import Trigger

/// A full-resolution frame kept for a short while so the best moment can be picked *after* the
/// trigger fired (analysis latency is 0.2–0.5 s — a still taken after the trigger misses the peak).
public protocol BufferedFrame {
    var timestamp: TimeInterval { get }
    var width: Int { get }
    var height: Int { get }
    /// Grey patch of `region` (normalized, nil = whole frame), downscaled so its long side <= maxSide.
    func lumaPatch(region: BoundingBox?, maxSide: Int) -> ImageFrame?
}

/// Thread-safe ring buffer bounded by duration and count.
///
/// Memory budget on device: 4K 420 frames are ~12 MB each, so 2.5 s at 10 fps ≈ 300 MB.
/// Keep `maxCount` × frame size well below the app's memory limit.
public final class FrameRingBuffer<Frame: BufferedFrame> {
    public let maxDuration: TimeInterval
    public let maxCount: Int
    private var frames: [Frame] = []
    private let lock = NSLock()

    public init(maxDuration: TimeInterval = 2.5, maxCount: Int = 30) {
        precondition(maxDuration > 0 && maxCount > 0)
        self.maxDuration = maxDuration
        self.maxCount = maxCount
    }

    public func append(_ frame: Frame) {
        lock.lock(); defer { lock.unlock() }
        if let last = frames.last, frame.timestamp < last.timestamp {
            frames.removeAll()  // clock went backwards: new recording
        }
        frames.append(frame)
        let oldest = frame.timestamp - maxDuration
        frames.removeAll { $0.timestamp < oldest }
        if frames.count > maxCount { frames.removeFirst(frames.count - maxCount) }
    }

    public func frames(from start: TimeInterval, to end: TimeInterval) -> [Frame] {
        lock.lock(); defer { lock.unlock() }
        return frames.filter { $0.timestamp >= start && $0.timestamp <= end }
    }

    public var latestTimestamp: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return frames.last?.timestamp
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return frames.count
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        frames.removeAll()
    }
}

public enum BestFrameSelector {
    /// Variance of the 4-neighbour Laplacian of a grey image — higher = sharper (less motion blur).
    public static func sharpness(_ image: ImageFrame) -> Double {
        guard image.format == .gray8, image.width >= 3, image.height >= 3 else { return 0 }
        let w = image.width, h = image.height
        var sum = 0.0, sumSq = 0.0
        image.pixels.withUnsafeBufferPointer { p in
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    let left = Int(p[i - 1]), right = Int(p[i + 1])
                    let up = Int(p[i - w]), down = Int(p[i + w])
                    let centre: Int = 4 * Int(p[i])
                    let neighbours: Int = left + right + up + down
                    let lap = Double(neighbours - centre)
                    sum += lap
                    sumSq += lap * lap
                }
            }
        }
        let n = Double((w - 2) * (h - 2))
        let mean = sum / n
        return max(0, sumSq / n - mean * mean)
    }

    /// Sharpest frame around `candidate.timestamp`; frames far from the trigger time are slightly
    /// penalised (`timePenalty` at the edge of the window).
    public static func select<F: BufferedFrame>(
        from frames: [F], for candidate: MomentCandidate, window: TimeInterval, timePenalty: Double = 0.3, patchSide: Int = 256
    ) -> F? {
        guard !frames.isEmpty else { return nil }
        var best: (F, Double)?
        for f in frames {
            guard let patch = f.lumaPatch(region: candidate.region, maxSide: patchSide) else { continue }
            let dt = min(1, abs(f.timestamp - candidate.timestamp) / max(window, 1e-6))
            let value = sharpness(patch) * (1 - timePenalty * dt)
            if best == nil || value > best!.1 { best = (f, value) }
        }
        return best?.0 ?? frames.min { abs($0.timestamp - candidate.timestamp) < abs($1.timestamp - candidate.timestamp) }
    }
}
