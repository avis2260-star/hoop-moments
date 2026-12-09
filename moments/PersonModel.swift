import Foundation
import Trigger

public struct Point: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Body joints used for moments (a subset shared by Apple Vision and COCO-17 pose models).
public enum Joint: String, CaseIterable, Sendable {
    case nose
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
}

public struct Keypoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var confidence: Double
    public init(x: Double, y: Double, confidence: Double) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}

/// One person in an analysis frame. Coordinates are pixels of `AnalysisFrame.image`, top-left origin.
public struct PersonObservation: Equatable, Sendable {
    public var box: BoundingBox
    public var keypoints: [Joint: Keypoint]
    public var confidence: Double

    public init(box: BoundingBox, keypoints: [Joint: Keypoint] = [:], confidence: Double = 1) {
        self.box = box
        self.keypoints = keypoints
        self.confidence = confidence
    }

    public func joint(_ j: Joint, minConfidence: Double = 0.3) -> Point? {
        guard let k = keypoints[j], k.confidence >= minConfidence else { return nil }
        return Point(x: k.x, y: k.y)
    }

    /// Mean y of the confident ankles (or nil).
    public var ankleY: Double? { meanY(.leftAnkle, .rightAnkle) }
    public var hipY: Double? { meanY(.leftHip, .rightHip) }
    public var meanKeypointConfidence: Double {
        keypoints.isEmpty ? 0 : keypoints.values.map(\.confidence).reduce(0, +) / Double(keypoints.count)
    }

    private func meanY(_ a: Joint, _ b: Joint) -> Double? {
        let ys = [joint(a), joint(b)].compactMap { $0?.y }
        return ys.isEmpty ? nil : ys.reduce(0, +) / Double(ys.count)
    }

    /// Box spanning the confident joints, grown for head and feet — for pose models that give no box.
    public static func boxFromKeypoints(_ k: [Joint: Keypoint], minConfidence: Double = 0.3) -> BoundingBox? {
        let pts = k.values.filter { $0.confidence >= minConfidence }
        guard pts.count >= 4, let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(),
              let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max(), y1 > y0 else { return nil }
        let h = y1 - y0
        let w = max(x1 - x0, 0.35 * h)
        let cx = (x0 + x1) / 2
        return BoundingBox(x: cx - w / 2 - 0.1 * w, y: y0 - 0.12 * h, width: w * 1.2, height: h * 1.17)
    }
}

/// Finds people (box + pose) in a frame — Apple Vision on device, fakes in tests.
public protocol PersonDetector: AnyObject {
    func detect(in frame: ImageFrame) throws -> [PersonObservation]
}

/// Reads a jersey number from the torso area (Vision text recognition on device).
public protocol JerseyNumberReader: AnyObject {
    /// `torso` in pixels of `frame`. Returns the number and a 0…1 confidence.
    func readNumber(in frame: ImageFrame, torso: BoundingBox) -> (number: Int, confidence: Double)?
}

/// Playing area in normalized frame coordinates (0…1, top-left origin). People whose feet are outside
/// (bench, spectators, someone next to the phone) are never the subject of a moment.
public struct CourtArea: Equatable, Codable, Sendable {
    public var corners: [Point]

    public init(corners: [Point]) {
        self.corners = corners
    }

    public static let fullFrame = CourtArea(corners: [Point(x: 0, y: 0), Point(x: 1, y: 0), Point(x: 1, y: 1), Point(x: 0, y: 1)])

    public var isValid: Bool { corners.count >= 3 && corners.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) } }

    /// Even-odd ray casting (any simple polygon).
    public func contains(_ p: Point) -> Bool {
        guard corners.count >= 3 else { return true }
        var inside = false
        var j = corners.count - 1
        for i in 0..<corners.count {
            let a = corners[i], b = corners[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}
