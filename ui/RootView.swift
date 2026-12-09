#if canImport(SwiftUI) && os(iOS)
import AppState
import Moments
import SwiftUI

/// The app: setup (live preview + framing meter + settings + opening guide) → game → results.
public struct RootView: View {
    @StateObject private var vm: GameViewModel
    @State private var showGuide = SetupGuideView.shouldShow
    @State private var showSettings = false

    public init(viewModel: @autoclosure @escaping () -> GameViewModel = GameViewModel.live()) {
        _vm = StateObject(wrappedValue: viewModel())
    }

    public var body: some View {
        Group {
            switch vm.flow.phase {
            case .setup, .starting:
                SetupScreen(vm: vm, showGuide: $showGuide, showSettings: $showSettings)
            case .running:
                LivePreviewScreen(vm: vm)
            case let .finishing(progress):
                VStack(spacing: 14) {
                    ProgressView()
                    Text("בוחר את הרגעים הטובים…").font(.headline)
                    Text(progress).font(.footnote).foregroundStyle(.secondary)
                }
            case .results:
                ResultsScreen(vm: vm)
            case let .failed(error):
                ErrorScreen(error: error, retry: { vm.dismissError(); vm.startPreview() }, dismiss: { vm.dismissError(); vm.startPreview() })
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .sheet(isPresented: $showGuide) { SetupGuideView(settings: vm.settings) { showGuide = false } }
        .sheet(isPresented: $showSettings) { SettingsScreen(vm: vm) }
    }
}

/// Before the game: live picture, people boxes, the framing meter, tap a player for the shirt colour.
struct SetupScreen: View {
    @ObservedObject var vm: GameViewModel
    @Binding var showGuide: Bool
    @Binding var showSettings: Bool
    @State private var pickMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: vm.activeCaptureSession).ignoresSafeArea()
            OverlayLayer(court: vm.settings.court, people: vm.previewPeople).ignoresSafeArea()
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    let r = fittedRect(in: geo.size)
                    let p = CGPoint(x: (location.x - r.minX) / r.width, y: (location.y - r.minY) / r.height)
                    pickMessage = vm.pickShirt(at: p) ? "צבע החולצה נבחר" : nil
                }
            }
            .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill").font(.title2) }
                        .accessibilityLabel("הגדרות")
                    Spacer()
                    Circle().fill(Color(hex: vm.settings.subject.color) ?? .orange).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .accessibilityLabel("צבע החולצה")
                    Text(summary).font(.subheadline)
                }
                .foregroundStyle(.white)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                FramingMeter(advice: vm.advice)
                if let pickMessage { Text(pickMessage).font(.footnote).foregroundStyle(.white) }
                Spacer()
                SetupGuideBanner(settings: vm.settings) { showGuide = true }
                Button { vm.startGame() } label: {
                    Label("התחל צילום", systemImage: "record.circle").font(.title3.bold()).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .disabled(vm.flow.phase == .starting)
            }
            .padding()
        }
        .onAppear { vm.startPreview() }
    }

    private var summary: String {
        let who: String
        if let n = vm.settings.subject.number {
            who = vm.settings.player(number: n)?.name ?? "שחקן \(n)"
        } else {
            who = vm.settings.roster.isEmpty ? "כל הקבוצה" : "הקבוצה (\(vm.settings.roster.count) שחקנים)"
        }
        return "\(who) · \(vm.settings.photoCount) רגעים · זום \(vm.settings.lens.rawValue)"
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
