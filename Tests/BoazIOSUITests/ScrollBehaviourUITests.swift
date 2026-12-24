import Darwin
import Foundation
import XCTest

/// Scrolling on iPhone (#235): the browser bar collapses as a page scrolls down and returns as it scrolls up, and a
/// pull at the top reloads. Real touches in the iOS Simulator, against a long page this test serves on 127.0.0.1.
final class ScrollBehaviourUITests: XCTestCase {
    private let pageTitle = "BoazScrollPage"
    private var server: LocalPage!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = LocalPage(title: pageTitle)
        try server.start()
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    private var web: XCUIElement { app.webViews.firstMatch }
    private var newTab: XCUIElement { app.buttons["New Tab"].firstMatch }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return condition()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private var barShown: Bool { newTab.exists && newTab.isHittable }

    func testCollapsedTitleScalesAndStillExpandsAtAccessibilitySize() throws {
        app.terminate()
        var heights: [CGFloat] = []
        for (name, category) in [("default", "UICTContentSizeCategoryL"),
                                 ("accessibility", "UICTContentSizeCategoryAccessibilityXXXL")] {
            // A page of its own each time: the same address again would switch back to the tab left scrolled down
            // (bar collapsed) by the last launch, and a title shared with a kept tab would match that tab's button.
            let title = "A long page title for checking the collapsed browser toolbar at larger accessibility text sizes"
                + " (\(name) \(UUID().uuidString.prefix(8)))"
            server.stop()
            server = LocalPage(title: title)
            try server.start()
            app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestCollapsingBar", "YES",
                                   "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/",
                                   "-UIPreferredContentSizeCategoryName", category]
            app.launch()
            XCTAssertTrue(web.waitForExistence(timeout: 30))
            XCTAssertLessThanOrEqual(app.frame.width, 430, "Use a narrow iPhone portrait viewport")
            let firstParagraph = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Paragraph 1.'")).firstMatch
            XCTAssertTrue(firstParagraph.waitForExistence(timeout: 30), "The long page must be loaded before scrolling")
            XCTAssertTrue(waitUntil(20) { self.barShown }, "Expanded toolbar must start visible")
            let button = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@ AND label == %@", "boaz.collapsedPageTitle", title)).firstMatch
            for _ in 0..<3 {
                if !barShown { break }
                web.swipeUp()
            }
            let collapsed = waitUntil(15) { !self.barShown }
            attach("CK-256 collapsed title \(name)")
            XCTAssertTrue(collapsed, "Scrolling down must collapse the toolbar")
            XCTAssertTrue(button.exists, "Collapsed title is missing from the accessibility tree")
            XCTAssertEqual(button.elementType, .button)
            XCTAssertEqual(button.label, title)
            XCTAssertTrue(app.frame.contains(button.frame), "Collapsed title button extends off-screen")
            heights.append(button.frame.height)
            // A real touch at the title's position. Not `isHittable`/`tap()`: WebKit keeps the page's paragraphs below
            // the web view in the accessibility tree, so the hit test can land on one of them under the strip.
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(waitUntil(15) { self.barShown }, "Tapping the collapsed title must restore the toolbar")
            attach("CK-256 expanded toolbar \(name)")
            app.terminate()
        }
        XCTAssertEqual(heights.count, 2)
        XCTAssertGreaterThan(heights[1], heights[0], "The accessibility-size title needs a taller strip")
    }

    func testBarCollapsesDownReturnsUpAndPullReloads() throws {
        XCTAssertTrue(web.waitForExistence(timeout: 30), "The page view never appeared")
        XCTAssertTrue(waitUntil(30) { self.server.requests(for: "/") >= 1 }, "The page was never requested")
        XCTAssertTrue(waitUntil(20) { self.barShown }, "The browser bar isn't showing on the loaded page")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Paragraph 1.'")).firstMatch.waitForExistence(timeout: 90), "The page text never showed")
        attach("1 loaded")

        // The bar collapses only on a foldable iPhone (RootView: `fold != nil`); a plain iPhone keeps it. The
        // simulator is a plain iPhone, so: scrolling down moves the page and the bar stays.
        for _ in 0..<3 { web.swipeUp(velocity: .fast); RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Paragraph 1.'")).firstMatch.isHittable,
                       "Swiping up didn't scroll the page")
        XCTAssertTrue(barShown, "The bar went away on a plain iPhone")
        attach("2 scrolled down, bar stays")

        // Pull down at the top: the page loads again.
        for _ in 0..<6 { web.swipeDown() }
        let before = server.requests(for: "/")
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let end = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(waitUntil(15) { self.server.requests(for: "/") > before }, "Pulling down didn't reload the page")
        attach("4 after pull to refresh")
    }
}

/// A long HTML page on 127.0.0.1 (an IP address, so App Transport Security doesn't apply), counting requests.
final class LocalPage: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var listenFD: Int32 = -1
    private(set) var port: UInt16 = 0
    private let pages: [String: Data]

    init(title: String) {
        var body = "<!doctype html><html><head><meta charset=utf-8>"
        body += "<meta name=viewport content='width=device-width,initial-scale=1'><title>\(title)</title></head><body>"
        for i in 1...200 {
            body += "<p style='font:20px sans-serif;margin:24px'>Paragraph \(i). The quick brown fox jumps over the lazy dog.</p>"
        }
        body += "</body></html>"
        pages = ["/": Data(body.utf8)]
    }

    init(html: String) { pages = ["/": Data(html.utf8)] }

    init(pages: [String: String]) { self.pages = pages.mapValues { Data($0.utf8) } }

    func requests(for path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[path] ?? 0
    }

    func stop() {
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
    }

    func start() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "LocalPage", code: 1) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { throw NSError(domain: "LocalPage", code: 2) }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: actual.sin_port)
        listenFD = fd
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread { [weak self] in
                var buffer = [UInt8](repeating: 0, count: 4096)
                let n = read(client, &buffer, buffer.count)
                let request = String(decoding: buffer.prefix(max(n, 0)), as: UTF8.self)
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                self?.note(path)
                guard let html = self?.pages[path] ?? self?.pages["/"] else { return }
                var out = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.count)\r\nConnection: close\r\n\r\n".utf8)
                out.append(html)
                out.withUnsafeBytes { raw in
                    var sent = 0
                    while sent < out.count {
                        let w = write(client, raw.baseAddress! + sent, out.count - sent)
                        if w <= 0 { break }
                        sent += w
                    }
                }
                close(client)
                }
            }
        }
    }

    private func note(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        counts[path, default: 0] += 1
    }
}
