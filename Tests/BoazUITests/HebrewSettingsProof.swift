import XCTest

final class HebrewSettingsProof: BoazUITestCase {
    func testHebrewDownloadRowInGeneralSettings() {
        launch(arguments: ["-BoazHebrewUIProof", "YES", "-pageMemoryEnabled", "YES", "-showAIFeatures", "YES"])
        let pane = openSettings(tab: "General")
        let download = pane.buttons["Download (73 MB)"].firstMatch
        let deadline = Date.now.addingTimeInterval(10)
        var visible = download.exists && pane.frame.contains(download.frame) && !download.frame.isEmpty
        while !visible && Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.3))
            visible = download.exists && pane.frame.contains(download.frame) && !download.frame.isEmpty
        }
        let image = XCTAttachment(screenshot: pane.screenshot())
        image.name = "Mac-Hebrew-Search-Settings"
        image.lifetime = .keepAlways
        add(image)
        XCTAssertTrue(visible, "The explicit anchor must bring the Hebrew download into the viewport")
        XCTAssertTrue(pane.staticTexts["Hebrew Search"].exists)
    }
}
