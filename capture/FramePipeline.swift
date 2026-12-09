import Foundation
import Trigger

/// Downscale an 8-bit plane (e.g. the Y plane of a 420 camera buffer) without copying it first.
/// Box filter with at most `maxTaps`×`maxTaps` samples per output pixel: a 4K frame -> 640 px costs
/// ~1–2 ms, so the camera queue is never held up.
public enum PlaneDownscaler {
    public static func downscale(
        _ base: UnsafePointer<UInt8>, bytesPerRow: Int, width: Int, height: Int,
        crop: PixelRect? = nil, maxSide: Int, maxTaps: Int = 4
    ) -> ImageFrame {
        let region = (crop ?? PixelRect(x1: 0, y1: 0, x2: width, y2: height)).clamped(width: width, height: height)
        let sw = max(1, region.width), sh = max(1, region.height)
        let scale = min(1.0, Double(maxSide) / Double(max(sw, sh)))
        let dw = max(1, Int((Double(sw) * scale).rounded())), dh = max(1, Int((Double(sh) * scale).rounded()))
        var out = [UInt8](repeating: 0, count: dw * dh)
        let fx = Double(sw) / Double(dw), fy = Double(sh) / Double(dh)
        for y in 0..<dh {
            let y0 = region.y1 + Int(Double(y) * fy)
            let y1 = min(region.y1 + max(Int(Double(y + 1) * fy), Int(Double(y) * fy) + 1), region.y2)
            let ys = max(1, (y1 - y0 + maxTaps - 1) / maxTaps)
            for x in 0..<dw {
                let x0 = region.x1 + Int(Double(x) * fx)
                let x1 = min(region.x1 + max(Int(Double(x + 1) * fx), Int(Double(x) * fx) + 1), region.x2)
                let xs = max(1, (x1 - x0 + maxTaps - 1) / maxTaps)
                var sum = 0, n = 0
                var yy = y0
                while yy < y1 {
                    let row = base + yy * bytesPerRow
                    var xx = x0
                    while xx < x1 {
                        sum += Int(row[xx])
                        n += 1
                        xx += xs
                    }
                    yy += ys
                }
                out[y * dw + x] = UInt8((sum + n / 2) / max(n, 1))
            }
        }
        // swiftlint:disable:next force_try
        return try! ImageFrame(width: dw, height: dh, format: .gray8, pixels: out)
    }

    /// Pixel rectangle of a normalized ROI grown by `margin` (fraction of its size on each side).
    public static func roiRect(_ roi: ROI, margin: Double, width: Int, height: Int) -> PixelRect {
        roi.box(frameWidth: width, frameHeight: height).expanded(by: margin)
            .clipped(width: Double(width), height: Double(height)).integerBounds
    }
}

/// Device heat, mirrored from `ProcessInfo.ThermalState` so the policy is testable anywhere.
public enum ThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical
    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

/// Decides which camera frames get analysed: a target rate that drops as the phone heats up, so
/// iOS never has to shut the camera down mid-game; and never more than one analysis at a time.
public struct AnalysisPacer: Equatable {
    public var targetFPS: Double
    public private(set) var thermal: ThermalLevel = .nominal
    /// Load policy: no analysis at all (recording continues).
    public var paused = false
    /// Analysis slots that came due while the previous analysis was still running.
    public private(set) var droppedSlots = 0
    private var lastAnalysed: TimeInterval?
    private var lastDropCounted: TimeInterval?

    public init(targetFPS: Double = 10) {
        precondition(targetFPS > 0)
        self.targetFPS = targetFPS
    }

    /// nominal/fair: full rate; serious: half; critical: 2 fps (keep the session alive, minimum work).
    public var effectiveFPS: Double {
        switch thermal {
        case .nominal, .fair: return targetFPS
        case .serious: return targetFPS / 2
        case .critical: return min(targetFPS, 2)
        }
    }

    public mutating func setThermal(_ level: ThermalLevel) {
        thermal = level
    }

    /// Call for every camera frame; true = analyse this one. `analysisBusy` drops the frame instead
    /// of queueing it (queued frames only add latency).
    public mutating func shouldAnalyse(at timestamp: TimeInterval, analysisBusy: Bool) -> Bool {
        if paused { return false }
        let interval = 1 / effectiveFPS - 0.5 / 120  // half-frame tolerance: 30 fps camera / 10 fps -> every 3rd frame
        let due = lastAnalysed.map { timestamp < $0 || timestamp - $0 >= interval } ?? true
        if analysisBusy {
            // count each missed slot once, not every camera frame while busy
            if due, lastDropCounted.map({ timestamp < $0 || timestamp - $0 >= interval }) ?? true {
                droppedSlots += 1
                lastDropCounted = timestamp
            }
            return false
        }
        guard due else { return false }
        lastAnalysed = timestamp
        return true
    }

    public mutating func reset() {
        lastAnalysed = nil
        lastDropCounted = nil
    }
}
