import Foundation
import XCTest
@testable import Capture
import Trigger

final class CaptureManagerTests: XCTestCase {
    var capturer: ManualStillCapturer!
    var store: FakeStore!
    var storageQueue: ManualTaskQueue!
    var log: EventLog!

    override func setUp() {
        capturer = ManualStillCapturer()
        store = FakeStore()
        storageQueue = ManualTaskQueue()
        log = EventLog()
    }

    private func makeManager(cooldown: TimeInterval = 2.0, maxCaptures: Int = 400, start: Bool = true) -> CaptureManager {
        let m = CaptureManager(policy: .init(cooldown: cooldown, maxCaptures: maxCaptures), capturer: capturer, store: store,
                               storageQueue: storageQueue, callbackQueue: ImmediateTaskQueue())
        m.onEvent = { [log] in log!.record($0) }
        if start { m.start() }
        return m
    }

    /// Complete the last capture and run the save.
    private func completeAndSave() {
        capturer.succeed()
        storageQueue.runAll()
    }

    // MARK: - No double capture

    func testSecondTriggerWhileCaptureInProgressIsRejected() {
        let m = makeManager(cooldown: 0)
        XCTAssertNil(m.handle(candidate(10.0)))
        XCTAssertEqual(m.handle(candidate(10.1)), .busy)
        XCTAssertEqual(m.handle(candidate(13.0)), .busy, "busy is independent of cooldown")
        XCTAssertEqual(capturer.requests.count, 1)
        XCTAssertEqual(m.capturesInFlight, 1)
    }

    func testTriggerWhileStillSavingIsRejected() {
        let m = makeManager(cooldown: 0)
        m.handle(candidate(10.0))
        capturer.succeed()                       // photo taken, save queued but not run yet
        XCTAssertEqual(m.handle(candidate(11.0)), .busy)
        XCTAssertEqual(storageQueue.queued.count, 1)
        storageQueue.runAll()                    // saved -> slot free
        XCTAssertNil(m.handle(candidate(11.5)))
        XCTAssertEqual(store.saved.count, 1)
        XCTAssertEqual(capturer.requests.count, 2)
    }

    func testCooldownAfterSavedCapture() {
        let m = makeManager(cooldown: 2.0)
        m.handle(candidate(10.0))
        completeAndSave()
        XCTAssertEqual(m.handle(candidate(10.5)), .cooldown)
        XCTAssertEqual(m.handle(candidate(11.999)), .cooldown)
        XCTAssertNil(m.handle(candidate(12.0)), "exactly the cooldown counts as elapsed")
        XCTAssertEqual(log.rejections, [.cooldown, .cooldown])
        XCTAssertEqual(capturer.requests.count, 2)
    }

    func testClockGoingBackwardsDoesNotBlockForever() {
        let m = makeManager(cooldown: 2.0)
        m.handle(candidate(100.0))
        completeAndSave()
        XCTAssertNil(m.handle(candidate(1.0)), "new clock (session restarted) must not be inside the old cooldown")
    }

    // MARK: - Errors

    func testFailedCaptureFreesSlotAndGivesCooldownBack() {
        let m = makeManager(cooldown: 2.0)
        m.handle(candidate(10.0))
        capturer.fail(.noFrameAvailable)
        XCTAssertEqual(log.failures, [.noFrameAvailable])
        XCTAssertEqual(m.capturesInFlight, 0)
        XCTAssertNil(m.handle(candidate(10.5)), "a failed capture must not swallow the next real moment")
        XCTAssertEqual(m.currentStats.failed, 1)
        XCTAssertEqual(m.currentStats.accepted, 1, "failed captures do not count toward the budget")
    }

    func testSaveErrorIsReportedAndPipelineRecovers() {
        let m = makeManager(cooldown: 2.0)
        store.error = .storageWriteFailed("disk I/O")
        m.handle(candidate(10.0))
        completeAndSave()
        XCTAssertEqual(log.failures, [.storageWriteFailed("disk I/O")])
        XCTAssertTrue(log.saved.isEmpty)
        XCTAssertEqual(m.currentState, .running, "a save error does not stop the session")

        store.error = nil
        XCTAssertNil(m.handle(candidate(10.5)))
        completeAndSave()
        XCTAssertEqual(log.saved.count, 1)
        XCTAssertEqual(m.currentStats.saved, 1)
        XCTAssertEqual(m.currentStats.failed, 1)
    }

    func testNonCaptureErrorFromStoreIsWrapped() {
        struct Boom: Error {}
        final class ThrowingStore: MomentStore {
            var estimatedImageBytes: Int64 { 1 }
            func usableBytes() -> Int64 { 1_000_000 }
            func save(_ image: CapturedImage, for candidate: MomentCandidate) throws -> SavedMoment { throw Boom() }
        }
        let m = CaptureManager(policy: .init(cooldown: 0), capturer: capturer, store: ThrowingStore(),
                               storageQueue: storageQueue, callbackQueue: ImmediateTaskQueue())
        m.onEvent = { [log] in log!.record($0) }
        m.start()
        m.handle(candidate(1))
        completeAndSave()
        guard case .storageWriteFailed? = log.failures.first else { return XCTFail("\(log.failures)") }
    }

