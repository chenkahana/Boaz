import AppKit
import ImageIO
import SwiftUI

// Mount the production representable in a disposable native window. No browser profile is opened.
@MainActor
func verifyAddressFocus(in directory: URL) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 220),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Boaz address field focus test"
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
    window.contentView = content
    let field = ChromiumAddressTextField()
    let hosted = NSHostingView(rootView: ChromiumAddressField(field: field, text: .constant("boaz.example"),
        placeholder: "Search or enter address", moveUp: {}, moveDown: {}, submit: {}, cancel: {}).frame(height: 56))
    hosted.frame = NSRect(x: 40, y: 108, width: 440, height: 56)
    content.addSubview(hosted)
    let next = NSTextField(string: "Next text field")
    next.isEditable = true
    next.isSelectable = true
    next.frame = NSRect(x: 40, y: 50, width: 120, height: 28)
    content.addSubview(next)
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
    func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.45)) }
    let activationDeadline = Date().addingTimeInterval(10)
    while !app.isActive || !window.isKeyWindow {
        precondition(Date() < activationDeadline, "Fixture did not become the active app and key window")
        window.makeKeyAndOrderFront(nil)
        settle()
    }
    settle()
    precondition(field.window === window, "Production address field did not mount")
    precondition(field.focusRingType == .exterior, "The native focus ring was disabled")
    precondition(!field.focusRingMaskBounds.isEmpty && field.focusRingMaskBounds.contains(field.bounds))
    window.autorecalculatesKeyViewLoop = false
    field.nextKeyView = next
    next.nextKeyView = field

    func capture(_ name: String) throws -> URL {
        settle()
        precondition(app.isActive && window.isKeyWindow, "Fixture lost foreground before \(name)")
        let file = directory.appendingPathComponent(name + ".png")
        let request = directory.appendingPathComponent(name + ".request")
        try "\(window.windowNumber)\n".write(to: request, atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: file.path) {
            precondition(Date() < deadline, "Runner shell did not capture \(name)")
            settle()
        }
        precondition(app.isActive && window.isKeyWindow, "Fixture lost foreground while capturing \(name)")
        return file
    }

    // Sample above the editor, outside the text and caret. The focus ring itself must change visible pixels.
    func ringPixels(in file: URL) -> [UInt8] {
        let source = CGImageSourceCreateWithURL(file as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let sx = CGFloat(image.width) / window.frame.width
        let sy = CGFloat(image.height) / window.frame.height
        let box = field.convert(field.bounds, to: nil)
        let strip = CGRect(x: (box.minX + 12) * sx,
                           y: (window.frame.height - box.maxY - 7) * sy,
                           width: (box.width - 24) * sx, height: 6 * sy).integral
        let crop = image.cropping(to: strip)!
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: crop.width, height: crop.height,
                                    bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return pixels
    }

    for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        window.appearance = NSAppearance(named: appearance)
        window.selectKeyView(following: field)
        settle()
        precondition(field.currentEditor() == nil, "Address field retained focus after keyboard traversal")
        let unfocused = try capture("\(name)-unfocused")
        window.selectKeyView(following: next)
        settle()
        precondition(field.currentEditor() != nil && window.firstResponder === field.currentEditor(),
                     "Keyboard traversal did not put the AppKit editor in focus")
        let focused = try capture("\(name)-focused")
        let changed = zip(ringPixels(in: unfocused), ringPixels(in: focused)).reduce(0) {
            $0 + (abs(Int($1.0) - Int($1.1)) >= 12 ? 1 : 0)
        }
        precondition(changed >= 60, "Native focus did not draw a visible outline in \(name) appearance")
        print("\(name): \(changed) channel values changed around the editor, outside its text frame")
    }
    window.close()
    try "PASS\n".write(to: directory.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
    print("Production Chromium address field gets and relinquishes keyboard focus in light and dark AppKit windows.")
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try MainActor.assumeIsolated { try verifyAddressFocus(in: directory) }
