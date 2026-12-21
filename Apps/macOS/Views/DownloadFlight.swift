import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A download that just started: the file's icon is thrown from where the user clicked into the sidebar's Library
/// button, the basket, which gives under it, tips toward the throw and rocks back.
struct DownloadFlight: Identifiable, Equatable {
    /// The window's coordinate space, shared by the flight layer and the Library button.
    static let space = "downloadFlight"

    let id = UUID()
    let filename: String
    /// The click that started it, in `space`; nil when there was no click in the last few seconds.
    let origin: CGPoint?
}

extension BrowserState {
    func downloadStarted(filename: String) {
        let origin = lastClick.flatMap { ContinuousClock.now - $0.time < .seconds(10) ? $0.point : nil }
        downloadFlights.append(DownloadFlight(filename: filename, origin: origin))
    }
}

/// Records the click position even when no animation is running. The reader observes the event without
/// becoming its target and sits behind the browser so AppKit's accessibility hit-testing also sees the rows.
struct DownloadFlightRecorder: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        ClickRecorder { browser.lastClick = ($0, .now) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Decorative and mounted only while a download is in flight. Never contains an AppKit input view.
struct DownloadFlightLayer: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(browser.downloadFlights) { flight in
                    ThrownFile(filename: flight.filename,
                               from: flight.origin ?? CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2),
                               basket: basket(in: proxy.size), reduceMotion: reduceMotion) { fromRight in
                        // Dropped in the air by a profile switch: the basket now belongs to another profile.
                        guard browser.downloadFlights.contains(where: { $0.id == flight.id }) else { return }
                        browser.catchTilt = fromRight ? 1 : -1
                        browser.downloadArrivals += 1
                        browser.downloadFlights.removeAll { $0.id == flight.id }
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The Library button, or where it would be when the sidebar is hidden or collapsed to the rail.
    private func basket(in size: CGSize) -> CGPoint {
        if let frame = browser.libraryButtonFrame,
           CGRect(origin: .zero, size: size).contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        return CGPoint(x: SidebarRail.width / 2, y: size.height - 26)
    }
}

/// Real projectile motion: constant speed across, constant gravity down. Strong gravity and a low arc make it a
/// quick flick: about half a second from the middle of the page.
private struct Throw {
    static let gravity = 7000.0
    /// How far below the basket's middle the icon ends: under its rim, so it drops in rather than touching it.
    static let depth = 10.0

    let from: CGPoint
    let to: CGPoint
    let rise: Double
    let across: Double
    let duration: Double

    init(from: CGPoint, basket: CGPoint) {
        let to = CGPoint(x: basket.x, y: basket.y + Self.depth)
        let lift = min(max(hypot(to.x - from.x, to.y - from.y) * 0.12, 24), 70)
        let top = min(from.y, to.y)
        let apex = max(top - lift, min(top, 16))
        let up = (2 * (from.y - apex) / Self.gravity).squareRoot()
        let down = (2 * (to.y - apex) / Self.gravity).squareRoot()
        self.from = from
        self.to = to
        duration = max(up + down, 0.2)
        rise = Self.gravity * up
        across = (to.x - from.x) / duration
    }

    func position(at t: Double) -> CGPoint {
        CGPoint(x: from.x + across * t, y: from.y - rise * t + Self.gravity * t * t / 2)
    }
}

/// The file's icon: it leaves the pointer as it grows to full size, tumbles half a turn the way it's thrown, shrinks
/// with distance, and disappears below the basket's rim.
private struct ThrownFile: View {
    let filename: String
    let from: CGPoint
    let basket: CGPoint
    let reduceMotion: Bool
    let caught: (_ fromRight: Bool) -> Void
    @State private var time = 0.0

    var body: some View {
        let toss = Throw(from: from, basket: basket)
        Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data))
            .resizable()
            .frame(width: 34, height: 34)
            .shadow(color: .black.opacity(0.25), radius: 5, y: 3)
            .modifier(Flight(time: time, toss: toss))
            .mask(alignment: .top) {
                // The rim: everything under it is inside the basket. A throw from below the rim isn't cut.
                Rectangle().frame(height: from.y < basket.y - 10 ? basket.y : .infinity)
            }
            .task {
                let fromRight = from.x >= basket.x
                guard !reduceMotion else { return caught(fromRight) }
                withAnimation(.linear(duration: toss.duration)) { time = toss.duration } completion: { caught(fromRight) }
            }
    }
}

private struct Flight: ViewModifier, Animatable {
    var time: Double
    let toss: Throw

    var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    func body(content: Content) -> some View {
        let progress = time / toss.duration
        let launch = 1 - pow(1 - min(time / 0.1, 1), 3)
        // Thrown leftward it turns counterclockwise, as a flicked card does.
        let turn = (toss.to.x < toss.from.x ? -180.0 : 180.0) * progress
        content
            .rotationEffect(.degrees(turn))
            .scaleEffect((0.45 + 0.55 * launch) * (1 - 0.5 * progress))
            .position(toss.position(at: time))
    }
}

