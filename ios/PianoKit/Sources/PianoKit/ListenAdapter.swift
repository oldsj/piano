import Foundation
import GameKit
import PitchKit

/// Turns the detector's answers (`ListenEvent`) into the game's notes.
///
/// Wait mode asks a closed question (is one of the expected keys the one that sounded?). A right
/// key is passed on at the detector's first answer (about 60 ms after the press) when it is sure,
/// otherwise at the settled one (about 150 ms). What counts as a right key, and when a different
/// key is a miss, is `PitchKit.WaitRule`: the same function `pitch-eval` scores, so what the
/// evaluation prints is what a child meets. With nothing expected (free play) it names the key,
/// from the settled answer.
///
/// What the game expected is fixed per key press, at the first answer for it, so a note that
/// advances the song cannot make the same press count again. And a press that is the same key as
/// the last one passed on has to be a new press (`RepeatGate`).
public struct ListenAdapter: Sendable {
    /// How sure the first answer must be to be passed on before the settled one.
    public static let fastAcceptConfidence: Float = 0.6

    /// A note for the game.
    public struct Heard: Sendable, Equatable {
        public var note: Int
        public var confidence: Float
        /// The detector already applied its own threshold: the game must not apply another.
        public var vetted: Bool
    }

    private struct Press {
        var expected: [Int]
        var passedOn: Set<Int> = []
        var blocked: Set<Int> = []
    }

    public var rule: WaitRule
    public var repeatGate: RepeatGate

    private var presses: [Int: Press] = [:]
    private var order: [Int] = []
    private var last: (note: Int, onsetSample: Int)?

    public init(rule: WaitRule = .standard, repeatGate: RepeatGate = .standard) {
        self.rule = rule
        self.repeatGate = repeatGate
    }

    /// The notes to hand to the game for this answer; usually none or one.
    public mutating func notes(for event: ListenEvent, expected: [Int]) -> [Heard] {
        var press = presses[event.onsetSample] ?? Press(expected: expected)
        defer { remember(press, at: event.onsetSample) }
        let analysis = event.analysis
        var out: [Heard] = []

        if press.expected.isEmpty {
            guard event.stage == .final, let found = analysis.detection else { return [] }
            if press.passedOn.insert(found.note).inserted { out.append(Heard(note: found.note, confidence: found.confidence, vetted: false)) }
            if let also = found.alsoHeard, press.passedOn.insert(also).inserted {
                out.append(Heard(note: also, confidence: found.confidence * 0.6, vetted: false))
            }
            return out
        }

        if event.stage == .provisional {
            for note in press.expected where !press.passedOn.contains(note) && !press.blocked.contains(note) {
                let result = analysis.expected(note)
                guard result.verdict == .accepted, result.confidence >= Self.fastAcceptConfidence else { continue }
                if isStale(note, event: event, press: &press) { continue }
                press.passedOn.insert(note)
                out.append(Heard(note: note, confidence: result.confidence, vetted: true))
                last = (note, event.onsetSample)
            }
            return out
        }

        for decision in rule.decide(analysis, expected: press.expected) {
            switch decision {
            case .accepted(let note, let confidence):
                guard !press.passedOn.contains(note), !press.blocked.contains(note) else { continue }
                if isStale(note, event: event, press: &press) { continue }
                press.passedOn.insert(note)
                out.append(Heard(note: note, confidence: confidence, vetted: true))
                last = (note, event.onsetSample)
            case .wrong(let heard, let confidence):
                // Only if nothing was passed on for this press: a right key that was already
                // accepted at the first answer is not also a miss.
                guard press.passedOn.isEmpty, press.passedOn.insert(heard).inserted else { continue }
                out.append(Heard(note: heard, confidence: confidence, vetted: true))
            case .ignored:
                break
            }
        }
        return out
    }

    /// The same key as the one just passed on, without a fresh attack: the old note, heard again.
    private mutating func isStale(_ note: Int, event: ListenEvent, press: inout Press) -> Bool {
        guard let last, last.note == note, last.onsetSample != event.onsetSample else { return false }
        let rate = Double(event.analysis.config.sampleRate)
        let gap = Double(event.onsetSample - last.onsetSample) / rate
        if repeatGate.allows(gapSeconds: gap, attackRiseDB: event.analysis.attackRiseDB) { return false }
        press.blocked.insert(note)
        return true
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
