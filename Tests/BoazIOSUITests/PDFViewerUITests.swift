import Darwin
import Foundation
import UIKit
import XCTest

/// PDFs on iPhone open in Boaz's viewer with Save, Share and Print (a normal link and a `blob:` address a page
/// builds in script), not in WebKit's bare in-page viewer. Real touches in the iOS Simulator against a page this
/// test serves on 127.0.0.1.
final class PDFViewerUITests: XCTestCase {
    private var server: RoutedPage!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for page in 1...2 {
                context.beginPage()
                ("Boaz test PDF, page \(page) of 2" as NSString).draw(at: CGPoint(x: 72, y: 72),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }
        let html = """
            <!doctype html><html><head><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>
            <title>PDF test page</title></head><body style='font:24px sans-serif;margin:24px'>
            <p><a href='/doc.pdf'>Open PDF link</a></p>
            <p><button style='font-size:24px' onclick="document.getElementById('log').textContent='clicked';fetch('/doc.pdf').then(r=>r.blob()).then(b=>{document.getElementById('log').textContent='blob '+b.type+' '+b.size;var U=URL.createObjectURL?URL:window.webkitURL;document.getElementById('log').textContent+=' diag:'+typeof URL.createObjectURL+'/'+typeof (window.webkitURL&&webkitURL.createObjectURL)+'/'+location.protocol+'/'+window.isSecureContext;location.href=U.createObjectURL(b)}).catch(e=>{document.getElementById('log').textContent='error '+e})">Open blob PDF</button></p>
            <p id=log>idle</p>
            </body></html>
            """
        server = RoutedPage(routes: ["/": ("text/html; charset=utf-8", Data(html.utf8)),
                                     "/doc.pdf": ("application/pdf", pdf)])
        try server.start()
        app = XCUIApplication()
        app.launchArguments = ["-BoazUITest", "YES", "-BoazUITestOpen", "http://127.0.0.1:\(server.port)/"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        server?.stop()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func settle(_ seconds: TimeInterval = 1.5) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func exerciseViewer(_ label: String) {
        let save = app.buttons["Save PDF"]
        let opened = save.waitForExistence(timeout: 30)
        if !opened { attach("\(label) 0 viewer did not open") }
        XCTAssertTrue(opened, "\(label): Boaz's PDF viewer never opened")
        XCTAssertTrue(app.buttons["Share PDF"].exists, "\(label): no Share")
        XCTAssertTrue(app.buttons["Print PDF"].exists, "\(label): no Print")
        settle(2)
        attach("\(label) 1 viewer with Save Share Print")

        app.buttons["Print PDF"].tap()
        settle(3)
        attach("\(label) 2 print preview")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 5) { cancel.tap() }
        settle()

        app.buttons["Share PDF"].tap()
        settle(3)
        attach("\(label) 3 share sheet")
        app.tap()
        settle(2)
        if app.buttons["Close"].firstMatch.exists, !app.buttons["Save PDF"].exists { app.buttons["Close"].firstMatch.tap() }
        settle()

        if app.buttons["Save PDF"].exists {
            app.buttons["Save PDF"].tap()
            settle(3)
            attach("\(label) 4 save to Files")
            let cancelSave = app.buttons["Cancel"].firstMatch
            if cancelSave.exists { cancelSave.tap() }
            settle()
        }
        let close = app.buttons["Close"].firstMatch
        if close.exists { close.tap() }
        settle()
    }

    func testLinkedPDFOpensInViewer() throws {
        let link = app.links["Open PDF link"]
        XCTAssertTrue(link.waitForExistence(timeout: 60), "The test page never loaded")
        link.tap()
        exerciseViewer("link")
    }

    func testBlobPDFOpensInViewer() throws {
        let button = app.webViews.buttons["Open blob PDF"]
        XCTAssertTrue(button.waitForExistence(timeout: 60), "The test page never loaded")
        button.tap()
        for second in 1...6 { settle(1); attach("blob 0\(second) after tap") }
        exerciseViewer("blob")
    }
}

/// A tiny server on 127.0.0.1 (an IP address, so App Transport Security doesn't apply) for a few fixed routes.
final class RoutedPage: @unchecked Sendable {
    private let routes: [String: (type: String, body: Data)]
    private var listenFD: Int32 = -1
    private(set) var port: UInt16 = 0

    init(routes: [String: (String, Data)]) {
        self.routes = routes.mapValues { (type: $0.0, body: $0.1) }
    }

    func stop() {
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
    }

    func start() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "RoutedPage", code: 1) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { throw NSError(domain: "RoutedPage", code: 2) }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: actual.sin_port)
        listenFD = fd
        let routes = self.routes
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread {
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    let n = read(client, &buffer, buffer.count)
                    let request = String(decoding: buffer.prefix(max(n, 0)), as: UTF8.self)
                    let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                    let route = routes[path] ?? routes["/"]!
                    var out = Data("HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n".utf8)
                    out.append(route.body)
                    out.withUnsafeBytes { raw in
                        var sent = 0
                        while sent < out.count {
                            let w = write(client, raw.baseAddress! + sent, out.count - sent)
                            if w <= 0 { break }
                            sent += w
                        }
                    }
                    close(client)
                }
            }
        }
    }
}
