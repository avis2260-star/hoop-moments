#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import Capture
import CoreImage
import Foundation
import ImageIO
import Trigger
import TriggerApple

/// Turns camera sample buffers into small `AnalysisFrame`s (whole frame + higher-detail ROI crops)
/// on a separate analysis queue, and keeps recent full-resolution frames for "best frame" stills.
///
/// Never blocks the capture pipeline: runs on the camera's video queue, copies only what it needs,
/// and drops a frame when the previous analysis is still running (no queue = no growing latency).
public final class FrameExtractor {
    public enum Color: Equatable {
        /// Grey from the Y plane on the CPU (~1–2 ms). Enough for motion + CoreML on luma.
        case luma
        /// BGRA via CoreImage on the GPU — needed by the colour-heuristic ball detector.
        case bgra
    }

    public struct Settings: Equatable {
        public var color: Color = .luma
        /// Long side of the whole-frame analysis image.
        public var analysisMaxSide = 640
        /// Long side of each ROI crop (more pixels on the hoop than the whole frame gives it).
        public var regionMaxSide = 416
        public var roiMargin = 0.15
        /// Full-resolution frames kept per second for the ring buffer (0 = no buffer).
        public var bufferFPS: Double = 15
        public init() {}
    }

    public let settings: Settings
    public let rois: [ROI]
    /// Called on the video queue when analysis slots were missed (analysis still busy).
    public var onDropped: ((Int) -> Void)?
    /// Once a load policy drives the pacer, raw thermal notifications are ignored (one decision maker).
    private var externallyPaced = false
    /// Analysis image size set by the load policy (guarded by `pacerLock`).
    private var liveMaxSide: Int?
    public private(set) var pacer: AnalysisPacer
    public let ringBuffer: FrameRingBuffer<PixelBufferFrame>?
    /// Called after a frame entered the ring buffer (on the video queue) — wire to
    /// `BufferedFrameCapturer.framesDidAdvance()`.
    public var onBuffered: (() -> Void)?

    private let analysisQueue: DispatchQueue
    private let onAnalysisFrame: (AnalysisFrame) -> Void
    private let busyLock = NSLock()
    private var analysisBusy = false
    private var lastBuffered: TimeInterval?
    private let copier = PixelBufferCopier()
    private lazy var renderer = AnalysisRenderer()
    private let pacerLock = NSLock()

    public init(settings: Settings = Settings(), rois: [ROI], analysisFPS: Double = 10,
                ringBuffer: FrameRingBuffer<PixelBufferFrame>? = nil,
                analysisQueue: DispatchQueue = DispatchQueue(label: "camera.analysis", qos: .userInitiated),
                onAnalysisFrame: @escaping (AnalysisFrame) -> Void) {
        self.settings = settings
        self.rois = rois
        self.pacer = AnalysisPacer(targetFPS: analysisFPS)
        self.ringBuffer = ringBuffer
        self.analysisQueue = analysisQueue
        self.onAnalysisFrame = onAnalysisFrame
    }

    public func setThermal(_ level: ThermalLevel) {
        pacerLock.lock(); defer { pacerLock.unlock() }
        if !externallyPaced { pacer.setThermal(level) }
    }

    /// Load policy decision: analysis rate, analysis image size, pause. Thread-safe.
    public func applyLoad(analysisFPS: Double, analysisMaxSide: Int, paused: Bool) {
        pacerLock.lock(); defer { pacerLock.unlock() }
        externallyPaced = true
        pacer.setThermal(.nominal)  // heat is already part of the decision
        pacer.targetFPS = max(0.5, analysisFPS)
        pacer.paused = paused
        liveMaxSide = max(240, analysisMaxSide)
    }

    /// Call from the camera's video queue for every frame.
    public func handle(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard t.isFinite else { return }

        if let ring = ringBuffer, settings.bufferFPS > 0,
           lastBuffered.map({ t - $0 >= 1 / settings.bufferFPS - 0.004 || t < $0 }) ?? true {
            // Copy: holding the camera's own buffers would starve its small pool and drop frames.
            if let copy = copier.copy(pixelBuffer) {
                ring.append(PixelBufferFrame(pixelBuffer: copy, timestamp: t))
                lastBuffered = t
                onBuffered?()
            }
        }

        busyLock.lock()
        let busy = analysisBusy
        busyLock.unlock()
        pacerLock.lock()
        let droppedBefore = pacer.droppedSlots
        let analyse = pacer.shouldAnalyse(at: t, analysisBusy: busy)
        let dropped = pacer.droppedSlots - droppedBefore
        let maxSide = liveMaxSide ?? settings.analysisMaxSide
        pacerLock.unlock()
        if dropped > 0 { onDropped?(dropped) }
        guard analyse, let frame = makeAnalysisFrame(pixelBuffer, timestamp: t, maxSide: maxSide) else { return }

        busyLock.lock(); analysisBusy = true; busyLock.unlock()
        analysisQueue.async { [weak self] in
            guard let self else { return }
            self.onAnalysisFrame(frame)
            self.busyLock.lock(); self.analysisBusy = false; self.busyLock.unlock()
        }
    }

