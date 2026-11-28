import Foundation
import Testing
@testable import GameKit

private let range = KeyboardRange.firstKeyboard

private func song(_ notes: [Song.Note], phrases: [Song.Phrase] = [], pickup: Double = 0) -> Song {
    Song(id: "t", title: "T", tempo: 100, timeSignature: .init(beats: 4, beatUnit: 4), pickup: pickup,
         notes: notes, phrases: phrases)
}

private func note(_ pitch: Int, _ start: Double, _ length: Double = 1, hand: Hand? = .right) -> Song.Note {
    Song.Note(pitch: pitch, start: start, length: length, hand: hand)
}

@Suite("Song validator")
struct SongValidatorTests {
    @Test func aPlainSongIsValid() {
        let s = song([note(60, 0), note(62, 1), note(64, 2)])
        #expect(SongValidator.validate(s, range: range, requirePhrases: false).isEmpty)
    }

    @Test func notesOutsideTheKeyboardAreReported() {
        let s = song([note(40, 0), note(60, 1), note(78, 2)])
        let issues = SongValidator.validate(s, range: range, requirePhrases: false)
        #expect(issues == [.noteOutOfRange(index: 0, pitch: 40), .noteOutOfRange(index: 2, pitch: 78)])
    }

    @Test func theRangeComesFromTheParameter() {
        let s = song([note(60, 0), note(72, 1)])
        let narrow = KeyboardRange(lowest: 60, highest: 71)
        #expect(SongValidator.validate(s, range: narrow, requirePhrases: false) == [.noteOutOfRange(index: 1, pitch: 72)])
    }

    @Test func overlapInOneHandIsReportedButAChordIsNot() {
        let overlap = song([note(60, 0, 2), note(62, 1)])
        #expect(SongValidator.validate(overlap, range: range, requirePhrases: false)
            == [.overlap(hand: .right, first: 0, second: 1)])
        let chord = song([note(60, 0, 2), note(64, 0, 2), note(67, 0, 2)])
        #expect(SongValidator.validate(chord, range: range, requirePhrases: false).isEmpty)
    }

    @Test func differentHandsMayOverlap() {
        let s = song([note(60, 0, 2, hand: .right), note(48, 1, 2, hand: .left)])
        #expect(SongValidator.validate(s, range: range, requirePhrases: false).isEmpty)
    }

    @Test func notesThatTouchEndToEndDoNotOverlap() {
        let s = song([note(60, 0.1 + 0.2, 0.7), note(62, 1.0)])
        #expect(SongValidator.validate(s, range: range, requirePhrases: false).isEmpty)
    }

    @Test func theSamePitchTwiceAtOnceIsReported() {
        let s = song([note(60, 0), note(60, 0)])
        #expect(SongValidator.validate(s, range: range, requirePhrases: false) == [.duplicatePitch(first: 0, second: 1)])
    }

    @Test func badLengthsStartsAndFingers() {
        var bad = note(60, -1, 0)
        bad.finger = 6
        let issues = SongValidator.validate(song([bad]), range: range, requirePhrases: false)
        #expect(issues.contains(.badLength(index: 0)))
        #expect(issues.contains(.badStart(index: 0)))
        #expect(issues.contains(.badFinger(index: 0)))
    }

    @Test func headerProblems() {
        var s = song([])
        s.tempo = 0
        s.title = " "
        s.timeSignature = .init(beats: 4, beatUnit: 3)
        let issues = SongValidator.validate(s, range: range, requirePhrases: false)
        #expect(issues.contains(.badTempo(0)))
        #expect(issues.contains(.emptyTitle))
        #expect(issues.contains(.badTimeSignature))
        #expect(issues.contains(.noNotes))
    }

    @Test func phrasesMustCoverEveryNoteWhenRequired() {
        let notes = [note(60, 0), note(62, 1), note(64, 2), note(65, 3)]
        let good = song(notes, phrases: [.init(name: "A", start: 0, end: 2), .init(name: "B", start: 2, end: 4)])
        #expect(SongValidator.validate(good, range: range).isEmpty)
        #expect(SongValidator.validate(song(notes), range: range) == [.noPhrases])

        let gap = song(notes, phrases: [.init(name: "A", start: 0, end: 2)])
        #expect(SongValidator.validate(gap, range: range) == [.noteOutsidePhrases(index: 2), .noteOutsidePhrases(index: 3)])

        let overlap = song(notes, phrases: [.init(name: "A", start: 0, end: 3), .init(name: "B", start: 2, end: 4)])
        #expect(SongValidator.validate(overlap, range: range) == [.phraseOverlap(first: 0, second: 1)])

        let past = song(notes, phrases: [.init(name: "A", start: 0, end: 9)])
        #expect(SongValidator.validate(past, range: range).contains(.phraseOutsideSong(index: 0)))
    }
}

