import AppKit
import GameKit
import SwiftUI

// gamekit-preview            opens the game in a window (macOS), with made-up players.
// gamekit-preview --render D writes PNGs of the main screens into folder D and exits.

@MainActor
func render(to folder: URL) throws {
    let library = try SongLibrary.bundled()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let size = CGSize(width: 1366, height: 1024)  // an iPad's landscape points

    func save<V: View>(_ view: V, as name: String) throws {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        renderer.scale = 1
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }

    // The song list scrolls, and ImageRenderer cannot draw a scroll view: see the example app.
    for world in WorldID.allCases {
        for scene in DemoScene.allCases where scene != .songs && scene != .setup {
            try save(scene.view(world: world, library: library), as: "\(world.rawValue)-\(scene.rawValue)")
        }
    }
    try save(DemoScene.setup.view(world: .starforge, library: library), as: "setup")
}

struct PreviewApp: App {
    @State private var store: PlayerStore
    let library: SongLibrary

    init() {
        let library = try! SongLibrary.bundled()
        self.library = library
        _store = State(initialValue: DemoData.store(songIDs: library.songs.map(\.id)))
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("GameKit preview") {
            GameKitRootView(store: store, library: library)
                .frame(minWidth: 1024, minHeight: 768)
        }
    }
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
    let folder = URL(fileURLWithPath: args[i + 1])
    MainActor.assumeIsolated {
        do { try render(to: folder) } catch {
            print("render failed: \(error)")
            exit(1)
        }
    }
} else {
    PreviewApp.main()
}
