#if os(iOS)
import AVFoundation
import Foundation

/// The iPad's microphone through `AVAudioEngine`.
///
/// Session: record category, measurement mode (no automatic gain or processing), 48 kHz, a 5 ms
/// buffer asked for, the built-in microphone, and voice processing off (Apple's echo and noise
/// processing smears pitch).
///
/// The samples come from a tap on the input node. A tap's `bufferSize` is only a request, and on
/// some systems it delivers far larger blocks (a tenth of a second), which would add that much to
/// every answer. So the first block's real `frameLength` is checked, and if it is large the engine
/// is rebuilt with an `AVAudioSinkNode`, which is called at the hardware's own buffer size.
/// The size actually delivered is reported to the screen (`LiveEvent.blockFrames`).
public final class AVAudioBackend: MicBackend, @unchecked Sendable {
    /// Blocks bigger than this are too coarse for the detector's timing: use the sink node.
    static let largestTapBlock = 1_024

    private var engine = AVAudioEngine()
    private var observers: [NSObjectProtocol] = []
    private var sink: (@Sendable ([Float], UInt64) -> Void)?
    private var onSystemEvent: (@Sendable (MicSystemEvent) -> Void)?
    private var usingSinkNode = false
    private var switchPending = false

    public init() {}

    public func requestPermission() async -> Bool {
        #if targetEnvironment(simulator)
        // The Simulator's audio server aborts the process when the engine touches the input.
        return true
        #else
        return await AVAudioApplication.requestRecordPermission()
        #endif
    }

    @MainActor
    public func start(
        sink: @escaping @Sendable ([Float], UInt64) -> Void,
        onSystemEvent: @escaping @Sendable (MicSystemEvent) -> Void
    ) throws -> InputInfo {
        #if targetEnvironment(simulator)
        throw InputError.unavailable("Listening does not work in the Simulator. Use the on-screen keys here, or run Piano on an iPad.")
        #else
        self.sink = sink
        self.onSystemEvent = onSystemEvent
        return try startEngine(useSinkNode: usingSinkNode)
        #endif
    }

    @MainActor
    private func startEngine(useSinkNode: Bool) throws -> InputInfo {
        tearDown()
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
            throw InputError.engine(error.localizedDescription)
        }
        // A fresh engine each time: after a media-services reset or a route change the old one
        // is not to be trusted.
        engine = AVAudioEngine()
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

        let sink = self.sink
        let sinkNodeUsable = !format.isInterleaved
        if useSinkNode, sinkNodeUsable {
            let node = AVAudioSinkNode { timestamp, frameCount, bufferList in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
                guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                sink?(Array(UnsafeBufferPointer(start: data, count: Int(frameCount))), timestamp.pointee.mHostTime)
                return noErr
            }
            engine.attach(node)
            engine.connect(input, to: node, format: format)
        } else {
            input.installTap(onBus: 0, bufferSize: 256, format: format) { [weak self] buffer, time in
                guard let channel = buffer.floatChannelData?[0] else { return }
                let frames = Int(buffer.frameLength)
                sink?(Array(UnsafeBufferPointer(start: channel, count: frames)), time.hostTime)
                if frames > Self.largestTapBlock { self?.switchToSinkNode() }
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw InputError.engine(error.localizedDescription)
        }
        usingSinkNode = useSinkNode && sinkNodeUsable
        observe(session)
        return InputInfo(
            sampleRate: format.sampleRate, ioBufferMs: session.ioBufferDuration * 1000,
            inputLatencyMs: session.inputLatency * 1000, requestedFrames: 256,
            route: session.currentRoute.inputs.first?.portName ?? "unknown",
            path: usingSinkNode ? "sink node" : "tap")
    }

    /// The tap delivered big blocks: rebuild with the sink node.
    private func switchToSinkNode() {
        guard !usingSinkNode, !switchPending else { return }
        switchPending = true
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                defer { switchPending = false }
                guard !usingSinkNode, sink != nil else { return }
                _ = try? startEngine(useSinkNode: true)
            }
        }
    }

    @MainActor
    public func stop() {
        tearDown()
        sink = nil
        onSystemEvent = nil
        switchPending = false
    }

    @MainActor
    private func tearDown() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    @MainActor
    private func observe(_ session: AVAudioSession) {
        let center = NotificationCenter.default
        let report = onSystemEvent
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                switch type {
                case .began: report?(.interruptionBegan)
                case .ended: report?(.interruptionEnded)
                default: break
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
                // Only a microphone appearing or going away: not our own category change.
                if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable { report?(.routeChanged) }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { _ in
                report?(.mediaServicesReset)
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                report?(.configurationChanged)
            },
        ]
    }
}
#endif
