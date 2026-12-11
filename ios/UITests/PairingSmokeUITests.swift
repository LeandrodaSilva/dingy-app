import XCTest

final class PairingSmokeUITests: XCTestCase {
    @MainActor
    func testPairsWithALocalFixture() throws {
        guard let link = ProcessInfo.processInfo.environment["PAIR_LINK"] else {
            throw XCTSkip("needs a live fixture: TEST_RUNNER_PAIR_LINK=<openmausbot://pair link>")
        }
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link)))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Abrir", "Open"] where springboard.buttons[label].waitForExistence(timeout: 3) {
            springboard.buttons[label].tap()
            break
        }
        shot("after link", app)
        for label in ["Conectar", "Connect", "Parear", "Pair", "Confiar", "Trust"] where app.buttons[label].waitForExistence(timeout: 2) {
            app.buttons[label].tap()
            break
        }
        sleep(6)
        shot("after pairing", app)
        if app.buttons["Agora não"].waitForExistence(timeout: 5) { app.buttons["Agora não"].tap() }
        sleep(5)
        shot("roster", app)
        print("HIERARCHY\n\(app.debugDescription)")
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
