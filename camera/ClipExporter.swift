#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation
import ImageIO
import Moments

/// Cuts the planned clips out of the game recording. Plain clips: passthrough (no re-encode, fast, cuts
/// snap to keyframes). Clips with a smart-zoom move: re-encoded at 1080p with the camera pushing in on
/// the moment and pulling back out.
public enum ClipExporter {
    /// Exports one after another; completion on the main queue with the clips that failed.
    public static func export(_ clips: [GameCurator.ClipRequest], from recording: URL, to directory: URL,
                              moves: [String: SmartFraming.Move] = [:],
                              progress: ((Int, Int) -> Void)? = nil, completion: @escaping ([String: String]) -> Void) {
        let asset = AVURLAsset(url: recording)
        var failures: [String: String] = [:]
        var remaining = clips[...]

        func next() {
            guard let clip = remaining.popFirst() else {
                DispatchQueue.main.async { completion(failures) }
                return
            }
            let out = directory.appendingPathComponent(clip.fileName)
            try? FileManager.default.removeItem(at: out)
            let range = CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 600),
                                    duration: CMTime(seconds: clip.duration, preferredTimescale: 600))
            let session: AVAssetExportSession?
            if let move = moves[clip.fileName], let zoomed = try? zoomedExport(asset, range: range, move: move) {
                session = zoomed
            } else {
                session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
                session?.timeRange = range
            }
            guard let session else {
                failures[clip.fileName] = "export session unavailable"
                return next()
            }
            session.outputURL = out
            session.outputFileType = .mov
            session.exportAsynchronously {
                if session.status != .completed {
                    failures[clip.fileName] = session.error?.localizedDescription ?? "export failed"
                }
                let done = clips.count - remaining.count
                DispatchQueue.main.async { progress?(done, clips.count) }
                next()
            }
        }
        next()
    }

    /// The clip in its own composition (times from 0) with a transform ramp: wide → close → wide.
    static func zoomedExport(_ asset: AVAsset, range: CMTimeRange, move: SmartFraming.Move) throws -> AVAssetExportSession? {
        guard let src = asset.tracks(withMediaType: .video).first else { return nil }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try video.insertTimeRange(range, of: src, at: .zero)
        if let audio = asset.tracks(withMediaType: .audio).first,
           let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? a.insertTimeRange(range, of: audio, at: .zero)
        }
        let natural = src.naturalSize.applying(src.preferredTransform)
        let W = abs(natural.width), H = abs(natural.height)
        guard W > 0, H > 0 else { return nil }
        let render = CGSize(width: 1920, height: (1920 * H / W).rounded())
        let k = render.width / W  // 4K → 1080p
        let base = src.preferredTransform
        let wide = base.concatenating(CGAffineTransform(scaleX: k, y: k))
        let s = 1 / CGFloat(move.crop.width)
        let close = base.concatenating(CGAffineTransform(a: s * k, b: 0, c: 0, d: s * k,
                                                         tx: -CGFloat(move.crop.x) * W * s * k, ty: -CGFloat(move.crop.y) * H * s * k))
        func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(wide, at: .zero)
        layer.setTransformRamp(fromStart: wide, toEnd: close,
                               timeRange: CMTimeRange(start: t(move.zoomInStart), end: t(move.zoomInEnd)))
        layer.setTransformRamp(fromStart: close, toEnd: wide,
                               timeRange: CMTimeRange(start: t(move.zoomOutStart), end: t(move.zoomOutEnd)))
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        instruction.layerInstructions = [layer]
        let vc = AVMutableVideoComposition()
        vc.renderSize = render
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.instructions = [instruction]
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1920x1080) else { return nil }
        session.videoComposition = vc
        return session
    }
}

/// Close-up photos: the kept still is replaced by a crop around the player (the full picture is kept
/// next to it as "<name>_full.<ext>").
public enum PhotoCloseUp {
    @discardableResult
    public static func apply(to moments: [SavedMoment], in directory: URL) -> Int {
        var done = 0
        for m in moments {
            let url = directory.appendingPathComponent(m.fileName)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let crop = SmartFraming.photoCrop(m.region, frameAspect: Double(image.width) / Double(image.height)) else { continue }
            let rect = CGRect(x: crop.x * Double(image.width), y: crop.y * Double(image.height),
                              width: crop.width * Double(image.width), height: crop.height * Double(image.height)).integral
            guard let cropped = image.cropping(to: rect), let type = CGImageSourceGetType(source) else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            let fullURL = directory.appendingPathComponent("\(stem)_full.\(url.pathExtension)")
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".closeup_" + url.lastPathComponent)
            guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            var out = props
            out[kCGImageDestinationLossyCompressionQuality] = 0.92
            out[kCGImagePropertyPixelWidth] = nil
            out[kCGImagePropertyPixelHeight] = nil
            CGImageDestinationAddImage(dest, cropped, out as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { try? FileManager.default.removeItem(at: tmp); continue }
            do {
                try? FileManager.default.removeItem(at: fullURL)
                try FileManager.default.moveItem(at: url, to: fullURL)
                try FileManager.default.moveItem(at: tmp, to: url)
                done += 1
            } catch {
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        return done
    }
}
#endif