    func testStorageFullAtTriggerRejectsAndReportsOnce() {
        let m = makeManager(cooldown: 0)
        store.usable = 1_000_000  // < 4 MB estimate
        XCTAssertEqual(m.handle(candidate(1)), .storageFull)
        XCTAssertEqual(m.handle(candidate(2)), .storageFull)
        XCTAssertEqual(log.storageFullCount, 1, "one storageFull event per episode, not per trigger")
        XCTAssertTrue(capturer.requests.isEmpty)

        store.usable = 10_000_000_000  // user freed space
        XCTAssertNil(m.handle(candidate(3)))
        completeAndSave()
        store.usable = 0
        XCTAssertEqual(m.handle(candidate(4)), .storageFull)
        XCTAssertEqual(log.storageFullCount, 2, "a new episode is reported again")
    }

    func testStorageFullDuringSave() {
        let m = makeManager(cooldown: 0)
        store.error = .storageFull(availableBytes: 12)
        m.handle(candidate(1))
        completeAndSave()
        XCTAssertEqual(log.failures, [.storageFull(availableBytes: 12)])
        XCTAssertEqual(log.storageFullCount, 1)
        XCTAssertEqual(m.capturesInFlight, 0)
    }

    func testAnalysisErrorIsReportedAndSessionContinues() {
        struct Broken: Error {}
        final class Source: MomentSource {
            var fail = true
            func evaluate(_ frame: AnalysisFrame) throws -> MomentCandidate? {
                if fail { throw Broken() }
                return candidate(frame.timestamp)
            }
        }
        let m = makeManager(cooldown: 0)
        let source = Source()
        let frame = { (t: TimeInterval) in AnalysisFrame(image: ImageFrame(width: 8, height: 8, color: .gray(0), format: .gray8),
                                                         timestamp: t, sourceWidth: 8, sourceHeight: 8) }
        XCTAssertNil(m.process(frame(1), with: source))
        guard case .analysisFailed? = log.failures.first else { return XCTFail("\(log.failures)") }
        source.fail = false
        XCTAssertEqual(m.process(frame(2), with: source)?.timestamp, 2)
        XCTAssertEqual(capturer.requests.count, 1)
        XCTAssertEqual(m.currentStats.analysisErrors, 1)
    }

    // MARK: - Lifecycle and budget

    func testNothingIsCapturedUnlessRunning() {
        let m = makeManager(start: false)
        XCTAssertEqual(m.handle(candidate(1)), .notRunning)
        m.start()
        m.stop()
        XCTAssertEqual(m.handle(candidate(5)), .notRunning)
        XCTAssertTrue(capturer.requests.isEmpty)
    }

    func testBudget() {
        let m = makeManager(cooldown: 0, maxCaptures: 2)
        for t in [1.0, 2.0] {
            XCTAssertNil(m.handle(candidate(t)))
            completeAndSave()
        }
        XCTAssertEqual(m.handle(candidate(3)), .budgetReached)
    }

    func testStopCancelsPendingAndIgnoresLateResults() {
        let m = makeManager(cooldown: 0)
        m.handle(candidate(1))
        m.stop()
        XCTAssertEqual(capturer.cancelCount, 1)
        capturer.lateSuccess(0)
        storageQueue.runAll()
        XCTAssertTrue(store.saved.isEmpty, "results of a stopped session are discarded")
        XCTAssertTrue(log.saved.isEmpty)

        m.start()
        XCTAssertNil(m.handle(candidate(2)), "fresh state after restart")
    }

    func testEventsOrder() {
        let m = makeManager(cooldown: 0)
        m.handle(candidate(1))
        completeAndSave()
        let kinds = log.events.map { e -> String in
            switch e {
            case .stateChanged: return "state"
            case .accepted: return "accepted"
            case .saved: return "saved"
            default: return "other"
            }
        }
        XCTAssertEqual(kinds, ["state", "accepted", "saved"])
        XCTAssertEqual(log.saved.first?.mediaTime ?? 0, 0.9, accuracy: 1e-9, "the kept frame's time is recorded")
        XCTAssertEqual(log.saved.first?.candidateTime, 1)
    }

    func testConcurrentTriggersNeverExceedOneCapture() {
        let capturer = CountingCapturer()
        let m = CaptureManager(policy: .init(cooldown: 0), capturer: capturer, store: store,
                               storageQueue: ImmediateTaskQueue(), callbackQueue: ImmediateTaskQueue())
        m.start()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            m.handle(candidate(Double(i) * 0.01))
        }
        XCTAssertEqual(capturer.maxConcurrent, 1)
        XCTAssertEqual(capturer.count, 1, "nothing completes, so only the first trigger may be accepted")
    }
}

/// Never completes; records how many captures were ever open at once.
final class CountingCapturer: StillCapturer {
    private let lock = NSLock()
    private(set) var count = 0
    private(set) var maxConcurrent = 0
    func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void) {
        lock.lock(); defer { lock.unlock() }
        count += 1
        maxConcurrent = max(maxConcurrent, count)
    }
    func cancelPending() {}
}
