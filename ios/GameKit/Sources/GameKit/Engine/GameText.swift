import Foundation

/// Every sentence the game says while someone plays, in one place. Kind and plain: it says what
/// to do next, never that something was wrong, and never makes a sound about it.
public enum GameText {
    public static let startPrompt = "Play the glowing key to start."

    /// After a right note. `streak` is how many in a row so far.
    public static func correct(streak: Int) -> String {
        switch streak {
        case 0, 1: "That's it."
        case 2: "Nice."
        case 3...5: "Good, keep going."
        default: "On a roll."
        }
    }

    /// After a note that was not the expected one (the first miss on a note).
    public static let tryTheGlowingKey = "Try the key that's glowing."

    /// The second miss on a note, and every one after: the note is named.
    public static func hint(note: Int) -> String {
        "It's \(NoteName.spoken(note)). Look for the pulsing key."
    }

    /// For a chord: some keys are done, some are not.
    public static let chordMore = "Good. Now the others in the glow."

    public static func finished(stars: Int) -> String {
        switch stars {
        case 3: "Clean play. Three stars."
        case 2: "Well played. Two stars."
        default: "You got through it. One star, and more to find next time."
        }
    }

    public static let again = "Play again"
    public static let backToSongs = "Songs"
    public static let turnSideways = "Turn your iPad sideways"
    public static let turnSidewaysDetail = "The keys need a little more room. Or make this window wider."
    public static let locked = "Finish the one before to open this."
    public static func stars(_ n: Int) -> String { n == 1 ? "1 star" : "\(n) stars" }
}
