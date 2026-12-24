import Foundation
import XCTest

/// A deterministic two-page history stack in the real iPhone app. Tests use screen coordinates so a
/// baseline and candidate can take the same touch paths on the same Simulator device.
final class BackSwipeUITests: XCTestCase {
    private var server: LocalPage!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = LocalPage(pages: [
            "/": Self.html("<h1>Back swipe origin</h1><a href='/content'>Open swipe fixture</a>"),
            "/content": Self.html("""
                <h1>Back swipe destination</h1>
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
                """)
        ])
        try server.start()
    }

    private func launchFixture(stock: Bool = false) {
        app = XCUIApplication()
        let address = "http://127.0.0.1:\(server.port)/"
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", address]
        if stock { app.launchArguments += ["-BoazUITestStockWebKit", "YES"] }
        app.launch()
        if stock {
            XCTAssertTrue(app.buttons["Stock Back"].waitForExistence(timeout: 30), "Stock WebKit host did not launch")
            XCTAssertTrue(origin.waitForExistence(timeout: 30), "Stock WebKit did not load the origin")
        } else if !origin.waitForExistence(timeout: 30) {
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
        openDestination()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    /// One matched session compares the shipped host with a bare Apple WebView using the same public toggle.
    func testCompareStockWebKitAndBoaz() {
        var boazFrame = CGRect.zero
        for stock in [false, true] {
            launchFixture(stock: stock)
            let name = stock ? "Stock SwiftUI WebKit" : "Boaz"
            let frame = web.frame
            XCTAssertEqual(frame.minX, app.frame.minX, accuracy: 1.5)
            if stock {
                XCTAssertEqual(frame.width, boazFrame.width, accuracy: 1.5)
                XCTAssertEqual(frame.height, boazFrame.height, accuracy: 1.5)
                XCTAssertEqual(frame.minY, boazFrame.minY, accuracy: 1.5)
            } else { boazFrame = frame }

            // Fixed paths match the previous run; alternate speed and touch origin independently of layout.
            let paths: [(CGFloat, CGFloat, TimeInterval, XCUIGestureVelocity)] = [
                (2, 305, 0, .default), (5, 191, 0.05, .slow)
            ]
            for (x, end, hold, velocity) in paths {
                drag(fromX: x, fromY: 0.58, toX: end, toY: 0.58, hold: hold, velocity: velocity)
                let returned = origin.waitForExistence(timeout: 5)
                let result = "\(name): \(Int(x)) to \(Int(end)) pt at 58% height: \(returned ? "went back" : "stayed")"
                print(result)
                let receipt = XCTAttachment(string: result + " | WebView frame: \(frame)")
                receipt.name = result
                receipt.lifetime = .keepAlways
                add(receipt)
                attach(result)
                if returned { openDestination() }
                else { XCTAssertTrue(destination.exists, "The destination must remain for a valid miss") }
            }

            if stock {
                app.buttons["Stock Back"].tap()
                XCTAssertTrue(origin.waitForExistence(timeout: 10), "Stock programmatic Back must prove the same history")
                attach("Stock Back confirmed the same two-page history")
            } else { assertMenuBackWorks() }
            app.terminate()
        }
    }

    /// Keep a conventional left-edge back action working before trying to make it easier.
    func testDeliberateEdgeSwipeGoesBack() {
        launchFixture()
        drag(fromX: 2, fromY: 0.58, toX: web.frame.width * 0.80, toY: 0.58, hold: 0, velocity: .default)
        let returned = origin.waitForExistence(timeout: 5)
        attach(returned ? "Edge swipe returned to origin" : "Normal-speed long edge swipe left destination showing")
        if !returned { assertMenuBackWorks() }
        XCTAssertTrue(returned, "A long, normal-speed swipe from the edge must go back")
    }

    /// Log rather than assert these borderline start points: this is the measurement used to compare candidates.
    func testMeasureIntentionalBackSwipeStarts() {
        launchFixture()
        let travel = min(186, web.frame.width * 0.5)
        for start in [CGFloat(5), 14, 22, 30] {
            drag(fromX: start, fromY: 0.58, toX: start + travel, toY: 0.58)
            let wentBack = origin.waitForExistence(timeout: 2)
            let report = "Back swipe from \(Int(start)) pt, travel \(Int(travel)) pt: \(wentBack ? "back" : "stayed")"
            let result = XCTAttachment(string: report)
            result.name = report
            result.lifetime = .keepAlways
            add(result)
            if wentBack { openDestination() }
            else { XCTAssertTrue(destination.exists) }
        }
        assertMenuBackWorks()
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

    private var web: XCUIElement { app.webViews.firstMatch }
    private var origin: XCUIElement { app.staticTexts["Back swipe origin"].firstMatch }
    private var destination: XCUIElement { app.staticTexts["Back swipe destination"].firstMatch }

    private func status(_ text: String) -> XCUIElement { app.staticTexts[text].firstMatch }

    private func openDestination() {
        let link = app.links["Open swipe fixture"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }

    private func assertMenuBackWorks() {
        let menu = app.buttons["Page Settings"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let back = app.descendants(matching: .any)["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The Back action must be available on the same history stack")
        back.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 10), "Menu Back must return to the fixture origin")
        attach("Menu Back confirmed the same two-page history")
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
