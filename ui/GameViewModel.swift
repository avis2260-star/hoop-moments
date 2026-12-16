#if canImport(SwiftUI) && os(iOS)
import AppState
import AVFoundation
import AVKit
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
/// A person in the setup preview: green = our shirt colour, grey = not, white = could not tell.
public struct PreviewPerson: Equatable {
    public var rect: CGRect
    public var team: Bool?
    public var number: Int?
}

public final class GameViewModel: ObservableObject {
    // settings
    @Published public var settings: MomentSettings {
        didSet {
            boardBox.value = settings.scoreboard
            refreshMarks()
            if settings.hoop != oldValue.hoop || settings.hoop2 != oldValue.hoop2 || settings.court != oldValue.court
                || settings.scoreboard != oldValue.scoreboard {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.marksAtKey)
            }
        }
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
    @Published public private(set) var previewPeople: [PreviewPerson] = []
    /// Roster numbers read on our shirts in the last 45 s of the setup preview.
    @Published public private(set) var rosterSeen: Set<Int> = []
    private var setupCheck: SetupCheck?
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
    private let diagnostics = DiagnosticsRecorder()
    /// Remote control: another phone (code), a Bluetooth shutter button or the volume button.
    @Published public private(set) var remoteCode: String?
    @Published public private(set) var remotesConnected = 0
    /// Paused by hand (time-out, half-time): no new moments, the recording goes on.
    @Published public private(set) var userPaused = false
    @Published public private(set) var marks = 0
    private var remoteHost: RemoteHost?
    private var webServer: WebRemoteServer?
    private let jpegEncoder = FrameJPEGEncoder()
    private let webStatus = LockedBox<WebRemoteStatus?>(nil)
    /// Address of the browser remote (QR on the game screen), e.g. "http://192.168.1.20:8080/?k=4821".
    @Published public private(set) var webRemoteURL: String?
    /// Why there is no address yet (no Wi-Fi, local network not allowed …).
    @Published public private(set) var webRemoteProblem: String?
    private var webRemotePort: UInt16?
    private var buttonInteraction: UIInteraction?
    /// Music for the personal highlight videos (remembered).
    @Published public var highlightMusic: HighlightMusic =
        HighlightMusic(rawValue: UserDefaults.standard.string(forKey: "highlightMusic") ?? "") ?? .upbeat {
        didSet {
            UserDefaults.standard.set(highlightMusic.rawValue, forKey: "highlightMusic")
            // other music: the videos can be made again (the files are replaced)
            if highlightsInProgress.isEmpty { highlights = [:] }
        }
    }
    private var activeObserver: NSObjectProtocol?
    /// "Test for 2 minutes": the game ends by itself and is titled as a test.
    @Published public var trial = false { didSet { refreshMarks() } }
    public static let trialSeconds: TimeInterval = 120
    private var runningTrial = false
    /// A real game ended: the next game starts with no hoops / court / scoreboard marked.
    private var clearMarksOnNewGame = false
    private static let marksAtKey = "marksAt"
    /// Marks older than this belong to another game (another hall, another day).
    private static let marksLifetime: TimeInterval = 5 * 3600
    /// Games that never finished (app closed, battery died): offered for recovery on the home screen.
    @Published public private(set) var unfinishedGames: [UnfinishedGame] = []
    private var lastInteraction = Date()
    private var lastSavedWall: Date?
    private var gameOrientation: CaptureOrientation = .landscapeRight
    /// Scoreboard marks for the video/vision queues (settings live on the main thread).
    private let boardBox = LockedBox<ScoreboardMark?>(nil)

    // marking from a browser (second phone) or a zoomable view on this phone
    @Published public private(set) var markURL: String?
    @Published public private(set) var markLocalURL: URL?
    @Published public private(set) var markProblem: String?
    private var markServer: WebRemoteServer?
    /// "התחל צילום" from the second phone: the setup server is kept and becomes the game remote, so the
    /// page there just turns into the remote (same address, same code).
    private var handoffServer: WebRemoteServer?
    /// One code for the setup page and the game remote, kept between games: a link saved on the second
    /// phone's home screen keeps working (same Wi-Fi, port 8080).
    private var controlCode: String {
        if let c = UserDefaults.standard.string(forKey: "controlCode"), c.count == 4 { return c }
        let c = RemoteCode.make()
        UserDefaults.standard.set(c, forKey: "controlCode")
        return c
    }
    private let markLogicBox = LockedBox<WebMarkLogic?>(nil)
    private let markEncoder = FrameJPEGEncoder(maxSide: 1920, quality: 0.7)
    private let marksBox = LockedBox<WebMarks>(WebMarks())
    private var draftOurs: BoundingBox?
    private var draftTheirs: BoundingBox?

