import Testing
@testable import GameKit

@Suite("Note input")
struct InputTests {
    @Test func touchDeliversPressesInOrderWithTheClock() async {
        let times = Locked<[Double]>([1, 2, 3])
        let input = TouchNoteInput(clock: { times.withLock { $0.removeFirst() } })
        input.press(60); input.press(64); input.press(60)
        input.finish()
        var got: [NoteEvent] = []
        for await e in input.events { got.append(e) }
        #expect(got.map(\.note) == [60, 64, 60])
        #expect(got.map(\.time) == [1, 2, 3])
        #expect(got.allSatisfy { $0.source == .touch && $0.confidence == 1 })
    }

    @Test func scriptedInputPlaysAndRemembersWhatWasExpected() async {
        let input = ScriptedNoteInput(source: .microphone)
        input.expect([60])
        input.play([60, 62])
        input.expect([])
        input.finish()
        var got: [NoteEvent] = []
        for await e in input.events { got.append(e) }
        #expect(got.map(\.note) == [60, 62])
        #expect(got.allSatisfy { $0.source == .microphone })
        #expect(got[0].time < got[1].time)
        #expect(input.announcedExpectations == [[60], []])
    }

    @Test func anyInputCanStandBehindTheProtocol() {
        let inputs: [any NoteInput] = [TouchNoteInput(), ScriptedNoteInput()]
        for i in inputs { i.expect([60]) }
        #expect(inputs.count == 2)
    }
}

@Suite("Keyboard geometry")
struct LayoutTests {
    @Test func firstKeyboardIsThirtySevenKeysWithTwentyThreeWhites() {
        let l = KeyboardLayout(range: .firstKeyboard)
        #expect(l.keys.count == 37)
        #expect(l.whiteKeyCount == 22)
        #expect(l.width == 22)
        #expect(l.keys.filter(\.isBlack).count == 15)
    }

    @Test func blackKeysSitOnTheLinesBetweenWhiteKeys() throws {
        let l = KeyboardLayout(range: .firstKeyboard)
        let fSharp = try #require(l.key(for: 42))
        let f = try #require(l.key(for: 41)), g = try #require(l.key(for: 43))
        #expect(fSharp.isBlack && fSharp.midX == g.x)
        #expect(f.x == 0 && g.x == 1)
    }

    @Test func noGapsAndNoOverlapsAmongWhiteKeys() {
        let whites = KeyboardLayout(range: KeyboardRange(lowest: 48, highest: 72)).keys.filter { !$0.isBlack }
        for (a, b) in zip(whites, whites.dropFirst()) { #expect(a.x + a.width == b.x) }
    }

    @Test func aRangeStartingOnABlackKeyStillFits() {
        let l = KeyboardLayout(range: KeyboardRange(lowest: 42, highest: 44))
        #expect(l.keys.allSatisfy { $0.x >= 0 && $0.x + $0.width <= l.width + 1e-9 })
    }

    @Test func notesOutsideTheRangeHaveNoKey() {
        let l = KeyboardLayout(range: KeyboardRange(lowest: 60, highest: 72))
        #expect(l.key(for: 59) == nil && l.key(for: 73) == nil && l.key(for: 60) != nil)
    }

    @Test func miniKeysAreShorterThanStandardOnes() {
        let mini = KeyboardLayout(range: .firstKeyboard, proportions: .mini)
        let std = KeyboardLayout(range: .firstKeyboard, proportions: .standard)
        #expect(mini.height(forWidth: 1000) < std.height(forWidth: 1000))
    }

    @Test func noteNames() {
        #expect(NoteName.full(60) == "C4" && NoteName.full(41) == "F2" && NoteName.full(77) == "F5")
        #expect(NoteName.letter(61) == "C♯" && NoteName.isBlack(61) && !NoteName.isBlack(62))
        #expect(NoteName.spoken(66) == "F sharp")
    }
}

@Suite("Combined input")
struct CombinedInputTests {
    @Test func hearsEveryInputAndTellsEachWhatIsExpected() async {
        let a = ScriptedNoteInput(), b = ScriptedNoteInput(source: .microphone)
        let both = CombinedNoteInput([a, b])
        both.expect([60])
        a.play(60)
        b.play(62)
        var got: [NoteEvent] = []
        for await e in both.events {
            got.append(e)
            if got.count == 2 { break }
        }
        #expect(Set(got.map(\.note)) == [60, 62])
        #expect(Set(got.map(\.source)) == [.touch, .microphone])
        #expect(a.announcedExpectations == [[60]] && b.announcedExpectations == [[60]])
        both.finish()
    }
}
