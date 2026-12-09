#if canImport(SwiftUI) && os(iOS)
import AppState
import AVFoundation
import Camera
import Capture
import Moments
import SwiftUI
import Trigger
import UIKit

/// Live camera picture (AVCaptureVideoPreviewLayer) — aspect-fit, so normalized overlays line up.
public struct CameraPreview: UIViewRepresentable {
    public let session: AVCaptureSession?

    public init(session: AVCaptureSession?) {
        self.session = session
    }

    public final class PreviewView: UIView {
        override public class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    public func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.backgroundColor = .black
        v.previewLayer.videoGravity = .resizeAspect
        v.previewLayer.session = session
        return v
    }

    public func updateUIView(_ v: PreviewView, context: Context) {
        if v.previewLayer.session !== session { v.previewLayer.session = session }
    }
}

/// Frame of a 16:9 picture fitted into `size` (where the aspect-fit preview actually draws).
func fittedRect(in size: CGSize, aspect: CGFloat = 16.0 / 9.0) -> CGRect {
    let w = min(size.width, size.height * aspect)
    let h = w / aspect
    return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
}

/// Court polygon / hoop ROI / detected players over the preview, in normalized picture coordinates.
struct OverlayLayer: View {
    var court: CourtArea?
    var roi: BoundingBox?
    var people: [CGRect] = []

    var body: some View {
        GeometryReader { geo in
            let r = fittedRect(in: geo.size)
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
                ForEach(Array(people.enumerated()), id: \.offset) { _, b in
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(.white.opacity(0.8), lineWidth: 1)
                        .frame(width: b.width * r.width, height: b.height * r.height)
                        .offset(x: r.minX + b.minX * r.width, y: r.minY + b.minY * r.height)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The game screen: live picture, court/ROI, photo counter, trigger/cooldown indicator, heat/battery,
/// clear messages for camera/permission/storage problems, and a dimmed low-power mode.
public struct LivePreviewScreen: View {
    @ObservedObject var vm: GameViewModel
    @State private var confirmFinish = false

    public init(vm: GameViewModel) {
        self.vm = vm
    }

    private var dimmed: Bool {
        if case .running(true) = vm.flow.phase { return true }
        return false
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if dimmed {
                DimmedGameView(vm: vm)
            } else {
                CameraPreview(session: vm.activeCaptureSession).ignoresSafeArea()
                OverlayLayer(court: vm.mode == .players ? vm.settings.court : nil,
                             roi: vm.mode == .hoop ? vm.advanced.roi : nil)
                    .ignoresSafeArea()
                VStack(spacing: 10) {
                    statusBar
                    if let banner = vm.banner { BannerView(error: banner) { vm.dismissBanner() } }
                    Spacer()
                    bottomBar
                }
                .padding()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { vm.userInteracted() }
        .environment(\.layoutDirection, .rightToLeft)
        .statusBarHidden(dimmed)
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
                .accessibilityLabel("\(vm.telemetry.photosSaved) תמונות צולמו")
            Chip(text: vm.triggerState.label, symbol: triggerSymbol, tint: triggerTint)
            Spacer()
            if case .recording = vm.recording { Chip(text: "REC", symbol: "record.circle", tint: .red) }
            ThermalChip(level: vm.telemetry.device.thermal)
            BatteryChip(status: vm.telemetry.device)
            if let load = vm.load, load.level != .normal {
                Chip(text: load.level.label, symbol: "leaf", tint: .green)
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            Text(elapsed).font(.title3.monospacedDigit()).foregroundStyle(.white)
            if let free = vm.telemetry.usableStorageBytes {
                Text("\(free / 1_000_000_000) GB פנויים").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            Button(role: .destructive) { confirmFinish = true } label: {
                Label("סיים משחק", systemImage: "stop.circle.fill").font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var elapsed: String {
        let s = Int(vm.telemetry.elapsed)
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
#endif
