import GameKit
import SwiftUI

@main
struct PianoApp: App {
    @State private var app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // `-scene starforge-wait-mode-hint` and the like open one fixed screen, for screenshots.
        _app = State(initialValue: AppModel(store: DebugScreens.requestedStore))
        #else
        _app = State(initialValue: AppModel())
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let screen = DebugScreens.requested(app: app) {
                    screen
                } else {
                    RootView(app: app)
                }
                #else
                RootView(app: app)
                #endif
            }
            .statusBarHidden()
            .onChange(of: scenePhase) { _, phase in
                // The microphone is not kept in the background; it comes back with the app.
                switch phase {
                case .active: Task { await app.audio.resume() }
                case .background: app.audio.suspend()
                default: break
                }
            }
            #if DEBUG
            .onAppear {
                // A debug build on a simulator that starts in the wrong orientation: `-orientation
                // portrait` or `landscape` asks for one.
                guard let want = UserDefaults.standard.string(forKey: "orientation") else { return }
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: want == "portrait" ? .portrait : .landscape))
                }
            }
            #endif
        }
    }
}

struct RootView: View {
    @Bindable var app: AppModel

    var body: some View {
        if app.introSeen {
            GameKitRootView(
                store: app.store, library: app.library, range: app.profile.gameRange,
                listening: { app.makeListening() },
                parentArea: { close in AnyView(ParentAreaView(app: app, onClose: close)) })
        } else {
            IntroView(app: app)
        }
    }
}
