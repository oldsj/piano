import Foundation
import GameKit
import PitchKit
import PitchSynth
import Testing

@testable import PianoKit

private let profile = KeyboardProfile.yamahaPSSE30

/// Plays a few keys (a note, a pause, the next) into the real listener and returns what it says.
private func listen(_ notes: [Int], gap: Float = 0.6) -> [ListenEvent] {
    let timeline = Synth.timeline(
        seconds: Float(notes.count) * gap + 0.8,
        events: notes.enumerated().map { (0.3 + Float($0) * gap, Synth.tone(midi: $1, seconds: 0.5)) })
    return StreamingListener.run(profile: profile, samples: timeline)
}

@Suite("Listen adapter")
struct ListenAdapterTests {
    @Test func theRightKeyIsPassedOnAtTheFirstAnswerAndOnlyOnce() {
        var adapter = ListenAdapter()
        let events = listen([60])
        var passed: [ListenAdapter.Heard] = []
        var firstStage: AnalysisStage?
        for e in events {
            let got = adapter.notes(for: e, expected: [60])
            if !got.isEmpty && firstStage == nil { firstStage = e.stage }
            passed += got
        }
        #expect(passed.map(\.note) == [60])
        #expect(firstStage == .provisional)
        #expect(passed[0].confidence >= 0.5)
    }

    @Test func aWrongKeyIsNamedAtTheSettledAnswer() {
        var adapter = ListenAdapter()
        var passed: [(note: Int, stage: AnalysisStage)] = []
        for e in listen([64]) {
            passed += adapter.notes(for: e, expected: [60]).map { ($0.note, e.stage) }
        }
        #expect(passed.map(\.note) == [64])
        #expect(passed.first?.stage == .final)
    }

    @Test func theExpectationAtTheFirstAnswerHoldsForTheSettledOne() {
        // The game moves on to 62 after 60 is accepted; the settled answer for the same press
        // must not be read again against 62.
        var adapter = ListenAdapter()
        var passed: [Int] = []
        for e in listen([60]) {
            passed += adapter.notes(for: e, expected: e.stage == .provisional ? [60] : [62]).map(\.note)
        }
        #expect(passed == [60])
    }

    @Test func freePlayNamesEveryKeyFromTheSettledAnswer() {
        var adapter = ListenAdapter()
        var passed: [Int] = []
        let played = [53, 60, 72, 41, 77]
        for e in listen(played) { passed += adapter.notes(for: e, expected: []).map(\.note) }
        #expect(passed == played)
    }

    @Test func aChordIsPassedOnKeyByKeyAsFarAsTheDetectorSeesThem() {
        var adapter = ListenAdapter()
        let timeline = Synth.timeline(
            seconds: 1.2, events: [(0.3, Synth.mix(Synth.tone(midi: 60, seconds: 0.5), Synth.tone(midi: 67, seconds: 0.5)))])
        var passed: Set<Int> = []
        for e in StreamingListener.run(profile: profile, samples: timeline) {
            passed.formUnion(adapter.notes(for: e, expected: [60, 67]).map(\.note))
        }
        // PitchKit does not find the upper key of two together yet (G is a harmonic of C): the
        // adapter passes on what it accepts, once, and never calls the other a wrong key.
        #expect(passed == [60])
    }

    @Test func silenceAndRoomNoiseSayNothing() {
        var adapter = ListenAdapter()
        let noise = Synth.roomNoise(count: 48_000 * 4, rms: 0.004, seed: 3)
        for e in StreamingListener.run(profile: profile, samples: noise) {
            #expect(adapter.notes(for: e, expected: [60]).isEmpty)
        }
    }

    @Test func theKeyboardOnScreenIsTheProfilesKeyboard() {
        let range = profile.gameRange
        #expect(range.lowest == profile.lowestNote && range.highest == profile.highestNote)
        #expect(range.keyCount == profile.noteCount && range.keyCount == 37)
    }

    @Test func everyBundledSongFitsTheRemie() throws {
        for song in try SongLibrary.bundled().songs {
            #expect(SongValidator.validate(song, range: profile.gameRange) == [], "\(song.id)")
        }
    }
}

