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
    @State private var saveMessage: String?
    @State private var saving = false

    public init(vm: GameViewModel) {
        self.vm = vm
    }

    private let grid = [GridItem(.adaptive(minimum: 110), spacing: 4)]

    public var body: some View {
        NavigationStack {
            if let result = vm.result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary(result)
                        if !vm.albums.isEmpty {
                            ParentSendingSection(vm: vm, directory: result.directory)
                            albumsSection(result)
                        }
                        if let banner = vm.banner {
                            Text("\(banner.title): \(banner.message)").font(.footnote).foregroundStyle(.red)
                        }
                        Text("כל הרגעים").font(.headline)
                        MediaGrid(directory: result.directory, photos: result.photos, clips: result.clips)
                        if !result.problems.isEmpty {
                            Text("\(result.problems.count) קבצים לא עובדו").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                }
                .navigationTitle("הרגעים מהמשחק")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(items: urls(result, photos: result.photos, clips: result.clips)) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("משחק חדש") { vm.newGame() }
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
                save(r, photos: r.photos, clips: r.clips)
            } label: {
                Label(saving ? "שומר…" : "שמור הכול בתמונות", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(saving)
            if let saveMessage { Text(saveMessage).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func albumsSection(_ r: GameResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("אלבומים אישיים").font(.headline)
            ForEach(vm.albums) { album in
                NavigationLink {
                    PlayerAlbumScreen(album: album, directory: r.directory) { save(r, photos: album.photos, clips: album.clips, album: album.player.name) }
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

    private func save(_ r: GameResult, photos: [SavedMoment], clips: [String], album: String? = nil) {
        saving = true
        PhotosSaver.save(photos: photos.map { r.directory.appendingPathComponent($0.fileName) },
                         videos: clips.map { r.directory.appendingPathComponent($0) }) { outcome in
            saving = false
            switch outcome {
            case let .success(n): saveMessage = "נשמרו \(n) פריטים באפליקציית תמונות" + (album.map { " (\($0))" } ?? "")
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
    let album: PlayerAlbum
    let directory: URL
    let saveAll: () -> Void

    var body: some View {
        ScrollView {
            MediaGrid(directory: directory, photos: album.photos, clips: album.clips).padding()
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
    private let grid = [GridItem(.adaptive(minimum: 110), spacing: 4)]

    var body: some View {
        LazyVGrid(columns: grid, spacing: 4) {
            ForEach(photos, id: \.index) { m in
                let url = directory.appendingPathComponent(m.fileName)
                NavigationLink { PhotoDetail(url: url) } label: {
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
                NavigationLink { VideoPlayer(player: AVPlayer(url: url)).ignoresSafeArea() } label: {
                    ZStack {
                        Rectangle().fill(.black).aspectRatio(16 / 9, contentMode: .fit)
                        Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white)
                    }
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
enum PhotosSaver {
    enum Outcome { case success(Int), denied, failed(String) }

    static func save(photos: [URL], videos: [URL], completion: @escaping (Outcome) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                return DispatchQueue.main.async { completion(.denied) }
            }
            PHPhotoLibrary.shared().performChanges({
                for url in photos { PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil) }
                for url in videos { PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil) }
            }) { ok, error in
                DispatchQueue.main.async {
                    completion(ok ? .success(photos.count + videos.count) : .failed(error?.localizedDescription ?? "?"))
                }
            }
        }
    }
}
#endif
