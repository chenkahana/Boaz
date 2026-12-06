import Darwin
import Foundation

/// Launch timing for the perf harness (EDI-89). With `BOAZ_LAUNCH_TRACE` set to a file path, each `mark` appends
/// "<milliseconds since the process started> <name>" there. Without it every call returns at once and nothing is written.
enum LaunchTrace {
    private static let path = ProcessInfo.processInfo.environment["BOAZ_LAUNCH_TRACE"]

    static func mark(_ name: String) {
        guard let path else { return }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let start = info.kp_proc.p_starttime
        let startSeconds = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        let ms = Int((Date().timeIntervalSince1970 - startSeconds) * 1000)
        let line = "\(ms) \(name)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
        }
    }
}
