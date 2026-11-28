import PitchSynth
import Testing

@testable import PitchKit

private let profile = KeyboardProfile.yamahaPSSE30
private let analyzer = NoteAnalyzer(profile: profile)
private let sr = Synth.sampleRate

/// A key pressed at 0.1 s into a quiet buffer (so the attack is at a known place), with optional
/// background added over the whole buffer.
private func press(
    _ note: Int, voice: Voice = .smallSpeaker, background: [Float]? = nil, amplitude: Float = 0.3
) -> (samples: [Float], onset: Int) {
    let tone = Synth.tone(midi: note, voice: voice, seconds: 0.5, amplitude: amplitude)
    var buf = Synth.timeline(seconds: 0.7, events: [(0.1, tone)])
    if let background { buf = Synth.mix(buf, background) }
    return (buf, Int(0.1 * sr))
}

/// The notes of the profile that `check` fails on, as names, for a readable failure.
private func failures(_ check: (Int) -> Bool) -> [String] {
    profile.notes.filter { !check($0) }.map(Note.name)
}

@Suite struct Profiles {
    @Test func remieRange() {
        #expect(profile.lowestNote == 41 && profile.highestNote == 77)
        #expect(profile.noteCount == 37)
        #expect(Note.name(41) == "F2" && Note.name(77) == "F5" && Note.name(60) == "C4")
        #expect(abs(Note.frequency(69) - 440) < 0.001)
    }
}

