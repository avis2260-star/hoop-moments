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
                let (composition, videoComposition, audioMix) = try build(plan, directory: directory)
                try? FileManager.default.removeItem(at: output)
                guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1920x1080) else {
                    throw Failure.exportFailed("export session")
                }
                export.outputURL = output
                export.outputFileType = .mp4
                export.videoComposition = videoComposition
                export.audioMix = audioMix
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

    static func build(_ plan: HighlightPlan, directory: URL) throws -> (AVMutableComposition, AVMutableVideoComposition, AVMutableAudioMix?) {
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
            var played = duration
            // a made basket: the shot at half speed (video and sound)
            if let slow = seg.slowMotion, slow.lowerBound < duration.seconds {
                let upper = min(slow.upperBound, duration.seconds)
                let slowRange = CMTimeRange(start: CMTimeAdd(cursor, CMTime(seconds: slow.lowerBound, preferredTimescale: 600)),
                                            duration: CMTime(seconds: upper - slow.lowerBound, preferredTimescale: 600))
                let stretched = CMTimeMultiplyByFloat64(slowRange.duration, multiplier: HighlightPlan.slowFactor)
                composition.scaleTimeRange(slowRange, toDuration: stretched)
                played = CMTimeAdd(played, CMTimeSubtract(stretched, slowRange.duration))
            }
            cursor = CMTimeAdd(cursor, played)
        }
        guard cursor > .zero else { throw Failure.noVideo }
        videoTrack.preferredTransform = transform ?? .identity

        // music under the game sound (made by the app), fading out at the end
        var audioMix: AVMutableAudioMix?
        if plan.music != .none {
            let wav = FileManager.default.temporaryDirectory.appendingPathComponent("highlight_music_\(plan.music.rawValue).wav")
            try MusicSynth.wav(MusicSynth.render(plan.music, seconds: cursor.seconds)).write(to: wav)
            let music = AVURLAsset(url: wav)
            if let src = music.tracks(withMediaType: .audio).first,
               let musicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try musicTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(cursor, music.duration)), of: src, at: .zero)
                let mix = AVMutableAudioMix()
                let musicParams = AVMutableAudioMixInputParameters(track: musicTrack)
                musicParams.setVolume(0.8, at: .zero)
                var inputs = [musicParams]
                if let audioTrack {
                    let gameParams = AVMutableAudioMixInputParameters(track: audioTrack)
                    gameParams.setVolume(0.35, at: .zero)  // the crowd and the ball under the music
                    inputs.append(gameParams)
                }
                mix.inputParameters = inputs
                audioMix = mix
            }
        }

        let video = AVMutableVideoComposition(propertiesOf: composition)
        let rendered = naturalSize.applying(transform ?? .identity)
        let size = CGSize(width: abs(rendered.width), height: abs(rendered.height))
        video.renderSize = size
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.animationTool = titleOverlay(plan, size: size, total: cursor.seconds)
        return (composition, video, audioMix)
    }

    /// Name + number + game over a dark band at the bottom, fading out after `titleSeconds`.
    static func titleOverlay(_ plan: HighlightPlan, size: CGSize, total: Double) -> AVVideoCompositionCoreAnimationTool {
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

        // closing card: name and what they did, over the last seconds
        if let end = plan.endCard, total > plan.endCardSeconds + plan.titleSeconds + 1 {
            let card = CALayer()
            card.frame = parent.frame
            card.backgroundColor = UIColor.black.withAlphaComponent(0.6).cgColor
            card.opacity = 0
            card.addSublayer(text(plan.title, height: size.height * 0.1, y: size.height * 0.5, weight: .heavy))
            card.addSublayer(text(end, height: size.height * 0.065, y: size.height * 0.36, weight: .bold))
            card.addSublayer(text(plan.subtitle, height: size.height * 0.04, y: size.height * 0.27, weight: .medium))
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            show.toValue = 1
            show.beginTime = AVCoreAnimationBeginTimeAtZero + total - plan.endCardSeconds
            show.duration = 0.5
            show.fillMode = .forwards
            show.isRemovedOnCompletion = false
            card.add(show, forKey: "show")
            parent.addSublayer(card)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }
}
#endif
