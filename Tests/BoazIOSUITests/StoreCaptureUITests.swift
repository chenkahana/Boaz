import Foundation
import XCTest

/// Throwaway: raw simulator captures for the App Store listing. Not part of the product; lives on a capture branch.
final class StoreCaptureUITests: XCTestCase {
    private var app: XCUIApplication!
    private var prefix = "shot"

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(data: s.pngRepresentation, uniformTypeIdentifier: "public.png")
        a.name = "\(prefix)-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func tap(_ label: String) -> Bool {
        let b = app.buttons[label].firstMatch
        if b.waitForExistence(timeout: 10) { b.tap(); return true }
        return false
    }

    private func open(_ address: String) {
        guard tap("New Tab") else { return }
        let field = app.textFields.firstMatch
        if field.waitForExistence(timeout: 10) {
            field.typeText(address + "\n")
            pause(6)
        }
    }

    private func run(arguments: [String], name: String) {
        prefix = name
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "https://demo.page/"] + arguments
        app.launch()
        _ = app.webViews.firstMatch.waitForExistence(timeout: 60)
        pause(10)
        open("https://demo.page/studio")
        open("https://demo.page/kitchen")
        pause(2)
        // 1 The page, with the tab button and bar.
        shot("1-page")
        // 2 The tab switcher.
        if tap("Tabs") {
            pause(2)
            shot("2-tabs")
            let c = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.5))
            c.tap()
            pause(2)
        }
        // 3 Search over tabs.
        if tap("New Tab") {
            let field = app.textFields.firstMatch
            if field.waitForExistence(timeout: 10) { field.typeText("journal") }
            pause(2)
            shot("3-search")
            _ = tap("New Tab")
            pause(1)
        }
        // 4 Page tools.
        if tap("Page Settings") {
            pause(2)
            shot("4-tools")
        }
        app.terminate()
    }

    func testPlain() throws {
        run(arguments: [], name: ProcessInfo.processInfo.environment["CAPTURE_SET"] ?? "plain")
    }

    func testSplit() throws {
        run(arguments: ["-BoazForceSplit", "YES"], name: (ProcessInfo.processInfo.environment["CAPTURE_SET"] ?? "plain") + "-split")
    }
}
