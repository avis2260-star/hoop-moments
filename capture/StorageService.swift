import Foundation
import Trigger

/// File-system operations the storage layer needs (a fake in tests).
public protocol FileSystem: AnyObject {
    /// Bytes the app can still use on the volume holding `url`.
    func availableCapacity(at url: URL) throws -> Int64
    func createDirectory(at url: URL) throws
    func fileExists(at url: URL) -> Bool
    /// Atomic write (never leaves a half-written file behind).
    func write(_ data: Data, to url: URL) throws
    func removeItem(at url: URL) throws
}

public final class DiskFileSystem: FileSystem {
    private let fm = FileManager.default
    public init() {}

    public func availableCapacity(at url: URL) throws -> Int64 {
        #if os(iOS) || os(macOS) || os(tvOS) || os(visionOS)
        // "important usage" = what iOS will free (caches, offloaded apps) for a user-initiated save.
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return Int64(values.volumeAvailableCapacity ?? 0)
        #else
        let attrs = try fm.attributesOfFileSystem(forPath: url.path)
        return (attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        #endif
    }

    public func createDirectory(at url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func fileExists(at url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    public func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    public func removeItem(at url: URL) throws {
        try fm.removeItem(at: url)
    }
}

/// What `CaptureManager` needs from storage.
public protocol MomentStore: AnyObject {
    /// Free bytes minus the reserve; <= 0 means "full". Cheap enough to call per trigger.
    func usableBytes() -> Int64
    /// Rough size of one saved still, used to refuse a capture that would not fit.
    var estimatedImageBytes: Int64 { get }
    func save(_ image: CapturedImage, for candidate: MomentCandidate) throws -> SavedMoment
}

/// Saves stills into `<root>/<session>/` with timestamped names and keeps `moments.json` (the list
/// stage 3's gallery reads) in step after every save. Thread-safe.
///
/// Files stay in the app's container; exporting the chosen ones to Photos is a stage-3 action, so a
/// game does not flood the camera roll with hundreds of candidates.
public final class StorageService: MomentStore {
    public struct Settings: Equatable {
        /// Keep at least this much free for the OS and for continuous recording.
        public var reserveBytes: Int64 = 1_000_000_000
        public var estimatedImageBytes: Int64 = 4_000_000
        public var manifestName = "moments.json"
        public init() {}
    }

    public struct Session: Equatable {
        public let name: String
        public let directory: URL
        public let startedAt: Date
    }

    public let root: URL
    public let settings: Settings
    public var estimatedImageBytes: Int64 { settings.estimatedImageBytes }
    public var session: Session? {
        lock.lock(); defer { lock.unlock() }
        return currentSession
    }

    private let fs: FileSystem
    private let clock: WallClock
    private let timeZone: TimeZone
    private let lock = NSLock()
    private var currentSession: Session?
    private var moments: [SavedMoment] = []
    private var nextIndex = 1

    /// File and folder names use local time (`timeZone`); the manifest stores ISO-8601 with offset.
    public init(root: URL, settings: Settings = Settings(), fileSystem: FileSystem = DiskFileSystem(),
                clock: WallClock = SystemWallClock(), timeZone: TimeZone = .current) {
        self.root = root
        self.timeZone = timeZone
        self.settings = settings
        self.fs = fileSystem
        self.clock = clock
    }

    /// `<Application Support>/Moments` on device: not visible in Files, backed up only if you want it.
    public static func defaultRoot() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent("Moments", isDirectory: true)
    }

    /// Creates `<root>/<yyyy-MM-dd_HH-mm-ss>[_label]` (suffixed -2, -3… if it exists) and makes it current.
    @discardableResult
    public func beginSession(label: String? = nil) throws -> Session {
        lock.lock(); defer { lock.unlock() }
        let now = clock.now()
        var base = format(now, "yyyy-MM-dd_HH-mm-ss")
        if let label = label.map(Self.sanitize), !label.isEmpty { base += "_" + label }
        var name = base
        var n = 2
        while fs.fileExists(at: root.appendingPathComponent(name, isDirectory: true)) {
            name = "\(base)-\(n)"
            n += 1
        }
        let dir = root.appendingPathComponent(name, isDirectory: true)
        do {
            try fs.createDirectory(at: dir)
        } catch {
            throw CaptureError.storageWriteFailed("cannot create \(name): \(error)")
        }
        let s = Session(name: name, directory: dir, startedAt: now)
        currentSession = s
        moments = []
        nextIndex = 1
        try writeManifestLocked()
        return s
    }

    public func endSession() {
        lock.lock(); defer { lock.unlock() }
        currentSession = nil
    }

    public var savedMoments: [SavedMoment] {
        lock.lock(); defer { lock.unlock() }
        return moments
    }

    public func usableBytes() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return usableBytesLocked()
    }

    private func usableBytesLocked() -> Int64 {
        let probe = currentSession?.directory ?? root
        let free = (try? fs.availableCapacity(at: probe)) ?? (try? fs.availableCapacity(at: root.deletingLastPathComponent())) ?? 0
        return free - settings.reserveBytes
    }

    public func save(_ image: CapturedImage, for candidate: MomentCandidate) throws -> SavedMoment {
        lock.lock(); defer { lock.unlock() }
        guard let session = currentSession else { throw CaptureError.sessionNotStarted }
        guard !image.data.isEmpty else { throw CaptureError.encodingFailed("empty image data") }

        let usable = usableBytesLocked()
        if usable < Int64(image.data.count) {
            throw CaptureError.storageFull(availableBytes: max(0, usable + settings.reserveBytes))
        }
        let now = clock.now()
        let index = nextIndex
        let fileName = String(format: "%04d_", index) + format(now, "yyyyMMdd-HHmmss-SSS") + "." + image.fileExtension
        do {
            try fs.write(image.data, to: session.directory.appendingPathComponent(fileName))
        } catch {
            throw CaptureError.storageWriteFailed("\(fileName): \(error)")
        }
        nextIndex += 1
        let saved = SavedMoment(index: index, fileName: fileName, mediaTime: image.timestamp, candidateTime: candidate.timestamp,
                                wallTime: iso8601(now), reason: candidate.reason, score: candidate.score,
                                roiName: candidate.roiName, region: candidate.region,
                                width: image.width, height: image.height, bytes: image.data.count,
                                tags: candidate.tags, subjectID: candidate.subjectID)
        moments.append(saved)
        do {
            try writeManifestLocked()
        } catch {
            // The photo is on disk; the list is rebuilt on the next successful save. Report, don't lose the photo.
            throw CaptureError.storageWriteFailed("photo saved as \(fileName) but \(settings.manifestName) failed: \(error)")
        }
        return saved
    }

    // MARK: - Manifest

    struct Manifest: Codable {
        let session: String
        let startedAt: String
        let moments: [SavedMoment]
    }

    private func writeManifestLocked() throws {
        guard let session = currentSession else { return }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Manifest(session: session.name, startedAt: iso8601(session.startedAt), moments: moments))
        try fs.write(data, to: session.directory.appendingPathComponent(settings.manifestName))
    }

    public static func readManifest(in directory: URL, name: String = "moments.json") throws -> [SavedMoment] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent(name))).moments
    }

    // MARK: - Formatting

    private func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = pattern
        return f.string(from: date)
    }

    private func iso8601(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { !bad.contains($0) })).trimmingCharacters(in: .whitespaces)
    }
}
