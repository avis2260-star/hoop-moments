#if canImport(SwiftUI) && os(iOS)
import Camera
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// "Moments from a video": pick a video from the gallery, analyse it like a game, open the results.
struct ImportVideoScreen: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var picked: PhotosPickerItem?
    @State private var loading = false
    @State private var error: String?
    @State private var showResults = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()
                if let phase = vm.importPhase {
                    progress(phase)
                } else if loading {
                    ProgressView().controlSize(.large)
                    Text("טוען את הסרטון מהגלריה…").font(.headline)
                    Text("סרטון ארוך יכול לקחת דקה או שתיים.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "film.stack").font(.system(size: 56)).foregroundStyle(.orange)
                    Text("רגעים מסרטון").font(.title2.bold())
                    Text("בוחרים סרטון של משחק מהגלריה, והאפליקציה מוצאת בו את הרגעים בדיוק כמו במשחק חי: תמונות, קליפים ואלבומים אישיים.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Text("הניתוח לוקח בערך שליש מאורך הסרטון. השאירו את האפליקציה פתוחה ואת הטלפון בטעינה. סימוני הסל, הלוח והמגרש לא חלים על סרטון מהגלריה.")
                        .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    PhotosPicker(selection: $picked, matching: .videos, preferredItemEncoding: .current) {
                        Label("בחר סרטון", systemImage: "photo.on.rectangle").font(.headline).frame(maxWidth: 280)
                    }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.large)
                    if let error, !error.isEmpty {
                        Text("לא הצלחתי לנתח את הסרטון: \(error)").font(.footnote).foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                Spacer()
            }
            .padding(24)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if vm.importPhase == nil && !loading { Button("סגור") { dismiss() } }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .interactiveDismissDisabled(vm.importPhase != nil || loading)
        .onChange(of: picked) { item in
            guard let item else { return }
            picked = nil
            load(item)
        }
        .fullScreenCover(isPresented: $showResults) {
            ResultsScreen(vm: vm) {
                showResults = false
                vm.closePastGame()
                dismiss()
            }
        }
    }

    @ViewBuilder private func progress(_ phase: VideoImportSession.Phase) -> some View {
        switch phase {
        case let .analysing(p):
            ProgressView(value: p).progressViewStyle(.linear).tint(.orange).frame(maxWidth: 320)
            Text("מנתח את הסרטון… \(Int(p * 100))%").font(.headline.monospacedDigit())
            Text("השאירו את האפליקציה פתוחה. המסך לא ייכבה.").font(.footnote).foregroundStyle(.secondary)
            Button("ביטול", role: .destructive) { vm.cancelImport() }.buttonStyle(.bordered)
        case let .finishing(text):
            ProgressView().controlSize(.large)
            Text("כמעט מוכן…").font(.headline)
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func load(_ item: PhotosPickerItem) {
        error = nil
        loading = true
        item.loadTransferable(type: PickedMovie.self) { result in
            DispatchQueue.main.async {
                loading = false
                switch result {
                case let .success(movie?):
                    vm.importVideo(movie.url) { outcome in
                        if outcome == nil { showResults = true } else { error = outcome }
                    }
                case .success(nil):
                    error = "הסרטון לא נטען"
                case let .failure(e):
                    error = e.localizedDescription
                }
            }
        }
    }
}

/// A gallery video copied into the app's temporary folder (the picker's own copy disappears after loading).
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}
#endif
