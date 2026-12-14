#if BOAZ_CHROMIUM
import AppKit
import SwiftUI

@MainActor
struct ChromiumHistoryButton: NSViewRepresentable {
    let adapter: ChromiumEnginePageAdapter
    let forward: Bool
    let hint: String
    let onError: (String) -> Void
    /// Runs after a step or a history-menu jump the engine accepted.
    var onNavigated: () -> Void = {}

    /// Back or forward: dims and goes down as the button is pressed, steps on release, and holds for the page's
    /// history. Its own mouse tracking instead of a press recognizer, which held every click back until release.
    final class PressButton: NSButton {
        static let holdDuration: TimeInterval = 0.45
        private var hovering = false { didSet { refreshFill() } }
        private var pressed = false { didSet { refreshFill() } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            wantsLayer = true
            layer?.cornerRadius = Radius.icon
            layer?.cornerCurve = .continuous
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp,
                                                                   .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isEnabled: Bool {
            didSet { if !isEnabled { hovering = false; pressed = false } }
        }

        override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
        override func mouseExited(with event: NSEvent) { hovering = false }

        override func mouseDown(with event: NSEvent) {
            // Control-click is the history menu, as before.
            guard isEnabled, let window, !event.modifierFlags.contains(.control) else {
                super.mouseDown(with: event); return
            }
            pressed = true
            defer { pressed = false }
            let deadline = Date(timeIntervalSinceNow: Self.holdDuration)
            while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: deadline,
                                              inMode: .eventTracking, dequeue: true) {
                let inside = bounds.contains(convert(next.locationInWindow, from: nil))
                if next.type == .leftMouseUp {
                    if inside { sendAction(action, to: target) }
                    return
                }
                pressed = inside
            }
            // Held past the deadline: the page's history, unless the pointer was dragged off the button.
            guard pressed else { return }
            pressed = false
            menu?.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
        }

        private func refreshFill() {
            let alpha: CGFloat = pressed ? 0.2 : hovering ? 0.12 : 0
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    final class Coordinator: NSObject, NSMenuDelegate {
        var control: ChromiumHistoryButton
        private var menuAdapter: ChromiumEnginePageAdapter?
        init(_ control: ChromiumHistoryButton) { self.control = control }

        @objc func clicked(_ button: NSButton) {
            do {
                if control.forward { try control.adapter.goForward() } else { try control.adapter.goBack() }
                control.onNavigated()
            } catch { control.onError("Navigation failed: \(error.localizedDescription)") }
        }
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menuAdapter = control.adapter
            do {
                let entries = try control.adapter.historySnapshot()
                    .filter { control.forward ? $0.offset > 0 : $0.offset < 0 }
                    .sorted { abs(Int64($0.offset)) < abs(Int64($1.offset)) }
                for entry in entries {
                    let item = NSMenuItem(title: entry.title.isEmpty ? entry.url : entry.title,
                                          action: #selector(selectEntry(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = NSNumber(value: entry.id)
                    item.toolTip = entry.url
                    menu.addItem(item)
                }
                if entries.isEmpty {
                    let empty = NSMenuItem(title: "No history", action: nil, keyEquivalent: "")
                    empty.isEnabled = false
                    menu.addItem(empty)
                }
            } catch {
                control.onError("Could not read page history: \(error.localizedDescription)")
                let item = NSMenuItem(title: "History unavailable", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        @objc func selectEntry(_ item: NSMenuItem) {
            guard let id = item.representedObject as? NSNumber, let adapter = menuAdapter else { return }
            let entryID = id.int32Value
            let report = control.onError, navigated = control.onNavigated
            DispatchQueue.main.async {
                do { try adapter.gotoStableEntry(entryID); navigated() }
                catch { report("Could not open history entry: \(error.localizedDescription)") }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> PressButton {
        let button = PressButton(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        button.target = context.coordinator
        button.action = #selector(Coordinator.clicked(_:))
        let menu = NSMenu(title: "Page history")
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        button.menu = menu
        return button
    }
    func updateNSView(_ button: PressButton, context: Context) {
        context.coordinator.control = self
        let enabled = adapter.state.lifecycle == .active &&
            (forward ? adapter.state.canGoForward : adapter.state.canGoBack)
        // Bold and full ink while there's somewhere to go; light and faint when there isn't.
        let size = ChromeType(base: context.environment.sidebarTextSize).scaled(13)
        button.image = NSImage(systemSymbolName: forward ? "chevron.right" : "chevron.left",
                               accessibilityDescription: hint)?
            .withSymbolConfiguration(.init(pointSize: size, weight: enabled ? .bold : .regular))
        button.contentTintColor = enabled ? .labelColor : .tertiaryLabelColor
        button.toolTip = hint + " — Hold or Control-click for history"
        button.setAccessibilityLabel(hint)
        button.isEnabled = enabled
        button.setFrameSize(NSSize(width: 26, height: 26))
    }
    static func dismantleNSView(_ button: PressButton, coordinator: Coordinator) {
        button.target = nil
        button.menu?.delegate = nil
        button.menu = nil
    }
}
#endif
