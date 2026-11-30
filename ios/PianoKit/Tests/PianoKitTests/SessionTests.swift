import AVFoundation
import Foundation
import GameKit
import PitchKit
import PitchSynth
import Testing

@testable import PianoKit

/// A microphone backend with no hardware: counts what it is asked, and plays whatever samples a
/// test feeds it.
private final class FakeBackend: MicBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var starts = 0, stops = 0
    private(set) var permissionAsked = false
    var holdPermission = false
    var granted = true
    var failNext: InputError?
    private var sink: (@Sendable ([Float], UInt64) -> Void)?
    private var report: (@Sendable (MicSystemEvent) -> Void)?

    func requestPermission() async -> Bool {
        permissionAsked = true
        if holdPermission { await withCheckedContinuation { gate = $0 } }
        return granted
    }

    func releasePermission() { gate?.resume(); gate = nil }

    @MainActor func start(
        sink: @escaping @Sendable ([Float], UInt64) -> Void, onSystemEvent: @escaping @Sendable (MicSystemEvent) -> Void
    ) throws -> InputInfo {
        if let failure = failNext { failNext = nil; throw failure }
        starts += 1
        self.sink = sink
        report = onSystemEvent
        return InputInfo(sampleRate: 48_000, ioBufferMs: 5, inputLatencyMs: 2, requestedFrames: 256, route: "fake", path: "tap")
    }

    @MainActor func stop() { stops += 1; sink = nil }

    func send(_ event: MicSystemEvent) { report?(event) }

    /// Plays samples into the session in blocks, as the hardware would.
    func feed(_ samples: [Float], block: Int = 256) {
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + block)
            sink?(Array(samples[i..<end]), mach_absolute_time())
            i = end
        }
    }
}

