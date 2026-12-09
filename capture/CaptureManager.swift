import Foundation
import Trigger

/// Connects a `MomentSource` (e.g. the stage-1 `TriggerEngine`) to still capture and storage.
///
/// Guarantees, in order of checking for each candidate:
///  1. nothing is captured unless the manager is running;
///  2. at most `maxInFlight` captures are being taken *or saved* — a new trigger meanwhile is dropped (`busy`);
///  3. no capture within `cooldown` seconds (media time) of the last accepted one;
///  4. at most `maxCaptures` per session;
///  5. no capture when storage cannot hold another image (one `storageFull` event per episode).
/// A capture or save that fails releases its slot and gives the cooldown back, so the next real
/// moment is not lost because of a transient error.
///
/// Thread-safety: `handle`/`process` may be called from the analysis queue while completions arrive
/// on other queues; all state is behind one lock. Events are delivered on `callbackQueue`.
public final class CaptureManager {
    public enum State: Equatable, Sendable {
        case idle
        case running
        case stopped
    }

    public struct Policy: Equatable {
        public var cooldown: TimeInterval = 2.0
        public var maxInFlight = 1
        public var maxCaptures = 400
        public init() {}
        public init(cooldown: TimeInterval, maxInFlight: Int = 1, maxCaptures: Int = 400) {
            self.cooldown = cooldown
            self.maxInFlight = maxInFlight
            self.maxCaptures = maxCaptures
        }
    }

    public struct Stats: Equatable, Sendable {
        public var candidates = 0
        public var accepted = 0
        public var saved = 0
        public var failed = 0
        public var rejected: [CaptureRejection: Int] = [:]
        public var analysisErrors = 0
    }

    public let policy: Policy
    public var onEvent: ((CaptureEvent) -> Void)?

    private let capturer: StillCapturer
    private let store: MomentStore
    private let storageQueue: TaskQueue
    private let callbackQueue: TaskQueue
    private let lock = NSLock()

    private var state: State = .idle
    private var generation = 0          // bumps on start/stop: late completions of an old run are ignored
    private var inFlight = 0
    private var lastAccepted: TimeInterval?
    private var nextID = 1
    private var storageFullReported = false
    private var stats = Stats()
    private var rollbackTimes: [Int: TimeInterval?] = [:]  // capture id -> lastAccepted before it

    public init(policy: Policy = Policy(), capturer: StillCapturer, store: MomentStore,
                storageQueue: TaskQueue = DispatchTaskQueue(label: "capture.storage", qos: .utility),
                callbackQueue: TaskQueue = DispatchTaskQueue(label: "capture.events")) {
        precondition(policy.cooldown >= 0 && policy.maxInFlight >= 1 && policy.maxCaptures >= 0)
        self.policy = policy
        self.capturer = capturer
        self.store = store
        self.storageQueue = storageQueue
        self.callbackQueue = callbackQueue
    }

    public var currentState: State { locked { state } }
    public var currentStats: Stats { locked { stats } }
    public var capturesInFlight: Int { locked { inFlight } }

    public func start() {
        let changed: Bool = locked {
            guard state != .running else { return false }
            state = .running
            generation += 1
            inFlight = 0
            rollbackTimes = [:]
            lastAccepted = nil
            storageFullReported = false
            stats = Stats()
            return true
        }
        if changed { emit(.stateChanged(.running)) }
    }

    /// Stops accepting moments and resolves pending captures (their results are discarded).
    public func stop() {
        let changed: Bool = locked {
            guard state == .running else { return false }
            state = .stopped
            generation += 1
            inFlight = 0
            return true
        }
        guard changed else { return }
        capturer.cancelPending()
        emit(.stateChanged(.stopped))
    }

    /// Analyse one frame with `source` and capture if it yields a moment. Analysis errors are
    /// reported as events and never stop the session.
    @discardableResult
    public func process(_ frame: AnalysisFrame, with source: MomentSource) -> MomentCandidate? {
        guard currentState == .running else { return nil }
        do {
            guard let candidate = try source.evaluate(frame) else { return nil }
            handle(candidate)
            return candidate
        } catch {
            locked { stats.analysisErrors += 1 }
            emit(.failed(.analysisFailed(String(describing: error)), candidate: nil))
            return nil
        }
    }

