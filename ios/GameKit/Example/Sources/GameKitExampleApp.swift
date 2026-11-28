import GameKit
import SwiftUI

/// Try GameKit in the simulator. With no arguments it is the whole game, with two made-up
/// players. `-scene <world>-<scene>` (for example `starforge-wait-mode-hint`) opens one screen
/// at a fixed moment instead, for screenshots; the scenes are `DemoScene`.
@main
struct GameKitExampleApp: App {
    @State private var store: PlayerStore
    private let library: SongLibrary
    private let scene: (WorldID, DemoScene)?

    init() {
        let library = try! SongLibrary.bundled()
        self.library = library
        // Two made-up players with a few stars, kept in memory only.
        _store = State(initialValue: DemoData.store(songIDs: library.songs.map(\.id)))
        var found: (WorldID, DemoScene)?
        if let arg = UserDefaults.standard.string(forKey: "scene") {
            for world in WorldID.allCases where arg.hasPrefix(world.rawValue + "-") {
                if let s = DemoScene(rawValue: String(arg.dropFirst(world.rawValue.count + 1))) { found = (world, s) }
            }
        }
        scene = found
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let (world, scene) = scene {
                    scene.view(world: world, library: library).preferredColorScheme(.dark)
                } else {
                    GameKitRootView(store: store, library: library)
                }
            }
            .statusBarHidden()
            .onAppear {
                // The game is for a landscape iPad: ask for it on whatever device this runs on.
                for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
                    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
                }
            }
        }
    }
}
