import XCTest

/// Launches PitchLab and attaches a screenshot of each screen. CI exports the attachments from the
/// .xcresult and uploads them (see .github/workflows/ios.yml): they are the evidence for an iOS change.
@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testScreens() throws {
        let app = XCUIApplication()
        app.launch()

        let live = app.buttons["Live"].firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 30), "the Live tab never appeared")
        settle(seconds: 4)  // Microphone start-up, so the screen shows its steady state.
        attach(app, named: "01-live")

        let record = app.buttons["Record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 10), "the Record tab never appeared")
        record.tap()
        settle(seconds: 2)
        attach(app, named: "02-record")
    }

    private func settle(seconds: TimeInterval) {
        let pause = expectation(description: "settle")
        pause.isInverted = true
        wait(for: [pause], timeout: seconds)
    }

    private func attach(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
