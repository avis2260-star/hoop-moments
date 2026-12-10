#if canImport(SwiftUI) && os(iOS)
import Moments
import SwiftUI

/// Every finished game on the phone, newest first: open one for its moments, albums, highlight videos
/// and sending; swipe to delete (with a confirmation).
struct PastGamesScreen: View {
    @ObservedObject var vm: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var opened: ArchivedGame?
    @State private var deleting: ArchivedGame?

    var body: some View {
        NavigationStack {
            Group {
                if vm.pastGames.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "sportscourt").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("אין עדיין משחקים שמורים").font(.headline)
                        Text("אחרי כל משחק, הרגעים שנבחרו יופיעו כאן לפי תאריך.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    List {
                        ForEach(vm.pastGames) { game in
                            Button {
                                vm.openPastGame(game)
                                opened = game
                            } label: { GameRow(game: game) }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button(role: .destructive) { deleting = game } label: { Label("מחק", systemImage: "trash") }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("משחקים קודמים")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("סגור") { dismiss() } }
            }
            .confirmationDialog("למחוק את המשחק?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { game in
                Button("מחק את \(game.isEmpty ? "המשחק" : "כל הרגעים של המשחק")", role: .destructive) { vm.deletePastGame(game) }
                Button("ביטול", role: .cancel) {}
            } message: { _ in
                Text("התמונות והקליפים יימחקו מהאפליקציה. מה ששמרתם כבר באפליקציית תמונות יישאר שם.")
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { vm.refreshPastGames() }
        .fullScreenCover(item: $opened) { _ in
            ResultsScreen(vm: vm) {
                opened = nil
                vm.closePastGame()
            }
        }
    }
}

private struct GameRow: View {
    let game: ArchivedGame

    private var dateText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "he_IL")
        f.dateFormat = "EEEE, d.M.yyyy · HH:mm"
        return f.string(from: game.date)
    }

    private var cover: URL? {
        if let p = game.photos.first(where: \.isBasket) ?? game.photos.first { return game.directory.appendingPathComponent(p.fileName) }
        return game.clips.first.map { game.directory.appendingPathComponent($0) }
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let cover {
                    Thumbnail(url: cover)
                } else {
                    Rectangle().fill(.gray.opacity(0.2)).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(game.title?.isEmpty == false ? game.title! : "משחק").font(.headline)
                Text(dateText).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if !game.photos.isEmpty { Label("\(game.photos.count)", systemImage: "photo") }
                    if !game.clips.isEmpty { Label("\(game.clips.count)", systemImage: "film") }
                    if game.ourBaskets > 0 { Text("🏀 \(game.ourBaskets)") }
                    if !game.highlights.isEmpty { Label("\(game.highlights.count)", systemImage: "play.rectangle") }
                    if game.isEmpty { Text("לא נקלטו רגעים") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif
