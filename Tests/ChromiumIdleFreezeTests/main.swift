// Compiled with the production switch-driven freeze policy, without a Chromium host.
func check(_ condition: Bool, _ message: String) {
    if !condition { fatalError(message) }
}

let firstView: Set<String> = ["original", "split"]
let cachedView: Set<String> = ["cached", "split"]
check(ChromiumIdleFreeze.needsPass(previous: firstView, current: cachedView), "switching to a cached tab reruns freezing")
check(!ChromiumIdleFreeze.needsPass(previous: firstView, current: firstView), "no view change needs no pass")
check(ChromiumIdleFreeze.needsPass(previous: firstView, current: ["original"]), "closing a split reruns freezing")
check(ChromiumIdleFreeze.needsPass(previous: ["original"], current: firstView), "opening a cached page in a split reruns freezing")

// Returning to a cached frozen page thaws it: after the switch the live count is one over budget.
// The oldest candidate is busy and refuses to freeze. Keep both visible pages and freeze one eligible replacement.
var frozen: Set<String> = ["already-frozen"]
var attempts: [String] = []
let recency = ["busy", "original", "already-frozen", "next", "split", "cached"]
ChromiumIdleFreeze.apply(recency: recency, liveCount: 11, limit: 10, inView: cachedView) { id in
    attempts.append(id)
    return id != "busy" && frozen.insert(id).inserted
}
check(attempts == ["busy", "original"], "skip busy pages and stop after the budget is restored")
check(frozen == ["already-frozen", "original"], "record only a successful freeze for the existing pressure policy")

// The switch path is freeze-only: it doesn't submit closes or count existing frozen pages as new capacity.
// At the live limit, even with many retained pages, no freeze or other operation is requested.
attempts.removeAll()
ChromiumIdleFreeze.apply(recency: recency, liveCount: 10, limit: 10, inView: cachedView) { id in
    attempts.append(id)
    return true
}
check(attempts.isEmpty, "a view switch must not act when the live limit is met")

attempts.removeAll()
ChromiumIdleFreeze.apply(recency: ["cached", "split", "busy", "next"], liveCount: 12, limit: 10, inView: cachedView) { id in
    attempts.append(id)
    return false
}
check(attempts == ["busy", "next"], "do not try to freeze either pane of a split, even above the limit")
print("ChromiumIdleFreeze: all checks passed")
