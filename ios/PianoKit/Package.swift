// swift-tools-version: 6.0
import PackageDescription

// PianoKit: what the Piano app needs that is neither the game (GameKit) nor the detector
// (PitchKit): the microphone, and the adapter that turns the detector's answers into the game's
// notes. This is the only package that sees both, so GameKit never imports PitchKit. The pure
// parts are tested here on synthetic keyboard sounds; the audio-engine part only builds on iOS.
let package = Package(
    name: "PianoKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PianoKit", targets: ["PianoKit"])],
    dependencies: [
        .package(path: "../GameKit"),
        .package(path: "../PitchKit"),
    ],
    targets: [
        .target(
            name: "PianoKit",
            dependencies: [
                .product(name: "GameKit", package: "GameKit"),
                .product(name: "PitchKit", package: "PitchKit"),
            ]),
        .testTarget(
            name: "PianoKitTests",
            dependencies: [
                "PianoKit",
                .product(name: "GameKit", package: "GameKit"),
                .product(name: "PitchKit", package: "PitchKit"),
                .product(name: "PitchSynth", package: "PitchKit"),
            ]),
    ]
)