    /// Dim the screen after this long without a touch during the game.
    public var dimAfter: TimeInterval = 60

    public init(store: SettingsStore, deviceStatus: DeviceStatusProvider = UIDeviceStatusProvider()) {
        self.store = store
        self.deviceStatus = deviceStatus
        settings = store.loadMomentSettings()
        advanced = (try? store.advancedSettings()) ?? AdvancedTriggerSettings(config: .default)
        loadController.ecoMode = advanced.ecoMode
        boardBox.value = settings.scoreboard
        marksBox.value = WebMarks(hoop: settings.hoop, hoop2: settings.hoop2,
                                  ours: settings.scoreboard?.ours, theirs: settings.scoreboard?.theirs, court: settings.court)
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
        let markedAt = UserDefaults.standard.double(forKey: Self.marksAtKey)
        if Date().timeIntervalSince1970 - markedAt > Self.marksLifetime { clearMarks() }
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
        let check = SetupCheck(settings: settings)
        setupCheck = check
        let numberReader: JerseyNumberReader? = settings.wantsJerseyNumbers ? VisionJerseyNumberReader() : nil
        let markLogicBox = self.markLogicBox, markEncoder = self.markEncoder
        var lastMarkFrame = -1.0
        camera.onFrame = { [weak self] buffer in
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            if markLogicBox.value?.isWatched == true, t - lastMarkFrame >= 0.2 || t < lastMarkFrame,
               let pb = CMSampleBufferGetImageBuffer(buffer) {
                lastMarkFrame = t
                markEncoder.encode(pb)
            }
            guard !visionBusy, t - last >= 0.5 || t < last, let pb = CMSampleBufferGetImageBuffer(buffer),
                  let frame = extractor.makeAnalysisFrame(pb, timestamp: t) else { return }
            last = t
            visionBusy = true
            let board = boardBox.value
            visionQueue.async {
                let people = (try? VisionPersonDetector().detect(in: frame.image)) ?? []
                let checked = check.analyse(frame.image, people: people, at: t, reader: numberReader)
                let seen = check.seen(at: t)
                let reading = board.map { b in
                    (ours: frame.image.cropped(normalized: b.ours).flatMap(scoreReader.readScore),
                     theirs: frame.image.cropped(normalized: b.theirs).flatMap(scoreReader.readScore))
                }
                camera.videoQueue.async { visionBusy = false }
                DispatchQueue.main.async {
                    self?.previewAnalysed(frame, people: people, checked: checked)
                    if self?.rosterSeen != seen { self?.rosterSeen = seen }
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
        stopMarking()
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
        rosterSeen = []
        setupCheck = nil
        stopPreview()
    }

    /// Lens changed in settings: restart the preview with the new zoom.
    public func lensChanged() {
        guard previewCamera != nil else { return }  // home screen: the camera starts at setup
        advisor = FramingAdvisor()
        stopPreview { [weak self] in self?.startPreview() }
    }

    private func previewAnalysed(_ frame: AnalysisFrame, people: [PersonObservation], checked: [SetupCheck.Person]) {
        guard previewCamera != nil else { return }
        advisor.add(people, imageWidth: frame.image.width, imageHeight: frame.image.height,
                    sourceHeight: frame.sourceHeight, court: settings.court)
        advice = advisor.advice(lens: settings.lens)
        lastPreviewFrame = (frame.image, people)
        let w = Double(frame.image.width), h = Double(frame.image.height)
        previewPeople = checked.map {
            PreviewPerson(rect: CGRect(x: $0.box.x / w, y: $0.box.y / h, width: $0.box.width / w, height: $0.box.height / h),
                          team: $0.team, number: $0.number)
        }
    }

    /// Court corners suggested from the live picture (floor colour around the players' feet), or nil.
    public func suggestCourt(_ done: @escaping (CourtArea?) -> Void) {
        guard let last = lastPreviewFrame else { return done(nil) }
        let image = last.0
        let w = Double(image.width), h = Double(image.height)
        let feet = last.1.map { Point(x: ($0.box.x + $0.box.width / 2) / w, y: ($0.box.y + $0.box.height) / h) }
        DispatchQueue.global(qos: .userInitiated).async {
            let court = CourtSuggester.suggest(in: image, feet: feet)
            DispatchQueue.main.async { done(court) }
        }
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
        if markServer != nil {  // keep the second phone's connection through the switch
            handoffServer = markServer
            markServer = nil
        }
        guard let session = makeSession() else { return dropHandoff() }
        stopPreview { [weak self] in self?.launch(session) }
    }

    /// The settings of the game about to start (a test: fewer photos, titled "בדיקה").
    private var gameSettings: MomentSettings {
        guard trial else { return settings }
        var s = settings
        s.gameTitle = "בדיקה"
        s.photoCount = min(s.photoCount, 10)
        s.keepFullRecording = false  // a test's recording is not kept on the phone
        return s
    }

    private func makeSession() -> AutoCaptureSession? {
        do {
            let session: AutoCaptureSession
            switch mode {
            case .players:
                session = try AutoCaptureSession(game: gameSettings, orientation: gameOrientation)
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
        let encoder = jpegEncoder
        let watched = { [weak self] in (self?.webServer?.logic as? WebRemoteLogic)?.isWatched ?? false }
        session.frameTap = { buffer in if watched() { encoder.encode(buffer) } }
        session.start { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.telemetrySink.restartClock()
                self.gameStartedAt = Date()
                self.runningTrial = self.trial
                self.diagnostics.begin(at: ProcessInfo.processInfo.systemUptime)
                self.watchForeground()
                self.startRemote()
                self.flow.send(.started)
                self.lastInteraction = Date()
                UIApplication.shared.isIdleTimerDisabled = true  // the screen must not lock mid-game
                self.startTicker()
            case let .failure(e):
                self.dropHandoff()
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
                diagnostics.interrupted(reason, at: ProcessInfo.processInfo.systemUptime)
            case .interruptionEnded, .running:
                if banner?.title == AppError(.sessionInterrupted("")).title {
                    banner = AppError(title: "הצילום חזר", message: "המצלמה ממשיכה לצלם. מה שצולם קודם נשמר.",
                                      recovery: .none, stopsCapture: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                        if self?.banner?.title == "הצילום חזר" { self?.banner = nil }
                    }
                }
                diagnostics.resumed(at: ProcessInfo.processInfo.systemUptime)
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
        diagnostics.observe(snap, load: load, at: ProcessInfo.processInfo.systemUptime)
        if runningTrial, let started = gameStartedAt, Date().timeIntervalSince(started) >= Self.trialSeconds {
            finishGame()
            return
        }
        let decision = loadController.evaluate(snap, now: ProcessInfo.processInfo.systemUptime)
        if decision != load {
            session.applyLoad(analysisFPS: decision.analysisFPS, analysisMaxSide: decision.analysisMaxSide,
                              paused: decision.analysisPaused || userPaused,
                              detectorEveryNFrames: mode == .hoop ? decision.detectorEveryNFrames : nil)
            if decision.analysisPaused, decision.reasons.contains(.critical) { banner = .overheated }
            else if banner == .overheated { banner = nil }
            load = decision
        }
        let cooldown = session.configuration.policy.cooldown
        let remoteStatus = RemoteStatus(photos: snap.photosSaved, elapsed: gameStartedAt.map { Date().timeIntervalSince($0) } ?? 0,
                                        paused: userPaused, battery: snap.device.batteryLevel,
                                        hot: snap.device.thermal >= .serious, marks: marks)
        remoteHost?.send(.status(remoteStatus))
        refreshWebRemoteAddress()
        webStatus.value = WebRemoteStatus(status: remoteStatus,
                                          court: settings.court?.corners.map { [$0.x, $0.y] },
                                          hoop: settings.hoop.map { [$0.center.x, $0.center.y, $0.width] })
        if decision.analysisPaused || userPaused {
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
        stopWatchingForeground()
        stopRemote(finishing: true)
        let finalSnapshot = telemetrySink.snapshot()
        let events = session.gameEvents
        let wasTrial = runningTrial
        runningTrial = false
        if !wasTrial { clearMarksOnNewGame = true }  // a test keeps them for the game that follows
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
                self.resultTitle = wasTrial ? "בדיקה" : self.settings.gameTitle
                self.trial = false
                self.writeDiagnostics(r, snapshot: finalSnapshot, events: events, trial: wasTrial)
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
        stopWatchingForeground()
        stopRemote(finishing: false)
        runningTrial = false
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
                                               gameTitle: resultTitle, date: gameDate ?? Date(), music: highlightMusic) else {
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

    // MARK: - Remote control, marks, pause

    /// "Mark this moment!": the next analysed frame is kept for sure.
    public func markMoment() {
        guard case .running = flow.phase, let manual = session?.manualMarks else { return }
        manual.requestMark()
        marks += 1
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lastInteraction = Date()
    }

    /// Half-time: the teams changed ends (only with two hoops marked).
    @Published public private(set) var sideSwaps = 0

    public func swapSides() {
        guard case .running = flow.phase, settings.hoop2 != nil, let session else { return }
        session.requestSideSwap()
        sideSwaps += 1
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lastInteraction = Date()
    }

    /// Time-out / half-time: stop looking for moments (the recording goes on), then continue.
    public func setPaused(_ paused: Bool) {
        guard let session, userPaused != paused else { return }
        userPaused = paused
        let d = load ?? loadController.evaluate(telemetrySink.snapshot(), now: ProcessInfo.processInfo.systemUptime)
        session.applyLoad(analysisFPS: d.analysisFPS, analysisMaxSide: d.analysisMaxSide, paused: d.analysisPaused || paused,
                          detectorEveryNFrames: mode == .hoop ? d.detectorEveryNFrames : nil)
        triggerState = paused ? .paused : .watching
    }

    private func startRemote() {
        marks = 0
        userPaused = false
        let host = RemoteHost(code: controlCode)
        host.onCommand = { [weak self] m in self?.handleRemote(m) }
        host.onPeersChanged = { [weak self] n in self?.remotesConnected = n }
        host.start()
        remoteHost = host
        remoteCode = host.code
        // browser remote (any phone, Android too): same code, same commands
        let status = webStatus, encoder = jpegEncoder
        let logic = WebRemoteLogic(code: host.code, status: { status.value },
                                   command: { m in DispatchQueue.main.async { [weak self] in self?.handleRemote(m) } },
                                   frame: { encoder.jpeg })
        webRemoteProblem = nil
        if let server = handoffServer, server.port != 0 {
            handoffServer = nil
            server.setLogic(logic)
            webServer = server
            webRemotePort = server.port
            refreshWebRemoteAddress()
        } else {
        dropHandoff()
        let server = WebRemoteServer(logic: logic)
        webServer = server
        webRemotePort = nil
        server.start { [weak self] state in
            switch state {
            case let .ready(port):
                self?.webRemotePort = port
                self?.webRemoteProblem = nil
            case let .problem(m):
                self?.webRemoteProblem = m
            case .starting:
                break
            }
            self?.refreshWebRemoteAddress()
        }
        }
        // Bluetooth camera shutter button / volume buttons mark a moment (iOS 17.2+)
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { [weak self] event in
                if event.phase == .began { self?.markMoment() }
            }
            previewView.addInteraction(interaction)
            buttonInteraction = interaction
        }
    }

    /// The address changes when the phone joins a network (e.g. the other phone's hotspot): checked
    /// every tick and when the QR is opened.
    public func refreshWebRemoteAddress() {
        guard let port = webRemotePort, let code = remoteCode else { webRemoteURL = nil; return }
        let url = WebRemoteServer.localAddress().map { "http://\($0):\(port)/?k=\(code)" }
        if url != webRemoteURL { webRemoteURL = url }
    }

    private func handleRemote(_ m: RemoteMessage) {
        switch m {
        case .mark: markMoment()
        case .pause: setPaused(true)
        case .resume: setPaused(false)
        case .finish: finishGame()
        case .swap: swapSides()
        case .status: break
        }
    }

    private func stopRemote(finishing: Bool) {
        if finishing, var s = webStatus.value {
            s.status.finishing = true
            webStatus.value = s
        }
        // the page sees "finished" for a few seconds, then the server goes away
        let server = webServer
        DispatchQueue.main.asyncAfter(deadline: .now() + (finishing ? 6 : 0)) { server?.stop() }
        webServer = nil
        webRemoteURL = nil
        webRemotePort = nil
        webRemoteProblem = nil
        jpegEncoder.clear()
        if finishing { remoteHost?.send(.status(RemoteStatus(photos: telemetry.photosSaved, elapsed: 0, paused: false, battery: nil,
                                                             hot: false, marks: marks, finishing: true))) }
        remoteHost?.stop()
        remoteHost = nil
        remoteCode = nil
        remotesConnected = 0
        userPaused = false
        if let buttonInteraction { previewView.removeInteraction(buttonInteraction) }
        buttonInteraction = nil
    }

    // MARK: - Diagnostics, foreground, recovery

    /// Writes diagnostics.json into the game folder (no photos, names or phone numbers).
    private func writeDiagnostics(_ r: GameResult, snapshot: SessionTelemetry.Snapshot, events: GameEvents?, trial: Bool) {
        var machine = utsname()
        uname(&machine)
        let model = withUnsafeBytes(of: &machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let d = diagnostics.build(settings: settings, final: snapshot, kept: r.kept, clips: r.clips.count, problems: r.problems.count,
                                  events: events, baskets: r.baskets, trial: trial, app: version, device: model,
                                  system: "iOS \(UIDevice.current.systemVersion)")
        let url = r.directory.appendingPathComponent(GameDiagnostics.fileName)
        try? d.jsonData().write(to: url)
    }

    /// The diagnostics file of the game in the results, if there is one.
    public var diagnosticsURL: URL? {
        guard let dir = result?.directory else { return nil }
        let url = dir.appendingPathComponent(GameDiagnostics.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// What "send diagnostics" shares: the diagnostics file, the detected events and the scoreboard crops.
    public var diagnosticsFiles: [URL] {
        guard let main = diagnosticsURL, let dir = result?.directory else { return [] }
        var files = [main]
        let events = dir.appendingPathComponent("events.json")
        if FileManager.default.fileExists(atPath: events.path) { files.append(events) }
        let boards = dir.appendingPathComponent("scoreboard", isDirectory: true)
        let crops = (try? FileManager.default.contentsOfDirectory(at: boards, includingPropertiesForKeys: nil)) ?? []
        files += crops.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files
    }

    /// All the diagnostics in one small zip (the board crops are many small files; mail refuses that many).
    /// iOS zips a folder for free when it is read "for uploading".
    public func diagnosticsZip() -> URL? {
        let files = diagnosticsFiles
        guard !files.isEmpty, let dir = result?.directory else { return nil }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("אבחון-\(dir.lastPathComponent)", isDirectory: true)
        try? fm.removeItem(at: staging)
        guard (try? fm.createDirectory(at: staging, withIntermediateDirectories: true)) != nil else { return nil }
        for f in files { try? fm.copyItem(at: f, to: staging.appendingPathComponent(f.lastPathComponent)) }
        let out = fm.temporaryDirectory.appendingPathComponent("אבחון-\(dir.lastPathComponent).zip")
        try? fm.removeItem(at: out)
        var made: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &error) { zip in
            if (try? fm.copyItem(at: zip, to: out)) != nil { made = out }
        }
        try? fm.removeItem(at: staging)
        return made
    }

    /// Back from a call / another app during the game: make sure the camera runs again.
    private func watchForeground() {
        stopWatchingForeground()
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            self?.session?.camera.resumeIfNeeded()
            self?.lastInteraction = Date()
        }
    }

    private func stopWatchingForeground() {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    /// Chooses the best photos of a game that never finished; it then appears in the previous games.
    public func recoverUnfinished(_ game: UnfinishedGame) {
        unfinishedGames.removeAll { $0 == game }
        let s = settings
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = try? GameArchive.recover(game.directory, settings: s)
            DispatchQueue.main.async { self?.refreshPastGames() }
        }
    }

    public func discardUnfinished(_ game: UnfinishedGame) {
        try? FileManager.default.removeItem(at: game.directory)
        unfinishedGames.removeAll { $0 == game }
    }

    // MARK: - Previous games

    /// Reads the finished games from storage (off the main thread).
    public func refreshPastGames() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let root = try? StorageService.defaultRoot()
            let games = root.map(GameArchive.list) ?? []
            let unfinished = root.map { GameArchive.unfinished(root: $0) } ?? []
            DispatchQueue.main.async {
                self?.pastGames = games
                // only while no game runs (the running game is "unfinished" too)
                if self?.session == nil {
                    self?.unfinishedGames = unfinished.map { UnfinishedGame(directory: $0.directory, moments: $0.moments) }
                }
            }
        }
    }

    /// Opens a past game in the results screen (albums, highlights, sending, saving).
    public func openPastGame(_ game: ArchivedGame) {
        resetResults()
        result = GameResult(directory: game.directory, photos: game.photos, clips: game.clips, problems: [],
                            kept: game.kept, baskets: game.baskets,
                            fullGame: FileManager.default.fileExists(atPath: game.directory.appendingPathComponent("game.mov").path)
                                ? "game.mov" : nil)
        resultTitle = game.title
        gameDate = game.date
        albums = PlayerAlbum.make(moments: game.kept, photosKept: !game.photos.isEmpty, clips: game.clips, roster: game.roster)
        highlights = game.highlights.mapValues { game.directory.appendingPathComponent($0) }
    }

    // MARK: - A video from the gallery

    @Published public private(set) var importPhase: VideoImportSession.Phase?
    private var importSession: VideoImportSession?

    /// Analyses a gallery video like a game. `done(nil)` = results ready (shown like a past game), `""` = cancelled, else the error text.
    public func importVideo(_ url: URL, done: @escaping (String?) -> Void) {
        guard importSession == nil else { return }
        var s = settings
        s.gameTitle = nil
        let session = VideoImportSession(video: url, settings: s)
        importSession = session
        importPhase = .analysing(0)
        UIApplication.shared.isIdleTimerDisabled = true
        session.run(phase: { [weak self] p in self?.importPhase = p }) { [weak self] result in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            self.importSession = nil
            self.importPhase = nil
            switch result {
            case let .success(r):
                self.resetResults()
                self.result = r
                self.resultTitle = "סרטון מהגלריה"
                self.gameDate = Date()
                self.albums = PlayerAlbum.make(moments: r.kept, photosKept: !r.photos.isEmpty, clips: r.clips,
                                               roster: self.settings.roster)
                done(nil)
            case let .failure(e):
                done(e == .sessionNotStarted ? "" : "\(e)")  // "" = cancelled
            }
        }
    }

    public func cancelImport() {
        importSession?.cancel()
    }

    // MARK: - Marking from a browser

    /// Serves the marking page (second phone / zoomable view here) while the setup preview runs.
    public func startMarking() {
        guard markServer == nil, previewCamera != nil else { return }
        let code = controlCode
        let encoder = markEncoder, marks = marksBox
        refreshMarks()
        let logic = WebMarkLogic(code: code, frame: { encoder.jpeg }, marks: { marks.value },
                                 apply: { c in DispatchQueue.main.async { [weak self] in self?.applyMark(c) } },
                                 start: { DispatchQueue.main.async { [weak self] in self?.startFromRemote() } })
        UIApplication.shared.isIdleTimerDisabled = true  // the camera phone stays awake on the tripod
        markLogicBox.value = logic
        let server = WebRemoteServer(logic: logic)
        markServer = server
        markProblem = nil
        server.start { [weak self] state in
            switch state {
            case let .ready(port):
                self?.markLocalURL = URL(string: "http://127.0.0.1:\(port)/?k=\(code)")
                self?.markURL = WebRemoteServer.localAddress().map { "http://\($0):\(port)/?k=\(code)" }
                self?.markProblem = nil
            case let .problem(m):
                self?.markProblem = m
            case .starting:
                break
            }
        }
    }

    /// The second phone pressed "התחל צילום" (only from the setup screen, nothing else open).
    private func startFromRemote() {
        guard markServer != nil, session == nil, previewCamera != nil else { return }
        startGame()
    }

    private func dropHandoff() {
        handoffServer?.stop()
        handoffServer = nil
    }

    private func refreshMarks() {
        marksBox.value = WebMarks(hoop: settings.hoop, hoop2: settings.hoop2, ours: settings.scoreboard?.ours,
                                  theirs: settings.scoreboard?.theirs, court: settings.court, trial: trial)
    }

    public func stopMarking() {
        if session == nil { UIApplication.shared.isIdleTimerDisabled = false }
        markServer?.stop()
        markServer = nil
        markLogicBox.value = nil
        markEncoder.clear()
        markURL = nil
        markLocalURL = nil
        draftOurs = nil
        draftTheirs = nil
    }

    private func applyMark(_ c: WebMarkCommand) {
        switch c {
        case let .hoop(h): settings.hoop = h
        case let .hoop2(h): settings.hoop2 = h
        case let .ours(b):
            if var board = settings.scoreboard { board.ours = b; settings.scoreboard = board } else { draftOurs = b }
        case let .theirs(b):
            if var board = settings.scoreboard { board.theirs = b; settings.scoreboard = board } else { draftTheirs = b }
        case let .court(c): settings.court = c
        case .clearCourt: settings.court = nil
        case .clearHoop: settings.hoop = nil
        case .clearHoop2: settings.hoop2 = nil
        case .clearBoard:
            settings.scoreboard = nil
            draftOurs = nil
            draftTheirs = nil
        }
        if settings.scoreboard == nil, let o = draftOurs, let t = draftTheirs {
            settings.scoreboard = ScoreboardMark(ours: o, theirs: t)
            draftOurs = nil
            draftTheirs = nil
        }
        saveSettings()
        if settings.scoreboard == nil {  // one side drawn so far: show it on the page
            var m = marksBox.value
            m.ours = draftOurs.map { [$0.x, $0.y, $0.width, $0.height] }
            m.theirs = draftTheirs.map { [$0.x, $0.y, $0.width, $0.height] }
            marksBox.value = m
        }
    }

    // MARK: - "מי זה?"

    /// The player now assigned to a moment (photo or clip file name), after corrections.
    public func playerNumber(of fileName: String) -> Int? {
        let stem = PlayerCorrections.stem(fileName)
        return result?.kept.first { PlayerCorrections.stem($0.fileName) == stem }?.jerseyNumber
    }

    /// The parent says who is in this moment (nil = none of the roster). Saved beside the game.
    public func correctPlayer(fileName: String, number: Int?) {
        guard var r = result else { return }
        let before = playerNumber(of: fileName)
        var corrections = PlayerCorrections.load(from: r.directory)
        corrections.set(number, for: fileName)
        try? corrections.save(to: r.directory)
        r.kept = corrections.apply(r.kept)
        result = r
        let roster = albums.map(\.player)
        albums = PlayerAlbum.make(moments: r.kept, photosKept: !r.photos.isEmpty, clips: r.clips, roster: roster)
        // those players' highlight videos are out of date now
        for n in [before, number].compactMap({ $0 }) { highlights[n] = nil }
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
        if clearMarksOnNewGame {
            clearMarksOnNewGame = false
            clearMarks()
        }
    }

    /// Hoops, second hoop, court outline and scoreboard: each game is marked afresh.
    public func clearMarks() {
        guard settings.hoop != nil || settings.hoop2 != nil || settings.court != nil || settings.scoreboard != nil else { return }
        settings.hoop = nil
        settings.hoop2 = nil
        settings.court = nil
        settings.scoreboard = nil
        draftOurs = nil
        draftTheirs = nil
        saveSettings()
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
/// A game folder that never reached "finish game".
public struct UnfinishedGame: Identifiable, Equatable {
    public let directory: URL
    public let moments: Int
    public var id: String { directory.lastPathComponent }
}
#endif
