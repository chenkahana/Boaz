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

    private func closeSheet() {
        if let close = firstExisting([app.buttons["Close"], app.buttons["Done"]], timeout: 3) { close.tap() }
        sleep(1)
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

        // The Menu button lives on the empty page, so Library, Settings and Incognito come first.
        openMenu("Library"); sleep(2); shot("02-library")
        closeSheet()
        openMenu("Settings"); sleep(2); shot("03-settings")
        closeSheet()

        // PLAN-17: private tab, then leave incognito (teardown).
        openMenu("Incognito"); sleep(1); shot("04-incognito-on-empty")
        open("http://127.0.0.1:8765/fast"); sleep(3); shot("05-private-tab-page")
        dump("controls-private-page")
        if let tabs = firstExisting([app.buttons["Tabs"]], timeout: 3) { tabs.tap(); sleep(1); shot("06-private-carousel") }
        app.terminate(); app.launch(); sleep(3); shot("07-relaunch-after-private-session")

        // PLAN-19: delayed spinner against a page that takes 4 s.
        open("http://127.0.0.1:8765/slow")
        Thread.sleep(forTimeInterval: 0.1); shot("08-slow-page-at-0.1s")
        Thread.sleep(forTimeInterval: 0.6); shot("09-slow-page-at-0.7s")
        Thread.sleep(forTimeInterval: 0.8); shot("10-slow-page-at-1.5s")
        Thread.sleep(forTimeInterval: 2.0); shot("11-slow-page-at-3.5s")
        Thread.sleep(forTimeInterval: 4.0); shot("12-slow-page-at-7.5s")
        // Teardown pass last, so a crash here cannot hide the earlier shots.
        openMenu("Incognito"); sleep(1)
        open("http://127.0.0.1:8765/fast"); sleep(3); shot("13-private-page-again")
        if let tabs = firstExisting([app.buttons["Tabs"]], timeout: 3) { tabs.tap(); sleep(1) }
        // Close the private tab from the carousel (swipe its card up), which returns to the private empty page.
        if app.buttons["Page"].exists { app.buttons["Page"].swipeUp() } else { app.swipeUp() }
        sleep(2); shot("06b-after-closing-private-tab")
        if let done = firstExisting([app.buttons["Done"]], timeout: 2) { done.tap(); sleep(1) }
        // PLAN-17 teardown: leave incognito, then open a normal page.
        // Leave Incognito lives in the Tabs button's press-and-hold menu once a page is open.
        if app.buttons["Tabs"].exists { app.buttons["Tabs"].press(forDuration: 1.2); sleep(1); shot("06c1-tabs-hold-menu"); if app.buttons["Leave Incognito"].exists { app.buttons["Leave Incognito"].tap() } }
        sleep(2); shot("06c-after-leave-incognito")
        open("http://127.0.0.1:8765/fast"); sleep(3); shot("06d-normal-page-after-leaving-incognito")
        XCTAssertTrue(app.state == .runningForeground, "the app is still running after the flows")
    }
}
