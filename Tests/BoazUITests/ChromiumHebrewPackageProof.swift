import XCTest

final class ChromiumHebrewPackageProof: XCTestCase {
    func testInstallFromRealPackagedChromiumSettings() throws {
        continueAfterFailure = false
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["BOAZ_ACCEPTANCE_APP"])
        XCTAssertTrue(path.hasSuffix("/boaz-310-hebrew/assembly/Chromium.app"))
        let app = XCUIApplication(url: URL(fileURLWithPath: path))
        app.activate()
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 40), "Packaged Chromium never showed a window")
        capture(app.screenshot(), "01-packaged-chromium-window")

        app.typeKey(",", modifierFlags: .command)
        let general = app.toolbars.buttons["General"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 12), "Packaged Chromium did not open Settings")
        let pane = app.windows.descendants(matching: .any)["screen.settings.general"].firstMatch
        for _ in 0..<3 where !pane.exists {
            general.click()
            _ = pane.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(pane.exists, "General Settings never appeared")
        let form = pane.descendants(matching: .scrollView).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty }.max { $0.frame.height < $1.frame.height } ?? pane
        let download = pane.buttons["pageMemory.hebrewDownload"].firstMatch
        for _ in 0..<12 {
            if download.exists, download.isHittable, form.frame.contains(download.frame), !download.frame.isEmpty { break }
            form.scroll(byDeltaX: 0, deltaY: -140)
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.25))
        }
        capture(pane.screenshot(), "02-packaged-chromium-hebrew-search")
        let row = pane.staticTexts["Hebrew Search"].firstMatch
        if !download.exists {
            let tree = XCTAttachment(string: pane.debugDescription)
            tree.name = "packaged-chromium-settings-ax-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTAssertTrue(row.exists, "Hebrew Search is absent; inspect fixture and Apple Intelligence availability")
        XCTAssertTrue(download.exists && download.isHittable && form.frame.contains(download.frame) && !download.frame.isEmpty,
                      "Hebrew Search did not expose an independent visible Download button")
        XCTAssertTrue(download.isEnabled, "The Page Memory preference was not set")
        download.click()
        let ready = pane.staticTexts["Ready Offline"].firstMatch
        let retry = pane.buttons["pageMemory.hebrewRetry"].firstMatch
        let deadline = Date.now.addingTimeInterval(150)
        while !ready.exists, !retry.exists, Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.5))
        }
        capture(pane.screenshot(), "03-packaged-chromium-model-state")
        XCTAssertTrue(ready.exists, retry.exists ? "The package downloader or model setup failed" : "The packaged control did not reach Ready Offline")
    }

    private func capture(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
