import Capture
import Foundation

/// "Mark this moment!" from the remote (another phone, a Bluetooth shutter button or the volume button):
/// the next analysed frame becomes a moment that is always kept.
public final class ManualMarkSource: MomentSource, TimingReporting, DetectorCadenceAdjustable {
    public static let tag = "manual"
    public let inner: MomentSource
    private let lock = NSLock()
    private var pending = 0
    public private(set) var marks = 0

    public weak var timing: TimingSink? {
        didSet { (inner as? TimingReporting)?.timing = timing }
    }

    public init(inner: MomentSource) {
        self.inner = inner
    }

    /// Thread-safe.
    public func requestMark() {
        lock.lock()
        pending += 1
        lock.unlock()
    }

    public func setDetectorEveryNFrames(_ n: Int?) {
        (inner as? DetectorCadenceAdjustable)?.setDetectorEveryNFrames(n)
    }

    public func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
        let found = try inner.evaluate(frame)  // the engine keeps its state either way
        lock.lock()
        let marked = pending > 0
        if marked { pending = 0; marks += 1 }
        lock.unlock()
        guard marked else { return found }
        return MomentCandidate(timestamp: frame.timestamp, reason: Self.tag, score: max(found?.score ?? 0, 1) + 2,
                               roiName: found?.roiName, region: found?.region,
                               tags: [Self.tag] + (found?.tags ?? []), subjectID: found?.subjectID)
    }
}

extension SavedMoment {
    /// Marked by hand during the game (always kept).
    public var isManual: Bool { tags.contains(ManualMarkSource.tag) }
}
