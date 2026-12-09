#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Moments
import QuartzCore
import UIKit

/// Builds a player's highlight video from a `HighlightPlan`: the segments back to back (video + sound),
/// the player's name and number over the opening seconds, exported as 1080p MP4.
public enum HighlightComposer {
    public enum Failure: Error, CustomStringConvertible {
        case noVideo
        case exportFailed(String)
        public var description: String {
            switch self {
            case .noVideo: return "no usable clips"
            case let .exportFailed(m): return m
            }
        }
    }

    /// Completion on the main queue. An existing file at `output` is replaced.
    public static func compose(_ plan: HighlightPlan, clipsIn directory: URL, output: URL,
                               completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (composition, videoComposition) = try build(plan, directory: directory)
                try? FileManager.default.removeItem(at: output)
                guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1920x1080) else {
                    throw Failure.exportFailed("export session")
                }
                export.outputURL = output
                export.outputFileType = .mp4
                export.videoComposition = videoComposition
                export.shouldOptimizeForNetworkUse = true
                export.exportAsynchronously {
                    DispatchQueue.main.async {
                        if export.status == .completed { completion(.success(output)) }
                        else { completion(.failure(Failure.exportFailed(export.error?.localizedDescription ?? "export \(export.status.rawValue)"))) }
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    static func build(_ plan: HighlightPlan, directory: URL) throws -> (AVMutableComposition, AVMutableVideoComposition) {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.noVideo
        }
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        var transform: CGAffineTransform?
        var naturalSize = CGSize(width: 1920, height: 1080)
        for seg in plan.segments {
            let asset = AVURLAsset(url: directory.appendingPathComponent(seg.clip))
            guard let src = asset.tracks(withMediaType: .video).first else { continue }
            let start = CMTime(seconds: seg.start, preferredTimescale: 600)
            let available = CMTimeSubtract(asset.duration, start)
            guard available > .zero else { continue }
            let duration = CMTimeMinimum(CMTime(seconds: seg.duration, preferredTimescale: 600), available)
            let range = CMTimeRange(start: start, duration: duration)
            try videoTrack.insertTimeRange(range, of: src, at: cursor)
            if let audio = asset.tracks(withMediaType: .audio).first {
                try? audioTrack?.insertTimeRange(range, of: audio, at: cursor)
            }
            if transform == nil {
                transform = src.preferredTransform
                naturalSize = src.naturalSize
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        guard cursor > .zero else { throw Failure.noVideo }
        videoTrack.preferredTransform = transform ?? .identity

        let video = AVMutableVideoComposition(propertiesOf: composition)
        let rendered = naturalSize.applying(transform ?? .identity)
        let size = CGSize(width: abs(rendered.width), height: abs(rendered.height))
        video.renderSize = size
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.animationTool = titleOverlay(plan, size: size)
        return (composition, video)
    }

    /// Name + number + game over a dark band at the bottom, fading out after `titleSeconds`.
    static func titleOverlay(_ plan: HighlightPlan, size: CGSize) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        let videoLayer = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        let band = CALayer()
        let bandHeight = size.height * 0.22
        band.frame = CGRect(x: 0, y: size.height * 0.08, width: size.width, height: bandHeight)  // origin bottom-left here
        band.backgroundColor = UIColor.black.withAlphaComponent(0.55).cgColor

        func text(_ s: String, height: CGFloat, y: CGFloat, weight: UIFont.Weight) -> CATextLayer {
            let t = CATextLayer()
            t.string = NSAttributedString(string: s, attributes: [
                .font: UIFont.systemFont(ofSize: height, weight: weight),
                .foregroundColor: UIColor.white,
            ])
            t.alignmentMode = .center
            t.contentsScale = 2
            t.frame = CGRect(x: 0, y: y, width: size.width, height: height * 1.3)
            return t
        }
        band.addSublayer(text(plan.title, height: bandHeight * 0.38, y: bandHeight * 0.42, weight: .heavy))
        band.addSublayer(text(plan.subtitle, height: bandHeight * 0.2, y: bandHeight * 0.1, weight: .semibold))

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = AVCoreAnimationBeginTimeAtZero + plan.titleSeconds
        fade.duration = 0.6
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        band.add(fade, forKey: "fade")
        parent.addSublayer(band)
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }
}
#endif
