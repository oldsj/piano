import SwiftUI

/// Fixed moments of the game, for screenshots and for looking at one screen without playing to
/// it. The preview app and the example app use them; the game does not.
@MainActor
public enum DemoScene: String, CaseIterable, Sendable {
    case songs
    /// A few notes into Twinkle, Twinkle.
    case waitMode = "wait-mode"
    /// Happy Birthday, two misses on one note: the hint is up.
    case waitModeHint = "wait-mode-hint"
    /// Hot Cross Buns, played through.
    case finished
    case setup

    public func view(world: WorldID, library: SongLibrary) -> AnyView {
        let theme = WorldTheme.theme(for: world)
        let layout = KeyboardLayout(range: .firstKeyboard, proportions: .mini)
        func play(_ session: WaitModeSession) -> AnyView {
            session.settle()
            return AnyView(PlayView(session: session, world: theme, layout: layout, onKeyPress: { _ in }, onPlayAgain: {}, onClose: {}))
        }
        func feed(_ session: WaitModeSession, _ notes: [Int]) {
            for n in notes { session.handle(NoteEvent(note: n, time: 0, source: .touch)) }
        }
        switch self {
        case .songs:
            let store = DemoData.store(songIDs: library.songs.map(\.id))
            let player = store.players.first { $0.world == world } ?? store.players[0]
            return AnyView(ZStack {
                WorldBackdrop(world).ignoresSafeArea()
                SongListView(player: player, world: theme, songs: library.songs(in: world), onSelect: { _ in })
            })
        case .waitMode:
            let session = WaitModeSession(song: library.song(id: "twinkle-twinkle")!, input: nil)
            feed(session, session.song.notes.prefix(3).map(\.pitch))
            return play(session)
        case .waitModeHint:
            let session = WaitModeSession(song: library.song(id: "happy-birthday")!, input: nil)
            feed(session, session.song.notes.prefix(8).map(\.pitch))
            let target = session.song.notes[8].pitch
            feed(session, [target + 2, target - 2])
            return play(session)
        case .finished:
            let session = WaitModeSession(song: library.song(id: "hot-cross-buns")!, input: nil)
            feed(session, session.song.notes.map(\.pitch))
            return play(session)
        case .setup:
            return AnyView(ProfileSetupView(position: 1, onDone: { _, _, _ in }))
        }
    }
}