    /// Small whole-frame image + ROI crops, copied out of the camera buffer (safe to keep).
    public func makeAnalysisFrame(_ pb: CVPixelBuffer, timestamp: TimeInterval, maxSide: Int? = nil) -> AnalysisFrame? {
        let analysisMaxSide = maxSide ?? settings.analysisMaxSide
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let crops = rois.map { ($0.name, PlaneDownscaler.roiRect($0, margin: settings.roiMargin, width: w, height: h)) }
        switch settings.color {
        case .luma:
            guard let result = LumaPlane.withPlane(pb, { plane -> (ImageFrame, [String: ImageFrame]) in
                let image = PlaneDownscaler.downscale(plane.base, bytesPerRow: plane.bytesPerRow, width: w, height: h,
                                                      maxSide: analysisMaxSide)
                var regions: [String: ImageFrame] = [:]
                for (name, rect) in crops where !rect.isEmpty {
                    regions[name] = PlaneDownscaler.downscale(plane.base, bytesPerRow: plane.bytesPerRow, width: w, height: h,
                                                              crop: rect, maxSide: settings.regionMaxSide)
                }
                return (image, regions)
            }) else { return nil }
            return AnalysisFrame(image: result.0, timestamp: timestamp, sourceWidth: w, sourceHeight: h, regions: result.1)
        case .bgra:
            guard let image = renderer.render(pb, crop: nil, maxSide: analysisMaxSide) else { return nil }
            var regions: [String: ImageFrame] = [:]
            for (name, rect) in crops where !rect.isEmpty {
                regions[name] = renderer.render(pb, crop: rect, maxSide: settings.regionMaxSide)
            }
            return AnalysisFrame(image: image, timestamp: timestamp, sourceWidth: w, sourceHeight: h, regions: regions)
        }
    }
}

// MARK: - Luma plane access

enum LumaPlane {
    struct Plane {
        let base: UnsafePointer<UInt8>
        let bytesPerRow: Int
    }

    /// Y plane of 420 buffers, or a temporary luma copy of a BGRA buffer.
    static func withPlane<T>(_ pb: CVPixelBuffer, _ body: (Plane) -> T) -> T? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pb)
        if CVPixelBufferIsPlanar(pb) {
            guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
            return body(Plane(base: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pb, 0)))
        }
        guard format == kCVPixelFormatType_32BGRA, let frame = try? ImageFrame(pixelBuffer: pb) else { return nil }
        let w = frame.width
        var luma = [UInt8](repeating: 0, count: w * frame.height)
        for i in 0..<(w * frame.height) {
            let p = i * 4
            luma[i] = BGRColor(b: frame.pixels[p], g: frame.pixels[p + 1], r: frame.pixels[p + 2]).luma
        }
        return luma.withUnsafeBufferPointer { body(Plane(base: $0.baseAddress!, bytesPerRow: w)) }
    }
}

// MARK: - Buffered full-resolution frames

/// A private copy of a camera frame, kept in the ring buffer.
public struct PixelBufferFrame: BufferedFrame {
    public let pixelBuffer: CVPixelBuffer
    public let timestamp: TimeInterval
    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }

    public init(pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) {
        self.pixelBuffer = pixelBuffer
        self.timestamp = timestamp
    }

    public func lumaPatch(region: BoundingBox?, maxSide: Int) -> ImageFrame? {
        let w = width, h = height
        let rect = region.map { $0.scaled(by: Double(w), Double(h)).clipped(width: Double(w), height: Double(h)).integerBounds }
        return LumaPlane.withPlane(pixelBuffer) { plane in
            PlaneDownscaler.downscale(plane.base, bytesPerRow: plane.bytesPerRow, width: w, height: h, crop: rect, maxSide: maxSide)
        }
    }
}

