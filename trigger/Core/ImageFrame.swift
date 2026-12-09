import Foundation

/// Pixel layouts understood by the trigger layer.
/// `.bgra8` matches `kCVPixelFormatType_32BGRA` (the usual AVCaptureVideoDataOutput setting);
/// `.gray8` matches the luma plane of the 420 bi-planar formats.
public enum PixelFormat: String, Sendable {
    case gray8
    case bgra8

    public var bytesPerPixel: Int { self == .gray8 ? 1 : 4 }
}

public enum ImageFrameError: Error, Equatable, CustomStringConvertible {
    case invalidDimensions(width: Int, height: Int)
    case bufferSizeMismatch(expected: Int, actual: Int)
    case unsupportedPixelFormat(UInt32)

    public var description: String {
        switch self {
        case let .invalidDimensions(w, h): return "invalid frame size \(w)x\(h)"
        case let .bufferSizeMismatch(e, a): return "pixel buffer has \(a) bytes, expected \(e)"
        case let .unsupportedPixelFormat(f): return "unsupported pixel format 0x\(String(f, radix: 16))"
        }
    }
}

public struct BGRColor: Equatable, Sendable {
    public var b: UInt8
    public var g: UInt8
    public var r: UInt8

    public init(b: UInt8, g: UInt8, r: UInt8) {
        self.b = b
        self.g = g
        self.r = r
    }

    public static func gray(_ v: UInt8) -> BGRColor { BGRColor(b: v, g: v, r: v) }

    /// ITU-R BT.601 luma, same integer weights as OpenCV's BGR2GRAY.
    public var luma: UInt8 {
        UInt8((Int(r) * 4899 + Int(g) * 9617 + Int(b) * 1868 + 8192) >> 14)
    }
}

/// A decoded video frame: tightly packed rows, top-left origin.
/// Camera adapters (TriggerApple) convert `CVPixelBuffer`s into this; tests build it directly.
public struct ImageFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let format: PixelFormat
    public var pixels: [UInt8]

    public init(width: Int, height: Int, format: PixelFormat, pixels: [UInt8]) throws {
        guard width > 0, height > 0 else { throw ImageFrameError.invalidDimensions(width: width, height: height) }
        let expected = width * height * format.bytesPerPixel
        guard pixels.count == expected else {
            throw ImageFrameError.bufferSizeMismatch(expected: expected, actual: pixels.count)
        }
        self.width = width
        self.height = height
        self.format = format
        self.pixels = pixels
    }

    /// Uniformly filled frame.
    public init(width: Int, height: Int, color: BGRColor, format: PixelFormat = .bgra8) {
        precondition(width > 0 && height > 0, "frame must not be empty")
        self.width = width
        self.height = height
        self.format = format
        switch format {
        case .gray8:
            pixels = [UInt8](repeating: color.luma, count: width * height)
        case .bgra8:
            var px = [UInt8](repeating: 255, count: width * height * 4)
            var i = 0
            while i < px.count {
                px[i] = color.b
                px[i + 1] = color.g
                px[i + 2] = color.r
                i += 4
            }
            pixels = px
        }
    }

    public var bytesPerRow: Int { width * format.bytesPerPixel }

    public func color(x: Int, y: Int) -> BGRColor {
        let o = (y * width + x) * format.bytesPerPixel
        if format == .gray8 { return .gray(pixels[o]) }
        return BGRColor(b: pixels[o], g: pixels[o + 1], r: pixels[o + 2])
    }

    /// Crop to `rect` (clamped to the frame). Returns nil when the clamped rect is empty.
    public func cropped(to rect: PixelRect) -> ImageFrame? {
        let r = rect.clamped(width: width, height: height)
        guard !r.isEmpty else { return nil }
        if r == PixelRect(x1: 0, y1: 0, x2: width, y2: height) { return self }
        let bpp = format.bytesPerPixel
        var out = [UInt8]()
        out.reserveCapacity(r.width * r.height * bpp)
        for row in r.y1..<r.y2 {
            let start = (row * width + r.x1) * bpp
            out.append(contentsOf: pixels[start..<(start + r.width * bpp)])
        }
        return try? ImageFrame(width: r.width, height: r.height, format: format, pixels: out)
    }

    /// Area-average resize (downscaling); nearest-neighbour when upscaling.
    public func resized(width dw: Int, height dh: Int) -> ImageFrame {
        if dw == width && dh == height { return self }
        let out = ImageOps.resizeArea(
            pixels, width: width, height: height, channels: format.bytesPerPixel, toWidth: dw, toHeight: dh
        )
        // swiftlint:disable:next force_try
        return try! ImageFrame(width: dw, height: dh, format: format, pixels: out)
    }

    /// Single-pass grey + area downscale — the motion gate's preprocessing.
    public func lumaResized(width dw: Int, height dh: Int) -> [UInt8] {
        ImageOps.lumaResizeArea(self, toWidth: dw, toHeight: dh)
    }
}
