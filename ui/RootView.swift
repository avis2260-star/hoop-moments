#if canImport(SwiftUI) && os(iOS)
import AppState
import Moments
import SwiftUI
import Trigger
import UIKit

/// The app: home (portrait: settings, tips) → camera setup (landscape: live picture, framing meter)
/// → game (landscape, locked to the tripod side) → results (portrait).
public struct RootView: View {
    @StateObject private var vm: GameViewModel
    @State private var showGuide = false
    @State private var showSplash = true
    @State private var showSettings = false
    @State private var cameraSetup = false

    public init(viewModel: @autoclosure @escaping () -> GameViewModel = GameViewModel.live()) {
        _vm = StateObject(wrappedValue: viewModel())
    }

    /// Camera screens (setup, starting, game) share one preview behind them, so the picture is never
    /// re-attached to a running camera (that froze the screen for seconds when starting / finishing).
    private var showsCamera: Bool {
        switch vm.flow.phase {
        case .setup, .starting: return cameraSetup
        case .running: return true
        default: return false
        }
    }

    @ViewBuilder private var screens: some View {
        switch vm.flow.phase {
            case .setup, .starting:
                if cameraSetup {
                    SetupScreen(vm: vm, showGuide: $showGuide, showSettings: $showSettings) {
                        // screen and rotation first (instant), camera shutdown afterwards in the background
                        cameraSetup = false
                        vm.trial = false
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

    public var body: some View {
        ZStack {
            if showsCamera {
                Color.black.ignoresSafeArea()
                CameraPreview(view: vm.previewView, fill: vm.previewFill) { vm.interfaceOrientationChanged($0) }
                    .ignoresSafeArea()
            }
            screens
        }
        .environment(\.layoutDirection, .rightToLeft)
        .overlay {
            if showSplash {
                SplashView {
                    withAnimation(.easeInOut(duration: 0.45)) { showSplash = false }
                    // the tips open after the opening animation, not under it
                    if SetupGuideView.shouldShow {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showGuide = true }
                    }
                }
                // the splash opens up into the app instead of just disappearing
                .transition(.opacity.combined(with: .scale(scale: 1.12)))
                .zIndex(1)
            }
        }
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
    @State private var showPastGames = false
    @State private var showRemote = false
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("רגעים").font(.largeTitle.bold())
                        Text("הטלפון על חצובה בצד המגרש. האפליקציה בוחרת לבד את הרגעים הטובים.")
                            .foregroundStyle(.secondary)
                    }

                    if let expires = InstallExpiry.current() {
                        let notice = InstallExpiry.notice(expires: expires)
                        Label(notice.text, systemImage: notice.level == .fine ? "checkmark.seal" : "exclamationmark.triangle.fill")
                            .font(.footnote.weight(notice.level == .fine ? .regular : .semibold))
                            .foregroundStyle(notice.level == .fine ? Color.secondary : (notice.level == .soon ? Color.orange : Color.red))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background((notice.level == .fine ? Color.secondary : Color.orange).opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("תוקף ההתקנה: \(notice.text)")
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

                    ForEach(vm.unfinishedGames) { game in
                        VStack(alignment: .leading, spacing: 8) {
                            Label("נמצא משחק שלא הסתיים", systemImage: "exclamationmark.arrow.circlepath").font(.headline)
                            Text("האפליקציה נסגרה באמצע משחק (\(game.moments) רגעים צולמו). אפשר לבחור מהם את התמונות הטובות. קליפים לא ניתן לשחזר.")
                                .font(.footnote).foregroundStyle(.secondary)
                            HStack {
                                Button("שחזר את התמונות") { vm.recoverUnfinished(game) }.buttonStyle(.borderedProminent).tint(.orange)
                                Button("מחק", role: .destructive) { vm.discardUnfinished(game) }.buttonStyle(.bordered)
                            }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    }

                    Button { showPastGames = true } label: {
                        HStack {
                            Label("משחקים קודמים", systemImage: "clock.arrow.circlepath").font(.headline)
                            Spacer()
                            if !vm.pastGames.isEmpty {
                                Text("\(vm.pastGames.count)").foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.left").foregroundStyle(.tertiary)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)

                    Button { showImport = true } label: {
                        HStack {
                            Label("רגעים מסרטון מהגלריה", systemImage: "film.stack").font(.headline)
                            Spacer()
                            Image(systemName: "chevron.left").foregroundStyle(.tertiary)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)

                    Button { showRemote = true } label: {
                        HStack {
                            Label("שלט רחוק (בטלפון השני)", systemImage: "appletvremote.gen4").font(.headline)
                            Spacer()
                            Image(systemName: "chevron.left").foregroundStyle(.tertiary)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
                .padding()
            }
            .onAppear { vm.refreshPastGames() }
            .fullScreenCover(isPresented: $showPastGames) { PastGamesScreen(vm: vm) }
            .fullScreenCover(isPresented: $showRemote) { RemoteScreen() }
            .fullScreenCover(isPresented: $showImport) { ImportVideoScreen(vm: vm) }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(action: continueToCamera) {
                        Label("המשך להצבת המצלמה", systemImage: "camera.viewfinder")
                            .font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    HStack {
                        Label("בשלב הבא סובבו את הטלפון לרוחב", systemImage: "rotate.right")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            vm.trial = true
                            continueToCamera()
                        } label: {
                            Label("בדיקה של 2 דק׳", systemImage: "stopwatch").font(.footnote.weight(.semibold))
                        }
                        .accessibilityHint("צילום קצר שמסתיים לבד, כדי לבדוק שהכול עובד")
                    }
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
/// the shirt colour; mark the hoop, the scoreboard and the court; then start.
struct SetupScreen: View {
    enum MarkMode: Equatable { case none, hoop, hoop2, scoreOurs, scoreTheirs, court }

    @ObservedObject var vm: GameViewModel
    @Binding var showGuide: Bool
    @Binding var showSettings: Bool
    let back: () -> Void
    @State private var pickMessage: String?
    @State private var mode: MarkMode = .none
    @State private var showMarking = false
    @State private var corners: [CGPoint] = []
    @State private var courtNote: String?
    @State private var drag: (CGPoint, CGPoint)?
    @State private var draftOurs: BoundingBox?

    var body: some View {
        ZStack {
            // the camera picture is drawn by RootView behind this screen; court marking shows it whole (fit)
            OverlayLayer(court: mode == .court ? nil : vm.settings.court, people: mode == .none ? vm.previewPeople : [],
                         fill: mode != .court, hoop: vm.settings.hoop, hoop2: vm.settings.hoop2, scoreboard: shownScoreboard)
                .ignoresSafeArea()
            GeometryReader { geo in
                let r = pictureRect(in: geo.size, fill: mode != .court)
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { location in tapped(normalized(location, r)) }
                        .gesture(DragGesture(minimumDistance: 6)
                            .onChanged { g in if isScoreMode { drag = (g.startLocation, g.location) } }
                            .onEnded { g in if isScoreMode { drew(normalized(g.startLocation, r), normalized(g.location, r)) } })
                    if let d = drag {
                        let a = d.0, b = d.1
                        Rectangle().stroke(.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .frame(width: abs(b.x - a.x), height: abs(b.y - a.y))
                            .offset(x: min(a.x, b.x), y: min(a.y, b.y))
                            .allowsHitTesting(false)
                    }
                    if mode == .court { courtHandles(r) }
                }
                .coordinateSpace(name: "picture")
            }
            .ignoresSafeArea()
            // touches and drawings are in picture coordinates: never mirrored for right-to-left
            .environment(\.layoutDirection, .leftToRight)
            VStack(spacing: 10) {
                // court marking: the panel goes on top, so the bottom corners stay free to drag
                if mode == .court { markPanel } else { topBar }
                if mode == .none {
                    FramingMeter(advice: vm.advice)
                    RosterCheckStrip(roster: vm.settings.roster, seen: vm.rosterSeen,
                                     teamCount: vm.previewPeople.filter { $0.team == true }.count,
                                     othersCount: vm.previewPeople.filter { $0.team == false }.count)
                    if let pickMessage { Text(pickMessage).font(.footnote).foregroundStyle(.white) }
                }
                Spacer()
                if mode == .none { startBar } else if mode != .court { markPanel }
            }
            .padding()
        }
        .overlay {
            // instant feedback while the game camera starts
            if vm.flow.phase == .starting {
                ZStack {
                    Color.black.opacity(0.65).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large).tint(.white)
                        Text("מתחיל צילום…").font(.title3.bold()).foregroundStyle(.white)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: vm.flow.phase == .starting)
        .statusBarHidden(true)
        .onAppear { vm.startPreview() }
        .onChange(of: mode) { m in vm.previewFill = m != .court }
        .sheet(isPresented: $showMarking) { MarkingSheet(vm: vm) }
        .onDisappear { vm.previewFill = true }
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 14) {
            Button(action: back) { Image(systemName: "chevron.right").font(.title2.bold()) }
                .accessibilityLabel("חזרה")
            Button { showSettings = true } label: { Image(systemName: "gearshape.fill").font(.title2) }
                .accessibilityLabel("הגדרות")
            Divider().frame(height: 22).overlay(.white.opacity(0.5))
            markButton("סל שלנו", symbol: "basketball", done: vm.settings.hoop != nil) { mode = .hoop }
            markButton("סל שני", symbol: "basketball.fill", done: vm.settings.hoop2 != nil) { mode = .hoop2 }
            markButton("לוח תוצאות", symbol: "number.square", done: vm.settings.scoreboard != nil) {
                draftOurs = nil
                mode = .scoreOurs
            }
            Button { showMarking = true } label: {
                Label("סימון בהגדלה", systemImage: "plus.magnifyingglass")
            }
            .accessibilityHint("סימון הסלים והלוח מהטלפון השני או בתמונה מוגדלת")
            markButton("מגרש", symbol: "sportscourt", done: vm.settings.court != nil) {
                corners = vm.settings.court?.corners.map { CGPoint(x: $0.x, y: $0.y) }
                    ?? [CGPoint(x: 0.15, y: 0.35), CGPoint(x: 0.85, y: 0.35), CGPoint(x: 0.98, y: 0.95), CGPoint(x: 0.02, y: 0.95)]
                courtNote = nil
                mode = .court
                if vm.settings.court == nil { autoSuggestCourt() }  // first time: start from a suggestion
            }
            Spacer()
            Circle().fill(Color(hex: vm.settings.subject.color) ?? .orange).frame(width: 26, height: 26)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .accessibilityLabel("צבע החולצה")
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func markButton(_ title: String, symbol: String, done: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: done ? "checkmark.circle.fill" : symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(done ? .green : .white)
        }
        .accessibilityLabel(done ? "\(title), מסומן" : "סמן \(title)")
    }

    private var startBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("לחיצה על שחקן בוחרת את צבע החולצה").font(.footnote).foregroundStyle(.white.opacity(0.8))
                Label("לפני ההתחלה: מצב טיסה או 'נא לא להפריע', כדי ששיחה לא תעצור את המצלמה", systemImage: "airplane")
                    .font(.caption).foregroundStyle(.yellow)
                if InstallExpiry.endsWithin(4 * 3600, expires: InstallExpiry.current()) {
                    Label("תוקף ההתקנה מסתיים בשעות הקרובות. אם האפליקציה תיסגר, היא לא תיפתח שוב עד התקנה מחדש.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundStyle(.red)
                }
            }
            Spacer()
            Button { showMarking = true } label: {
                Label("שליטה מהטלפון השני", systemImage: "iphone.radiowaves.left.and.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityHint("קוד QR: סימון, תמונה חיה והתחלת הצילום מטלפון אחר")
            Button { vm.startGame() } label: {
                Label(vm.trial ? "התחל בדיקה (2 דק׳)" : "התחל צילום", systemImage: vm.trial ? "stopwatch" : "record.circle")
                    .font(.title3.bold()).padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)
            .disabled(vm.flow.phase == .starting)
        }
    }

    private var markPanel: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(instruction).font(.subheadline.bold())
                if mode == .court, let courtNote { Text(courtNote).font(.footnote) }
                if mode != .hoop, mode != .hoop2, let reading = vm.scoreReading {
                    Text("קורא עכשיו: \(reading.ours.map(String.init) ?? "?") – \(reading.theirs.map(String.init) ?? "?")")
                        .font(.footnote.monospacedDigit())
                }
            }
            Spacer()
            if (mode == .hoop && vm.settings.hoop != nil) || (mode == .hoop2 && vm.settings.hoop2 != nil) {
                Button { resizeHoop(1 / 1.15) } label: { Image(systemName: "minus.circle") }.accessibilityLabel("הקטן")
                Button { resizeHoop(1.15) } label: { Image(systemName: "plus.circle") }.accessibilityLabel("הגדל")
            }
            if mode == .court {
                Button(action: autoSuggestCourt) { Label("הצע אוטומטית", systemImage: "wand.and.stars") }
                Button("מחק סימון", role: .destructive) {
                    vm.settings.court = nil
                    vm.saveSettings()
                    mode = .none
                }
            } else {
                Button("מחק", role: .destructive) {
                    if mode == .hoop { vm.settings.hoop = nil } else if mode == .hoop2 { vm.settings.hoop2 = nil } else { vm.settings.scoreboard = nil; draftOurs = nil; mode = .scoreOurs }
                }
            }
            Button("סיום") {
                if mode == .court { vm.settings.court = CourtArea(corners: corners.map { Point(x: $0.x, y: $0.y) }) }
                vm.saveSettings()
                mode = .none
                drag = nil
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var instruction: String {
        switch mode {
        case .hoop: return vm.settings.hoop == nil ? "לחצו על מרכז הטבעת שאליה אנחנו תוקפים בחצי הראשון" : "אפשר ללחוץ שוב להזזה, ו-+/− לגודל הטבעת"
        case .hoop2: return vm.settings.hoop2 == nil ? "לא חובה: לחצו על מרכז הטבעת השנייה. במחצית מתחלפים צדדים, והאפליקציה תדע של מי כל סל" : "אפשר ללחוץ שוב להזזה, ו-+/− לגודל הטבעת"
        case .scoreOurs: return "גררו מלבן סביב הניקוד של הקבוצה שלכם"
        case .scoreTheirs: return "עכשיו גררו מלבן סביב הניקוד של היריבה"
        case .court: return "גררו את 4 הפינות לקצוות אזור המשחק (כולל הסל)"
        case .none: return ""
        }
    }

    // MARK: - Gestures

    private var isScoreMode: Bool { mode == .scoreOurs || mode == .scoreTheirs }

    /// While drawing: only what is drawn so far (an empty "theirs" box is not drawn).
    private var shownScoreboard: ScoreboardMark? {
        switch mode {
        case .scoreOurs: return nil
        case .scoreTheirs: return draftOurs.map { ScoreboardMark(ours: $0, theirs: BoundingBox(x: 0, y: 0, width: 0, height: 0)) }
        case .none, .hoop, .hoop2, .court: return vm.settings.scoreboard
        }
    }

    private func normalized(_ p: CGPoint, _ r: CGRect) -> Point {
        Point(x: min(max((p.x - r.minX) / r.width, 0), 1), y: min(max((p.y - r.minY) / r.height, 0), 1))
    }

    private func tapped(_ p: Point) {
        switch mode {
        case .none:
            pickMessage = vm.pickShirt(at: CGPoint(x: p.x, y: p.y)) ? "צבע החולצה נבחר" : nil
        case .hoop:
            vm.settings.hoop = HoopMark(center: p, width: vm.settings.hoop?.width ?? 0.035)
        case .hoop2:
            // the far basket looks smaller: start from the first one's size
            vm.settings.hoop2 = HoopMark(center: p, width: vm.settings.hoop2?.width ?? vm.settings.hoop?.width ?? 0.035)
        case .scoreOurs, .scoreTheirs, .court:
            break
        }
    }

    /// Court polygon with four draggable corners (drag measured in the picture's coordinate space).
    @ViewBuilder private func courtHandles(_ r: CGRect) -> some View {
        let pts = corners.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }
        Path { p in
            p.addLines(pts)
            p.closeSubpath()
        }
        .fill(.green.opacity(0.15))
        .overlay(Path { p in p.addLines(pts); p.closeSubpath() }.stroke(.green, lineWidth: 2))
        .allowsHitTesting(false)
        ForEach(corners.indices, id: \.self) { i in
            Circle()
                .fill(.green)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .frame(width: 34, height: 34)
                .contentShape(Circle().inset(by: -12))  // easier to grab
                .position(pts[i])
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("picture")).onChanged { g in
                    corners[i] = CGPoint(x: min(max((g.location.x - r.minX) / r.width, 0), 1),
                                         y: min(max((g.location.y - r.minY) / r.height, 0), 1))
                })
                .accessibilityLabel("פינה \(i + 1)")
        }
    }

    private func drew(_ a: Point, _ b: Point) {
        drag = nil
        let box = BoundingBox(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        guard box.width > 0.006, box.height > 0.006 else { return }
        if mode == .scoreOurs {
            draftOurs = box
            mode = .scoreTheirs
        } else if let ours = draftOurs {
            vm.settings.scoreboard = ScoreboardMark(ours: ours, theirs: box)
            draftOurs = nil
        }
    }

    private func autoSuggestCourt() {
        courtNote = "מחפש את המגרש…"
        vm.suggestCourt { court in
            if let court {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                    corners = court.corners.map { CGPoint(x: $0.x, y: $0.y) }
                }
                courtNote = "זו ההצעה של האפליקציה. אפשר לגרור פינה כדי לדייק, ואז 'סיום'."
            } else {
                courtNote = "לא זוהה מגרש ברור. גררו את הפינות ידנית."
            }
        }
    }

    private func resizeHoop(_ factor: Double) {
        if mode == .hoop2 {
            guard var hoop = vm.settings.hoop2 else { return }
            hoop.width = min(0.3, max(0.006, hoop.width * factor))
            vm.settings.hoop2 = hoop
        } else {
            guard var hoop = vm.settings.hoop else { return }
            hoop.width = min(0.3, max(0.006, hoop.width * factor))
            vm.settings.hoop = hoop
        }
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

/// Setup check: how many people wear our colour, and which roster numbers were read (green) or not yet (grey).
struct RosterCheckStrip: View {
    let roster: [RosterPlayer]
    let seen: Set<Int>
    let teamCount: Int
    let othersCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("בצבע הקבוצה: \(teamCount) · אחרים: \(othersCount)")
                .font(.footnote.bold())
            if !roster.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(roster.sorted { $0.number < $1.number }) { p in
                            let ok = seen.contains(p.number)
                            Text("\(p.number)")
                                .font(.callout.bold().monospacedDigit())
                                .frame(minWidth: 30, minHeight: 28)
                                .foregroundStyle(ok ? .black : .white.opacity(0.8))
                                .background(ok ? Color.green : Color.gray.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
                                .accessibilityLabel("\(p.displayName) \(ok ? "זוהה" : "עוד לא זוהה")")
                        }
                    }
                }
                Text("ירוק = המספר זוהה על חולצה בצבע הקבוצה. בקשו מהשחקנים לעמוד מול המצלמה כמה שניות.")
                    .font(.caption2).opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: 520, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
#endif
