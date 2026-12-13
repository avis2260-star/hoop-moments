#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation
import Moments
import Trigger

/// A video from the gallery, analysed like a live game: frames are read from the file as fast as the
/// phone can analyse them (never dropped), moments are kept and cut into clips exactly as after a game.
///
/// Marks made for the live camera (hoop, scoreboard, court) do not fit another video and are ignored.
public final class VideoImportSession {
    public enum Phase: Equatable {
        case analysing(Double)   // 0…1
        case finishing(String)
    }

    private let video: URL
    private let settings: MomentSettings
    private let storageRoot: URL?
    private let cancelLock = NSLock()
    private var cancelled = false

    /// - Parameter video: a file the app owns (it is moved into the game folder and deleted after the clips are cut).
    public init(video: URL, settings: MomentSettings, storageRoot: URL? = nil) {
        self.video = video
        var s = settings
        s.hoop = nil
        s.hoop2 = nil
        s.scoreboard = nil
        s.court = nil
        s.keepFullRecording = false  // the original stays in the gallery
        if s.gameTitle?.isEmpty ?? true { s.gameTitle = "סרטון מהגלריה" }
        self.settings = s
        self.storageRoot = storageRoot
    }

    public func cancel() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelled
    }

    /// Phase and completion on the main queue.
    public func run(phase: @escaping (Phase) -> Void, completion: @escaping (Result<GameResult, CaptureError>) -> Void) {
        let onPhase: (Phase) -> Void = { p in DispatchQueue.main.async { phase(p) } }
        let done: (Result<GameResult, CaptureError>) -> Void = { r in DispatchQueue.main.async { completion(r) } }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                try analyse(onPhase: onPhase, done: done)
            } catch let error as CaptureError {
                done(.failure(error))
            } catch {
                done(.failure(.sessionConfigurationFailed(String(describing: error))))
            }
        }
    }

    private func analyse(onPhase: @escaping (Phase) -> Void,
                         done: @escaping (Result<GameResult, CaptureError>) -> Void) throws {
        let storage = StorageService(root: try storageRoot ?? StorageService.defaultRoot())
        let session = try storage.beginSession(label: nil)
        let file = session.directory.appendingPathComponent("imported." + (video.pathExtension.isEmpty ? "mov" : video.pathExtension))
        do {
            try FileManager.default.moveItem(at: video, to: file)
        } catch {
            try FileManager.default.copyItem(at: video, to: file)
        }

        let asset = AVURLAsset(url: file)
        guard let track = asset.tracks(withMediaType: .video).first else {
            throw CaptureError.sessionConfigurationFailed("no video track")
        }
        let duration = CMTimeGetSeconds(asset.duration)
        var settings = self.settings
        if duration.isFinite, duration > 0 { settings.expectedMinutes = max(1, duration / 60) }

        // upright frames whatever way the phone was held
        let composition = AVMutableVideoComposition(propertiesOf: asset)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [track],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CaptureError.sessionConfigurationFailed("cannot read the video") }
        reader.add(output)

        // the same pipeline as a live game, minus the camera
        let game = AutoCaptureSession.Configuration.game(settings)
        let big = composition.renderSize.width * composition.renderSize.height > 1920 * 1080 * 1.5
        let ring = FrameRingBuffer<PixelBufferFrame>(maxDuration: game.bufferSeconds, maxCount: big ? 24 : 40)
        let encoder = StillEncoder()
        let capturer = BufferedFrameCapturer(buffer: ring, work: DispatchTaskQueue(label: "import.encode", qos: .userInitiated),
                                             encode: encoder.encode)
        let manager = CaptureManager(policy: game.policy, capturer: capturer, store: storage, callbackQueue: MainTaskQueue())
        let source = try PlayerMomentEngine(settings: settings, detector: VisionPersonDetector(),
                                            numberReader: settings.wantsJerseyNumbers ? VisionJerseyNumberReader() : nil)
        let extractor = FrameExtractor(settings: game.extractor, rois: [], analysisFPS: game.analysisFPS) { _ in }
        let copier = PixelBufferCopier()
        manager.start()

        guard reader.startReading() else {
            throw CaptureError.sessionConfigurationFailed(reader.error.map { String(describing: $0) } ?? "cannot read the video")
        }
        let analysisStep = 1 / game.analysisFPS
        let bufferStep = 1 / game.extractor.bufferFPS
        var lastAnalysed = -Double.infinity
        var lastBuffered = -Double.infinity
        var firstTime: TimeInterval?
        var lastTime: TimeInterval = 0
        var lastReported = -1.0
        var lastCandidate = -Double.infinity
        while let sample = output.copyNextSampleBuffer() {
            if isCancelled {
                reader.cancelReading()
                manager.stop()
                try? FileManager.default.removeItem(at: session.directory)
                throw CaptureError.sessionNotStarted
            }
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard t.isFinite else { continue }
            if firstTime == nil { firstTime = t }
            lastTime = t

            if t - lastBuffered >= bufferStep - 0.004, let copy = copier.copy(pb) {
                ring.append(PixelBufferFrame(pixelBuffer: copy, timestamp: t))
                lastBuffered = t
                capturer.framesDidAdvance()
            }
            if t - lastAnalysed >= analysisStep - 0.004 {
                lastAnalysed = t
                // a still is still being made: let it finish rather than miss the next moment (no hurry offline)
                var waited = 0
                while manager.capturesInFlight > 0, waited < 300, t >= lastCandidate + capturer.lookAfter + 0.15 {
                    Thread.sleep(forTimeInterval: 0.01)
                    waited += 1
                }
                if let frame = extractor.makeAnalysisFrame(pb, timestamp: t) {
                    if let candidate = manager.process(frame, with: source) { lastCandidate = candidate.timestamp }
                }
            }
            if duration > 0 {
                let p = min(1, max(0, (t - (firstTime ?? 0)) / duration))
                if p - lastReported >= 0.005 {
                    lastReported = p
                    onPhase(.analysing(p))
                }
            }
        }
        if reader.status == .failed {
            manager.stop()
            throw CaptureError.sessionConfigurationFailed(reader.error.map { String(describing: $0) } ?? "read failed")
        }
        // the last stills: resolve, then wait for them to be written
        capturer.cancelPending()
        var waited = 0
        while manager.capturesInFlight > 0, waited < 500 {
            Thread.sleep(forTimeInterval: 0.01)
            waited += 1
        }
        manager.stop()
        let saved = storage.savedMoments
        storage.endSession()

        onPhase(.finishing("בוחר את הרגעים הטובים…"))
        let transform = track.preferredTransform
        let recording = AutoCaptureSession.RecordingInfo(url: file, startTime: firstTime ?? 0,
                                                         duration: lastTime - (firstTime ?? 0),
                                                         zoomClips: transform.isIdentity)
        AutoCaptureSession.finalize(settings: settings, directory: session.directory, saved: saved,
                                    startedAt: session.startedAt, events: GameEvents(), scoreSamples: [],
                                    recorder: recording,
                                    progress: { text in onPhase(.finishing(text)) },
                                    completion: done)
    }
}
#endif
