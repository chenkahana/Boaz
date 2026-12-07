import Foundation

/// The logic behind the stall recorder (a hidden, local-only diagnostic for "Boaz got stuck" reports). It watches two
/// things: the app's own main thread not answering for a while, and one helper process (renderer, GPU) staying busy.
/// Everything here is plain data and rules so it can be tested without a window; `Apps/macOS/Services/StallRecorder`
/// does the sampling.

public struct StallHelper: Codable, Equatable, Sendable {
    public var kind: String
    public var pid: Int32
    public var cpuPercent: Double

    public init(kind: String, pid: Int32, cpuPercent: Double) {
        self.kind = kind
        self.pid = pid
        self.cpuPercent = cpuPercent
    }
}

public struct StallRecord: Codable, Equatable, Sendable {
    /// `ui-stall`: Boaz's main thread did not answer. `busy-helper`: one helper stayed near a full core.
    public var kind: String
    public var at: Date
    public var durationMs: Int
    /// The front tab's host only. Never a path, query, title or page content.
    public var host: String?
    public var liveTabs: Int?
    /// Helper CPU over the stall window, busiest first.
    public var helpers: [StallHelper]
    public var thermal: String
    public var lowPower: Bool
    /// Last known before the stall: was a mouse button down, and was the cursor the closed (grabbing) hand.
    public var mouseDown: Bool?
    public var cursorGrabbing: Bool?
    /// File names of process stack samples taken during the stall, next to the log.
    public var samples: [String]
    /// System swap in use (MB) and the kernel's memory pressure level (1 normal, 2 warning, 4 critical) at the stall.
    public var swapUsedMB: Int?
    public var memoryPressure: Int?

    public init(kind: String, at: Date, durationMs: Int, host: String?, liveTabs: Int?, helpers: [StallHelper],
                thermal: String, lowPower: Bool, mouseDown: Bool? = nil, cursorGrabbing: Bool? = nil,
                samples: [String] = [], swapUsedMB: Int? = nil, memoryPressure: Int? = nil) {
        self.swapUsedMB = swapUsedMB
        self.memoryPressure = memoryPressure
        self.mouseDown = mouseDown
        self.cursorGrabbing = cursorGrabbing
        self.samples = samples
        self.kind = kind
        self.at = at
        self.durationMs = durationMs
        self.host = host
        self.liveTabs = liveTabs
        self.helpers = helpers
        self.thermal = thermal
        self.lowPower = lowPower
    }
}

public enum StallLog {
    /// Host of a web address, nothing else; nil for anything that is not http(s).
    public static func host(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.host?.lowercased()
    }

    /// One JSON object, one line, stable key order.
    public static func line(_ record: StallRecord) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return nil }
        return data + Data("\n".utf8)
    }

    /// Share of one core a process used between two readings of its total CPU time (nanoseconds).
    public static func cpuPercent(previousNs: UInt64, currentNs: UInt64, elapsed: TimeInterval) -> Double {
        guard elapsed > 0, currentNs >= previousNs else { return 0 }
        return Double(currentNs - previousNs) / (elapsed * 1_000_000_000) * 100
    }
}

/// Decides when the main thread counts as stalled. The sampler sends one ping to the main thread at a time and calls
/// `answered` when it comes back.
public struct StallWatch: Sendable {
    public let threshold: TimeInterval
    /// A stall this long is a hang: the recorder takes stack samples while it is still going.
    public static let hang: TimeInterval = 2
    public private(set) var pingSent: Date?

    public init(threshold: TimeInterval = 0.25) { self.threshold = threshold }

    public var waitingForAnswer: Bool { pingSent != nil }

    public mutating func send(at now: Date) {
        if pingSent == nil { pingSent = now }
    }

    /// True once the outstanding ping has gone unanswered for `hang` seconds.
    public func isHanging(at now: Date) -> Bool {
        guard let sent = pingSent else { return false }
        return now.timeIntervalSince(sent) >= Self.hang
    }

    /// How long the main thread took to answer, when that is a stall.
    public mutating func answered(at now: Date) -> TimeInterval? {
        guard let sent = pingSent else { return nil }
        pingSent = nil
        let delay = now.timeIntervalSince(sent)
        return delay >= threshold ? delay : nil
    }
}

