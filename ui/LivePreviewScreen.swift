#if canImport(SwiftUI) && os(iOS)
import AppState
import AVFoundation
import Camera
import Capture
import Moments
import SwiftUI
import Trigger
import UIKit

/// Live camera picture (AVCaptureVideoPreviewLayer). `fill` = whole screen (edges of the 16:9 picture
/// cropped, the default); otherwise the whole picture with bars (marking the court).
/// The picture is rotated with the interface; `onOrientation` reports landscape-side changes.
/// Shows the VM's single preview view. Its session is attached by the view model only while the camera
/// is stopped: attaching or detaching a *running* session blocks the main thread for seconds.
public struct CameraPreview: UIViewRepresentable {
    public let view: PreviewView
    public var fill: Bool
    public var onOrientation: ((UIInterfaceOrientation) -> Void)?

    public init(view: PreviewView, fill: Bool = true, onOrientation: ((UIInterfaceOrientation) -> Void)? = nil) {
        self.view = view
        self.fill = fill
        self.onOrientation = onOrientation
    }

    public final class PreviewView: UIView {
        public convenience init() { self.init(frame: .zero) }
        override public class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onOrientation: ((UIInterfaceOrientation) -> Void)?
        private var lastOrientation: UIInterfaceOrientation?

        override public func layoutSubviews() {
            super.layoutSubviews()
            updateRotation()
        }

        func updateRotation() {
            guard let o = window?.windowScene?.interfaceOrientation, o != .unknown else { return }
            if let c = previewLayer.connection {
                let angle: CGFloat
                switch o {
                case .landscapeRight: angle = 0
                case .landscapeLeft: angle = 180
                case .portraitUpsideDown: angle = 270
                default: angle = 90
                }
                if #available(iOS 17.0, *) {
                    if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
                } else if c.isVideoOrientationSupported {
                    c.videoOrientation = AVCaptureVideoOrientation(rawValue: o.rawValue) ?? .landscapeRight
                }
            }
            if o != lastOrientation {
                lastOrientation = o
                onOrientation?(o)
            }
        }
    }

    public func makeUIView(context: Context) -> PreviewView {
        let v = view
        v.backgroundColor = .black
        v.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        v.onOrientation = onOrientation
        return v
    }

    public func updateUIView(_ v: PreviewView, context: Context) {
        v.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        v.onOrientation = onOrientation
        v.updateRotation()
    }
}

/// Where the 16:9 camera picture is drawn inside `size`: aspect-fill (may extend past the screen) or fit.
func pictureRect(in size: CGSize, fill: Bool = true, aspect: CGFloat = 16.0 / 9.0) -> CGRect {
    var w = size.width, h = size.width / aspect
    if fill ? h < size.height : h > size.height {
        h = size.height
        w = h * aspect
    }
    return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
}

/// Court polygon / hoop ROI / detected players over the preview, in normalized picture coordinates.
struct OverlayLayer: View {
    var court: CourtArea?
    var roi: BoundingBox?
    var people: [PreviewPerson] = []
    var fill = true
    var hoop: HoopMark?
    var hoop2: HoopMark?
    var scoreboard: ScoreboardMark?

