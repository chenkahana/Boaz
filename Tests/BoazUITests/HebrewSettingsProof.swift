import XCTest

final class HebrewSettingsProof: BoazUITestCase {
    func testHebrewDownloadRowInGeneralSettings() {
        launch(arguments: ["-BoazHebrewUIProof", "YES", "-pageMemoryEnabled", "YES", "-showAIFeatures", "YES"])
        let pane = openSettings(tab: "General")
        let download = pane.buttons["Download (73 MB)"].firstMatch
        let scroll = pane.scrollViews.firstMatch
        for _ in 0..<8 {
            if download.exists && pane.frame.contains(download.frame) { break }
            guard scroll.exists else { break }
            scroll.scroll(byDeltaX: 0, deltaY: -220)
        }
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertTrue(pane.frame.contains(download.frame), "Download needs to be visible in the settings form")
        XCTAssertTrue(pane.staticTexts["Hebrew Search"].exists)
        let image = XCTAttachment(screenshot: pane.screenshot())
        image.name = "Mac-Hebrew-Search-Settings"
        image.lifetime = .keepAlways
        add(image)
    }
}
