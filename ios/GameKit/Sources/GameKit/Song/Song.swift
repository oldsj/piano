import Foundation

public enum Hand: String, Sendable, Codable, Equatable {
    case left, right
}

/// A song, as the JSON files hold it. Versioned: a file with a version this code does not know
/// is refused, never half-read.
///
/// Beats are counted in the time signature's beat unit (quarter notes in 4/4 and 3/4) from the
/// start of the song, so a pickup is just notes that start before the first full bar.
public struct Song: Sendable, Codable, Equatable, Identifiable {
    public static let currentVersion = 1

    public struct TimeSignature: Sendable, Codable, Equatable {
        public var beats: Int
        public var beatUnit: Int
        public init(beats: Int, beatUnit: Int) {
            self.beats = beats
            self.beatUnit = beatUnit
        }
    }

    public struct Note: Sendable, Codable, Equatable {
        /// MIDI note number, 60 = C4.
        public var pitch: Int
        /// Beat the note starts on (0 = the song's start).
        public var start: Double
        /// How long it lasts, in beats.
        public var length: Double
        public var hand: Hand?
        /// 1 (thumb) to 5.
        public var finger: Int?

        public init(pitch: Int, start: Double, length: Double, hand: Hand? = nil, finger: Int? = nil) {
            self.pitch = pitch
            self.start = start
            self.length = length
            self.hand = hand
            self.finger = finger
        }

        public var end: Double { start + length }
    }

    /// A stretch of the song to practise on its own: later, "repeat the hard bars".
    public struct Phrase: Sendable, Codable, Equatable {
        public var name: String
        /// First beat in the phrase.
        public var start: Double
        /// First beat after it.
        public var end: Double
        public init(name: String, start: Double, end: Double) {
            self.name = name
            self.start = start
            self.end = end
        }
    }

    public var version: Int
    public var id: String
    public var title: String
    /// The world this song belongs to; `nil` means every world has it.
    public var world: WorldID?
    /// Beats per minute.
    public var tempo: Double
    public var timeSignature: TimeSignature
    /// Beats before the first full bar (an upbeat). Bar lines fall at `pickup + n * beats`.
    public var pickup: Double
    public var notes: [Note]
    public var phrases: [Phrase]

    public init(
        version: Int = Song.currentVersion, id: String, title: String, world: WorldID? = nil,
        tempo: Double, timeSignature: TimeSignature, pickup: Double = 0, notes: [Note],
        phrases: [Phrase] = []
    ) {
        self.version = version
        self.id = id
        self.title = title
        self.world = world
        self.tempo = tempo
        self.timeSignature = timeSignature
        self.pickup = pickup
        self.notes = notes
        self.phrases = phrases
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, title, world, tempo, timeSignature, pickup, notes, phrases
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        world = try c.decodeIfPresent(WorldID.self, forKey: .world)
        tempo = try c.decode(Double.self, forKey: .tempo)
        timeSignature = try c.decode(TimeSignature.self, forKey: .timeSignature)
        pickup = try c.decodeIfPresent(Double.self, forKey: .pickup) ?? 0
        notes = try c.decode([Note].self, forKey: .notes)
        phrases = try c.decodeIfPresent([Phrase].self, forKey: .phrases) ?? []
    }

    /// This song, moved by whole octaves to sit inside `range` (the nearest octave to where it is
    /// written), or itself if it already does. Nil when the song is wider than the keyboard.
    public func fitted(to range: KeyboardRange) -> Song? {
        guard let span = pitchSpan else { return self }
        if range.contains(span.lowerBound) && range.contains(span.upperBound) { return self }
        // Octaves up (k > 0) or down (k < 0) that keep every note on the keys.
        let lowest = Int((Double(range.lowest - span.lowerBound) / 12).rounded(.up))
        let highest = Int((Double(range.highest - span.upperBound) / 12).rounded(.down))
        guard lowest <= highest else { return nil }
        let octaves = (lowest...highest).min { abs($0) < abs($1) }!
        var moved = self
        moved.notes = notes.map { var n = $0; n.pitch += 12 * octaves; return n }
        return moved
    }

    /// The beat the last note ends on.
    public var lengthInBeats: Double { notes.map(\.end).max() ?? 0 }

    /// Whole bars, counting a partly filled last bar and not the pickup.
    public var barCount: Int {
        let beats = max(0, lengthInBeats - pickup)
        return Int((beats / Double(timeSignature.beats)).rounded(.up))
    }

    public var secondsPerBeat: Double { 60 / tempo }

    /// The lowest and highest pitch, or nil with no notes.
    public var pitchSpan: ClosedRange<Int>? {
        guard let low = notes.map(\.pitch).min(), let high = notes.map(\.pitch).max() else { return nil }
        return low...high
    }
}

public enum SongFormatError: Error, Equatable {
    case unsupportedVersion(Int)
    case unreadable
}

public enum SongCodec {
    /// Reads a song file. Throws `unsupportedVersion` for a version it does not know, before it
    /// reads anything else.
    public static func decode(_ data: Data) throws -> Song {
        struct Header: Decodable { var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            throw SongFormatError.unreadable
        }
        guard header.version == Song.currentVersion else {
            throw SongFormatError.unsupportedVersion(header.version)
        }
        do {
            return try JSONDecoder().decode(Song.self, from: data)
        } catch {
            throw SongFormatError.unreadable
        }
    }

    public static func encode(_ song: Song) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(song)
    }
}
