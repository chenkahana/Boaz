#!/usr/bin/env python3
"""Tools/perf/bench.py: the numbers in docs/performance.md, taken from the shipped Chromium build of Boaz.

Runs a published DMG as perf.py does (a copy under the development identity, in a throwaway HOME) and drives it
through its development-only control socket, so every tab is a real Today tab. `open -a <copy> <url>`, which perf.py's
newtab and tabs rows use, opens Quick Windows instead. `--ui-library` puts another build's libBoazApplicationUI.dylib in
the copy, which compares a branch's interface with the released one on the same engine and machine.

No Accessibility grant and no synthetic input. Stdlib only. Usage:
    python3 Tools/perf/bench.py --dmg-tag v0.5.30 [--ui-library path/to/libBoazApplicationUI.dylib] [--label name]
"""
from __future__ import annotations

import argparse
import json
import shutil
import statistics
import subprocess
import sys
import time
import traceback
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

import perf

COUNTS = (10, 50, 150)
#: Tabs whose pages are loaded and switched between: fewer than the ten pages Boaz keeps running.
RING = 8
FRAME = 0.016
#: Links opened at once in the burst row (#334), at a host Chromium itself takes to be this Mac.
BURST = 150
BURST_HOST = "burst.localhost"
MAP_PAGE = "https://www.yad2.co.il/realestate/map"

PAGE = """<!doctype html><html><head><meta charset="utf-8"><title>Perf {label}</title></head><body>
<h1>Perf page {label}</h1><input name="field">{rows}</body></html>"""
ROWS = "".join(f"<p>Row {i}: a paragraph of ordinary text, so the page has something to lay out.</p>" for i in range(300))

requests: Counter = Counter()


class CountingHandler(perf.PageHandler):
    """Counts who asked for each page: the tab (Chromium sends Fetch Metadata) or the app itself."""

    def do_GET(self):  # noqa: N802
        navigation = self.headers.get("Sec-Fetch-Mode") == "navigate"
        requests[(self.path, "tab" if navigation else "app")] += 1
        if self.path == "/favicon.ico":
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = PAGE.format(label=self.path.strip("/"), rows=ROWS).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def start(app: Path, home: Path, *arguments: str, env: dict | None = None) -> int:
    pairs = {"HOME": home, "CFFIXED_USER_HOME": home, **(env or {})}
    flags = [part for key, value in pairs.items() for part in ("--env", f"{key}={value}")]
    subprocess.run(["open", "-n", "-a", str(app), *flags, "--args", "--use-mock-keychain", "-onboardingCompleted", "YES",
                    "-ApplePersistenceIgnoreState", "YES", "-SUEnableAutomaticChecks", "NO", *arguments], check=True)
    return perf.wait_for_pid(app)


def ms(seconds: float) -> float:
    return round(seconds * 1000, 1)


def spread(samples: list[float]) -> dict:
    ordered = sorted(samples)
    return {"median": ms(statistics.median(ordered)), "min": ms(ordered[0]), "max": ms(ordered[-1]), "n": len(ordered)}


def ping(control) -> None:
    """One turn of the app's main actor: an unknown command is refused there."""
    try:
        control.call("ping")
    except RuntimeError:
        pass


def settle(control, since: float, quiet: float = 0.25, limit: float = 10) -> tuple[float, float]:
    """Seconds from `since` until the main thread last held a ping for more than a frame, and the longest hold."""
    busy, longest = time.monotonic(), 0.0
    while True:
        asked = time.monotonic()
        ping(control)
        now = time.monotonic()
        longest = max(longest, now - asked)
        if now - asked > FRAME:
            busy = now
        if now - busy > quiet or now - since > limit:
            return busy - since, longest
        time.sleep(0.002)


def cpu(pid: int) -> float:
    """CPU seconds the app process has used, helpers not included."""
    text = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    total = 0.0
    for part in text.split(":"):
        total = total * 60 + float(part)
    return total


WAITS = ("mach_msg", "__psynch_cvwait", "__semwait_signal", "__select", "__workq_kernreturn", "kevent",
         "__ulock_wait", "semaphore_wait_trap", "poll", "__sigsuspend")


