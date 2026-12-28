import XCTest

/// Diagnostic only: the accessibility audit with one way to the table's rows closed at a time, and right clicks after
/// each drag.
final class SidebarTrialUITests: BoazUITestCase {
    private func trial(_ name: String) {
        launch(arguments: ["-BoazUITestWindowSize", "720x460", "-BoazUITestTrial", name])
        XCTAssertTrue(row("Today Tab").waitForExistence(timeout: 10))
        point(row("Today Tab")).click()
        XCTAssertTrue(mainWindow.webViews.firstMatch.waitForExistence(timeout: 10))
        let every: XCUIAccessibilityAuditType = [.elementDetection, .hitRegion, .sufficientElementDescription, .action, .parentChild]
        audit(name, "description", .sufficientElementDescription)
        audit(name, "all", every)
    }

    private final class Count: @unchecked Sendable { var missing = 0, other = 0 }

    private func audit(_ name: String, _ kind: String, _ type: XCUIAccessibilityAuditType) {
        let count = Count()
        let start = Date()
        do {
            try app.performAccessibilityAudit(for: type) { issue in
                if issue.element == nil, issue.auditType == .sufficientElementDescription { count.missing += 1 } else { count.other += 1 }
                return true
            }
        } catch { print("TRIAL \(name) \(kind) threw \(error)") }
        print("TRIAL \(name) \(kind): unnamed \(count.missing), other \(count.other), \(Date().timeIntervalSince(start)) s")
    }

    func testTrialNow() { trial("now") }
    func testTrialOld() { trial("old") }
    func testTrialNoKids() { trial("nokids") }
    func testTrialRowsNil() { trial("rowsnil") }
    func testTrialCellHit() { trial("cellhit") }
    func testTrialRowLabel() { trial("rowlabel") }
    func testTrialCellLabel() { trial("celllabel") }

    private func row(_ title: String) -> XCUIElement { sidebar.buttons[title].firstMatch }
    private func point(_ element: XCUIElement, down: CGFloat = 0.5) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: down))
    }

    private func rightClick(_ title: String, _ when: String) {
        point(row(title)).rightClick()
        let item = title == "Reading List" ? "Rename…" : "New Tab Below"
        let opened = app.menuItems[item].firstMatch.waitForExistence(timeout: 3)
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.5)
        let probe = sidebar.descendants(matching: .any)["sidebar.switchSpace"].firstMatch.value ?? "nothing"
        print("CLICK \(when), \(title) \(row(title).frame): menu \(opened); \(probe)")
    }

    private func drag(_ title: String, to target: XCUICoordinate) {
        point(row(title)).click(forDuration: 0.3, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.5)
    }

    func testRightClicksAfterEachDrag() {
        launch(fixture: "tab-drag", arguments: ["-BoazUITestClicks", "YES"])
        XCTAssertTrue(row("Tab D").waitForExistence(timeout: 10))
        rightClick("Tab D", "at first")
        drag("Tab A", to: point(row("Reading List"), down: 0.7))
        rightClick("Tab D", "after A into the folder")
        rightClick("Tab C", "after A into the folder")
        drag("Tab B", to: point(row("Playground"), down: 0.2))
        rightClick("Tab D", "after B to Pinned")
        drag("Docs", to: point(row("Tab C"), down: 0.2))
        for title in ["Tab D", "Tab C", "Docs", "Playground", "Tab D"] { rightClick(title, "after Docs to Today") }
        point(row("Tab D")).click()
        print("CLICK left on Tab D opened it: \(mainWindow.webViews.staticTexts["Tab D"].waitForExistence(timeout: 5))")
        rightClick("Tab D", "once open")
    }
}
