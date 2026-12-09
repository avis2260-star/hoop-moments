#if canImport(SwiftUI) && os(iOS)
import AppState
import Camera
import Capture
import Moments
import SwiftUI
import UIKit
import Trigger

/// Settings in the user's language (who, how many, what) + the team list, the court, and an
/// "advanced" section with the stage-1 trigger values (saved as overrides of trigger_defaults.json).
public struct SettingsScreen: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showRoster = false
    @State private var showCourt = false
    @State private var confirmReset = false

    public init(vm: GameViewModel) {
        self.vm = vm
    }

    public var body: some View {
        NavigationStack {
            Form {
                subjectSection
                outputSection
                Section("צילום") {
                    Picker("זום", selection: $vm.settings.lens) {
                        ForEach(MomentSettings.Lens.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: vm.settings.lens) { _ in vm.lensChanged() }
                    Button { showCourt = true } label: {
                        LabeledContent("אזור המגרש", value: vm.settings.court == nil ? "כל הפריים" : "מסומן")
                    }
                    Stepper(value: $vm.settings.expectedMinutes, in: 20...150, step: 5) {
                        LabeledContent("אורך משחק משוער", value: "\(Int(vm.settings.expectedMinutes)) דק׳")
                    }
                }
                Section {
                    Toggle("חיסכון בחום ובסוללה", isOn: $vm.advanced.ecoMode)
                } footer: {
                    Text("מנתח פחות פריימים בשנייה. מתאים לאולם חם או לטלפון בלי מטען. ההקלטה לא נפגעת.")
                }
                advancedSection
                if let err = vm.settingsError {
                    Section { Text(err).foregroundStyle(.red) }
                }
            }
            .navigationTitle("הגדרות")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("שמור") {
                        vm.saveSettings()
                        if vm.settingsError == nil { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showRoster) { RosterEditor(roster: $vm.settings.roster) }
            .fullScreenCover(isPresented: $showCourt) { CourtEditor(vm: vm) }
            .confirmationDialog("לחזור לערכי ברירת המחדל?", isPresented: $confirmReset) {
                Button("אפס הגדרות מתקדמות", role: .destructive) { vm.resetAdvanced() }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    // MARK: - Who

    private var isPlayer: Binding<Bool> {
        Binding(get: { vm.settings.subject.number != nil }, set: { player in
            let color = vm.settings.subject.color
            vm.settings.subject = player ? .player(color: color, number: vm.settings.roster.first?.number ?? 0) : .team(color: color)
        })
    }

    private var color: Binding<Color> {
        Binding(get: { Color(hex: vm.settings.subject.color) ?? .orange }, set: { new in
            let hex = new.hexString
            switch vm.settings.subject {
            case .team: vm.settings.subject = .team(color: hex)
            case let .player(_, n): vm.settings.subject = .player(color: hex, number: n)
            }
        })
    }

    private var number: Binding<Int> {
        Binding(get: { vm.settings.subject.number ?? 0 }, set: { vm.settings.subject = .player(color: vm.settings.subject.color, number: $0) })
    }

    private var subjectSection: some View {
        Section {
            Picker("את מי מצלמים", selection: isPlayer) {
                Text("כל הקבוצה").tag(false)
                Text("שחקן אחד").tag(true)
            }
            .pickerStyle(.segmented)
            ColorPicker("צבע החולצה", selection: color, supportsOpacity: false)
            if vm.settings.subject.number != nil {
                if vm.settings.roster.isEmpty {
                    Stepper(value: number, in: 0...99) { LabeledContent("מספר חולצה", value: "\(number.wrappedValue)") }
                } else {
                    Picker("שחקן", selection: number) {
                        ForEach(vm.settings.roster) { Text($0.displayName).tag($0.number) }
                    }
                }
            }
            Button { showRoster = true } label: {
                LabeledContent("רשימת שחקנים", value: vm.settings.roster.isEmpty ? "אין" : "\(vm.settings.roster.count) שחקנים")
            }
            TextField("שם המשחק (למשל: נגד חולון)", text: Binding(
                get: { vm.settings.gameTitle ?? "" },
                set: { vm.settings.gameTitle = $0.isEmpty ? nil : String($0.prefix(60)) }))
        } header: {
            Text("מי")
        } footer: {
            Text("אפשר גם ללחוץ על שחקן בתצוגה החיה כדי לבחור את צבע החולצה. עם רשימת שחקנים, כל שחקן יקבל חלק הוגן מהתמונות ואלבום אישי בסוף.")
        }
    }

    // MARK: - What

    private var outputSection: some View {
        Section("מה") {
            Stepper(value: $vm.settings.photoCount, in: 10...500, step: 10) {
                LabeledContent("כמה רגעים", value: "\(vm.settings.photoCount)")
            }
            Picker("לשמור", selection: $vm.settings.output) {
                Text("תמונות").tag(MomentSettings.Output.photos)
                Text("קליפים").tag(MomentSettings.Output.clips)
                Text("שניהם").tag(MomentSettings.Output.both)
            }
            .pickerStyle(.segmented)
            ForEach(MomentSettings.Kind.allCases, id: \.self) { kind in
                Toggle(kindLabel(kind), isOn: Binding(
                    get: { vm.settings.kinds.contains(kind) },
                    set: { on in
                        if on { vm.settings.kinds.insert(kind) } else if vm.settings.kinds.count > 1 { vm.settings.kinds.remove(kind) }
                    }))
            }
        }
    }

    private func kindLabel(_ k: MomentSettings.Kind) -> String {
        switch k {
        case .jump: return "קפיצות (זריקות, ריבאונד)"
        case .armsUp: return "ידיים למעלה (חסימה, שמחה)"
        case .speed: return "ריצה מהירה (מתפרצת)"
        }
    }

    // MARK: - Advanced (stage-1 trigger)

    private var advancedSection: some View {
        Section {
            DisclosureGroup("מתקדם") {
                Picker("מצב צילום", selection: $vm.mode) {
                    ForEach(CaptureMode.allCases) { Text($0.label).tag($0) }
                }
                SliderRow(title: "רגישות לתנועה", value: $vm.advanced.minMotionRatio, range: 0.0005...0.03, format: "%.4f")
                Stepper(value: $vm.advanced.pixelDiffThreshold, in: 5...80) {
                    LabeledContent("סף שינוי פיקסל", value: "\(vm.advanced.pixelDiffThreshold)")
                }
                SliderRow(title: "המתנה בין צילומים (ש׳)", value: $vm.advanced.cooldownSeconds, range: 0.5...10, format: "%.1f")
                Stepper(value: $vm.advanced.detectorEveryNFrames, in: 1...15) {
                    LabeledContent("זיהוי אובייקטים כל", value: "\(vm.advanced.detectorEveryNFrames) פריימים")
                }
                SliderRow(title: "ביטחון מינימלי בזיהוי", value: $vm.advanced.confidenceThreshold, range: 0.1...0.95, format: "%.2f")
                RoiFields(roi: $vm.advanced.roi)
                Button("חזרה לברירת מחדל", role: .destructive) { confirmReset = true }
            }
        } footer: {
            Text("ערכי טריגר הסל משלב 1. נשמרים כשינויים מעל קובץ ברירת המחדל של האפליקציה.")
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: String(format: format, value))
            Slider(value: $value, in: range)
        }
    }
}

/// Hoop ROI as four fields (normalized 0…1).
struct RoiFields: View {
    @Binding var roi: BoundingBox

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("אזור הסל (ROI)").font(.subheadline)
            HStack {
                field("x", \.x); field("y", \.y); field("רוחב", \.width); field("גובה", \.height)
            }
        }
    }

    private func field(_ label: String, _ key: WritableKeyPath<BoundingBox, Double>) -> some View {
        VStack {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            TextField(label, value: Binding(get: { roi[keyPath: key] }, set: { v in
                var r = roi
                r[keyPath: key] = min(max(v, 0), 1)
                roi = r
            }), format: .number.precision(.fractionLength(2)))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.center)
            .textFieldStyle(.roundedBorder)
        }
    }
}

