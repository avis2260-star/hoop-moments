#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation
import Moments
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
    /// Telemetry: stage timings from the moment source, analysed / dropped frames. Set before `start`.
    public weak var timing: TimingSink? {
        didSet { (source as? TimingReporting)?.timing = timing }
    }
    /// Set in game mode (`init(game:)`).
    public internal(set) var momentSettings: MomentSettings?

    private let source: MomentSource
    /// The live picture for the browser remote, at most every 0.4 s (set before `start`). Video queue.
    public var frameTap: ((CVPixelBuffer) -> Void)?
    /// "Mark this moment" from a remote / Bluetooth button (game mode).
    public private(set) var manualMarks: ManualMarkSource?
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
                                       ringBuffer: ring) { [weak manager, weak self] frame in
            manager?.process(frame, with: source)
            self?.timing?.frameAnalysed()
        }
        extractor.onDropped = { [weak self] n in self?.timing?.frameDropped(n) }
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
        let tap = frameTap
        var lastTap = -1.0
        camera.onFrame = { [weak self, weak extractor] sampleBuffer in
            if let tap, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
                let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                if t - lastTap >= 0.4 || t < lastTap {
                    lastTap = t
                    tap(pb)
                }
            }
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

    /// Applies the load policy's decision (see `LoadController`). Safe from any thread.
    public func applyLoad(analysisFPS: Double, analysisMaxSide: Int, paused: Bool, detectorEveryNFrames: Int?) {
        extractor?.applyLoad(analysisFPS: analysisFPS, analysisMaxSide: analysisMaxSide, paused: paused)
        (source as? DetectorCadenceAdjustable)?.setDetectorEveryNFrames(detectorEveryNFrames)
    }

    /// Net / scoreboard events so far (game mode with a hoop or scoreboard marked).
    public var gameEvents: GameEvents? { (source as? GameEventMonitor)?.events }

    /// "Change ends" at half-time (two hoops marked). Thread-safe.
    public func requestSideSwap() { (source as? GameEventMonitor)?.requestSideSwap() }

    /// Free bytes for photos (after the reserve), or nil before the session started.
    public var usableStorageBytes: Int64? { storage.session == nil ? nil : storage.usableBytes() }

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

// MARK: - Game mode: settings chosen before the game, everything else automatic

extension AutoCaptureSession.Configuration {
    /// Camera/analysis/capture settings for unattended player-moment capture.
    public static func game(_ settings: MomentSettings) -> AutoCaptureSession.Configuration {
        var c = AutoCaptureSession.Configuration()
        c.extractor.color = .bgra          // shirt colour
        c.extractor.analysisMaxSide = 1280 // players are small in a wide shot
        c.analysisFPS = 10
        // candidates may be close together; the final selection enforces settings.minGapSeconds
        c.policy = CaptureManager.Policy(cooldown: min(1.0, settings.minGapSeconds), maxCaptures: settings.effectiveCandidateBudget)
        c.recordGame = settings.output.wantsClips || settings.keepFullRecording
        c.camera.zoom = settings.lens.zoom
        c.strategy = .bufferedFrame
        c.extractor.roiMargin = 0  // hoop / scoreboard crops must match their marks exactly
        return c
    }
}

public struct GameResult {
    public let directory: URL
    /// Kept photos (empty when only clips were wanted).
    public let photos: [SavedMoment]
    /// Clip file names in `directory`.
    public let clips: [String]
    /// Files that could not be deleted or clips that could not be cut.
    public let problems: [String]
    /// Every kept moment (also when only clips are wanted) — for per-player albums.
    public var kept: [SavedMoment] = []
    /// Baskets seen during the game (net / scoreboard), with the moment linked to each of ours.
    public var baskets: [BasketLinker.Basket] = []
    /// The whole game ("game.mov" in `directory`) when it was kept.
    public var fullGame: String? = nil

    public init(directory: URL, photos: [SavedMoment], clips: [String], problems: [String],
                kept: [SavedMoment] = [], baskets: [BasketLinker.Basket] = [], fullGame: String? = nil) {
        self.directory = directory
        self.fullGame = fullGame
        self.photos = photos
        self.clips = clips
        self.problems = problems
        self.kept = kept
        self.baskets = baskets
    }
}

extension AutoCaptureSession {
    /// Session for a game: Vision people + pose, shirt colour, jersey number (player mode).
    public convenience init(game settings: MomentSettings, orientation: CaptureOrientation = .landscapeRight,
                            storageRoot: URL? = nil) throws {
        let engine = try PlayerMomentEngine(settings: settings, detector: VisionPersonDetector(),
                                            numberReader: settings.wantsJerseyNumbers ? VisionJerseyNumberReader() : nil)
        var config = Configuration.game(settings)
        config.camera.orientation = orientation
        config.sessionLabel = nil
        // marks from a remote; hoop / scoreboard marked: watch for baskets alongside the moment engine
        let manual = ManualMarkSource(inner: engine)
        let rois = settings.eventROIs()
        let source: MomentSource = rois.isEmpty ? manual
            : GameEventMonitor(inner: manual, settings: settings, scoreReader: settings.scoreboard == nil ? nil : VisionScoreReader())
        try self.init(configuration: config, source: source, rois: rois, storageRoot: storageRoot)
        self.momentSettings = settings
        self.manualMarks = manual
    }

