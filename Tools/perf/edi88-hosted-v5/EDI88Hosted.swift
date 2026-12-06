#if targetEnvironment(simulator)
import Foundation
import Darwin

@MainActor
enum EDI88Hosted {
    static func run(_ model: AppModel) async {
        let paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        guard let dir = paths.first else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cmd = dir.appendingPathComponent("edi88-command.txt")
        let log = dir.appendingPathComponent("edi88-model.jsonl")
        func record(_ event: String, _ token: String = "", _ t0: UInt64 = 0) {
            let fields: [String: Any] = [
                "event": event, "token": token, "wall": Date().timeIntervalSince1970,
                "pid": ProcessInfo.processInfo.processIdentifier,
                "active": model.activeTab?.url?.absoluteString ?? "",
                "activeID": model.activeTabID ?? "",
                "tabs": model.phoneTabs.compactMap { $0.url?.absoluteString },
                "elapsed_ms": t0 == 0 ? 0 : Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            ]
            guard var data = try? JSONSerialization.data(withJSONObject: fields) else { return }
            data.append(10)
            if !FileManager.default.fileExists(atPath: log.path) {
                FileManager.default.createFile(atPath: log.path, contents: nil)
            }
            guard let fd = try? FileHandle(forWritingTo: log) else { return }
            defer { try? fd.close() }
            _ = try? fd.seekToEnd()
            try? fd.write(contentsOf: data)
        }
        let deadline = Date().addingTimeInterval(150)
        while !model.hasLibrary && !Task.isCancelled && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard model.hasLibrary && !Task.isCancelled else { record("library-not-ready"); return }
        model.showOnboarding = false
        record("library-ready")
        var last = ""
        while !Task.isCancelled {
            if let raw = try? String(contentsOf: cmd, encoding: .utf8), raw != last {
                last = raw
                let parts = raw.split(separator: "\n", maxSplits: 1)
                if parts.count == 2, let url = URL(string: String(parts[1])), url.host == "127.0.0.1", url.port == 18788 {
                    let token = String(parts[0])
                    let start = DispatchTime.now().uptimeNanoseconds
                    record("before-select", token, start)
                    DeepLink.handle(url, model: model)
                    record("selected", token, start)
                    try? await Task.sleep(for: .milliseconds(220))
                    record("settled", token, start)
                }
            }
            try? await Task.sleep(for: .milliseconds(180))
        }
    }
}
#endif