/// Team list: jersey number + full name. Names stay on the phone.
struct RosterEditor: View {
    @Binding var roster: [RosterPlayer]
    @Environment(\.dismiss) private var dismiss
    @State private var newNumber = ""
    @State private var newName = ""
    @State private var newPhone = ""

    private var canAdd: Bool {
        guard let n = Int(newNumber), (0...99).contains(n) else { return false }
        return !roster.contains { $0.number == n } && !newName.trimmingCharacters(in: .whitespaces).isEmpty && roster.count < 30
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("מס׳", text: $newNumber).keyboardType(.numberPad).frame(width: 50)
                        TextField("שם מלא", text: $newName).textContentType(.name)
                        Button {
                            let phone = newPhone.trimmingCharacters(in: .whitespaces)
                            roster.append(RosterPlayer(number: Int(newNumber)!, name: newName.trimmingCharacters(in: .whitespaces),
                                                       parentPhone: phone.isEmpty ? nil : phone))
                            roster.sort { $0.number < $1.number }
                            newNumber = ""
                            newName = ""
                            newPhone = ""
                        } label: { Image(systemName: "plus.circle.fill") }
                        .disabled(!canAdd)
                        .accessibilityLabel("הוסף שחקן")
                    }
                    TextField("טלפון של הורה (לא חובה)", text: $newPhone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                } footer: {
                    Text("האפליקציה קוראת את מספרי החולצות במשחק ומשייכת כל רגע לשחקן. הטלפון משמש לשליחת הרגעים להורים בסוף המשחק. הכול נשמר רק בטלפון.")
                }
                Section {
                    ForEach($roster) { $player in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(player.number)").font(.headline.monospacedDigit()).frame(width: 36)
                                TextField("שם מלא", text: $player.name)
                            }
                            TextField("טלפון של הורה", text: Binding(
                                get: { $player.wrappedValue.parentPhone ?? "" },
                                set: { $player.wrappedValue.parentPhone = $0.isEmpty ? nil : $0 }))
                                .keyboardType(.phonePad)
                                .font(.footnote)
                                .padding(.leading, 44)
                        }
                    }
                    .onDelete { roster.remove(atOffsets: $0) }
                }
            }
            .navigationTitle("רשימת שחקנים")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { dismiss() } } }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

