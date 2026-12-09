import Foundation
import XCTest

/// The keyboard the tab bar's search field summons: which keys sit on its bottom row (emoji switcher, dictation
/// mic). Evidence for trimming that row — screenshots plus the keyboard's key and button labels, so the result
/// doesn't depend on reading pixels. Each case launches with a different `-BoazUITestKeyboardType` (the field's
/// `fieldKeyboardType` hook in Chrome.swift) so one run compares the candidates side by side.
final class KeyboardEvidenceUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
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

    func testWebSearchKeyboardBottomRow() throws { try capture(override: nil, name: "webSearch") }
    func testURLKeyboardBottomRow() throws { try capture(override: "url", name: "URL") }
    func testDefaultKeyboardBottomRow() throws { try capture(override: "default", name: "default") }
    func testEmailKeyboardBottomRow() throws { try capture(override: "email", name: "emailAddress") }
    func testAsciiKeyboardBottomRow() throws { try capture(override: "ascii", name: "asciiCapable") }

    private func capture(override type: String?, name: String) throws {
        var args = ["-BoazUITest", "YES"]
        if let type { args += ["-BoazUITestKeyboardType", type] }
        app.launchArguments = args
        app.launch()

        // The empty browser's bar: the capsule labelled like the field's placeholder.
        let search = app.buttons["Search or enter address"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30), "The tab bar's search button never appeared")
        search.tap()

        let field = app.textFields["Search or enter address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The search field never appeared")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 15), "The keyboard never appeared")

        // A fresh simulator can cover the keyboard with its one-time slide-to-type tip.
        let tip = app.buttons["Continue"].firstMatch
        if tip.waitForExistence(timeout: 3) {
            tip.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        // The keyboard animates up; let it settle before the screenshot.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attach("\(name) 1 keyboard")

        let buttons = keyboard.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        let keys = keyboard.keys.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        attachText("\(name) buttons", buttons)
        attachText("\(name) keys", keys)

        // Type: some keyboards swap a key once text is present, so capture that state too.
        field.typeText("boaz")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach("\(name) 2 after typing")

        let buttonsAfter = keyboard.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        attachText("\(name) buttons after typing", buttonsAfter)

        app.terminate()
    }
}
