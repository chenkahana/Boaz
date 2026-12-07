# Yad2 map zoom stall: plan (Dec 7, 2026)

Chen, 10:37 AM: on the Yad2 map, fast zoom or pan makes Boaz get stuck. Chrome does not. "It makes the site unusable."
Tool: `Tools/perf/mapstress.py` (workflow `perf-baseline.yml`, input `mapstress_url`). Hosted Mac only. Never Chen's Mac.

## What the evidence says so far

1. Blocking ON freezes, blocking OFF does not (run 47791768770, 47795644865). Same build, setting "Ads and trackers" off: 59 to 60 fps in every mode, no long tasks. On: 31 to 41 fps on zoom, freezes up to 480 ms, one run timed out (page stopped answering).
2. Retry storm. With blocking on, the page sent 119 and 139 requests to api.segment.io during a 10 s zoom run, all failed (blocked by Boaz). With blocking off, about 3 total. A blocked analytics call returns an error, the analytics library queues it and retries, and every new zoom or scroll event adds more. That work runs on the page's main thread.
3. The blocker itself is not the CPU cost. In the trace the browser-side blocker threads were under 50 ms busy in 8 s. The extra work (about 5x) is in the renderer main thread: page JS, message passing, image decode.
4. Test caveat: in those runs the wheel hit the page, not the map (a promo modal covered the page in Chrome and in the blocking-off run, and the wheel landed on the listing in the blocking-on run). So the numbers show the retry storm on scroll, not yet on map zoom. The harness now targets the map element and clears the promo overlay (run 47798648608).

## Candidate causes, ranked

| # | Cause | Evidence | Confirming test |
|---|-------|----------|-----------------|
| 1 | Blocked analytics requests fail with an error, so the page retries without end | 119 to 139 failed segment.io requests per zoom run vs about 3 unblocked | Same harness on the map; per-mode failed-request counts and V8 CPU profile (cpuprofile-*.json) showing the analytics library in the top self time. Then block only segment.io on a copy of the setup and see if the stall returns |
| 2 | Cosmetic CSS or scriptlets injected by Boaz slow the page | Not seen yet; injected once per document, not per zoom | CPU profile: injected scripts or style recalc in the top frames |
| 3 | Per-request cost of the blocker (JSON round trip, one thread, no result cache) | Blocker threads under 50 ms busy; not the bottleneck | Per-request timing around Match in a debug build (build Mac) |
| 4 | Our Chromium build is not optimized like Chrome (no PGO, no thin LTO, not official build) | Config read from Tools/chromium/development.json, not measured | A build with PGO/LTO, compared on the harness. Costs build time on the build Mac |

## Fixes

