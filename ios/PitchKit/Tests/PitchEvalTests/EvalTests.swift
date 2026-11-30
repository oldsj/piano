import Foundation
import PitchKit
import PitchSynth
import Testing

@testable import PitchEval

private let profile = KeyboardProfile.yamahaPSSE30

/// Plays a script with synthetic keys, one press every 1.2 s, and returns the audio.
private func performance(of script: TakeScript, noise: Bool, skipping: Set<Int> = []) -> [Float] {
    var events: [(start: Float, samples: [Float])] = []
    var t: Float = 0.5
    for (i, press) in script.presses.enumerated() {
        defer { t += 1.2 }
        if skipping.contains(i) { continue }
        var tone = Synth.tone(midi: press.played[0], seconds: 0.8)
        for extra in press.played.dropFirst() {
            tone = Synth.mix(tone, Synth.tone(midi: extra, seconds: 0.8))
        }
        events.append((t, tone))
    }
    var audio = Synth.timeline(seconds: t + 0.5, events: events)
    if noise {
        audio = Synth.mix(audio, Synth.roomNoise(count: audio.count, rms: 0.03, seed: 21))
        audio = Synth.mix(audio, Synth.speechLike(count: audio.count, rms: 0.015, seed: 22))
    }
    return audio
}

private func recording(_ script: TakeScript, noise: Bool, skipping: Set<Int> = []) -> Recording {
    let car = TakeSidecar(
        profileId: profile.id, kind: script.kind, room: script.room, sampleRate: 48_000, voice: "Piano",
        distanceCm: nil, presses: script.presses, liveLatenciesMs: [38, 44, 52])
    return Recording(
        name: script.id, sidecar: car,
        audio: WAV.Audio(sampleRate: 48_000, samples: performance(of: script, noise: noise, skipping: skipping)))
}

@Suite struct Evaluation {
    @Test func syntheticGuideScoresWell() {
        let scripts = RecordingGuide.takes(for: profile)
        let recordings = scripts.map { recording($0, noise: $0.room == .noisy) }
        let report = Evaluator.evaluate(recordings)
        for room in Room.allCases {
            let m = report.rooms[room]!
            #expect(m.rightAccepted.rate! >= 0.98, "\(room) right accepted \(Printer.pct(m.rightAccepted))")
            #expect(m.scriptedWrongAccepted.rate! <= 0.02, "\(room) wrong accepted \(Printer.pct(m.scriptedWrongAccepted))")
            #expect(m.derivedWrongTotal.rate! <= 0.02, "\(room) derived wrong accepted \(Printer.pct(m.derivedWrongTotal))")
            #expect(m.openSet.rate! >= 0.95, "\(room) open set \(Printer.pct(m.openSet))")
            #expect(m.accidentAccepted.rate! >= 0.9, "\(room) accidents \(Printer.pct(m.accidentAccepted))")
        }
        // Speech in the noisy takes can add a few extra onsets; nothing else may differ.
        #expect(report.warnings.allSatisfy { $0.contains("-noisy") }, "\(report.warnings)")
        #expect(Printer.verdicts(report).allSatisfy { $0.hasPrefix("PASS") }, "\(Printer.verdicts(report))")
        let text = Printer.render(report)
        #expect(text.contains("Go / no-go"))
        #expect(text.contains("quiet room") && text.contains("noisy room"))
    }

    @Test func theReportSaysWhatTheGameWouldDoWithAWrongKeyAndHowManyExtraOnsetsThereAre() {
        let script = RecordingGuide.takes(for: profile).first { $0.kind == .wrongNotes && $0.room == .quiet }!
        let report = Evaluator.evaluate([recording(script, noise: false)])
        let m = report.rooms[.quiet]!
        #expect(m.scriptedWrongCaught.tries == script.presses.filter(\.isWrong).count)
        #expect(m.scriptedWrongCaught.rate! >= 0.9, "a struck wrong key in a quiet room is a miss")
        #expect(m.extraOnsetsPerPress == 0)
        let text = Printer.render(report)
        #expect(text.contains("counted as a miss") && text.contains("per press"))
    }

