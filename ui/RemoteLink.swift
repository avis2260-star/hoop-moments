#if canImport(MultipeerConnectivity) && os(iOS)
import AppState
import Foundation
import MultipeerConnectivity
import UIKit

/// The camera phone during a game: visible to remotes nearby; only one that sends the code connects.
final class RemoteHost: NSObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate {
    static let service = "hoop-remote"
    let code: String
    var onCommand: ((RemoteMessage) -> Void)?
    var onPeersChanged: ((Int) -> Void)?
    private let peer = MCPeerID(displayName: UIDevice.current.name)
    private lazy var session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
    private lazy var advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: nil, serviceType: Self.service)

    init(code: String) {
        self.code = code
        super.init()
    }

    func start() {
        session.delegate = self
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
    }

    func stop() {
        advertiser.stopAdvertisingPeer()
        session.disconnect()
    }

    func send(_ message: RemoteMessage) {
        guard !session.connectedPeers.isEmpty, let data = try? message.encoded() else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: .reliable)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let ok = RemoteCode.accepts(context, code: code)
        invitationHandler(ok, ok ? session : nil)
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let m = try? RemoteMessage.decode(data) else { return }
        DispatchQueue.main.async { self.onCommand?(m) }
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let n = session.connectedPeers.count
        DispatchQueue.main.async { self.onPeersChanged?(n) }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?,
                 withError error: Error?) {}
}

/// The second phone: finds camera phones nearby, connects with the code, sends commands, shows the status.
final class RemoteClient: NSObject, ObservableObject, MCSessionDelegate, MCNearbyServiceBrowserDelegate {
    enum State: Equatable { case searching, connecting, connected, refused }

    @Published private(set) var cameras: [MCPeerID] = []
    @Published private(set) var state: State = .searching
    @Published private(set) var status: RemoteStatus?
    private let peer = MCPeerID(displayName: UIDevice.current.name)
    private lazy var session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
    private lazy var browser = MCNearbyServiceBrowser(peer: peer, serviceType: RemoteHost.service)

    func start() {
        session.delegate = self
        browser.delegate = self
        browser.startBrowsingForPeers()
    }

    func stop() {
        browser.stopBrowsingForPeers()
        session.disconnect()
    }

    func connect(to camera: MCPeerID, code: String) {
        state = .connecting
        browser.invitePeer(camera, to: session, withContext: Data(code.utf8), timeout: 10)
    }

    func send(_ message: RemoteMessage) {
        guard !session.connectedPeers.isEmpty, let data = try? message.encoded() else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: .reliable)
    }

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async { if !self.cameras.contains(peerID) { self.cameras.append(peerID) } }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { self.cameras.removeAll { $0 == peerID } }
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            switch state {
            case .connected: self.state = .connected
            case .connecting: self.state = .connecting
            case .notConnected:
                // a refused invitation (wrong code) or a lost connection
                self.state = self.state == .connecting ? .refused : .searching
                self.status = nil
            @unknown default: break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard case let .status(s)? = try? RemoteMessage.decode(data) else { return }
        DispatchQueue.main.async { self.status = s }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?,
                 withError error: Error?) {}
}
#endif
