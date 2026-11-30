import AVFoundation
import Foundation
import PitchKit

/// The microphone as blocks of samples handed to a `StreamingListener`, and everything around
/// that: who is using it, starting it once, and coming back after an interruption.
///
/// The operating-system side is a `MicBackend` (the audio engine on the iPad). Everything after it
/// runs on one serial queue and never touches the screen. Voice processing is off and the session
/// is in measurement mode (the backend's business): Apple's echo and noise processing smears
/// pitch.
public final class MicrophoneSession: ListenSource, @unchecked Sendable {
    // MARK: Main actor: who is listening

    @MainActor private var users = 0
    @MainActor private var running = false
    @MainActor private var info: InputInfo?
    @MainActor private var startTask: Task<InputInfo, Error>?
    @MainActor private var restarting: Task<String?, Never>?
    @MainActor private var startedAt: ContinuousClock.Instant?

    private let backend: any MicBackend
    private let settle: Duration

    // MARK: The queue: analysis. Touched only on `queue`.

    private let queue = DispatchQueue(label: "piano.listening", qos: .userInteractive)
    private var listener: StreamingListener
    private var wideListener: StreamingListener?
    private var wideBase = 0
    private var profile: KeyboardProfile
    private var totalSamples = 0
    private var blocks: [(start: Int, host: UInt64)] = []
    private var writer: AVAudioFile?
    private var eventObservers: [UUID: (@Sendable (LiveEvent) -> Void, (@Sendable (Float) -> Void)?)] = [:]
    private var stateObservers: [UUID: @Sendable (ListeningState) -> Void] = [:]
    private var currentState = ListeningState.paused
    private var peakSinceLevel: Float = 0
    private var lastLevelAt: Double = 0

    /// - Parameter settle: after the engine starts, system events for this long are its own echo
    ///   (starting changes the route and the configuration) and are not acted on.
    public init(profile: KeyboardProfile, backend: any MicBackend, settle: Duration = .seconds(1)) {
        self.profile = profile
        self.backend = backend
        self.settle = settle
        listener = StreamingListener(profile: profile)
    }

    // MARK: Observers

