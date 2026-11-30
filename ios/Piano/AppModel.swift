import GameKit
import Observation
import PianoKit
import PitchKit
import SwiftUI

/// Everything the app shares: the one keyboard profile, the songs, the players, the microphone.
@MainActor
@Observable
final class AppModel {
    /// The only keyboard so far. Kept as data (PitchKit's `KeyboardProfile`) so more can follow;
    /// there is no picker yet.
    let profile = KeyboardProfile.yamahaPSSE30
    let library: SongLibrary
    let store: PlayerStore
    let audio: AudioInput
    let listen: ListenModel

    /// Whether the first-launch screen has been seen.
    var introSeen: Bool {
        didSet { UserDefaults.standard.set(introSeen, forKey: "introSeen") }
    }

    init(store: PlayerStore? = nil, introSeen: Bool? = nil) {
        let profile = KeyboardProfile.yamahaPSSE30
        let audio = AudioInput(profile: profile)
        self.audio = audio
        self.listen = ListenModel(input: audio)
        // A song file that does not load is a build error, not something to carry on past.
        self.library = try! SongLibrary.bundled()
        self.store = store ?? PlayerStore(fileURL: PlayerStore.standardFileURL())
        self.introSeen = introSeen ?? UserDefaults.standard.bool(forKey: "introSeen")
    }

    /// The game's microphone input: shares the one `AudioInput`.
    func makeListening() -> any LiveNoteInput { MicrophoneNoteInput(source: audio) }

    /// Asks for the microphone now (the first-launch screen), so the first song does not have to.
    /// Returns nil when it works, or what to tell the player.
    func checkListening() async -> String? {
        do {
            _ = try await audio.start()
            audio.stop()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "Listening could not start."
        }
    }
}
