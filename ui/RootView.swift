#if canImport(SwiftUI) && os(iOS)
import AppState
import Moments
import SwiftUI
import UIKit

/// The app: home (portrait: settings, tips) → camera setup (landscape: live picture, framing meter)
/// → game (landscape, locked to the tripod side) → results (portrait).
public struct RootView: View {
    @StateObject private var vm: GameViewModel
    @State private var showGuide = SetupGuideView.shouldShow
    @State private var showSettings = false
    @State private var cameraSetup = false

    public init(viewModel: @autoclosure @escaping () -> GameViewModel = GameViewModel.live()) {
        _vm = StateObject(wrappedValue: viewModel())
    }

    public var body: some View {
        Group {
            switch vm.flow.phase {
            case .setup, .starting:
                if cameraSetup {
                    SetupScreen(vm: vm, showGuide: $showGuide, showSettings: $showSettings) {
                        // screen and rotation first (instant), camera shutdown afterwards in the background
                        cameraSetup = false
                        AppOrientation.lock(.portrait)
                        DispatchQueue.main.async { vm.leaveCameraSetup() }
                    }
                    .orientation(.landscape)
                } else {
                    HomeScreen(vm: vm, showGuide: $showGuide, showSettings: $showSettings) { cameraSetup = true }
                        .orientation(.portrait)
                }
            case .running:
                LivePreviewScreen(vm: vm)
            case let .finishing(progress):
                VStack(spacing: 14) {
                    ProgressView()
                    Text("בוחר את הרגעים הטובים…").font(.headline)
                    Text(progress).font(.footnote).foregroundStyle(.secondary)
                }
                .orientation(.portrait)
            case .results:
                ResultsScreen(vm: vm)
                    .orientation(.portrait)
                    .onAppear { cameraSetup = false }
            case let .failed(error):
                ErrorScreen(error: error, retry: { vm.dismissError(); cameraSetup = true }, dismiss: {
                    vm.dismissError()
                    cameraSetup = false
                })
                .orientation(.portrait)
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .sheet(isPresented: $showGuide) { SetupGuideView(settings: vm.settings) { showGuide = false } }
        .sheet(isPresented: $showSettings) { SettingsScreen(vm: vm) }
    }
}

/// Portrait start screen: what will be captured, settings, tips, and the way to the camera.
struct HomeScreen: View {
    @ObservedObject var vm: GameViewModel
    @Binding var showGuide: Bool
    @Binding var showSettings: Bool
    let continueToCamera: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("רגעים").font(.largeTitle.bold())
                        Text("הטלפון על חצובה בצד המגרש. האפליקציה בוחרת לבד את הרגעים הטובים.")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Circle().fill(Color(hex: vm.settings.subject.color) ?? .orange).frame(width: 28, height: 28)
                                .overlay(Circle().stroke(.secondary, lineWidth: 1))
                                .accessibilityLabel("צבע החולצה")
                            Text(who).font(.headline)
                        }
                        Row(symbol: "photo.on.rectangle", text: "\(vm.settings.photoCount) רגעים · \(outputText)")
                        Row(symbol: "plus.magnifyingglass", text: "זום \(vm.settings.lens.rawValue)")
                        if !vm.settings.roster.isEmpty {
                            Row(symbol: "person.3", text: "\(vm.settings.roster.count) שחקנים ברשימה")
                        }
                        if let title = vm.settings.gameTitle, !title.isEmpty {
                            Row(symbol: "sportscourt", text: title)
                        }
                        Button { showSettings = true } label: {
                            Label("שינוי הגדרות", systemImage: "gearshape").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

                    SetupGuideBanner(settings: vm.settings) { showGuide = true }
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(action: continueToCamera) {
                        Label("המשך להצבת המצלמה", systemImage: "camera.viewfinder")
                            .font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    Label("בשלב הבא סובבו את הטלפון לרוחב", systemImage: "rotate.right")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
                .background(.bar)
            }
        }
    }

    private var who: String {
        if let n = vm.settings.subject.number {
            return vm.settings.player(number: n)?.displayName ?? "שחקן \(n)"
        }
        return "כל הקבוצה"
    }

    private var outputText: String {
        switch vm.settings.output {
        case .photos: return "תמונות"
        case .clips: return "קליפים"
        case .both: return "תמונות וקליפים"
        }
    }
}

private struct Row: View {
    let symbol: String
    let text: String
    var body: some View {
        Label(text, systemImage: symbol).font(.subheadline)
    }
}

/// Landscape camera setup: full-screen live picture, people boxes, the framing meter, tap a player for
/// the shirt colour, then start.
struct SetupScreen: View {
    @ObservedObject var vm: GameViewModel
    @Binding var showGuide: Bool
    @Binding var showSettings: Bool
    let back: () -> Void
    @State private var pickMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: vm.activeCaptureSession) { vm.interfaceOrientationChanged($0) }.ignoresSafeArea()
            OverlayLayer(court: vm.settings.court, people: vm.previewPeople).ignoresSafeArea()
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    let r = pictureRect(in: geo.size)
                    let p = CGPoint(x: (location.x - r.minX) / r.width, y: (location.y - r.minY) / r.height)
                    pickMessage = vm.pickShirt(at: p) ? "צבע החולצה נבחר" : nil
                }
            }
            .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Button(action: back) { Image(systemName: "chevron.right").font(.title2.bold()) }
                        .accessibilityLabel("חזרה")
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill").font(.title2) }
                        .accessibilityLabel("הגדרות")
                    Spacer()
                    Circle().fill(Color(hex: vm.settings.subject.color) ?? .orange).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .accessibilityLabel("צבע החולצה")
                    Text("\(vm.settings.photoCount) רגעים · זום \(vm.settings.lens.rawValue)").font(.subheadline)
                }
                .foregroundStyle(.white)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                FramingMeter(advice: vm.advice)
                if let pickMessage { Text(pickMessage).font(.footnote).foregroundStyle(.white) }
                Spacer()
                HStack {
                    Text("לחיצה על שחקן בוחרת את צבע החולצה").font(.footnote).foregroundStyle(.white.opacity(0.8))
                    Spacer()
                    Button { vm.startGame() } label: {
                        Label("התחל צילום", systemImage: "record.circle").font(.title3.bold()).padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    .disabled(vm.flow.phase == .starting)
                }
            }
            .padding()
        }
        .statusBarHidden(true)
        .onAppear { vm.startPreview() }
    }
}

/// Live "are the players big enough" meter.
struct FramingMeter: View {
    let advice: FramingAdvisor.Advice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: advice.grade == 2 ? "checkmark.circle.fill" : advice.grade == 1 ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(advice.grade == 2 ? .green : advice.grade == 1 ? .yellow : .red)
            Text(advice.message).font(.footnote).foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
#endif
