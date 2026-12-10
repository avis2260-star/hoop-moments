#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation

/// Camera settings for a phone on a tripod in a gym.
/// Which way the phone lies on the tripod (interface orientation). Frames and the recording are rotated
/// to match, so people are upright for analysis whichever side the phone is turned to.
public enum CaptureOrientation: Equatable, Sendable {
    case landscapeRight, landscapeLeft

    /// `AVCaptureConnection.videoRotationAngle` (0 = sensor native = interface landscape right).
    public var rotationAngle: CGFloat { self == .landscapeRight ? 0 : 180 }
}

public struct CameraSettings: Equatable {
    public enum Resolution: Equatable { case uhd4K, hd1080 }

    public enum Exposure: Equatable {
        /// Fixed fast shutter against motion blur; ISO is derived from what auto-exposure metered so
        /// brightness stays the same. 1/500 s freezes most basketball motion; 1/1000 for dunks/blocks
        /// in a bright hall. Under 50 Hz lights a shutter faster than 1/100 s can show flicker
        /// (brightness pulsing between frames / bands); the motion gate ignores global brightness jumps.
        case fastShutter(seconds: Double, maxISO: Float?)
        /// 1/(2·mains Hz) — 1/100 s in Israel/Europe: no flicker banding, more motion blur.
        case flickerSafe(mainsHz: Double)
        case automatic
    }

    public var resolution: Resolution = .uhd4K
    public var frameRate: Double = 30
    /// 1 = main wide camera; 2 = main camera 2x (48 MP sensor crop, near-optical quality);
    /// >= 3.5 = telephoto camera (4x on Pro models), falling back to digital zoom on the main camera.
    public var zoom: Double = 1
    public var exposure: Exposure = .fastShutter(seconds: 1.0 / 500, maxISO: nil)
    /// Normalized point (landscape sensor coordinates, 0...1, top-left) to focus on — e.g. the ROI centre.
    public var focusPoint: CGPoint? = CGPoint(x: 0.5, y: 0.5)
    /// Lock focus, exposure and white balance after they settle (recommended: lights don't change).
    public var lockAfterSettling = true
    /// Add an `AVCapturePhotoOutput` for the `.photo` still strategy.
    public var enablePhotoOutput = false
    /// true when every frame matters (continuous recording); false lets the camera drop late frames.
    public var deliverEveryFrame = false
    public var orientation: CaptureOrientation = .landscapeRight

    public init() {}
}

public enum CameraEvent: Equatable {
    case running
    case stopped
    case interrupted(String)
    case interruptionEnded
    case error(CaptureError)
    case thermal(ThermalLevel)
    /// Camera hardware pressure (heat/power); the controller lowers the frame rate at `serious`.
    case systemPressure(String)
    case locked(shutter: Double, iso: Float)
}

/// Owns the `AVCaptureSession`: back wide camera, format/frame rate, fast-shutter exposure, focus/WB
/// lock, frame delivery on a dedicated queue, interruption / runtime-error / heat handling.
/// All session work happens on `sessionQueue`; frames arrive on `videoQueue` via `onFrame`.
public final class CameraController: NSObject {
    public let session = AVCaptureSession()
    public let settings: CameraSettings
    public private(set) var device: AVCaptureDevice?
    public private(set) var photoOutput: AVCapturePhotoOutput?
    public let videoOutput = AVCaptureVideoDataOutput()

    /// Called on `videoQueue` for every delivered frame. Must return quickly.
    public var onFrame: ((CMSampleBuffer) -> Void)?
    /// Called on the main queue.
    public var onEvent: ((CameraEvent) -> Void)?

    public let sessionQueue = DispatchQueue(label: "camera.session")
    public let videoQueue = DispatchQueue(label: "camera.video", qos: .userInteractive)

    private var configured = false
    private var observers: [NSObjectProtocol] = []
    private var pressureObservation: NSKeyValueObservation?
    private var focusObservation: NSKeyValueObservation?
    private var wantsRunning = false

