import Foundation

/// The two worlds. Original settings, in the spirit of a sci-fi armour and ring-world adventure
/// and of an ice castle in the mountains; nothing is borrowed from anywhere.
public enum WorldID: String, Sendable, Codable, CaseIterable, Identifiable {
    case starforge
    case frostspire
    public var id: String { rawValue }
}

/// A player's colour, from a fixed set so it looks right on both worlds. Chosen at runtime.
public enum PlayerColor: String, Sendable, Codable, CaseIterable {
    case coral, amber, lime, teal, sky, violet, rose, silver
}

/// What a player has done with one song.
public struct SongProgress: Sendable, Codable, Equatable {
    public var bestStars: Int
    public var plays: Int
    public init(bestStars: Int = 0, plays: Int = 0) {
        self.bestStars = bestStars
        self.plays = plays
    }
}

/// One person using the app. Name and colour are typed in on the device; nothing is in the code.
public struct Player: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: PlayerColor
    public var world: WorldID
    /// By song id.
    public var progress: [String: SongProgress]

    public init(
        id: UUID = UUID(), name: String, color: PlayerColor, world: WorldID,
        progress: [String: SongProgress] = [:]
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.world = world
        self.progress = progress
    }

    /// "Player 1", "Player 2": what a new profile is called until its owner types a name.
    public static func placeholderName(position: Int) -> String { "Player \(position)" }

    public func stars(for songID: String) -> Int { progress[songID]?.bestStars ?? 0 }

    /// Notes a finished play-through. Stars only go up.
    public mutating func record(songID: String, stars: Int) {
        var p = progress[songID] ?? SongProgress()
        p.plays += 1
        p.bestStars = max(p.bestStars, min(max(stars, 0), 3))
        progress[songID] = p
    }

    /// A song opens as soon as the one before it in `order` has been passed (one star), and the
    /// first is always open. Passing a song never takes more than finishing it.
    public func isUnlocked(songID: String, in order: [String]) -> Bool {
        guard let i = order.firstIndex(of: songID) else { return false }
        return i == 0 || stars(for: order[i - 1]) >= 1 || stars(for: songID) >= 1
    }
}
