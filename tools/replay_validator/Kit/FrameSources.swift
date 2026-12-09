import Foundation
import Trigger

public struct TimedFrame {
    public let frame: ImageFrame
    public let timestamp: TimeInterval

    public init(frame: ImageFrame, timestamp: TimeInterval) {
        self.frame = frame
        self.timestamp = timestamp
    }
}

/// A pull-based stream of frames (video file, frame folder, synthetic clip, camera recording...).
public protocol FrameSequence {
    mutating func next() throws -> TimedFrame?
}

public enum FrameSourceError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case empty(String)
    case unreadable(String)
    case unsupportedOnThisPlatform(String)

    public var description: String {
        switch self {
        case let .notFound(p): return "not found: \(p)"
        case let .empty(p): return "no frames in \(p)"
        case let .unreadable(p): return "cannot read \(p)"
        case let .unsupportedOnThisPlatform(what): return "\(what) is only available on Apple platforms"
        }
    }
}

/// Limits another sequence to `maxFrames`.
public struct PrefixFrameSequence<Base: FrameSequence>: FrameSequence {
    private var base: Base
    private var remaining: Int

    public init(_ base: Base, maxFrames: Int) {
        self.base = base
        remaining = maxFrames
    }

    public mutating func next() throws -> TimedFrame? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return try base.next()
    }
}

// MARK: - Frame folder

/// Folder of recorded frames, sorted naturally by file name, timestamps = index / fps.
/// Portable formats: binary PPM (P6, colour) and PGM (P5, grey). On Apple platforms PNG / JPEG /
/// HEIC / TIFF are decoded through ImageIO as well.
public struct FrameDirectorySequence: FrameSequence {
    public static var supportedExtensions: Set<String> {
        var exts: Set<String> = ["ppm", "pgm"]
        #if canImport(ImageIO) && canImport(CoreGraphics)
        exts.formUnion(["png", "jpg", "jpeg", "heic", "tif", "tiff", "bmp"])
        #endif
        return exts
    }

    public let files: [URL]
    public let fps: Double
    private var index = 0

    public init(directory: URL, fps: Double = 30) throws {
        precondition(fps > 0, "fps must be > 0")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw FrameSourceError.notFound(directory.path)
        }
        let all = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let exts = Self.supportedExtensions
        files = all.filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { naturalLess($0.lastPathComponent, $1.lastPathComponent) }
        guard !files.isEmpty else { throw FrameSourceError.empty(directory.path) }
        self.fps = fps
    }

    public mutating func next() throws -> TimedFrame? {
        guard index < files.count else { return nil }
        defer { index += 1 }
        return TimedFrame(frame: try readImage(files[index]), timestamp: Double(index) / fps)
    }
}

/// "frame2" < "frame10".
func naturalLess(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: [.numeric, .caseInsensitive]) == .orderedAscending
}

public func readImage(_ url: URL) throws -> ImageFrame {
    switch url.pathExtension.lowercased() {
    case "ppm", "pgm":
        return try PNM.decode(Data(contentsOf: url), source: url.path)
    default:
        #if canImport(ImageIO) && canImport(CoreGraphics)
        return try AppleImageIO.read(url)
        #else
        throw FrameSourceError.unsupportedOnThisPlatform("decoding .\(url.pathExtension)")
        #endif
    }
}

/// Minimal binary PPM/PGM codec — lets the replay tools run on any platform.
public enum PNM {
    public static func encode(_ frame: ImageFrame) -> Data {
        let header: String
        var body = [UInt8]()
        switch frame.format {
        case .gray8:
            header = "P5\n\(frame.width) \(frame.height)\n255\n"
            body = frame.pixels
        case .bgra8:
            header = "P6\n\(frame.width) \(frame.height)\n255\n"
            body.reserveCapacity(frame.width * frame.height * 3)
            var i = 0
            while i < frame.pixels.count {
                body.append(frame.pixels[i + 2]); body.append(frame.pixels[i + 1]); body.append(frame.pixels[i])
                i += 4
            }
        }
        return Data(header.utf8) + Data(body)
    }

    public static func decode(_ data: Data, source: String = "<data>") throws -> ImageFrame {
        let bytes = [UInt8](data)
        var pos = 0
        func token() throws -> String {
            while pos < bytes.count {
                if bytes[pos] == UInt8(ascii: "#") {
                    while pos < bytes.count && bytes[pos] != UInt8(ascii: "\n") { pos += 1 }
                } else if bytes[pos] == 32 || (9...13).contains(bytes[pos]) {
                    pos += 1
                } else { break }
            }
            let start = pos
            while pos < bytes.count && !(bytes[pos] == 32 || (9...13).contains(bytes[pos])) { pos += 1 }
            guard pos > start else { throw FrameSourceError.unreadable(source) }
            return String(decoding: bytes[start..<pos], as: UTF8.self)
        }
        let magic = try token()
        guard magic == "P5" || magic == "P6",
              let w = Int(try token()), let h = Int(try token()), let maxval = Int(try token()), maxval == 255 else {
            throw FrameSourceError.unreadable(source)
        }
        pos += 1  // single whitespace after maxval
        let channels = magic == "P6" ? 3 : 1
        guard w > 0, h > 0, bytes.count - pos >= w * h * channels else { throw FrameSourceError.unreadable(source) }
        if channels == 1 {
            return try ImageFrame(width: w, height: h, format: .gray8, pixels: Array(bytes[pos..<(pos + w * h)]))
        }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let s = pos + i * 3
            px[i * 4] = bytes[s + 2]; px[i * 4 + 1] = bytes[s + 1]; px[i * 4 + 2] = bytes[s]
        }
        return try ImageFrame(width: w, height: h, format: .bgra8, pixels: px)
    }
}

// MARK: - Apple-only decoders (ImageIO stills, AVFoundation video)

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO

enum AppleImageIO {
    static func read(_ url: URL) throws -> ImageFrame {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw FrameSourceError.unreadable(url.path)
        }
        return try frame(from: image)
    }

    static func frame(from image: CGImage) throws -> ImageFrame {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue  // BGRA
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw FrameSourceError.unreadable("CGImage \(w)x\(h)") }
        return try ImageFrame(width: w, height: h, format: .bgra8, pixels: px)
    }
}
#endif

#if canImport(AVFoundation) && canImport(CoreVideo)
import AVFoundation
import CoreVideo

/// Decodes a video file with `AVAssetReader` (BGRA); timestamps are the real presentation times.
public final class VideoFileSequence: FrameSequence {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    public init(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw FrameSourceError.notFound(url.path) }
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { throw FrameSourceError.empty(url.path) }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw FrameSourceError.unreadable(url.path) }
    }

    public func next() throws -> TimedFrame? {
        while let sample = output.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            return TimedFrame(frame: try Self.frame(from: pixelBuffer), timestamp: t.isFinite ? t : 0)
        }
        if reader.status == .failed { throw reader.error ?? FrameSourceError.unreadable("video") }
        return nil
    }

    private static func frame(from pixelBuffer: CVPixelBuffer) throws -> ImageFrame {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { throw FrameSourceError.unreadable("pixel buffer") }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { dst in
            for row in 0..<h {
                dst.baseAddress!.advanced(by: row * w * 4).copyMemory(from: base.advanced(by: row * stride), byteCount: w * 4)
            }
        }
        return try ImageFrame(width: w, height: h, format: .bgra8, pixels: px)
    }
}
#endif