| Fix | Where | Needs build Mac (Claude)? |
|-----|-------|---------------------------|
| A. When a tracker request made by the page (fetch, XHR, beacon, ping) is blocked, answer immediately with an empty success (204 with matching CORS headers) instead of an error. Nothing leaves the device, so protection is unchanged, but the page thinks it was sent and does not queue retries. | Tools/chromium/host/adblock_url_loader_factory.cc | Yes |
| B. Cache decisions per (URL, type, source site) and skip the engine for requests that can never match (same-origin, images). Replace the JSON round trip with a direct call. | host/adblock_engine.cc, adblock_profile_state.cc, adblock/src/lib.rs | Yes |
| C. Cosmetic hiding always on (Chen's idea). Boaz already injects cosmetic hiding per page. Hiding ad elements does not stop the page's analytics code from calling the network, so it cannot fix a retry storm, and it adds style cost. Keep as is. | n/a | n/a |
| D. Stopgap in the app: a per-site exception for the affected site (uses the existing exception list). Removes protection on that site. | Swift app | No, normal CI. Chen's choice |
| E. PGO/LTO release build | development.json, build pipeline | Yes. Measure first |

## Order

1. Confirm with the fixed harness (run 47798648608): map zoom, failed-request counts, CPU profile. Cheapest, running now.
2. If cause 1 holds: implement fix A, plus B if the profile shows engine cost. Hand to the build Mac. Build, then rerun the harness on that build.
3. Meanwhile, ship nothing that weakens blocking without Chen's word. D is available as a stopgap if he wants it.
4. Measure E only if the profile still shows slow JS after A.

## Pass criteria

Same harness, same window, map element targeted, Chen's URL, 2 rounds:
- Blocking on matches blocking off: zoom, pan, mix, smooth wheel and pinch each within 5 fps of off, no frame over 100 ms more than once per run, no timeouts.
- Failed requests to any one tracker host stay under 10 per zoom run.
- Blocked requests stay blocked: a test page requesting a known tracker URL still gets no network traffic (check with the existing blocking tests).
- Chrome numbers recorded in the same run for reference.


## Update 12:35 PM: map-targeted rerun (run 47798648608)

The first runs did not hit the map (a promo modal covered it, the wheel scrolled the listing). With the map targeted (screenshots before and after differ in every browser), Boaz with blocking ON is the smoothest of the three: pan 49 to 51 fps, zoom 58, smooth wheel 57 to 59. Boaz with blocking OFF: pan 28 to 51, mix 39, 15 to 32 long tasks per run (ads load). Chrome: pan 23 to 35, zoom 44 to 52. The segment.io retry storm (119 to 139) came from scrolling the listing; on map input it is 12 to 14 per 10 s. The page's own map code dominates the CPU profile.

Cause 1 (retry storm) is demoted. Fixes A and B are ON HOLD: no Chromium rebuild until a test shows the blocker is at fault. Not reproduced: Chen's "stuck". Untested: real GPU, Retina, many background tabs, his installed build and profile, a human trackpad. Next test: 9 extra Yad2 tabs open (run 47801778702).

## Prior art (researched Dec 7, 12:59) and what Boaz adopts

Sources: brave.com/blog/improved-ad-blocker-performance (5.7 us per request, 4.6 us with browser URL parsing; engine runs natively in the browser, not as an extension);
github.com/brave/adblock-rust README (single-thread feature is recommended: one engine on one thread; Send+Sync mode is slower) and issue 390 (concurrent use needs thread-local token buffers and a concurrent cache, still open);
github.com/brave/brave-browser/issues/50463 (Brave's own regression came from cosmetic cache build and lookup, not network matching; fixed by cheaper flat maps);
github.com/brave/adblock-rust/issues/152 (generic class/id rules are injected only for classes and ids seen on the page, found with a MutationObserver; only complex generic and site rules are injected up front);
github.com/brave/brave-core cosmetic_filters_js_handler.cc (batched polling: first-poll delay and switch-to-polling threshold); github.com/gorhill/uBlock commit 08261e3 (DOM surveyor spreads work over time, built from a "monstrous DOM" test page).

| Technique | Others | Boaz today | Adopt |
|---|---|---|---|
| Engine on one background sequence, never main thread | Brave: dedicated task runner; adblock-rust recommends one thread | Same (one ThreadPool runner) | Keep. Same design as Brave |
| Cheap per-request call (microseconds) | Brave 5 us | JSON round trip into Rust per request (extra copy + parse) | Adopt: pass URL and context as plain bytes/struct, no JSON (rebuild) |
| Burst safety | Brave: queue; batch not needed at 5 us | Queue, no cache | Measure first (burst numbers pending); add a small host+type decision cache only if 1000-burst wait is visible (rebuild) |
| Generic cosmetic rules by page class/id | Brave, uBO: inject only rules whose class/id exists on the page | Boaz injects one stylesheet up to 1 MB for every page | Adopt if audit shows large generic CSS: inject site rules + complex generic only (rebuild) |
| Batched, time-sliced DOM survey | uBO, Brave | None (no observer) | Do NOT add an observer unless the audit shows ads that need it. Current design pays zero per-mutation cost |
| Answer blocked tracker calls instantly | Not found in Brave/uBO docs | Blocked call errors, page retries | Test-first (Fix A), on hold: not reproduced on the map |
