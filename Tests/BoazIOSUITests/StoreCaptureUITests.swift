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

    /// Taps the right-most button with this label (the second pane's, when two panes are open).
    private func tapRightmost(_ label: String) -> Bool {
        let all = app.buttons.matching(identifier: label).allElementsBoundByIndex
        guard let pick = all.max(by: { $0.frame.midX < $1.frame.midX }) else { return false }
        pick.tap()
        return true
    }

    private func typeAddress(_ address: String) {
        let field = app.textFields.firstMatch
        if field.waitForExistence(timeout: 10) {
            field.typeText(address + "\n")
            pause(7)
        }
    }

    private func tabCount() -> Int {
        let v = app.buttons["Tabs"].firstMatch.value as? String ?? ""
        return Int(v.split(separator: " ").first ?? "") ?? 0
    }

    private func open(_ address: String, wantTabs: Int) {
        for _ in 0..<3 {
            guard tap("New Tab") else { pause(2); continue }
            typeAddress(address)
            pause(2)
            if tabCount() >= wantTabs { return }
        }
    }

    private func launch(split: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazNoTips", "YES", "-BoazUITestOpen", "https://demo.page/kitchen"]
            + (split ? ["-BoazForceSplit", "YES"] : [])
        app.launch()
        _ = app.webViews.firstMatch.waitForExistence(timeout: 60)
        pause(12)
    }

    private func screens(from name: String, startWith first: String) {
        prefix = name
        _ = app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 90)
        pause(5)
        shot("1-page")
        // 2 The tab switcher.
        if tap("Tabs") {
            pause(3)
            shot("2-tabs")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.5)).tap()
            pause(2)
        }
        // 3 Page tools (before search, so the page behind is the loaded one).
        if tap("Page Settings") {
            pause(2)
            shot("4-tools")
            _ = tap("Page Settings")
            pause(1)
        }
        // 4 Search over tabs.
        if tap("New Tab") {
            let field = app.textFields.firstMatch
            if field.waitForExistence(timeout: 10) { field.typeText(app.buttons["Tabs"].firstMatch.exists ? "studio" : "journal") }
            pause(3)
            shot("3-search")
        }
    }

    func testPlain() throws {
        let name = ProcessInfo.processInfo.environment["CAPTURE_SET"] ?? "plain"
        launch(split: false)
        open("https://demo.page/studio", wantTabs: 2)
        open("https://demo.page/", wantTabs: 3)
        pause(2)
        screens(from: name, startWith: "")
        app.terminate()
    }

    func testSplit() throws {
        let name = (ProcessInfo.processInfo.environment["CAPTURE_SET"] ?? "plain") + "-split"
        prefix = name
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazNoTips", "YES", "-BoazUITestOpen", "https://demo.page/studio",
                               "-BoazUITestOpenSecond", "https://demo.page/kitchen", "-BoazForceSplit", "YES"]
        app.launch()
        _ = app.webViews.firstMatch.waitForExistence(timeout: 60)
        pause(40)
        shot("1-page")
        // Tab switcher.
        if tap("Tabs") {
            pause(3)
            shot("2-tabs")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            pause(2)
        }
        // Page tools.
        if tap("Page Settings") {
            pause(2)
            shot("4-tools")
            _ = tap("Page Settings")
            pause(1)
        }
        // Search over tabs.
        if tap("New Tab") {
            let field = app.textFields.firstMatch
            if field.waitForExistence(timeout: 10) { field.typeText("studio") }
            pause(3)
            let cont = app.buttons["Continue"].firstMatch
            if cont.waitForExistence(timeout: 5) {
                cont.tap(); pause(2)
                let again = app.textFields.firstMatch
                if (again.value as? String ?? "") != "studio" { again.tap(); again.typeText("studio"); pause(3) }
            }
            shot("3-search")
        }
        app.terminate()
    }
}
