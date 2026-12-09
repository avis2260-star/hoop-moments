#if canImport(AVFoundation) && canImport(CoreMedia) && canImport(CoreVideo)
import AVFoundation
import CoreMedia
import CoreVideo
import Trigger

/// Thin bridge from `AVCaptureVideoDataOutputSampleBufferDelegate` to `TriggerEngine`.
/// Owns no capture session and does no saving (stage 2): call `process(_:)` from
/// `captureOutput(_:didOutput:from:)` on the delegate's serial queue.
public final class SampleBufferTrigger {
    public let engine: TriggerEngine

    /// Use as `AVCaptureVideoDataOutput.videoSettings` so frames arrive as BGRA (colour for the detector).
    public static let recommendedVideoSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    public init(engine: TriggerEngine) {
        self.engine = engine
    }

    /// Returns nil for sample buffers without an image or a valid presentation time.
    public func process(_ sampleBuffer: CMSampleBuffer) throws -> TriggerDecision? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let seconds = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard seconds.isFinite else { return nil }
        return try engine.process(ImageFrame(pixelBuffer: pixelBuffer), timestamp: seconds)
    }
}
#endif
