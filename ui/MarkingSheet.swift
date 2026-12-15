#if canImport(SwiftUI) && os(iOS)
import SwiftUI
import WebKit

/// Mark the hoops and the scoreboard without fiddling on the tripod phone: from a second phone (QR),
/// or here on a large, zoomable picture.
struct MarkingSheet: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var zoomHere = false

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 8) {
                        Text("מהטלפון השני").font(.headline)
                        if let url = vm.markURL, let qr = WebRemoteServer.qrCode(url) {
                            Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 190, height: 190)
                                .accessibilityLabel("קוד QR לסימון מהטלפון השני")
                            Text(url).font(.caption.monospaced()).textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                        } else if let problem = vm.markProblem {
                            Text(problem).font(.caption).foregroundStyle(.red)
                        } else if vm.markLocalURL != nil {
                            Image(systemName: "wifi.exclamationmark").font(.system(size: 50)).foregroundStyle(.secondary)
                            Text("האייפון לא מחובר ל־Wi-Fi או לנקודה חמה, לכן אי אפשר לסמן מטלפון אחר. אפשר לסמן כאן בהגדלה.")
                                .font(.caption).multilineTextAlignment(.center).frame(maxWidth: 230)
                        } else {
                            ProgressView()
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("שליטה מהטלפון השני").font(.title3.bold())
                        Text("1. סורקים את הקוד בטלפון השני (באותה רשת Wi-Fi או נקודה חמה).")
                        Text("2. בוחרים מה לסמן: סל שלנו, סל שני, ניקוד שלנו, ניקוד יריבה, היקף מגרש.")
                        Text("3. מגדילים בשתי אצבעות. בסל מקישים על מרכז הטבעת, בניקוד גוררים מלבן סביב הספרות.")
                        Text("4. לוחצים שם \"התחל צילום\", והדף הופך לשלט של המשחק.")
                        Text("אפשר לסגור את החלון הזה: החיבור נשאר פתוח והאייפון לא ננעל כל עוד מסך ההכנה פתוח. הקוד קבוע, כך שקישור שנשמר בטלפון השני יעבוד גם במשחק הבא.")
                            .foregroundStyle(.secondary)
                        Button {
                            zoomHere = true
                        } label: {
                            Label("סמן כאן בהגדלה", systemImage: "plus.magnifyingglass").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .disabled(vm.markLocalURL == nil)
                    }
                    .font(.callout)
                }
                .padding()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("סיום") { dismiss() } }
            }
            .fullScreenCover(isPresented: $zoomHere) {
                NavigationStack {
                    if let url = vm.markLocalURL {
                        MarkingWebView(url: url).ignoresSafeArea(edges: .bottom)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { zoomHere = false } } }
                    }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { vm.startMarking() }
    }
}

/// The marking page in a zoomable web view (pinch to zoom, one finger to mark).
struct MarkingWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.scrollView.minimumZoomScale = 1
        view.scrollView.maximumZoomScale = 6
        view.isOpaque = false
        view.backgroundColor = .black
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
