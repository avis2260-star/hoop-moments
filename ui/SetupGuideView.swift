#if canImport(SwiftUI) && os(iOS)
import Moments
import SwiftUI

/// Opening screen with the setup recommendations. Show it before the first game:
///
///     .sheet(isPresented: $showGuide) { SetupGuideView(settings: settings) { showGuide = false } }
///
/// and use `SetupGuideView.shouldShow` to decide whether to open it automatically.
public struct SetupGuideView: View {
    public static let hiddenKey = "setupGuide.hidden"
    /// false once the user ticked "don't show again" (they can still open it from the start screen).
    public static var shouldShow: Bool { !UserDefaults.standard.bool(forKey: hiddenKey) }

    private let guide: SetupGuide
    private let onStart: () -> Void
    @AppStorage(SetupGuideView.hiddenKey) private var hidden = false

    public init(settings: MomentSettings, onStart: @escaping () -> Void) {
        guide = SetupGuide(settings: settings)
        self.onStart = onStart
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(guide.intro)
                        .font(.body)
                        .foregroundStyle(.secondary)

                    ForEach(guide.tips) { tip in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: tip.symbol)
                                .font(.title2)
                                .foregroundStyle(.orange)
                                .frame(width: 34)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tip.title).font(.headline)
                                Text(tip.body).font(.subheadline).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("לפני שלוחצים התחל").font(.headline)
                        ForEach(guide.checklist, id: \.self) { item in
                            Label(item, systemImage: "checkmark.circle")
                                .font(.subheadline)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button(action: onStart) {
                        Text(guide.startButton).font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    Toggle(guide.dontShowAgain, isOn: $hidden)
                        .font(.footnote)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle(guide.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

/// One-line reminder for the start screen; tapping it reopens the full guide.
public struct SetupGuideBanner: View {
    private let guide: SetupGuide
    private let onOpen: () -> Void

    public init(settings: MomentSettings, onOpen: @escaping () -> Void) {
        guide = SetupGuide(settings: settings)
        self.onOpen = onOpen
    }

    public var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Image(systemName: "lightbulb").foregroundStyle(.orange)
                Text(guide.reminder).font(.subheadline).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.left").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .environment(\.layoutDirection, .rightToLeft)
        .accessibilityHint("פותח את הטיפים להצבת הטלפון")
    }
}

#Preview("פתיח") {
    SetupGuideView(settings: MomentSettings(subject: .team(color: "#f05121"))) {}
}

#Preview("באנר") {
    SetupGuideBanner(settings: MomentSettings(subject: .player(color: "#f05121", number: 13))) {}
        .padding()
}
#endif
