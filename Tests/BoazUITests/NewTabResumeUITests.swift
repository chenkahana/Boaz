import AppKit
import XCTest

/// Real keyboard and tab switching using disposable data and two pages on this Mac's loopback only.
final class NewTabResumeUITests: BoazUITestCase {
    @MainActor
    func testResidentTabKeepsItsPlaceAndReturnSwitchesWithoutAddingATab() throws {
        let first = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Alpha</title><h1>Resume Fixture Alpha</h1>")
        defer { first.stop() }
        let second = try LoopbackPage(html: "<!doctype html><title>Resume Fixture Beta</title><h1>Resume Fixture Beta</h1>")
        defer { second.stop() }
        launch(arguments: ["-SUEnableAutomaticChecks", "NO"])
        XCTAssertTrue(waitForSpace("Work"))
        openPage(first.port, heading: "Resume Fixture Alpha")
        openPage(second.port, heading: "Resume Fixture Beta")

        openCommandBar()
        let command = element("screen.commandBar")
        let reason = command.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Resume Fixture Alpha", "Open in this Space")).firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        let before = command.buttons.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(sidebar.buttons.matching(NSPredicate(format: "label == %@", "Resume Fixture Alpha")).count, 1)
        XCTAssertTrue(before.first?.contains("Resume Fixture Alpha") == true, "Existing leading row must still lead")

        // The first typed key arrives in the field, makes search take priority and removes resume reasons.
        app.typeText("Alpha")
        let typedTab = command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resume Fixture Alpha")).firstMatch
        XCTAssertTrue(typedTab.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForDisappearance(reason))
        XCTAssertTrue(command.buttons.firstMatch.label.hasPrefix("Search"), "Typed search must lead")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))

        openCommandBar()
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))
        XCTAssertTrue(mainWindow.webViews.firstMatch.staticTexts["Resume Fixture Alpha"].waitForExistence(timeout: 10))
        let matching = sidebar.buttons.matching(NSPredicate(format: "label == %@", "Resume Fixture Alpha"))
        XCTAssertEqual(matching.count, 1, "Return must not create another tab")
    }

    @MainActor
    func testFreshAndIncognitoCommandDoNotOfferResumeReasons() {
        launch(arguments: ["-SUEnableAutomaticChecks", "NO"])
        XCTAssertTrue(waitForSpace("Work"))
        openCommandBar()
        let command = element("screen.commandBar")
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertFalse(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open in this Space")).firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(command))

        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(element("screen.incognito").waitForExistence(timeout: 5))
        openCommandBar()
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertFalse(command.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open in this Space")).firstMatch.exists)
    }

    @MainActor
    private func openPage(_ port: UInt16, heading: String) {
        openCommandBar()
        XCTAssertTrue(element("screen.commandBar").waitForExistence(timeout: 5))
        app.typeText("http://127.0.0.1:\(port)/\r")
        XCTAssertTrue(mainWindow.webViews.firstMatch.staticTexts[heading].waitForExistence(timeout: 15), "Loopback page didn't load")
    }
}
