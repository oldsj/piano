#if DEBUG
import GameKit
import SwiftUI

/// Debug builds only: launch arguments that open one screen at a fixed moment, for screenshots.
///   `-scene <world>-<scene>`  a game screen (`DemoScene`), e.g. `frostspire-wait-mode-hint`
///   `-screen intro|gate|parent|listening|players|recordings`  an app screen
enum DebugScreens {
    private static var defaults: UserDefaults { .standard }

    /// With a `-screen` or `-scene`, players come from made-up data, not from the device.
    @MainActor static var requestedStore: PlayerStore? {
        guard defaults.string(forKey: "screen") != nil || defaults.string(forKey: "scene") != nil else { return nil }
        let library = try! SongLibrary.bundled()
        return DemoData.store(songIDs: library.songs.map(\.id))
    }

    @MainActor static func requested(app: AppModel) -> AnyView? {
        if let arg = defaults.string(forKey: "scene") {
            for world in WorldID.allCases where arg.hasPrefix(world.rawValue + "-") {
                if let scene = DemoScene(rawValue: String(arg.dropFirst(world.rawValue.count + 1))) {
                    return AnyView(scene.view(world: world, library: app.library).preferredColorScheme(.dark))
                }
            }
        }
        guard let screen = defaults.string(forKey: "screen") else { return nil }
        switch screen {
        case "intro": return AnyView(IntroView(app: app))
        case "gate": return AnyView(GateView(onPass: {}, onCancel: {}))
        case "parent": return AnyView(ParentAreaView(app: app, onClose: {}, startUnlocked: true))
        case "listening": return AnyView(NavigationStack { ListeningCheckView(model: app.listen, app: app) }.task { await app.listen.start() })
        case "players": return AnyView(NavigationStack { PlayersAdminView(store: app.store) })
        case "recordings": return AnyView(NavigationStack { RecordingsView(model: app.listen) }.navigationDestination(for: ParentRoute.self) { _ in EmptyView() })
        default: return nil
        }
    }
}
#endif
