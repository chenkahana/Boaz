import Darwin
import Foundation

#if arch(arm64)
/// What the main thread does while a burst of links opens (#334), for `Tools/perf/bench.py`. Off unless the app is
/// launched with `-BoazMainSamples <file>`. From the first link on, a thread of its own takes the main thread's stack
/// about every millisecond, for `length`, then writes the addresses; the benchmark names them while the app still runs.
enum MainThreadSamples {
    private static let path = UserDefaults.standard.string(forKey: "BoazMainSamples")
    private static var started = false
    nonisolated private static let length = 2500.0
    nonisolated private static let deepest = 192
    nonisolated private static let most = 4000

    static func start() {
        guard let path, !started else { return }
        started = true
        let main = mach_thread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
        let bottom = top - UInt(pthread_get_stacksize_np(pthread_self()))
        let thread = Thread { sample(main, stack: bottom..<top, into: path) }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    nonisolated private static func sample(_ main: thread_act_t, stack: Range<UInt>, into path: String) {
        // Everything is allocated first: the stopped thread may hold the allocator's lock.
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: most * deepest)
        let depths = UnsafeMutablePointer<Int>.allocate(capacity: most)
        let times = UnsafeMutablePointer<Double>.allocate(capacity: most)
        let state = UnsafeMutablePointer<arm_thread_state64_t>.allocate(capacity: 1)
        let size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let began = Date().timeIntervalSince1970 * 1000
        var taken = 0
        while taken < most {
            let now = Date().timeIntervalSince1970 * 1000
            guard now - began < length else { break }
            var count = size
            var depth = 0
            let into = frames + taken * deepest
            guard thread_suspend(main) == KERN_SUCCESS else { break }
            let result = state.withMemoryRebound(to: natural_t.self, capacity: Int(size)) {
                thread_get_state(main, ARM_THREAD_STATE64, $0, &count)
            }
            if result == KERN_SUCCESS {
                into[0] = UInt(state.pointee.__pc)
                depth = 1
                var frame = UInt(state.pointee.__fp)
                while depth < deepest, frame % 8 == 0, frame >= stack.lowerBound, frame + 16 <= stack.upperBound,
                      let record = UnsafePointer<UInt>(bitPattern: frame) {
                    // Without the pointer's signature.
                    let back = record[1] & 0x0000_7FFF_FFFF_FFFF
                    guard back != 0 else { break }
                    into[depth] = back
                    depth += 1
                    guard record[0] > frame else { break }
                    frame = record[0]
                }
            }
            thread_resume(main)
            times[taken] = now
            depths[taken] = depth
            taken += 1
            usleep(800)
        }
        var text = ""
        for one in 0..<taken {
            text += String(format: "%.1f", times[one])
            for frame in 0..<depths[one] { text += " " + String(frames[one * deepest + frame], radix: 16) }
            text += "\n"
        }
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
#else
enum MainThreadSamples { static func start() {} }
#endif
