#if canImport(SwiftUI) && os(iOS)
import AppState
import AVFoundation
import Camera
import Capture
import Combine
import Moments
import SwiftUI
import Trigger
import TriggerApple
import UIKit

/// Battery / heat / Low Power Mode from UIKit, behind the `DeviceStatusProvider` protocol (state stays UIKit-free).
public final class UIDeviceStatusProvider: DeviceStatusProvider {
    public init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    public func current() -> DeviceStatus {
        let device = UIDevice.current
        let level = device.batteryLevel  // -1 when unknown
        return DeviceStatus(thermal: CameraController.thermalLevel(ProcessInfo.processInfo.thermalState),
                            batteryLevel: level < 0 ? nil : Double(level),
                            charging: device.batteryState == .charging || device.batteryState == .full,
                            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

/// What the app captures: players by shirt (the game mode) or the stage-1 hoop trigger.
public enum CaptureMode: String, CaseIterable, Identifiable {
    case players, hoop
    public var id: String { rawValue }
    public var label: String { self == .players ? "רגעי שחקנים (מומלץ)" : "טריגר סל (שלב 1)" }
}

/// The whole app's state for the screens: settings, setup preview, the running game, results.
/// Views only read published values and call methods. Main thread only: every camera/session callback
/// already arrives on the main queue (background work hops back with DispatchQueue.main).
public final class GameViewModel: ObservableObject {
    // settings
    @Published public var settings: MomentSettings {
        didSet { boardBox.value = settings.scoreboard }
    }
    @Published public var advanced: AdvancedTriggerSettings
    @Published public var mode: CaptureMode = .players
    @Published public var settingsError: String?

    // flow
    @Published public private(set) var flow = GameFlow()
    @Published public private(set) var banner: AppError?

    // setup preview
    /// The one camera picture for setup and game (RootView shows it behind both screens).
    public let previewView = CameraPreview.PreviewView()
    /// Fill the screen (default) or show the whole picture (court marking).
    @Published public var previewFill = true
    @Published public private(set) var advice: FramingAdvisor.Advice = .noPlayers
    /// People seen in the preview, normalized boxes (for the overlay and tap-to-pick).
    @Published public private(set) var previewPeople: [CGRect] = []
    @Published public var markingCourt = false
    /// Live scoreboard reading during setup (to check the boxes are right).
    @Published public private(set) var scoreReading: (ours: Int?, theirs: Int?)?

    // running game
    @Published public private(set) var telemetry = SessionTelemetry.Snapshot()
    /// When the camera really started recording the game (the game clock counts from here).
    @Published public private(set) var gameStartedAt: Date?
    /// Date of the finished game (for album names).
    public private(set) var gameDate: Date?
    @Published public private(set) var load: LoadController.Decision?
    @Published public private(set) var recording: GameRecorder.State = .idle
    @Published public private(set) var triggerState: TriggerIndicator = .watching

    // results
    @Published public private(set) var result: GameResult?
    /// Title of the game shown in the results (the current game, or a past one).
    @Published public private(set) var resultTitle: String?
    /// Finished games on the phone, newest first.
    @Published public private(set) var pastGames: [ArchivedGame] = []
    @Published public private(set) var albums: [PlayerAlbum] = []
    @Published public private(set) var finishProgress = ""
    /// Player number -> finished highlight video.
    @Published public private(set) var highlights: [Int: URL] = [:]
    @Published public private(set) var highlightsInProgress: Set<Int> = []
    /// Players whose parents were sent their moments (this result).
    @Published public var sentToParents: Set<Int> = []
    private var highlightQueue: [PlayerAlbum] = []

    public enum TriggerIndicator: Equatable {
        case watching, captured, cooldown(remaining: Double), paused
        public var label: String {
            switch self {
            case .watching: return "מחפש רגעים"
            case .captured: return "צולם!"
            case let .cooldown(r): return String(format: "המתנה %.1f ש׳", r)
            case .paused: return "ניתוח מושהה"
            }
        }
    }

    public let store: SettingsStore
    private let deviceStatus: DeviceStatusProvider
    private let telemetrySink = SessionTelemetry()
    private let loadController = LoadController()
    private var session: AutoCaptureSession?
    private var previewCamera: CameraController?
    private let visionQueue = DispatchQueue(label: "setup.vision", qos: .userInitiated)
    private var advisor = FramingAdvisor()
    private var lastPreviewFrame: (ImageFrame, [PersonObservation])?
    private var ticker: AnyCancellable?
    private var lastInteraction = Date()
    private var lastSavedWall: Date?
    private var gameOrientation: CaptureOrientation = .landscapeRight
    /// Scoreboard marks for the video/vision queues (settings live on the main thread).
    private let boardBox = LockedBox<ScoreboardMark?>(nil)

    /// Dim the screen after this long without a touch during the game.
    public var dimAfter: TimeInterval = 60

    public init(store: SettingsStore, deviceStatus: DeviceStatusProvider = UIDeviceStatusProvider()) {
        self.store = store
        self.deviceStatus = deviceStatus
        settings = store.loadMomentSettings()
        advanced = (try? store.advancedSettings()) ?? AdvancedTriggerSettings(config: .default)
        loadController.ecoMode = advanced.ecoMode
        boardBox.value = settings.scoreboard
    }

    /// App wiring: settings in Application Support, defaults from the bundled config.
    public static func live() -> GameViewModel {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let defaults = Bundle.module.url(forResource: "trigger_defaults", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
            ?? Data("{}".utf8)
        return GameViewModel(store: SettingsStore(directory: dir.appendingPathComponent("Settings"), defaultsJSON: defaults))
    }

    // MARK: - Settings

    public func saveSettings() {
        do {
            try store.save(settings)
            try store.save(advanced)
            loadController.ecoMode = advanced.ecoMode
            settingsError = nil
        } catch {
            settingsError = "לא נשמר: \(error)"
        }
    }

    public func resetAdvanced() {
        try? store.resetAdvanced()
        advanced = (try? store.advancedSettings()) ?? advanced
        loadController.ecoMode = advanced.ecoMode
    }

    // MARK: - Setup preview (framing meter, tap a player to pick the shirt colour)

    public func startPreview() {
        guard previewCamera == nil, case .setup = flow.phase else { return }
        var cam = CameraSettings()
        cam.zoom = settings.lens.zoom
        cam.lockAfterSettling = false
        cam.orientation = AppOrientation.captureOrientation
        let camera = CameraController(settings: cam)
        var ex = FrameExtractor.Settings()
        ex.color = .bgra
        ex.analysisMaxSide = 960
        ex.bufferFPS = 0
        let extractor = FrameExtractor(settings: ex, rois: []) { _ in }
        previewCamera = camera
        // video queue: two analyses per second are plenty for advice; Vision on its own queue
        var last = -1.0
        var visionBusy = false
        let visionQueue = self.visionQueue
        let boardBox = self.boardBox
        let scoreReader = VisionScoreReader()
        camera.onFrame = { [weak self] buffer in
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            guard !visionBusy, t - last >= 0.5 || t < last, let pb = CMSampleBufferGetImageBuffer(buffer),
                  let frame = extractor.makeAnalysisFrame(pb, timestamp: t) else { return }
            last = t
            visionBusy = true
            let board = boardBox.value
            visionQueue.async {
                let people = (try? VisionPersonDetector().detect(in: frame.image)) ?? []
                let reading = board.map { b in
                    (ours: frame.image.cropped(normalized: b.ours).flatMap(scoreReader.readScore),
                     theirs: frame.image.cropped(normalized: b.theirs).flatMap(scoreReader.readScore))
                }
                camera.videoQueue.async { visionBusy = false }
                DispatchQueue.main.async {
                    self?.previewAnalysed(frame, people: people)
                    self?.scoreReading = reading
                }
            }
        }
        attachPreview(camera.session)  // before startRunning: attaching to a running session blocks
        camera.start { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: break
            case let .failure(e):
                self.previewCamera = nil
                self.attachPreview(nil)
                self.flow.send(.start)  // setup -> starting so the error returns to setup when dismissed
                self.flow.send(.error(e))
            }
        }
    }

    public func stopPreview(_ done: (() -> Void)? = nil) {
        guard let camera = previewCamera else { done?(); return }
        camera.onFrame = nil
        previewCamera = nil
        // detach the preview only after the session stopped: detaching a running session blocks the main thread
        camera.stop { [weak self] in
            if self?.previewCamera == nil { self?.attachPreview(nil) }
            done?()
        }
    }

    /// The phone was turned (setup screen): keep frames upright for detection.
    public func interfaceOrientationChanged(_ o: UIInterfaceOrientation) {
        guard o.isLandscape else { return }
        previewCamera?.setOrientation(o == .landscapeLeft ? .landscapeLeft : .landscapeRight)
    }

    /// Leaving the camera setup for the home screen.
    public func leaveCameraSetup() {
        advisor = FramingAdvisor()
        previewPeople = []
        stopPreview()
    }

    /// Lens changed in settings: restart the preview with the new zoom.
    public func lensChanged() {
        guard previewCamera != nil else { return }  // home screen: the camera starts at setup
        advisor = FramingAdvisor()
        stopPreview { [weak self] in self?.startPreview() }
    }

    private func previewAnalysed(_ frame: AnalysisFrame, people: [PersonObservation]) {
        guard previewCamera != nil else { return }
        advisor.add(people, imageWidth: frame.image.width, imageHeight: frame.image.height,
                    sourceHeight: frame.sourceHeight, court: settings.court)
        advice = advisor.advice(lens: settings.lens)
        lastPreviewFrame = (frame.image, people)
        let w = Double(frame.image.width), h = Double(frame.image.height)
        previewPeople = people.map { CGRect(x: $0.box.x / w, y: $0.box.y / h, width: $0.box.width / w, height: $0.box.height / h) }
    }

    /// Tap on a player in the preview (normalized point): their shirt colour becomes the team colour.
    @discardableResult
    public func pickShirt(at point: CGPoint) -> Bool {
        guard let last = lastPreviewFrame else { return false }
        let image = last.0, people = last.1
        let p = Point(x: point.x * Double(image.width), y: point.y * Double(image.height))
        guard let person = people.first(where: { $0.box.contains(x: p.x, y: p.y) }),
              let lab = JerseySampler.sample(image, person: person) else { return false }
        let hex = lab.hex
        switch settings.subject {
        case .team: settings.subject = .team(color: hex)
        case let .player(_, n): settings.subject = .player(color: hex, number: n)
        }
        return true
    }

    // MARK: - Game

    public func startGame() {
        guard flow.send(.start) else { return }
        saveSettings()
        AppOrientation.lockCurrentLandscapeSide()  // the tripod side, for the whole game
        gameOrientation = AppOrientation.captureOrientation
        gameStartedAt = nil
        gameDate = Date()
        telemetry = SessionTelemetry.Snapshot()
        // build the game session while the preview camera stops (in parallel), start it once the camera is free
        guard let session = makeSession() else { return }
        stopPreview { [weak self] in self?.launch(session) }
    }

    private func makeSession() -> AutoCaptureSession? {
        do {
            let session: AutoCaptureSession
            switch mode {
            case .players:
                session = try AutoCaptureSession(game: settings, orientation: gameOrientation)
            case .hoop:
                let config = try store.triggerConfig()
                let engine = try TriggerEngine.makeForDevice(config: config)
                var c = AutoCaptureSession.Configuration()
                c.policy = CaptureManager.Policy(cooldown: config.cooldownSeconds, maxCaptures: settings.photoCount)
                c.camera.zoom = settings.lens.zoom
                c.camera.orientation = gameOrientation
                session = try AutoCaptureSession(configuration: c, source: TriggerMomentSource(engine: engine), rois: config.rois)
            }
            return session
        } catch let e as CaptureError {
            stopPreview()
            flow.send(.error(e))
        } catch {
            stopPreview()
            flow.send(.error(.sessionConfigurationFailed(String(describing: error))))
        }
        return nil
    }

    private func launch(_ session: AutoCaptureSession) {
        telemetrySink.reset()
        loadController.reset()
        session.timing = telemetrySink
        session.onEvent = { [weak self] event in self?.handle(event) }
        self.session = session
        attachPreview(session.camera.session)  // the preview camera is stopped: attaching now is instant
        session.start { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.telemetrySink.restartClock()
                self.gameStartedAt = Date()
                self.flow.send(.started)
                self.lastInteraction = Date()
                UIApplication.shared.isIdleTimerDisabled = true  // the screen must not lock mid-game
                self.startTicker()
            case let .failure(e):
                self.session = nil
                self.attachPreview(nil)
                self.flow.send(.error(e))
            }
        }
    }

    /// Attach / detach the preview only while that camera is stopped (never on a running session).
    private func attachPreview(_ s: AVCaptureSession?) {
        if previewView.previewLayer.session !== s { previewView.previewLayer.session = s }
    }

    /// The game screen is up: the clock counts from what the user sees.
    public func gameScreenShown() {
        if case .running = flow.phase { gameStartedAt = Date() }
    }

    private func handle(_ event: AutoCaptureSession.Event) {
        switch event {
        case let .capture(e):
            telemetrySink.observe(e)
            switch e {
            case .saved:
                lastSavedWall = Date()
                triggerState = .captured
            case let .failed(err, _):
                banner = AppError(err)
            case let .storageFull(bytes):
                banner = AppError(.storageFull(availableBytes: bytes))
            default: break
            }
        case let .camera(e):
            switch e {
            case let .error(err):
                if AppError(err).stopsCapture { abortGame() }
                flow.send(.error(err))
                if !AppError(err).stopsCapture { banner = AppError(err) }
            case let .interrupted(reason):
                banner = AppError(.sessionInterrupted(reason))
            case .interruptionEnded:
                banner = nil
            default: break
            }
        case let .recording(state):
            recording = state
            if case let .failed(reason) = state {
                banner = AppError(title: "ההקלטה נעצרה", message: "הקליפים לא יהיו זמינים (\(reason)). התמונות ממשיכות.",
                                  recovery: .none, stopsCapture: false)
            }
        }
    }

    /// Every 2 s: device + storage into telemetry, one load decision, indicators, auto-dim.
    private func startTicker() {
        ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.tick() }
        tick()
    }

    private func tick() {
        guard let session else { return }
        telemetrySink.update(device: deviceStatus.current())
        telemetrySink.update(usableStorageBytes: session.usableStorageBytes)
        let snap = telemetrySink.snapshot()
        telemetry = snap
        let decision = loadController.evaluate(snap, now: ProcessInfo.processInfo.systemUptime)
        if decision != load {
            session.applyLoad(analysisFPS: decision.analysisFPS, analysisMaxSide: decision.analysisMaxSide,
                              paused: decision.analysisPaused,
                              detectorEveryNFrames: mode == .hoop ? decision.detectorEveryNFrames : nil)
            if decision.analysisPaused, decision.reasons.contains(.critical) { banner = .overheated }
            else if banner == .overheated { banner = nil }
            load = decision
        }
        let cooldown = session.configuration.policy.cooldown
        if decision.analysisPaused {
            triggerState = .paused
        } else if let saved = lastSavedWall, Date().timeIntervalSince(saved) < cooldown {
            triggerState = .cooldown(remaining: cooldown - Date().timeIntervalSince(saved))
        } else {
            triggerState = .watching
        }
        if case .running(false) = flow.phase, Date().timeIntervalSince(lastInteraction) > dimAfter {
            flow.send(.setDimmed(true))
        }
    }

    /// Any touch during the game: wake the screen.
    public func userInteracted() {
        lastInteraction = Date()
        if case .running(true) = flow.phase { flow.send(.setDimmed(false)) }
    }

    public func dismissBanner() { banner = nil }
    public func dismissError() { flow.send(.dismissError) }

    public func finishGame() {
        guard let session, flow.send(.finish) else { return }
        ticker = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if mode == .hoop {
            let saved = session.storage.savedMoments
            session.stop { [weak self] in
                self?.attachPreview(nil)
                self?.flow.send(.finished(photos: saved.count, clips: 0))
            }
            return
        }
        session.finishGame(progress: { [weak self] p in
            DispatchQueue.main.async {
                self?.finishProgress = p
                self?.flow.send(.finishProgress(p))
            }
        }) { [weak self] result in
            guard let self else { return }
            self.attachPreview(nil)  // the camera has stopped by now
            switch result {
            case let .success(r):
                self.result = r
                self.resultTitle = self.settings.gameTitle
                self.albums = PlayerAlbum.make(moments: r.kept, photosKept: !r.photos.isEmpty, clips: r.clips,
                                               roster: self.settings.roster)
                self.flow.send(.finished(photos: r.photos.count, clips: r.clips.count))
            case let .failure(e):
                self.flow.send(.error(e))
            }
            self.session = nil
        }
    }

    private func abortGame() {
        ticker = nil
        UIApplication.shared.isIdleTimerDisabled = false
        session?.stop { [weak self] in self?.attachPreview(nil) }
        session = nil
    }

    // MARK: - Highlights and parents

    /// Builds one player's highlight video (queued: one export at a time).
    public func makeHighlight(for album: PlayerAlbum) {
        guard result != nil, highlights[album.player.number] == nil,
              !highlightsInProgress.contains(album.player.number) else { return }
        highlightsInProgress.insert(album.player.number)
        highlightQueue.append(album)
        if highlightsInProgress.count == 1 { nextHighlight() }
    }

    public func makeAllHighlights() {
        albums.filter { !$0.clips.isEmpty }.forEach(makeHighlight)
    }

    private func nextHighlight() {
        guard let result, !highlightQueue.isEmpty else { return }
        let album = highlightQueue.removeFirst()
        let number = album.player.number
        guard let plan = HighlightPlanner.plan(album, clipBefore: settings.clipBefore, clipAfter: settings.clipAfter,
                                               gameTitle: resultTitle) else {
            highlightsInProgress.remove(number)
            return nextHighlight()
        }
        let output = result.directory.appendingPathComponent(plan.fileName)
        HighlightComposer.compose(plan, clipsIn: result.directory, output: output) { [weak self] outcome in
            guard let self else { return }
            self.highlightsInProgress.remove(number)
            switch outcome {
            case let .success(url): self.highlights[number] = url
            case let .failure(e):
                self.banner = AppError(title: "הסרטון של \(album.player.displayName) לא נוצר", message: "\(e)",
                                       recovery: .none, stopsCapture: false)
            }
            self.nextHighlight()
        }
    }

    /// Message for the player's parent: highlight video (if made) + best photos.
    public func parentMessage(for album: PlayerAlbum) -> ParentMessage {
        ParentMessage.make(album: album, highlight: highlights[album.player.number]?.lastPathComponent, gameTitle: resultTitle)
    }

    // MARK: - Previous games

    /// Reads the finished games from storage (off the main thread).
    public func refreshPastGames() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let games = (try? StorageService.defaultRoot()).map(GameArchive.list) ?? []
            DispatchQueue.main.async { self?.pastGames = games }
        }
    }

    /// Opens a past game in the results screen (albums, highlights, sending, saving).
    public func openPastGame(_ game: ArchivedGame) {
        resetResults()
        result = GameResult(directory: game.directory, photos: game.photos, clips: game.clips, problems: [],
                            kept: game.kept, baskets: game.baskets)
        resultTitle = game.title
        gameDate = game.date
        albums = PlayerAlbum.make(moments: game.kept, photosKept: !game.photos.isEmpty, clips: game.clips, roster: game.roster)
        highlights = game.highlights.mapValues { game.directory.appendingPathComponent($0) }
    }

    public func closePastGame() {
        resetResults()
        refreshPastGames()  // highlights made meanwhile
    }

    public func deletePastGame(_ game: ArchivedGame) {
        try? GameArchive.delete(game)
        pastGames.removeAll { $0.id == game.id }
    }

    private func resetResults() {
        result = nil
        resultTitle = nil
        albums = []
        highlights = [:]
        highlightsInProgress = []
        highlightQueue = []
        sentToParents = []
    }

    public func newGame() {
        result = nil
        albums = []
        highlights = [:]
        highlightsInProgress = []
        highlightQueue = []
        sentToParents = []
        flow.send(.newGame)
        advisor = FramingAdvisor()
    }

}
/// A value shared between the main thread and the camera queues.
final class LockedBox<T> {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
#endif
