import XCTest

final class SuiteThemeUITests: XCTestCase {
    func testPreviewCancelCustomRelaunchAndWebPageIsolation() throws {
        continueAfterFailure = false
        let server = LocalPage(html: """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Suite Theme Fixture</title><style>body{background:#cbe8d8;color:#122319;font:20px system-ui}</style>
            <h1>Suite Theme Fixture</h1><p id="scheme"></p>
            <script>
            const query = matchMedia('(prefers-color-scheme: dark)');
            const show = () => document.getElementById('scheme').textContent = query.matches ? 'Site is dark' : 'Site is light';
            query.addEventListener('change', show); show();
            </script>
            """)
        try server.start()
        let app = XCUIApplication()
        defer { app.terminate(); server.stop() }
        let fixtureURL = "http://127.0.0.1:\(server.port)/theme"
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestThemeRun", UUID().uuidString,
                               "-BoazUITestOpen", fixtureURL, "-tintWithSiteColors", "NO"]
        app.launch()

        let heading = app.webViews.firstMatch.staticTexts["Suite Theme Fixture"]
        XCTAssertTrue(heading.waitForExistence(timeout: 30))
        let dark = app.webViews.firstMatch.staticTexts["Site is dark"]
        let light = app.webViews.firstMatch.staticTexts["Site is light"]
        XCTAssertTrue(dark.exists || light.exists)
        let siteAppearance = dark.exists ? dark : light
        let originalRequests = server.requests(for: "/theme")
        attach("01 Boaz iPhone System and fixture page", app)

        openPicker(app)
        XCTAssertEqual(element("suiteTheme.choice.system", app).isSelected, true)
        tap("suiteTheme.choice.preset/nightshade", app)
        attach("02 Boaz iPhone Darcula preview", app)
        tap("suiteTheme.cancel", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "System")
        tap("suiteTheme.open", app)
        tap("suiteTheme.choice.preset/bright", app)
        tap("suiteTheme.apply", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "Bright")
        tap("boaz.settings.close", app)
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertTrue(siteAppearance.exists, "The website's OS preference changed with Boaz's app theme")
        XCTAssertEqual(server.requests(for: "/theme"), originalRequests, "Applying a theme reloaded the website")
        attach("03 Boaz iPhone Bright and unchanged fixture page", app)

        openPicker(app)
        tap("suiteTheme.new", app)
        let name = element("suiteTheme.customName", app)
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.tap()
        replaceText(in: name, with: "My Boaz")
        let main = element("suiteTheme.hex.main", app)
        main.tap()
        replaceText(in: main, with: "#000000")
        XCTAssertFalse(element("suiteTheme.save", app).isEnabled, "A dark structural color must be blocked in a light theme")
        attach("04 Boaz iPhone unreadable color blocked", app)
        replaceText(in: main, with: "#EFF2FB")
        tap("suiteTheme.save", app)
        let custom = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "suiteTheme.choice.custom/")).firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 8))
        tap("suiteTheme.cancel", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "My Boaz")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Suite Theme Fixture"].waitForExistence(timeout: 30))
        openPicker(app, committedName: "My Boaz")
        reveal(custom, in: app)
        XCTAssertTrue(custom.isSelected, "The persisted custom row exists but is not selected")
        attach("05 Boaz iPhone custom theme after relaunch", app)
        tap("suiteTheme.customOptions", app)
        app.buttons["Edit"].firstMatch.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        replaceText(in: name, with: "Renamed Boaz")
        tap("suiteTheme.save", app)
        reveal(custom, in: app)
        XCTAssertTrue(custom.label.contains("Renamed Boaz"), "Editing should retain the same custom theme row and update its name")
        attach("06 Boaz iPhone renamed custom theme", app)
        tap("suiteTheme.customOptions", app)
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Delete"].firstMatch.tap()
        tap("suiteTheme.cancel", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "System")
    }

    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func openPicker(_ app: XCUIApplication, committedName: String? = nil) {
        let pageSettings = app.buttons["Page Settings"].firstMatch
        XCTAssertTrue(pageSettings.waitForExistence(timeout: 12))
        pageSettings.tap()
        let settings = app.buttons["Settings"].firstMatch
        let panel = app.scrollViews.firstMatch
        for _ in 0..<7 where !settings.isHittable { panel.swipeUp() }
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        let entry = element("suiteTheme.open", app)
        reveal(entry, in: app)
        if let committedName {
            XCTAssertEqual(entry.value as? String, committedName, "The committed theme did not survive process relaunch")
        }
        entry.tap()
        XCTAssertTrue(element("suiteTheme.choice.system", app).waitForExistence(timeout: 8),
                      "App Theme did not open its picker")
    }

    private func tap(_ id: String, _ app: XCUIApplication) {
        let item = element(id, app)
        reveal(item, in: app)
        item.tap()
    }

    private func reveal(_ item: XCUIElement, in app: XCUIApplication) {
        // isHittable alone can pass for a Form row with only its top edge visible. Avoid the home indicator,
        // and scroll the entire control onscreen before relying on a synthesized center tap.
        let viewport = CGRect(x: app.frame.minX, y: app.frame.minY + 44,
                              width: app.frame.width, height: app.frame.height - 76)
        func fullyVisible() -> Bool {
            item.exists && item.isHittable && !item.frame.isEmpty && viewport.contains(item.frame)
        }
        for _ in 0..<8 where !fullyVisible() {
            if item.exists && item.frame.midY < viewport.minY { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(fullyVisible(), "Cannot scroll control into the tappable viewport: \(item.debugDescription)")
    }

    private func replaceText(in field: XCUIElement, with value: String) {
        let previous = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + value)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
