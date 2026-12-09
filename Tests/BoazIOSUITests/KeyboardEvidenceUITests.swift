import Foundation
import XCTest

/// The keyboard the tab bar's search field summons: which keys sit on its bottom row (emoji switcher, dictation
/// mic). Evidence for trimming that row — screenshots plus the keyboard's button labels, so the result doesn't
/// depend on reading pixels.
final class KeyboardEvidenceUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func attachText(_ name: String, _ text: String) {
        let note = XCTAttachment(string: text)
        note.name = name
        note.lifetime = .keepAlways
        add(note)
    }

    func testSearchFieldKeyboardBottomRow() throws {
        // The empty browser's bar: the capsule labelled like the field's placeholder.
        let search = app.buttons["Search or enter address"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30), "The tab bar's search button never appeared")
        search.tap()

        let field = app.textFields["Search or enter address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The search field never appeared")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 15), "The keyboard never appeared")
        // The keyboard animates up; let it settle before the screenshot.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attach("1 search keyboard")

        let labels = keyboard.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        attachText("keyboard-buttons", labels)

        // Type and delete: some keyboards swap a key once text is present, so capture that state too.
        field.typeText("boaz")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach("2 after typing")

        let labelsAfter = keyboard.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        attachText("keyboard-buttons-after-typing", labelsAfter)
    }
}
