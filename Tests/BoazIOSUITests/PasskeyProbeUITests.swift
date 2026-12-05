import XCTest

/// Evidence run, not a gate: opens https://webauthn.io in iPhone Boaz in the simulator, taps Register and records what
/// the page and the system show (passkey sheet, instant error). The simulator has no iCloud Keychain, and the
/// passkeys entitlement is off in this build (passkeys.yml), so a failure here does not say what a real iPhone does.
final class PasskeyProbeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "https://webauthn.io/"]
        app.launch()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func note(_ text: String) {
        let a = XCTAttachment(string: text)
        a.lifetime = .keepAlways
        add(a)
        print("PASSKEY-PROBE: \(text)")
    }

    func testRegisterOnWebauthnIO() throws {
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "The page view never appeared")
        sleep(15)
        attach("1 webauthn.io loaded")
        let register = app.webViews.buttons["Register"].firstMatch
        guard register.waitForExistence(timeout: 30) else {
            note("No Register button found. Visible texts: \(app.webViews.staticTexts.allElementsBoundByIndex.prefix(30).map { $0.label })")
            attach("2 no register button")
            return
        }
        let field = app.webViews.textFields.firstMatch
        if field.exists {
            field.tap()
            field.typeText("boaz-sim-\(Int(Date().timeIntervalSince1970) % 100000)")
        }
        attach("2 username entered")
        register.tap()
        sleep(3)
        attach("3 three seconds after Register")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let sheetTexts = (app.sheets.staticTexts.allElementsBoundByIndex + app.alerts.staticTexts.allElementsBoundByIndex
            + system.alerts.staticTexts.allElementsBoundByIndex + system.sheets.staticTexts.allElementsBoundByIndex).map { $0.label }
        note("Sheets/alerts after Register: \(sheetTexts)")
        sleep(7)
        attach("4 ten seconds after Register")
        note("Page texts: \(app.webViews.staticTexts.allElementsBoundByIndex.prefix(40).map { $0.label })")
    }
}
