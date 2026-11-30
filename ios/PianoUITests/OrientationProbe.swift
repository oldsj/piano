import XCTest

/// TEMPORARY: which orientation setting and screenshot API give an upright landscape image.
@MainActor
final class OrientationProbe: XCTestCase {
    func testProbe() throws {
        let cases: [(String, UIDeviceOrientation?)] = [
            ("90-probe-a-default", nil),
            ("91-probe-b-landscapeLeft", .landscapeLeft),
            ("92-probe-c-landscapeRight", .landscapeRight),
        ]
        for (name, orientation) in cases {
            if let orientation { XCUIDevice.shared.orientation = orientation }
            let app = XCUIApplication()
            app.launchArguments = ["-screen", "intro"]
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 30)
            let pause = expectation(description: "settle")
            pause.isInverted = true
            wait(for: [pause], timeout: 3)
            for (suffix, shot) in [("app", app.screenshot()), ("screen", XCUIScreen.main.screenshot())] {
                let attachment = XCTAttachment(screenshot: shot)
                attachment.name = "\(name)-\(suffix)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            app.terminate()
        }
    }
}
