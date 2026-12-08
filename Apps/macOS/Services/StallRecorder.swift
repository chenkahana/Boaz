import AppKit
import BoazKit
import Darwin
import Observation

/// Hidden diagnostic for "Boaz froze" reports (Develop > Record Stalls and Hangs). Off by default and off again at
/// every launch. While on, a background timer asks the main thread to answer every 100 ms. If it does not answer in
/// 250 ms it writes a line; if it is still silent after 2 s it also takes stack samples of Boaz and its helper
/// processes (browser, GPU, renderers) while the hang is happening. Helpers that sit near a full core for 2 s are
/// logged too. Files stay in ~/Library/Logs/Boaz, only the front tab's host is written, and nothing is sent anywhere.
@MainActor @Observable
final class StallRecorder {
    static let shared = StallRecorder()

    private(set) var isOn = false
    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private var sampler: Sampler?

    var logsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Boaz", isDirectory: true)
    }

    /// `context` runs on the main actor each time the main thread answers: the front tab's address and the live page count.
    func toggle(context: @escaping @MainActor () -> (url: URL?, liveTabs: Int?)) {
        if isOn { stop() } else { start(context: context) }
    }

    func start(context: @escaping @MainActor () -> (url: URL?, liveTabs: Int?)) {
        guard !isOn else { return }
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let sampler = Sampler(directory: logsDirectory)
        self.sampler = sampler
        isOn = true
        // Counts the events the app really receives, to catch input that stops arriving while the main thread is idle.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved,
                                                                  .scrollWheel, .magnify]) { [weak sampler] event in
            let latency = max(0, ProcessInfo.processInfo.systemUptime - event.timestamp)
            sampler?.noteEvent(type: event.type, latency: latency)
            return event
        }
        sampler.start { [weak self] in
            // The main thread answering is what the sampler waits for; the answer carries what was last true.
            let front = context()
            let cursor = NSCursor.current
            let state = Sampler.MainState(host: StallLog.host(of: front.url), liveTabs: front.liveTabs,
                                          mouseDown: NSEvent.pressedMouseButtons != 0,
                                          cursorGrabbing: cursor == NSCursor.closedHand, appActive: NSApp.isActive
                                              && NSApp.windows.contains { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) })
            _ = self
            return state
        }
    }

    /// "Mark Freeze Now": stack samples of Boaz and every helper at once, taken while the freeze is happening.
    func markNow() { sampler?.mark() }

    func stop() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        sampler?.stop()
        sampler = nil
        isOn = false
    }
}

