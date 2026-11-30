import PitchSynth
import Testing

@testable import PitchKit

private let profile = KeyboardProfile.yamahaPSSE30

private func answer(_ samples: [Float]) -> Analysis {
    StreamingListener.run(profile: profile, samples: samples).last { $0.stage == .final }!.analysis
}

private func press(_ note: Int, voice: Voice = .smallSpeaker, at t: Float = 0.3) -> [Float] {
    Synth.timeline(seconds: 1.2, events: [(t, Synth.tone(midi: note, voice: voice, seconds: 0.6))])
}

@Suite struct WaitRuleTests {
    @Test func theRightKeyIsAcceptedAndItsConfidenceIsNotASecondGate() {
        let a = answer(press(60))
        #expect(WaitRule.standard.decide(a, expected: [60]).first == .accepted(note: 60, confidence: a.expected(60).confidence))
        // A detector-accepted key stays accepted even when its confidence is low.
        let quiet = answer(press(60, voice: .thin))
        if case .accepted = quiet.expected(60).verdict {
            #expect(WaitRule.standard.decide(quiet, expected: [60]).contains { if case .accepted = $0 { true } else { false } })
        }
    }

    @Test func aStruckWrongKeyIsAMiss() {
        let room = Synth.roomNoise(count: 48_000 * 2, rms: 0.01, seed: 4)
        let a = answer(Synth.mix(press(64), room))
        #expect(a.attackRiseDB.map { $0 >= 14 } == true)
        #expect(WaitRule.standard.decide(a, expected: [60]) == [.wrong(heard: 64, confidence: a.expected(60).confidence)])
    }

    @Test func aWrongKeyThatDidNotStartLikeAKeyIsNotBlamed() {
        // The same pitch faded in slowly, as a hum or a held note arriving: no sharp attack.
        var voice = Voice.smallSpeaker
        voice.attackSeconds = 0.25
        voice.click = 0
        // In a room with a little noise, as a real one has: against dead silence any sound "rises".
        let room = Synth.roomNoise(count: 48_000 * 2, rms: 0.01, seed: 4)
        let a = answer(Synth.mix(press(64, voice: voice), room))
        let d = WaitRule.standard.decide(a, expected: [60])
        #expect(d == [.ignored(.softAttack)] || d == [.ignored(.unsureWhichKey)] || d == [.ignored(.nothingHeard)], "got \(d)")
    }

    @Test func aWrongKeyIsIgnoredWhenTheRuleDemandsMoreThanTheSoundGives() {
        let a = answer(press(64))
        let strict = WaitRule(minWrongConfidence: 0.999, minWrongAttackRiseDB: 14)
        #expect(strict.decide(a, expected: [60]) == [.ignored(.unsureWhichKey)])
        let sharp = WaitRule(minWrongConfidence: 0.5, minWrongAttackRiseDB: 200)
        #expect(sharp.decide(a, expected: [60]) == [.ignored(.softAttack)])
    }

    @Test func silenceIsNothingHeard() {
        let a = NoteAnalyzer(profile: profile).analyze(samples: [Float](repeating: 0, count: 48_000), onset: 4_000)
        #expect(WaitRule.standard.decide(a, expected: [60]) == [.ignored(.nothingHeard)])
    }

    @Test func noiseAloneIsNeverAMiss() {
        for seed in 1...6 {
            let noise = Synth.roomNoise(count: 48_000 * 3, rms: 0.02, seed: UInt64(seed))
            for e in StreamingListener.run(profile: profile, samples: noise) where e.stage == .final {
                for d in WaitRule.standard.decide(e.analysis, expected: [60]) {
                    if case .wrong = d { Issue.record("room noise (seed \(seed)) was called a wrong key") }
                }
            }
        }
    }
}

@Suite struct ProfileShifts {
    @Test func shiftingKeepsTheSizeAndRefusesToLeaveMIDI() throws {
        let up = try #require(profile.shifted(bySemitones: 12))
        #expect(up.lowestNote == 53 && up.highestNote == 89 && up.noteCount == 37 && up.id == profile.id)
        #expect(profile.shifted(bySemitones: -48) == nil)
        #expect(profile.shifted(bySemitones: 60) == nil)
    }

    @Test func theOctaveFollowsWhatWasHeard() {
        #expect(profile.octaveShift(forLowestKeyHeard: 41) == 0)
        #expect(profile.octaveShift(forLowestKeyHeard: 44) == 0)
        #expect(profile.octaveShift(forLowestKeyHeard: 53) == 12)
        #expect(profile.octaveShift(forLowestKeyHeard: 29) == -12)
        #expect(profile.octaveShift(forLowestKeyHeard: 47) == 12)
    }

    @Test func aWideSearchFindsTheRealOctaveOfKeysTheProfileDoesNotHave() throws {
        // The profile guesses F2 to F5; the keyboard is really an octave higher. The wide analyser
        // names the real key; the narrow one folds it onto a wrong one or hears nothing right.
        let wide = NoteAnalyzer(profile: profile.widened())
        for real in [53, 60, 65, 77, 89] {
            let events = StreamingListener.run(profile: profile.widened(), samples: press(real))
            let found = events.last { $0.stage == .final }?.analysis.detection?.note
            #expect(found == real, "key \(real) heard as \(String(describing: found))")
        }
        _ = wide
    }
}
