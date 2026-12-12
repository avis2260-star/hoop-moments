#if canImport(SwiftUI) && os(iOS)
import AppState
import MultipeerConnectivity
import SwiftUI

/// On a second phone: control the camera phone from the stands. Find it, type the code shown on its
/// screen, then: mark a moment, pause for a time-out, finish the game.
struct RemoteScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var client = RemoteClient()
    @State private var code = ""
    @State private var chosen: MCPeerID?
    @State private var confirmFinish = false

    var body: some View {
        NavigationStack {
            Group {
                if client.state == .connected, let status = client.status {
                    controls(status)
                } else if client.state == .connected {
                    ProgressView("מחובר, ממתין למצלמה…")
                } else {
                    connect
                }
            }
            .padding()
            .navigationTitle("שלט רחוק")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("סגור") { dismiss() } } }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { client.start() }
        .onDisappear { client.stop() }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("בטלפון שעל החצובה מתחילים צילום. במסך הצילום מופיע 'קוד שלט'. כאן בוחרים את הטלפון ומקלידים את הקוד.")
                .font(.callout).foregroundStyle(.secondary)
            if client.cameras.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("מחפש מצלמה בסביבה… (שני הטלפונים עם Wi-Fi ו-Bluetooth פעילים)")
                }
                .font(.footnote)
            }
            ForEach(client.cameras, id: \.self) { camera in
                Button { chosen = camera } label: {
                    HStack {
                        Image(systemName: chosen == camera ? "checkmark.circle.fill" : "camera.fill")
                        Text(camera.displayName)
                        Spacer()
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            if chosen != nil {
                TextField("קוד (4 ספרות)", text: $code)
                    .keyboardType(.numberPad)
                    .font(.title.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .textFieldStyle(.roundedBorder)
                Button {
                    if let chosen { client.connect(to: chosen, code: code) }
                } label: {
                    Label(client.state == .connecting ? "מתחבר…" : "התחבר", systemImage: "link").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .disabled(code.count != 4 || client.state == .connecting)
            }
            if client.state == .refused {
                Text("החיבור נדחה. בדקו את הקוד שעל מסך המצלמה.").font(.footnote).foregroundStyle(.red)
            }
            Spacer()
        }
    }

    private func controls(_ s: RemoteStatus) -> some View {
        VStack(spacing: 18) {
            if s.finishing {
                Label("המשחק הסתיים במצלמה", systemImage: "checkmark.circle.fill").font(.title2.bold()).foregroundStyle(.green)
            }
            HStack(spacing: 24) {
                VStack {
                    Text("\(s.photos)").font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    Text("רגעים").font(.footnote).foregroundStyle(.secondary)
                }
                VStack {
                    Text(clock(s.elapsed)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                    Text("זמן").font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 14) {
                if let b = s.battery { Label("\(Int(b * 100))%", systemImage: "battery.75") }
                if s.hot { Label("חם", systemImage: "thermometer.sun.fill").foregroundStyle(.red) }
                if s.paused { Label("בהפסקה", systemImage: "pause.circle.fill").foregroundStyle(.yellow) }
            }
            .font(.footnote)
            Spacer()
            Button { client.send(.mark) } label: {
                Label(s.marks > 0 ? "סמן רגע! (\(s.marks))" : "סמן רגע!", systemImage: "star.fill")
                    .font(.title.bold()).frame(maxWidth: .infinity, minHeight: 110)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(s.finishing)
            .accessibilityHint("הרגע הזה יישמר בוודאות")
            Button { client.send(s.paused ? .resume : .pause) } label: {
                Label(s.paused ? "המשך" : "הפסקה (פסק זמן)", systemImage: s.paused ? "play.fill" : "pause.fill")
                    .font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.bordered)
            .disabled(s.finishing)
            Button { client.send(.swap) } label: {
                Label("החלפת צד (מחצית)", systemImage: "arrow.left.arrow.right").frame(maxWidth: .infinity)
            }
            .disabled(s.finishing)
            Button(role: .destructive) { confirmFinish = true } label: {
                Label("סיים משחק", systemImage: "stop.circle.fill").frame(maxWidth: .infinity)
            }
            .disabled(s.finishing)
            .confirmationDialog("לסיים את הצילום במצלמה?", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("סיים ובחר את הרגעים", role: .destructive) { client.send(.finish) }
                Button("המשך לצלם", role: .cancel) {}
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
#endif
