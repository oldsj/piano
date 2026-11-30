import Foundation
import GameKit
import PitchKit

/// Turns the detector's answers (`ListenEvent`) into the game's notes.
///
/// Wait mode asks a closed question (is one of the expected keys the one that sounded?). A right
/// key is passed on at the detector's first answer (about 60 ms after the press) when it is sure,
/// otherwise at the settled one (about 150 ms); a wrong key waits for the settled answer, so a
/// half-heard attack is never called a mistake. With nothing expected (free play) it names the
/// key, from the settled answer.
///
/// What the game expected is fixed per key press, at the first answer for it, so a note that
/// advances the song cannot make the same press count again.
public struct ListenAdapter: Sendable {
    /// How sure the first answer must be to be passed on before the settled one.
    public static let fastAcceptConfidence: Float = 0.6

    private struct Press {
        var expected: [Int]
        var passedOn: Set<Int> = []
    }

    private var presses: [Int: Press] = [:]
    private var order: [Int] = []

    public init() {}

    /// The notes to hand to the game for this answer; usually none or one.
    public mutating func notes(for event: ListenEvent, expected: [Int]) -> [(note: Int, confidence: Float)] {
        var press = presses[event.onsetSample] ?? Press(expected: expected)
        defer { remember(press, at: event.onsetSample) }
        let analysis = event.analysis
        var out: [(note: Int, confidence: Float)] = []

        if press.expected.isEmpty {
            guard event.stage == .final, let found = analysis.detection else { return [] }
            if press.passedOn.insert(found.note).inserted { out.append((found.note, found.confidence)) }
            if let also = found.alsoHeard, press.passedOn.insert(also).inserted {
                out.append((also, found.confidence * 0.6))
            }
            return out
        }

        for note in press.expected {
            let result = analysis.expected(note)
            guard result.verdict == .accepted, !press.passedOn.contains(note) else { continue }
            if event.stage == .final || result.confidence >= Self.fastAcceptConfidence {
                press.passedOn.insert(note)
                out.append((note, result.confidence))
            }
        }
        if event.stage == .final, press.passedOn.isEmpty,
            case .wrongNote(let heard) = analysis.expected(press.expected[0]).verdict
        {
            let confidence = analysis.expected(press.expected[0]).confidence
            press.passedOn.insert(heard)
            out.append((heard, confidence))
        }
        return out
    }

    private mutating func remember(_ press: Press, at onset: Int) {
        if presses[onset] == nil { order.append(onset) }
        presses[onset] = press
        while order.count > 16 { presses[order.removeFirst()] = nil }
    }
}

extension KeyboardProfile {
    /// The keys the on-screen keyboard draws, so it matches the profile and nothing else says the
    /// range.
    public var gameRange: KeyboardRange { KeyboardRange(lowest: lowestNote, highest: highestNote) }
}
