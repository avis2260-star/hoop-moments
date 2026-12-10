import Foundation
import Trigger

/// "Like a photographer", without moving the lens during the game: the camera stays wide (4K) so no
/// moment is missed, and the close-up is made afterwards from the picture itself — a cropped photo
/// around the player, and clips that push in on the action and pull back out.
public enum SmartFraming {
    public struct Tuning: Equatable {
        /// The crop is this many times the player's height (room for the ball, the hoop, the defender).
        public var context = 2.4
        /// Never smaller than this share of the frame height (4K: ≥ 1080 px tall → still sharp).
        public var minHeight = 0.5
        /// Photo shape: 4:5 portrait.
        public var photoAspect = 4.0 / 5.0
        /// Seconds to push in / pull out in a clip.
        public var ramp = 0.8
        public init() {}
    }

    /// Normalized crop (0…1 of the frame) for a close-up photo of `region`; nil = keep the full frame
    /// (no subject, or the player already fills the picture).
    public static func photoCrop(_ region: BoundingBox?, frameAspect: Double, tuning: Tuning = Tuning()) -> BoundingBox? {
        crop(region, frameAspect: frameAspect, cropAspect: tuning.photoAspect, tuning: tuning, headroom: 0.58)
    }

    /// Normalized 16:9 crop the clip zooms into (same shape as the video).
    public static func clipCrop(_ region: BoundingBox?, frameAspect: Double, tuning: Tuning = Tuning()) -> BoundingBox? {
        crop(region, frameAspect: frameAspect, cropAspect: frameAspect, tuning: tuning, headroom: 0.55)
    }

    /// - headroom: where the player's centre sits vertically in the crop (0.58 = a little below the middle,
    ///   leaving room above for the ball and the hoop).
    static func crop(_ region: BoundingBox?, frameAspect: Double, cropAspect: Double, tuning: Tuning, headroom: Double) -> BoundingBox? {
        guard let r = region, r.width > 0, r.height > 0, frameAspect > 0 else { return nil }
        // heights in frame-height units, widths in frame-width units
        var h = max(tuning.minHeight, min(1, r.height * tuning.context))
        var w = h * cropAspect / frameAspect
        if w > 1 {  // a wide crop of a tall frame: limited by the width
            w = 1
            h = w * frameAspect / cropAspect
        }
        guard w < 0.95 || h < 0.95 else { return nil }  // hardly any zoom: keep the original
        let cx = r.x + r.width / 2, cy = r.y + r.height / 2
        let x = min(max(cx - w / 2, 0), 1 - w)
        let y = min(max(cy - h * headroom, 0), 1 - h)
        return BoundingBox(x: x, y: y, width: w, height: h)
    }

    /// A clip's camera move: wide → (push in) → close on the moment → (pull out) → wide.
    public struct Move: Equatable {
        public let crop: BoundingBox
        /// Seconds into the clip.
        public let zoomInStart: Double
        public let zoomInEnd: Double
        public let zoomOutStart: Double
        public let zoomOutEnd: Double
    }

    /// - momentAt: seconds into the clip when the moment happens (the clip's "before" length).
    public static func clipMove(_ region: BoundingBox?, frameAspect: Double, momentAt: Double, duration: Double,
                                tuning: Tuning = Tuning()) -> Move? {
        guard duration >= 2, let crop = clipCrop(region, frameAspect: frameAspect, tuning: tuning) else { return nil }
        let ramp = min(tuning.ramp, duration / 4)
        // close from shortly before the moment until shortly after it
        let inEnd = min(max(momentAt - 0.5, ramp), duration - 2 * ramp)
        let outStart = max(inEnd, min(momentAt + 0.9, duration - ramp))
        return Move(crop: crop, zoomInStart: inEnd - ramp, zoomInEnd: inEnd, zoomOutStart: outStart, zoomOutEnd: outStart + ramp)
    }
}