    @Test func aTakeMadeWithAShiftedProfileIsScoredWithItsOwnKeys() throws {
        let up = try #require(profile.shifted(bySemitones: 12))
        let script = RecordingGuide.takes(for: up).first { $0.kind == .allKeys && $0.room == .quiet }!
        var rec = recording(script, noise: false)
        rec.sidecar.lowestNote = up.lowestNote
        rec.sidecar.highestNote = up.highestNote
        let report = Evaluator.evaluate([rec])
        #expect(report.profile.lowestNote == 53)
        #expect(report.rooms[.quiet]!.openSet.rate! >= 0.95)
        // Without the range the default keys would not cover the take.
        let old = Evaluator.evaluate([recording(script, noise: false)])
        #expect(old.rooms[.quiet]!.openSet.rate! < 0.95)
    }

    @Test func aMissedPressIsCountedAndTheRestStayAligned() {
        let script = RecordingGuide.takes(for: profile).first { $0.kind == .allKeys && $0.room == .quiet }!
        let report = Evaluator.evaluate([recording(script, noise: false, skipping: [10, 20])])
        let m = report.rooms[.quiet]!
        #expect(m.missedOnsets == 2)
        #expect(m.extraOnsets == 0)
        #expect(m.openSet.tries == 37)
        #expect(m.openSet.hits == 35)
        #expect(m.rightAccepted.hits == 35)
        #expect(report.warnings.count == 1)
    }

    @Test func wrongOctaveIsReportedAsWorstKey() {
        // A script that claims the parent played one key where another sounded.
        var script = RecordingGuide.takes(for: profile).first { $0.kind == .allKeys && $0.room == .quiet }!
        let presses = script.presses.map { $0.expected == 60 ? ScriptedPress(expected: 72, played: [72]) : $0 }
        script = TakeScript(
            kind: script.kind, room: script.room, title: script.title, instruction: script.instruction,
            presses: presses)
        // The audio holds the original script, so key 72 is "played" twice and 60 never.
        let audio = performance(
            of: RecordingGuide.takes(for: profile).first { $0.kind == .allKeys && $0.room == .quiet }!,
            noise: false)
        let car = TakeSidecar(
            profileId: profile.id, kind: .allKeys, room: .quiet, sampleRate: 48_000, voice: "Piano",
            distanceCm: nil, presses: script.presses)
        let report = Evaluator.evaluate([
            Recording(name: "x", sidecar: car, audio: WAV.Audio(sampleRate: 48_000, samples: audio))
        ])
        let text = Printer.render(report)
        #expect(text.contains("C5"), "the mislabelled key is named: \(text)")
        #expect(text.contains("octave error"))
        #expect(report.rooms[.quiet]!.openSet.hits == 36)
    }
}

@Suite struct Files {
    @Test func wavRoundTrip() throws {
        let samples = Synth.tone(midi: 60, seconds: 0.2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pitchkit-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try WAV.write(samples: samples, sampleRate: 48_000, to: url)
        let back = try WAV.read(url)
        #expect(back.sampleRate == 48_000)
        #expect(back.samples.count == samples.count)
        let worst = zip(samples, back.samples).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 1.0 / 16_000)
    }

    @Test func notAWAVIsRefused() {
        #expect(throws: WAVError.self) { try WAV.parse(Data("hello, this is not audio".utf8)) }
        #expect(throws: (any Error).self) { try WAV.parse(Data()) }
    }

    @Test func folderOfTakesLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pitchkit-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = RecordingGuide.takes(for: profile).first { $0.kind == .scale }!
        let rec = recording(script, noise: false)
        try WAV.write(samples: rec.audio.samples, sampleRate: 48_000, to: dir.appendingPathComponent("a.wav"))
        try JSONEncoder().encode(rec.sidecar).write(to: dir.appendingPathComponent("a.json"))
        try JSONEncoder().encode(rec.sidecar).write(to: dir.appendingPathComponent("orphan.json"))
        let (loaded, warnings) = try Evaluator.load(folder: dir)
        #expect(loaded.count == 1)
        #expect(warnings.count == 1)
    }
}