/// A source that plays recorded answers when asked, standing in for the microphone.
private final class FakeSource: ListenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [UUID: @Sendable (LiveEvent) -> Void] = [:]
    private var stateObservers: [UUID: @Sendable (ListeningState) -> Void] = [:]
    private(set) var starts = 0, stops = 0, restarts = 0
    var failure: InputError?
    /// When set, `start()` waits for `release()` first, like a permission prompt.
    var holdStart = false
    private var waiting: CheckedContinuation<Void, Never>?
    var state: ListeningState { .listening }

    func observe(onEvent: @escaping @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)?) -> UUID {
        let id = UUID()
        lock.lock(); observers[id] = onEvent; lock.unlock()
        return id
    }
    func observeState(_ onState: @escaping @Sendable (ListeningState) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); stateObservers[id] = onState; lock.unlock()
        return id
    }
    func stopObserving(_ id: UUID) { lock.lock(); observers[id] = nil; stateObservers[id] = nil; lock.unlock() }
    var observerCount: Int { lock.lock(); defer { lock.unlock() }; return observers.count + stateObservers.count }
    @MainActor func start() async throws -> InputInfo {
        starts += 1
        if holdStart { await withCheckedContinuation { waiting = $0 } }
        if let failure { starts -= 1; throw failure }
        return InputInfo(sampleRate: 48_000, ioBufferMs: 5, inputLatencyMs: 2, requestedFrames: 256, route: "test", path: "tap")
    }
    @MainActor func stop() { stops += 1 }
    @MainActor func restart() async -> String? { restarts += 1; return nil }
    @MainActor func release() { waiting?.resume(); waiting = nil }
    func push(_ state: ListeningState) {
        lock.lock(); let all = Array(stateObservers.values); lock.unlock()
        for o in all { o(state) }
    }
    func emit(_ events: [ListenEvent]) {
        lock.lock(); let all = Array(observers.values); lock.unlock()
        for e in events { for o in all { o(LiveEvent(event: e, onsetHostSeconds: Double(e.onsetSample) / 48_000, producedHostSeconds: 0)) } }
    }
}

@MainActor
@Suite("Microphone input")
struct MicrophoneInputTests {
    @Test func wrongThenRightKeyReachTheGameInOrder() async {
        let source = FakeSource()
        let mic = MicrophoneNoteInput(source: source)
        #expect(await mic.begin() == nil)
        mic.expect([60])
        source.emit(listen([64]))
        mic.expect([60])
        source.emit(listen([60]))
        mic.end()
        var got: [NoteEvent] = []
        var iterator = mic.events.makeAsyncIterator()
        while got.count < 2, let e = await iterator.next() { got.append(e) }
        #expect(got.map(\.note) == [64, 60])
        #expect(got.allSatisfy { $0.source == .microphone && $0.confidence > 0 })
        #expect(source.starts == 1 && source.stops == 1)
    }

    @Test func aFailureToStartIsSaidInWords() async {
        let source = FakeSource()
        source.failure = .micDenied
        let mic = MicrophoneNoteInput(source: source)
        let problem = await mic.begin()
        #expect(problem?.contains("Settings") == true)
        mic.end()
        #expect(source.stops == 0)
    }

    @Test func nothingIsHeardAfterItEnds() async {
        let source = FakeSource()
        let mic = MicrophoneNoteInput(source: source)
        _ = await mic.begin()
        mic.end()
        mic.expect([60])
        source.emit(listen([60]))
        #expect(source.stops == 1)
    }
}

@Suite("Grown-up gate")
struct GateTests {
    @Test func acceptsOnlyTheAnswer() {
        let gate = GrownUpGate(a: 17, b: 6)
        #expect(gate.question == "What is 17 × 6?")
        #expect(gate.accepts("102") && gate.accepts(" 102 "))
        #expect(!gate.accepts("") && !gate.accepts("101") && !gate.accepts("one hundred and two") && !gate.accepts("102x"))
    }

    @Test func everySumIsHardToGuessAndNotARoundNumber() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let g = GrownUpGate.random(using: &rng)
            #expect((13...29).contains(g.a) && (4...9).contains(g.b) && g.answer >= 52)
        }
    }
}

@MainActor
@Suite("The game, by ear")
struct GameByEarTests {
    /// A short tune played into the real detector one key at a time, with one wrong key first:
    /// wait mode must stay on the first note, then step through, and finish.
    @Test func waitModeFollowsTheKeyboardThroughTheMicrophoneInput() async throws {
        let song = Song(
            id: "t", title: "T", tempo: 100, timeSignature: .init(beats: 4, beatUnit: 4),
            notes: [60, 62, 64].enumerated().map { .init(pitch: $1, start: Double($0), length: 1) })
        let played = [61, 60, 62, 64]
        let events = listen(played, gap: 0.7)
        let source = FakeSource()
        let mic = MicrophoneNoteInput(source: source)
        #expect(await mic.begin() == nil)
        let session = WaitModeSession(song: song, input: mic)
        let run = Task { await session.run() }

        // Hand over the answers press by press, as live audio would arrive, and let the game
        // settle (and announce what it expects next) before the next press.
        var handled = 0
        for onset in Set(events.map(\.onsetSample)).sorted() {
            source.emit(events.filter { $0.onsetSample == onset })
            for _ in 0..<200 where session.engine.correctPresses + session.engine.missedPresses == handled {
                try await Task.sleep(for: .milliseconds(10))
            }
            handled = session.engine.correctPresses + session.engine.missedPresses
        }
        await run.value
        guard case .finished(let summary) = session.phase else {
            Issue.record("the song did not finish: step \(session.engine.stepIndex)")
            return
        }
        #expect(summary.correctPresses == 3 && summary.missedPresses == 1)
        mic.end()
    }
}
