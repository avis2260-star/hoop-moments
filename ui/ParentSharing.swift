#if canImport(SwiftUI) && os(iOS)
import Camera
import MessageUI
import Moments
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Messages composer with the parent's number, the text and the attachments filled in.
/// The user only presses Send (iOS never lets an app send by itself).
struct MessageComposer: UIViewControllerRepresentable {
    let message: ParentMessage
    let directory: URL
    let done: (MessageComposeResult) -> Void

    static var canSend: Bool { MFMessageComposeViewController.canSendText() && MFMessageComposeViewController.canSendAttachments() }

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.messageComposeDelegate = context.coordinator
        if let r = message.recipient { vc.recipients = [r] }
        vc.body = message.text
        for name in message.attachments {
            let url = directory.appendingPathComponent(name)
            let type = UTType(filenameExtension: url.pathExtension)?.identifier ?? UTType.data.identifier
            if let data = try? Data(contentsOf: url) {
                vc.addAttachmentData(data, typeIdentifier: type, filename: name)
            }
        }
        return vc
    }

    func updateUIViewController(_ vc: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: (MessageComposeResult) -> Void
        init(done: @escaping (MessageComposeResult) -> Void) { self.done = done }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            done(result)
        }
    }
}

/// System share sheet (WhatsApp, Mail, AirDrop…) with text + files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in done() }
        return vc
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// After the game: one row per player — make their highlight video, send everything to the parent.
struct ParentSendingSection: View {
    @ObservedObject var vm: GameViewModel
    let directory: URL
    @State private var composing: ParentMessage?
    @State private var sharing: ParentMessage?
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("שליחה להורים").font(.headline)
            Text("לכל שחקן: סרטון אישי והתמונות הכי טובות, מוכנים לשליחה. נשאר רק ללחוץ 'שלח'.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("מוזיקה לסרטון", selection: $vm.highlightMusic) {
                ForEach(HighlightMusic.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("בסרטון: שם השחקן בפתיחה, סלים בהילוך איטי, וכרטיס סיום עם מה שעשה.")
                .font(.caption).foregroundStyle(.secondary)
            if let note { Text(note).font(.footnote).foregroundStyle(.orange) }
            if vm.albums.allSatisfy(\.isEmpty) {
                Text("אין עדיין רגעים של שחקנים מהרשימה במשחק הזה.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(vm.albums.filter { !$0.isEmpty }) { album in
                HStack(spacing: 10) {
                    Text("\(album.player.number)").font(.headline.monospacedDigit()).frame(width: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.player.name.isEmpty ? "שחקן" : album.player.name)
                        Text(status(album)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vm.highlights[album.player.number] == nil {
                        Button {
                            if album.clips.isEmpty {
                                note = "לשחקן \(album.player.displayName) אין קליפים. הסרטון האישי נבנה מקליפים: בהגדרות בחרו 'קליפים' או 'תמונות וקליפים' לפני המשחק."
                            } else {
                                vm.makeHighlight(for: album)
                            }
                        } label: { Image(systemName: "film.stack") }
                            .opacity(album.clips.isEmpty ? 0.4 : 1)
                            .disabled(vm.highlightsInProgress.contains(album.player.number))
                            .accessibilityLabel(album.clips.isEmpty ? "סרטון אישי (אין קליפים)" : "צור סרטון אישי")
                    }
                    if let url = vm.highlights[album.player.number] {
                        ShareLink(item: url) { Image(systemName: "play.rectangle.fill") }
                            .accessibilityLabel("הסרטון האישי")
                    }
                    Button {
                        let message = vm.parentMessage(for: album)
                        if message.recipient != nil && MessageComposer.canSend { composing = message } else { sharing = message }
                    } label: {
                        Image(systemName: vm.sentToParents.contains(album.player.number) ? "checkmark.circle.fill" : "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(vm.sentToParents.contains(album.player.number) ? .green : .orange)
                    .accessibilityLabel("שלח להורים")
                }
                Divider()
            }
            Button("צור סרטון אישי לכל השחקנים") {
                if vm.albums.allSatisfy({ $0.clips.isEmpty }) {
                    note = "אין קליפים במשחק הזה, ולכן אין ממה לבנות סרטון. בהגדרות בחרו 'קליפים' או 'תמונות וקליפים' לפני המשחק."
                } else {
                    note = nil
                    vm.makeAllHighlights()
                }
            }
            .disabled(!vm.highlightsInProgress.isEmpty)
        }
        .sheet(item: $composing) { message in
            MessageComposer(message: message, directory: directory) { result in
                if result == .sent { vm.sentToParents.insert(message.player.number) }
                composing = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: $sharing) { message in
            ShareSheet(items: [message.text as Any] + message.attachments.map { directory.appendingPathComponent($0) as Any }) {
                vm.sentToParents.insert(message.player.number)
                sharing = nil
            }
        }
    }

    private func status(_ album: PlayerAlbum) -> String {
        var parts = ["\(album.photos.count) תמונות", "\(album.clips.count) קליפים"]
        if vm.highlightsInProgress.contains(album.player.number) { parts.append("יוצר סרטון…") }
        else if vm.highlights[album.player.number] != nil { parts.append("סרטון מוכן") }
        if album.player.parentPhone == nil { parts.append("אין טלפון של הורה") }
        return parts.joined(separator: " · ")
    }
}

extension ParentMessage: Identifiable {
    public var id: Int { player.number }
}
#endif
