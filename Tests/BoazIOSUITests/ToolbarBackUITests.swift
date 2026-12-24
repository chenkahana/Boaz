import Foundation
import XCTest

/// Drive real page history and verify toolbar Back without disturbing in-page scrolling.
final class ToolbarBackUITests: XCTestCase {
    private var server: LocalPage!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = LocalPage(pages: [
            "/": Self.html("<h1>History first page</h1><a href='/content'>Open second page</a>"),
            "/content": Self.html("""
                <h1>History second page</h1>
                <a href="/third">Open third page</a>
                <div class="rail"><div>Carousel start</div><div>Carousel second card</div></div>
                <p id="position" style="position:fixed;right:8px;bottom:8px;background:white"></p>
                <div style="height:1800px"></div>
                <script>
                const rail = document.querySelector('.rail');
                const label = document.querySelector('#position');
                const report = () => {
                    const text = `Page ${scrollY > 60 ? 'moved' : 'at top'}, carousel ${rail.scrollLeft > 60 ? 'moved' : 'at start'}`;
                    if (label.textContent !== text) label.textContent = text;
                };
                addEventListener('scroll', report, {passive:true});
                rail.addEventListener('scroll', report, {passive:true});
                report();
                </script>
                """),
            "/third": Self.html("<h1>History third page</h1><p id='scheme'></p><script>const query = matchMedia('(prefers-color-scheme: dark)'); const update = () => scheme.textContent = query.matches ? 'Fixture dark appearance' : 'Fixture light appearance'; query.addEventListener('change', update); update();</script>")
        ])
        try server.start()
    }

    private func launchFixture(openSecondPage: Bool = true, optInForScrollCheck: Bool = false) {
        app = XCUIApplication()
        let address = "http://127.0.0.1:\(server.port)/"
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", address]
        if optInForScrollCheck { app.launchArguments += ["-duoCoverBackButton", "YES"] }
        app.launch()
        if !origin.waitForExistence(timeout: 30) {
            // A cold Duo launch can still be bringing up the first page host when the launch hook runs.
            // Drive the normal address field rather than measuring a swipe on an empty WebView.
            let newTab = app.buttons["New Tab"].firstMatch
            XCTAssertTrue(newTab.waitForExistence(timeout: 15))
            newTab.tap()
            let field = app.textFields["Search or enter address"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 15))
            field.typeText(address + "\n")
            XCTAssertTrue(origin.waitForExistence(timeout: 30), "The origin fixture must load before any gesture")
        }
        if openSecondPage { openDestination() }
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    @MainActor func testCoverBackIsOptInAndNavigatesOnePageAtATime() throws {
        let previousAppearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = previousAppearance }
        XCUIDevice.shared.appearance = .light
        launchFixture(openSecondPage: false)
        // The standard iPhone lane also covers the same test, without gaining a setting or an arrow.
        #if targetEnvironment(simulator)
        let product = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        if app.frame.width < 450 || app.frame.height > 800 {
            XCTAssertNotEqual(product, "iPhone19,4", "The real Duo test must use the folded cover display")
            XCTAssertFalse(back.exists)
            openSettings()
            for _ in 0..<8 { app.swipeUp() }
            XCTAssertFalse(coverBackToggle.exists, "The cover-screen option must not be shown on another iPhone")
            return
        }
        #endif
        XCTAssertEqual(app.frame.width, 466, accuracy: 2)
        XCTAssertEqual(app.frame.height, 678, accuracy: 2)
        XCTAssertFalse(back.exists, "Fresh settings must leave the arrow off")
        openDestination()
        let menu = app.buttons["Page Settings"].firstMatch
        let plus = app.buttons["New Tab"].firstMatch
        let tabs = app.buttons["Tabs"].firstMatch
        let originalFrames = [menu.frame, plus.frame, tabs.frame, web.frame]
        attach("Duo option off, original rail")

        openSettings()
        let toggle = coverBackToggle
        revealToggle(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        attach("Duo Back arrow option off by default")
        tapSwitchControl(toggle, expecting: "1")
        closeSettings()
        assertBackEnabled(true)

        let updatedFrames = [menu.frame, plus.frame, tabs.frame, web.frame]
        XCTAssertEqual(updatedFrames, originalFrames, "Opting in must not move the bottom controls or the page")
        let touchArea = back.frame
        print("Duo folded Back touch area: \(touchArea); app: \(app.frame); web: \(web.frame); menu: \(menu.frame)")
        // Verify the glyph optically from the screenshots, not from the accessibility frame of its button.
        attach("Duo arrow enabled below battery, light appearance")

        let link = app.links["Open third page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.staticTexts["History third page"].firstMatch.waitForExistence(timeout: 10))
        assertBackEnabled(true)
        XCUIDevice.shared.appearance = .dark
        XCTAssertTrue(app.staticTexts["Fixture dark appearance"].firstMatch.waitForExistence(timeout: 10))
        attach("Duo arrow enabled below battery, dark appearance")
        back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34)).tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10), "One tap must return to the second page, not the first")
        XCTAssertFalse(origin.exists)
        assertBackEnabled(true)
        back.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 10))
        assertBackEnabled(false)
        attach("Duo arrow disabled after returning to first page")

        app.terminate()
        launchFixture()
        assertBackEnabled(true)
        openSettings()
        revealToggle(coverBackToggle)
        XCTAssertEqual(coverBackToggle.value as? String, "1", "The option must survive an app relaunch")
        tapSwitchControl(coverBackToggle, expecting: "0")
        closeSettings()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        XCTAssertFalse(back.exists, "Turning the option off must remove the arrow even when history is available")
        attach("Duo arrow off again without changing page history")

        // The touch target lives clear of the system cluster and the lower docks, independent of the glyph position.
        let cover = app.frame
        XCTAssertGreaterThanOrEqual(touchArea.minX, originalFrames[3].maxX, "Back must stay outside the web content")
        XCTAssertGreaterThanOrEqual(touchArea.minY, cover.minY + cover.height * 0.235, "Keep the tap target clear of the status cluster")
        XCTAssertLessThan(touchArea.maxY, originalFrames[2].minY, "Keep the tap target clear of the lower controls")
        XCTAssertGreaterThanOrEqual(touchArea.width, 44)
        XCTAssertGreaterThanOrEqual(touchArea.height, 44)
    }

    private var coverBackToggle: XCUIElement { app.switches["boaz.duoCoverBack.toggle"].firstMatch }

    private func openSettings() {
        let menu = app.buttons["Page Settings"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let settings = app.buttons["Settings"].firstMatch
        let panel = app.scrollViews.firstMatch
        for _ in 0..<8 where !settings.isHittable { panel.swipeUp() }
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        XCTAssertTrue(app.buttons["boaz.settings.close"].waitForExistence(timeout: 10))
    }

    private func revealToggle(_ toggle: XCUIElement) {
        for _ in 0..<7 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable, "The cover screen must offer its opt-in toggle")
    }

    private func tapSwitchControl(_ toggle: XCUIElement, expecting value: String) {
        // SwiftUI exposes the entire row as a Switch; only the trailing control accepts a direct tap.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }

    private func closeSettings() {
        app.buttons["boaz.settings.close"].tap()
        XCTAssertTrue(app.buttons["Page Settings"].firstMatch.waitForExistence(timeout: 10))
    }

    func testCarouselDragsStayOnPage() {
        launchFixture(optInForScrollCheck: true)
        let width = web.frame.width // The Duo's side rail is outside the page's touch area.
        let rail = app.staticTexts["Carousel start"].firstMatch
        XCTAssertTrue(rail.isHittable)
        let railY = (rail.frame.midY - app.frame.minY) / app.frame.height

        // Two opposite swipes prove an in-page carousel can still consume horizontal drags in each direction.
        drag(fromX: width * 0.78, fromY: railY, toX: width * 0.18, toY: railY)
        XCTAssertTrue(status("Page at top, carousel moved").waitForExistence(timeout: 5))
        drag(fromX: width * 0.18, fromY: railY, toX: width * 0.86, toY: railY)
        XCTAssertTrue(status("Page at top, carousel at start").waitForExistence(timeout: 5))
        XCTAssertFalse(origin.exists)
        attach("Carousel consumed both horizontal drags")
    }

    func testVerticalEdgeDragStaysOnPage() {
        launchFixture(optInForScrollCheck: true)
        // Begin near the same edge as a back swipe, but predominantly travel up to read farther down the page.
        drag(fromX: 14, fromY: 0.78, toX: 34, toY: 0.48)
        XCTAssertTrue(status("Page moved, carousel at start").waitForExistence(timeout: 5))
        XCTAssertFalse(origin.exists)
        attach("Scroll moved without history navigation")
    }

    private var back: XCUIElement { app.buttons["boaz.duoCoverBack"].firstMatch }
    private var web: XCUIElement { app.webViews.firstMatch }
    private var origin: XCUIElement { app.staticTexts["History first page"].firstMatch }
    private var destination: XCUIElement { app.staticTexts["History second page"].firstMatch }

    private func status(_ text: String) -> XCUIElement { app.staticTexts[text].firstMatch }

    private func openDestination() {
        let link = app.links["Open second page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }

    private func assertBackEnabled(_ enabled: Bool) {
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Back is always visible in the normal toolbar")
        let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == %@", NSNumber(value: enabled)), object: back)
        XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 5), .completed, "Back enabled must match the current page's history")
        if enabled { XCTAssertTrue(back.isHittable) }
    }

    private func drag(fromX: CGFloat, fromY: CGFloat, toX: CGFloat, toY: CGFloat,
                      hold: TimeInterval = 0.05, velocity: XCUIGestureVelocity = .slow) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX / app.frame.width, dy: fromY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX / app.frame.width, dy: toY))
        start.press(forDuration: hold, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private static func html(_ content: String) -> String {
        """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        :root { color-scheme: light dark; }
        body { margin: 24px 0; font: 16px system-ui; } h1, a { margin-inline: 24px; }
        .rail { display: flex; overflow-x: auto; width: calc(100% - 48px); margin: 24px; }
        .rail div { box-sizing: border-box; flex: 0 0 100%; height: 112px; padding: 20px; background: #e2e7ff; }
        .rail div + div { background: #d5f5e4; }
        </style>
        \(content)
        """
    }
}
