#if canImport(Network) && os(iOS)
import AppState
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import UIKit

/// The browser remote's network side: a tiny HTTP/1.1 server on the local network (one request per
/// connection). Routes and the code check live in `WebRemoteLogic`.
final class WebRemoteServer {
    let logic: WebRemoteLogic
    private(set) var port: UInt16 = 0
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "web.remote")

    init(logic: WebRemoteLogic) {
        self.logic = logic
    }

    /// Port 8080 if free, otherwise any port. `ready` on the main queue with the port, or nil.
    func start(_ ready: @escaping (UInt16?) -> Void) {
        let listener = (try? NWListener(using: .tcp, on: 8080)) ?? (try? NWListener(using: .tcp))
        guard let listener else { return ready(nil) }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let p = listener.port?.rawValue ?? 0
                self?.port = p
                DispatchQueue.main.async { ready(p) }
            case .failed:
                DispatchQueue.main.async { ready(nil) }
            default: break
            }
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return c.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = HTTPRequest.parse(buffer) {
                let response = self.logic.handle(request)
                c.send(content: response.serialized(), completion: .contentProcessed { _ in c.cancel() })
            } else if done || error != nil || buffer.count > 16_384 {
                c.cancel()
            } else {
                self.receive(c, buffer: buffer)
            }
        }
    }

    /// The phone's address on Wi-Fi (en0), or as a hotspot (bridge*).
    static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: p.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found[name] = String(cString: host)
            }
        }
        return found["en0"] ?? found.first { $0.key.hasPrefix("bridge") }?.value
    }

    /// QR code image for the page address.
    static func qrCode(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Small JPEGs of the live picture for the browser (only while someone watches, one at a time).
final class FrameJPEGEncoder {
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let queue = DispatchQueue(label: "web.remote.jpeg", qos: .utility)
    private let lock = NSLock()
    private var busy = false
    private var latest: Data?

    var jpeg: Data? {
        lock.lock(); defer { lock.unlock() }
        return latest
    }

    func clear() {
        lock.lock()
        latest = nil
        lock.unlock()
    }

    func encode(_ buffer: CVPixelBuffer) {
        lock.lock()
        if busy { lock.unlock(); return }
        busy = true
        lock.unlock()
        let image = CIImage(cvPixelBuffer: buffer)
        queue.async { [weak self] in
            guard let self else { return }
            let scale = 640 / max(image.extent.width, 1)
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let data = self.context.jpegRepresentation(of: small, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                                       options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.5])
            self.lock.lock()
            if let data { self.latest = data }
            self.busy = false
            self.lock.unlock()
        }
    }
}
#endif
