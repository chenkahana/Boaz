import Darwin
import Foundation
import XCTest

/// Boaz's own buttons answer while a page loads, stalls or fails (#319). Real touches in the iOS Simulator, against
/// pages this test serves on 127.0.0.1 and never finishes.
final class LoadingUITests: XCTestCase {
    private var server: StalledSite!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = StalledSite()
        try server.start()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    /// The site accepted the request and never answers.
    func testBarWhileFirstResponseStalls() throws {
        open(server.address("/stalled"))
        try waitForRequest("/stalled")
        try useBar(stillLoading: true)
    }

    /// The page on screen stays while the link pressed on it waits for its site.
    func testBarWhileLinkStalls() throws {
        open(server.address("/link"))
        try waitForRequest("/stalled")
        try useBar(stillLoading: true)
    }

    /// The page arrived, but nothing shows until a stylesheet that never comes.
    func testBarWhileStylesheetStalls() throws {
        open(server.address("/stylesheet"))
        try waitForRequest("/stalled")
        try useBar(stillLoading: true)
    }

    /// Text on screen, the rest of the page still trickling in.
    func testBarWhilePageTrickles() throws {
        open(server.address("/trickle"))
        XCTAssertTrue(app.staticTexts["Paragraph 1"].firstMatch.waitForExistence(timeout: 30), "The page never showed")
        try useBar(stillLoading: true)
    }

    func testBarAfterLoadFails() throws {
        // Nothing listens there any more: the connection is refused.
        let address = server.address("/gone")
        server.stop()
        open(address)
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.waitForExistence(timeout: 30), "The load never failed")
        try useBar(stillLoading: false)
    }

    /// Back leaves a load that is still waiting, for the page before.
    func testBackWhileLoadStalls() throws {
        open(server.address("/first"))
        try waitForRequest("/stalled")
        button("Page Settings").tap()
        XCTAssertTrue(button("Stop").waitForExistence(timeout: 5), "The page menu didn't open during the load")
        app.descendants(matching: .any)["Back"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["First page"].firstMatch.waitForExistence(timeout: 10), "Back didn't go back")
    }

    /// A new tab opened over a stalled one: one tap, one tab, and the bar works there too.
    func testSwitchingAwayFromStalledTab() throws {
        open(server.address("/stalled"))
        try waitForRequest("/stalled")
        let before = openTabs
        button("New Tab").tap()
        let field = app.textFields["Search or enter address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "New Tab didn't open the address field")
        field.typeText(server.address("/page") + "\n")
        XCTAssertTrue(app.staticTexts["Paragraph 1"].firstMatch.waitForExistence(timeout: 20), "The new tab never loaded")
        XCTAssertEqual(server.requests(for: "/page"), 1)
        XCTAssertEqual(openTabs, before + 1)
        try useBar(stillLoading: false)
    }

    /// A site that wants a name and password first (HTTP 401): Cancel shows its own page, a wrong password asks again.
    func testSignInPrompt() throws {
        open(server.address("/protected"))
        let prompt = app.alerts["Sign in to 127.0.0.1"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 30), "The site's sign-in never showed")
        XCTAssertTrue(prompt.staticTexts["Your password will be sent without encryption."].exists)
        prompt.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Members only"].firstMatch.waitForExistence(timeout: 10), "Cancel hid the site's page")

        button("Page Settings").tap()
        app.descendants(matching: .any)["Reload"].firstMatch.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "Loading the page again didn't ask again")
        signIn(prompt, password: "wrong")
        XCTAssertTrue(prompt.staticTexts["That name or password didn\u{2019}t work. Your password will be sent without encryption."]
            .waitForExistence(timeout: 10), "A wrong password didn't ask again")
        signIn(prompt, password: "right")
        XCTAssertTrue(app.staticTexts["Welcome"].firstMatch.waitForExistence(timeout: 10), "The right password didn't open the page")
    }

    // MARK: Helpers

    private func signIn(_ prompt: XCUIElement, password: String) {
        type("chen", in: prompt.textFields.firstMatch)
        type(password, in: prompt.secureTextFields.firstMatch)
        prompt.buttons["Sign In"].tap()
    }

    /// The prompt moves as the keyboard comes up, so the first tap can miss.
    private func type(_ text: String, in field: XCUIElement) {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 where !focused.evaluate(with: field) {
            field.tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 2)
        }
        field.typeText(text)
    }

    /// From the Tabs button's value, "3 open".
    private var openTabs: Int {
        (button("Tabs").value as? String).flatMap { Int($0.prefix { $0.isNumber }) } ?? -1
    }

    private func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }

    private func open(_ address: String) {
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", address]
        app.launch()
    }

    private func waitForRequest(_ path: String) throws {
        let end = Date().addingTimeInterval(30)
        while server.requests(for: path) == 0, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertGreaterThan(server.requests(for: path), 0, "\(path) was never requested")
    }

    /// Every control of the bar in turn, once each, with the load left as it is until Stop.
    private func useBar(stillLoading: Bool) throws {
        // The tab switcher opens, and once closed stays closed.
        XCTAssertTrue(button("Tabs").waitForExistence(timeout: 20), "The bar isn't showing")
        button("Tabs").tap()
        XCTAssertTrue(button("Done").waitForExistence(timeout: 5), "Tabs didn't open the switcher")
        button("Done").tap()
        XCTAssertTrue(button("Done").waitForNonExistence(timeout: 5), "Done didn't close the switcher")
        XCTAssertFalse(button("Done").waitForExistence(timeout: 2), "The switcher opened a second time")

        // New Tab opens the address field; pressed on the scrim above it, it goes away.
        let field = app.textFields["Search or enter address"].firstMatch
        button("New Tab").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "New Tab didn't open the address field")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The address field didn't close")

        // The page menu: Address, Back, Forward and Stop (which is Reload once nothing loads).
        button("Page Settings").tap()
        XCTAssertTrue(button("Address").waitForExistence(timeout: 5), "The page menu didn't open")
        XCTAssertTrue(app.descendants(matching: .any)["Back"].firstMatch.exists)
        if stillLoading {
            XCTAssertTrue(button("Stop").exists, "The page finished loading before the bar was used")
            button("Stop").tap()
            XCTAssertTrue(button("Reload").waitForExistence(timeout: 5), "Stop didn't end the load")
        }
        button("Address").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Address didn't open the address field")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The address field didn't close")

        // The load over, the bar still works.
        button("Tabs").tap()
        XCTAssertTrue(button("Done").waitForExistence(timeout: 5), "Tabs didn't open the switcher after the load ended")
    }
}

