/// The recording guide: what a parent is asked to play, take by take. The same list is used by
/// the iPad app (to prompt and to write each take's sidecar) and by `pitch-eval` (to know what
/// every take should contain), so there is nothing to label by hand.
public enum Room: String, Sendable, Codable, CaseIterable {
    case quiet
    case noisy
}

public enum TakeKind: String, Sendable, Codable, CaseIterable {
    case allKeys
    case scale
    case happyBirthday
    case wrongNotes
    case accidents
}

/// One thing to press. `expected` is the key a game would be waiting for; `played` is what the
/// parent is asked to press. They are the same for a right note, different for a wrong one, and
/// `played` holds two keys for a two-key accident that includes the expected key.
public struct ScriptedPress: Sendable, Codable, Equatable {
    public let expected: Int
    public let played: [Int]

    public init(expected: Int, played: [Int]) {
        self.expected = expected
        self.played = played
    }

    public var isRight: Bool { played == [expected] }
    public var isWrong: Bool { !played.contains(expected) }
    public var isAccident: Bool { played.count > 1 && played.contains(expected) }
}

public struct TakeScript: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(kind.rawValue)-\(room.rawValue)" }
    public let kind: TakeKind
    public let room: Room
    public let title: String
    public let instruction: String
    public let presses: [ScriptedPress]

    public init(
        kind: TakeKind, room: Room, title: String, instruction: String, presses: [ScriptedPress]
    ) {
        self.kind = kind
        self.room = room
        self.title = title
        self.instruction = instruction
        self.presses = presses
    }
}

public enum RecordingGuide {
    /// The whole guide for a keyboard: five takes in a quiet room, then the same five with normal
    /// family-room noise (about ten minutes of playing in all).
    public static func takes(for profile: KeyboardProfile) -> [TakeScript] {
        var out: [TakeScript] = []
        for room in Room.allCases {
            let where_ =
                room == .quiet
                ? "Quiet room: no talking, TV or music."
                : "Normal family-room noise: the TV, talking or a sibling, as it usually is."
            out.append(
                TakeScript(
                    kind: .allKeys, room: room, title: "Every key, slowly",
                    instruction:
                        "\(where_) Play every key from the lowest to the highest, one at a time. Press firmly, hold for about a second, let go, wait a beat.",
                    presses: allKeys(profile)))
            out.append(
                TakeScript(
                    kind: .scale, room: room, title: "A C scale",
                    instruction:
                        "\(where_) Play a C major scale up and then back down, at an easy walking pace.",
                    presses: cScale(profile)))
            out.append(
                TakeScript(
                    kind: .happyBirthday, room: room, title: "Happy Birthday",
                    instruction:
                        "\(where_) Play Happy Birthday in C, one note at a time, at a slow, steady pace.",
                    presses: happyBirthday(profile)))
            out.append(
                TakeScript(
                    kind: .wrongNotes, room: room, title: "Wrong notes",
                    instruction:
                        "\(where_) For each line the app shows a key it is waiting for and a different key to press instead. Press the different key, once, firmly.",
                    presses: wrongNotes(profile)))
            out.append(
                TakeScript(
                    kind: .accidents, room: room, title: "Two keys at once",
                    instruction:
                        "\(where_) For each line, press the key shown together with the one next to it, as a child might by accident.",
                    presses: accidents(profile)))
        }
        return out
    }

    static func allKeys(_ p: KeyboardProfile) -> [ScriptedPress] {
        p.notes.map { ScriptedPress(expected: $0, played: [$0]) }
    }

    /// C major from the C at or above the keyboard's lowest key plus one octave (C3 to C4 on the
    /// Remie), up and back down.
    static func cScale(_ p: KeyboardProfile) -> [ScriptedPress] {
        var root = p.lowestNote
        while root % 12 != 0 { root += 1 }
        root += 12
        let up = [0, 2, 4, 5, 7, 9, 11, 12].map { root + $0 }
        let all = up + up.dropLast().reversed()
        return all.filter(p.contains).map { ScriptedPress(expected: $0, played: [$0]) }
    }

    /// "Happy Birthday to You" (traditional), in C, as intervals from the tonic, so that it sits
    /// in the middle of the keyboard.
    static func happyBirthday(_ p: KeyboardProfile) -> [ScriptedPress] {
        var root = p.lowestNote
        while root % 12 != 0 { root += 1 }
        root += 12
        // G G A G C B | G G A G D C | G G G' E C B A | F F E C D C
        let steps = [
            -5, -5, -3, -5, 0, -1,
            -5, -5, -3, -5, 2, 0,
            -5, -5, 7, 4, 0, -1, -3,
            5, 5, 4, 0, 2, 0,
        ]
        return steps.map { root + $0 }.filter(p.contains).map {
            ScriptedPress(expected: $0, played: [$0])
        }
    }

    /// Six targets spread over the keyboard, each pressed wrongly in the ways a child might:
    /// the next key up and down, a whole tone away, a fifth away and an octave away.
    static func wrongNotes(_ p: KeyboardProfile) -> [ScriptedPress] {
        let span = p.highestNote - p.lowestNote
        let targets = [2, span / 5 + 2, 2 * span / 5, 3 * span / 5, 4 * span / 5, span - 2]
            .map { p.lowestNote + $0 }
        var out: [ScriptedPress] = []
        for t in targets {
            for delta in [1, -1, 2, 7, -7, 12, -12] {
                let wrong = t + delta
                if p.contains(wrong) { out.append(ScriptedPress(expected: t, played: [wrong])) }
            }
        }
        return out
    }

    /// The same targets, pressed together with a neighbour.
    static func accidents(_ p: KeyboardProfile) -> [ScriptedPress] {
        let span = p.highestNote - p.lowestNote
        let targets = [2, span / 3, 2 * span / 3, span - 2].map { p.lowestNote + $0 }
        var out: [ScriptedPress] = []
        for t in targets {
            for neighbour in [t + 1, t - 1] where p.contains(neighbour) {
                out.append(ScriptedPress(expected: t, played: [t, neighbour].sorted()))
            }
        }
        return out
    }
}

/// The JSON file written next to every recording. Plain facts about the take and the script:
/// no names, no places, no device.
public struct TakeSidecar: Sendable, Codable, Equatable {
    public var version = 1
    public var profileId: String
    public var kind: TakeKind
    public var room: Room
    public var sampleRate: Double
    /// The keyboard voice used, as the parent entered it.
    public var voice: String
    /// How far from the keyboard the iPad stood, in centimetres, as entered.
    public var distanceCm: Int?
    public var presses: [ScriptedPress]
    /// Press-to-screen delays the app measured live, in milliseconds (one per key press).
    public var liveLatenciesMs: [Double]
    /// The keys the profile had when the take was made. The parent can shift the profile by whole
    /// octaves on the iPad, and the script's notes follow it, so the Mac tool needs to know.
    /// Absent in older takes: the bundled profile's range.
    public var lowestNote: Int?
    public var highestNote: Int?

    public init(
        profileId: String, kind: TakeKind, room: Room, sampleRate: Double, voice: String,
        distanceCm: Int?, presses: [ScriptedPress], liveLatenciesMs: [Double] = [],
        lowestNote: Int? = nil, highestNote: Int? = nil
    ) {
        self.lowestNote = lowestNote
        self.highestNote = highestNote
        self.profileId = profileId
        self.kind = kind
        self.room = room
        self.sampleRate = sampleRate
        self.voice = voice
        self.distanceCm = distanceCm
        self.presses = presses
        self.liveLatenciesMs = liveLatenciesMs
    }
}
