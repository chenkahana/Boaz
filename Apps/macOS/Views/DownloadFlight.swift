import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A download that just started: its file icon is tossed from where the user clicked into the sidebar's Library
/// button, which bounces as it lands.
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

/// Lies over the whole window, under nothing it could steal a click from.
struct DownloadFlightLayer: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ClickRecorder { browser.lastClick = ($0, .now) }
                ForEach(browser.downloadFlights) { flight in
                    FlyingDownload(filename: flight.filename,
                                   from: flight.origin ?? CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2),
                                   to: destination(in: proxy.size), reduceMotion: reduceMotion) {
                        browser.downloadArrivals += 1
                    } finished: {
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
    private func destination(in size: CGSize) -> CGPoint {
        if let frame = browser.libraryButtonFrame,
           CGRect(origin: .zero, size: size).contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        return CGPoint(x: SidebarRail.width / 2, y: size.height - 26)
    }
}

/// The file's icon: it pops in under the pointer, then arcs up and over into the button, shrinking as it goes.
private struct FlyingDownload: View {
    let filename: String
    let from: CGPoint
    let to: CGPoint
    let reduceMotion: Bool
    let landed: () -> Void
    let finished: () -> Void
    @State private var progress = 0.0
    @State private var pickup = 0.6
    @State private var opacity = 0.0

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data))
            .resizable()
            .frame(width: 48, height: 48)
            .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
            .scaleEffect(pickup)
            .opacity(opacity)
            .modifier(Toss(progress: progress, from: from, control: control, to: to))
            .task { await fly() }
    }

    /// Above the higher end, so the path rises before it falls: a throw, not a slide.
    private var control: CGPoint {
        let lift = min(max(hypot(to.x - from.x, to.y - from.y) * 0.3, 60), 200)
        return CGPoint(x: (from.x + to.x) / 2, y: max(min(from.y, to.y) - lift, 24))
    }

    private func fly() async {
        guard !reduceMotion else { landed(); finished(); return }
        withAnimation(.spring(duration: 0.3, bounce: 0.35)) { pickup = 1 }
        withAnimation(.easeOut(duration: 0.1)) { opacity = 1 }
        try? await Task.sleep(for: .milliseconds(120))
        let distance = hypot(to.x - from.x, to.y - from.y)
        let duration = 0.55 + min(distance, 1200) / 1200 * 0.25
        withAnimation(.spring(duration: duration, bounce: 0)) { progress = 1 }
        // The spring's tail would leave it hovering on the button: it is in by three quarters of the way.
        try? await Task.sleep(for: .seconds(duration * 0.75))
        landed()
        await withCheckedContinuation { done in
            withAnimation(.easeOut(duration: 0.12)) { opacity = 0 } completion: { done.resume() }
        }
        finished()
    }
}

/// Moves its content along a quadratic Bézier from `from` through `control`'s pull to `to`, shrinking it to a third.
private struct Toss: ViewModifier, Animatable {
    var progress: Double
    let from: CGPoint
    let control: CGPoint
    let to: CGPoint

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = progress, q = 1 - progress
        content
            .scaleEffect(1 - 0.65 * p)
            .position(x: q * q * from.x + 2 * q * p * control.x + p * p * to.x,
                      y: q * q * from.y + 2 * q * p * control.y + p * p * to.y)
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
