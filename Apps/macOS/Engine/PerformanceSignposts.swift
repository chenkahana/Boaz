import Foundation
import os

/// Signpost intervals for what docs/performance.md measures, in Instruments and in `PerformanceUITests`.
/// Each runs from the action until the main thread has nothing left to draw for it.
enum PerformanceSignposts {
    private static let signposter = OSSignposter(subsystem: "com.chenkahana.boaz", category: "Performance")

    /// Starts `name` now and ends it the next time the main run loop is about to sleep, after SwiftUI and Core
    /// Animation have committed the change (their run loop observers come before the last one). Call it before the
    /// change it times.
    static func untilDrawn(_ name: StaticString) {
        guard signposter.isEnabled else { return }
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                          CFIndex.max) { _, _ in
            signposter.endInterval(name, interval)
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}
