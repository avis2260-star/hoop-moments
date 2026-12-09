import Foundation
import XCTest
@testable import Capture
import Trigger

final class StorageServiceTests: XCTestCase {
    let root = URL(fileURLWithPath: "/virtual/Moments", isDirectory: true)
    var fs: InMemoryFileSystem!
    var clock: FixedClock!
    var storage: StorageService!

    override func setUp() {
        fs = InMemoryFileSystem()
        clock = FixedClock("2026-12-09T18:41:03Z")
        clock.advance(0.512)
        storage = StorageService(root: root, fileSystem: fs, clock: clock, timeZone: TimeZone(identifier: "UTC")!)
    }

    private func image(_ bytes: Int = 2000, t: TimeInterval = 12.3) -> CapturedImage {
        CapturedImage(data: Data(repeating: 1, count: bytes), fileExtension: "heic", timestamp: t, width: 3840, height: 2160)
    }

    private func manifest(_ session: StorageService.Session) throws -> [String: Any] {
        let data = try XCTUnwrap(fs.data(session.directory, "moments.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSaveWritesTimestampedFileAndManifest() throws {
        let session = try storage.beginSession(label: "Holon")
        XCTAssertEqual(session.name, "2026-12-09_18-41-03_Holon")
        let saved = try storage.save(image(), for: candidate(12.4))
        XCTAssertEqual(saved.fileName, "0001_20261209-184103-512.heic")
        XCTAssertEqual(fs.data(session.directory, saved.fileName)?.count, 2000)
        XCTAssertEqual(saved.mediaTime, 12.3)
        XCTAssertEqual(saved.candidateTime, 12.4)
        XCTAssertEqual(saved.wallTime, "2026-12-09T18:41:03.512Z")

        let json = try manifest(session)
        XCTAssertEqual(json["session"] as? String, session.name)
        let moments = try XCTUnwrap(json["moments"] as? [[String: Any]])
        XCTAssertEqual(moments.count, 1)
        XCTAssertEqual(moments[0]["file_name"] as? String, saved.fileName)
        XCTAssertEqual(moments[0]["reason"] as? String, "object_detection")
    }

    func testIndexesIncreaseAndNamesStayUniqueWithinOneMillisecond() throws {
        try storage.beginSession()
        let a = try storage.save(image(), for: candidate(1))
        let b = try storage.save(image(), for: candidate(2))  // same wall clock
        XCTAssertNotEqual(a.fileName, b.fileName)
        XCTAssertEqual([a.index, b.index], [1, 2])
        XCTAssertEqual(storage.savedMoments.count, 2)
    }

    func testSessionFolderNameCollision() throws {
        let first = try storage.beginSession()
        let second = try storage.beginSession()
        XCTAssertEqual(second.name, first.name + "-2")
        let third = try storage.beginSession()
        XCTAssertEqual(third.name, first.name + "-3")
    }

    func testLabelIsSanitised() throws {
        let s = try storage.beginSession(label: " a/b:c*? ")
        XCTAssertEqual(s.name, "2026-12-09_18-41-03_abc")
    }

    func testSaveWithoutSessionFails() {
        XCTAssertThrowsError(try storage.save(image(), for: candidate(1))) { error in
            XCTAssertEqual(error as? CaptureError, .sessionNotStarted)
        }
        storage = StorageService(root: root, fileSystem: fs, clock: clock)
        XCTAssertNoThrow(try storage.beginSession())
        storage.endSession()
        XCTAssertThrowsError(try storage.save(image(), for: candidate(1)))
    }

    func testWriteFailureThrowsAndNextSaveWorks() throws {
        let session = try storage.beginSession()
        fs.writeFailure = { url in url.pathExtension == "heic" ? InMemoryFileSystem.WriteError(message: "I/O error") : nil }
        XCTAssertThrowsError(try storage.save(image(), for: candidate(1))) { error in
            guard case let .storageWriteFailed(message)? = error as? CaptureError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("I/O error"), message)
        }
        XCTAssertTrue(storage.savedMoments.isEmpty)
        XCTAssertEqual((try manifest(session)["moments"] as? [Any])?.count, 0, "failed photo is not listed")

        fs.writeFailure = nil
        let saved = try storage.save(image(), for: candidate(2))
        XCTAssertEqual(saved.index, 1, "a failed write does not burn an index")
    }

    func testLowSpaceThrowsStorageFullAndWritesNothing() throws {
        storage = StorageService(root: root, settings: { var s = StorageService.Settings(); s.reserveBytes = 1_000; return s }(),
                                 fileSystem: fs, clock: clock)
        let session = try storage.beginSession()
        let filesBefore = fs.files.count
        fs.capacity = 2_500  // usable = 1500 < 2000-byte image
        XCTAssertEqual(storage.usableBytes(), 1_500)
        XCTAssertThrowsError(try storage.save(image(2000), for: candidate(1))) { error in
            XCTAssertEqual(error as? CaptureError, .storageFull(availableBytes: 2_500))
        }
        XCTAssertEqual(fs.files.count, filesBefore)
        XCTAssertNil(fs.data(session.directory, "0001_20261209-184103-512.heic"))
    }

    func testManifestFailureKeepsThePhotoAndReports() throws {
        let session = try storage.beginSession()
        fs.writeFailure = { url in url.lastPathComponent == "moments.json" ? InMemoryFileSystem.WriteError(message: "busy") : nil }
        XCTAssertThrowsError(try storage.save(image(), for: candidate(1))) { error in
            guard case let .storageWriteFailed(message)? = error as? CaptureError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("photo saved"), message)
        }
        XCTAssertNotNil(fs.data(session.directory, "0001_20261209-184103-512.heic"))
        fs.writeFailure = nil
        _ = try storage.save(image(), for: candidate(2))
        XCTAssertEqual((try manifest(session)["moments"] as? [Any])?.count, 2, "the next save rewrites the full list")
    }

    func testEmptyImageRejected() throws {
        try storage.beginSession()
        XCTAssertThrowsError(try storage.save(CapturedImage(data: Data(), fileExtension: "heic", timestamp: 0, width: 0, height: 0),
                                              for: candidate(1)))
    }

    func testCreateDirectoryFailureIsAStorageError() {
        final class NoDirs: InMemoryFileSystemBase {
            override func createDirectory(at url: URL) throws { throw InMemoryFileSystem.WriteError(message: "read-only") }
        }
        storage = StorageService(root: root, fileSystem: NoDirs(), clock: clock)
        XCTAssertThrowsError(try storage.beginSession()) { error in
            guard case .storageWriteFailed? = error as? CaptureError else { return XCTFail("\(error)") }
        }
    }

    func testRealDiskRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capture-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = StorageService(root: dir, settings: { var s = StorageService.Settings(); s.reserveBytes = 0; return s }())
        XCTAssertGreaterThan(disk.usableBytes(), 0)
        let session = try disk.beginSession(label: "disk")
        let saved = try disk.save(image(), for: candidate(3))
        let onDisk = try Data(contentsOf: session.directory.appendingPathComponent(saved.fileName))
        XCTAssertEqual(onDisk.count, 2000)
        XCTAssertEqual(try StorageService.readManifest(in: session.directory), [saved])
    }
}

/// Subclassable in-memory file system (for overriding one operation).
class InMemoryFileSystemBase: FileSystem {
    func availableCapacity(at url: URL) throws -> Int64 { 1 << 40 }
    func createDirectory(at url: URL) throws {}
    func fileExists(at url: URL) -> Bool { false }
    func write(_ data: Data, to url: URL) throws {}
    func removeItem(at url: URL) throws {}
}
