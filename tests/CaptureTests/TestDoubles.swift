import Foundation
import XCTest
@testable import Capture
import Trigger

/// Holds work until the test runs it — lets a test freeze a capture "while saving".
final class ManualTaskQueue: TaskQueue {
    private(set) var queued: [() -> Void] = []
    func async(_ work: @escaping () -> Void) { queued.append(work) }
    func runAll() {
        while !queued.isEmpty { queued.removeFirst()() }
    }
}

/// Still capturer whose captures complete only when the test says so.
final class ManualStillCapturer: StillCapturer {
    struct Request {
        let candidate: MomentCandidate
        let completion: (Result<CapturedImage, CaptureError>) -> Void
    }

    private(set) var requests: [Request] = []
    private(set) var cancelCount = 0
    private var open: [Int] = []

    func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void) {
        open.append(requests.count)
        requests.append(Request(candidate: candidate, completion: completion))
    }

    func cancelPending() {
        cancelCount += 1
        let ids = open
        open.removeAll()
        ids.forEach { requests[$0].completion(.failure(.captureFailed("cancelled"))) }
    }

    func succeed(_ index: Int = -1, bytes: Int = 1000) {
        let i = index < 0 ? requests.count - 1 : index
        open.removeAll { $0 == i }
        let c = requests[i].candidate
        requests[i].completion(.success(CapturedImage(data: Data(repeating: 7, count: bytes), fileExtension: "heic",
                                                      timestamp: c.timestamp - 0.1, width: 3840, height: 2160)))
    }

    func fail(_ error: CaptureError, _ index: Int = -1) {
        let i = index < 0 ? requests.count - 1 : index
        open.removeAll { $0 == i }
        requests[i].completion(.failure(error))
    }

    /// Simulates a result arriving after it was cancelled (must be ignored).
    func lateSuccess(_ index: Int) {
        let c = requests[index].candidate
        requests[index].completion(.success(CapturedImage(data: Data([1]), fileExtension: "heic", timestamp: c.timestamp,
                                                          width: 1, height: 1)))
    }
}

final class FakeStore: MomentStore {
    var usable: Int64 = 10_000_000_000
    var estimatedImageBytes: Int64 = 4_000_000
    var error: CaptureError?
    private(set) var saved: [SavedMoment] = []

    func usableBytes() -> Int64 { usable }

    func save(_ image: CapturedImage, for candidate: MomentCandidate) throws -> SavedMoment {
        if let error { throw error }
        let m = SavedMoment(index: saved.count + 1, fileName: "\(saved.count + 1).heic", mediaTime: image.timestamp,
                            candidateTime: candidate.timestamp, wallTime: "", reason: candidate.reason, score: candidate.score,
                            roiName: candidate.roiName, region: candidate.region, width: image.width, height: image.height,
                            bytes: image.data.count, tags: candidate.tags, subjectID: candidate.subjectID)
        saved.append(m)
        return m
    }
}

final class InMemoryFileSystem: FileSystem {
    var capacity: Int64 = 50_000_000_000
    var files: [String: Data] = [:]
    var directories: Set<String> = []
    /// Return an error to make that write fail.
    var writeFailure: ((URL) -> Error?)?

    struct WriteError: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    func availableCapacity(at url: URL) throws -> Int64 { capacity }
    func createDirectory(at url: URL) throws { directories.insert(url.standardizedFileURL.path) }
    func fileExists(at url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        return directories.contains(p) || files[p] != nil
    }
    func write(_ data: Data, to url: URL) throws {
        if let error = writeFailure?(url) { throw error }
        files[url.standardizedFileURL.path] = data
    }
    func removeItem(at url: URL) throws {
        guard files.removeValue(forKey: url.standardizedFileURL.path) != nil else { throw WriteError(message: "no such file") }
    }
    func data(_ dir: URL, _ name: String) -> Data? { files[dir.appendingPathComponent(name).standardizedFileURL.path] }
}

final class FixedClock: WallClock {
    var date: Date
    init(_ iso: String) { date = ISO8601DateFormatter().date(from: iso)! }
    func now() -> Date { date }
    func advance(_ s: TimeInterval) { date += s }
}

final class EventLog {
    private(set) var events: [CaptureEvent] = []
    func record(_ e: CaptureEvent) { events.append(e) }

    var rejections: [CaptureRejection] {
        events.compactMap { if case let .rejected(_, r) = $0 { return r } else { return nil } }
    }
    var saved: [SavedMoment] {
        events.compactMap { if case let .saved(m) = $0 { return m } else { return nil } }
    }
    var failures: [CaptureError] {
        events.compactMap { if case let .failed(e, _) = $0 { return e } else { return nil } }
    }
    var storageFullCount: Int {
        events.filter { if case .storageFull = $0 { return true } else { return false } }.count
    }
}

func candidate(_ t: TimeInterval, reason: String = "object_detection") -> MomentCandidate {
    MomentCandidate(timestamp: t, reason: reason, score: 0.9, roiName: "hoop",
                    region: BoundingBox(x: 0.4, y: 0.1, width: 0.2, height: 0.3))
}

/// Buffered frame whose "sharpness" is a checkerboard contrast — higher contrast = sharper.
struct FakeFrame: BufferedFrame {
    let timestamp: TimeInterval
    let contrast: UInt8
    var width: Int { 64 }
    var height: Int { 64 }

    func lumaPatch(region: BoundingBox?, maxSide: Int) -> ImageFrame? {
        let side = 16
        var px = [UInt8](repeating: 128, count: side * side)
        for y in 0..<side { for x in 0..<side where (x + y) % 2 == 0 { px[y * side + x] = 128 &+ contrast } }
        return try? ImageFrame(width: side, height: side, format: .gray8, pixels: px)
    }
}