    /// End of the game: stop, keep the best moments per the settings, cut their clips, delete the rest.
    /// Completion on the main queue.
    public func finishGame(progress: ((String) -> Void)? = nil, completion: @escaping (Result<GameResult, CaptureError>) -> Void) {
        guard let settings = momentSettings, let directory = storage.session?.directory else {
            completion(.failure(.sessionNotStarted))
            return
        }
        let saved = storage.savedMoments
        let startedAt = storage.session?.startedAt ?? Date()
        let events = (source as? GameEventMonitor)?.events ?? GameEvents()
        let scoreSamples = (source as? GameEventMonitor)?.scoreSamples ?? []
        // choosing, deleting thousands of files and cutting clips: off the main thread, result on main
        let completion: (Result<GameResult, CaptureError>) -> Void = { r in DispatchQueue.main.async { completion(r) } }
        stop { [weak self] in
            guard let self else { return }
            let recording = self.recorder.map { RecordingInfo(url: $0.url, startTime: $0.startTime, duration: $0.duration) }
            DispatchQueue.global(qos: .userInitiated).async {
                AutoCaptureSession.finalize(settings: settings, directory: directory, saved: saved, startedAt: startedAt,
                                            events: events, scoreSamples: scoreSamples, recorder: recording,
                                            progress: progress, completion: completion)
            }
        }
    }

    /// The video the moments are cut from: the game recording, or an imported video.
    struct RecordingInfo {
        let url: URL
        let startTime: TimeInterval?
        let duration: TimeInterval?
        /// False for a rotated imported video: its clips are cut without the zoom moves.
        var zoomClips = true
    }

    /// After the frames: keep the best moments, close-ups, baskets, clips. Runs on the calling (background) thread.
    static func finalize(settings: MomentSettings, directory: URL, saved: [SavedMoment], startedAt: Date,
                         events: GameEvents, scoreSamples: [GameEventMonitor.ScoreSample], recorder: RecordingInfo?,
                         progress: ((String) -> Void)?, completion: @escaping (Result<GameResult, CaptureError>) -> Void) {
            // scoreboard crops (only the board) for tuning the reader afterwards
            if !scoreSamples.isEmpty {
                let folder = directory.appendingPathComponent("scoreboard", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let start = scoreSamples.map(\.time).min() ?? 0
                for sample in scoreSamples {
                    try? sample.image.pnm.write(to: folder.appendingPathComponent(sample.fileName(gameStart: start)))
                }
            }
            let (moments, baskets) = BasketLinker.annotate(
                saved,
                baskets: BasketLinker.baskets(from: events, twoHoops: settings.hoop != nil && settings.hoop2 != nil,
                                              halfTime: recorder.flatMap { r in r.startTime.flatMap { s in r.duration.map { s + $0 / 2 } } }),
                hoop: settings.hoop, secondHoop: settings.hoop2)
            if !events.nets.isEmpty || !events.scores.isEmpty {
                struct Report: Codable { let events: GameEvents; let baskets: [BasketLinker.Basket] }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? encoder.encode(Report(events: events, baskets: baskets)).write(to: directory.appendingPathComponent("events.json"))
            }
            let plan = GameCurator.plan(moments, settings: settings, recordingStart: recorder?.startTime,
                                        recordingDuration: recorder?.duration)
            progress?("keeping \(plan.kept.count) of \(moments.count) moments")
            var problems: [String]
            do {
                problems = try GameCurator.apply(plan, settings: settings, in: directory, fileSystem: DiskFileSystem())
            } catch let error as CaptureError {
                return completion(.failure(error))
            } catch {
                return completion(.failure(.storageWriteFailed(String(describing: error))))
            }
            let photos = settings.output.wantsPhotos ? plan.kept : []
            // close-ups made after the game: photos cropped around the player
            if settings.smartZoom && !photos.isEmpty {
                progress?("close-ups")
                PhotoCloseUp.apply(to: photos, in: directory)
            }
            // for "previous games": title, date, roster, baskets
            let summary = GameSummary(title: settings.gameTitle, date: startedAt, roster: settings.roster, baskets: baskets)
            try? summary.jsonData().write(to: directory.appendingPathComponent(GameSummary.fileName))
            let keptGame: String? = {
                guard settings.keepFullRecording, let url = recorder?.url,
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
                return url.lastPathComponent
            }()
            guard !plan.clips.isEmpty, let recording = recorder?.url else {
                if keptGame == nil, let url = recorder?.url { try? FileManager.default.removeItem(at: url) }
                return completion(.success(GameResult(directory: directory, photos: photos, clips: [], problems: problems,
                                                      kept: plan.kept, baskets: baskets, fullGame: keptGame)))
            }
            // clips that push in on the moment and pull back out
            var moves: [String: SmartFraming.Move] = [:]
            if settings.smartZoom, recorder?.zoomClips ?? true, let start = recorder?.startTime {
                let byIndex = Dictionary(plan.kept.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
                for c in plan.clips {
                    guard let m = byIndex[c.momentIndex] else { continue }
                    let aspect = m.width > 0 && m.height > 0 ? Double(m.width) / Double(m.height) : 16.0 / 9.0
                    moves[c.fileName] = SmartFraming.clipMove(m.region, frameAspect: aspect,
                                                              momentAt: (m.mediaTime - start) - c.start, duration: c.duration)
                }
            }
            ClipExporter.export(plan.clips, from: recording, to: directory, moves: moves, progress: { done, total in
                progress?("clip \(done)/\(total)")
            }) { failures in
                problems += failures.map { "\($0.key): \($0.value)" }
                if !settings.keepFullRecording && failures.count < plan.clips.count {
                    try? FileManager.default.removeItem(at: recording)
                }
                let clips = plan.clips.map(\.fileName).filter { failures[$0] == nil }
                completion(.success(GameResult(directory: directory, photos: photos, clips: clips, problems: problems,
                                               kept: plan.kept, baskets: baskets, fullGame: keptGame)))
            }
    }
}

/// Delivers capture events on the main queue (for UI).
public final class MainTaskQueue: TaskQueue {
    public init() {}
    public func async(_ work: @escaping () -> Void) { DispatchQueue.main.async(execute: work) }
}
#endif
