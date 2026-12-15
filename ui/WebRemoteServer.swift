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
    private var _logic: HTTPHandling
    private let logicLock = NSLock()
    var logic: HTTPHandling {
        logicLock.lock(); defer { logicLock.unlock() }
        return _logic
    }

    /// Serve something else on the same address (setup page → game remote).
    func setLogic(_ l: HTTPHandling) {
        logicLock.lock(); _logic = l; logicLock.unlock()
        // open live pictures belong to the old page: close them, the new page opens its own
        queue.async { [weak self] in
            self?.streams.values.forEach { $0.cancel() }
            self?.streams = [:]
        }
    }
    private(set) var port: UInt16 = 0
    private var listener: NWListener?
    /// Open live-picture connections (at most a few: each one is a JPEG push loop).
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    private static let maxStreams = 3
    private let queue = DispatchQueue(label: "web.remote")

    init(logic: HTTPHandling) {
        _logic = logic
    }

    enum State: Equatable { case starting, ready(UInt16), problem(String) }

    /// Port 8080 if free, otherwise any port. `update` on the main queue whenever the state changes.
    func start(_ update: @escaping (State) -> Void) {
        let listener = (try? NWListener(using: .tcp, on: 8080)) ?? (try? NWListener(using: .tcp))
        guard let listener else { return update(.problem("לא ניתן לפתוח את השרת")) }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.stateUpdateHandler = { [weak self] state in
            let s: State
            switch state {
            case .ready:
                let p = listener.port?.rawValue ?? 0
                self?.port = p
                s = .ready(p)
            case let .waiting(e):
                s = .problem("ממתין לרשת (\(e.localizedDescription)). אם ביקשו אישור 'רשת מקומית', צריך לאשר: הגדרות ← פרטיות ← רשת מקומית ← רגעים.")
            case let .failed(e):
                s = .problem("השרת נכשל: \(e.localizedDescription)")
            default:
                return
            }
            DispatchQueue.main.async { update(s) }
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            self?.streams.values.forEach { $0.cancel() }
            self?.streams = [:]
        }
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
                if let source = self.logic.stream(request) {
                    return self.startStream(c, source: source)
                }
                let response = self.logic.handle(request)
                c.send(content: response.serialized(), completion: .contentProcessed { _ in c.cancel() })
            } else if done || error != nil || buffer.count > 16_384 {
                c.cancel()
            } else {
                self.receive(c, buffer: buffer)
            }
        }
    }

    // MARK: - Live picture (MJPEG)

    /// `multipart/x-mixed-replace`: one long response, a new JPEG part whenever the picture changes.
    /// Browsers show it in a plain <img>, with no new connection per frame.
    private func startStream(_ c: NWConnection, source: @escaping () -> Data?) {
        guard listener != nil, streams.count < Self.maxStreams else {
            let busy = HTTPResponse(status: 429, body: Data("busy".utf8))
            return c.send(content: busy.serialized(), completion: .contentProcessed { _ in c.cancel() })
        }
        let id = ObjectIdentifier(c)
        streams[id] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.streams[id] = nil
            default: break
            }
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\n"
            + "Cache-Control: no-store\r\nPragma: no-cache\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.endStream(c); return }
            self?.push(c, source: source, last: nil)
        })
    }

    private func push(_ c: NWConnection, source: @escaping () -> Data?, last: Data?) {
        guard listener != nil, streams[ObjectIdentifier(c)] != nil else { return endStream(c) }
        guard let jpeg = source(), jpeg != last else {
            queue.asyncAfter(deadline: .now() + 0.025) { [weak self] in self?.push(c, source: source, last: last) }
            return
        }
        var part = Data("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
        part.append(jpeg)
        part.append(Data("\r\n".utf8))
        // the next frame goes only after this one left: a slow phone gets fewer frames, never a backlog
        c.send(content: part, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.endStream(c); return }
            self?.push(c, source: source, last: jpeg)
        })
    }

    private func endStream(_ c: NWConnection) {
        streams[ObjectIdentifier(c)] = nil
        c.cancel()
    }

    /// The phone's local address: on Wi-Fi (en*), or as a hotspot itself (bridge*). Private IPv4 only
    /// (not the mobile network, not 169.254 "no network" addresses).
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
        func usable(_ ip: String) -> Bool {
            let p = ip.split(separator: ".").compactMap { Int($0) }
            guard p.count == 4 else { return false }
            return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
        }
        let candidates = found.filter { ($0.key.hasPrefix("en") || $0.key.hasPrefix("bridge")) && usable($0.value) }
        return candidates["en0"] ?? candidates.sorted { $0.key < $1.key }.first?.value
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
    private let maxSide: CGFloat
    private let quality: Double
    private let minInterval: TimeInterval
    private var lastStart: TimeInterval = -.infinity

    /// 640 px for the remote's live view; the marking page asks for more pixels (the scoreboard digits).
    /// Up to `1 / minInterval` pictures a second (12 by default: smooth on the remote, light on the
    /// camera phone's battery and heat).
    init(maxSide: CGFloat = 640, quality: Double = 0.5, minInterval: TimeInterval = 1.0 / 12) {
        self.maxSide = maxSide
        self.quality = quality
        self.minInterval = minInterval
    }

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
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if busy || now - lastStart < minInterval { lock.unlock(); return }
        busy = true
        lastStart = now
        lock.unlock()
        let image = CIImage(cvPixelBuffer: buffer)
        queue.async { [weak self] in
            guard let self else { return }
            let scale = min(1, self.maxSide / max(image.extent.width, image.extent.height, 1))
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let data = self.context.jpegRepresentation(of: small, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                                       options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): self.quality])
            self.lock.lock()
            if let data { self.latest = data }
            self.busy = false
            self.lock.unlock()
        }
    }
}
#endif
