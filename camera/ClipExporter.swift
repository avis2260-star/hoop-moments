#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Foundation
import Moments

/// Cuts the planned clips out of the game recording (passthrough: no re-encode, fast, cuts snap to
/// the nearest keyframes — about 1 s with the recorder's settings).
public enum ClipExporter {
    /// Exports one after another; completion on the main queue with the clips that failed.
    public static func export(_ clips: [GameCurator.ClipRequest], from recording: URL, to directory: URL,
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
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                failures[clip.fileName] = "export session unavailable"
                return next()
            }
            session.outputURL = out
            session.outputFileType = .mov
            session.timeRange = CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 600),
                                            duration: CMTime(seconds: clip.duration, preferredTimescale: 600))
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
}
#endif
