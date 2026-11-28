import Foundation

/// A problem with a song. Each says what and where, in terms a song author can fix.
public enum SongIssue: Equatable, Sendable, CustomStringConvertible {
    case unsupportedVersion(Int)
    case emptyID
    case emptyTitle
    case badTempo(Double)
    case badTimeSignature
    case badPickup
    case noNotes
    case noteOutOfRange(index: Int, pitch: Int)
    case badLength(index: Int)
    case badStart(index: Int)
    case badFinger(index: Int)
    case overlap(hand: Hand?, first: Int, second: Int)
    case duplicatePitch(first: Int, second: Int)
    case noPhrases
    case phraseEmptyName(index: Int)
    case phraseOutsideSong(index: Int)
    case phraseOverlap(first: Int, second: Int)
    case phraseHasNoNotes(index: Int)
    case noteOutsidePhrases(index: Int)

    public var description: String {
        switch self {
        case .unsupportedVersion(let v): "version \(v) is not supported"
        case .emptyID: "the id is empty"
        case .emptyTitle: "the title is empty"
        case .badTempo(let t): "tempo \(t) is not between 20 and 300"
        case .badTimeSignature: "the time signature needs beats 1...12 and a beat unit of 2, 4 or 8"
        case .badPickup: "the pickup must be 0 or more beats, and shorter than a bar"
        case .noNotes: "the song has no notes"
        case .noteOutOfRange(let i, let p): "note \(i) (pitch \(p)) is outside the keyboard"
        case .badLength(let i): "note \(i) has no length"
        case .badStart(let i): "note \(i) starts before the song"
        case .badFinger(let i): "note \(i) has a finger outside 1...5"
        case .overlap(let hand, let a, let b): "notes \(a) and \(b) overlap in the \(hand?.rawValue ?? "unmarked") hand and are not a chord"
        case .duplicatePitch(let a, let b): "notes \(a) and \(b) are the same pitch at the same time"
        case .noPhrases: "the song has no phrase markers"
        case .phraseEmptyName(let i): "phrase \(i) has no name"
        case .phraseOutsideSong(let i): "phrase \(i) is empty or outside the song"
        case .phraseOverlap(let a, let b): "phrases \(a) and \(b) overlap"
        case .phraseHasNoNotes(let i): "phrase \(i) starts no notes"
        case .noteOutsidePhrases(let i): "note \(i) is in no phrase"
        }
    }
}

public enum SongValidator {
    /// Beats are compared with this slack, so 0.1 + 0.2 is not an overlap.
    static let tolerance = 1e-6

    /// Everything wrong with `song` for a keyboard with `range`, in a stable order. Empty means
    /// the song can be played.
    ///
    /// Two notes in one hand may sound together only as a chord (they start on the same beat).
    /// Notes with no hand marked count as one hand.
    /// `requirePhrases` is true for songs the app ships: each has phrase markers, and every note
    /// starts in one.
    public static func validate(_ song: Song, range: KeyboardRange, requirePhrases: Bool = true) -> [SongIssue] {
        var issues: [SongIssue] = []
        if song.version != Song.currentVersion { issues.append(.unsupportedVersion(song.version)) }
        if song.id.trimmingCharacters(in: .whitespaces).isEmpty { issues.append(.emptyID) }
        if song.title.trimmingCharacters(in: .whitespaces).isEmpty { issues.append(.emptyTitle) }
        if !(song.tempo >= 20 && song.tempo <= 300) { issues.append(.badTempo(song.tempo)) }
        let ts = song.timeSignature
        if !(1...12).contains(ts.beats) || ![2, 4, 8].contains(ts.beatUnit) { issues.append(.badTimeSignature) }
        if !(song.pickup >= 0 && song.pickup < Double(max(ts.beats, 1))) { issues.append(.badPickup) }
        if song.notes.isEmpty { issues.append(.noNotes) }

        for (i, n) in song.notes.enumerated() {
            if !range.contains(n.pitch) { issues.append(.noteOutOfRange(index: i, pitch: n.pitch)) }
            if !(n.length > 0) { issues.append(.badLength(index: i)) }
            if !(n.start >= 0) { issues.append(.badStart(index: i)) }
            if let f = n.finger, !(1...5).contains(f) { issues.append(.badFinger(index: i)) }
        }

        for a in song.notes.indices {
            for b in song.notes.indices where b > a {
                let x = song.notes[a], y = song.notes[b]
                guard x.hand == y.hand else { continue }
                let sameStart = abs(x.start - y.start) < tolerance
                if sameStart {
                    if x.pitch == y.pitch { issues.append(.duplicatePitch(first: a, second: b)) }
                } else if x.start < y.end - tolerance && y.start < x.end - tolerance {
                    issues.append(.overlap(hand: x.hand, first: a, second: b))
                }
            }
        }

        issues += phraseIssues(song, requirePhrases: requirePhrases)
        return issues
    }

    private static func phraseIssues(_ song: Song, requirePhrases: Bool) -> [SongIssue] {
        var issues: [SongIssue] = []
        if song.phrases.isEmpty {
            return requirePhrases ? [.noPhrases] : []
        }
        let end = song.lengthInBeats
        for (i, p) in song.phrases.enumerated() {
            if p.name.trimmingCharacters(in: .whitespaces).isEmpty { issues.append(.phraseEmptyName(index: i)) }
            if !(p.start >= 0 && p.end > p.start && p.end <= end + tolerance) {
                issues.append(.phraseOutsideSong(index: i))
            }
            let starts = song.notes.contains { $0.start >= p.start - tolerance && $0.start < p.end - tolerance }
            if !starts { issues.append(.phraseHasNoNotes(index: i)) }
        }
        for a in song.phrases.indices {
            for b in song.phrases.indices where b > a {
                let x = song.phrases[a], y = song.phrases[b]
                if x.start < y.end - tolerance && y.start < x.end - tolerance {
                    issues.append(.phraseOverlap(first: a, second: b))
                }
            }
        }
        if requirePhrases {
            for (i, n) in song.notes.enumerated() {
                let inside = song.phrases.contains { n.start >= $0.start - tolerance && n.start < $0.end - tolerance }
                if !inside { issues.append(.noteOutsidePhrases(index: i)) }
            }
        }
        return issues
    }
}
