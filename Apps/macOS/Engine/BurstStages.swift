import AppKit
import Foundation

/// Where the time of a burst of new tabs goes (#334), for `Tools/perf/bench.py`. Off unless the app is launched with
/// `-BoazBurstStages <file>`: each stretch of work then adds one JSON line to the file once the app has been quiet for a
/// second. A stage's `own` time leaves out the stages inside it. Times are milliseconds, instants since 1970.
enum BurstStages {
    private struct Stage { var count = 0, total = 0.0, own = 0.0, longest = 0.0, first = Double.infinity, last = 0.0 }
    /// One stretch the main thread worked without a rest. `draw` is SwiftUI and Core Animation's part at its end.
    private struct Turn { var start: Double, length = 0.0, draw = 0.0, own: [String: Double] = [:] }

    private static let path = UserDefaults.standard.string(forKey: "BoazBurstStages")
    static let isOn = path != nil
    private static var stages: [String: Stage] = [:]
    private static var turns: [Turn] = []
    private static var open: [(name: String, start: Double, inside: Double)] = []
    private static var turn: Turn?
    private static var drawing: Double?
    private static var latest = 0.0
    /// How long input waits: an event of our own through the app's event queue, as a click takes, one every 10 ms.
    private static var inputs: [[Double]] = []
    private static var probes = 0
    private static var probeDue = 0.0
    private static var monitor: Any?
    private static let probeMark = 0xB0A2

    nonisolated static var now: Double { Date().timeIntervalSince1970 * 1000 }

    /// Every `begin` needs its `end` in the same synchronous stretch.
    static func begin(_ name: String) {
        guard isOn else { return }
        open.append((name, now, 0))
    }

    static func end() {
        guard isOn, let stage = open.popLast() else { return }
        let finished = now, length = finished - stage.start
        add(stage.name, from: stage.start, to: finished, own: length - stage.inside)
        if !open.isEmpty { open[open.count - 1].inside += length }
        turn?.own[stage.name, default: 0] += length - stage.inside
    }

    static func count(_ name: String) {
        guard isOn else { return }
        let instant = now
        add(name, from: instant, to: instant, own: 0)
    }

    /// Work off the main thread, or a wait: not part of any turn.
    static func record(_ name: String, from start: Double, to finished: Double) {
        guard isOn else { return }
        add(name, from: start, to: finished, own: 0)
    }

    private static func add(_ name: String, from start: Double, to finished: Double, own: Double) {
        var stage = stages[name] ?? Stage()
        stage.count += 1
        stage.total += finished - start
        stage.own += own
        stage.longest = max(stage.longest, finished - start)
        stage.first = min(stage.first, start)
        stage.last = max(stage.last, finished)
        stages[name] = stage
        latest = now
    }

    /// Starts following the main run loop.
    static func start() {
        guard isOn else { return }
        observe([.entry, .afterWaiting], order: CFIndex.min) { if turn == nil { turn = Turn(start: now) } }
        observe([.beforeWaiting, .exit], order: CFIndex.min) { drawing = now }
        observe([.beforeWaiting, .exit], order: CFIndex.max) {
            if let drawing { turn?.draw += now - drawing }
            drawing = nil
        }
        observe([.beforeWaiting], order: CFIndex.max) {
            if var done = turn {
                done.length = now - done.start
                if done.length >= 16 {
                    turns.append(done)
                    latest = now
                }
            }
            turn = nil
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { writeIfQuiet() }
        }
        RunLoop.main.add(timer, forMode: .common)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            guard event.data1 == probeMark else { return event }
            let waited = now - probeDue
            probes += 1
            if waited >= 16 { inputs.append([probeDue, waited]) }
            probe()
            return nil
        }
        probe()
    }

    /// From when the event was due, so a main thread too busy to send it counts too.
    private static func probe() {
        probeDue = now + 10
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, subtype: 0, data1: probeMark, data2: 0)
                else { return }
                NSApp.postEvent(event, atStart: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func observe(_ activity: CFRunLoopActivity, order: CFIndex, _ work: @escaping @MainActor () -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in
            MainActor.assumeIsolated { work() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private static func writeIfQuiet() {
        guard let path, !stages.isEmpty || !turns.isEmpty, now - latest > 1000 else { return }
        let line: [String: Any] = [
            "stages": stages.mapValues { ["count": Double($0.count), "total": $0.total, "own": $0.own, "longest": $0.longest,
                                          "first": $0.first, "last": $0.last] },
            "turns": turns.map { ["start": $0.start, "length": $0.length, "draw": $0.draw, "own": $0.own] as [String: Any] },
            "inputs": inputs, "probes": probes,
        ]
        inputs = []
        probes = 0
        stages = [:]
        turns = []
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(0x0A)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