    /// Decide on a candidate. Returns nil when accepted, otherwise why it was dropped.
    @discardableResult
    public func handle(_ candidate: MomentCandidate) -> CaptureRejection? {
        var reportFull: Int64?
        let decision: Result<(id: Int, generation: Int), CaptureRejection> = locked {
            stats.candidates += 1
            let verdict: CaptureRejection?
            if state != .running {
                verdict = .notRunning
            } else if inFlight >= policy.maxInFlight {
                verdict = .busy
            } else if let last = lastAccepted, candidate.timestamp >= last,
                      candidate.timestamp - last < policy.cooldown - 1e-6 {
                verdict = .cooldown
            } else if stats.accepted >= policy.maxCaptures {
                verdict = .budgetReached
            } else {
                let usable = store.usableBytes()
                if usable < store.estimatedImageBytes {
                    verdict = .storageFull
                    if !storageFullReported {
                        storageFullReported = true
                        reportFull = max(0, usable)
                    }
                } else {
                    verdict = nil
                    storageFullReported = false
                }
            }
            if let verdict {
                stats.rejected[verdict, default: 0] += 1
                return .failure(verdict)
            }
            let id = nextID
            nextID += 1
            inFlight += 1
            rollbackTimes[id] = .some(lastAccepted)
            lastAccepted = candidate.timestamp
            stats.accepted += 1
            return .success((id, generation))
        }

        switch decision {
        case let .failure(reason):
            emit(.rejected(candidate, reason))
            if let bytes = reportFull { emit(.storageFull(availableBytes: bytes)) }
            return reason
        case let .success(ticket):
            emit(.accepted(candidate, id: ticket.id))
            capturer.capture(for: candidate) { [weak self] result in
                self?.captured(result, candidate: candidate, ticket: ticket)
            }
            return nil
        }
    }

    // MARK: - Pipeline

    private func captured(_ result: Result<CapturedImage, CaptureError>, candidate: MomentCandidate,
                          ticket: (id: Int, generation: Int)) {
        switch result {
        case let .failure(error):
            finish(.failure(error), candidate: candidate, ticket: ticket)
        case let .success(image):
            storageQueue.async { [weak self] in
                guard let self else { return }
                guard self.locked({ self.generation == ticket.generation }) else { return }
                do {
                    let saved = try self.store.save(image, for: candidate)
                    self.finish(.success(saved), candidate: candidate, ticket: ticket)
                } catch let error as CaptureError {
                    self.finish(.failure(error), candidate: candidate, ticket: ticket)
                } catch {
                    self.finish(.failure(.storageWriteFailed(String(describing: error))), candidate: candidate, ticket: ticket)
                }
            }
        }
    }

    private func finish(_ outcome: Result<SavedMoment, CaptureError>, candidate: MomentCandidate, ticket: (id: Int, generation: Int)) {
        let current: Bool = locked {
            guard generation == ticket.generation else { return false }
            inFlight = max(0, inFlight - 1)
            switch outcome {
            case .success:
                stats.saved += 1
            case .failure:
                stats.failed += 1
                stats.accepted = max(0, stats.accepted - 1)  // a failed capture does not use the budget
                // give the cooldown back unless a later capture has been accepted since
                if lastAccepted == candidate.timestamp, let previous = rollbackTimes[ticket.id] {
                    lastAccepted = previous
                }
            }
            rollbackTimes[ticket.id] = nil
            return true
        }
        guard current else { return }
        switch outcome {
        case let .success(saved): emit(.saved(saved))
        case let .failure(error):
            emit(.failed(error, candidate: candidate))
            if case let .storageFull(bytes) = error { emit(.storageFull(availableBytes: bytes)) }
        }
    }

    // MARK: - Helpers

    private func emit(_ event: CaptureEvent) {
        guard let onEvent else { return }
        callbackQueue.async { onEvent(event) }
    }

    @discardableResult
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}
