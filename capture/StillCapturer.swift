import Foundation
import Trigger

/// Produces the still for an accepted moment. Completion may be called on any thread, exactly once.
public protocol StillCapturer: AnyObject {
    func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void)
    /// Resolve or fail anything still pending (called when the session stops).
    func cancelPending()
}

/// Default strategy: pick the sharpest full-resolution frame around the moment from a `FrameRingBuffer`
/// (looking back `lookBefore` and waiting up to `lookAfter` for frames after the trigger), then encode it.
public final class BufferedFrameCapturer<Frame: BufferedFrame>: StillCapturer {
    public let buffer: FrameRingBuffer<Frame>
    public let lookBefore: TimeInterval
    public let lookAfter: TimeInterval
    private let encode: (Frame) throws -> CapturedImage
    private let work: TaskQueue
    private var pending: [(MomentCandidate, (Result<CapturedImage, CaptureError>) -> Void)] = []
    private let lock = NSLock()

    /// - Parameters:
    ///   - encode: frame -> HEIC/JPEG (CoreImage on device, a stub in tests). Runs on `work`.
    public init(buffer: FrameRingBuffer<Frame>, lookBefore: TimeInterval = 0.6, lookAfter: TimeInterval = 0.3,
                work: TaskQueue, encode: @escaping (Frame) throws -> CapturedImage) {
        self.buffer = buffer
        self.lookBefore = lookBefore
        self.lookAfter = lookAfter
        self.work = work
        self.encode = encode
    }

    public func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void) {
        lock.lock()
        pending.append((candidate, completion))
        lock.unlock()
        framesDidAdvance()
    }

    /// Call after every `buffer.append` (video queue): resolves moments whose look-after window is complete.
    public func framesDidAdvance() {
        guard let latest = buffer.latestTimestamp else { return }
        resolve { $0.timestamp + lookAfter <= latest }
    }

    public func cancelPending() {
        resolve { _ in true }
    }

    private func resolve(where ready: (MomentCandidate) -> Bool) {
        lock.lock()
        let due = pending.filter { ready($0.0) }
        pending.removeAll { ready($0.0) }
        lock.unlock()
        for (candidate, completion) in due {
            let frames = buffer.frames(from: candidate.timestamp - lookBefore, to: candidate.timestamp + lookAfter)
            work.async { [encode, lookBefore, lookAfter] in
                guard let best = BestFrameSelector.select(from: frames, for: candidate, window: max(lookBefore, lookAfter)) else {
                    completion(.failure(.noFrameAvailable))
                    return
                }
                do {
                    completion(.success(try encode(best)))
                } catch let error as CaptureError {
                    completion(.failure(error))
                } catch {
                    completion(.failure(.encodingFailed(String(describing: error))))
                }
            }
        }
    }
}
