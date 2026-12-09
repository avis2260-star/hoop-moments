#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import Foundation

/// `.photo` strategy: a real full-resolution still from `AVCapturePhotoOutput` (up to 48 MP), taken
/// when the trigger fires. Higher resolution than buffered video frames, but it lands 0.2–0.5 s after
/// the moment (analysis latency); zero-shutter-lag (iOS 17) recovers only the shutter delay.
public final class PhotoStillCapturer: NSObject, StillCapturer {
    private let output: AVCapturePhotoOutput
    private let sessionQueue: DispatchQueue
    private var pending: [Int64: (MomentCandidate, (Result<CapturedImage, CaptureError>) -> Void)] = [:]
    private let lock = NSLock()

    public init(output: AVCapturePhotoOutput, sessionQueue: DispatchQueue) {
        self.output = output
        self.sessionQueue = sessionQueue
    }

    public func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void) {
        sessionQueue.async { [self] in
            guard output.connection(with: .video)?.isActive == true else {
                completion(.failure(.captureFailed("photo output not connected")))
                return
            }
            let settings: AVCapturePhotoSettings
            if output.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.maxPhotoDimensions = output.maxPhotoDimensions
            settings.photoQualityPrioritization = .speed
            settings.flashMode = .off
            lock.lock()
            pending[settings.uniqueID] = (candidate, completion)
            lock.unlock()
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    public func cancelPending() {
        lock.lock()
        let all = pending.values
        pending.removeAll()
        lock.unlock()
        all.forEach { $0.1(.failure(.captureFailed("cancelled"))) }
    }

    private func take(_ id: Int64) -> (MomentCandidate, (Result<CapturedImage, CaptureError>) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return pending.removeValue(forKey: id)
    }
}

extension PhotoStillCapturer: AVCapturePhotoCaptureDelegate {
    public func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let completion = take(photo.resolvedSettings.uniqueID)?.1 else { return }  // cancelled
        if let error {
            completion(.failure(.captureFailed(error.localizedDescription)))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            completion(.failure(.encodingFailed("no photo data")))
            return
        }
        let dims = photo.resolvedSettings.photoDimensions
        let heic = output.availablePhotoCodecTypes.contains(.hevc)
        completion(.success(CapturedImage(data: data, fileExtension: heic ? "heic" : "jpg",
                                          timestamp: CMTimeGetSeconds(photo.timestamp),
                                          width: Int(dims.width), height: Int(dims.height))))
    }

    public func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        // Capture failed before any photo was delivered.
        if let error, let completion = take(resolvedSettings.uniqueID)?.1 {
            completion(.failure(.captureFailed(error.localizedDescription)))
        }
    }
}
#endif