    public init(settings: CameraSettings = CameraSettings()) {
        self.settings = settings
        super.init()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Permission

    public static func requestPermission(_ completion: @escaping (Result<Void, CaptureError>) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: completion(.success(()))
        case .denied: completion(.failure(.permissionDenied))
        case .restricted: completion(.failure(.permissionRestricted))
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                completion(granted ? .success(()) : .failure(.permissionDenied))
            }
        @unknown default: completion(.failure(.permissionDenied))
        }
    }

    // MARK: - Start / stop

    /// Asks for permission if needed, configures once, starts the session. Completion on the main queue.
    public func start(_ completion: @escaping (Result<Void, CaptureError>) -> Void) {
        Self.requestPermission { [weak self] permission in
            guard let self else { return }
            if case let .failure(error) = permission {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            self.sessionQueue.async {
                do {
                    if !self.configured {
                        try self.configure()
                        self.configured = true
                    }
                    self.wantsRunning = true
                    self.session.startRunning()  // blocking: never on the main thread
                    guard self.session.isRunning else { throw CaptureError.cameraUnavailable }
                    if self.settings.lockAfterSettling { self.settleAndLock() }
                    self.post(.running)
                    DispatchQueue.main.async { completion(.success(())) }
                } catch let error as CaptureError {
                    DispatchQueue.main.async { completion(.failure(error)) }
                } catch {
                    DispatchQueue.main.async { completion(.failure(.sessionConfigurationFailed(String(describing: error)))) }
                }
            }
        }
    }

    /// Orientation in use (changes with `setOrientation`).
    public private(set) var currentOrientation: CaptureOrientation = .landscapeRight

    /// Phone turned to the other landscape side before the game: rotate frames (and photos) to match.
    public func setOrientation(_ orientation: CaptureOrientation) {
        sessionQueue.async {
            guard orientation != self.currentOrientation else { return }
            self.currentOrientation = orientation
            for output in [self.videoOutput as AVCaptureOutput] + (self.photoOutput.map { [$0 as AVCaptureOutput] } ?? []) {
                if let c = output.connection(with: .video) { Self.apply(orientation, to: c) }
            }
        }
    }

    static func apply(_ orientation: CaptureOrientation, to connection: AVCaptureConnection) {
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(orientation.rotationAngle) {
                connection.videoRotationAngle = orientation.rotationAngle
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = orientation == .landscapeRight ? .landscapeRight : .landscapeLeft
        }
    }

    public func stop(_ completion: (() -> Void)? = nil) {
        sessionQueue.async {
            self.wantsRunning = false
            if self.session.isRunning { self.session.stopRunning() }
            self.post(.stopped)
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    // MARK: - Configuration

    private func configure() throws {
        let tele = settings.zoom >= 3.5 ? AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) : nil
        guard let device = tele ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CaptureError.cameraUnavailable
        }
        let digitalZoom = tele == nil ? settings.zoom : 1  // the telephoto lens is already "4x"
        self.device = device
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority  // we pick the device format ourselves

        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw CaptureError.sessionConfigurationFailed("camera input: \(error.localizedDescription)")
        }
        guard session.canAddInput(input) else { throw CaptureError.sessionConfigurationFailed("cannot add camera input") }
        session.addInput(input)

        try selectFormat(device)
        if digitalZoom > 1 {
            try withLock(device) {
                device.videoZoomFactor = min(max(CGFloat(digitalZoom), 1), device.activeFormat.videoMaxZoomFactor)
            }
        }

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        videoOutput.alwaysDiscardsLateVideoFrames = !settings.deliverEveryFrame
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(videoOutput) else { throw CaptureError.sessionConfigurationFailed("cannot add video output") }
        session.addOutput(videoOutput)
        if let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off  // tripod: stabilisation only adds latency and crop
        }
        currentOrientation = settings.orientation
        if let connection = videoOutput.connection(with: .video) { Self.apply(settings.orientation, to: connection) }

        if settings.enablePhotoOutput {
            let photo = AVCapturePhotoOutput()
            guard session.canAddOutput(photo) else { throw CaptureError.sessionConfigurationFailed("cannot add photo output") }
            session.addOutput(photo)
            photo.maxPhotoQualityPrioritization = .speed
            if let largest = device.activeFormat.supportedMaxPhotoDimensions.last {
                photo.maxPhotoDimensions = largest
            }
            if #available(iOS 17.0, *) {
                if photo.isZeroShutterLagSupported { photo.isZeroShutterLagEnabled = true }
                if photo.isResponsiveCaptureSupported { photo.isResponsiveCaptureEnabled = true }
            }
            photoOutput = photo
            if let c = photo.connection(with: .video) { Self.apply(settings.orientation, to: c) }
        }
        observe(device)
    }

    private func selectFormat(_ device: AVCaptureDevice) throws {
        let wanted: (Int32, Int32) = settings.resolution == .uhd4K ? (3840, 2160) : (1920, 1080)
        let fullRange = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width == wanted.0 && d.height == wanted.1
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= settings.frameRate - 0.01 }
        }
        // prefer full-range 420, then the widest exposure range (fastest shutter, highest ISO)
        guard let format = candidates.max(by: { a, b in
            let fa = CMFormatDescriptionGetMediaSubType(a.formatDescription) == fullRange
            let fb = CMFormatDescriptionGetMediaSubType(b.formatDescription) == fullRange
            if fa != fb { return !fa }
            return a.maxISO < b.maxISO
        }) else {
            throw CaptureError.sessionConfigurationFailed("no \(wanted.0)x\(wanted.1) format at \(Int(settings.frameRate)) fps")
        }
        try withLock(device) {
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(settings.frameRate.rounded()))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = false }
        }
    }

    // MARK: - Focus / exposure / white balance

    /// Focus on `settings.focusPoint` with auto-exposure, then (once focus settles) lock everything:
    /// focus, a fast custom shutter with ISO compensated from the metered exposure, and white balance.
    private func settleAndLock() {
        guard let device else { return }
        try? withLock(device) {
            if let p = settings.focusPoint, device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = p
            }
            if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
            if let p = settings.focusPoint, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = p
            }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        }
        focusObservation = device.observe(\.isAdjustingFocus, options: [.new]) { [weak self] device, _ in
            guard let self, !device.isAdjustingFocus else { return }
            self.focusObservation = nil
            // give auto-exposure / white balance a moment after focus settles
            self.sessionQueue.asyncAfter(deadline: .now() + 0.8) { self.lockAll() }
        }
        // focus may already be settled (no KVO change will come)
        sessionQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.focusObservation != nil else { return }
            self.focusObservation = nil
            self.lockAll()
        }
    }

    private func lockAll() {
        guard let device, session.isRunning else { return }
        var result: (Double, Float)?
        try? withLock(device) {
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            guard device.isExposureModeSupported(.custom) else { return }
            let format = device.activeFormat
            let metered = CMTimeGetSeconds(device.exposureDuration)
            let meteredISO = device.iso
            var shutter: Double
            var maxISO = format.maxISO
            switch settings.exposure {
            case .automatic:
                if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                return
            case let .fastShutter(seconds, cap):
                shutter = seconds
                if let cap { maxISO = min(maxISO, cap) }
            case let .flickerSafe(hz):
                shutter = 1 / (2 * hz)
            }
            shutter = min(max(shutter, CMTimeGetSeconds(format.minExposureDuration)), CMTimeGetSeconds(format.maxExposureDuration))
            // same brightness: ISO × shutter constant (clamped — a dark gym may end up darker, not blurrier)
            let iso = min(max(meteredISO * Float(metered / shutter), format.minISO), maxISO)
            device.setExposureModeCustom(duration: CMTime(seconds: shutter, preferredTimescale: 1_000_000), iso: iso, completionHandler: nil)
            result = (shutter, iso)
        }
        if let (shutter, iso) = result { post(.locked(shutter: shutter, iso: iso)) }
    }

    /// Re-meter and lock again (e.g. the hall lights were switched on after setup).
    public func relock() {
        sessionQueue.async { self.settleAndLock() }
    }

    /// Back in the foreground: if the camera should run but stopped (and is not interrupted), start it again.
    public func resumeIfNeeded() {
        sessionQueue.async {
            guard self.wantsRunning, !self.session.isRunning, !self.session.isInterrupted else { return }
            self.session.startRunning()
            if self.session.isRunning {
                if self.settings.lockAfterSettling { self.settleAndLock() }
                self.post(.running)
            }
        }
    }

    // MARK: - Interruptions, errors, heat

    private func observe(_ device: AVCaptureDevice) {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self.post(.error(.sessionRuntimeError(error?.localizedDescription ?? "unknown")))
            // media services reset (or any runtime error while we want to run): restart once
            self.sessionQueue.asyncAfter(deadline: .now() + 0.5) {
                guard self.wantsRunning, !self.session.isRunning else { return }
                self.session.startRunning()
                if self.session.isRunning {
                    if self.settings.lockAfterSettling { self.settleAndLock() }
                    self.post(.running)
                }
            }
        })
        observers.append(nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { [weak self] note in
            var reason = "interrupted"
            if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
               let r = AVCaptureSession.InterruptionReason(rawValue: raw) {
                switch r {
                case .videoDeviceNotAvailableInBackground: reason = "app in background"
                case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient: reason = "camera used by another app"
                case .videoDeviceNotAvailableWithMultipleForegroundApps: reason = "split view / slide over"
                case .videoDeviceNotAvailableDueToSystemPressure: reason = "device too hot"
                @unknown default: reason = "interrupted (\(raw))"
                }
            }
            self?.post(.interrupted(reason))
        })
        // the session resumes by itself when the interruption ends
        observers.append(nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.post(.interruptionEnded)
            if self.settings.lockAfterSettling { self.sessionQueue.async { self.settleAndLock() } }
        })
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.post(.thermal(Self.thermalLevel(ProcessInfo.processInfo.thermalState)))
        })
        pressureObservation = device.observe(\.systemPressureState, options: [.new]) { [weak self] device, _ in
            self?.handlePressure(device.systemPressureState.level, device: device)
        }
    }

    private func handlePressure(_ level: AVCaptureDevice.SystemPressureState.Level, device: AVCaptureDevice) {
        post(.systemPressure(level.rawValue))
        // Lower the frame rate before the system has to stop the camera.
        let fps: Double
        switch level {
        case .serious: fps = min(settings.frameRate, 24)
        case .critical: fps = min(settings.frameRate, 15)
        default: fps = settings.frameRate
        }
        sessionQueue.async {
            try? self.withLock(device) {
                let d = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
                device.activeVideoMinFrameDuration = d
                device.activeVideoMaxFrameDuration = d
            }
        }
    }

    public static func thermalLevel(_ state: ProcessInfo.ThermalState) -> ThermalLevel {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    // MARK: - Helpers

    private func withLock(_ device: AVCaptureDevice, _ body: () throws -> Void) throws {
        do { try device.lockForConfiguration() } catch {
            throw CaptureError.sessionConfigurationFailed("lockForConfiguration: \(error.localizedDescription)")
        }
        defer { device.unlockForConfiguration() }
        try body()
    }

    private func post(_ event: CameraEvent) {
        DispatchQueue.main.async { self.onEvent?(event) }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onFrame?(sampleBuffer)
    }
}
#endif
