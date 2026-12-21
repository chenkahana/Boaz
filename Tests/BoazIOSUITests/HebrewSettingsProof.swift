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
        for _ in 0..<7 {
            if download.exists && download.isHittable { break }
            let collection = app.collectionViews.firstMatch
            if collection.exists { collection.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(download.exists && download.isHittable)
        XCTAssertTrue(app.staticTexts["Hebrew Search"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "iPhone-Hebrew-Search-Settings"
        image.lifetime = .keepAlways
        add(image)
    }
}
