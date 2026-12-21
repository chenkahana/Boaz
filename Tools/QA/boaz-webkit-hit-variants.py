"""One-off macOS QA source variants; never run from master or against installed Boaz."""
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1]).resolve(strict=True)
variant = sys.argv[2]
original = '91369441a7118acd16fa1a944327eee95e8b1151'
before = '86dbae5a59d21db96c4c7e7a716b8d4dc33a3857'
assert subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip() == original
assert variant in ('control', 'without-window-decoration', 'without-footer-progress', 'without-button-catch')


def replace(path, old, new):
    file = root / path
    source = file.read_text()
    assert source.count(old) == 1, path
    file.write_text(source.replace(old, new))


window = 'Apps/macOS/Views/BrowserWindow.swift'
sidebar = 'Apps/macOS/Views/Sidebar.swift'
delegate = 'Apps/macOS/BoazMacApp.swift'
if variant == 'without-window-decoration':
    replace(window, '        .coordinateSpace(.named(DownloadFlight.space))\n        .overlay { DownloadFlightLayer() }\n', '')
elif variant == 'without-footer-progress':
    # This is the only change in Sidebar.swift between the historical good control and #303.
    (root / sidebar).write_bytes(subprocess.check_output(['git', 'show', f'{before}:{sidebar}'], cwd=root))
elif variant == 'without-button-catch':
    replace(window, '                .modifier(BasketCatch(trigger: bounce, tilt: tilt))\n', '')

witness = r'''
        // Only the two companion pointer probes request this passive in-app witness. Stock tests use no monitor.
        if UITestMode.isActive && ProcessInfo.processInfo.environment["BOAZ_HIT_AUDIT"] == "1" {
            _ = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                MainActor.assumeIsolated {
                    let witness = Logger(subsystem: "com.chenkahana.boaz.uitest", category: "SidebarHitWitness")
                    if let window = event.window, let view = window.contentView, let superview = view.superview {
                        let appKitPoint = superview.convert(event.locationInWindow, from: nil)
                        let appKitHit = view.hitTest(appKitPoint).map { String(describing: type(of: $0)) } ?? "nil"
                        let screen = window.convertPoint(toScreen: event.locationInWindow)
                        let target = view.accessibilityHitTest(screen)
                        let axHit = target.map { String(describing: type(of: $0)) } ?? "nil"
                        let ax = target as? any NSAccessibilityProtocol
                        let role = ax?.accessibilityRole()?.rawValue ?? "unknown"
                        let title = ax?.accessibilityLabel() ?? ax?.accessibilityTitle() ?? "unknown"
                        let report = "type=\(event.type.rawValue) window=\(window.windowNumber) inWindow=\(event.locationInWindow) "
                            + "screen=\(screen) AppKit=\(appKitHit) AXClass=\(axHit) AXRole=\(role) AXLabel=\(title)"
                        witness.notice("\(report, privacy: .public)")
                    }
                }
                return event
            }
        }
'''
replace(delegate, '        LinkDownloadMenu.install()\n', '        LinkDownloadMenu.install()\n'+witness)