    public func observe(
        onEvent: @escaping @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)? = nil
    ) -> UUID {
        let id = UUID()
        queue.sync { eventObservers[id] = (onEvent, onLevel) }
        return id
    }

    public func observeState(_ onState: @escaping @Sendable (ListeningState) -> Void) -> UUID {
        let id = UUID()
        let now = queue.sync { () -> ListeningState in
            stateObservers[id] = onState
            return currentState
        }
        onState(now)
        return id
    }

    public func stopObserving(_ id: UUID) {
        queue.sync {
            eventObservers[id] = nil
            stateObservers[id] = nil
        }
    }

    public var state: ListeningState { queue.sync { currentState } }

    private func setState(_ new: ListeningState) {
        let observers = queue.sync { () -> [@Sendable (ListeningState) -> Void] in
            guard currentState != new else { return [] }
            currentState = new
            return Array(stateObservers.values)
        }
        for o in observers { o(new) }
    }

    // MARK: Keyboard profile and wide search

    /// Listens for a different keyboard (the parent shifted the octave).
    public func updateProfile(_ new: KeyboardProfile) {
        queue.sync {
            profile = new
            listener = StreamingListener(profile: new)
            if wideListener != nil { wideListener = StreamingListener(profile: new.widened()) }
            wideBase = totalSamples
        }
    }

    /// Also analyses every press over a wide range of keys (two octaves either side), so the
    /// listening check can show which octave a key really is. Costs a second analysis per press:
    /// on only while the parent is looking.
    public func setWideSearch(_ on: Bool) {
        queue.sync {
            if on, wideListener == nil {
                wideListener = StreamingListener(profile: profile.widened())
                wideBase = totalSamples
            } else if !on {
                wideListener = nil
            }
        }
    }

    // MARK: Start and stop

    /// Starts the microphone, or joins it if it is running or starting. Each `start()` that
    /// returns needs a `stop()`; the engine stops with the last one.
    ///
    /// The user is counted before anything is awaited, and there is one start in flight that all
    /// callers share: a `stop()` that arrives while the permission prompt is up still counts, and
    /// if nobody is left when it is answered the engine is never switched on.
    @MainActor
    public func start() async throws -> InputInfo {
        users += 1
        do {
            if running, let info { return info }
            let task: Task<InputInfo, Error>
            if let startTask {
                task = startTask
            } else {
                task = Task { @MainActor in try await self.bringUp() }
                startTask = task
            }
            return try await task.value
        } catch InputError.cancelled {
            // Every caller had already called `stop()`: the counts are settled.
            throw InputError.cancelled
        } catch {
            users = max(0, users - 1)
            throw error
        }
    }

    @MainActor
    private func bringUp() async throws -> InputInfo {
        defer { startTask = nil }
        guard await backend.requestPermission() else {
            setState(.failed(InputError.micDenied.errorDescription ?? ""))
            throw InputError.micDenied
        }
        guard users > 0 else { throw InputError.cancelled }
        let info = try startEngine()
        self.info = info
        return info
    }

    @MainActor
    private func startEngine() throws -> InputInfo {
        queue.sync {
            listener = StreamingListener(profile: profile)
            if wideListener != nil { wideListener = StreamingListener(profile: profile.widened()) }
            totalSamples = 0
            wideBase = 0
            blocks = []
        }
        do {
            let info = try backend.start(
                sink: { [weak self] block, host in self?.queue.async { self?.process(block: block, host: host) } },
                onSystemEvent: { [weak self] event in
                    Task { @MainActor in await self?.handle(event) }
                })
            running = true
            startedAt = .now
            setState(.listening)
            return info
        } catch {
            running = false
            setState(.failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            throw error
        }
    }

    @MainActor
    public func stop() {
        users = max(0, users - 1)
        guard users == 0, running else { return }
        backend.stop()
        running = false
        info = nil
        queue.sync { writer = nil }
        setState(.paused)
    }

    // MARK: Interruptions

    /// The app went to the background (or was interrupted some other way the system does not
    /// announce): the engine is stopped, and comes back with `resume()`.
    @MainActor
    public func suspend() {
        guard running else { return }
        backend.stop()
        running = false
        setState(.paused)
    }

    /// The app is in front again: if anyone is still listening, listen again.
    @MainActor
    public func resume() async {
        guard users > 0, !running, startTask == nil else { return }
        _ = await restart()
    }

    @MainActor
    private func handle(_ event: MicSystemEvent) async {
        guard users > 0 else { return }
        switch event {
        case .interruptionBegan:
            backend.stop()
            running = false
            setState(.paused)
        case .interruptionEnded, .routeChanged, .configurationChanged, .mediaServicesReset:
            // Starting the engine changes the route and the configuration itself; those echoes
            // are not a reason to start again.
            if event != .interruptionEnded, event != .mediaServicesReset, let startedAt,
                startedAt.duration(to: .now) < settle
            {
                return
            }
            _ = await restart()
        }
    }

    /// Stops and starts the engine again (an interruption ended, the route changed, the retry
    /// button). Overlapping calls share one restart. Nil when it works, else why not.
    @MainActor
    public func restart() async -> String? {
        guard users > 0 else { return nil }
        if let restarting { return await restarting.value }
        let task = Task { @MainActor () -> String? in
            defer { restarting = nil }
            if running { backend.stop(); running = false }
            do {
                info = try startEngine()
                return nil
            } catch {
                return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        restarting = task
        return await task.value
    }

    // MARK: Recording a take

    /// Starts saving everything the microphone hears, 16-bit mono at 48 kHz.
    public func beginRecording(to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        queue.sync { writer = file }
    }

    public func endRecording() {
        queue.sync { writer = nil }
    }

    // MARK: The queue

    private func process(block: [Float], host: UInt64) {
        blocks.append((totalSamples, host))
        if blocks.count > 400 { blocks.removeFirst(100) }
        totalSamples += block.count

        var sum: Float = 0
        for s in block { sum += s * s }
        peakSinceLevel = max(peakSinceLevel, (sum / Float(max(1, block.count))).squareRoot())
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        if now - lastLevelAt > 0.033 {
            let db = 20 * log10(max(peakSinceLevel, 1e-7))
            for o in eventObservers.values { o.1?(db) }
            peakSinceLevel = 0
            lastLevelAt = now
        }

        if let writer, let buffer = AVAudioPCMBuffer(
            pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(block.count))
        {
            buffer.frameLength = AVAudioFrameCount(block.count)
            block.withUnsafeBufferPointer { src in
                buffer.floatChannelData![0].update(from: src.baseAddress!, count: block.count)
            }
            try? writer.write(from: buffer)
        }

        let events = listener.push(block)
        let wideEvents = wideListener?.push(block) ?? []
        for event in events {
            // The wide listener has seen the same samples from `wideBase` on, so its onsets are
            // the same ones, counted from there.
            let wide = wideEvents.first {
                $0.onsetSample + wideBase == event.onsetSample && $0.stage == event.stage
            }?.analysis
            let onset = hostSeconds(ofSample: event.onsetSample) ?? now
            let live = LiveEvent(
                event: event, wide: wide, onsetHostSeconds: onset, producedHostSeconds: now,
                blockFrames: block.count)
            for o in eventObservers.values { o.0(live) }
        }
    }

    private func hostSeconds(ofSample sample: Int) -> Double? {
        guard let block = blocks.last(where: { $0.start <= sample }) else { return nil }
        return AVAudioTime.seconds(forHostTime: block.host) + Double(sample - block.start) / 48_000
    }
}
