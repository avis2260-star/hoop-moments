#if canImport(CoreVideo)
import CoreVideo
import Foundation
import Trigger

extension ImageFrame {
    /// Copy a camera `CVPixelBuffer` into an `ImageFrame`.
    /// * `kCVPixelFormatType_32BGRA` -> `.bgra8` (recommended capture setting: colour is needed by the detector)
    /// * 420 bi-planar (video/full range) -> `.gray8` from the luma plane (motion gate only)
    public init(pixelBuffer: CVPixelBuffer) throws {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        switch format {
        case kCVPixelFormatType_32BGRA:
            let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                throw ImageFrameError.invalidDimensions(width: w, height: h)
            }
            try self.init(width: w, height: h, format: .bgra8,
                          pixels: Self.copyRows(base, rowBytes: w * 4, height: h, stride: CVPixelBufferGetBytesPerRow(pixelBuffer)))

        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0), h = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
                throw ImageFrameError.invalidDimensions(width: w, height: h)
            }
            try self.init(width: w, height: h, format: .gray8,
                          pixels: Self.copyRows(base, rowBytes: w, height: h, stride: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)))

        default:
            throw ImageFrameError.unsupportedPixelFormat(format)
        }
    }

    private static func copyRows(_ base: UnsafeMutableRawPointer, rowBytes: Int, height: Int, stride: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: rowBytes * height)
        out.withUnsafeMutableBytes { dst in
            for row in 0..<height {
                dst.baseAddress!.advanced(by: row * rowBytes).copyMemory(from: base.advanced(by: row * stride), byteCount: rowBytes)
            }
        }
        return out
    }

    /// A BGRA `CVPixelBuffer` with this frame's content (input for Vision / CoreML).
    public func makePixelBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw ImageFrameError.invalidDimensions(width: width, height: height) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw ImageFrameError.invalidDimensions(width: width, height: height) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        pixels.withUnsafeBytes { src in
            for row in 0..<height {
                let dst = base.advanced(by: row * stride)
                switch format {
                case .bgra8:
                    dst.copyMemory(from: src.baseAddress!.advanced(by: row * width * 4), byteCount: width * 4)
                case .gray8:
                    let d = dst.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width {
                        let v = src[row * width + x]
                        d[x * 4] = v; d[x * 4 + 1] = v; d[x * 4 + 2] = v; d[x * 4 + 3] = 255
                    }
                }
            }
        }
        return buffer
    }
}
#endif
