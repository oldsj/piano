/// A keyboard the app can listen to: which keys it has and which voice to pick on it.
///
/// Notes are MIDI numbers (60 = middle C, which is C4).
public struct KeyboardProfile: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let displayName: String
    public let lowestNote: Int
    public let highestNote: Int
    /// The voice the app tells the player to pick on the keyboard.
    public let recommendedVoice: String
    /// Keys that carry a sticker, if the keyboard has any. Used later to draw them on screen and
    /// for a one-key-at-a-time calibration step.
    public let stickerKeys: [Int]?

    public init(
        id: String, displayName: String, lowestNote: Int, highestNote: Int,
        recommendedVoice: String, stickerKeys: [Int]? = nil
    ) {
        precondition(lowestNote < highestNote, "a keyboard has at least two keys")
        self.id = id
        self.displayName = displayName
        self.lowestNote = lowestNote
        self.highestNote = highestNote
        self.recommendedVoice = recommendedVoice
        self.stickerKeys = stickerKeys
    }

    public var notes: ClosedRange<Int> { lowestNote...highestNote }
    public var noteCount: Int { highestNote - lowestNote + 1 }

    public func contains(_ note: Int) -> Bool { notes.contains(note) }

    /// The lowest and highest fundamentals, a little beyond the keys, for the pitch search.
    public var frequencyRange: ClosedRange<Float> {
        Note.frequency(lowestNote - 1)...Note.frequency(highestNote + 1)
    }

    /// Yamaha Remie PSS-E30: 37 mini keys, F to F, built-in speaker, no MIDI.
    ///
    /// UNVERIFIED, and octave naming is ambiguous. We number notes as MIDI with middle C = C4 =
    /// 60, so F2 is 41 and the range below is F2-F5 (41-77). **Yamaha calls middle C "C3"**, so
    /// the keyboard's own manual, if it names its lowest key "F1", means the same key as our F2;
    /// and the real keyboard may sit an octave higher than this guess, F3-F6 (MIDI 53-89). Do not
    /// trust the octave number printed in any manual: in the app's parent area, press the lowest
    /// key in the listening check and it shows the pitch it actually heard, and one tap shifts this
    /// profile by whole octaves (stored on the device, over this default).
    /// The voice name is also a placeholder: the recordings will say which voice is heard best.
    public static let yamahaPSSE30 = KeyboardProfile(
        id: "yamaha-pss-e30",
        displayName: "Yamaha Remie PSS-E30",
        lowestNote: 41,
        highestNote: 77,
        recommendedVoice: "Piano",
        stickerKeys: nil
    )

    public static let all: [KeyboardProfile] = [.yamahaPSSE30]
}

/// MIDI note helpers.
public enum Note {
    public static func frequency(_ note: Int) -> Float {
        440 * Float(pow(2.0, Double(note - 69) / 12.0))
    }

    /// Fractional MIDI note for a frequency.
    public static func midi(fromFrequency hz: Float) -> Float {
        69 + 12 * Float(log2(Double(hz) / 440.0))
    }

    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// "F2", "C#4", ...
    public static func name(_ note: Int) -> String {
        let pc = ((note % 12) + 12) % 12
        return "\(names[pc])\(note / 12 - 1)"
    }

    public static func isBlackKey(_ note: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(((note % 12) + 12) % 12)
    }
}

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension KeyboardProfile {
    /// The same keyboard a whole number of semitones higher or lower (an octave, in practice).
    /// Everything is kept inside MIDI 0...127, so a shift that would leave it is refused (nil).
    public func shifted(bySemitones shift: Int) -> KeyboardProfile? {
        guard lowestNote + shift >= 0, highestNote + shift <= 127 else { return nil }
        return KeyboardProfile(
            id: id, displayName: displayName, lowestNote: lowestNote + shift,
            highestNote: highestNote + shift, recommendedVoice: recommendedVoice,
            stickerKeys: stickerKeys?.map { $0 + shift })
    }

    /// A profile with the same name and more keys either side, to ask "which octave is this
    /// really?" of a sound the keyboard's own range may not contain. Not a keyboard: it is only
    /// used for a wide search.
    public func widened(byOctaves octaves: Int = 2) -> KeyboardProfile {
        KeyboardProfile(
            id: id + "-wide", displayName: displayName, lowestNote: max(24, lowestNote - 12 * octaves),
            highestNote: min(108, highestNote + 12 * octaves), recommendedVoice: recommendedVoice)
    }

    /// The whole-octave shift (in semitones) that puts `lowestNote` nearest to a key that was
    /// heard to be the keyboard's lowest. 0 when it is within half an octave of the profile's.
    public func octaveShift(forLowestKeyHeard heard: Int) -> Int {
        Int((Double(heard - lowestNote) / 12).rounded()) * 12
    }
}
