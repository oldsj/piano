import AVFoundation
import Observation
import PianoKit
import PitchKit
import SwiftUI

/// What is lit on the keyboard right now.
struct Lit: Equatable {
    var id = UUID()
    var note: Int
    var confidence: Float
    var alsoHeard: Int?
    var settled: Bool
}

/// A take being recorded.
struct ActiveTake {
    var script: TakeScript
    var heard = 0
    var step = 0
    var latenciesMs: [Double] = []
    var url: URL
}

struct SavedTake: Equatable {
    var script: TakeScript
    var wav: URL
    var json: URL
    var heard: Int
}

/// The two ends of the keyboard, for the range check.
enum RangeEnd: String, CaseIterable {
    case lowest, highest
}

/// What the range check heard for one end of the keyboard.
struct RangeHeard: Equatable {
    var note: Int
    var hz: Float?
    var confidence: Float
}

/// What the parent area knows about listening: the live view, the range check and the recording
/// takes. It shares the microphone with the game (`AudioInput` counts who is using it).
@MainActor
@Observable
final class ListenModel {
    enum Status: Equatable {
        case idle
        case starting
        case running
        case failed(String)

        var isFailed: Bool {
            if case .failed = self { true } else { false }
        }
    }

    let profile = KeyboardProfile.yamahaPSSE30
    let scripts: [TakeScript]

    private(set) var status = Status.idle
    private(set) var info: InputInfo?
    private(set) var levelDB: Float = -120
    private(set) var lit: Lit?
    private(set) var lastHeardAt: Date?
    /// The key a game would be waiting for in the live "wait mode" test, set by tapping a key.
    var target: Int?
    private(set) var targetResult: ExpectedResult?
    private(set) var lastAudioLatencyMs: Double?
    private(set) var latenciesMs: [Double] = []
    private(set) var active: ActiveTake?
    private(set) var saved: [String: SavedTake] = [:]
    private(set) var recordError: String?

    var voice: String {
        didSet { UserDefaults.standard.set(voice, forKey: "voice") }
    }
    var distanceCm: Int {
        didSet { UserDefaults.standard.set(distanceCm, forKey: "distanceCm") }
    }

    /// The end of the keyboard the parent is asked to press now, and what was heard for each.
    var probe: RangeEnd?
    private(set) var rangeHeard: [RangeEnd: RangeHeard] = [:]

    private let input: AudioInput
    private let clock = FrameClock()
    private var clearTask: Task<Void, Never>?
    private var observer: UUID?
    /// False once the screen that wanted the microphone has gone, even if it was still starting.
    private var wanted = false

    init(input: AudioInput) {
        let profile = KeyboardProfile.yamahaPSSE30
        self.input = input
        scripts = RecordingGuide.takes(for: profile)
        voice = UserDefaults.standard.string(forKey: "voice") ?? profile.recommendedVoice
        let stored = UserDefaults.standard.integer(forKey: "distanceCm")
        distanceCm = stored == 0 ? 40 : stored
        loadSaved()
    }

    // MARK: Listening

