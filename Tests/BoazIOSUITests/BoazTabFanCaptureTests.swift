import Foundation
import XCTest

/// Real UI on a standard iPhone simulator. The original local pages only seed the two tabs.
final class BoazTabFanCaptureTests: XCTestCase {
    func testRecipeToFieldNotesThroughTabFan() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = "http://127.0.0.1:8765"
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "\(base)/field-notes.html"]
        app.launch()
        let notes = app.webViews.staticTexts["A walk at North Pier"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 30), "The real second page did not load")
        // Leave time for WebKit's real page snapshot before switching away during setup.
        Thread.sleep(forTimeInterval: 1.0)
        app.buttons["New Tab"].firstMatch.tap()
        let address = app.textFields["Search or enter address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.typeText("\(base)/recipe.html\n")
        let recipe = app.webViews.staticTexts["Lemon & thyme focaccia"].firstMatch
        XCTAssertTrue(recipe.waitForExistence(timeout: 30), "The recipe did not load")
        let fan = app.buttons["Tabs"].firstMatch
        XCTAssertTrue(fan.waitForExistence(timeout: 10))
        XCTAssertTrue(fan.isHittable, "The native fan is not visible")
        Thread.sleep(forTimeInterval: 1.0)
        receipt("B06_START")
        Thread.sleep(forTimeInterval: 1.5)
        receipt("B06_TAP_FAN")
        fan.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The native carousel did not open")
        let second = app.buttons["North Pier Field Notes"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), "The real second tab had no carousel card")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(second.isHittable, "The second tab preview cannot be tapped")
        receipt("B06_TAP_CARD")
        second.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "The carousel did not close")
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "The selected page did not take over")
        receipt("B06_SECOND_PAGE")
        Thread.sleep(forTimeInterval: 2.0)
        receipt("B06_END")
    }

    private func receipt(_ label: String) {
        let marker = "\(label) \(Date().timeIntervalSince1970)"
        print(marker)
        let attachment = XCTAttachment(string: marker)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
