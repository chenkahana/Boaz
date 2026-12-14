import XCTest

/// CK-246: the command bar's Ask, driven through the UI suite's canned fixture (`BOAZ_UITEST_ASK`), so the glyph slot
/// and the result paths run without a model. Each test checks that the field keeps its frame from asking to the
/// result, and attaches a screenshot of the bar.
final class AskCapsuleUITests: BoazUITestCase {
    /// Opens the command bar, enters Ask, and types the question. Returns the bar element.
    private func startAsk(_ question: String, outcome: String, appearance: Appearance = .light) -> XCUIElement {
        launch(fixture: "standard", appearance: appearance, environment: ["BOAZ_UITEST_ASK": outcome])
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        openCommandBar()
        let bar = element("screen.commandBar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "The command bar never opened")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText(question)
        return bar
    }

    private func assertFieldHeld(_ before: CGRect, _ after: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(before.minX, after.minX, accuracy: 0.5, "The field moved horizontally", file: file, line: line)
        XCTAssertEqual(before.minY, after.minY, accuracy: 0.5, "The field moved vertically", file: file, line: line)
        XCTAssertEqual(before.width, after.width, accuracy: 0.5, "The field changed width", file: file, line: line)
        XCTAssertEqual(before.height, after.height, accuracy: 0.5, "The field changed height", file: file, line: line)
    }

    private func attach(_ element: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testNothingMatchedReachesTheFixtureAndKeepsTheFieldFixed() {
        let bar = startAsk("which tab is a recipe", outcome: "nothing")
        let field = element("control.commandBar.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The Ask field never appeared")
        let before = field.frame
        app.typeText("\n")
        let note = app.staticTexts["Nothing matched in your tabs or pages."]
        XCTAssertTrue(note.waitForExistence(timeout: 10), "The canned outcome never reached the bar")
        assertFieldHeld(before, field.frame)
        attach(bar, "command-bar-nothing-light")
    }

    func testNothingMatchedInDark() {
        let bar = startAsk("which tab is a recipe", outcome: "nothing", appearance: .dark)
        app.typeText("\n")
        XCTAssertTrue(app.staticTexts["Nothing matched in your tabs or pages."].waitForExistence(timeout: 10),
                      "The canned outcome never reached the bar")
        attach(bar, "command-bar-nothing-dark")
    }

    func testFailureShowsTheErrorNote() {
        _ = startAsk("which tab is a recipe", outcome: "failed")
        app.typeText("\n")
        XCTAssertTrue(app.staticTexts["Canned failure for the UI suite."].waitForExistence(timeout: 10),
                      "The failure never reached the bar")
    }

    func testSlowAnswerShowsTheRunningLine() {
        _ = startAsk("which tab is a recipe", outcome: "slow")
        app.typeText("\n")
        XCTAssertTrue(app.staticTexts["Looking through your tabs and pages…"].waitForExistence(timeout: 1),
                      "The running line never appeared while the answer was pending")
    }

    /// The static fallback while an answer is pending: the ellipsis and the status text, both in one observation.
    private func assertStaticFallbackWhileWorking(_ environment: [String: String]) {
        // A longer pending window than the default 1.5 s, so both indicators are observed while the answer is still running.
        launch(fixture: "standard", environment: environment.merging(["BOAZ_UITEST_ASK": "slow",
                                                                    "BOAZ_UITEST_ASK_DELAY": "8000"]) { $1 })
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        openCommandBar()
        XCTAssertTrue(element("screen.commandBar").waitForExistence(timeout: 5), "The command bar never opened")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText("which tab is a recipe")
        app.typeText("\n")
        // The ellipsis is queried through the window's descendants: an SF Symbol image is not always an `Image` element.
        let ellipsis = element("askStatus.ellipsis").waitForExistence(timeout: 3)
        // One observation of both while still pending: the fixture holds the answer for 8 s.
        let status = app.staticTexts["Looking through your tabs and pages…"].waitForExistence(timeout: 3)
        if !ellipsis || !status {
            // Diagnostic only: the assertions below are unchanged. The tree goes to the test output, which the CI log keeps.
            print("CK246-DEBUG ellipsis=\(ellipsis) status=\(status)\n\(String(app.debugDescription.prefix(40_000)))")
        }
        XCTAssertTrue(ellipsis, "The static fallback did not show the ellipsis")
        XCTAssertTrue(status, "The status text must stay with the static fallback")
    }

    func testReduceMotionShowsTheStaticEllipsisWhileWorking() {
        assertStaticFallbackWhileWorking(["BOAZ_UITEST_REDUCE_MOTION": "1"])
    }

    func testLowPowerShowsTheStaticEllipsisWhileWorking() {
        assertStaticFallbackWhileWorking(["BOAZ_UITEST_LOW_POWER": "1"])
    }

    /// Switches Spaces from the Spaces menu, as the acceptance suite does.
    private func switchSpace(to name: String) {
        app.menuBars.menuBarItems["Spaces"].click()
        let item = app.menuBars.menuItems.matching(NSPredicate(format: "title == %@ OR title ENDSWITH %@",
                                                               name, " " + name)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "No \(name) in the Spaces menu")
        item.click()
        XCTAssertTrue(waitForSpace(name), "The window never showed \(name)")
    }

    /// CK-246 stopped notice, scoped (MacModel.Toast.Scope): a question still running in Work is stopped by a switch
    /// to Personal. The notice shows there, in that window, with the bar out of Ask. It is gone from Work, does not
    /// come back on return to Personal, and does not show in a second window or when focus moves to it. The toast
    /// timeout is raised to 30 s (`-BoazUITestToastSeconds`) only so these checks are deterministic; normal timing is
    /// unchanged.
    func testStoppedNoticeStaysInItsWindowAndSpace() {
        // The answer must still be pending when the switch lands, and on CI the Spaces menu alone can take 7 s to open.
        // The switch stops the question, so the long hold never delays the test.
        launch(fixture: "standard",
               environment: ["BOAZ_UITEST_ASK": "slow", "BOAZ_UITEST_ASK_DELAY": "60000"],
               arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        openCommandBar()
        let bar = element("screen.commandBar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "The command bar never opened")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText("which tab is a recipe")
        app.typeText("\n")
        let running = app.staticTexts["Looking through your tabs and pages…"]
        XCTAssertTrue(running.waitForExistence(timeout: 5), "The question never started")

        // Stopped by the switch: the notice is in Personal's window, and the bar has left Ask.
        switchSpace(to: "Personal")
        let toast = element("screen.toast")
        let notice = toast.staticTexts["Stopped when you switched spaces."]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "No stopped notice in Personal")
        XCTAssertFalse(app.staticTexts["Looking through your tabs and pages…"].exists, "The question is still running")
        let field = element("control.commandBar.field")
        if field.exists {
            XCTAssertFalse((field.value as? String ?? "").contains("recipe"), "The earlier question is still in the bar")
        }
        attach(mainWindow, "stopped-notice-personal")

        // Away: the notice ends with its Space, so it is not visible in Work.
        switchSpace(to: "Work")
        XCTAssertFalse(notice.waitForExistence(timeout: 3), "The notice showed in Work")

        // Back: the notice does not replay.
        switchSpace(to: "Personal")
        XCTAssertFalse(notice.waitForExistence(timeout: 3), "The notice came back on return to Personal")

        // A second regular window: it never shows the notice, and focusing it does not bring the notice back.
        menu("File", "New Window")
        XCTAssertTrue(app.windows.element(boundBy: 1).waitForExistence(timeout: 10), "No second window opened")
        XCTAssertFalse(notice.waitForExistence(timeout: 3), "The notice showed in a second window")
        app.windows.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005)).click()
        XCTAssertFalse(notice.waitForExistence(timeout: 3), "The notice came back when focus returned to the first window")
    }
}
