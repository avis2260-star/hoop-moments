#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation

/// Optional continuous recording of the whole game (HEVC), fed from the same video frames the
/// analysis sees — clips (and extra stills) are cut from it afterwards. ~3–5 GB per hour in 4K.
///
/// Written with movie fragments every 10 s: if the app is killed mid-game the file is still
/// playable up to the last fragment.
public final class GameRecorder {
    public enum State: Equatable { case idle, recording, finishing, finished(URL), failed(String) }

    public private(set) var state: State = .idle
    public let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var started = false
    private let queue: DispatchQueue  // = the camera's video queue (appends happen there)
    public private(set) var droppedFrames = 0
    /// Media time of the first recorded frame and of the latest one (map moments to clip times).
    public private(set) var startTime: TimeInterval?
    public private(set) var lastTime: TimeInterval?
    public var duration: TimeInterval? { startTime.flatMap { s in lastTime.map { $0 - s } } }

    public init(url: URL, videoQueue: DispatchQueue) {
        self.url = url
        self.queue = videoQueue
    }

    /// `settings`: e.g. `videoOutput.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)`.
    public func start(videoSettings: [String: Any]?) throws {
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) } catch {
            throw CaptureError.storageWriteFailed("recorder: \(error.localizedDescription)")
        }
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CaptureError.storageWriteFailed("recorder: cannot add video input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw CaptureError.storageWriteFailed("recorder: \(writer.error?.localizedDescription ?? "cannot start")")
        }
        queue.sync {
            self.writer = writer
            self.input = input
            self.started = false
            self.state = .recording
        }
    }

    /// Call on the video queue for every frame.
    public func append(_ sampleBuffer: CMSampleBuffer) {
        guard state == .recording, let writer, let input else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if !started {
            writer.startSession(atSourceTime: pts)
            started = true
            startTime = CMTimeGetSeconds(pts)
        }
        lastTime = CMTimeGetSeconds(pts)
        if writer.status == .failed {
            state = .failed(writer.error?.localizedDescription ?? "writer failed")
            return
        }
        if input.isReadyForMoreMediaData {
            if !input.append(sampleBuffer) { droppedFrames += 1 }
        } else {
            droppedFrames += 1
        }
    }

    public func finish(_ completion: @escaping (State) -> Void) {
        queue.async {
            guard self.state == .recording, let writer = self.writer, let input = self.input else {
                completion(self.state)
                return
            }
            self.state = .finishing
            input.markAsFinished()
            writer.finishWriting {
                self.queue.async {
                    self.state = writer.status == .completed ? .finished(self.url) : .failed(writer.error?.localizedDescription ?? "finish failed")
                    completion(self.state)
                }
            }
        }
    }
}
#endif
