import XCTest

/// Evidence run for hat reviews: drives the iPhone app through real flows in the simulator and attaches a screenshot
/// per step. It checks that the app survives each step; the reviewers judge the pictures. Not a pass/fail UX test.
final class FlowScreenshots: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments += ["-BoazUITest", "YES"]
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The visible controls, so the next iteration of this driver can name them.
    private func dump(_ name: String) {
        let labels = (app.buttons.allElementsBoundByIndex.prefix(40).map { "button: \($0.label) | \($0.identifier)" }
            + app.otherElements.allElementsBoundByIndex.prefix(0).map { $0.label })
        let a = XCTAttachment(string: labels.joined(separator: "\n"))
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func firstExisting(_ queries: [XCUIElement], timeout: TimeInterval = 5) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            for q in queries where q.exists && q.isHittable { return q }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return nil
    }

    /// Opens the address field from the empty page or the bottom bar, types `text` and submits.
    private func open(_ text: String) {
        let opener = firstExisting([
            app.buttons["New Tab"], app.buttons["Search"], app.otherElements["Search"], app.staticTexts["Search or enter address"],
            app.staticTexts["Private search"],
        ])
        opener?.tap()
        let field = firstExisting([app.textFields.firstMatch, app.searchFields.firstMatch], timeout: 5)
        field?.tap()
        // The keyboard's first-run "slide to type" card covers the screen until dismissed.
        if app.buttons["Continue"].waitForExistence(timeout: 2) { app.buttons["Continue"].tap() }
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        // Typing goes to whatever has focus. Retry once if nothing took.
        app.typeText(text)
        Thread.sleep(forTimeInterval: 0.3)
        if app.keyboards.buttons["Go"].exists { app.keyboards.buttons["Go"].tap() }
        else if app.keyboards.buttons["go"].exists { app.keyboards.buttons["go"].tap() }
        else if app.keyboards.buttons["Return"].exists { app.keyboards.buttons["Return"].tap() }
        else { app.typeText("\n") }
    }

    private func openMenu(_ item: String) {
        if let menu = firstExisting([app.buttons["Menu"]]) {
            menu.tap()
            if let entry = firstExisting([app.buttons[item]], timeout: 3) { entry.tap() }
        }
    }

    func testFlows() throws {
        sleep(3)
        shot("01-launch-empty")

        // PLAN-19: delayed spinner. The page is served by the workflow after a 4 s delay.
        open("http://127.0.0.1:8765/slow")
        Thread.sleep(forTimeInterval: 0.1); shot("02-slow-page-at-0.1s-no-spinner-expected")
        Thread.sleep(forTimeInterval: 0.6); shot("03-slow-page-at-0.7s-spinner-allowed")
        Thread.sleep(forTimeInterval: 4.5); shot("04-slow-page-loaded")

        // A fast page: no spinner flash expected.
        open("http://127.0.0.1:8765/fast")
        Thread.sleep(forTimeInterval: 0.15); shot("05-fast-page-at-0.15s")
        Thread.sleep(forTimeInterval: 1.5); shot("06-fast-page-loaded")

        // The tab carousel: the tab fan at the bottom-left of the toolbar.
        dump("controls-on-page")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.96)).tap()
        sleep(1); shot("07-tab-carousel"); dump("controls-in-carousel")

        // PLAN-17: private tab, then leave incognito (teardown).
        openMenu("Incognito"); sleep(1); shot("08-incognito-on-empty")
        open("http://127.0.0.1:8765/fast"); sleep(2); shot("09-private-tab-page")
        openMenu("Leave Incognito"); sleep(2); shot("10-after-leaving-incognito")

        // Library and Settings.
        openMenu("Library"); sleep(2); shot("11-library")
        app.swipeDown(); sleep(1)
        openMenu("Settings"); sleep(2); shot("12-settings")
        XCTAssertTrue(app.state == .runningForeground, "the app is still running after the flows")
    }
}
