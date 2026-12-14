import AppKit
import XCTest

/// Space scope, URL dedup and active-tab exclusion for the new-tab resume reasons (CK-249), on the standard
/// fixture and loopback pages only. Complements NewTabResumeUITests, which covers same-space order, typing
/// and Return; every assertion here follows NewTabResumePolicy's eligibility rules (same Space, same
/// profile, not the active tab, resident page, http(s), deduped by URL before its fragment).
final class NewTabResumeScopeUITests: BoazUITestCase {
    @MainActor
    func testReasonsStayWithinTheirSpace() throws {
        let gamma = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Gamma</title><h1>Resume Fixture Gamma</h1>")
        defer { gamma.stop() }
        let beta = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Beta</title><h1>Resume Fixture Beta</h1>")
        defer { beta.stop() }
        launch(arguments: ["-SUEnableAutomaticChecks", "NO"])
        XCTAssertTrue(waitForSpace("Work"))
        openPage(gamma.port, heading: "Resume Fixture Gamma")
        openPage(beta.port, heading: "Resume Fixture Beta")

        // Personal has no copy of either tab: the blank new-tab command must not offer them there.
        sidebar.buttons["Personal"].firstMatch.click()
        XCTAssertTrue(waitForSpace("Personal", timeout: 5), "Didn't switch to Personal")
        openCommandBar()
        let command = element("screen.commandBar")
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertFalse(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resume Fixture Gamma")).firstMatch.exists,
                       "A Work tab must not be offered as a resume reason in Personal")
        XCTAssertFalse(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resume Fixture Beta")).firstMatch.exists,
                       "A Work tab must not be offered as a resume reason in Personal")
        attach(command, name: "resume-reasons-other-space")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))

        // Back in the tabs' own space the command offers the non-active one again (Beta stays active, so it
        // is excluded; Gamma is the one that must come back).
        sidebar.buttons["Work"].firstMatch.click()
        XCTAssertTrue(waitForSpace("Work", timeout: 5), "Didn't switch back to Work")
        openCommandBar()
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        let reason = command.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Resume Fixture Gamma", "Open in this Space")).firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 5), "The resident tab lost its resume reason in its own Space")
        attach(command, name: "resume-reasons-own-space")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))
    }

    @MainActor
    func testSameURLDifferentFragmentOffersOneReasonAndSkipsTheActiveTab() throws {
        let delta = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Delta</title><h1>Resume Fixture Delta</h1>")
        defer { delta.stop() }
        let epsilon = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Epsilon</title><h1>Resume Fixture Epsilon</h1>")
        defer { epsilon.stop() }
        launch(arguments: ["-SUEnableAutomaticChecks", "NO"])
        XCTAssertTrue(waitForSpace("Work"))
        openPage(delta.port, heading: "Resume Fixture Delta")
        openPage(delta.port, fragment: "two", heading: "Resume Fixture Delta")
        openPage(epsilon.port, heading: "Resume Fixture Epsilon")

        // The fragment variant is its own tab; only the resume reason dedups by URL before the fragment.
        XCTAssertEqual(sidebar.buttons.matching(NSPredicate(format: "label == %@", "Resume Fixture Delta")).count, 2,
                       "The fragment variant must open as its own tab")

        openCommandBar()
        let command = element("screen.commandBar")
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        let reason = command.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Resume Fixture Delta", "Open in this Space")).firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        // The two Delta tabs collapse into a single reason, and no other fixture tab is eligible (the
        // standard fixture's own tabs are all data: URLs), so exactly one reason exists.
        XCTAssertEqual(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open in this Space")).count, 1,
                       "Expected one deduplicated reason, not one per tab")
        // The tab already in front is never offered back.
        XCTAssertFalse(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resume Fixture Epsilon")).firstMatch.exists,
                       "The active tab must not be offered as a resume reason")
        attach(command, name: "resume-reasons-dedup")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))
    }

    @MainActor
    private func openPage(_ port: UInt16, fragment: String? = nil, heading: String) {
        openCommandBar()
        XCTAssertTrue(element("screen.commandBar").waitForExistence(timeout: 5))
        var url = "http://127.0.0.1:\(port)/"
        if let fragment { url += "#\(fragment)" }
        app.typeText("\(url)\r")
        XCTAssertTrue(mainWindow.webViews.firstMatch.staticTexts[heading].waitForExistence(timeout: 15),
                      "Loopback page didn't load")
    }

    /// The command bar's own screenshot, kept in the result bundle as visual proof of the offered reasons.
    @MainActor
    private func attach(_ element: XCUIElement, name: String) {
        let screenshot = XCTAttachment(screenshot: element.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
