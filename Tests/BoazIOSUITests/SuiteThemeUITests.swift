import UIKit
import XCTest

final class SuiteThemeUITests: XCTestCase {
    func testAppThemePaintsSettingsCarouselAndMoreWithoutChangingPage() throws {
        continueAfterFailure = false
        let server = LocalPage(html: """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="theme-color" content="#DE7940">
            <title>Boaz Chrome Fixture</title>
            <style>html,body{background:#CBE8D8;color:#122319;font:20px system-ui}</style>
            <h1>Boaz Chrome Fixture</h1><p id="scheme"></p>
            <script>
            const query = matchMedia('(prefers-color-scheme: dark)');
            const show = () => document.getElementById('scheme').textContent = query.matches ? 'Site is dark' : 'Site is light';
            query.addEventListener('change', show); show();
            </script>
            """)
        try server.start()
        let app = XCUIApplication()
        defer { app.terminate(); server.stop() }
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestThemeRun", UUID().uuidString,
                               "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/app-chrome",
                               "-tintWithSiteColors", "YES"]
        app.launch()

        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Boaz Chrome Fixture"].waitForExistence(timeout: 30))
        let darkSite = page.staticTexts["Site is dark"]
        let lightSite = page.staticTexts["Site is light"]
        XCTAssertTrue(darkSite.exists || lightSite.exists)
        let siteAppearance = darkSite.exists ? darkSite : lightSite
        let pagePoint = CGPoint(x: page.frame.midX, y: page.frame.midY)
        let siteBefore = try XCTUnwrap(pixel(app.screenshot(), at: pagePoint, in: app.frame))
        let requests = server.requests(for: "/app-chrome")
        let more = app.buttons["Page Settings"].firstMatch
        let tabs = app.buttons["Tabs"].firstMatch
        let panel = element("boaz.pageSettingsPanel", app)
        let carousel = element("boaz.tabCarousel", app)
        let darculaBackground = RGB(r: 33, g: 33, b: 34)
        let darculaPanel = RGB(r: 30, g: 30, b: 31)
        let settingsPoint = CGPoint(x: app.frame.minX + 6, y: app.frame.midY)
        let carouselPoint = CGPoint(x: app.frame.minX + 8, y: app.frame.minY + app.frame.height * 0.38)