    var body: some View {
        GeometryReader { geo in
            let r = pictureRect(in: geo.size, fill: fill)
            ZStack(alignment: .topLeading) {
                if let court, court.corners.count >= 3 {
                    Path { p in
                        p.addLines(court.corners.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) })
                        p.closeSubpath()
                    }
                    .stroke(.green, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                }
                if let roi {
                    Rectangle()
                        .stroke(.yellow, lineWidth: 2)
                        .frame(width: roi.width * r.width, height: roi.height * r.height)
                        .offset(x: r.minX + roi.x * r.width, y: r.minY + roi.y * r.height)
                }
                // ① the hoop we attack first (orange), ② the other one (cyan)
                ForEach(Array([(hoop, Color.orange, "1"), (hoop2, Color.cyan, "2")].enumerated()), id: \.offset) { _, item in
                    if let h = item.0 {
                        let d = h.width * r.width
                        Ellipse()
                            .stroke(item.1, lineWidth: 3)
                            .frame(width: d, height: d * 0.4)
                            .overlay(alignment: .top) {
                                Text(item.2).font(.caption2.bold()).foregroundStyle(.black).padding(.horizontal, 3)
                                    .background(item.1, in: Capsule()).offset(y: -16)
                            }
                            .position(x: r.minX + h.center.x * r.width, y: r.minY + h.center.y * r.height)
                    }
                }
                if let scoreboard {
                    let boxes: [(BoundingBox, String, Color)] = [(scoreboard.ours, "שלנו", .green), (scoreboard.theirs, "שלהם", .red)]
                    ForEach(0..<2, id: \.self) { i in
                        let box = boxes[i].0, label = boxes[i].1, color = boxes[i].2
                        if box.width > 0 {
                        Rectangle()
                            .stroke(color, lineWidth: 2)
                            .frame(width: box.width * r.width, height: box.height * r.height)
                            .overlay(alignment: .top) {
                                Text(label).font(.caption2.bold()).foregroundStyle(.white).padding(2)
                                    .background(color).offset(y: -16)
                            }
                            .offset(x: r.minX + box.x * r.width, y: r.minY + box.y * r.height)
                        }
                    }
                }
                ForEach(Array(people.enumerated()), id: \.offset) { _, p in
                    let b = p.rect
                    let color: Color = p.team == true ? .green : p.team == false ? .gray : .white
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(color.opacity(0.9), lineWidth: p.team == true ? 2.5 : 1)
                        .frame(width: b.width * r.width, height: b.height * r.height)
                        .offset(x: r.minX + b.minX * r.width, y: r.minY + b.minY * r.height)
                    if let n = p.number {
                        Text("\(n)").font(.caption.bold().monospacedDigit()).foregroundStyle(.black)
                            .padding(.horizontal, 5).background(.green, in: Capsule())
                            .offset(x: r.minX + b.minX * r.width, y: r.minY + b.minY * r.height - 18)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        // picture coordinates are physical: never mirror them for right-to-left text
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The game screen: live picture, court/ROI, photo counter, trigger/cooldown indicator, heat/battery,
/// clear messages for camera/permission/storage problems, and a dimmed low-power mode.
public struct LivePreviewScreen: View {
    @ObservedObject var vm: GameViewModel
    @State private var confirmFinish = false
    @State private var confirmSwap = false
    @State private var shutter = 0.0
    @State private var showRemoteQR = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(vm: GameViewModel) {
        self.vm = vm
    }

    private var dimmed: Bool {
        if case .running(true) = vm.flow.phase { return true }
        return false
    }

    public var body: some View {
        ZStack {
            // the camera picture is drawn by RootView behind this screen (one preview for setup and game)
            if dimmed {
                Color.black.ignoresSafeArea()
                DimmedGameView(vm: vm)
            } else {
                OverlayLayer(court: vm.mode == .players ? vm.settings.court : nil,
                             roi: vm.mode == .hoop ? vm.advanced.roi : nil,
                             hoop: vm.mode == .players ? vm.settings.hoop : nil,
                             hoop2: vm.mode == .players ? vm.settings.hoop2 : nil)
                    .ignoresSafeArea()
                VStack(spacing: 10) {
                    statusBar
                    if let banner = vm.banner { BannerView(error: banner) { vm.dismissBanner() } }
                    Spacer()
                    bottomBar
                }
                .padding()
                // shutter: the screen edge flashes briefly on every saved photo
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(.white, lineWidth: 6)
                    .opacity(shutter)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: vm.telemetry.photosSaved) { _ in
            guard !reduceMotion else { return }
            shutter = 0.9
            withAnimation(.easeOut(duration: 0.45)) { shutter = 0 }
        }
        .contentShape(Rectangle())
        .onTapGesture { vm.userInteracted() }
        .environment(\.layoutDirection, .rightToLeft)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            AppOrientation.lockCurrentLandscapeSide()
            vm.gameScreenShown()
        }
        .sheet(isPresented: $showRemoteQR) { RemoteQRSheet(vm: vm) }
        .confirmationDialog("לסיים את הצילום?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("סיים ובחר את הרגעים", role: .destructive) { vm.finishGame() }
            Button("המשך לצלם", role: .cancel) {}
        } message: {
            Text("האפליקציה תבחר את \(vm.settings.photoCount) הרגעים הטובים ותמחק את השאר.")
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Chip(text: "\(vm.telemetry.photosSaved)", symbol: "photo.on.rectangle", tint: .orange)
                .contentTransition(.numericText())
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: vm.telemetry.photosSaved)
                .accessibilityLabel("\(vm.telemetry.photosSaved) תמונות צולמו")
            Chip(text: vm.triggerState.label, symbol: triggerSymbol, tint: triggerTint)
            Spacer()
            if case .recording = vm.recording { Chip(text: "REC", symbol: "record.circle", tint: .red) }
            if vm.trial { Chip(text: "בדיקה · 2 דק׳", symbol: "stopwatch", tint: .yellow) }
            if let code = vm.remoteCode {
                Button { showRemoteQR = true } label: {
                    Chip(text: vm.remotesConnected > 0 ? "שלט מחובר" : "שלט · \(code)",
                         symbol: "qrcode", tint: vm.remotesConnected > 0 ? .green : .white)
                }
                .accessibilityLabel("שלט רחוק: קוד \(code). לחיצה מציגה קוד QR")
            }
            if vm.userPaused { Chip(text: "בהפסקה", symbol: "pause.circle.fill", tint: .yellow) }
            ThermalChip(level: vm.telemetry.device.thermal)
            BatteryChip(status: vm.telemetry.device)
            if let load = vm.load, load.level != .normal {
                Chip(text: load.level.label, symbol: "leaf", tint: .green)
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            // ticks every second from the moment the camera really started
            TimelineView(.periodic(from: vm.gameStartedAt ?? Date(), by: 1)) { context in
                Text(Self.clock(vm.gameStartedAt.map { context.date.timeIntervalSince($0) } ?? 0))
                    .font(.title3.monospacedDigit()).foregroundStyle(.white)
            }
            if let free = vm.telemetry.usableStorageBytes {
                Text("\(free / 1_000_000_000) GB פנויים").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            Button { vm.markMoment() } label: {
                Label(vm.marks > 0 ? "סמן רגע (\(vm.marks))" : "סמן רגע", systemImage: "star.fill").font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .accessibilityHint("הרגע הזה יישמר בוודאות")
            Button { vm.setPaused(!vm.userPaused) } label: {
                Image(systemName: vm.userPaused ? "play.fill" : "pause.fill").font(.headline)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityLabel(vm.userPaused ? "המשך לחפש רגעים" : "הפסקה (פסק זמן)")
            if vm.settings.hoop2 != nil {
                Button { confirmSwap = true } label: {
                    Image(systemName: "arrow.left.arrow.right").font(.headline)
                }
                .buttonStyle(.bordered)
                .tint(vm.sideSwaps % 2 == 1 ? .cyan : .white)
                .accessibilityLabel("החלפת צד")
                .confirmationDialog("הקבוצות החליפו צד?", isPresented: $confirmSwap, titleVisibility: .visible) {
                    Button("כן, מחצית: עכשיו תוקפים לסל השני") { vm.swapSides() }
                    Button("ביטול", role: .cancel) {}
                } message: {
                    Text("אם לא לוחצים, האפליקציה מניחה החלפה באמצע המשחק.")
                }
            }
            Button(role: .destructive) { confirmFinish = true } label: {
                Label("סיים משחק", systemImage: "stop.circle.fill").font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    private var triggerSymbol: String {
        switch vm.triggerState {
        case .watching: return "eye"
        case .captured: return "camera.shutter.button"
        case .cooldown: return "hourglass"
        case .paused: return "pause.circle"
        }
    }

    private var triggerTint: Color {
        switch vm.triggerState {
        case .watching: return .blue
        case .captured: return .green
        case .cooldown: return .gray
        case .paused: return .red
        }
    }
}

/// Screen dimmed to save heat/battery: black, a few large numbers. Any tap wakes it.
struct DimmedGameView: View {
    @ObservedObject var vm: GameViewModel

    var body: some View {
        VStack(spacing: 18) {
            Text("\(vm.telemetry.photosSaved)")
                .font(.system(size: 72, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
            Text("תמונות").foregroundStyle(.white.opacity(0.4))
            HStack(spacing: 14) {
                ThermalChip(level: vm.telemetry.device.thermal)
                BatteryChip(status: vm.telemetry.device)
            }
            .opacity(0.6)
            Text("נגיעה מחזירה את התצוגה").font(.footnote).foregroundStyle(.white.opacity(0.3))
        }
        .accessibilityElement(children: .combine)
    }
}

struct Chip: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(.white)
            .background(tint.opacity(0.75), in: Capsule())
    }
}

struct ThermalChip: View {
    let level: ThermalLevel
    var body: some View {
        switch level {
        case .nominal: Chip(text: "קר", symbol: "thermometer.low", tint: .gray)
        case .fair: Chip(text: "חמים", symbol: "thermometer.medium", tint: .gray)
        case .serious: Chip(text: "חם", symbol: "thermometer.high", tint: .orange)
        case .critical: Chip(text: "חם מאוד", symbol: "thermometer.sun.fill", tint: .red)
        }
    }
}

struct BatteryChip: View {
    let status: DeviceStatus
    var body: some View {
        if let level = status.batteryLevel {
            let pct = Int((level * 100).rounded())
            Chip(text: "\(pct)%", symbol: status.charging ? "battery.100.bolt" : (pct <= 20 ? "battery.25" : "battery.75"),
                 tint: !status.charging && pct <= 20 ? .red : .gray)
        }
    }
}

/// Recoverable problem during the game: message + what to do; the game keeps running.
struct BannerView: View {
    let error: AppError
    let dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.title).font(.subheadline.bold())
                Text(error.message).font(.footnote)
                RecoveryButton(recovery: error.recovery)
            }
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }.accessibilityLabel("סגור")
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct RecoveryButton: View {
    let recovery: AppError.Recovery
    var retry: (() -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch recovery {
        case .openSettings:
            Button("פתח הגדרות") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
        case .freeSpace:
            Button("איך מפנים מקום") {
                if let url = URL(string: "App-prefs:General&path=STORAGE_MGMT") ?? URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .retry:
            if let retry { Button("נסה שוב", action: retry) }
        case .waitToCool, .none:
            EmptyView()
        }
    }
}

/// Full-screen error that stopped (or prevented) the game, with the recovery action.
public struct ErrorScreen: View {
    let error: AppError
    let retry: () -> Void
    let dismiss: () -> Void

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash").font(.system(size: 48)).foregroundStyle(.orange)
            Text(error.title).font(.title2.bold())
            Text(error.message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            RecoveryButton(recovery: error.recovery, retry: retry).buttonStyle(.borderedProminent).tint(.orange)
            Button("חזרה", action: dismiss)
        }
        .padding(32)
        .environment(\.layoutDirection, .rightToLeft)
    }
}
/// "Remote control": scan with any phone (Android too) on the same Wi-Fi / hotspot, or type the code
/// in this app on a second iPhone.
struct RemoteQRSheet: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 8) {
                if let url = vm.webRemoteURL, let qr = WebRemoteServer.qrCode(url) {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 200, height: 200)
                        .accessibilityLabel("קוד QR לשלט רחוק")
                    Text(url).font(.caption.monospaced()).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                } else {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 60)).foregroundStyle(.secondary)
                    Text("האייפון לא מחובר לרשת Wi-Fi").font(.headline)
                    if let problem = vm.webRemoteProblem {
                        Text(problem).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                    Text("1. באנדרואיד: נקודה חמה (רצוי 2.4GHz, WPA2).\n2. באייפון: הגדרות ← Wi-Fi ← בחרו את הנקודה החמה.\n3. חזרו לכאן: הקוד יופיע לבד.")
                        .font(.caption).frame(maxWidth: 230, alignment: .leading)
                    Button("רענן") { vm.refreshWebRemoteAddress() }.buttonStyle(.bordered)
                }
            }
            .onAppear { vm.refreshWebRemoteAddress() }
            VStack(alignment: .leading, spacing: 10) {
                Text("שלט רחוק").font(.title2.bold())
                if let code = vm.remoteCode {
                    Text("קוד: \(code)").font(.title.monospacedDigit().bold())
                }
                Label("כל טלפון (גם אנדרואיד): סורקים את הקוד ונפתח דף עם התמונה החיה וכפתורי סמן רגע, הפסקה וסיום.", systemImage: "qrcode.viewfinder")
                Label("החיבור הוא ב-Wi-Fi בלבד, בלי Bluetooth. שני הטלפונים צריכים להיות באותה רשת: נקודה חמה מהטלפון השני, או אותו Wi-Fi.", systemImage: "wifi")
                Label("אם האנדרואיד לא מופיע ברשימת ה-Wi-Fi באייפון: בהגדרות הנקודה החמה בוחרים 2.4GHz ו-WPA2, ומשאירים את מסך האנדרואיד דלוק. אפשרות אחרת: האייפון מפעיל נקודה חמה (צריך סים) והאנדרואיד מתחבר אליה.", systemImage: "antenna.radiowaves.left.and.right")
                Label("אייפון שני עם האפליקציה: מסך הבית ← 'שלט רחוק' ← הקוד.", systemImage: "iphone")
                Spacer()
                Button("סגור") { dismiss() }.buttonStyle(.borderedProminent).tint(.orange)
            }
            .font(.callout)
        }
        .padding(24)
        .environment(\.layoutDirection, .rightToLeft)
        .presentationDetents([.large])
    }
}
#endif
