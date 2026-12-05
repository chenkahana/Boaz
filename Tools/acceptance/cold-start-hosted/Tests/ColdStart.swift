import Foundation
import XCTest

final class ColdStart: XCTestCase {
    func testColdLaunch() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["BOAZ_COLD_APP"])))
        let mode = try XCTUnwrap(env["BOAZ_COLD_MODE"])
        let useMark = URL(fileURLWithPath: try XCTUnwrap(env["BOAZ_COLD_MARK"]))
        let launchStart = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Int { Int(1000 * (ProcessInfo.processInfo.systemUptime - launchStart)) }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = mode + "-" + name
            image.lifetime = .keepAlways
            add(image)
        }
        defer { app.terminate() }
        // Skip onboarding screens only, not the storage or CloudKit startup path.
        // The runner login, keychain, and browser library are fresh.
        app.launchArguments = ["-onboardingCompleted", "YES", "-SUEnableAutomaticChecks", "NO"]
        app.launch()
        let window = app.windows.firstMatch
        guard window.waitForExistence(timeout: 25) else {
            capture("no-window")
            XCTFail("No browser window after \(elapsed()) ms")
            return
        }
        let windowMS = elapsed()
        capture("window")
        window.typeKey("l", modifierFlags: .command)
        app.typeText("http://127.0.0.1:18762/probe\n")
        let deadline = ProcessInfo.processInfo.systemUptime + 14
        while !FileManager.default.fileExists(atPath: useMark.path)
            && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let usableMS = elapsed()
        let served = FileManager.default.fileExists(atPath: useMark.path)
        // The page can paint after its HTTP request reaches the local server.
        Thread.sleep(forTimeInterval: 1)
        capture(served ? "usable" : "navigation-failed")
        let report = "mode=\(mode) window_ms=\(windowMS) usable_ms=\(usableMS) loopback_navigation=\(served)\n"
        print("BOAZ_COLD_START \(report)")
        let attachment = XCTAttachment(string: report)
        attachment.name = mode + "-timing"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(served, "Browser did not complete local navigation")
    }
}