def sampled(pid: int, seconds: int, report: Path, during) -> str:
    """What the app's threads did while `during` ran, by `sample`: it starts once the sampler has attached."""
    sampler = subprocess.Popen(["sample", str(pid), str(seconds), "-mayDie", "-file", str(report)],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    for line in sampler.stdout:
        if "Sampling process" in line:
            break
    during()
    sampler.communicate(timeout=120)
    return profile(report.read_text(errors="replace")) if report.exists() else "(no sample)"


def profile(text: str, share: float = 0.02, lines: int = 120) -> str:
    """Milliseconds of work (`sample` takes one sample each) by thread, then the main thread's call tree without its
    waiting, and what Boaz's own functions took with everything they called. A thread is listed once for each
    dispatch queue it ran, so its entries are added up."""
    entries: list[tuple[str, list]] = []
    for line in text.partition("Call graph:")[2].splitlines():
        match = perf._SAMPLE_FRAME.match(line)
        if not match:
            if entries:
                break
            continue
        count, depth, name = int(match["count"]), len(match["indent"]), line[match.end():].strip()
        if name.startswith("Thread_"):
            entries.append((name, []))
        elif entries:
            entries[-1][1].append((depth, count, name))

    threads: Counter = Counter()
    names: dict[str, str] = {}
    main, tree, own = None, [], Counter()
    for name, frames in entries:
        thread = name.split()[0].rstrip(":")
        if "CrBrowserMain" in name or "com.apple.main-thread" in name:
            main = thread
        work = [count for _, count, _ in frames]
        parents: list[int] = []
        above: list[list[int]] = []
        for i, (depth, count, symbol) in enumerate(frames):
            while parents and frames[parents[-1]][0] >= depth:
                parents.pop()
            above.append(list(parents))
            leaf = i + 1 == len(frames) or frames[i + 1][0] <= depth
            if leaf and symbol.startswith(WAITS):
                for j in [*parents, i]:
                    work[j] -= count
            parents.append(i)
        top = min((depth for depth, _, _ in frames), default=0)
        threads[thread] += sum(w for (depth, _, _), w in zip(frames, work) if depth == top)
        if ":" in name or thread not in names:
            names[thread] = name
        if thread == main:
            for i, (depth, _, symbol) in enumerate(frames):
                tree.append((depth, work[i], symbol))
                label = symbol.split("  (in ")[0]
                if "(in libBoaz" in symbol and all(frames[j][2].split("  (in ")[0] != label for j in above[i]):
                    own[label] += work[i]
    out = [f"THREAD {ms:6} ms  {'(main) ' if thread == main else ''}{names[thread][:90]}"
           for thread, ms in threads.most_common(8) if ms and "CrShutdownDetector" not in names[thread]]
    out += [f"BOAZ {ms:6} ms  {label[:170]}" for label, ms in own.most_common(45) if ms > 0]
    least = max(1, threads[main] * share) if main else 1
    out += [f"  {depth:4} {ms:6} ms {symbol[:150]}" for depth, ms, symbol in tree if ms >= least][:lines]
    return "\n".join(out)


def footprint(app: Path) -> dict:
    snapshot = perf.footprint_snapshot(perf.all_boaz_pids(app))
    main = max((p for p in snapshot["per_process"] if "Helper" not in p["name"]),
               key=lambda p: p["footprint_bytes"], default={"footprint_bytes": 0})
    return {"total_mb": round(snapshot["current_bytes"] / 1e6), "app_mb": round(main["footprint_bytes"] / 1e6),
            "processes": len(snapshot["per_process"])}


# MARK: Launch

def launch(app: Path, root: Path, samples: int) -> dict:
    """Process start to first window on screen. Cold drops the disk cache first (`purge`, where sudo needs no password)."""
    window_wait = root / "window-wait"
    subprocess.run(["swiftc", "-O", str(perf.WINDOW_WAIT), "-o", str(window_wait)], check=True)
    home = root / "homes/launch"
    perf.seed_home(home, today_tabs=50)
    result = {}
    for kind in ("cold", "warm"):
        times, phases = [], {}
        # A warm run's first launch only fills the caches.
        for index in range(samples + (kind == "warm")):
            if kind == "cold" and subprocess.run(["sudo", "-n", "purge"], capture_output=True).returncode != 0:
                break
            trace = root / f"launch-{kind}-{index}.txt"
            began = time.monotonic()
            pid = start(app, home, env={"BOAZ_LAUNCH_TRACE": trace})
            waited = subprocess.run([str(window_wait), str(pid), "60"], capture_output=True, text=True)
            elapsed = time.monotonic() - began
            if waited.returncode != 0:
                raise perf.Abort(waited.stderr.strip())
            time.sleep(2)
            perf.quit_app(app, pid)
            if kind == "warm" and index == 0:
                continue
            times.append(elapsed)
            seen = set()
            for line in trace.read_text().splitlines() if trace.exists() else []:
                at, _, name = line.partition(" ")
                if name not in seen:
                    seen.add(name)
                    phases.setdefault(name, []).append(int(at))
        if times:
            result[kind] = spread(times) | {"phases_ms": {n: round(statistics.median(v)) for n, v in phases.items()}}
    return result


# MARK: Tabs

def tabs(app: Path, root: Path, pages: perf.PageServer, count: int, samples: int) -> dict:
    home = root / f"homes/tabs-{count}"
    perf.seed_home(home, today_tabs=count, url_base=f"http://127.0.0.1:{pages.port}/")
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES")
    result: dict = {}
    try:
        control = perf._automation_client().Control(pid)
        control.wait()
        perf.wait_for_automation_record(home)
        time.sleep(5)
        result["memory_restored"] = footprint(app)
        # From the middle, so rows above and below the open tab are in play.
        ring = [f"perf-today-{(count // 2 + i) % count}" for i in range(min(RING, count))]
        for tab in ring:
            control.select(tab)
            time.sleep(1)
        settle(control, time.monotonic())

        reply, settled, held = [], [], []
        for i in range(samples):
            began = time.monotonic()
            control.select(ring[i * 3 % len(ring)])
            reply.append(time.monotonic() - began)
            quiet, longest = settle(control, began)
            settled.append(quiet)
            held.append(max(longest, reply[-1]))
        result["switch"] = {"reply": spread(reply), "settled": spread(settled), "longest_hold": spread(held)}

        # Without pings, which cost the main thread too.
        before = cpu(pid)
        for i in range(samples):
            control.select(ring[i * 3 % len(ring)])
            time.sleep(0.5)
        result["switch"]["cpu_ms_each"] = round((cpu(pid) - before) * 1000 / samples, 1)

        def switching() -> None:
            for i in range(10):
                control.select(ring[i * 3 % len(ring)])
                time.sleep(0.5)
        print(f"PROFILE switching among {count} tabs\n"
              + sampled(pid, 5, root / f"switch-{count}.sample.txt", switching), flush=True)

        opened, titled, settled = [], [], []
        for i in range(6):
            label = f"new-{count}-{i}"
            began = time.monotonic()
            control.open(pages.url(label))
            opened.append(time.monotonic() - began)
            titled.append(perf._wait_for_title(home, f"Perf {label}", began))
            settled.append(settle(control, began)[0])
        result["new_tab"] = {"reply": spread(opened[1:]), "page_title": spread(titled[1:]), "settled": spread(settled[1:])}

        before = cpu(pid)
        time.sleep(10)
        result["idle_cpu_percent"] = round((cpu(pid) - before) * 10, 1)

        print(f"PROFILE idle with {count} tabs\n"
              + sampled(pid, 5, root / f"idle-{count}.sample.txt", lambda: None), flush=True)

        for i in range(count):
            control.select(f"perf-today-{i}")
            time.sleep(0.4)
        time.sleep(10)
        result["memory_all_visited"] = footprint(app)
    finally:
        perf.quit_app(app, pid)
    return result


def burst(app: Path, root: Path, pages: perf.PageServer, samples: int) -> dict:
    """BURST links at once, until every one is in the sidebar and the window answers within a frame again (#334).

    `links` come from the system, as another app's do, and a site rule puts them in the open space (without one, each
    opens a Quick Window). `socket` opens them with the control socket's own command, as #334 was reported: that
    opens tabs one by one and never takes the path of links from other apps."""
    return {route: _burst(app, root, pages, route, samples) for route in ("links", "socket")}


def _burst(app: Path, root: Path, pages: perf.PageServer, route: str, samples: int) -> dict:
    sent, listed, answered, held, behind, lost = [], [], [], [], [], []
    for sample in range(samples):
        home = root / f"homes/burst-{route}-{sample}"
        perf.seed_home(home, today_tabs=1, route_host=BURST_HOST)
        urls = [f"http://{BURST_HOST}:{pages.port}/burst-{route}-{sample}-{i}" for i in range(BURST)]
        pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES")
        try:
            control = perf._automation_client().Control(pid, timeout=120)
            control.wait()
            time.sleep(5)
            settle(control, time.monotonic())

            def missing() -> int:
                shown = {tab["url"] for space in control.list() for tab in space["tabs"]}
                return sum(url not in shown for url in urls)

            began = time.monotonic()
            if route == "links":
                subprocess.run(["open", "-a", str(app), *urls], check=True)
            else:
                for url in urls:
                    control.open(url)
            sent.append(time.monotonic() - began)
            longest, left = 0.0, None
            # A frozen window holds up this answer too, so it counts as a hold.
            while left != 0 and time.monotonic() - began < 90:
                asked = time.monotonic()
                left = missing()
                longest = max(longest, time.monotonic() - asked)
                if len(behind) == sample:
                    behind.append(left)
                time.sleep(0.02)
            lost.append(left)
            listed.append(time.monotonic() - began)
            quiet, hold = settle(control, began, quiet=1, limit=120)
            answered.append(quiet)
            held.append(max(longest, hold))
        finally:
            perf.quit_app(app, pid)
    return {"sent": spread(sent), "all_listed": spread(listed), "answers": spread(answered),
            "longest_hold": spread(held), "missing_when_sent": behind, "missing_after_90_s": lost}


def fetches(app: Path, root: Path, pages: perf.PageServer) -> dict:
    """How often one new tab's page is fetched, and by whom: its site has no icon. `localhost`, because Boaz
    remembers that the seeded tab's host has none."""
    home = root / "homes/fetches"
    perf.seed_home(home, today_tabs=1)
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES")
    try:
        control = perf._automation_client().Control(pid)
        control.wait()
        control.open(f"http://localhost:{pages.port}/fetched-once")
        time.sleep(20)
    finally:
        perf.quit_app(app, pid)
    return {who: requests[("/fetched-once", who)] for who in ("tab", "app")}


# MARK: Map page

FRAMES = """(() => { window.__frames = []; let last = performance.now();
const step = now => { window.__frames.push(now - last); last = now; requestAnimationFrame(step); };
requestAnimationFrame(step); })()"""
LOADED = """(async () => { const nav = performance.getEntriesByType('navigation')[0] || {};
const tasks = await new Promise(done => { const o = new PerformanceObserver(l => done(l.getEntries()));
o.observe({type: 'longtask', buffered: true}); setTimeout(() => done([]), 1000); });
return JSON.stringify({url: location.href, title: document.title,
text: (document.body?.innerText || '').slice(0, 200), frames: [...document.querySelectorAll('iframe')].map(f => f.src.slice(0, 80)),
webgl: !!document.createElement('canvas').getContext('webgl'),
map: [...document.querySelectorAll('[class*=map i]')].slice(0, 5).map(e => String(e.className.baseVal ?? e.className).slice(0, 60)), elements: document.getElementsByTagName('*').length,
canvases: document.querySelectorAll('canvas').length, dom_ms: Math.round(nav.domContentLoadedEventEnd || 0),
load_ms: Math.round(nav.loadEventEnd || 0), long_tasks: tasks.length,
long_task_ms: Math.round(tasks.reduce((sum, t) => sum + t.duration, 0))}); })()"""


def map_page(app: Path, root: Path) -> dict:
    """The live Yad2 map: its load, then its frames while the wheel zooms. A bot check or no GPU shows in the result."""
    home = root / "homes/map"
    perf.seed_home(home, today_tabs=1)
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES")
    client = perf._automation_client()
    try:
        control = client.Control(pid)
        control.wait()
        control.open(MAP_PAGE)
        time.sleep(20)
        port, token = client.connection(str(perf.automation_record_dir(home)))
        target = next(p for p in perf.page_targets(home) if "yad2" in p["url"])
        ws = client.Socket(port, "/" + target["webSocketDebuggerUrl"].split("/", 3)[3], token)
        result = client.run(ws, LOADED)
        ws.call("Runtime.evaluate", expression=FRAMES)
        for i in range(40):
            ws.call("Input.dispatchMouseEvent", type="mouseWheel", x=500, y=400, deltaX=0, deltaY=-60 if i < 20 else 60)
            time.sleep(0.1)
        frames = client.run(ws, "Promise.resolve(JSON.stringify(window.__frames))")
        result["zoom"] = {"frames": len(frames), "median_ms": round(statistics.median(frames), 1),
                          "worst_ms": round(max(frames), 1), "over_50_ms": sum(f > 50 for f in frames)}
        return result
    finally:
        perf.quit_app(app, pid)


def machine() -> dict:
    def read(*command: str) -> str:
        return subprocess.run(command, capture_output=True, text=True).stdout.strip()
    return perf.machine_context() | {"cpu": read("sysctl", "-n", "machdep.cpu.brand_string"),
                                     "cores": read("sysctl", "-n", "hw.ncpu"),
                                     "memory_gb": round(int(read("sysctl", "-n", "hw.memsize") or 0) / 2**30, 1)}


def use_library(app: Path, library: Path) -> None:
    shutil.copy2(library, app / "Contents/Frameworks/libBoazApplicationUI.dylib")
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=True, capture_output=True)
    perf.guard_entitlements_empty(app)
    perf.guard_identity_is_dev(app)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dmg-tag", required=True)
    parser.add_argument("--ui-library", type=Path)
    parser.add_argument("--label", default="released")
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--launches", type=int, default=5)
    parser.add_argument("--only", help="comma-separated rows: launch, tabs, burst, fetches, map")
    parser.add_argument("--run-dir", type=Path)
    args = parser.parse_args()
    rows = set(args.only.split(",")) if args.only else {"launch", "tabs", "burst", "fetches", "map"}
    root = args.run_dir or perf.DEFAULT_RUN_ROOT / datetime.now(timezone.utc).strftime(f"%Y%m%dT%H%M%SZ-{args.label}")
    root.mkdir(parents=True, exist_ok=True)

    app = perf.stage_isolated_copy(perf.download_dmg(args.dmg_tag, perf.DEFAULT_RUN_ROOT / ".cache"), root)
    if args.ui_library:
        use_library(app, args.ui_library)
    before, preferences = perf.run_precheck_guards(app)
    results: dict = {"label": args.label, "build": args.dmg_tag, "ui_library": bool(args.ui_library),
                     "machine": machine(), "started": datetime.now(timezone.utc).isoformat()}
    failed = []

    def row(name: str, measure) -> None:
        """One row that can't be measured doesn't lose the others, but the run still fails."""
        try:
            results[name] = measure()
            perf.log(f"{args.label} {name}: {json.dumps(results[name])}")
        except (Exception, SystemExit) as error:  # noqa: BLE001 - perf.Abort is a SystemExit
            traceback.print_exc()
            results[name] = {"error": str(error)}
            failed.append(name)

    pages = perf.start_page_server(CountingHandler)
    try:
        if "launch" in rows:
            row("launch", lambda: launch(app, root, args.launches))
        if "tabs" in rows:
            for count in COUNTS:
                row(f"tabs_{count}", lambda count=count: tabs(app, root, pages, count, args.samples))
        if "burst" in rows:
            row("burst", lambda: burst(app, root, pages, 3))
        if "fetches" in rows:
            row("fetches", lambda: fetches(app, root, pages))
        if "map" in rows:
            row("map", lambda: map_page(app, root))
    finally:
        pages.stop()
        perf.run_postcheck_guards(before, preferences)
    (root / "bench.json").write_text(json.dumps(results, indent=2))
    print("BENCH " + json.dumps(results), flush=True)
    if failed:
        sys.exit(f"Not measured: {', '.join(failed)}")


if __name__ == "__main__":
    main()
