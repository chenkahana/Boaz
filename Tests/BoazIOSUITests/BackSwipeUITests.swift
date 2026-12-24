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
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/"]
        app.launch()
        XCTAssertTrue(origin.waitForExistence(timeout: 20))
        openDestination()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    /// Keep a conventional left-edge back action working before trying to make it easier.
    func testDeliberateEdgeSwipeGoesBack() {
        drag(fromX: 5, fromY: 0.58, toX: app.frame.width * 0.82, toY: 0.58)
        XCTAssertTrue(origin.waitForExistence(timeout: 5), "A long swipe from the edge must go back")
        attach("Edge swipe returned to origin")
    }

    /// Log rather than assert these borderline start points: this is the measurement used to compare candidates.
    func testMeasureIntentionalBackSwipeStarts() {
        for start in [CGFloat(5), 14, 22, 30] {
            drag(fromX: start, fromY: 0.58, toX: start + app.frame.width * 0.40, toY: 0.58)
            let wentBack = origin.waitForExistence(timeout: 2)
            let report = "Back swipe from \(Int(start)) pt, travel \(Int(app.frame.width * 0.40)) pt: \(wentBack ? "back" : "stayed")"
            let result = XCTAttachment(string: report)
            result.name = report
            result.lifetime = .keepAlways
            add(result)
            if wentBack { openDestination() }
            else { XCTAssertTrue(destination.exists) }
        }
    }

    func testVerticalAndCarouselDragsStayOnPage() {
        let width = app.frame.width
        let rail = app.staticTexts["Carousel start"].firstMatch
        XCTAssertTrue(rail.isHittable)
        let railY = (rail.frame.midY - app.frame.minY) / app.frame.height

        // Two opposite swipes prove an in-page carousel can still consume horizontal drags in each direction.
        drag(fromX: width * 0.78, fromY: railY, toX: width * 0.24, toY: railY)
        XCTAssertTrue(status("Page at top, carousel moved").waitForExistence(timeout: 5))
        drag(fromX: width * 0.24, fromY: railY, toX: width * 0.84, toY: railY)
        XCTAssertTrue(status("Page at top, carousel at start").waitForExistence(timeout: 5))
        XCTAssertFalse(origin.exists)

        // Begin near the same edge as a back swipe, but predominantly travel up to read farther down the page.
        drag(fromX: 14, fromY: 0.78, toX: 34, toY: 0.48)
        XCTAssertTrue(status("Page moved, carousel at start").waitForExistence(timeout: 5))
        XCTAssertFalse(origin.exists)
        attach("Scroll moved without history navigation")
    }

    private var origin: XCUIElement { app.staticTexts["Back swipe origin"].firstMatch }
    private var destination: XCUIElement { app.staticTexts["Back swipe destination"].firstMatch }

    private func status(_ text: String) -> XCUIElement { app.staticTexts[text].firstMatch }

    private func openDestination() {
        let link = app.links["Open swipe fixture"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }

    private func drag(fromX: CGFloat, fromY: CGFloat, toX: CGFloat, toY: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX / app.frame.width, dy: fromY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX / app.frame.width, dy: toY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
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
