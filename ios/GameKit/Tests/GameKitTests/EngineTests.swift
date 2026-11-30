import Testing
@testable import GameKit

private func tune(_ pitches: [Int]) -> Song {
    Song(id: "t", title: "T", tempo: 100, timeSignature: .init(beats: 4, beatUnit: 4),
         notes: pitches.enumerated().map { .init(pitch: $1, start: Double($0), length: 1) })
}

private func press(_ note: Int, confidence: Double = 1) -> NoteEvent {
    NoteEvent(note: note, time: 0, confidence: confidence, source: .touch)
}

@Suite("Wait mode engine")
struct WaitModeEngineTests {
    @Test func stepsThroughASongWithOnePressPerNote() {
        var e = WaitModeEngine(song: tune([60, 62, 64]))
        #expect(e.expected == [60])
        #expect(e.handle(press(60)) == .correct(note: 60, stepDone: true, songDone: false))
        #expect(e.expected == [62])
        _ = e.handle(press(62))
        #expect(e.handle(press(64)) == .correct(note: 64, stepDone: true, songDone: true))
        #expect(e.isFinished && e.expected.isEmpty)
        #expect(e.summary == PlaySummary(steps: 3, correctPresses: 3, missedPresses: 0, hintedSteps: 0, stars: 3))
    }

    @Test func aWrongNoteWaitsAndCountsAsAMiss() {
        var e = WaitModeEngine(song: tune([60, 62]))
        #expect(e.handle(press(65)) == .missed(note: 65, misses: 1, hint: nil))
        #expect(e.stepIndex == 0 && e.expected == [60])
        #expect(e.handle(press(60)) == .correct(note: 60, stepDone: true, songDone: false))
        #expect(e.summary.missedPresses == 1)
    }

    @Test func theHintComesAfterTwoMissesOnTheSameNote() {
        var e = WaitModeEngine(song: tune([60, 62]))
        _ = e.handle(press(61))
        #expect(e.hint == nil)
        #expect(e.handle(press(63)) == .missed(note: 63, misses: 2, hint: 60))
        #expect(e.hint == 60)
        // It stays up while they keep trying, and is counted once.
        #expect(e.handle(press(64)) == .missed(note: 64, misses: 3, hint: 60))
        #expect(e.summary.hintedSteps == 1)
        _ = e.handle(press(60))
        #expect(e.hint == nil)
    }

    @Test func missesOnDifferentNotesDoNotAddUp() {
        var e = WaitModeEngine(song: tune([60, 62, 64]))
        _ = e.handle(press(61))
        _ = e.handle(press(60))
        _ = e.handle(press(61))
        _ = e.handle(press(62))
        #expect(e.hint == nil && e.summary.hintedSteps == 0)
    }

    @Test func aChordNeedsEveryNoteInAnyOrder() {
        let chord = Song(id: "c", title: "C", tempo: 90, timeSignature: .init(beats: 4, beatUnit: 4),
                         notes: [.init(pitch: 64, start: 0, length: 1), .init(pitch: 60, start: 0, length: 1),
                                 .init(pitch: 67, start: 0, length: 1), .init(pitch: 72, start: 1, length: 1)])
        var e = WaitModeEngine(song: chord)
        #expect(e.steps.map(\.pitches) == [[60, 64, 67], [72]])
        #expect(e.handle(press(67)) == .correct(note: 67, stepDone: false, songDone: false))
        #expect(e.handle(press(67)) == .ignored)
        #expect(e.expected == [60, 64])
        _ = e.handle(press(60))
        #expect(e.handle(press(64)) == .correct(note: 64, stepDone: true, songDone: false))
        #expect(e.expected == [72])
    }

    @Test func uncertainPressesAndPressesAfterTheEndAreIgnored() {
        var e = WaitModeEngine(song: tune([60]))
        #expect(e.handle(press(61, confidence: 0.2)) == .ignored)
        #expect(e.handle(press(60, confidence: 0.2)) == .ignored)
        #expect(e.summary.missedPresses == 0 && e.stepIndex == 0)
        _ = e.handle(press(60))
        #expect(e.handle(press(60)) == .ignored)
        #expect(e.summary.correctPresses == 1)
    }

