import XCTest

/// Diagnostic only: the accessibility audit with one way to the table's rows closed at a time, and right clicks after
/// each drag.
final class SidebarTrialUITests: BoazUITestCase {
    private func trial(_ name: String) {
        launch(arguments: ["-BoazUITestWindowSize", "720x460", "-BoazUITestTrial", name, "-BoazUITestTrace", "YES"])
        Thread.sleep(forTimeInterval: 4)
        audit(name, "description", .sufficientElementDescription)
        let value = sidebar.descendants(matching: .any)["sidebar.switchSpace"].firstMatch
        print("TRIAL \(name) asked: \(value.exists ? "\(value.value ?? "nothing")" : "not there")")
    }

    private final class Count: @unchecked Sendable { var missing = 0, other = 0 }

    private func audit(_ name: String, _ kind: String, _ type: XCUIAccessibilityAuditType) {
        let count = Count()
        let start = Date()
        do {
            try app.performAccessibilityAudit(for: type) { issue in
                print("TRIAL \(name) finding: \(BoazUITestCase.describe(issue))")
                if issue.element == nil, issue.auditType == .sufficientElementDescription { count.missing += 1 } else { count.other += 1 }
                return true
            }
        } catch { print("TRIAL \(name) \(kind) threw \(error)") }
        print("TRIAL \(name) \(kind): unnamed \(count.missing), other \(count.other), \(Date().timeIntervalSince(start)) s")
    }

    func testTrialNow() { trial("now") }
    func testTrialOld() { trial("old") }
    func testTrialOldrole() { trial("oldrole") }
    func testTrialOldkids() { trial("oldkids") }
    func testTrialOldselectors() { trial("oldselectors") }
    func testTrialOldhit() { trial("oldhit") }
    func testTrialOldcell() { trial("oldcell") }
    func testTrialOldview() { trial("oldview") }
    func testTrialRowoff() { trial("rowoff") }
    func testTrialRowgone() { trial("rowgone") }
    func testTrialNokids() { trial("nokids") }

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
        for title in ["Tab C", "Tab D", "Reading List"] { rightClick(title, "again") }
        point(row("Tab D")).click()
        print("CLICK left on Tab D opened it: \(mainWindow.webViews.staticTexts["Tab D"].waitForExistence(timeout: 5))")
        rightClick("Tab D", "once open")
    }
}
