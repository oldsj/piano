import AVFoundation
import Foundation
import PitchKit

/// What the audio hardware gave us, for the screen.
struct InputInfo: Sendable, Equatable {
    var sampleRate: Double
    var ioBufferMs: Double
    var inputLatencyMs: Double
    var tapFrames: Int
    var route: String
}

/// A key press the listener has an answer for, with the host-clock times needed to measure how
/// long it took to get here.
struct LiveEvent: Sendable {
    let event: ListenEvent
    /// When the attack reached the microphone, in the host clock's seconds (the same clock as
    /// `CACurrentMediaTime`).
    let onsetHostSeconds: Double
    /// When the listener had the answer.
    let producedHostSeconds: Double
}

enum InputError: Error, LocalizedError {
    case micDenied
    case wrongSampleRate(Double)
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .micDenied:
            return "Microphone access is off. Turn it on for PitchLab in Settings > Privacy & Security > Microphone."
        case .wrongSampleRate(let rate):
            return "The microphone runs at \(Int(rate)) Hz here. PitchKit needs 48 000 Hz, so recordings would not match the Mac tool. Unplug any headset or USB microphone and try again."
        case .engine(let message):
            return "The audio engine would not start: \(message)"
        }
    }
}

/// The microphone, as blocks of samples handed to a `StreamingListener`.
///
/// Voice processing is off (Apple's echo and noise processing smears pitch) and the session is in
/// measurement mode. Everything after the tap runs on one serial queue; nothing here touches the
/// screen.
final class AudioInput: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "pitchlab.audio", qos: .userInteractive)

    // Touched only on `queue`.
    private var listener: StreamingListener
    private var totalSamples = 0
    private var blocks: [(start: Int, host: UInt64)] = []
    private var writer: AVAudioFile?
    private var onEvent: (@Sendable (LiveEvent) -> Void)?
    private var onLevel: (@Sendable (Float) -> Void)?
    private var peakSinceLevel: Float = 0
    private var lastLevelAt: Double = 0
    private var started = false
    private let profile: KeyboardProfile

    init(profile: KeyboardProfile) {
        self.profile = profile
        listener = StreamingListener(profile: profile)
    }

    // MARK: Start and stop

    func start(
        onEvent: @escaping @Sendable (LiveEvent) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) async throws -> InputInfo {
        #if targetEnvironment(simulator)
        // The Simulator's audio server aborts the process when the engine touches the input.
        throw InputError.engine("the Simulator has no usable microphone. Run PitchLab on an iPad.")
        #else
        return try await startOnDevice(onEvent: onEvent, onLevel: onLevel)
        #endif
    }

    private func startOnDevice(
        onEvent: @escaping @Sendable (LiveEvent) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) async throws -> InputInfo {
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
            self.onEvent = onEvent
            self.onLevel = onLevel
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

    func stop() {
        guard started else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        started = false
        queue.sync { writer = nil }
    }

    // MARK: Recording a take

    /// Starts saving everything the microphone hears, 16-bit mono at 48 kHz.
    func beginRecording(to url: URL) throws {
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

    func endRecording() {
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
            onLevel?(db)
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
            onEvent?(LiveEvent(event: event, onsetHostSeconds: onset, producedHostSeconds: now))
        }
    }

    private func hostSeconds(ofSample sample: Int) -> Double? {
        guard let block = blocks.last(where: { $0.start <= sample }) else { return nil }
        return AVAudioTime.seconds(forHostTime: block.host) + Double(sample - block.start) / 48_000
    }
}
