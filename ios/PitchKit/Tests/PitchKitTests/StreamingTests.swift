import Foundation
import PitchSynth
import Testing

@testable import PitchKit

private let profile = KeyboardProfile.yamahaPSSE30
private let sr = Synth.sampleRate

@Suite struct Streaming {
    /// A melody with a pause, a repeated key and a fast run, played into the listener in 256-
    /// sample blocks as a live tap would deliver them.
    @Test func everyPressIsFoundAndNamed() {
        let notes = [53, 60, 60, 64, 67, 72, 41, 77, 65, 65, 58]
        let starts: [Float] = [0.3, 0.8, 1.3, 1.5, 1.7, 2.2, 2.7, 3.3, 3.9, 4.2, 4.5]
        let events = Synth.timeline(
            seconds: 5.5,
            events: zip(notes, starts).map { ($1, Synth.tone(midi: $0, seconds: 0.5)) })
        let found = StreamingListener.run(profile: profile, samples: events)
        let finals = found.filter { $0.stage == .final }
        #expect(finals.count == notes.count)
        #expect(finals.map { $0.analysis.detection?.note } == notes)
        for (event, start) in zip(finals, starts) {
            #expect(abs(Float(event.onsetSample) / sr - start) < 0.04, "attack placed at \(Float(event.onsetSample) / sr), expected \(start)")
        }
    }

    @Test func firstAnswerComesAboutSixtyMillisecondsAfterThePress() {
        let tone = Synth.timeline(seconds: 1, events: [(0.3, Synth.tone(midi: 60))])
        let events = StreamingListener.run(profile: profile, samples: tone)
        let provisional = events.first { $0.stage == .provisional }
        let final = events.first { $0.stage == .final }
        #expect(provisional != nil && final != nil)
        let p = provisional!.audioLatencySeconds(sampleRate: sr), f = final!.audioLatencySeconds(sampleRate: sr)
        #expect(p < 0.075, "provisional answer after \(p) s")
        #expect(f < 0.16, "final answer after \(f) s")
        #expect(provisional!.analysis.detection?.note == 60)
    }

    @Test func blockSizeDoesNotChangeTheAnswer() {
        let melody = Synth.timeline(
            seconds: 2,
            events: [(0.2, Synth.tone(midi: 55)), (0.9, Synth.tone(midi: 71)), (1.4, Synth.tone(midi: 44))])
        func notes(_ block: Int) -> [Int?] {
            StreamingListener.run(profile: profile, samples: melody, blockSize: block)
                .filter { $0.stage == .final }.map { $0.analysis.detection?.note }
        }
        #expect(notes(128) == [55, 71, 44])
        #expect(notes(480) == [55, 71, 44])
        #expect(notes(1024) == [55, 71, 44])
    }

    @Test func quietRoomMakesNoEvents() {
        let hiss = Synth.whiteNoise(count: 48_000 * 10, rms: 0.003, seed: 5)
        #expect(StreamingListener.run(profile: profile, samples: hiss).isEmpty)
    }
}

@Suite struct Scripts {
    @Test func everyScriptStaysOnTheKeyboard() {
        let takes = RecordingGuide.takes(for: profile)
        #expect(takes.count == 10)
        for take in takes {
            #expect(!take.presses.isEmpty, "\(take.id) is empty")
            for press in take.presses {
                #expect(profile.contains(press.expected))
                #expect(press.played.allSatisfy(profile.contains))
            }
        }
    }

    @Test func everyKindHasTheRightShape() {
        let takes = RecordingGuide.takes(for: profile).filter { $0.room == .quiet }
        func take(_ k: TakeKind) -> TakeScript { takes.first { $0.kind == k }! }
        #expect(take(.allKeys).presses.map(\.expected) == Array(41...77))
        #expect(take(.allKeys).presses.allSatisfy { $0.isRight })
        #expect(take(.scale).presses.count == 15)
        #expect(take(.happyBirthday).presses.count == 25)
        #expect(take(.wrongNotes).presses.allSatisfy { $0.isWrong })
        #expect(take(.wrongNotes).presses.count >= 20)
        #expect(take(.accidents).presses.allSatisfy { $0.isAccident })
    }

    @Test func sidecarSurvivesJSON() throws {
        let car = TakeSidecar(
            profileId: profile.id, kind: .scale, room: .noisy, sampleRate: 48_000, voice: "Piano",
            distanceCm: 40, presses: [ScriptedPress(expected: 60, played: [60, 61])],
            liveLatenciesMs: [41.5])
        let data = try JSONEncoder().encode(car)
        #expect(try JSONDecoder().decode(TakeSidecar.self, from: data) == car)
    }
}
