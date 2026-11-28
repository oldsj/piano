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
    /// UNVERIFIED: the range F2-F5 (MIDI 41-77) is the plan's best guess. A parent will confirm
    /// the lowest key on the keyboard itself (or in the manual) before this is relied on. If the
    /// lowest key is not F2, change `lowestNote` and `highestNote` here and nothing else.
    /// The voice name is also a placeholder: the spike's job is to find which voice is heard best.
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