    func start() async {
        switch status {
        case .idle, .failed: break
        case .starting, .running: return
        }
        status = .starting
        wanted = true
        do {
            let model = self
            let started = try await input.start()
            guard wanted else {
                input.stop()
                status = .idle
                return
            }
            info = started
            observer = input.observe(
                onEvent: { event in
                    DispatchQueue.main.async { MainActor.assumeIsolated { model.handle(event) } }
                },
                onLevel: { db in
                    DispatchQueue.main.async { MainActor.assumeIsolated { model.levelDB = db } }
                })
            status = .running
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        wanted = false
        guard status == .running else {
            if status == .starting || status.isFailed { status = .idle }
            return
        }
        if let observer { input.stopObserving(observer) }
        observer = nil
        input.stop()
        status = .idle
    }

    private func handle(_ live: LiveEvent) {
        let event = live.event
        let detection = event.analysis.detection
        if event.stage == .provisional {
            // Press-to-screen: from the attack reaching the microphone to the frame that shows it.
            let onset = live.onsetHostSeconds
            lastAudioLatencyMs = Double(event.audioLatencySeconds(sampleRate: 48_000)) * 1000
            clock.nextFrame { [weak self] screenTime in
                guard let self else { return }
                let ms = (screenTime - onset) * 1000
                self.latenciesMs.append(ms)
                if self.latenciesMs.count > 200 { self.latenciesMs.removeFirst() }
                if self.active != nil { self.active?.latenciesMs.append(ms) }
            }
        } else if active != nil {
            active?.heard += 1
            active?.step = min(active!.script.presses.count, active!.step + 1)
        }
        if let detection {
            lit = Lit(
                note: detection.note, confidence: detection.confidence,
                alsoHeard: detection.alsoHeard, settled: event.stage == .final)
        } else if event.stage == .final {
            lit = nil
        }
        lastHeardAt = Date()
        if let probe, event.stage == .final, let detection {
            rangeHeard[probe] = RangeHeard(note: detection.note, hz: detection.estimatedHz, confidence: detection.confidence)
        }
        if let target, event.stage == .final {
            targetResult = event.analysis.expected(target)
        }
        scheduleClear()
    }

    private func scheduleClear() {
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.lit = nil
        }
    }

    func forgetRangeCheck() {
        probe = nil
        rangeHeard = [:]
    }

    func resetTargetResult() { targetResult = nil }

    func clearTarget() {
        target = nil
        targetResult = nil
    }

    var latencySummary: (median: Double, p95: Double, count: Int)? {
        guard !latenciesMs.isEmpty else { return nil }
        let s = latenciesMs.sorted()
        return (s[s.count / 2], s[min(s.count - 1, Int(Double(s.count - 1) * 0.95))], s.count)
    }

    // MARK: Takes

    private var takesDirectory: URL {
        let dir = URL.documentsDirectory.appending(path: "Takes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadSaved() {
        for script in scripts {
            let wav = takesDirectory.appending(path: "\(script.id).wav")
            let json = takesDirectory.appending(path: "\(script.id).json")
            if FileManager.default.fileExists(atPath: wav.path), FileManager.default.fileExists(atPath: json.path) {
                saved[script.id] = SavedTake(script: script, wav: wav, json: json, heard: 0)
            }
        }
    }

    var allTakeFiles: [URL] {
        scripts.compactMap { saved[$0.id] }.flatMap { [$0.wav, $0.json] }
    }

    func startTake(_ script: TakeScript) {
        guard status == .running, active == nil else { return }
        recordError = nil
        let url = takesDirectory.appending(path: "\(script.id).wav")
        do {
            try input.beginRecording(to: url)
            active = ActiveTake(script: script, url: url)
            lit = nil
        } catch {
            recordError = "Could not start the recording: \(error.localizedDescription)"
        }
    }

    func stepTake(by delta: Int) {
        guard var take = active else { return }
        take.step = max(0, min(take.script.presses.count, take.step + delta))
        active = take
    }

    func finishTake(save: Bool) {
        guard let take = active else { return }
        input.endRecording()
        active = nil
        let json = takesDirectory.appending(path: "\(take.script.id).json")
        guard save else {
            try? FileManager.default.removeItem(at: take.url)
            try? FileManager.default.removeItem(at: json)
            saved[take.script.id] = nil
            return
        }
        let sidecar = TakeSidecar(
            profileId: profile.id, kind: take.script.kind, room: take.script.room, sampleRate: 48_000,
            voice: voice, distanceCm: distanceCm, presses: take.script.presses,
            liveLatenciesMs: take.latenciesMs.map { ($0 * 10).rounded() / 10 })
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(sidecar).write(to: json)
            saved[take.script.id] = SavedTake(script: take.script, wav: take.url, json: json, heard: take.heard)
        } catch {
            recordError = "Could not save the take's notes: \(error.localizedDescription)"
        }
    }
}