/// Pages on 127.0.0.1 (an IP address, so App Transport Security doesn't apply) that never finish loading.
private final class StalledSite: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var listenFD: Int32 = -1
    private var port: UInt16 = 0

    func address(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

    func requests(for path: String) -> Int { lock.withLock { counts[path] ?? 0 } }

    func stop() {
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
    }

    func start() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard fd >= 0, listening else { throw NSError(domain: "StalledSite", code: 1) }
        port = UInt16(bigEndian: addr.sin_port)
        listenFD = fd
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread { self?.serve(client) }
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        // Boaz hanging up mid-page is an error to handle, not a signal that ends the test.
        var yes: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = read(client, &buffer, buffer.count)
        let request = String(decoding: buffer.prefix(max(n, 0)), as: UTF8.self)
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        lock.withLock { counts[path, default: 0] += 1 }

        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n"
            + "<!doctype html><meta name=viewport content='width=device-width'><title>Loading</title>"
        let text = (1...40).map { "<p>Paragraph \($0)</p>" }.joined()
        switch path {
        case "/page":
            _ = send(head + text, to: client)
        case "/first":
            _ = send(head + "<p>First page</p><script>onload = () => setTimeout(() => location.href = '/link', 1000)</script>", to: client)
        case "/link":
            // Goes to the stalled page by itself, as a pressed link would, once this one is on screen.
            _ = send(head + text + "<script>onload = () => setTimeout(() => location.href = '/stalled', 1000)</script>", to: client)
        case "/stylesheet":
            _ = send(head + "<link rel=stylesheet href='/stalled'>" + text, to: client)
        case "/trickle":
            var chunk = head + text
            while send(chunk, to: client) { chunk = "<p>More</p>"; usleep(200_000) }
        case "/protected":
            // "chen:right"
            let signedIn = request.contains("Basic Y2hlbjpyaWdodA==")
            let refused = head.replacingOccurrences(
                of: "200 OK", with: "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Router\"")
            _ = send(signedIn ? head + "<p>Welcome</p>" : refused + "<p>Members only</p>", to: client)
        case "/stalled":
            // Until Boaz hangs up.
            _ = read(client, &buffer, buffer.count)
        default:
            break
        }
    }

    private func send(_ text: String, to client: Int32) -> Bool {
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let written = bytes[sent...].withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            if written <= 0 { return false }
            sent += written
        }
        return true
    }
}
