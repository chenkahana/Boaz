import XCTest

final class HebrewSettingsProof: XCTestCase {
    func testHebrewDownloadRowInPhoneSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazHebrewUIProof", "YES", "-pageMemoryEnabled", "YES",
                               "-showAIFeatures", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 12))
        let download = app.buttons["Download (73 MB)"].firstMatch
        let deadline = Date.now.addingTimeInterval(10)
        var visible = download.exists && download.isHittable
        while !visible && Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.3))
            visible = download.exists && download.isHittable
        }
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "iPhone-Hebrew-Search-Settings"
        image.lifetime = .keepAlways
        add(image)
        XCTAssertTrue(visible, "The explicit anchor must bring the Hebrew download into the viewport")
        XCTAssertTrue(app.staticTexts["Hebrew Search"].exists)
    }
}
