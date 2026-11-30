import XCTest

/// Launches Piano once per screen and attaches a screenshot of each. CI exports the attachments
/// from the .xcresult and posts them on the pull request (see .github/workflows/ios.yml): they are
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
        XCUIDevice.shared.orientation = .landscapeLeft
        for screen in Self.screens {
            let app = XCUIApplication()
            app.launchArguments = screen.arguments
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "\(screen.name): the app never came to the foreground")
            settle(seconds: screen.seconds)
            let attachment = XCTAttachment(screenshot: app.screenshot())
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
}
