import UniformTypeIdentifiers
import XCTest

/// Launches Piano once per screen and attaches a screenshot of each. CI exports the attachments
/// from the .xcresult and posts them on the pull request (see .github/workflows/ios-screenshots.yml): they are
/// the evidence for an iOS change.
///
/// Each screen is opened by the debug build's launch arguments (ios/Piano/DebugScreens.swift),
/// not by tapping through, so it looks the same on every run. Add a screen here when the app gets one.
@MainActor
final class ScreenshotTests: XCTestCase {
    /// The attachment name, the launch arguments, and how long the screen needs to settle.
    private static let screens: [(name: String, arguments: [String], seconds: TimeInterval)] = [
        ("01-first-launch", ["-screen", "intro"], 2),
        ("02-songs-starforge", ["-scene", "starforge-songs"], 2),
        ("03-songs-frostspire", ["-scene", "frostspire-songs"], 2),
        ("04-play-starforge", ["-scene", "starforge-wait-mode"], 2),
        ("05-hint-frostspire", ["-scene", "frostspire-wait-mode-hint"], 2),
        ("06-finished-starforge", ["-scene", "starforge-finished"], 2),
        ("07-new-player", ["-scene", "starforge-setup"], 2),
        ("08-grown-up-gate", ["-screen", "gate"], 2),
        ("09-parent-area", ["-screen", "parent"], 2),
        ("10-listening-check", ["-screen", "listening"], 4),  // The simulator has no microphone: its message is expected.
        ("11-players", ["-screen", "players"], 2),
        ("12-recordings", ["-screen", "recordings"], 2),
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    func testScreens() throws {
        // The app is landscape. The simulator's screen is still a portrait frame, so the capture
        // comes back with the picture turned a quarter clockwise: `uprightPNG` turns it back.
        XCUIDevice.shared.orientation = .landscapeLeft
        for screen in Self.screens {
            let app = XCUIApplication()
            app.launchArguments = screen.arguments
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "\(screen.name): the app never came to the foreground")
            settle(seconds: screen.seconds)
            let png = try XCTUnwrap(uprightPNG(XCUIScreen.main.screenshot().image), "\(screen.name): no image")
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
            attachment.name = screen.name
            attachment.lifetime = .keepAlways
            add(attachment)
            app.terminate()
        }
    }

    private func settle(seconds: TimeInterval) {
        let pause = expectation(description: "settle")
        pause.isInverted = true
        wait(for: [pause], timeout: seconds)
    }

    /// The picture turned a quarter counter-clockwise, as a PNG at half the pixels: a PR comment
    /// shows it about 640 wide, and the branch that holds the images should stay small.
    private func uprightPNG(_ image: UIImage) -> Data? {
        guard let source = image.cgImage else { return nil }
        let width = source.width, height = source.height
        guard let context = CGContext(
            data: nil, width: height / 2, height: width / 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: 0.5, y: 0.5)
        context.translateBy(x: CGFloat(height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().flatMap { UIImage(cgImage: $0).pngData() }
    }
}
