import Foundation

/// How a play-through went, shown when it ends and used for stars.
public struct PlaySummary: Equatable, Sendable {
    public var steps: Int
    public var correctPresses: Int
    public var missedPresses: Int
    /// Steps where the hint came up.
    public var hintedSteps: Int
    public var stars: Int

    /// Right presses as a share of all presses, 0...1. A song played without a miss is 1.
    public var accuracy: Double {
        let total = correctPresses + missedPresses
        return total == 0 ? 1 : Double(correctPresses) / Double(total)
    }
}

/// Wait mode, as pure logic: the song stops on each note until the player plays it.
///
/// A step is the notes that start on one beat (one note, or a chord). The engine takes one
/// `NoteEvent` at a time and says what it meant. It never looks at a clock: wait mode has no
/// timing to get wrong.
public struct WaitModeEngine: Sendable {
    public struct Step: Equatable, Sendable {
        public var index: Int
        public var startBeat: Double
        /// The pitches to play, lowest first.
        public var pitches: [Int]
    }

    public enum Reaction: Equatable, Sendable {
        /// Not counted: too unsure, already played (chord), or the song is over.
        case ignored
        /// A right note. `stepDone` when it was the last one of the step.
        case correct(note: Int, stepDone: Bool, songDone: Bool)
        /// Not an expected note. `hint` is set from the second miss on a step: the note to
        /// show pulsing.
        case missed(note: Int, misses: Int, hint: Int?)
    }

    /// A press from a source that does not vet its own notes, this unsure, is not counted either
    /// way. A `vetted` note is counted at any confidence: its source has already applied a threshold.
    public static let defaultMinConfidence = 0.5
    /// Misses on one step before the hint comes up.
    public static let defaultHintAfter = 2

    public let steps: [Step]
    public let minConfidence: Double
    public let hintAfter: Int

    public private(set) var stepIndex = 0
    /// Pitches of the current step still to play.
    public private(set) var remaining: [Int]
    public private(set) var missesOnStep = 0
    /// The note to show pulsing now, if the hint is up.
    public private(set) var hint: Int?
    public private(set) var streak = 0
    public private(set) var correctPresses = 0
    public private(set) var missedPresses = 0
    public private(set) var hintedSteps = 0

    public init(song: Song, minConfidence: Double = defaultMinConfidence, hintAfter: Int = defaultHintAfter) {
        var groups: [(start: Double, pitches: [Int])] = []
        for note in song.notes.sorted(by: { ($0.start, $0.pitch) < ($1.start, $1.pitch) }) {
            if let last = groups.last, abs(last.start - note.start) < SongValidator.tolerance {
                groups[groups.count - 1].pitches.append(note.pitch)
            } else {
                groups.append((note.start, [note.pitch]))
            }
        }
        self.steps = groups.enumerated().map { Step(index: $0, startBeat: $1.start, pitches: $1.pitches.sorted()) }
        self.minConfidence = minConfidence
        self.hintAfter = hintAfter
        self.remaining = steps.first?.pitches ?? []
    }

    public var isFinished: Bool { stepIndex >= steps.count }
    public var currentStep: Step? { isFinished ? nil : steps[stepIndex] }

    /// The notes to tell the input to listen for.
    public var expected: [Int] { remaining }

    public var summary: PlaySummary {
        let accuracy = correctPresses + missedPresses == 0 ? 1 : Double(correctPresses) / Double(correctPresses + missedPresses)
        return PlaySummary(
            steps: steps.count, correctPresses: correctPresses, missedPresses: missedPresses,
            hintedSteps: hintedSteps,
            stars: Self.stars(accuracy: accuracy, hintedSteps: hintedSteps, steps: steps.count))
    }

    /// One to three stars for a finished song. Finishing always earns one.
    /// - 3: at least 90% of presses right and no hint needed.
    /// - 2: at least 70% right, and a hint on no more than a quarter of the steps.
    public static func stars(accuracy: Double, hintedSteps: Int, steps: Int) -> Int {
        if accuracy >= 0.9 && hintedSteps == 0 { return 3 }
        if accuracy >= 0.7 && Double(hintedSteps) <= Double(steps) / 4 { return 2 }
        return 1
    }

    public mutating func handle(_ event: NoteEvent) -> Reaction {
        guard !isFinished, event.vetted || event.confidence >= minConfidence else { return .ignored }
        if let at = remaining.firstIndex(of: event.note) {
            remaining.remove(at: at)
            correctPresses += 1
            streak += 1
            if remaining.isEmpty {
                advance()
                return .correct(note: event.note, stepDone: true, songDone: isFinished)
            }
            return .correct(note: event.note, stepDone: false, songDone: false)
        }
        // A chord note that is already down, played again, is not a miss.
        if let step = currentStep, step.pitches.contains(event.note) { return .ignored }
        missedPresses += 1
        missesOnStep += 1
        streak = 0
        if missesOnStep >= hintAfter {
            if hint == nil { hintedSteps += 1 }
            hint = remaining.first
        }
        return .missed(note: event.note, misses: missesOnStep, hint: hint)
    }

    private mutating func advance() {
        stepIndex += 1
        missesOnStep = 0
        hint = nil
        remaining = isFinished ? [] : steps[stepIndex].pitches
    }
}