/// The basket taking the throw: pushed down, squashed and tipped toward the side the throw came from, then rocking
/// back with a couple of bounces. With Reduce Motion it only dims for a moment.
struct BasketCatch: ViewModifier {
    let trigger: Int
    /// 1 when the throw came from the right, -1 from the left.
    var tilt = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pose {
        var drop = 0.0
        var squash = 1.0
        var tilt = 0.0
        var opacity = 1.0
    }

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: Pose(), trigger: trigger) { view, pose in
            view
                .scaleEffect(x: 2 - pose.squash, y: pose.squash, anchor: .bottom)
                .rotationEffect(.degrees(pose.tilt), anchor: .bottom)
                .offset(y: pose.drop)
                .opacity(pose.opacity)
        } keyframes: { _ in
            KeyframeTrack(\.drop) {
                CubicKeyframe(reduceMotion ? 0 : 5, duration: 0.06)
                SpringKeyframe(0, duration: 0.8, spring: .init(duration: 0.6, bounce: 0.65))
            }
            KeyframeTrack(\.squash) {
                CubicKeyframe(reduceMotion ? 1 : 0.7, duration: 0.06)
                SpringKeyframe(1, duration: 0.75, spring: .init(duration: 0.55, bounce: 0.65))
            }
            KeyframeTrack(\.tilt) {
                CubicKeyframe(reduceMotion ? 0 : 14 * tilt, duration: 0.08)
                SpringKeyframe(0, duration: 0.9, spring: .init(duration: 0.7, bounce: 0.6))
            }
            KeyframeTrack(\.opacity) {
                CubicKeyframe(reduceMotion ? 0.35 : 1, duration: 0.12)
                CubicKeyframe(1, duration: 0.3)
            }
        }
    }
}

/// Notes every mouse-down in its window, in its own coordinates, and lets the event through.
private struct ClickRecorder: NSViewRepresentable {
    let record: (CGPoint) -> Void

    func makeNSView(context: Context) -> RecorderView { RecorderView() }
    func updateNSView(_ view: RecorderView, context: Context) { view.record = record }

    final class RecorderView: NSView {
        var record: ((CGPoint) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                self.record?(CGPoint(x: point.x, y: self.isFlipped ? point.y : self.bounds.height - point.y))
                return event
            }
        }
    }
}

/// Every running download taken together: the share received so far, or nil while a size is still unknown.
struct DownloadProgress: Equatable {
    var fraction: Double?

    var spoken: String {
        fraction.map { "Downloading, \($0.formatted(.percent.precision(.fractionLength(0))))" } ?? "Downloading"
    }
}

/// A thin ring around the Library button while downloads run. It waits for the thrown icon to land (`held`), fills
/// as bytes arrive, spins while the size is unknown, and when the last download ends it closes and blooms out.
struct DownloadRing: View {
    let progress: DownloadProgress?
    let held: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    /// What the ring draws: nil spins.
    @State private var drawn: Double?
    @State private var finishing: Task<Void, Never>?
    @State private var bloom = false

    private static let fill = Animation.spring(duration: 0.45, bounce: 0)
    private static let line = 2.5

    var body: some View {
        ZStack {
            if visible {
                Circle().stroke(.primary.opacity(0.14), lineWidth: Self.line)
                if let drawn {
                    Circle().trim(from: 0, to: max(drawn, 0.04))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else if reduceMotion {
                    Circle().stroke(Color.accentColor.opacity(0.5), lineWidth: Self.line)
                } else {
                    TimelineView(.animation) { context in
                        Circle().trim(from: 0, to: 0.28)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                            .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                    }
                }
            }
        }
        .frame(width: 24, height: 24)
        .scaleEffect(bloom ? 1.18 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: progress, initial: true) { update() }
        .onChange(of: held) { update() }
    }

    private func update() {
        if let progress {
            guard !held else { return }
            finishing?.cancel()
            finishing = nil
            bloom = false
            if !visible {
                // It appears empty and fills from there, rather than popping in part full.
                drawn = progress.fraction.map { _ in 0 }
                withAnimation(.easeOut(duration: 0.2)) { visible = true }
            }
            withAnimation(Self.fill) { drawn = progress.fraction }
        } else if visible, finishing == nil {
            finishing = Task { @MainActor in
                withAnimation(Self.fill) { drawn = 1 }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                // Done: it opens out a little as it goes.
                withAnimation(.easeOut(duration: 0.3)) {
                    visible = false
                    if !reduceMotion { bloom = true }
                }
                try? await Task.sleep(for: .milliseconds(300))
                bloom = false
                finishing = nil
            }
        }
    }
}
