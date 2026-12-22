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
        choose(dark)
        if let sheet = app.sheets.allElementsBoundByIndex.first(where: { $0.exists && !$0.frame.isEmpty }) {
            capture(sheet, "02 Boaz Mac Darcula chooser preview")
        }
        element("suiteTheme.apply").click()
        XCTAssertTrue(wait(for: entry, toHaveValue: "Darcula (IntelliJ)"), "Apply didn't change the theme")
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
        choose(system)
        element("suiteTheme.apply").click()
        XCTAssertTrue(wait(for: relaunchedEntry, toHaveValue: "System"), "Apply didn't return to System")
    }

    /// Scrolls the chooser until the row is inside the sheet, clicks it and checks that it became the selection.
    private func choose(_ row: XCUIElement) {
        let sheet = app.sheets.firstMatch
        let apply = element("suiteTheme.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        for _ in 0..<12 {
            let top = sheet.frame.minY + 60, bottom = apply.frame.minY - 16
            if row.frame.minY >= top, row.frame.maxY <= bottom { break }
            sheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: row.frame.maxY > bottom ? -80 : 80)
        }
        row.click()
        XCTAssertTrue(wait(NSPredicate(format: "isEnabled == true"), on: apply), "\(row.identifier) wasn't selected")
    }

    private func wait(for element: XCUIElement, toHaveValue value: String) -> Bool {
        wait(NSPredicate(format: "value == %@", value), on: element)
    }

    private func wait(_ predicate: NSPredicate, on element: XCUIElement) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5) == .completed
    }

    private func capture(_ element: XCUIElement, _ name: String) {
        guard element.exists, !element.frame.isEmpty else { return }
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
