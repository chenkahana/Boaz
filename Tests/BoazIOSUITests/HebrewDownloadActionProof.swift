import XCTest

final class HebrewDownloadActionProof: XCTestCase {
    @MainActor
    func testHebrewDownloadButtonIsIndependentAndStartsLocalSetup() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazHebrewUIProof", "YES", "-pageMemoryEnabled", "YES",
                               "-showAIFeatures", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 12))
        let download = app.buttons["pageMemory.hebrewDownload"].firstMatch
        guard download.waitForExistence(timeout: 12), download.isEnabled, download.isHittable else {
            // Synthetic library only. Records whether the control became an AX group/action or was truly absent.
            print(app.debugDescription)
            attach(app, "iPhone-Hebrew-action-not-addressable")
            return XCTFail("Expected a separately accessible and hittable download button")
        }
        XCTAssertTrue(download.label.localizedCaseInsensitiveContains("Hebrew Search"))
        print("Expected full-row Hebrew Search tap target: \(download.frame)")
        XCTAssertGreaterThan(download.frame.width, app.frame.width * 0.7, "The action must expose the whole row")
        attach(app, "iPhone-Hebrew-before-live-tap")
        download.tap()
        // SwiftUI labels the LabeledContent row with both the title and the current status.
        func status(_ text: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                 "Hebrew Search", text)).firstMatch
        }
        let settingUp = status("Setting up")
        let indexing = status("Indexing Saved Pages")
        let ready = status("Ready Offline")
        let retry = app.buttons["pageMemory.hebrewRetry"].firstMatch
        let deadline = Date.now.addingTimeInterval(18)
        while !settingUp.exists && !indexing.exists && !ready.exists && !retry.exists && Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.4))
        }
        attach(app, "iPhone-Hebrew-after-live-tap")
        guard settingUp.exists || indexing.exists || ready.exists || retry.exists else {
            print(app.debugDescription)
            return XCTFail("The accessible action must leave the not-installed state")
        }
        if !ready.waitForExistence(timeout: 100) {
            print(app.debugDescription)
            attach(app, "iPhone-Hebrew-live-install-incomplete")
            return XCTFail("The action reached setup but did not reach Ready Offline")
        }
        attach(app, "iPhone-Hebrew-ready-offline")
        print("iPhone Hebrew Search button is individually accessible; tap reached Ready Offline through the live app")
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
