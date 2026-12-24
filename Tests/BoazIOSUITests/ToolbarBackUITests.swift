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
            "/third": Self.html("<h1>History third page</h1>")
        ])
        try server.start()
    }

    private func launchFixture(openSecondPage: Bool = true) {
        app = XCUIApplication()
        let address = "http://127.0.0.1:\(server.port)/"
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", address]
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

    func testToolbarBackNavigatesOnePageAtATime() {
        launchFixture(openSecondPage: false)
        assertBackEnabled(false)
        attach("Toolbar Back disabled on first page")

        openDestination()
        assertBackEnabled(true)
        let link = app.links["Open third page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.staticTexts["History third page"].firstMatch.waitForExistence(timeout: 10))
        assertBackEnabled(true)

        let menu = app.buttons["Page Settings"].firstMatch
        XCTAssertTrue(menu.isHittable)
        XCTAssertFalse(back.frame.intersects(menu.frame), "Back and Page Settings must have separate touch targets")
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        attach("Toolbar Back enabled on third page")
        back.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10), "One tap must return to the second page, not the first")
        XCTAssertFalse(origin.exists)
        assertBackEnabled(true)
        attach("One Back tap returned to second page")

        back.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 10))
        assertBackEnabled(false)
        attach("Second Back tap returned to first page and disabled Back")
    }

    /// Acceptance-only check: fail rather than counting a cover-screen run as unfolded coverage.
    @MainActor func testToolbarBackOnUnfoldedDuo() throws {
        #if targetEnvironment(simulator) && compiler(>=6.4)
        let device = XCUIDevice.shared
        let hinge = try XCTUnwrap(device.hinge, "This destination must expose a real simulated Duo hinge")
        XCTAssertLessThan(hinge.angle, .pi / 12, "Test must start on the cover screen")
        launchFixture()
        let link = app.links["Open third page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let third = app.staticTexts["History third page"].firstMatch
        XCTAssertTrue(third.waitForExistence(timeout: 10))
        assertBackEnabled(true)
        let cover = app.frame
        XCTAssertLessThan(max(cover.width, cover.height), 800, "Initial frame must be the cover display")
        attach("Folded cover display before opening, third page")

        // Opening is an actual simulator hardware event. Prove the display switch as well as the hinge angle.
        hinge.angle = .pi
        device.orientation = .portrait
        let deadline = Date().addingTimeInterval(20)
        var inner = app.frame
        while (inner.height <= 880 || inner.width <= 570) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            inner = app.frame
        }
        print("Duo display frames, cover: \(cover), open: \(inner), final angle radians: \(hinge.angle)")
        attach("Duo display after opening, third page")
        XCTAssertEqual(hinge.angle, .pi, accuracy: 0.1)
        XCTAssertGreaterThan(inner.height, 880, "Opening must activate the actual inner display in portrait")
        XCTAssertGreaterThan(inner.width, 570, "Opening must activate the actual inner display in portrait")
        XCTAssertTrue(third.waitForExistence(timeout: 10), "Opening must keep the third page")
        assertBackEnabled(true)

        let menu = app.buttons["Page Settings"].firstMatch
        XCTAssertTrue(menu.isHittable)
        XCTAssertGreaterThan(back.frame.midY, inner.midY, "Back must appear in the expanded inner-display toolbar")
        XCTAssertEqual(back.frame.midY, menu.frame.midY, accuracy: 8)
        XCTAssertLessThanOrEqual(back.frame.maxX, menu.frame.minX)
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)

        back.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10), "One Back tap must return one page on the inner display")
        XCTAssertFalse(origin.exists)
        assertBackEnabled(true)
        attach("Unfolded Back returned to the second page")
        back.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 10))
        assertBackEnabled(false)
        attach("Unfolded Back returned to the first page and disabled")
        #else
        XCTFail("Unfolded acceptance requires the Xcode 27.3 Simulator UI automation SDK")
        #endif
    }

    func testCarouselDragsStayOnPage() {
        launchFixture()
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
        launchFixture()
        // Begin near the same edge as a back swipe, but predominantly travel up to read farther down the page.
        drag(fromX: 14, fromY: 0.78, toX: 34, toY: 0.48)
        XCTAssertTrue(status("Page moved, carousel at start").waitForExistence(timeout: 5))
        XCTAssertFalse(origin.exists)
        attach("Scroll moved without history navigation")
    }

    private var back: XCUIElement { app.buttons["boaz.toolbarBack"].firstMatch }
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
        body { margin: 24px 0; font: 16px system-ui; } h1, a { margin-inline: 24px; }
        .rail { display: flex; overflow-x: auto; width: calc(100% - 48px); margin: 24px; }
        .rail div { box-sizing: border-box; flex: 0 0 100%; height: 112px; padding: 20px; background: #e2e7ff; }
        .rail div + div { background: #d5f5e4; }
        </style>
        \(content)
        """
    }
}
