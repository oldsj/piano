// swift-tools-version: 6.0
import PackageDescription

// GameKit: the parts of the piano game that do not depend on listening. Notes in, songs, the
// wait-mode engine, the keyboard and the falling-note lane, players and the two worlds.
// No dependencies, no network. The platform floors are the lowest the code needs (Observation,
// Canvas); the app itself targets iPadOS 26.
let package = Package(
    name: "GameKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GameKit", targets: ["GameKit"]),
        // A small macOS app that shows the screens, and renders PNGs of them (see its README).
        .executable(name: "gamekit-preview", targets: ["GameKitPreview"]),
    ],
    targets: [
        .target(
            name: "GameKit",
            resources: [.copy("Resources/Songs")]
        ),
        .executableTarget(name: "GameKitPreview", dependencies: ["GameKit"]),
        .testTarget(name: "GameKitTests", dependencies: ["GameKit"]),
    ]
)
