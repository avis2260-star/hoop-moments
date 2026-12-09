#if canImport(SwiftUI) && os(iOS)
import Camera
import SwiftUI
import UIKit

/// Per-screen orientation: home, settings and results in portrait; camera setup and the game in landscape.
/// The app target installs `AppOrientation.Delegate` (UIApplicationDelegateAdaptor) so iOS asks us.
public enum AppOrientation {
    public static private(set) var mask: UIInterfaceOrientationMask = .portrait

    public final class Delegate: NSObject, UIApplicationDelegate {
        public func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
            AppOrientation.mask
        }
    }

    static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// Allows only `new` and rotates there if needed.
    public static func lock(_ new: UIInterfaceOrientationMask) {
        guard new != mask else { return }
        mask = new
        guard let scene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: new)) { _ in }
    }

    public static var interface: UIInterfaceOrientation { scene?.interfaceOrientation ?? .portrait }

    /// Landscape side the phone is in now (for the camera), right when unknown/portrait.
    public static var captureOrientation: CaptureOrientation {
        interface == .landscapeLeft ? .landscapeLeft : .landscapeRight
    }

    /// Keep the game on the side the tripod is set up on: no flipping mid-game.
    public static func lockCurrentLandscapeSide() {
        lock(interface == .landscapeLeft ? .landscapeLeft : .landscapeRight)
    }
}

extension View {
    /// Locks the interface orientation while this screen is shown.
    func orientation(_ mask: UIInterfaceOrientationMask) -> some View {
        onAppear { AppOrientation.lock(mask) }
    }
}
#endif
