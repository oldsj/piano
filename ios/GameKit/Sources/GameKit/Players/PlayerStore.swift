import Foundation
import Observation

/// Players kept in one JSON file on the device. Practice works fully offline: nothing here
/// touches a network.
@MainActor
@Observable
public final class PlayerStore {
    public private(set) var players: [Player] = []
    /// The player using the app now.
    public var currentID: UUID?

    private let fileURL: URL?

    /// - Parameter fileURL: where to keep the file; `nil` keeps everything in memory (previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        load()
    }

    /// The usual place: the app's Application Support folder.
    public static func standardFileURL() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        return base.appendingPathComponent("players.json")
    }

    public var current: Player? { players.first { $0.id == currentID } }

    @discardableResult
    public func add(name: String, color: PlayerColor, world: WorldID) -> Player {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let player = Player(
            name: trimmed.isEmpty ? Player.placeholderName(position: players.count + 1) : String(trimmed.prefix(24)),
            color: color, world: world)
        players.append(player)
        if currentID == nil { currentID = player.id }
        save()
        return player
    }

    public func update(_ id: UUID, _ change: (inout Player) -> Void) {
        guard let i = players.firstIndex(where: { $0.id == id }) else { return }
        change(&players[i])
        save()
    }

    public func remove(_ id: UUID) {
        players.removeAll { $0.id == id }
        if currentID == id { currentID = players.first?.id }
        save()
    }

    public func recordFinish(player id: UUID, songID: String, stars: Int) {
        update(id) { $0.record(songID: songID, stars: stars) }
    }

    // MARK: Storage

    private struct FileContents: Codable {
        var version = 1
        var currentID: UUID?
        var players: [Player]
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let contents = try? JSONDecoder().decode(FileContents.self, from: data) else {
            // A file this code cannot read is moved aside, not overwritten: nobody loses
            // progress to a bug.
            let aside = fileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            return
        }
        players = contents.players
        currentID = contents.players.contains { $0.id == contents.currentID } ? contents.currentID : contents.players.first?.id
    }

    private func save() {
        guard let fileURL else { return }
        let contents = FileContents(currentID: currentID, players: players)
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
