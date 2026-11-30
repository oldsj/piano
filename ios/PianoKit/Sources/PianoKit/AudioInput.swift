#if os(iOS)
import AVFoundation
import Foundation
import PitchKit

/// The microphone, as blocks of samples handed to a `StreamingListener`.
///
/// Voice processing is off (Apple's echo and noise processing smears pitch) and the session is in
/// measurement mode. Everything after the tap runs on one serial queue; nothing here touches the
/// screen.
public final class AudioInput: ListenSource, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "piano.audio", qos: .userInteractive)

    // Touched only on `queue`.
    private var listener: StreamingListener
    private var totalSamples = 0
    private var blocks: [(start: Int, host: UInt64)] = []
    private var writer: AVAudioFile?
    private var observers: [UUID: (onEvent: @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)?)] = [:]
    private var users = 0
    private var info: InputInfo?
    private var peakSinceLevel: Float = 0
    private var lastLevelAt: Double = 0
    private var started = false
    private let profile: KeyboardProfile

    public init(profile: KeyboardProfile) {
        self.profile = profile
        listener = StreamingListener(profile: profile)
    }

    // MARK: Observers

    public func observe(
        onEvent: @escaping @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)? = nil
    ) -> UUID {
        let id = UUID()
        queue.sync { observers[id] = (onEvent, onLevel) }
        return id
    }

    public func stopObserving(_ id: UUID) {
        queue.sync { _ = observers.removeValue(forKey: id) }
    }

    // MARK: Start and stop

    /// Starts the microphone, or joins it if it is already running. Each `start()` needs a
    /// `stop()`; the engine stops with the last one.
    @MainActor
    public func start() async throws -> InputInfo {
        if let info, users > 0 {
            users += 1
            return info
        }
        #if targetEnvironment(simulator)
        // The Simulator's audio server aborts the process when the engine touches the input.
        throw InputError.unavailable("Listening does not work in the Simulator. Use the on-screen keys here, or run Piano on an iPad.")
        #else
        let info = try await startOnDevice()
        self.info = info
        users = 1
        return info
        #endif
    }

    @MainActor
    private func startOnDevice() async throws -> InputInfo {
        guard await AVAudioApplication.requestRecordPermission() else { throw InputError.micDenied }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setPreferredSampleRate(48_000)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(builtIn)
            }
        } catch {
            throw InputError.engine("\(error.localizedDescription)")
        }
        let input = engine.inputNode
        if input.isVoiceProcessingEnabled {
            do {
                try input.setVoiceProcessingEnabled(false)
            } catch {
                throw InputError.engine("voice processing would not switch off: \(error.localizedDescription)")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard abs(format.sampleRate - 48_000) < 1 else { throw InputError.wrongSampleRate(format.sampleRate) }

        queue.sync {
            self.listener = StreamingListener(profile: profile)
            self.totalSamples = 0
            self.blocks = []
        }
        let tapFrames = Int(session.sampleRate * session.ioBufferDuration)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 256, format: format) { [weak self] buffer, time in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let block = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            let host = time.hostTime
            self.queue.async { self.process(block: block, host: host) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw InputError.engine(error.localizedDescription)
        }
        started = true
        return InputInfo(
            sampleRate: format.sampleRate, ioBufferMs: session.ioBufferDuration * 1000,
            inputLatencyMs: session.inputLatency * 1000, tapFrames: tapFrames,
            route: session.currentRoute.inputs.first?.portName ?? "unknown")
    }

    @MainActor
    public func stop() {
        users = max(0, users - 1)
        guard users == 0, started else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        started = false
        info = nil
        queue.sync { writer = nil }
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
            for o in observers.values { o.onLevel?(db) }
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

        for event in listener.push(block) {
            let onset = hostSeconds(ofSample: event.onsetSample) ?? now
            let live = LiveEvent(event: event, onsetHostSeconds: onset, producedHostSeconds: now)
            for o in observers.values { o.onEvent(live) }
        }
    }

    private func hostSeconds(ofSample sample: Int) -> Double? {
        guard let block = blocks.last(where: { $0.start <= sample }) else { return nil }
        return AVAudioTime.seconds(forHostTime: block.host) + Double(sample - block.start) / 48_000
    }
}

#endif
