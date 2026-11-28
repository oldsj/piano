import Foundation
import Testing
@testable import GameKit

private func tempFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("gamekit-\(UUID().uuidString)/players.json")
}

@Suite("Players and progress")
struct PlayerTests {
    @Test func starsOnlyGoUp() {
        var p = Player(name: "Player 1", color: .teal, world: .starforge)
        p.record(songID: "a", stars: 2)
        p.record(songID: "a", stars: 1)
        #expect(p.stars(for: "a") == 2 && p.progress["a"]?.plays == 2)
        p.record(songID: "a", stars: 9)
        #expect(p.stars(for: "a") == 3)
    }

    @Test func aSongOpensWhenTheOneBeforeIsPassed() {
        var p = Player(name: "Player 1", color: .teal, world: .starforge)
        let order = ["a", "b", "c"]
        #expect(p.isUnlocked(songID: "a", in: order))
        #expect(!p.isUnlocked(songID: "b", in: order))
        p.record(songID: "a", stars: 1)
        #expect(p.isUnlocked(songID: "b", in: order))
        #expect(!p.isUnlocked(songID: "c", in: order))
        #expect(!p.isUnlocked(songID: "missing", in: order))
    }

    @MainActor @Test func theStoreKeepsPlayersAcrossLaunches() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = PlayerStore(fileURL: file)
        let a = first.add(name: "  Player 1 ", color: .coral, world: .frostspire)
        let b = first.add(name: "", color: .sky, world: .starforge)
        first.recordFinish(player: a.id, songID: "happy-birthday", stars: 3)
        first.currentID = b.id

        let second = PlayerStore(fileURL: file)
        #expect(second.players.map(\.name) == ["Player 1", "Player 2"])
        #expect(second.players[0].stars(for: "happy-birthday") == 3)
        #expect(second.players.map(\.world) == [.frostspire, .starforge])
        #expect(second.players.map(\.color) == [.coral, .sky])
    }

    @MainActor @Test func aBlankNameGetsAPlaceholderAndALongOneIsCut() {
        let store = PlayerStore(fileURL: nil)
        #expect(store.add(name: "  ", color: .teal, world: .starforge).name == "Player 1")
        #expect(store.add(name: String(repeating: "x", count: 80), color: .teal, world: .starforge).name.count == 24)
    }

    @MainActor @Test func removingTheCurrentPlayerPicksAnother() {
        let store = PlayerStore(fileURL: nil)
        let a = store.add(name: "Player 1", color: .teal, world: .starforge)
        let b = store.add(name: "Player 2", color: .rose, world: .frostspire)
        #expect(store.current?.id == a.id)
        store.remove(a.id)
        #expect(store.current?.id == b.id && store.players.count == 1)
        store.remove(b.id)
        #expect(store.current == nil)
    }

    @MainActor @Test func anUnreadableFileIsKeptAsideNotOverwritten() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let store = PlayerStore(fileURL: file)
        #expect(store.players.isEmpty)
        let aside = file.deletingPathExtension().appendingPathExtension("unreadable.json")
        #expect(try Data(contentsOf: aside) == Data("not json".utf8))
        store.add(name: "Player 1", color: .teal, world: .starforge)
        #expect(PlayerStore(fileURL: file).players.count == 1)
    }

    @MainActor @Test func theFileHoldsNothingButWhatWasTypedIn() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PlayerStore(fileURL: file)
        store.add(name: "Player 1", color: .teal, world: .starforge)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("http") && text.contains("Player 1"))
    }
}

@Suite("Falling-note playhead")
struct LanePlayheadTests {
    @Test func theFirstFrameStartsWhereTheSongIs() {
        var p = LanePlayhead()
        #expect(p.advance(to: 100, target: 12, beatsPerSecond: 1.5) == 12)
    }

    @Test func itFallsAtTheSongsSpeedAndStopsExactlyOnTheNote() {
        var p = LanePlayhead(position: 0)
        p.advance(to: 0, target: 0, beatsPerSecond: 2)
        var t = 0.0
        var last = 0.0
        for _ in 0..<600 {
            t += 1.0 / 120
            let pos = p.advance(to: t, target: 0.25, beatsPerSecond: 2)
            #expect(pos >= last && pos <= 0.25)
            last = pos
        }
        #expect(last == 0.25)
    }

