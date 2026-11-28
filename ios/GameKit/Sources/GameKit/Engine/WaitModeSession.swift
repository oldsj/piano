import Foundation
import Observation

/// One play-through on screen: the engine, what the keyboard shows, and what the game says.
/// It listens to a `NoteInput` and tells it what wait mode expects next.
@MainActor
@Observable
public final class WaitModeSession {
    public enum Phase: Equatable {
        case playing
        case finished(PlaySummary)
    }

    public let song: Song
    public private(set) var engine: WaitModeEngine
    public private(set) var phase: Phase = .playing
    /// What the game says now.
    public private(set) var message = GameText.startPrompt
    /// Keys lit now: the targets, the hint, and a short flash for what was just played.
    public private(set) var highlights: [Int: KeyHighlight] = [:]

    private var flashes: [Int: KeyHighlight] = [:]
    private var flashToken = 0
    private let input: (any NoteInput)?
    private let flashDuration: Duration

    public init(song: Song, input: (any NoteInput)?, flashDuration: Duration = .milliseconds(450)) {
        self.song = song
        self.input = input
        self.flashDuration = flashDuration
        self.engine = WaitModeEngine(song: song)
        refresh()
    }

    /// The beat of the notes being waited for; the end of the song once it is over.
    public var currentBeat: Double { engine.currentStep?.startBeat ?? song.lengthInBeats }

    /// Takes notes from the input until it ends or the task is cancelled.
    public func run() async {
        guard let input else { return }
        input.expect(engine.expected)
        for await event in input.events {
            handle(event)
            if case .finished = phase { return }
        }
    }

    /// One note in. Public so a screen (or a test) can feed it without a stream.
    public func handle(_ event: NoteEvent) {
        guard phase == .playing else { return }
        switch engine.handle(event) {
        case .ignored:
            return
        case .correct(let note, let stepDone, let songDone):
            flash(note, .correct)
            if songDone {
                let summary = engine.summary
                phase = .finished(summary)
                message = GameText.finished(stars: summary.stars)
            } else {
                message = stepDone ? GameText.correct(streak: engine.streak) : GameText.chordMore
            }
        case .missed(let note, _, let hint):
            flash(note, .nudge)
            message = hint.map { GameText.hint(note: $0) } ?? GameText.tryTheGlowingKey
        }
        refresh()
        input?.expect(engine.expected)
    }

    /// Lets the short flashes of the last notes end now. For screenshots and tests.
    public func settle() {
        flashes.removeAll()
        flashToken += 1
        refresh()
    }

    private func flash(_ note: Int, _ kind: KeyHighlight) {
        flashes[note] = kind
        flashToken += 1
        let token = flashToken
        let duration = flashDuration
        Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, self.flashToken == token else { return }
            self.flashes.removeAll()
            self.refresh()
        }
    }

    private func refresh() {
        var lit: [Int: KeyHighlight] = [:]
        for note in engine.expected { lit[note] = .target }
        if let hint = engine.hint { lit[hint] = .hint }
        for (note, kind) in flashes { lit[note] = kind }
        highlights = lit
    }
}