private func eventually(_ what: String = "", timeout: Double = 3, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

private let profile = KeyboardProfile.yamahaPSSE30

@MainActor
@Suite("Microphone session")
struct SessionTests {
    private func make(settle: Duration = .zero) -> (MicrophoneSession, FakeBackend) {
        let backend = FakeBackend()
        return (MicrophoneSession(profile: profile, backend: backend, settle: settle), backend)
    }

    @Test func usersShareOneEngineAndTheLastToLeaveSwitchesItOff() async throws {
        let (session, backend) = make()
        _ = try await session.start()
        _ = try await session.start()
        #expect(backend.starts == 1)
        session.stop()
        #expect(backend.stops == 0)
        session.stop()
        #expect(backend.stops == 1)
        session.stop()  // too many stops change nothing
        #expect(backend.stops == 1)
    }

    @Test func twoStartsAtOnceShareOneStartInFlight() async throws {
        let (session, backend) = make()
        backend.holdPermission = true
        let a = Task { try await session.start() }
        let b = Task { try await session.start() }
        #expect(await eventually { backend.permissionAsked })
        try await Task.sleep(for: .milliseconds(30))
        backend.releasePermission()
        _ = try await a.value
        _ = try await b.value
        #expect(backend.starts == 1)
        session.stop(); session.stop()
        #expect(backend.stops == 1)
    }

    @Test func leavingWhileThePermissionPromptIsUpNeverSwitchesTheEngineOn() async {
        let (session, backend) = make()
        backend.holdPermission = true
        let pending = Task { try await session.start() }
        #expect(await eventually { backend.permissionAsked })
        session.stop()  // the player left the song before answering
        backend.releasePermission()
        let result = await pending.result
        if case .failure(let error) = result { #expect(error as? InputError == .cancelled) } else { Issue.record("it started") }
        #expect(backend.starts == 0 && backend.stops == 0)
    }

    @Test func aRefusedPermissionReleasesTheHoldSoALaterStartCounts() async throws {
        let (session, backend) = make()
        backend.granted = false
        await #expect(throws: InputError.micDenied) { try await session.start() }
        backend.granted = true
        _ = try await session.start()
        session.stop()
        #expect(backend.starts == 1 && backend.stops == 1)
    }

    @Test func anInterruptionPausesAndItsEndListensAgain() async throws {
        let (session, backend) = make()
        _ = try await session.start()
        #expect(session.state == .listening)
        backend.send(.interruptionBegan)
        #expect(await eventually { session.state == .paused })
        backend.send(.interruptionEnded)
        #expect(await eventually { session.state == .listening && backend.starts == 2 })
        session.stop()
    }

    @Test func aRouteChangeOrAConfigurationChangeRestartsTheEngine() async throws {
        for event in [MicSystemEvent.routeChanged, .configurationChanged, .mediaServicesReset] {
            let (session, backend) = make()
            _ = try await session.start()
            backend.send(event)
            #expect(await eventually { backend.starts == 2 && session.state == .listening }, "\(event)")
            session.stop()
        }
    }

    @Test func theEnginesOwnEchoRightAfterStartingIsIgnored() async throws {
        let (session, backend) = make(settle: .seconds(30))
        _ = try await session.start()
        backend.send(.routeChanged)
        backend.send(.configurationChanged)
        try await Task.sleep(for: .milliseconds(100))
        #expect(backend.starts == 1 && session.state == .listening)
        // A media-services reset is never an echo.
        backend.send(.mediaServicesReset)
        #expect(await eventually { backend.starts == 2 })
        session.stop()
    }

    @Test func nothingRestartsWhenNobodyIsListening() async throws {
        let (session, backend) = make()
        _ = try await session.start()
        session.stop()
        backend.send(.interruptionEnded)
        try await Task.sleep(for: .milliseconds(80))
        #expect(backend.starts == 1)
    }

    @Test func goingToTheBackgroundPausesAndComingBackListensAgain() async throws {
        let (session, backend) = make()
        _ = try await session.start()
        session.suspend()
        #expect(session.state == .paused && backend.stops == 1)
        await session.resume()
        #expect(session.state == .listening && backend.starts == 2)
        session.stop()
        session.suspend()
        await session.resume()  // nobody listening: nothing to bring back
        #expect(backend.starts == 2)
    }

    @Test func aFailedRestartSaysWhyAndTheRetryWorksOnceItCan() async throws {
        let (session, backend) = make()
        _ = try await session.start()
        backend.failNext = .engine("the microphone is busy")
        backend.send(.interruptionEnded)
        #expect(await eventually { if case .failed(let why) = session.state { why.contains("busy") } else { false } })
        let again = await session.restart()
        #expect(again == nil && session.state == .listening)
        session.stop()
    }

    @Test func aKeyFedToTheSessionIsHeardAndReportsTheBlockSizeItRanOn() async throws {
        let (session, backend) = make()
        let heard = Locked<[LiveEvent]>([])
        let id = session.observe(onEvent: { e in heard.withLock { $0.append(e) } }, onLevel: nil)
        _ = try await session.start()
        backend.feed(Synth.timeline(seconds: 1, events: [(0.3, Synth.tone(midi: 60, seconds: 0.5))]))
        #expect(await eventually { heard.withLock { $0.contains { $0.event.stage == .final } } })
        let final = heard.withLock { $0.first { $0.event.stage == .final }! }
        #expect(final.event.analysis.detection?.note == 60)
        #expect(final.blockFrames == 256, "the block size the answer was made on is reported, not the one asked for")
        session.stopObserving(id)
        session.stop()
    }

    @Test func theWideSearchShowsTheRealOctaveOfAKeyTheProfileGotWrong() async throws {
        // The profile guesses F3 to F6; the player presses what is really F2 (MIDI 41).
        let guessed = profile.shifted(bySemitones: 12)!
        let backend = FakeBackend()
        let session = MicrophoneSession(profile: guessed, backend: backend, settle: .zero)
        session.setWideSearch(true)
        let heard = Locked<[LiveEvent]>([])
        _ = session.observe(onEvent: { e in heard.withLock { $0.append(e) } }, onLevel: nil)
        _ = try await session.start()
        backend.feed(Synth.timeline(seconds: 1, events: [(0.3, Synth.tone(midi: 41, seconds: 0.5))]))
        #expect(await eventually { heard.withLock { $0.contains { $0.event.stage == .final && $0.wide != nil } } })
        let final = heard.withLock { $0.first { $0.event.stage == .final }! }
        #expect(final.wide?.detection?.note == 41)
        #expect(final.event.analysis.detection?.note != 41, "the narrow profile cannot name a key it does not have")
        #expect(guessed.octaveShift(forLowestKeyHeard: 41) == -12)
        session.stop()
    }

    @Test func theProfileCanBeChangedWhileListening() async throws {
        let (session, backend) = make()
        let heard = Locked<[LiveEvent]>([])
        _ = session.observe(onEvent: { e in heard.withLock { $0.append(e) } }, onLevel: nil)
        _ = try await session.start()
        session.updateProfile(profile.shifted(bySemitones: 12)!)
        backend.feed(Synth.timeline(seconds: 1, events: [(0.3, Synth.tone(midi: 65, seconds: 0.5))]))
        #expect(await eventually { heard.withLock { $0.contains { $0.event.stage == .final } } })
        #expect(heard.withLock { $0.first { $0.event.stage == .final }! }.event.analysis.detection?.note == 65)
        session.stop()
    }
}

@MainActor
@Suite("Leaving a song while listening is starting")
struct LeakTests {
    @Test func endingWhileBeginIsPendingLeavesTheMicrophoneOff() async throws {
        let backend = FakeBackend()
        backend.holdPermission = true
        let session = MicrophoneSession(profile: profile, backend: backend, settle: .zero)
        let mic = MicrophoneNoteInput(source: session)
        let begun = Task { await mic.begin() }
        #expect(await eventually { backend.permissionAsked })
        mic.end()  // left the song while the permission prompt was up
        backend.releasePermission()
        #expect(await begun.value == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(backend.starts == 0, "the engine was switched on after the player had left")
        // And it still works afterwards.
        backend.holdPermission = false
        #expect(await mic.begin() == nil)
        #expect(backend.starts == 1)
        mic.end()
        #expect(backend.stops == 1)
    }

    @Test func endingRightAfterAStartedBeginSwitchesTheEngineOff() async {
        let backend = FakeBackend()
        let session = MicrophoneSession(profile: profile, backend: backend, settle: .zero)
        let mic = MicrophoneNoteInput(source: session)
        #expect(await mic.begin() == nil)
        mic.end()
        mic.end()
        #expect(backend.starts == 1 && backend.stops == 1)
    }

    @Test func aBeginThatFailsLeavesNothingHeldAndSaysWhy() async {
        let backend = FakeBackend()
        backend.granted = false
        let session = MicrophoneSession(profile: profile, backend: backend, settle: .zero)
        let mic = MicrophoneNoteInput(source: session)
        let statuses = Locked<[ListeningStatus]>([])
        let watcher = Task { for await s in mic.statusUpdates() { statuses.withLock { $0.append(s) } } }
        let problem = await mic.begin()
        #expect(problem?.contains("Settings") == true)
        mic.end()
        #expect(backend.stops == 0)
        #expect(await eventually { statuses.withLock { $0.contains { if case .notListening = $0 { true } else { false } } } })
        watcher.cancel()
    }

    @Test func theGameSeesListeningPausedAndNotListening() async throws {
        let backend = FakeBackend()
        let session = MicrophoneSession(profile: profile, backend: backend, settle: .zero)
        let mic = MicrophoneNoteInput(source: session)
        let statuses = Locked<[ListeningStatus]>([])
        let watcher = Task { for await s in mic.statusUpdates() { statuses.withLock { $0.append(s) } } }
        #expect(await mic.begin() == nil)
        #expect(await eventually { statuses.withLock { $0.last } == .listening })
        backend.send(.interruptionBegan)
        #expect(await eventually { statuses.withLock { $0.last } == .paused })
        backend.failNext = .engine("busy")
        backend.send(.interruptionEnded)
        #expect(await eventually { if case .notListening? = statuses.withLock({ $0.last }) { true } else { false } })
        #expect(await mic.retry() == nil)
        #expect(await eventually { statuses.withLock { $0.last } == .listening })
        mic.end()
        watcher.cancel()
    }
}
