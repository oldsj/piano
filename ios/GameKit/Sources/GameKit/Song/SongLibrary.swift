import Foundation

/// The songs that ship inside the app.
public struct SongLibrary: Sendable {
    public let songs: [Song]

    public init(songs: [Song]) { self.songs = songs }

    /// The order the songs are offered in: Happy Birthday first, then easiest to hardest.
    static let bundledOrder = [
        "happy-birthday", "hot-cross-buns", "mary-had-a-little-lamb", "twinkle-twinkle",
        "ode-to-joy", "jingle-bells", "space-march", "ice-palace-waltz",
    ]

    /// Reads every bundled song. Throws if one is unreadable: that is a build error, not
    /// something a player can fix.
    public static func bundled() throws -> SongLibrary {
        guard let folder = Bundle.module.url(forResource: "Songs", withExtension: nil) else {
            throw SongFormatError.unreadable
        }
        var songs: [Song] = []
        for id in bundledOrder {
            let data = try Data(contentsOf: folder.appendingPathComponent("\(id).json"))
            songs.append(try SongCodec.decode(data))
        }
        return SongLibrary(songs: songs)
    }

    /// Every song moved by whole octaves to sit on a keyboard with `range`, so the bundled songs
    /// follow the keyboard profile wherever it puts them. A song that cannot fit is left out.
    public func fitted(to range: KeyboardRange) -> SongLibrary {
        SongLibrary(songs: songs.compactMap { $0.fitted(to: range) })
    }

    /// The songs a player in `world` is offered: the shared ones and that world's own.
    public func songs(in world: WorldID) -> [Song] {
        songs.filter { $0.world == nil || $0.world == world }
    }

    public func song(id: String) -> Song? { songs.first { $0.id == id } }
}
