#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation
import Trigger

/// One object for the app (stage 3) to drive: camera → frame extractor → moment source →
/// capture manager → storage, plus optional full-game recording and heat handling.
///
///     let session = try AutoCaptureSession(configuration: .init(), source: TriggerMomentSource(engine: engine), rois: engine.config.rois)
///     session.onEvent = { event in ... }       // main queue
///     session.start { result in ... }
///
/// The app layer must also keep the screen on (`UIApplication.shared.isIdleTimerDisabled = true`) —
/// UIKit is deliberately not used here.
public final class AutoCaptureSession {
    public enum StillStrategy: Equatable {
        /// Sharpest full-resolution video frame around the moment, from the ring buffer (default:
        /// catches the peak even though analysis is late).
        case bufferedFrame
        /// `AVCapturePhotoOutput` still after the trigger (more pixels, later).
        case photo
    }

    public struct Configuration {
        public var camera = CameraSettings()
        public var extractor = FrameExtractor.Settings()
        public var policy = CaptureManager.Policy()
        public var storage = StorageService.Settings()
        public var strategy: StillStrategy = .bufferedFrame
        public var analysisFPS: Double = 10
        public var bufferSeconds: TimeInterval = 2.5
        public var recordGame = false
        public var sessionLabel: String?
        public init() {}
    }

    public enum Event {
        case camera(CameraEvent)
        case capture(CaptureEvent)
        case recording(GameRecorder.State)
    }

    public let configuration: Configuration
    public let camera: CameraController
    public let storage: StorageService
    public private(set) var manager: CaptureManager!
    public private(set) var extractor: FrameExtractor!
    public private(set) var recorder: GameRecorder?
    public var onEvent: ((Event) -> Void)?

    private let source: MomentSource
    private let rois: [ROI]
    private let ring: FrameRingBuffer<PixelBufferFrame>?
    private var bufferedCapturer: BufferedFrameCapturer<PixelBufferFrame>?

    public init(configuration: Configuration, source: MomentSource, rois: [ROI], storageRoot: URL? = nil) throws {
        var config = configuration
        config.camera.enablePhotoOutput = configuration.strategy == .photo
        config.camera.deliverEveryFrame = configuration.recordGame
        self.configuration = config
        self.source = source
        self.rois = rois
        camera = CameraController(settings: config.camera)
        storage = StorageService(root: try storageRoot ?? StorageService.defaultRoot(), settings: config.storage)
        // ~12 MB per 4K frame: 2.5 s × 15 fps ≈ 450 MB worst case; cap the count to stay well under memory limits
        ring = config.strategy == .bufferedFrame
            ? FrameRingBuffer(maxDuration: config.bufferSeconds, maxCount: config.camera.resolution == .uhd4K ? 24 : 40)
            : nil
    }

    /// Permission → camera → storage session → capture. Completion on the main queue.
    public func start(_ completion: @escaping (Result<Void, CaptureError>) -> Void) {
        camera.onEvent = { [weak self] event in self?.handleCamera(event) }
        camera.start { [weak self] result in
            guard let self else { return }
            do {
                try result.get()
                try self.storage.beginSession(label: self.configuration.sessionLabel)
                try self.buildPipeline()
                self.manager.start()
                completion(.success(()))
            } catch let error as CaptureError {
                self.camera.stop()
                completion(.failure(error))
            } catch {
                self.camera.stop()
                completion(.failure(.sessionConfigurationFailed(String(describing: error))))
            }
        }
    }

    public func stop(_ completion: (() -> Void)? = nil) {
        manager?.stop()
        camera.onFrame = nil
        let finishRecording = { [weak self] in
            guard let self, let recorder = self.recorder else {
                completion?()
                return
            }
            recorder.finish { state in
                DispatchQueue.main.async {
                    self.onEvent?(.recording(state))
                    completion?()
                }
            }
        }
        camera.stop {
            self.storage.endSession()
            finishRecording()
        }
    }

    // MARK: - Wiring

    private func buildPipeline() throws {
        let capturer: StillCapturer
        switch configuration.strategy {
        case .photo:
            guard let output = camera.photoOutput else { throw CaptureError.sessionConfigurationFailed("photo output missing") }
            capturer = PhotoStillCapturer(output: output, sessionQueue: camera.sessionQueue)
        case .bufferedFrame:
            guard let ring else { throw CaptureError.sessionConfigurationFailed("frame buffer missing") }
            let encoder = StillEncoder()
            let buffered = BufferedFrameCapturer(buffer: ring, work: DispatchTaskQueue(label: "capture.encode", qos: .userInitiated),
                                                 encode: encoder.encode)
            bufferedCapturer = buffered
            capturer = buffered
        }

        let manager = CaptureManager(policy: configuration.policy, capturer: capturer, store: storage,
                                     callbackQueue: MainTaskQueue())
        manager.onEvent = { [weak self] event in self?.onEvent?(.capture(event)) }
        self.manager = manager

        let source = self.source
        let extractor = FrameExtractor(settings: configuration.extractor, rois: rois, analysisFPS: configuration.analysisFPS,
                                       ringBuffer: ring) { [weak manager] frame in
            manager?.process(frame, with: source)
        }
        extractor.onBuffered = { [weak self] in self?.bufferedCapturer?.framesDidAdvance() }
        extractor.setThermal(CameraController.thermalLevel(ProcessInfo.processInfo.thermalState))
        self.extractor = extractor

        if configuration.recordGame, let dir = storage.session?.directory {
            let recorder = GameRecorder(url: dir.appendingPathComponent("game.mov"), videoQueue: camera.videoQueue)
            try recorder.start(videoSettings: camera.videoOutput.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov))
            self.recorder = recorder
            onEvent?(.recording(recorder.state))
        }

        let recorder = self.recorder
        let storage = self.storage
        var framesSinceCheck = 0
        camera.onFrame = { [weak self, weak extractor] sampleBuffer in
            if let recorder, recorder.state == .recording {
                recorder.append(sampleBuffer)
                framesSinceCheck += 1
                if framesSinceCheck >= 300 {  // ~10 s: stop recording before the reserve is used up
                    framesSinceCheck = 0
                    if storage.usableBytes() <= 0 {
                        recorder.finish { state in DispatchQueue.main.async { self?.onEvent?(.recording(state)) } }
                    }
                }
            }
            extractor?.handle(sampleBuffer)
        }
    }

    private func handleCamera(_ event: CameraEvent) {
        switch event {
        case let .thermal(level):
            extractor?.setThermal(level)
        case .interrupted:
            ring?.removeAll()  // frames from before the gap are stale for "best frame"
        default:
            break
        }
        onEvent?(.camera(event))
    }
}

/// Delivers capture events on the main queue (for UI).
public final class MainTaskQueue: TaskQueue {
    public init() {}
    public func async(_ work: @escaping () -> Void) { DispatchQueue.main.async(execute: work) }
}
#endif
