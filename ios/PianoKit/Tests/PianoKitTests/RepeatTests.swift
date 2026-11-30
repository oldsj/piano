import Foundation
import GameKit
import PitchKit
import PitchSynth
import Testing

@testable import PianoKit

private let profile = KeyboardProfile.yamahaPSSE30

@Suite("Repeated notes")
struct RepeatTests {
    @Test func theGateWantsARealNewPress() {
        let gate = RepeatGate.standard
        #expect(gate.allows(gapSeconds: 0.5, attackRiseDB: nil))
        #expect(gate.allows(gapSeconds: 0.2, attackRiseDB: 20))
        #expect(!gate.allows(gapSeconds: 0.2, attackRiseDB: 2), "a bump in a ringing note")
        #expect(!gate.allows(gapSeconds: 0.2, attackRiseDB: nil))
        #expect(!gate.allows(gapSeconds: 0.05, attackRiseDB: 40), "too close to be two presses")
    }

    /// The key struck, then its ringing sound bumped again 0.18 s later by something that is not a
    /// new strike (a softer burst of the same pitch): the detector may find a second onset.
    private func ringing(bump: Float) -> [Float] {
        var voice = Voice.smallSpeaker
        voice.decaySeconds = 1.5
        let ring = Synth.tone(midi: 60, voice: voice, seconds: 1.4)
        var burst = Synth.tone(midi: 60, voice: voice, seconds: 0.1, amplitude: bump)
        burst[0] = 0
        return Synth.timeline(seconds: 2, events: [(0.3, ring), (0.48, burst)])
    }

    @Test func oneKeyStruckOnceIsNeverTwoNotes() {
        for bump in [Float(0.04), 0.08, 0.15] {
            var adapter = ListenAdapter()
            var passed: [Int] = []
            for e in StreamingListener.run(profile: profile, samples: ringing(bump: bump)) {
                // The game waits for C twice in a row.
                passed += adapter.notes(for: e, expected: [60]).map(\.note)
            }
            #expect(passed.count <= 1, "a bump of \(bump) was counted as a second press: \(passed)")
            #expect(passed == [60])
        }
    }

    @Test func twoRealPressesOfTheSameKeyAreTwoNotes() {
        for gap in [Float(0.45), 0.6, 1.0] {
            let audio = Synth.timeline(
                seconds: 3,
                events: [(0.3, Synth.tone(midi: 60, seconds: 0.5)), (0.3 + gap, Synth.tone(midi: 60, seconds: 0.5))])
            var adapter = ListenAdapter()
            var passed: [Int] = []
            for e in StreamingListener.run(profile: profile, samples: audio) {
                passed += adapter.notes(for: e, expected: [60]).map(\.note)
            }
            #expect(passed == [60, 60], "gap \(gap): \(passed)")
        }
    }

    @Test func aDifferentKeyBetweenIsNotHeldUpByTheGate() {
        let audio = Synth.timeline(
            seconds: 2,
            events: [(0.3, Synth.tone(midi: 60, seconds: 0.4)), (0.55, Synth.tone(midi: 62, seconds: 0.4)), (0.8, Synth.tone(midi: 60, seconds: 0.4))])
        var adapter = ListenAdapter()
        var passed: [Int] = []
        // Expectation follows the tune C D C as each note is passed.
        var tune = [60, 62, 60]
        for e in StreamingListener.run(profile: profile, samples: audio) {
            for h in adapter.notes(for: e, expected: tune.isEmpty ? [] : [tune[0]]) {
                passed.append(h.note)
                if h.note == tune.first { tune.removeFirst() }
            }
        }
        #expect(passed == [60, 62, 60], "\(passed)")
    }
}

@Suite("One rule for an accepted note")
struct AcceptedRuleTests {
    @Test func everyAcceptedKeyIsPassedOnAsVettedSoTheGameDoesNotGateItAgain() {
        var adapter = ListenAdapter()
        let audio = Synth.timeline(seconds: 1.2, events: [(0.3, Synth.tone(midi: 64, voice: .thin, seconds: 0.6))])
        var heard: [ListenAdapter.Heard] = []
        for e in StreamingListener.run(profile: profile, samples: audio) { heard += adapter.notes(for: e, expected: [64]) }
        #expect(heard.map(\.note) == [64] && heard.allSatisfy(\.vetted))
    }

    @Test func aVettedLowConfidenceKeyAdvancesTheSong() {
        // What the adapter hands over for a key the detector accepted with little confidence ...
        let note = NoteEvent(note: 60, time: 0, confidence: 0.32, source: .microphone, vetted: true)
        var engine = WaitModeEngine(song: Song(
            id: "t", title: "T", tempo: 100, timeSignature: .init(beats: 4, beatUnit: 4),
            notes: [.init(pitch: 60, start: 0, length: 1)]))
        // ... is accepted by the engine, as pitch-eval counts it.
        #expect(engine.handle(note) == .correct(note: 60, stepDone: true, songDone: true))
    }

    @Test func freePlayNamesAreNotVetted() {
        var adapter = ListenAdapter()
        let audio = Synth.timeline(seconds: 1.2, events: [(0.3, Synth.tone(midi: 64, seconds: 0.6))])
        var heard: [ListenAdapter.Heard] = []
        for e in StreamingListener.run(profile: profile, samples: audio) { heard += adapter.notes(for: e, expected: []) }
        #expect(heard.map(\.note) == [64] && heard.allSatisfy { !$0.vetted })
    }

    @Test func roomNoiseIsNeverAMissInTheGame() {
        for seed in 1...5 {
            var adapter = ListenAdapter()
            let noise = Synth.mix(
                Synth.roomNoise(count: 48_000 * 4, rms: 0.02, seed: UInt64(seed)),
                Synth.speechLike(count: 48_000 * 4, rms: 0.02, seed: UInt64(seed + 50)))
            for e in StreamingListener.run(profile: profile, samples: noise) {
                let wrong = adapter.notes(for: e, expected: [60]).filter { $0.note != 60 }
                #expect(wrong.isEmpty, "noise (seed \(seed)) counted as the wrong key \(wrong)")
            }
        }
    }
}
