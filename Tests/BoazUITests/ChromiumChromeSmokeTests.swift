import XCTest

final class ChromiumChromeSmokeTests: XCTestCase {
    func testRealAddressFieldsAndLoopbackNavigation() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let candidate = try XCTUnwrap(environment["BOAZ_ACCEPTANCE_APP"])
        let root = try XCTUnwrap(environment["BOAZ_ACCEPTANCE_URLS"])
        XCTAssertTrue(candidate.hasSuffix("/assembly/Chromium.app"), "Never drive an installed browser")
        XCTAssertEqual(root, "http://127.0.0.1:8921")
        let running = XCUIApplication(url: URL(fileURLWithPath: candidate))
        running.launchArguments = ["--use-mock-keychain", "-BoazUITest", "YES", "-ApplePersistenceIgnoreState", "YES",
                                   "--user-data-dir=\(NSHomeDirectory())/Library/Application Support/Boaz Chromium Development"]
        running.launchEnvironment = ["BOAZ_UITEST_STORE_DIR": UUID().uuidString]
        running.launch()
        defer { running.terminate() }
        let main = running.windows.firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 45), "Packaged Chromium did not produce a browser window")
        capture(running, "01-main-window-before-command")

        main.typeKey("t", modifierFlags: .command)
        let command = running.descendants(matching: .any).matching(identifier: "screen.commandBar").firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 12), "Command-T did not open the real Boaz command bar")
        let address = command.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 8), "Native address field unavailable")
        running.typeText(root + "/main.html")
        XCTAssertTrue((address.value as? String)?.contains("/main.html") == true, "Keyboard did not reach the field")
        capture(running, "02-command-address-focused")
        running.typeText("\n")
        XCTAssertTrue(waitUntil(15) { !command.exists }, "Return did not dismiss the command bar after navigation")

        let count = running.windows.count
        running.typeKey("n", modifierFlags: [.command, .option])
        XCTAssertTrue(waitUntil(15) { running.windows.count > count }, "Quick Window shortcut did not open a window")
        let quick = running.windows.containing(.button, identifier: "Open in Boaz").firstMatch
        XCTAssertTrue(quick.waitForExistence(timeout: 12), "Quick Window toolbar not found")
        let quickAddress = quick.textFields.firstMatch
        XCTAssertTrue(quickAddress.waitForExistence(timeout: 8), "Quick Window address field not found")
        quick.typeKey("l", modifierFlags: .command)
        running.typeText(root + "/quick.html")
        XCTAssertTrue((quickAddress.value as? String)?.contains("/quick.html") == true, "Keyboard did not reach Quick Window")
        capture(running, "03-quick-window-address-focused")
        running.typeText("\n")
        let promote = quick.buttons["Open in Boaz"]
        XCTAssertTrue(waitUntil(20) { promote.isEnabled }, "Quick Window never committed its loopback page")
        capture(running, "04-quick-window-page")
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
