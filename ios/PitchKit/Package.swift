// swift-tools-version: 6.0
import PackageDescription

// PitchKit: pitch detection for an acoustic keyboard heard through a microphone.
// No dependencies. Everything is a pure function over [Float] sample buffers, so the same code
// runs in the iPad test app and in the Mac `pitch-eval` tool.
// Debug builds run the signal code at -O: the tests run thousands of analyses, and unoptimised
// Swift is about fifty times slower on them. (Release builds are unchanged.)
let fast: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
    name: "PitchKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PitchKit", targets: ["PitchKit"]),
        .library(name: "PitchSynth", targets: ["PitchSynth"]),
        .executable(name: "pitch-eval", targets: ["pitch-eval"]),
    ],
    targets: [
        // The detector, the keyboard profile and the recording scripts.
        .target(name: "PitchKit", swiftSettings: fast),
        // Synthetic keyboard sounds for tests (and for trying the detector without a keyboard).
        .target(name: "PitchSynth", swiftSettings: fast),
        // Reads recordings plus their sidecars, runs the detector, prints the go/no-go metrics.
        .target(name: "PitchEval", dependencies: ["PitchKit"], swiftSettings: fast),
        .executableTarget(name: "pitch-eval", dependencies: ["PitchEval"]),
        .testTarget(name: "PitchKitTests", dependencies: ["PitchKit", "PitchSynth"]),
        .testTarget(name: "PitchEvalTests", dependencies: ["PitchEval", "PitchKit", "PitchSynth"]),
    ]
)