/// Reports a helper process that has been near a full core for `window` seconds, once, then stays quiet for `cooldown`.
public struct BusyWatch: Sendable {
    public let percent: Double
    public let window: TimeInterval
    public let cooldown: TimeInterval
    private var busySince: [Int32: Date] = [:]
    private var quietUntil: [Int32: Date] = [:]

    public init(percent: Double = 90, window: TimeInterval = 2, cooldown: TimeInterval = 15) {
        self.percent = percent
        self.window = window
        self.cooldown = cooldown
    }

    public mutating func feed(pid: Int32, cpuPercent: Double, at now: Date) -> TimeInterval? {
        guard cpuPercent >= percent else {
            busySince[pid] = nil
            return nil
        }
        let since = busySince[pid] ?? now
        busySince[pid] = since
        let busyFor = now.timeIntervalSince(since)
        guard busyFor >= window, now >= (quietUntil[pid] ?? .distantPast) else { return nil }
        quietUntil[pid] = now.addingTimeInterval(cooldown)
        return busyFor
    }

    public mutating func forget(pid: Int32) {
        busySince[pid] = nil
        quietUntil[pid] = nil
    }
}

/// A grabbing-hand cursor with no mouse button down for `after` seconds: the page never told the browser a drag ended.
/// Reported once, then quiet for `cooldown`.
public struct StuckGrabWatch: Sendable {
    public let after: TimeInterval
    public let cooldown: TimeInterval
    private var since: Date?
    private var quietUntil = Date.distantPast

    public init(after: TimeInterval = 3, cooldown: TimeInterval = 30) {
        self.after = after
        self.cooldown = cooldown
    }

    public mutating func feed(grabbing: Bool, mouseDown: Bool, at now: Date) -> TimeInterval? {
        guard grabbing, !mouseDown else {
            since = nil
            return nil
        }
        let start = since ?? now
        since = start
        let stuck = now.timeIntervalSince(start)
        guard stuck >= after, now >= quietUntil else { return nil }
        quietUntil = now.addingTimeInterval(cooldown)
        return stuck
    }
}

/// Input that stops reaching the app while the main thread is idle: the pointer keeps moving but the app gets no events
/// (`not-delivered`), or the app saw a mouse press or drag and never the release although the button is up (`lost-mouse-up`).
/// Each is reported once, then quiet for `cooldown`.
public struct InputStallWatch: Sendable {
    public let after: TimeInterval
    public let cooldown: TimeInterval
    private var movingSince: Date?
    private var lostSince: Date?
    private var quietUntil: [String: Date] = [:]

    public init(after: TimeInterval = 2, cooldown: TimeInterval = 30) {
        self.after = after
        self.cooldown = cooldown
    }

    /// `sinceAppEvent`: seconds since the app last received a mouse, scroll or gesture event.
    public mutating func pointerMoving(_ moving: Bool, appActive: Bool, sinceAppEvent: TimeInterval, at now: Date) -> TimeInterval? {
        guard moving, appActive, sinceAppEvent >= 1 else {
            movingSince = nil
            return nil
        }
        let start = movingSince ?? now
        movingSince = start
        return fire("not-delivered", elapsed: now.timeIntervalSince(start), at: now)
    }

    /// `appThinksDown`: the last mouse event the app got was a press or a drag. `buttonDown`: the hardware state.
    public mutating func buttonState(appThinksDown: Bool, buttonDown: Bool, at now: Date) -> TimeInterval? {
        guard appThinksDown, !buttonDown else {
            lostSince = nil
            return nil
        }
        let start = lostSince ?? now
        lostSince = start
        return fire("lost-mouse-up", elapsed: now.timeIntervalSince(start), at: now)
    }

    private mutating func fire(_ kind: String, elapsed: TimeInterval, at now: Date) -> TimeInterval? {
        guard elapsed >= after, now >= (quietUntil[kind] ?? .distantPast) else { return nil }
        quietUntil[kind] = now.addingTimeInterval(cooldown)
        return elapsed
    }
}
