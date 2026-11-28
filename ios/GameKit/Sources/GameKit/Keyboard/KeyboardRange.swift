import Foundation

/// The lowest and highest MIDI note a keyboard has. Everything that depends on the keyboard
/// (the drawn keys, the song validator, the lane) takes one of these; none of them knows a number.
public struct KeyboardRange: Equatable, Hashable, Sendable, Codable {
    public var lowest: Int
    public var highest: Int

    public init(lowest: Int, highest: Int) {
        precondition(lowest <= highest, "a keyboard needs at least one key")
        self.lowest = lowest
        self.highest = highest
    }

    public func contains(_ note: Int) -> Bool { note >= lowest && note <= highest }
    public var keyCount: Int { highest - lowest + 1 }

    /// F2 to F5, 37 keys: the first keyboard's probable range. It is not verified yet. This is
    /// the one place the number is written; pass the range on, and change it here when it is
    /// known.
    public static let firstKeyboard = KeyboardRange(lowest: 41, highest: 77)
}

/// Note numbers and their names.
public enum NoteName {
    private static let sharps = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    public static func isBlack(_ note: Int) -> Bool {
        switch ((note % 12) + 12) % 12 {
        case 1, 3, 6, 8, 10: true
        default: false
        }
    }

    /// "C", "F♯": no octave.
    public static func letter(_ note: Int) -> String { sharps[((note % 12) + 12) % 12] }

    /// "C4": middle C is 60.
    public static func full(_ note: Int) -> String { "\(letter(note))\(note / 12 - 1)" }

    /// Spoken-style name for feedback: "F sharp".
    public static func spoken(_ note: Int) -> String {
        letter(note).replacingOccurrences(of: "♯", with: " sharp")
    }
}
