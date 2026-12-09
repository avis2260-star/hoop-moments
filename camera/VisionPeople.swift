#if canImport(Vision) && os(iOS)
import CoreVideo
import Foundation
import Moments
import Trigger
import TriggerApple
import Vision

/// People + body pose from Apple Vision (`VNDetectHumanBodyPoseRequest`), as `PersonObservation`s in
/// pixels of the analysis image. Vision gives no box, so it is derived from the joints.
/// Small far-away players (< ~60 px tall in the analysis image) may be missed — use a 1280 px analysis
/// image and place the phone close to the half where the game is played.
public final class VisionPersonDetector: PersonDetector {
    private let request = VNDetectHumanBodyPoseRequest()
    public let minJointConfidence: Float

    public init(minJointConfidence: Float = 0.1) {
        self.minJointConfidence = minJointConfidence
    }

    static let joints: [(Moments.Joint, VNHumanBodyPoseObservation.JointName)] = [
        (.nose, .nose),
        (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
        (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
        (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
        (.leftHip, .leftHip), (.rightHip, .rightHip),
        (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
        (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
    ]

    public func detect(in frame: ImageFrame) throws -> [PersonObservation] {
        let buffer = try frame.makePixelBuffer()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        try handler.perform([request])
        let w = Double(frame.width), h = Double(frame.height)
        return (request.results ?? []).compactMap { observation in
            guard let points = try? observation.recognizedPoints(.all) else { return nil }
            var keypoints: [Moments.Joint: Moments.Keypoint] = [:]
            for (joint, name) in Self.joints {
                guard let p = points[name], p.confidence >= minJointConfidence else { continue }
                // Vision: normalized, bottom-left origin
                keypoints[joint] = Moments.Keypoint(x: Double(p.location.x) * w, y: (1 - Double(p.location.y)) * h, confidence: Double(p.confidence))
            }
            guard let box = PersonObservation.boxFromKeypoints(keypoints) else { return nil }
            return PersonObservation(box: box, keypoints: keypoints, confidence: Double(observation.confidence))
        }
    }
}

/// Reads a 1–2 digit jersey number from the torso with `VNRecognizeTextRequest`.
public final class VisionJerseyNumberReader: JerseyNumberReader {
    public init() {}

    public func readNumber(in frame: ImageFrame, torso: BoundingBox) -> (number: Int, confidence: Double)? {
        let rect = torso.clipped(width: Double(frame.width), height: Double(frame.height)).integerBounds
        guard var crop = frame.cropped(to: rect), crop.width >= 12, crop.height >= 12 else { return nil }
        if crop.height < 96 {  // text recognition needs a few dozen pixels per digit
            let s = 96.0 / Double(crop.height)
            crop = crop.resized(width: Int(Double(crop.width) * s), height: 96)
        }
        guard let buffer = try? crop.makePixelBuffer() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.15
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:]).perform([request])
        } catch {
            return nil
        }
        var best: (Int, Double)?
        for observation in request.results ?? [] {
            for candidate in observation.topCandidates(3) {
                let text = candidate.string.trimmingCharacters(in: .whitespaces)
                guard (1...2).contains(text.count), text.allSatisfy(\.isNumber), let n = Int(text) else { continue }
                if Double(candidate.confidence) > (best?.1 ?? 0) { best = (n, Double(candidate.confidence)) }
            }
        }
        return best.map { (number: $0.0, confidence: $0.1) }
    }
}
/// Reads a score (1–3 digits, the largest number in the box) from a scoreboard crop.
public final class VisionScoreReader: ScoreReader {
    public init() {}

    public func readScore(in crop: ImageFrame) -> Int? {
        guard crop.width >= 8, crop.height >= 8 else { return nil }
        var image = crop
        if image.height < 64 {  // a few dozen pixels per digit
            let s = 64.0 / Double(image.height)
            image = image.resized(width: Int(Double(image.width) * s), height: 64)
        }
        guard let buffer = try? image.makePixelBuffer() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:]).perform([request])
        } catch {
            return nil
        }
        // LED / segment digits: take the tallest digit-only text in the box
        var best: (value: Int, height: CGFloat, confidence: Float)?
        for observation in request.results ?? [] {
            guard let c = observation.topCandidates(1).first else { continue }
            let digits = c.string.filter(\.isNumber)
            guard (1...3).contains(digits.count), digits.count * 2 >= c.string.count, let n = Int(digits), c.confidence >= 0.3 else { continue }
            let h = observation.boundingBox.height
            if best == nil || h > best!.height { best = (n, h, c.confidence) }
        }
        return best?.value
    }
}
#endif