@Suite("Song format")
struct SongFormatTests {
    @Test func roundTrips() throws {
        let s = song([note(60, 0), note(62, 1)], phrases: [.init(name: "A", start: 0, end: 2)], pickup: 1)
        #expect(try SongCodec.decode(SongCodec.encode(s)) == s)
    }

    @Test func aNewerVersionIsRefused() {
        let json = Data(#"{"version": 2, "somethingNew": true}"#.utf8)
        #expect(throws: SongFormatError.unsupportedVersion(2)) { try SongCodec.decode(json) }
    }

    @Test func garbageIsUnreadable() {
        #expect(throws: SongFormatError.unreadable) { try SongCodec.decode(Data("nope".utf8)) }
        let truncated = Data(#"{"version": 1, "id": "x"}"#.utf8)
        #expect(throws: SongFormatError.unreadable) { try SongCodec.decode(truncated) }
    }

    @Test func optionalFieldsMayBeLeftOut() throws {
        let json = Data("""
        {"version":1,"id":"x","title":"X","tempo":90,"timeSignature":{"beats":3,"beatUnit":4},
         "notes":[{"pitch":60,"start":0,"length":1}]}
        """.utf8)
        let s = try SongCodec.decode(json)
        #expect(s.world == nil && s.pickup == 0 && s.phrases.isEmpty && s.notes[0].hand == nil)
    }

    @Test func barsCountFromTheEndOfThePickup() {
        let s = song([note(60, 0, 1), note(62, 1, 4), note(64, 5, 1)], pickup: 1)
        #expect(s.lengthInBeats == 6)
        #expect(s.barCount == 2)
    }
}

@Suite("Bundled songs")
struct BundledSongTests {
    let library = try! SongLibrary.bundled()

    @Test func theExpectedSongsShipInOrder() {
        #expect(library.songs.map(\.id) == SongLibrary.bundledOrder)
        #expect(library.songs.first?.title == "Happy Birthday")
        #expect(Set(library.songs.map(\.id)).count == library.songs.count)
    }

    @Test func everySongPassesTheValidatorOnTheFirstKeyboard() {
        for s in library.songs {
            #expect(SongValidator.validate(s, range: range) == [], "\(s.id)")
        }
    }

    @Test func everySongIsBeginnerSized() {
        for s in library.songs {
            #expect((8...16).contains(s.barCount), "\(s.id) has \(s.barCount) bars")
            #expect(s.notes.allSatisfy { $0.hand == .right }, "\(s.id)")
            #expect(s.phrases.count >= 3, "\(s.id)")
        }
    }

    @Test func everySongSitsComfortablyInsideTheRange() {
        // At least a few keys clear of both ends of the keyboard.
        for s in library.songs {
            let span = s.pitchSpan!
            #expect(span.lowerBound >= range.lowest + 5 && span.upperBound <= range.highest - 5, "\(s.id)")
        }
    }

    @Test func eachWorldKeepsItsOwnPieceAndSharesTheRest() {
        let star = library.songs(in: .starforge).map(\.id)
        let frost = library.songs(in: .frostspire).map(\.id)
        #expect(star.contains("space-march") && !star.contains("ice-palace-waltz"))
        #expect(frost.contains("ice-palace-waltz") && !frost.contains("space-march"))
        #expect(star.count == 7 && frost.count == 7)
    }

    @Test func theWaltzIsInThree() {
        let waltz = library.song(id: "ice-palace-waltz")!
        #expect(waltz.timeSignature == .init(beats: 3, beatUnit: 4))
        #expect(waltz.barCount == 12)
    }

    @Test func happyBirthdayHasItsUpbeatAndTheRightTune() {
        let hb = library.song(id: "happy-birthday")!
        #expect(hb.pickup == 1)
        // G G A G C B, in C, an octave and a bit under the top of the keyboard.
        #expect(hb.notes.prefix(6).map(\.pitch) == [55, 55, 57, 55, 60, 59])
        #expect(hb.notes.count == 25)
    }

    @Test func fileNamesMatchIDs() throws {
        let folder = try #require(Bundle.module.url(forResource: "Songs", withExtension: nil))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == SongLibrary.bundledOrder.sorted().map { "\($0).json" })
    }
}
