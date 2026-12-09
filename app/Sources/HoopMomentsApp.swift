import AppUI
import SwiftUI

@main
struct HoopMomentsApp: App {
    // per-screen orientation: portrait home/results, landscape camera setup and game
    @UIApplicationDelegateAdaptor(AppOrientation.Delegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