@Suite struct EveryKey {
    @Test func cleanSmallSpeakerFinal() {
        let bad = failures { note in
            let p = press(note)
            return analyzer.detect(samples: p.samples, onset: p.onset)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }

    @Test func cleanSmallSpeakerProvisional() {
        let bad = failures { note in
            let p = press(note)
            return analyzer.detect(samples: p.samples, onset: p.onset, stage: .provisional)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }

    @Test func missingFundamental() {
        let bad = failures { note in
            let p = press(note, voice: .missingFundamental)
            return analyzer.detect(samples: p.samples, onset: p.onset)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }

    @Test func thinVoiceMostlySecondHarmonic() {
        let bad = failures { note in
            let p = press(note, voice: .thin)
            return analyzer.detect(samples: p.samples, onset: p.onset)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }

    @Test func fastDecay() {
        let bad = failures { note in
            let p = press(note, voice: .fastDecay)
            return analyzer.detect(samples: p.samples, onset: p.onset)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }

    @Test func slightlyOutOfTune() {
        let bad = failures { note in
            var v = Voice.smallSpeaker
            v.detuneCents = note % 2 == 0 ? 18 : -18
            let p = press(note, voice: v)
            return analyzer.detect(samples: p.samples, onset: p.onset)?.note == note
        }
        #expect(bad.isEmpty, "wrong or missing: \(bad)")
    }
}

@Suite struct WaitMode {
    @Test func rightKeyAcceptedWrongOnesNot() {
        var rightMissed: [String] = []
        var wrongAccepted: [String] = []
        for note in profile.notes {
            let p = press(note)
            let analysis = analyzer.analyze(samples: p.samples, onset: p.onset)
            if analysis.expected(note).verdict != .accepted { rightMissed.append(Note.name(note)) }
            for delta in [1, -1, 2, -2, 7, -7, 12, -12] where profile.contains(note + delta) {
                if analysis.expected(note + delta).verdict == .accepted {
                    wrongAccepted.append("\(Note.name(note))→\(Note.name(note + delta))")
                }
            }
        }
        #expect(rightMissed.isEmpty, "right key not accepted: \(rightMissed)")
        #expect(wrongAccepted.isEmpty, "wrong key accepted: \(wrongAccepted)")
    }

    @Test func wrongKeyIsNamed() {
        let p = press(60)
        let result = analyzer.expected(note: 62, samples: p.samples, onset: p.onset)
        #expect(result.verdict == .wrongNote(heard: 60))
        #expect(result.confidence > 0.3)
    }

    @Test func silenceIsNothingHeard() {
        let quiet = Synth.whiteNoise(count: 48_000, rms: 0.0005, seed: 1)
        let result = analyzer.expected(note: 60, samples: quiet, onset: 10_000)
        #expect(result.verdict == .nothingHeard)
        #expect(analyzer.detect(samples: quiet, onset: 10_000) == nil)
    }
}

@Suite struct Noise {
    @Test func familyRoomNoiseUnderTheNote() {
        // The room is as loud as the key's own signal (0 dB) over the whole buffer.
        var bad: [String] = []
        for note in profile.notes {
            let tone = press(note, amplitude: 0.3)
            let level = Synth.rms(Array(tone.samples[tone.onset..<(tone.onset + 4_800)]))
            let room = Synth.roomNoise(count: tone.samples.count, rms: level * 0.7, seed: UInt64(note))
            let p = press(note, background: room)
            let answer = analyzer.analyze(samples: p.samples, onset: p.onset)
            if answer.expected(note).verdict != .accepted { bad.append(Note.name(note)) }
        }
        #expect(bad.count <= 1, "right key not accepted in noise: \(bad)")
    }

    @Test func speechOverTheNote() {
        var bad: [String] = []
        for note in profile.notes {
            let tone = press(note, amplitude: 0.3)
            let level = Synth.rms(Array(tone.samples[tone.onset..<(tone.onset + 4_800)]))
            let talk = Synth.speechLike(count: tone.samples.count, rms: level * 0.5, seed: UInt64(note) + 100)
            let p = press(note, background: talk)
            if analyzer.expected(note: note, samples: p.samples, onset: p.onset).verdict != .accepted {
                bad.append(Note.name(note))
            }
        }
        #expect(bad.count <= 2, "right key not accepted over speech: \(bad)")
    }

    /// Voiced speech is harmonic, steady over 140 ms and in the keyboard's range, so it can look
    /// like a key. Wait mode must still not take it for the key it is waiting for most of the
    /// time. (The number is a known weakness, written down in docs/verification.md; the
    /// recordings will say whether the attack's sharpness has to join the decision.)
    @Test func speechRarelyMatchesTheExpectedKey() {
        var accepted = 0, tries = 0
        for seed in 1...3 {
            let talk = Synth.speechLike(count: 48_000 * 20, rms: 0.05, seed: UInt64(seed))
            for e in StreamingListener.run(profile: profile, samples: talk) where e.stage == .final {
                for note in profile.notes {
                    tries += 1
                    if e.analysis.expected(note).verdict == .accepted { accepted += 1 }
                }
            }
        }
        #expect(tries > 0)
        #expect(Double(accepted) / Double(tries) < 0.08, "speech accepted as the expected key \(accepted) of \(tries) times")
    }

    @Test func roomNoiseAloneIsNeverAKey() {
        let noise = Synth.roomNoise(count: 48_000 * 20, rms: 0.05, seed: 3)
        let events = StreamingListener.run(profile: profile, samples: noise)
        #expect(events.filter { $0.stage == .final && $0.analysis.detection != nil }.isEmpty)
    }
}

@Suite struct TwoKeys {
    @Test func expectedKeyWithANeighbourIsStillAccepted() {
        var bad: [String] = []
        for note in stride(from: profile.lowestNote + 1, to: profile.highestNote, by: 3) {
            let a = Synth.tone(midi: note, seconds: 0.5)
            let b = Synth.tone(midi: note + 1, seconds: 0.5)
            let buf = Synth.timeline(seconds: 0.7, events: [(0.1, Synth.mix(a, b))])
            if analyzer.expected(note: note, samples: buf, onset: Int(0.1 * sr)).verdict != .accepted {
                bad.append(Note.name(note))
            }
        }
        #expect(bad.isEmpty, "accident hid the expected key: \(bad)")
    }

    @Test func twoOtherKeysAreWrong() {
        let a = Synth.tone(midi: 55, seconds: 0.5)
        let b = Synth.tone(midi: 56, seconds: 0.5)
        let buf = Synth.timeline(seconds: 0.7, events: [(0.1, Synth.mix(a, b))])
        let result = analyzer.expected(note: 65, samples: buf, onset: Int(0.1 * sr))
        if case .wrongNote = result.verdict {} else { Issue.record("got \(result.verdict)") }
    }

    @Test func openSetNamesTheSecondKey() {
        let a = Synth.tone(midi: 60, seconds: 0.5)
        let b = Synth.tone(midi: 64, seconds: 0.5)
        let buf = Synth.timeline(seconds: 0.7, events: [(0.1, Synth.mix(a, b))])
        let d = analyzer.detect(samples: buf, onset: Int(0.1 * sr))
        #expect(d != nil)
        #expect(Set([d?.note, d?.alsoHeard].compactMap { $0 }) == [60, 64])
    }
}
