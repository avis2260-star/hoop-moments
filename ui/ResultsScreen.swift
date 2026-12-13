#if canImport(SwiftUI) && os(iOS)
import AppState
import AVKit
import Camera
import Capture
import Moments
import Photos
import SwiftUI
import UIKit

/// End of the game: what the app chose, per-player albums, save to Photos, share.
public struct ResultsScreen: View {
    @ObservedObject var vm: GameViewModel
    /// Set when showing a past game: "close" instead of "new game".
    var onClose: (() -> Void)?
    @State private var saveMessage: String?
    @State private var saving = false
    @State private var diagnosticsZip: URL?

    public init(vm: GameViewModel, onClose: (() -> Void)? = nil) {
        self.vm = vm
        self.onClose = onClose
    }

    private let grid = [GridItem(.adaptive(minimum: 110), spacing: 4)]

    public var body: some View {
        NavigationStack {
            if let result = vm.result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary(result)
                        if result.photos.isEmpty && result.clips.isEmpty {
                            Label("לא נקלטו רגעים במשחק הזה. בדרך כלל זה קורה כשאין שחקנים בתמונה, או כשצבע החולצה לא תואם. במסך ההצבה בודקים שיש מסגרות סביב השחקנים.",
                                  systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !vm.albums.isEmpty {
                            ParentSendingSection(vm: vm, directory: result.directory)
                            albumsSection(result)
                        }
                        if let banner = vm.banner {
                            Text("\(banner.title): \(banner.message)").font(.footnote).foregroundStyle(.red)
                        }
                        Text("כל הרגעים").font(.headline)
                        MediaGrid(directory: result.directory, photos: result.photos, clips: result.clips, vm: vm)
                        if !result.problems.isEmpty {
                            Text("\(result.problems.count) קבצים לא עובדו").font(.footnote).foregroundStyle(.secondary)
                        }
                        if vm.diagnosticsURL != nil {
                            VStack(alignment: .leading, spacing: 4) {
                                if let zip = diagnosticsZip {
                                    ShareLink(item: zip) {
                                        Label("שלח קובץ אבחון", systemImage: "stethoscope")
                                    }
                                } else {
                                    Button {
                                        diagnosticsZip = vm.diagnosticsZip()
                                    } label: {
                                        Label("הכן קובץ אבחון", systemImage: "stethoscope")
                                    }
                                }
                                Text("קובץ ZIP אחד וקטן, שמתאים למייל: כמה רגעים נקלטו, חום וסוללה, זיהוי סלים וניקוד, ותמונות קטנות של לוח התוצאות בלבד. בלי תמונות של אנשים, בלי שמות ובלי טלפונים. עוזר לכוון את הזיהוי.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                    }
                    .padding()
                }
                .navigationTitle(onClose == nil ? "הרגעים מהמשחק" : (vm.resultTitle ?? "משחק קודם"))
                .navigationBarTitleDisplayMode(onClose == nil ? .large : .inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        let items = urls(result, photos: result.photos, clips: result.clips)
                        if items.isEmpty {
                            Button { saveMessage = "אין עדיין מה לשתף: לא נשמרו תמונות או קליפים במשחק הזה." } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("שיתוף (אין רגעים)")
                        } else {
                            ShareLink(items: items) { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("שתף את כל הרגעים")
                        }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        if let onClose {
                            Button("סגור", action: onClose)
                        } else {
                            Button("משחק חדש") { vm.newGame() }
                        }
                    }
                }
            } else {
                // hoop mode: plain count, files are in the session folder
                VStack(spacing: 12) {
                    Text("הצילום הסתיים").font(.title2.bold())
                    if case let .results(photos, _) = vm.flow.phase { Text("\(photos) תמונות נשמרו") }
                    Button("משחק חדש") { vm.newGame() }.buttonStyle(.borderedProminent).tint(.orange)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func summary(_ r: GameResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                Stat(value: r.photos.count, label: "תמונות")
                Stat(value: r.clips.count, label: "קליפים")
                if !r.baskets.isEmpty {
                    Stat(value: r.baskets.filter { $0.side != .theirs }.count, label: "סלים שלנו")
                }
            }
            Button {
                save(r, photos: r.photos, clips: r.clips, album: gameAlbumName)
            } label: {
                Label(saving ? "שומר…" : "שמור הכול בתמונות", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(saving)
            if let game = r.fullGame {
                Button {
                    saving = true
                    saveMessage = "שומר את המשחק המלא… (זה יכול לקחת דקה)"
                    PhotosSaver.save(photos: [], videos: [r.directory.appendingPathComponent(game)],
                                     album: gameAlbumName) { outcome in
                        saving = false
                        switch outcome {
                        case .success(_, let inAlbum):
                            saveMessage = inAlbum ? "המשחק המלא נשמר בתמונות › אלבומים › רגעים › \(gameAlbumName)"
                                : "המשחק המלא נשמר באפליקציית תמונות"
                        case .denied: saveMessage = "אין הרשאה לשמור בתמונות. אפשר לאשר בהגדרות > פרטיות > תמונות."
                        case let .failed(m): saveMessage = "שמירת המשחק נכשלה: \(m)"
                        }
                    }
                } label: {
                    Label("שמור משחק מלא לגלריה" + fullGameSize(r.directory.appendingPathComponent(game)),
                          systemImage: "film.stack").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(saving)
            }
            if let saveMessage { Text(saveMessage).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func albumsSection(_ r: GameResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("אלבומים אישיים").font(.headline)
            ForEach(vm.albums) { album in
                NavigationLink {
                    PlayerAlbumScreen(album: album, directory: r.directory, vm: vm) { save(r, photos: album.photos, clips: album.clips, album: "\(gameAlbumName) · \(album.player.displayName)") }
                } label: {
                    HStack {
                        Text("\(album.player.number)").font(.headline.monospacedDigit()).frame(width: 34)
                        Text(album.player.name.isEmpty ? "שחקן" : album.player.name)
                        Spacer()
                        Text(album.isEmpty ? "אין רגעים" : "\(album.photos.count) תמונות · \(album.clips.count) קליפים")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(album.isEmpty)
                Divider()
            }
        }
    }

    /// "משחק נגד מכבי · 10.12.2026" — one album per game in the Photos folder "רגעים".
    private var gameAlbumName: String {
        let f = DateFormatter()
        f.dateFormat = "d.M.yyyy"
        let date = f.string(from: vm.gameDate ?? Date())
        if let title = vm.resultTitle, !title.isEmpty { return "\(title) · \(date)" }
        return "משחק · \(date)"
    }

    private func fullGameSize(_ url: URL) -> String {
        guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, bytes > 0 else { return "" }
        return " (" + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) + ")"
    }

    private func save(_ r: GameResult, photos: [SavedMoment], clips: [String], album: String) {
        guard !photos.isEmpty || !clips.isEmpty else {
            saveMessage = "אין עדיין תמונות או קליפים לשמור."
            return
        }
        saving = true
        PhotosSaver.save(photos: photos.map { r.directory.appendingPathComponent($0.fileName) },
                         videos: clips.map { r.directory.appendingPathComponent($0) }, album: album) { outcome in
            saving = false
            switch outcome {
            case let .success(n, inAlbum):
                saveMessage = inAlbum ? "נשמרו \(n) פריטים בתמונות › אלבומים › רגעים › \(album)"
                    : "נשמרו \(n) פריטים באפליקציית תמונות (בלי אלבום: אין הרשאה מלאה לתמונות)"
            case .denied: saveMessage = "אין הרשאה לשמור בתמונות. אפשר לאשר בהגדרות > פרטיות > תמונות."
            case let .failed(m): saveMessage = "השמירה נכשלה: \(m)"
            }
        }
    }
}

func urls(_ r: GameResult, photos: [SavedMoment], clips: [String]) -> [URL] {
    photos.map { r.directory.appendingPathComponent($0.fileName) } + clips.map { r.directory.appendingPathComponent($0) }
}

/// A number that counts up when the results appear.
struct Stat: View {
    let value: Int
    let label: String
    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading) {
            Text("\(shown)").font(.largeTitle.bold().monospacedDigit())
                .contentTransition(.numericText())
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label)")
        .onAppear {
            guard !reduceMotion else { shown = value; return }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.8).delay(0.2)) { shown = value }
        }
    }
}

struct PlayerAlbumScreen: View {
    let opened: PlayerAlbum
    let directory: URL
    @ObservedObject var vm: GameViewModel
    let saveAll: () -> Void

    init(album: PlayerAlbum, directory: URL, vm: GameViewModel, saveAll: @escaping () -> Void) {
        opened = album
        self.directory = directory
        self.vm = vm
        self.saveAll = saveAll
    }

    /// Follows "מי זה?" corrections made while the album is open.
    private var album: PlayerAlbum { vm.albums.first { $0.id == opened.id } ?? opened }

    var body: some View {
        ScrollView {
            MediaGrid(directory: directory, photos: album.photos, clips: album.clips, vm: vm).padding()
        }
        .navigationTitle(album.player.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: saveAll) { Image(systemName: "square.and.arrow.down") }.accessibilityLabel("שמור בתמונות")
                ShareLink(items: album.photos.map { directory.appendingPathComponent($0.fileName) }
                    + album.clips.map { directory.appendingPathComponent($0) }) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

/// Thumbnails of photos and clips; tap opens the full photo / plays the clip.
struct MediaGrid: View {
    let directory: URL
    let photos: [SavedMoment]
    let clips: [String]
    /// Set: the full photo / clip gets a "מי זה?" menu.
    var vm: GameViewModel? = nil
    private let grid = [GridItem(.adaptive(minimum: 110), spacing: 4)]

    var body: some View {
        LazyVGrid(columns: grid, spacing: 4) {
            ForEach(photos, id: \.index) { m in
                let url = directory.appendingPathComponent(m.fileName)
                NavigationLink { PhotoDetail(url: url).toolbar { WhoIsMenu(vm: vm, fileName: m.fileName) } } label: {
                    Thumbnail(url: url).overlay(alignment: .topLeading) {
                        if m.isBasket {
                            Text("🏀 סל").font(.caption2.bold()).padding(4)
                                .background(.orange, in: RoundedRectangle(cornerRadius: 6)).padding(4)
                        }
                    }
                }
            }
            ForEach(clips, id: \.self) { name in
                let url = directory.appendingPathComponent(name)
                NavigationLink {
                    VideoPlayer(player: AVPlayer(url: url)).ignoresSafeArea()
                        .toolbar { WhoIsMenu(vm: vm, fileName: name) }
                } label: {
                    ZStack {
                        Rectangle().fill(.black).aspectRatio(16 / 9, contentMode: .fit)
                        Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white)
                    }
                }
            }
        }
    }
}

/// "מי זה?" — reassign the moment to another player on the roster (or to none of them).
struct WhoIsMenu: ToolbarContent {
    let vm: GameViewModel?
    let fileName: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if let vm, !vm.albums.isEmpty {
                let current = vm.playerNumber(of: fileName)
                Menu {
                    ForEach(vm.albums.map(\.player)) { p in
                        Button { vm.correctPlayer(fileName: fileName, number: p.number) } label: {
                            if current == p.number { Label(p.displayName, systemImage: "checkmark") } else { Text(p.displayName) }
                        }
                    }
                    Divider()
                    Button { vm.correctPlayer(fileName: fileName, number: nil) } label: {
                        if current == nil { Label("לא אחד מהשחקנים", systemImage: "checkmark") } else { Text("לא אחד מהשחקנים") }
                    }
                } label: {
                    Label(current.map { "מי זה? (\($0))" } ?? "מי זה?", systemImage: "person.crop.circle.badge.questionmark")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.gray.opacity(0.2))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipped()
        .task(id: url) {
            image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 320, height: 180))
            }.value
        }
    }
}

struct PhotoDetail: View {
    let url: URL
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = UIImage(contentsOfFile: url.path) { Image(uiImage: img).resizable().scaledToFit() }
        }
        .toolbar { ShareLink(item: url) }
    }
}

/// Saves into the Photos library with add-only permission.
/// Saves to the Photos app, organised: folder "רגעים" › one album per game (and per player).
/// Without full library access (needed to create albums) the items are saved without an album.
enum PhotosSaver {
    enum Outcome { case success(Int, inAlbum: Bool), denied, failed(String) }
    static let folderName = "רגעים"

    static func save(photos: [URL], videos: [URL], album: String, completion: @escaping (Outcome) -> Void) {
        let done: (Outcome) -> Void = { o in DispatchQueue.main.async { completion(o) } }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            if status == .authorized {
                saveIntoAlbum(photos: photos, videos: videos, album: album) { ok in
                    if ok { done(.success(photos.count + videos.count, inAlbum: true)) }
                    else { saveLoose(photos: photos, videos: videos, done: done) }  // album failed: still save
                }
            } else {
                saveLoose(photos: photos, videos: videos, done: done)
            }
        }
    }

    private static func saveLoose(photos: [URL], videos: [URL], done: @escaping (Outcome) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return done(.denied) }
            PHPhotoLibrary.shared().performChanges({
                for url in photos { PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil) }
                for url in videos { PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil) }
            }) { ok, error in
                done(ok ? .success(photos.count + videos.count, inAlbum: false) : .failed(error?.localizedDescription ?? "?"))
            }
        }
    }

    private static func saveIntoAlbum(photos: [URL], videos: [URL], album: String, completion: @escaping (Bool) -> Void) {
        let existingFolder = fetchFolder()
        let existingAlbum = fetchAlbum(named: album, in: existingFolder)
        PHPhotoLibrary.shared().performChanges({
            // folder "רגעים" (created once)
            var folderRequest: PHCollectionListChangeRequest?
            if let f = existingFolder { folderRequest = PHCollectionListChangeRequest(for: f) }
            else { folderRequest = PHCollectionListChangeRequest.creationRequestForCollectionList(withTitle: folderName) }
            // the game's / player's album inside it
            let albumRequest: PHAssetCollectionChangeRequest?
            if let a = existingAlbum {
                albumRequest = PHAssetCollectionChangeRequest(for: a)
            } else {
                let create = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: album)
                folderRequest?.addChildCollections([create.placeholderForCreatedAssetCollection] as NSArray)
                albumRequest = create
            }
            var placeholders: [PHObjectPlaceholder] = []
            for url in photos {
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: .photo, fileURL: url, options: nil)
                if let p = r.placeholderForCreatedAsset { placeholders.append(p) }
            }
            for url in videos {
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: .video, fileURL: url, options: nil)
                if let p = r.placeholderForCreatedAsset { placeholders.append(p) }
            }
            albumRequest?.addAssets(placeholders as NSArray)
        }) { ok, _ in completion(ok) }
    }

    private static func fetchFolder() -> PHCollectionList? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle = %@", folderName)
        return PHCollectionList.fetchCollectionLists(with: .folder, subtype: .any, options: options).firstObject
    }

    private static func fetchAlbum(named name: String, in folder: PHCollectionList?) -> PHAssetCollection? {
        guard let folder else { return nil }
        let children = PHCollection.fetchCollections(in: folder, options: nil)
        var found: PHAssetCollection?
        children.enumerateObjects { c, _, stop in
            if let a = c as? PHAssetCollection, a.localizedTitle == name {
                found = a
                stop.pointee = true
            }
        }
        return found
    }
}
#endif