    @Test func repeatedNotesAreSeparateSteps() {
        var e = WaitModeEngine(song: tune([60, 60]))
        #expect(e.handle(press(60)) == .correct(note: 60, stepDone: true, songDone: false))
        #expect(e.handle(press(60)) == .correct(note: 60, stepDone: true, songDone: true))
    }

    @Test func streakResetsOnAMiss() {
        var e = WaitModeEngine(song: tune([60, 62, 64]))
        _ = e.handle(press(60)); _ = e.handle(press(62))
        #expect(e.streak == 2)
        _ = e.handle(press(60))
        #expect(e.streak == 0)
    }

    @Test func anEmptySongIsFinishedAtOnce() {
        let e = WaitModeEngine(song: tune([]))
        #expect(e.isFinished)
    }

    @Test func starsFollowAccuracyAndHints() {
        #expect(WaitModeEngine.stars(accuracy: 1, hintedSteps: 0, steps: 20) == 3)
        #expect(WaitModeEngine.stars(accuracy: 0.9, hintedSteps: 0, steps: 20) == 3)
        #expect(WaitModeEngine.stars(accuracy: 1, hintedSteps: 1, steps: 20) == 2)
        #expect(WaitModeEngine.stars(accuracy: 0.89, hintedSteps: 0, steps: 20) == 2)
        #expect(WaitModeEngine.stars(accuracy: 0.7, hintedSteps: 5, steps: 20) == 2)
        #expect(WaitModeEngine.stars(accuracy: 0.7, hintedSteps: 6, steps: 20) == 1)
        #expect(WaitModeEngine.stars(accuracy: 0.69, hintedSteps: 0, steps: 20) == 1)
        #expect(WaitModeEngine.stars(accuracy: 0, hintedSteps: 20, steps: 20) == 1)
    }

    @Test func starsNeverRiseWithMoreMissesOrHints() {
        for steps in [4, 16, 40] {
            for hints in 0...steps {
                var last = 3
                for percent in stride(from: 100, through: 0, by: -1) {
                    let s = WaitModeEngine.stars(accuracy: Double(percent) / 100, hintedSteps: hints, steps: steps)
                    #expect(s <= last && (1...3).contains(s))
                    last = s
                }
            }
        }
        for percent in 0...100 {
            var last = 3
            for hints in 0...20 {
                let s = WaitModeEngine.stars(accuracy: Double(percent) / 100, hintedSteps: hints, steps: 20)
                #expect(s <= last)
                last = s
            }
        }
    }

    @Test func everyBundledSongCanBePlayedThroughByItsOwnNotes() throws {
        for song in try SongLibrary.bundled().songs {
            var e = WaitModeEngine(song: song)
            for note in song.notes.sorted(by: { $0.start < $1.start }) { _ = e.handle(press(note.pitch)) }
            #expect(e.isFinished, "\(song.id)")
            #expect(e.summary.stars == 3, "\(song.id)")
        }
    }
}

@Suite("Feedback words")
struct GameTextTests {
    @Test func noHarshWords() {
        let all = [GameText.startPrompt, GameText.tryTheGlowingKey, GameText.chordMore, GameText.hint(note: 61),
                   GameText.finished(stars: 1), GameText.finished(stars: 2), GameText.finished(stars: 3)]
            + (0...8).map { GameText.correct(streak: $0) }
        for text in all {
            let lower = text.lowercased()
            for word in ["wrong", "incorrect", "fail", "error", "bad", "!"] {
                #expect(!lower.contains(word), "'\(text)' contains \(word)")
            }
        }
    }

    @Test func hintNamesTheNote() {
        #expect(GameText.hint(note: 66).contains("F sharp"))
    }
}

@Suite("Layout for any orientation")
struct LayoutScaleTests {
    @Test func aTallerLaneShowsMoreBeatsNotBiggerOnes() {
        let landscape = LaneScale.visibleBeats(forHeight: 380)
        let portrait = LaneScale.visibleBeats(forHeight: 820)
        #expect(portrait > landscape)
        #expect(abs(380 / landscape - 820 / portrait) < 25)
        #expect(LaneScale.visibleBeats(forHeight: 10) == 4)
        #expect(LaneScale.visibleBeats(forHeight: 5000) == 10)
    }

