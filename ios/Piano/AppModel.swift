import GameKit
import Observation
import PianoKit
import PitchKit
import SwiftUI

/// Everything the app shares: the one keyboard profile, the songs, the players, the microphone.
@MainActor
@Observable
final class AppModel {
    /// The bundled keyboard. Kept as data (PitchKit's `KeyboardProfile`) so more can follow; there
    /// is no picker yet.
    static let bundledProfile = KeyboardProfile.yamahaPSSE30

    /// How many semitones (whole octaves) the parent has shifted the bundled profile, found by
    /// pressing the lowest key in the listening check. Stored on this device, over the bundled
    /// range: Yamaha names middle C "C3" where we say C4, and the real keys may sit an octave from
    /// the guess.
    private(set) var octaveShift: Int {
        didSet { UserDefaults.standard.set(octaveShift, forKey: "profileOctaveShift") }
    }

    /// The keys of the keyboard in use: the bundled profile, shifted.
    var profile: KeyboardProfile {
        Self.bundledProfile.shifted(bySemitones: octaveShift) ?? Self.bundledProfile
    }

    /// The bundled songs, moved by whole octaves to sit on those keys.
    var library: SongLibrary { bundledLibrary.fitted(to: profile.gameRange) }

    private let bundledLibrary: SongLibrary
    let store: PlayerStore
    let audio: MicrophoneSession
    let listen: ListenModel

    /// Whether the first-launch screen has been seen.
    var introSeen: Bool {
        didSet { UserDefaults.standard.set(introSeen, forKey: "introSeen") }
    }

    init(store: PlayerStore? = nil, introSeen: Bool? = nil) {
        let stored = UserDefaults.standard.integer(forKey: "profileOctaveShift")
        let shift = Self.bundledProfile.shifted(bySemitones: stored) == nil ? 0 : stored
        let profile = Self.bundledProfile.shifted(bySemitones: shift) ?? Self.bundledProfile
        let audio = MicrophoneSession(profile: profile, backend: AVAudioBackend())
        self.octaveShift = shift
        self.audio = audio
        self.listen = ListenModel(input: audio, profile: profile)
        // A song file that does not load is a build error, not something to carry on past.
        self.bundledLibrary = try! SongLibrary.bundled()
        self.store = store ?? PlayerStore(fileURL: PlayerStore.standardFileURL())
        self.introSeen = introSeen ?? UserDefaults.standard.bool(forKey: "introSeen")
    }

    /// The game's microphone input: shares the one `MicrophoneSession`.
    func makeListening() -> any LiveNoteInput { MicrophoneNoteInput(source: audio) }

    /// The lowest key was pressed and heard as `heard`: move the profile by whole octaves so its
    /// lowest key is that one. Returns the new lowest key, or nil when it was already right or the
    /// shift would leave the MIDI range.
    @discardableResult
    func setLowestKey(heard: Int) -> Int? {
        let extra = profile.octaveShift(forLowestKeyHeard: heard)
        guard extra != 0, Self.bundledProfile.shifted(bySemitones: octaveShift + extra) != nil else { return nil }
        octaveShift += extra
        applyProfile()
        return profile.lowestNote
    }

    func resetProfile() {
        octaveShift = 0
        applyProfile()
    }

    private func applyProfile() {
        audio.updateProfile(profile)
        listen.setProfile(profile)
    }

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
