import SwiftUI

/// The whole game for the people using it: pick or make a player, pick a song, play it. The app
/// puts this in its window; the preview does the same. Nothing here needs a network.
public struct GameKitRootView: View {
    @Bindable var store: PlayerStore
    let library: SongLibrary
    let range: KeyboardRange
    let proportions: KeyProportions
    let stickers: [Int: StickerMark]

    @State private var playing: Song?
    @State private var attempt = 0
    @State private var addingPlayer = false

    public init(
        store: PlayerStore, library: SongLibrary, range: KeyboardRange = .firstKeyboard,
        proportions: KeyProportions = .mini, stickers: [Int: StickerMark] = [:]
    ) {
        self.store = store
        self.library = library
        self.range = range
        self.proportions = proportions
        self.stickers = stickers
    }

    public var body: some View {
        Group {
            if let player = store.current, !addingPlayer {
                if let song = playing {
                    PlayHost(
                        song: song, player: player, store: store, layout: KeyboardLayout(range: range, proportions: proportions),
                        stickers: stickers, attempt: $attempt, onClose: { playing = nil })
                        .id("\(song.id)-\(attempt)")
                } else {
                    home(player)
                }
            } else {
                ProfileSetupView(
                    position: store.players.count + 1, canCancel: !store.players.isEmpty,
                    onDone: { name, color, world in
                        let p = store.add(name: name, color: color, world: world)
                        store.currentID = p.id
                        addingPlayer = false
                    },
                    onCancel: { addingPlayer = false })
            }
        }
        .preferredColorScheme(.dark)
    }

    private func home(_ player: Player) -> some View {
        let theme = WorldTheme.theme(for: player.world)
        return ZStack {
            WorldBackdrop(player.world).ignoresSafeArea()
            VStack(spacing: 0) {
                PlayerBar(store: store, player: player, theme: theme, onAdd: { addingPlayer = true })
                SongListView(player: player, world: theme, songs: library.songs(in: player.world)) { song in
                    attempt = 0
                    playing = song
                }
            }
        }
    }
}

private struct PlayerBar: View {
    @Bindable var store: PlayerStore
    let player: Player
    let theme: WorldTheme
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ForEach(store.players) { p in
                Button { store.currentID = p.id } label: {
                    HStack(spacing: 8) {
                        Circle().fill(p.color.color).frame(width: 14, height: 14)
                        Text(p.name).font(theme.bodyFont.weight(.semibold))
                    }
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Capsule().fill(p.id == player.id ? theme.accent.opacity(0.3) : theme.surface))
                    .overlay(Capsule().stroke(p.id == player.id ? theme.accent : theme.surfaceStroke.opacity(0.5), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(p.id == player.id ? .isSelected : [])
            }
            Button(action: onAdd) { Image(systemName: "plus").padding(10) }
                .buttonStyle(.plain).foregroundStyle(theme.text)
                .background(Circle().fill(theme.surface)).overlay(Circle().stroke(theme.surfaceStroke.opacity(0.5)))
                .accessibilityLabel("Add a player")
            Spacer()
            Menu {
                ForEach(WorldID.allCases) { w in
                    Button(WorldTheme.theme(for: w).name) { store.update(player.id) { $0.world = w } }
                }
            } label: {
                Label(theme.name, systemImage: "globe").font(theme.bodyFont.weight(.semibold)).foregroundStyle(theme.text)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Capsule().fill(theme.surface)).overlay(Capsule().stroke(theme.surfaceStroke.opacity(0.5)))
            }
            .menuStyle(.button).buttonStyle(.plain)
        }
        .padding(.horizontal, 28).padding(.top, 14)
    }
}

/// Owns one play-through: the session, its touch input, and recording the result.
private struct PlayHost: View {
    let song: Song
    let player: Player
    let store: PlayerStore
    let layout: KeyboardLayout
    let stickers: [Int: StickerMark]
    @Binding var attempt: Int
    let onClose: () -> Void

    @State private var input = TouchNoteInput()
    @State private var session: WaitModeSession?

    var body: some View {
        let theme = WorldTheme.theme(for: player.world)
        Group {
            if let session {
                PlayView(
                    session: session, world: theme, layout: layout, stickers: stickers,
                    onKeyPress: { input.press($0) }, onPlayAgain: { attempt += 1 }, onClose: onClose)
                    .task { await session.run() }
                    .onChange(of: session.phase) { _, phase in
                        if case .finished(let summary) = phase {
                            store.recordFinish(player: player.id, songID: song.id, stars: summary.stars)
                        }
                    }
            } else {
                Color.clear
            }
        }
        .onAppear { session = WaitModeSession(song: song, input: input) }
        .onDisappear { input.finish() }
    }
}
