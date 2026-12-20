import XCTest

/// The same test can be run against the WebKit test app and an isolated development Chromium build.
final class SuiteThemeUITests: BoazUITestCase {
    func testAppThemeDoesNotReplaceExistingSpaceTheme() {
        continueAfterFailure = false
        let run = UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("BoazSuite-\(run)").path
        let isolated = ["BOAZ_UITEST_STORE_DIR": run, "CFFIXED_USER_HOME": home, "HOME": home]
        let args = ["-BoazUITestThemeRun", run]
        launch(fixture: "standard", environment: isolated, arguments: args)
        XCTAssertTrue(waitForSpace("Work"))
        let work = element("sidebar.root")
        XCTAssertTrue(work.waitForExistence(timeout: 8))
        let before = work.descendants(matching: .any)["sidebar.switchSpace"].firstMatch
        let initialTint = before.value as? String
        XCTAssertFalse(initialTint?.isEmpty ?? true, "Space accessibility probe is missing")
        capture(work, "01 Boaz Mac System, saved Work Space")

        _ = openSettings(tab: "Theme")
        let entry = element("suiteTheme.open")
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertEqual(entry.value as? String, "System")
        entry.click()
        let dark = element("suiteTheme.choice.preset/nightshade")
        XCTAssertTrue(dark.waitForExistence(timeout: 8))
        dark.click()
        if let sheet = app.sheets.allElementsBoundByIndex.first(where: { $0.exists && !$0.frame.isEmpty }) {
            capture(sheet, "02 Boaz Mac Darcula chooser preview")
        }
        element("suiteTheme.apply").click()
        XCTAssertNotEqual(entry.value as? String, "System")
        XCTAssertEqual(before.value as? String, initialTint, "App theme replaced the saved Work Space tint")
        capture(work, "03 Boaz Mac themed chrome, original Work Space")

        app.terminate()
        launch(fixture: "standard", appearance: .dark, environment: isolated, arguments: args)
        _ = openSettings(tab: "Theme")
        let relaunchedEntry = element("suiteTheme.open")
        XCTAssertTrue(relaunchedEntry.waitForExistence(timeout: 8))
        XCTAssertEqual(relaunchedEntry.value as? String, "Darcula (IntelliJ)", "The committed preset was lost after relaunch in Dark Mode")
        relaunchedEntry.click()
        let system = element("suiteTheme.choice.system")
        XCTAssertTrue(system.waitForExistence(timeout: 8))
        system.click()
        element("suiteTheme.apply").click()
        XCTAssertEqual(relaunchedEntry.value as? String, "System")
    }

    private func capture(_ element: XCUIElement, _ name: String) {
        guard element.exists, !element.frame.isEmpty else { return }
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