        openPicker(app, committedName: "System")
        tap("suiteTheme.cancel", app)
        XCTAssertTrue(element("boaz.settings.close", app).waitForExistence(timeout: 8))
        let settingsSystem = app.screenshot()
        attach("Chrome 01 System Settings", settingsSystem)
        let settingsBefore = try XCTUnwrap(pixel(settingsSystem, at: settingsPoint, in: app.frame))
        tap("boaz.settings.close", app)

        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        let morePoint = CGPoint(x: panel.frame.minX + 7, y: panel.frame.minY + panel.frame.height * 0.47)
        let moreSystem = app.screenshot()
        attach("Chrome 02 System More", moreSystem)
        let moreBefore = try XCTUnwrap(pixel(moreSystem, at: morePoint, in: app.frame))
        more.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 8))

        XCTAssertTrue(tabs.waitForExistence(timeout: 8))
        tabs.tap()
        XCTAssertTrue(carousel.waitForExistence(timeout: 8))
        let carouselSystem = app.screenshot()
        attach("Chrome 03 System Tab Carousel", carouselSystem)
        let carouselBefore = try XCTUnwrap(pixel(carouselSystem, at: carouselPoint, in: app.frame))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(carousel.waitForNonExistence(timeout: 8))

        openPicker(app, committedName: "System")
        tap("suiteTheme.choice.preset/nightshade", app)
        tap("suiteTheme.apply", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "Darcula (IntelliJ)")
        try assertPaint(darculaBackground, differsFrom: settingsBefore, at: settingsPoint,
                        in: app, attachment: "Chrome 04 Darcula Settings")
        tap("boaz.settings.close", app)
        XCTAssertTrue(siteAppearance.exists, "Theme changed the site's own preferred color scheme")
        let siteAfter = try XCTUnwrap(pixel(app.screenshot(), at: pagePoint, in: app.frame))
        XCTAssertLessThan(siteAfter.distance(to: siteBefore), 3, "Theme changed website pixels")
        XCTAssertEqual(server.requests(for: "/app-chrome"), requests, "Applying the theme reloaded the page")

        more.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        try assertPaint(darculaPanel, differsFrom: moreBefore, at: morePoint,
                        in: app, attachment: "Chrome 05 Darcula More")
        XCTAssertTrue(app.buttons["Reload"].firstMatch.exists, "The themed More panel lost its native navigation controls")
        more.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 8))

        tabs.tap()
        XCTAssertTrue(carousel.waitForExistence(timeout: 8))
        try assertPaint(darculaBackground, differsFrom: carouselBefore, at: carouselPoint,
                        in: app, attachment: "Chrome 06 Darcula Tab Carousel")
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists, "The themed carousel lost Done")
    }

    private func assertPaint(_ expected: RGB, differsFrom baseline: RGB, at point: CGPoint,
                             in app: XCUIApplication, attachment: String) throws {
        let shot = captureUntilColor(expected, tolerance: 12, at: point, in: app, timeout: 8)
        attach(attachment, shot)
        let sample = try XCTUnwrap(pixel(shot, at: point, in: app.frame))
        XCTAssertLessThan(sample.distance(to: expected), 12, "\(attachment) did not draw the pinned palette: \(sample)")
        XCTAssertGreaterThan(sample.distance(to: baseline), 30, "\(attachment) did not visibly change from System")
    }

    func testDefaultSiteTintStillShowsSelectedAppThemeOnBrowserControls() throws {
        continueAfterFailure = false
        let server = LocalPage(html: """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="theme-color" content="#DE7940">
            <title>Site Tint Fixture</title>
            <style>html,body{background:#CBE8D8;color:#122319;font:20px system-ui}</style>
            <h1>Site Tint Fixture</h1><p id="scheme"></p>
            <script>
            const q = matchMedia('(prefers-color-scheme: dark)');
            const render = () => document.getElementById('scheme').textContent = q.matches ? 'Site is dark' : 'Site is light';
            q.addEventListener('change', render); render();
            </script>
            """)
        try server.start()
        let app = XCUIApplication()
        defer { app.terminate(); server.stop() }
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestThemeRun", UUID().uuidString,
                               "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/site-tint",
                               "-tintWithSiteColors", "YES"]
        app.launch()

        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Site Tint Fixture"].waitForExistence(timeout: 30))
        let light = page.staticTexts["Site is light"]
        let dark = page.staticTexts["Site is dark"]
        XCTAssertTrue(light.exists || dark.exists)
        let siteAppearance = dark.exists ? dark : light
        let toolbar = app.buttons["New Tab"].firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 8))
        let controlFrame = toolbar.frame
        // The middle of the left half of the capsule is fill, not the centered plus glyph or its border.
        let controlPoint = CGPoint(x: controlFrame.minX + controlFrame.width * 0.24, y: controlFrame.midY)
        let pagePoint = CGPoint(x: page.frame.midX, y: page.frame.midY)
        let siteBandPoint = CGPoint(x: app.frame.minX + app.frame.width * 0.30, y: app.frame.minY + 44)
        let siteOrange = RGB(r: 222, g: 121, b: 64)
        let siteGreen = RGB(r: 203, g: 232, b: 216)
        let darculaSurface = RGB(r: 42, g: 42, b: 43)
        // Wait for the live sampled site color rather than testing the neutral frame before the site tint arrives.
        let before = captureUntilColor(siteOrange, tolerance: 20, at: siteBandPoint, in: app, timeout: 12)
        attach("Site tint 01 System, loaded page and real toolbar", before)
        let beforeBand = try XCTUnwrap(pixel(before, at: siteBandPoint, in: app.frame))
        XCTAssertLessThan(beforeBand.distance(to: siteOrange), 20,
                          "The orange site-tint band never rendered; this would not test the default tint path")
        let beforeControl = try XCTUnwrap(pixel(before, at: controlPoint, in: app.frame))
        let beforePage = try XCTUnwrap(pixel(before, at: pagePoint, in: app.frame))
        XCTAssertLessThan(beforePage.distance(to: siteGreen), 12)
        let requestCount = server.requests(for: "/site-tint")

        openPicker(app, committedName: "System")
        tap("suiteTheme.choice.preset/nightshade", app)
        tap("suiteTheme.apply", app)
        XCTAssertEqual(element("suiteTheme.open", app).value as? String, "Darcula (IntelliJ)")
        tap("boaz.settings.close", app)
        XCTAssertTrue(toolbar.waitForExistence(timeout: 8))
        XCTAssertTrue(siteAppearance.exists, "App theme changed the website's own appearance")
        let after = captureUntilColor(darculaSurface, tolerance: 12, at: controlPoint, in: app, timeout: 6)
        attach("Site tint 02 Darcula applied, same loaded page and real toolbar", after)
        let afterControl = try XCTUnwrap(pixel(after, at: controlPoint, in: app.frame))
        let afterPage = try XCTUnwrap(pixel(after, at: pagePoint, in: app.frame))
        let afterSiteBand = try XCTUnwrap(pixel(after, at: siteBandPoint, in: app.frame))
        XCTAssertEqual(server.requests(for: "/site-tint"), requestCount, "Switching app theme reloaded the site")
        XCTAssertLessThan(afterPage.distance(to: beforePage), 3, "The page's own pixels changed")
        XCTAssertLessThan(afterSiteBand.distance(to: siteOrange), 20, "The actual site-tint band changed")
        XCTAssertLessThan(afterControl.distance(to: darculaSurface), 12,
                          "Applied Darcula did not paint the actual New Tab control: \(beforeControl) → \(afterControl)")
        XCTAssertGreaterThan(afterControl.distance(to: beforeControl), 30, "The themed browser control did not visibly change")
    }

    private struct RGB {
        let r: Int
        let g: Int
        let b: Int
        func distance(to other: Self) -> Int { max(abs(r - other.r), abs(g - other.g), abs(b - other.b)) }
    }

    private func captureUntilColor(_ color: RGB, tolerance: Int, at point: CGPoint,
                                   in app: XCUIApplication, timeout: TimeInterval) -> XCUIScreenshot {
        let deadline = Date().addingTimeInterval(timeout)
        var screenshot = app.screenshot()
        while (pixel(screenshot, at: point, in: app.frame)?.distance(to: color) ?? 255) >= tolerance,
              Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            screenshot = app.screenshot()
        }
        return screenshot
    }

    private func pixel(_ screenshot: XCUIScreenshot, at point: CGPoint, in frame: CGRect) -> RGB? {
        guard frame.contains(point), let image = screenshot.image.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let x = Int((point.x - frame.minX) * CGFloat(image.width) / frame.width)
        let y = Int((point.y - frame.minY) * CGFloat(image.height) / frame.height)
        guard let crop = image.cropping(to: CGRect(x: x - 2, y: y - 2, width: 5, height: 5)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let ok = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: colorSpace,
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return ok ? RGB(r: Int(rgba[0]), g: Int(rgba[1]), b: Int(rgba[2])) : nil
    }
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
        attach(name, app.screenshot())
    }

    private func attach(_ name: String, _ screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
