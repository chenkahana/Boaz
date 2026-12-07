import Foundation
import Testing
@testable import BoazKit

@Suite("Stall recorder rules")
struct StallLogTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func hostKeepsOnlyTheHost() {
        #expect(StallLog.host(of: URL(string: "https://www.Yad2.co.il/realestate/forsale/map?bBox=1,2&zoom=14#x")) == "www.yad2.co.il")
        #expect(StallLog.host(of: URL(string: "file:///Users/someone/secret.html")) == nil)
        #expect(StallLog.host(of: nil) == nil)
    }

    @Test func recordLineHasNoPathOrQuery() throws {
        let record = StallRecord(kind: "ui-stall", at: t0, durationMs: 640, host: "www.yad2.co.il", liveTabs: 7,
                                 helpers: [StallHelper(kind: "Renderer", pid: 42, cpuPercent: 97.5)],
                                 thermal: "nominal", lowPower: false)
        let data = try #require(StallLog.line(record))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasSuffix("\n") && text.filter { $0 == "\n" }.count == 1)
        #expect(!text.contains("?") && !text.contains("/realestate"))
        let back = try {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(StallRecord.self, from: data)
        }()
        #expect(back == record)
    }

    @Test func cpuPercentIsShareOfOneCore() {
        #expect(StallLog.cpuPercent(previousNs: 0, currentNs: 100_000_000, elapsed: 0.1) == 100)
        #expect(StallLog.cpuPercent(previousNs: 0, currentNs: 50_000_000, elapsed: 0.1) == 50)
        #expect(StallLog.cpuPercent(previousNs: 10, currentNs: 5, elapsed: 0.1) == 0)
        #expect(StallLog.cpuPercent(previousNs: 0, currentNs: 5, elapsed: 0) == 0)
    }

    @Test func quickAnswersAreNotStalls() {
        var watch = StallWatch(threshold: 0.25)
        watch.send(at: t0)
        #expect(watch.answered(at: t0.addingTimeInterval(0.05)) == nil)
        #expect(!watch.waitingForAnswer)
    }

    @Test func slowAnswerIsAStallAndOnePingAtATime() throws {
        var watch = StallWatch(threshold: 0.25)
        watch.send(at: t0)
        watch.send(at: t0.addingTimeInterval(0.2)) // ignored: one is already out
        let answer = watch.answered(at: t0.addingTimeInterval(0.7))
        let delay = try #require(answer)
        #expect(abs(delay - 0.7) < 0.0001)
        #expect(watch.answered(at: t0.addingTimeInterval(0.8)) == nil)
    }

    @Test func hangStartsAtTwoSecondsWhileStillWaiting() {
        var watch = StallWatch()
        #expect(!watch.isHanging(at: t0))
        watch.send(at: t0)
        #expect(!watch.isHanging(at: t0.addingTimeInterval(1.9)))
        #expect(watch.isHanging(at: t0.addingTimeInterval(2)))
        _ = watch.answered(at: t0.addingTimeInterval(5))
        #expect(!watch.isHanging(at: t0.addingTimeInterval(6)))
    }

    @Test func busyHelperNeedsTheWholeWindowThenWaits() {
        var watch = BusyWatch(percent: 90, window: 2, cooldown: 15)
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0) == nil)
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(1)) == nil)
        #expect(watch.feed(pid: 1, cpuPercent: 20, at: t0.addingTimeInterval(1.5)) == nil) // a dip resets it
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(2)) == nil)
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(3)) == nil)
        let first = watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(4.5))
        #expect(first != nil && first! >= 2)
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(6)) == nil) // cooldown
        #expect(watch.feed(pid: 1, cpuPercent: 99, at: t0.addingTimeInterval(20)) != nil)
        #expect(watch.feed(pid: 2, cpuPercent: 99, at: t0.addingTimeInterval(20)) == nil) // other pid starts its own window
    }

    @Test func stuckGrabNeedsHandWithoutButtonForThreeSeconds() {
        var watch = StuckGrabWatch(after: 3, cooldown: 30)
        #expect(watch.feed(grabbing: true, mouseDown: true, at: t0) == nil) // a normal drag
        #expect(watch.feed(grabbing: true, mouseDown: false, at: t0.addingTimeInterval(1)) == nil)
        #expect(watch.feed(grabbing: true, mouseDown: false, at: t0.addingTimeInterval(3.5)) == nil)
        let stuck = watch.feed(grabbing: true, mouseDown: false, at: t0.addingTimeInterval(4.2))
        #expect(stuck != nil && stuck! >= 3)
        #expect(watch.feed(grabbing: true, mouseDown: false, at: t0.addingTimeInterval(10)) == nil) // cooldown
        #expect(watch.feed(grabbing: false, mouseDown: false, at: t0.addingTimeInterval(11)) == nil)
    }

    @Test func pointerMovingWithoutAppEventsIsReportedOnce() {
        var watch = InputStallWatch(after: 2, cooldown: 30)
        #expect(watch.pointerMoving(true, appActive: true, sinceAppEvent: 0.1, at: t0) == nil) // events still arrive
        #expect(watch.pointerMoving(true, appActive: true, sinceAppEvent: 1.2, at: t0.addingTimeInterval(1)) == nil)
        #expect(watch.pointerMoving(true, appActive: false, sinceAppEvent: 5, at: t0.addingTimeInterval(2)) == nil) // other app in front
        #expect(watch.pointerMoving(true, appActive: true, sinceAppEvent: 3, at: t0.addingTimeInterval(3)) == nil)
        let hit = watch.pointerMoving(true, appActive: true, sinceAppEvent: 5, at: t0.addingTimeInterval(5.5))
        #expect(hit != nil && hit! >= 2)
        #expect(watch.pointerMoving(true, appActive: true, sinceAppEvent: 8, at: t0.addingTimeInterval(8)) == nil) // cooldown
    }

    @Test func lostMouseUpNeedsAppDownAndButtonUp() {
        var watch = InputStallWatch(after: 2, cooldown: 30)
        #expect(watch.buttonState(appThinksDown: true, buttonDown: true, at: t0) == nil) // a real drag
        #expect(watch.buttonState(appThinksDown: true, buttonDown: false, at: t0.addingTimeInterval(1)) == nil)
        #expect(watch.buttonState(appThinksDown: false, buttonDown: false, at: t0.addingTimeInterval(2)) == nil)
        #expect(watch.buttonState(appThinksDown: true, buttonDown: false, at: t0.addingTimeInterval(3)) == nil)
        #expect(watch.buttonState(appThinksDown: true, buttonDown: false, at: t0.addingTimeInterval(5.5)) != nil)
    }
}