    @Test func theKeyboardIsAlwaysFullWidthAndFitsAPortraitWindow() {
        let layout = KeyboardLayout(range: .firstKeyboard, proportions: .mini)
        // An iPad upright, and a resized window: the keys stay 22 across and short.
        for width in [834.0, 700, PlayView.minimumWidth] {
            #expect(layout.height(forWidth: width - 40) < width * 0.35)
            #expect((width - 40) / Double(layout.whiteKeyCount) >= 20)
        }
    }

    @Test func tooNarrowAskForASidewaysScreen() {
        #expect(PlayView.isTooNarrow(width: 400) && !PlayView.isTooNarrow(width: 834))
        #expect(!PlayView.isTooNarrow(width: PlayView.minimumWidth))
    }
}

@Suite("One rule for an accepted note")
struct VettedNoteTests {
    @Test func aVettedNoteCountsWhateverItsConfidence() {
        var e = WaitModeEngine(song: tune([60, 62]))
        let low = NoteEvent(note: 60, time: 0, confidence: 0.31, source: .microphone, vetted: true)
        #expect(e.handle(low) == .correct(note: 60, stepDone: true, songDone: false))
        // A vetted miss counts as well: its source decided.
        let miss = NoteEvent(note: 65, time: 0, confidence: 0.2, source: .microphone, vetted: true)
        #expect(e.handle(miss) == .missed(note: 65, misses: 1, hint: nil))
    }

    @Test func aSourceThatDoesNotVetItsNotesStillHasTheGate() {
        var e = WaitModeEngine(song: tune([60]))
        #expect(e.handle(NoteEvent(note: 60, time: 0, confidence: 0.31, source: .microphone)) == .ignored)
        #expect(e.handle(NoteEvent(note: 60, time: 0, confidence: 0.5, source: .microphone)) == .correct(note: 60, stepDone: true, songDone: true))
    }
}

@Suite("Songs follow the keyboard")
struct FittedSongTests {
    private let hb = try! SongLibrary.bundled().song(id: "happy-birthday")!

    @Test func aSongThatFitsIsLeftAlone() {
        #expect(hb.fitted(to: KeyboardRange(lowest: 41, highest: 77)) == hb)
    }

    @Test func aSongThatStillFitsAnOctaveHigherIsNotMoved() {
        #expect(hb.fitted(to: KeyboardRange(lowest: 53, highest: 89)) == hb)
    }

    @Test func aKeyboardTwoOctavesHigherMovesTheSongUpWholeOctavesOnly() throws {
        let range = KeyboardRange(lowest: 65, highest: 101)
        let moved = try #require(hb.fitted(to: range))
        #expect(moved.notes.map(\.pitch) == hb.notes.map { $0.pitch + 12 })
        #expect(zip(moved.notes, hb.notes).allSatisfy { ($0.pitch - $1.pitch) % 12 == 0 })
        #expect(moved.notes.map(\.start) == hb.notes.map(\.start))
        #expect(SongValidator.validate(moved, range: range) == [])
    }

    @Test func aKeyboardLowerMovesItDown() throws {
        let range = KeyboardRange(lowest: 29, highest: 65)
        let moved = try #require(hb.fitted(to: range))
        #expect(moved.notes.map(\.pitch) == hb.notes.map { $0.pitch - 12 })
    }

    @Test func aSongWiderThanTheKeyboardIsRefusedAndNeverBent() {
        #expect(hb.fitted(to: KeyboardRange(lowest: 55, highest: 60)) == nil)
    }

    @Test func everyBundledSongFitsEveryOctaveOfTheRemiesPossibleRanges() throws {
        let library = try SongLibrary.bundled()
        for shift in [-12, 0, 12, 24] {
            let range = KeyboardRange(lowest: 41 + shift, highest: 77 + shift)
            let fitted = library.fitted(to: range)
            #expect(fitted.songs.count == library.songs.count)
            for s in fitted.songs { #expect(SongValidator.validate(s, range: range) == [], "\(s.id) at \(shift)") }
        }
    }
}

@MainActor
@Suite("Screen wake")
struct ScreenWakeTests {
    @Test func theScreenStaysOnUntilEveryHolderHasLetGo() {
        var states: [Bool] = []
        let wake = ScreenWake { states.append($0) }
        wake.hold(); wake.hold()
        #expect(states == [true])
        wake.release()
        #expect(states == [true])
        wake.release()
        #expect(states == [true, false])
        wake.release()  // too many releases change nothing
        #expect(states == [true, false] && wake.holders == 0)
    }
}
