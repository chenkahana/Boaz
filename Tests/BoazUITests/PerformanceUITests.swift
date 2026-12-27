import XCTest

/// Launch, tab switching and new tabs, timed by the app's own signposts (`PerformanceSignposts`). They run the Debug
/// WebKit build, so they show a change between two runs on the same kind of Mac, not what the DMG does:
/// `Tools/perf/bench.py` measures that. docs/performance.md has both.
final class PerformanceUITests: BoazUITestCase {
    private var page: LoopbackPage!

    override func setUpWithError() throws {
        page = try LoopbackPage(html: "<!doctype html><title>Perf</title><h1>Perf page</h1>"
            + String(repeating: "<p>A paragraph of ordinary text, so the page has something to lay out.</p>", count: 200))
    }

    override func tearDownWithError() throws {
        try super.tearDownWithError()
        page?.stop()
    }

    @MainActor
    func testLaunchWith50Tabs() throws {
        launch(generated: try library(tabs: 50))
        XCTAssertTrue(waitForSpace("Perf"))
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) { app.launch() }
    }

    @MainActor
    func testSwitchAmong10Tabs() throws { try measureSwitching(tabs: 10) }

    @MainActor
    func testSwitchAmong50Tabs() throws { try measureSwitching(tabs: 50) }

    @MainActor
    func testSwitchAmong150Tabs() throws { try measureSwitching(tabs: 150) }

    @MainActor
    func testNewTabWith50Tabs() throws {
        launch(generated: try library(tabs: 50))
        XCTAssertTrue(waitForSpace("Perf"))
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        var opened = 0
        measure(metrics: [signpost("CommandBar"), signpost("NewTab")], options: options) {
            opened += 1
            openCommandBar()
            app.typeText("http://127.0.0.1:\(page.port)/opened-\(opened)\r")
            _ = mainWindow.webViews.staticTexts["Perf page"].waitForExistence(timeout: 10)
        }
    }

    /// Back and forth between two tabs whose pages are open: the switch itself, not a page load.
    @MainActor
    private func measureSwitching(tabs count: Int) throws {
        launch(generated: try library(tabs: count))
        XCTAssertTrue(waitForSpace("Perf"))
        for _ in 0..<2 {
            app.typeKey(.tab, modifierFlags: .control)
            XCTAssertTrue(mainWindow.webViews.staticTexts["Perf page"].waitForExistence(timeout: 10))
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        var forward = false
        measure(metrics: [signpost("TabSwitch"), signpost("LibraryUpdate"), XCTCPUMetric(application: app),
                          XCTMemoryMetric(application: app)], options: options) {
            app.typeKey(.tab, modifierFlags: forward ? .control : [.control, .shift])
            forward.toggle()
            // The saved change comes back from the library a moment after the switch.
            Thread.sleep(forTimeInterval: 0.7)
        }
    }

    private func signpost(_ name: String) -> XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: "com.chenkahana.boaz", category: "Performance", name: name)
    }

    /// A fixture of one space with `count` Today tabs, all on the loopback page.
    private func library(tabs count: Int) throws -> URL {
        let today = (0..<count).map { index in
            ["id": "perf-\(index)", "title": "Perf tab \(index)", "url": "http://127.0.0.1:\(page.port)/\(index)"]
        }
        let space: [String: Any] = ["id": "space-perf", "name": "Perf", "pinned": [String](), "today": today]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BoazPerf-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: ["spaces": [space]]).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }
}
