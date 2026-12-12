import Foundation

/// Messages between the camera phone and a remote (another phone with the app), over the local network.
public enum RemoteMessage: Codable, Equatable {
    /// Camera → remote, every couple of seconds.
    case status(RemoteStatus)
    /// Remote → camera.
    case mark
    case pause
    case resume
    case finish
    /// The teams changed ends (half-time): baskets now count at the other hoop.
    case swap

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public static func decode(_ data: Data) throws -> RemoteMessage { try JSONDecoder().decode(RemoteMessage.self, from: data) }
}

public struct RemoteStatus: Codable, Equatable {
    public var photos: Int
    public var elapsed: Double
    public var paused: Bool
    public var battery: Double?
    public var hot: Bool
    public var marks: Int
    public var finishing: Bool

    public init(photos: Int, elapsed: Double, paused: Bool, battery: Double?, hot: Bool, marks: Int, finishing: Bool = false) {
        self.photos = photos
        self.elapsed = elapsed
        self.paused = paused
        self.battery = battery
        self.hot = hot
        self.marks = marks
        self.finishing = finishing
    }
}

/// The 4-digit code shown on the camera phone: only a remote that knows it can connect.
public enum RemoteCode {
    public static func make<G: RandomNumberGenerator>(using g: inout G) -> String {
        String(format: "%04d", Int.random(in: 0...9999, using: &g))
    }

    public static func make() -> String {
        var g = SystemRandomNumberGenerator()
        return make(using: &g)
    }

    /// The invitation carries the code; anything else is refused.
    public static func accepts(_ context: Data?, code: String) -> Bool {
        guard let context, let sent = String(data: context, encoding: .utf8) else { return false }
        return sent.trimmingCharacters(in: .whitespacesAndNewlines) == code
    }
}