/// Mark the playing area: drag four corners over the live picture. People outside are never chosen.
struct CourtEditor: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var corners: [CGPoint] = []

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: vm.activeCaptureSession, fill: false).ignoresSafeArea()
            GeometryReader { geo in
                let r = pictureRect(in: geo.size, fill: false)
                ZStack {
                    Path { p in
                        p.addLines(corners.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) })
                        p.closeSubpath()
                    }
                    .fill(.green.opacity(0.15))
                    .overlay(Path { p in
                        p.addLines(corners.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) })
                        p.closeSubpath()
                    }.stroke(.green, lineWidth: 2))
                    ForEach(corners.indices, id: \.self) { i in
                        Circle()
                            .fill(.green)
                            .frame(width: 30, height: 30)
                            .position(x: r.minX + corners[i].x * r.width, y: r.minY + corners[i].y * r.height)
                            .gesture(DragGesture().onChanged { g in
                                corners[i] = CGPoint(x: min(max((g.location.x - r.minX) / r.width, 0), 1),
                                                     y: min(max((g.location.y - r.minY) / r.height, 0), 1))
                            })
                            .accessibilityLabel("פינה \(i + 1)")
                    }
                }
            }
            .ignoresSafeArea()
            VStack {
                Text("גררו את 4 הפינות לקצוות אזור המשחק (כולל הסל). ספסל וקהל יישארו בחוץ.")
                    .font(.subheadline)
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                Spacer()
                HStack {
                    Button("כל הפריים") {
                        vm.settings.court = nil
                        dismiss()
                    }
                    Spacer()
                    Button("ביטול", role: .cancel) { dismiss() }
                    Button("שמור") {
                        vm.settings.court = CourtArea(corners: corners.map { Point(x: $0.x, y: $0.y) })
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding()
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear {
            corners = vm.settings.court?.corners.map { CGPoint(x: $0.x, y: $0.y) }
                ?? [CGPoint(x: 0.15, y: 0.35), CGPoint(x: 0.85, y: 0.35), CGPoint(x: 0.98, y: 0.95), CGPoint(x: 0.02, y: 0.95)]
        }
    }
}

extension Color {
    init?(hex: String) {
        var h = hex
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", c(r), c(g), c(b))
    }
}
#endif
