#if targetEnvironment(simulator)
import Foundation
import SwiftUI
import UIKit
import os

/// CI-only probe. Logs when a tiny subview in the actual Boaz root window
/// receives its first rendering callback. This is not a compositor present callback.
struct EDI88FirstRenderProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.contentMode = .redraw
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {}

    final class Probe: UIView {
        private var emitted = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsDisplay() }
        }

        override func draw(_ rect: CGRect) {
            super.draw(rect)
            guard !emitted, let window, !window.isHidden, !bounds.isEmpty,
                  let context = UIGraphicsGetCurrentContext() else { return }
            emitted = true
            let wall = Date().timeIntervalSince1970
            let pid = ProcessInfo.processInfo.processIdentifier
            context.setFillColor(UIColor.black.withAlphaComponent(0.02).cgColor)
            context.fill(rect)
            let message = "root-view-first-draw pid=\(pid) wall=\(wall)"
            Logger(subsystem: "com.chenkahana.boaz.edi88", category: "FirstRender")
                .notice("\(message, privacy: .public)")
            // Mirror the identical timestamp so capture is not dependent on unified-log retention.
            if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let record = ["event": "root-view-first-draw", "pid": String(pid), "wall": String(wall)]
                if let data = try? JSONSerialization.data(withJSONObject: record) {
                    try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
                    try? data.write(to: documents.appendingPathComponent("edi88-first-render.json"), options: .atomic)
                }
            }
        }
    }
}
#endif