/// Everything here runs off the main thread except the one closure that answers the ping. The app target defaults to
/// MainActor isolation, so this must say `nonisolated`: without it the timer closures were MainActor-isolated and
/// libdispatch killed the app the moment the recorder was switched on (hosted Mac menu check, 2026-12-07).
private nonisolated final class Sampler: @unchecked Sendable {
    struct MainState: Sendable {
        var host: String?
        var liveTabs: Int?
        var mouseDown: Bool
        var cursorGrabbing: Bool
        var appActive: Bool = true
    }

    private struct Reading { var kind: String; var ns: UInt64; var at: Date }

    private let directory: URL
    private let queue = DispatchQueue(label: "boaz.stall-recorder", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var watch = StallWatch()
    private var busy = BusyWatch()
    private var grab = StuckGrabWatch()
    private var input = InputStallWatch()
    private var lastEvent = Date()
    private var appSawDown = false
    private var maxLatency: TimeInterval = 0
    private var lastPointer: CGPoint?
    private var state = MainState(host: nil, liveTabs: nil, mouseDown: false, cursorGrabbing: false)
    private var previous: [Int32: Reading] = [:]
    private var window: [Int32: (kind: String, percent: Double)] = [:]
    private var stallPeak: [Int32: (kind: String, percent: Double)] = [:]
    private var hangSamples: [String] = []
    private var hangStarted = false
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    init(directory: URL) { self.directory = directory }

    func start(answer: @escaping @MainActor @Sendable () -> MainState) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.tick(answer: answer) }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick(answer: @escaping @MainActor @Sendable () -> MainState) {
        let now = Date()
        readHelpers(at: now)
        checkGrab(at: now)
        checkInput(at: now)
        lock.lock()
        if !watch.waitingForAnswer {
            watch.send(at: now)
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                let reply = MainActor.assumeIsolated { answer() }
                self?.answered(reply)
            }
            return
        }
        for (pid, entry) in window where entry.percent > (stallPeak[pid]?.percent ?? 0) { stallPeak[pid] = entry }
        let hanging = watch.isHanging(at: now) && !hangStarted
        if hanging { hangStarted = true }
        lock.unlock()
        if hanging {
            let names = takeSamples()
            lock.lock()
            hangSamples = names
            lock.unlock()
        }
    }

    /// The UI thread can answer while the page is stuck (the window looks frozen, the hand cursor stays). Watch for
    /// that directly, and let the person mark it by hand.
    private func checkGrab(at now: Date) {
        lock.lock()
        let current = state
        let stuck = grab.feed(grabbing: current.cursorGrabbing, mouseDown: current.mouseDown, at: now)
        lock.unlock()
        if let stuck { record(kind: "stuck-grab", durationMs: Int(stuck * 1000), at: now) }
    }

    /// Called on the main thread for every mouse, scroll or gesture event the app receives.
    func noteEvent(type: NSEvent.EventType, latency: TimeInterval) {
        lock.lock()
        lastEvent = Date()
        appSawDown = type == .leftMouseDown || type == .leftMouseDragged
        maxLatency = max(maxLatency, latency)
        lock.unlock()
    }

    /// Pointer moving while the app gets nothing, or a press the app never saw released. Both look like a frozen
    /// window with an idle main thread. The pointer and button are read from the system, not from app events.
    private func checkInput(at now: Date) {
        let pointer = CGEvent(source: nil)?.location
        let held = CGEventSource.buttonState(.combinedSessionState, button: .left)
        lock.lock()
        let moving: Bool
        if let pointer, let last = lastPointer { moving = hypot(pointer.x - last.x, pointer.y - last.y) > 3 } else { moving = false }
        if let pointer, moving || lastPointer == nil { lastPointer = pointer }
        let idle = now.timeIntervalSince(lastEvent)
        let active = state.appActive
        let notDelivered = input.pointerMoving(moving, appActive: active, sinceAppEvent: idle, at: now)
        let lostUp = input.buttonState(appThinksDown: appSawDown, buttonDown: held, at: now)
        lock.unlock()
        if let notDelivered { record(kind: "input-not-delivered", durationMs: Int(notDelivered * 1000), at: now) }
        if let lostUp { record(kind: "lost-mouse-up", durationMs: Int(lostUp * 1000), at: now) }
    }

    func mark() { queue.async { [weak self] in self?.record(kind: "marked", durationMs: 0, at: Date()) } }

    private func record(kind: String, durationMs: Int, at now: Date) {
        let names = takeSamples()
        lock.lock()
        let snapshot = state
        let peak = window
        lock.unlock()
        let helpers = peak.map { StallHelper(kind: $0.value.kind, pid: $0.key, cpuPercent: ($0.value.percent * 10).rounded() / 10) }
            .sorted { $0.cpuPercent > $1.cpuPercent }
        write(StallRecord(kind: kind, at: now, durationMs: durationMs, host: snapshot.host, liveTabs: snapshot.liveTabs,
                          helpers: Array(helpers.prefix(6)), thermal: Self.thermal,
                          lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, mouseDown: snapshot.mouseDown,
                          cursorGrabbing: snapshot.cursorGrabbing, samples: names,
                          swapUsedMB: Self.memory.swapUsedMB, memoryPressure: Self.memory.pressure))
    }

    private func answered(_ reply: MainState) {
        let now = Date()
        lock.lock()
        state = reply
        let delay = watch.answered(at: now)
        let peak = stallPeak
        let samples = hangSamples
        stallPeak = [:]
        hangSamples = []
        hangStarted = false
        let snapshot = state
        lock.unlock()
        guard let delay else { return }
        let helpers = peak.map { StallHelper(kind: $0.value.kind, pid: $0.key, cpuPercent: ($0.value.percent * 10).rounded() / 10) }
            .sorted { $0.cpuPercent > $1.cpuPercent }
        write(StallRecord(kind: "ui-stall", at: now, durationMs: Int(delay * 1000), host: snapshot.host,
                          liveTabs: snapshot.liveTabs, helpers: Array(helpers.prefix(6)), thermal: Self.thermal,
                          lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, mouseDown: snapshot.mouseDown,
                          cursorGrabbing: snapshot.cursorGrabbing, samples: samples,
                          swapUsedMB: Self.memory.swapUsedMB, memoryPressure: Self.memory.pressure))
    }

    private func readHelpers(at now: Date) {
        var pids = [Int32](repeating: 0, count: 256)
        // proc_listchildpids returns the number of child pids, not a byte count (unlike proc_listpids). Dividing by 4
        // dropped all but the newest helpers, so GPU and most renderers were never watched or sampled.
        let listed = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        let count = min(max(Int(listed), 0), pids.count)
        var live = Set<Int32>()
        var fresh: [Int32: (kind: String, percent: Double)] = [:]
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_taskinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 else { continue }
            live.insert(pid)
            let ns = (info.pti_total_user &+ info.pti_total_system) &* timebase.numer / timebase.denom
            let kind = Self.name(of: pid)
            // A helper seen for the first time has no CPU reading yet, but a freeze sample still needs it.
            if previous[pid] == nil { fresh[pid] = (kind, 0) }
            if let before = previous[pid] {
                let percent = StallLog.cpuPercent(previousNs: before.ns, currentNs: ns, elapsed: now.timeIntervalSince(before.at))
                fresh[pid] = (kind, percent)
                lock.lock()
                let busyFor = busy.feed(pid: pid, cpuPercent: percent, at: now)
                let snapshot = state
                lock.unlock()
                if let busyFor {
                    write(StallRecord(kind: "busy-helper", at: now, durationMs: Int(busyFor * 1000), host: snapshot.host,
                                      liveTabs: snapshot.liveTabs,
                                      helpers: [StallHelper(kind: kind, pid: pid, cpuPercent: (percent * 10).rounded() / 10)],
                                      thermal: Self.thermal, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                      mouseDown: snapshot.mouseDown, cursorGrabbing: snapshot.cursorGrabbing,
                                      swapUsedMB: Self.memory.swapUsedMB, memoryPressure: Self.memory.pressure))
                }
            }
            previous[pid] = Reading(kind: kind, ns: ns, at: now)
        }
        lock.lock()
        for pid in previous.keys where !live.contains(pid) { previous[pid] = nil; busy.forget(pid: pid) }
        window = fresh
        lock.unlock()
    }

    private static func name(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        proc_name(pid, &buffer, UInt32(buffer.count))
        return String(cString: buffer)
    }

    /// Swap in use (MB) and the kernel's memory pressure level, read from sysctl.
    private static var memory: (swapUsedMB: Int?, pressure: Int?) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapMB = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? Int(swap.xsu_used / 1_048_576) : nil
        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0 ? Int(level) : nil
        return (swapMB, pressure)
    }

    private static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    /// Stack samples of Boaz and its busiest helpers, taken with the system `sample` tool while the hang lasts.
    /// If macOS refuses (hardened process), the refusal is itself recorded so the gap is visible.
    private func takeSamples() -> [String] {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        lock.lock()
        let targets = [(getpid(), "Boaz")] + window.sorted { $0.value.percent > $1.value.percent }.prefix(24).map { ($0.key, $0.value.kind) }
        lock.unlock()
        // All at once, so every helper is sampled during the same two seconds.
        var running: [(Process, String)] = []
        var names: [String] = []
        for (pid, kind) in targets {
            let file = "hang-\(stamp)-\(kind.replacingOccurrences(of: " ", with: "_"))-\(pid).txt"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            process.arguments = [String(pid), "2", "-file", directory.appendingPathComponent(file).path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                running.append((process, file))
            } catch {
                names.append(file + " (sample could not start)")
            }
        }
        for (process, file) in running {
            process.waitUntilExit()
            names.append(process.terminationStatus == 0 ? file : file + " (sample refused: status \(process.terminationStatus))")
        }
        return names
    }

    private func write(_ record: StallRecord) {
        guard let line = StallLog.line(record) else { return }
        let file = directory.appendingPathComponent("stalls.jsonl")
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 5_000_000 {
            let old = directory.appendingPathComponent("stalls.1.jsonl")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: file, to: old)
        }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: file)
        }
    }
}