/// Copies camera buffers into buffers from our own pool (same format/size), plane by plane.
final class PixelBufferCopier {
    private var pool: CVPixelBufferPool?
    private var poolKey: (OSType, Int, Int)?

    func copy(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let format = CVPixelBufferGetPixelFormatType(src)
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        if poolKey.map({ $0 != (format, w, h) }) ?? true {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &newPool)
            pool = newPool
            poolKey = (format, w, h)
        }
        guard let pool else { return nil }
        var dstOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dstOut) == kCVReturnSuccess, let dst = dstOut else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        if CVPixelBufferIsPlanar(src) {
            for plane in 0..<CVPixelBufferGetPlaneCount(src) {
                guard let s = CVPixelBufferGetBaseAddressOfPlane(src, plane), let d = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { return nil }
                copyRows(from: s, CVPixelBufferGetBytesPerRowOfPlane(src, plane), to: d, CVPixelBufferGetBytesPerRowOfPlane(dst, plane),
                         rows: CVPixelBufferGetHeightOfPlane(src, plane))
            }
        } else {
            guard let s = CVPixelBufferGetBaseAddress(src), let d = CVPixelBufferGetBaseAddress(dst) else { return nil }
            copyRows(from: s, CVPixelBufferGetBytesPerRow(src), to: d, CVPixelBufferGetBytesPerRow(dst), rows: h)
        }
        CVBufferPropagateAttachments(src, dst)  // colour space / matrix, needed for correct encoding
        return dst
    }

    private func copyRows(from s: UnsafeMutableRawPointer, _ sRow: Int, to d: UnsafeMutableRawPointer, _ dRow: Int, rows: Int) {
        if sRow == dRow {
            memcpy(d, s, sRow * rows)
            return
        }
        let n = min(sRow, dRow)
        for r in 0..<rows { memcpy(d + r * dRow, s + r * sRow, n) }
    }
}

// MARK: - CoreImage: BGRA analysis frames and still encoding

final class AnalysisRenderer {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var outputs: [String: CVPixelBuffer] = [:]

    /// `crop` in pixel coordinates with a top-left origin; result BGRA with long side <= maxSide.
    func render(_ pb: CVPixelBuffer, crop: PixelRect?, maxSide: Int) -> ImageFrame? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let rect = crop ?? PixelRect(x1: 0, y1: 0, x2: w, y2: h)
        let scale = min(1, Double(maxSide) / Double(max(rect.width, rect.height)))
        let dw = max(1, Int(Double(rect.width) * scale)), dh = max(1, Int(Double(rect.height) * scale))
        // CoreImage has a bottom-left origin
        let ciRect = CGRect(x: rect.x1, y: h - rect.y2, width: rect.width, height: rect.height)
        let image = CIImage(cvPixelBuffer: pb).cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(dw) / ciRect.width, y: CGFloat(dh) / ciRect.height))
        let key = "\(dw)x\(dh)"
        if outputs[key] == nil {
            var out: CVPixelBuffer?
            CVPixelBufferCreate(nil, dw, dh, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &out)
            outputs[key] = out
        }
        guard let out = outputs[key] else { return nil }
        context.render(image, to: out, bounds: CGRect(x: 0, y: 0, width: dw, height: dh), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return try? ImageFrame(pixelBuffer: out)  // copies, so `out` can be reused
    }
}

/// Encodes a buffered frame to HEIC (JPEG fallback) for `BufferedFrameCapturer`.
public final class StillEncoder {
    private let context = CIContext()
    public let quality: Double
    public let preferHEIC: Bool

    public init(quality: Double = 0.9, preferHEIC: Bool = true) {
        self.quality = quality
        self.preferHEIC = preferHEIC
    }

    public func encode(_ frame: PixelBufferFrame) throws -> CapturedImage {
        let image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let options: [CIImageRepresentationOption: Any] = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        if preferHEIC, let data = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: options) {
            return CapturedImage(data: data, fileExtension: "heic", timestamp: frame.timestamp, width: frame.width, height: frame.height)
        }
        guard let data = context.jpegRepresentation(of: image, colorSpace: space, options: options) else {
            throw CaptureError.encodingFailed("CoreImage could not encode \(frame.width)x\(frame.height)")
        }
        return CapturedImage(data: data, fileExtension: "jpg", timestamp: frame.timestamp, width: frame.width, height: frame.height)
    }
}
#endif
