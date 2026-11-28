import Foundation

/// Made-up players and progress for the preview app, SwiftUI previews and screenshots. Nothing
/// here is a real person.
@MainActor
public enum DemoData {
    /// A store with no file behind it, holding two generic players with some stars.
    public static func store(songIDs: [String]) -> PlayerStore {
        let store = PlayerStore(fileURL: nil)
        let one = store.add(name: "Player 1", color: .teal, world: .starforge)
        let two = store.add(name: "Player 2", color: .violet, world: .frostspire)
        for (i, id) in songIDs.prefix(3).enumerated() {
            store.recordFinish(player: one.id, songID: id, stars: 3 - i % 2)
            store.recordFinish(player: two.id, songID: id, stars: 2 + i % 2)
        }
        store.currentID = one.id
        return store
    }
}