    @Test func itCatchesUpFasterWhenFarBehind() {
        var near = LanePlayhead(position: 0), far = LanePlayhead(position: 0)
        near.advance(to: 0, target: 0, beatsPerSecond: 1.5)
        far.advance(to: 0, target: 0, beatsPerSecond: 1.5)
        let a = near.advance(to: 0.1, target: 0.5, beatsPerSecond: 1.5)
        let b = far.advance(to: 0.1, target: 4, beatsPerSecond: 1.5)
        #expect(b > a)
        #expect(a >= 0.1 * 1.5 - 1e-9)
    }

    @Test func aLongStallDoesNotJumpTheNotes() {
        var p = LanePlayhead(position: 0)
        p.advance(to: 0, target: 0, beatsPerSecond: 1)
        #expect(p.advance(to: 60, target: 100, beatsPerSecond: 1) <= 0.25 * 100 * LanePlayhead.catchUp)
    }

    @Test func goingBackJumpsThere() {
        var p = LanePlayhead(position: 0)
        p.advance(to: 0, target: 8, beatsPerSecond: 1)
        #expect(p.advance(to: 0.01, target: 0, beatsPerSecond: 1) == 0)
    }
}

@MainActor
@Suite("Wait-mode session")
struct SessionTests {
    private func tune(_ pitches: [Int]) -> Song {
        Song(id: "t", title: "T", tempo: 100, timeSignature: .init(beats: 4, beatUnit: 4),
             notes: pitches.enumerated().map { .init(pitch: $1, start: Double($0), length: 1) })
    }

    @Test func playsThroughAScriptedInputAndTellsItWhatIsExpected() async {
        let input = ScriptedNoteInput()
        let session = WaitModeSession(song: tune([60, 62]), input: input, flashDuration: .milliseconds(5))
        input.play([61, 63, 60, 62])
        input.finish()
        await session.run()
        guard case .finished(let summary) = session.phase else { Issue.record("not finished"); return }
        #expect(summary.missedPresses == 2 && summary.hintedSteps == 1 && summary.stars == 1)
        #expect(session.message == GameText.finished(stars: 1))
        #expect(input.announcedExpectations.first == [60])
        #expect(input.announcedExpectations.last == [])
    }

    @Test func keysLightForTheTargetThenTheHint() {
        let session = WaitModeSession(song: tune([60, 62]), input: nil)
        #expect(session.highlights == [60: .target])
        session.handle(NoteEvent(note: 61, time: 0, source: .touch))
        #expect(session.highlights[61] == .nudge && session.highlights[60] == .target)
        #expect(session.message == GameText.tryTheGlowingKey)
        session.handle(NoteEvent(note: 63, time: 0, source: .touch))
        #expect(session.highlights[60] == .hint)
        #expect(session.message == GameText.hint(note: 60))
        session.settle()
        #expect(session.highlights == [60: .hint])
    }

    @Test func aFlashEndsByItself() async throws {
        let session = WaitModeSession(song: tune([60, 62]), input: nil, flashDuration: .milliseconds(10))
        session.handle(NoteEvent(note: 60, time: 0, source: .touch))
        #expect(session.highlights[60] == .correct)
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.highlights == [62: .target])
    }

    @Test func theLaneFollowsTheStepsAndEndsAtTheEndOfTheSong() {
        let session = WaitModeSession(song: tune([60, 62]), input: nil)
        #expect(session.currentBeat == 0)
        session.handle(NoteEvent(note: 60, time: 0, source: .touch))
        #expect(session.currentBeat == 1)
        session.handle(NoteEvent(note: 62, time: 0, source: .touch))
        #expect(session.currentBeat == 2)
    }

    @Test func pressesAfterTheEndChangeNothing() {
        let session = WaitModeSession(song: tune([60]), input: nil)
        session.handle(NoteEvent(note: 60, time: 0, source: .touch))
        let phase = session.phase
        session.handle(NoteEvent(note: 61, time: 0, source: .touch))
        #expect(session.phase == phase)
    }
}
