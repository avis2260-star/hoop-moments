import Dispatch
import Foundation
import Trigger

/// A moment worth capturing, produced by a `MomentSource` (trigger engine today, player-moment engine later).
public struct MomentCandidate: Equatable, Sendable, Codable {
    /// Media time of the analysed frame (seconds, same clock as the sample buffers).
    public let timestamp: TimeInterval
    /// Free-form reason, e.g. "object_detection", "strong_motion_fallback", "jump".
    public let reason: String
    public let score: Double
    public let roiName: String?
    /// Subject area in normalized frame coordinates (0...1, top-left origin) — used to pick the
    /// sharpest frame and, later, for crops. nil = whole frame.
    public let region: BoundingBox?
    /// What made it a moment, e.g. ["jump", "arms_up"].
    public let tags: [String]
    /// Who it is about (player track id), for variety in the final selection.
    public let subjectID: Int?

    public init(timestamp: TimeInterval, reason: String, score: Double = 1, roiName: String? = nil, region: BoundingBox? = nil,
                tags: [String] = [], subjectID: Int? = nil) {
        self.timestamp = timestamp
        self.reason = reason
        self.score = score
        self.roiName = roiName
        self.region = region
        self.tags = tags
        self.subjectID = subjectID
    }
}

/// Encoded still ready to be written.
public struct CapturedImage: Equatable, Sendable {
    public let data: Data
    /// "heic" or "jpg".
    public let fileExtension: String
    /// Media time of the frame that was actually kept (may differ from the candidate's).
    public let timestamp: TimeInterval
    public let width: Int
    public let height: Int

    public init(data: Data, fileExtension: String, timestamp: TimeInterval, width: Int, height: Int) {
        self.data = data
        self.fileExtension = fileExtension
        self.timestamp = timestamp
        self.width = width
        self.height = height
    }
}

public struct SavedMoment: Equatable, Sendable, Codable {
    public let index: Int
    public let fileName: String
    public let mediaTime: TimeInterval
    public let candidateTime: TimeInterval
    public let wallTime: String          // ISO-8601
    public let reason: String
    public let score: Double
    public let roiName: String?
    public let region: BoundingBox?
    public let width: Int
    public let height: Int
    public let bytes: Int
    public let tags: [String]
    public let subjectID: Int?

    public init(index: Int, fileName: String, mediaTime: TimeInterval, candidateTime: TimeInterval, wallTime: String,
                reason: String, score: Double, roiName: String?, region: BoundingBox?, width: Int, height: Int, bytes: Int,
                tags: [String] = [], subjectID: Int? = nil) {
        self.index = index
        self.fileName = fileName
        self.mediaTime = mediaTime
        self.candidateTime = candidateTime
        self.wallTime = wallTime
        self.reason = reason
        self.score = score
        self.roiName = roiName
        self.region = region
        self.width = width
        self.height = height
        self.bytes = bytes
        self.tags = tags
        self.subjectID = subjectID
    }

    private enum CodingKeys: String, CodingKey {
        case index, fileName, mediaTime, candidateTime, wallTime, reason, score, roiName, region, width, height, bytes, tags, subjectID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(index: c.decode(Int.self, forKey: .index), fileName: c.decode(String.self, forKey: .fileName),
                      mediaTime: c.decode(Double.self, forKey: .mediaTime), candidateTime: c.decode(Double.self, forKey: .candidateTime),
                      wallTime: c.decode(String.self, forKey: .wallTime), reason: c.decode(String.self, forKey: .reason),
                      score: c.decode(Double.self, forKey: .score), roiName: c.decodeIfPresent(String.self, forKey: .roiName),
                      region: c.decodeIfPresent(BoundingBox.self, forKey: .region), width: c.decode(Int.self, forKey: .width),
                      height: c.decode(Int.self, forKey: .height), bytes: c.decode(Int.self, forKey: .bytes),
                      tags: c.decodeIfPresent([String].self, forKey: .tags) ?? [],  // manifests written before tags existed
                      subjectID: c.decodeIfPresent(Int.self, forKey: .subjectID))
    }
}

public enum CaptureError: Error, Equatable, CustomStringConvertible {
    case permissionDenied
    case permissionRestricted
    case cameraUnavailable
    case sessionConfigurationFailed(String)
    case sessionInterrupted(String)
    case sessionRuntimeError(String)
    case captureFailed(String)
    case noFrameAvailable
    case encodingFailed(String)
    case analysisFailed(String)
    case storageFull(availableBytes: Int64)
    case storageWriteFailed(String)
    case sessionNotStarted

    public var description: String {
        switch self {
        case .permissionDenied: return "camera access denied (Settings > Privacy > Camera)"
        case .permissionRestricted: return "camera access restricted on this device"
        case .cameraUnavailable: return "back camera unavailable"
        case let .sessionConfigurationFailed(m): return "camera configuration failed: \(m)"
        case let .sessionInterrupted(m): return "camera interrupted: \(m)"
        case let .sessionRuntimeError(m): return "camera error: \(m)"
        case let .captureFailed(m): return "capture failed: \(m)"
        case .noFrameAvailable: return "no buffered frame available for the moment"
        case let .encodingFailed(m): return "image encoding failed: \(m)"
        case let .analysisFailed(m): return "analysis failed: \(m)"
        case let .storageFull(b): return "not enough free storage (\(b / 1_000_000) MB left)"
        case let .storageWriteFailed(m): return "could not save: \(m)"
        case .sessionNotStarted: return "storage session not started"
        }
    }
}

public enum CaptureRejection: String, Error, Equatable, Sendable, Codable, CaseIterable {
    case notRunning
    /// A previous capture is still being taken or saved.
    case busy
    case cooldown
    case budgetReached
    case storageFull
}

public enum CaptureEvent: Equatable {
    case accepted(MomentCandidate, id: Int)
    case rejected(MomentCandidate, CaptureRejection)
    case saved(SavedMoment)
    case failed(CaptureError, candidate: MomentCandidate?)
    case storageFull(availableBytes: Int64)
    case stateChanged(CaptureManager.State)
}

// MARK: - Execution abstractions (deterministic in tests)

/// Where a piece of work runs. Production: a serial DispatchQueue. Tests: immediate or manual.
public protocol TaskQueue: AnyObject {
    func async(_ work: @escaping () -> Void)
}

public final class DispatchTaskQueue: TaskQueue {
    public let queue: DispatchQueue
    public init(label: String, qos: DispatchQoS = .userInitiated) { queue = DispatchQueue(label: label, qos: qos) }
    public func async(_ work: @escaping () -> Void) { queue.async(execute: work) }
}

/// Runs work inline on the caller's thread.
public final class ImmediateTaskQueue: TaskQueue {
    public init() {}
    public func async(_ work: @escaping () -> Void) { work() }
}

public protocol WallClock {
    func now() -> Date
}

public struct SystemWallClock: WallClock {
    public init() {}
    public func now() -> Date { Date() }
}
