/// The switch-driven pass can freeze eligible Chromium pages, oldest first, but cannot close them.
/// Successfully frozen pages join the existing memory-pressure policy.
@MainActor enum ChromiumIdleFreeze {
    static func needsPass(previous: Set<String>, current: Set<String>) -> Bool {
        !previous.isSubset(of: current)
    }

    static func apply(recency: [String], liveCount: Int, limit: Int, inView: Set<String>,
                      tryFreeze: (String) -> Bool) {
        var live = liveCount
        for id in recency where !inView.contains(id) {
            guard live > limit else { return }
            if tryFreeze(id) { live -= 1 }
        }
    }
}
