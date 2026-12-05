#!/usr/bin/env swift
// Tools/perf/window-wait.swift — "window drawn" timing for perf.py's launch row (docs/qa.md §4).
//
// Polls the window server for an on-screen, layer-0 window owned by `pid` every 10 ms and prints the elapsed
// seconds since this process started once one appears. Needs no Screen Recording or Accessibility permission:
// `CGWindowListCopyWindowInfo` only reports window existence/geometry, not window contents.
//
// Pass --ax-main for Chromium UI automation readiness, separate from the draw-time metric.
// That mode requires Accessibility permission and the stable AX identifier of the native main window.
// Usage: swift Tools/perf/window-wait.swift <pid> [timeoutSeconds] [--ax-main]
// Exit 0 and a float on stdout when a window appears; exit 1 on timeout; exit 2 on bad arguments.

import ApplicationServices
import CoreGraphics
import Foundation

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let wantsAXMain = arguments.last == "--ax-main"
let positional = wantsAXMain ? Array(arguments.dropLast()) : arguments
guard (1...2).contains(positional.count), let targetPID = Int32(positional[0]), targetPID > 0 else {
    fail("usage: window-wait.swift <pid> [timeoutSeconds] [--ax-main]", code: 2)
}
let timeout = positional.count == 2 ? Double(positional[1]) : 30
guard let timeout, timeout.isFinite, timeout > 0 else {
    fail("window-wait: timeout must be finite and positive", code: 2)
}
if wantsAXMain && !AXIsProcessTrusted() {
    fail("window-wait: AX readiness needs existing Accessibility permission", code: 3)
}

func hasOnScreenWindow(forPID pid: Int32) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: AnyObject]] else {
        return false
    }
    for window in list {
        guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid else { continue }
        guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
        return true
    }
    return false
}

var lastAXStatus: AXError?
let targetApp = wantsAXMain ? AXUIElementCreateApplication(targetPID) : nil
if let targetApp { AXUIElementSetMessagingTimeout(targetApp, Float(min(0.5, timeout))) }

func hasAXMainWindow(in app: AXUIElement) -> Bool {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    lastAXStatus = status
    guard status == .success, let windows = value as? [AXUIElement] else { return false }
    return windows.contains { window in
        var identifier: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXIdentifierAttribute as CFString, &identifier) == .success,
              identifier as? String == "window.browser" else { return false }
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .success
            && role as? String == kAXWindowRole
    }
}

let start = ProcessInfo.processInfo.systemUptime
while ProcessInfo.processInfo.systemUptime - start < timeout {
    let ready = targetApp.map { hasAXMainWindow(in: $0) } ?? hasOnScreenWindow(forPID: targetPID)
    if ready {
        print(ProcessInfo.processInfo.systemUptime - start)
        exit(0)
    }
    usleep(wantsAXMain ? 100_000 : 10_000)
}
let detail = wantsAXMain ? " for AX window.browser (last AXWindows status: \(lastAXStatus?.rawValue ?? 0))" : ""
fail("window-wait: timed out after \(timeout)s waiting for pid \(targetPID)\(detail)", code: 1)
