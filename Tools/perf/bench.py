#!/usr/bin/env python3
"""Tools/perf/bench.py: the numbers in docs/performance.md, taken from the shipped Chromium build of Boaz.

Runs a published DMG as perf.py does (a copy under the development identity, in a throwaway HOME) and drives it
through its development-only control socket, so every tab is a real Today tab. `open -a <copy> <url>`, which perf.py's
newtab and tabs rows use, opens Quick Windows instead.

The same build measured twice differs by more than most changes do, between Macs and between launches. So every row is
taken in rounds, each with the app freshly launched, and a number is the spread of the rounds. `--ui-library` adds two
arms on the same engine and Mac: `branch`, with another build's libBoazApplicationUI.dylib, and `signposts`, the same with
its performance signposts on. Each round measures every arm, in an order that turns from round to round. A difference
counts only if all the rounds agree on its direction ("agree" in the PAIRED lines).

No Accessibility grant and no synthetic input. Stdlib only. Usage:
    python3 Tools/perf/bench.py --dmg-tag v0.5.30 [--ui-library path/to/libBoazApplicationUI.dylib] [--only tabs_150]
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import socket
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
#: Rounds that must all agree: by chance, six do for one difference in 32.
ROUNDS = 6
ROWS_TAKEN = ("links", "launch", *(f"tabs_{count}" for count in COUNTS), "burst", "late", "why", "fetches", "map")
#: A count and a live page, not timings to compare: the first round is enough.
ONCE = ("fetches", "map")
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
#: When a tab first asked for each page, by `time.time()`.
first_asked: dict[str, float] = {}


class CountingHandler(perf.PageHandler):
    """Counts who asked for each page: the tab (Chromium sends Fetch Metadata) or the app itself."""

    def do_GET(self):  # noqa: N802
        navigation = self.headers.get("Sec-Fetch-Mode") == "navigate"
        requests[(self.path, "tab" if navigation else "app")] += 1
        if navigation:
            first_asked.setdefault(self.path, time.time())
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


STEPS = ("connect", "send", "app wakes", "app reads", "to main", "on main and back", "to us", "we parse")


def ping(control) -> list[float]:
    """One turn of the app's main actor: an unknown command is refused there. How long each of STEPS took in ms, from a
    build that says so. The same exchange as `Control.call`, with the time taken at every step."""
    marks = [time.time()]
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(control.timeout)
        sock.connect(control.path)
        marks.append(time.time())
        sock.sendall(b'{"command": "ping"}\n')
        marks.append(time.time())
        data = b""
        while not data.endswith(b"\n"):
            chunk = sock.recv(65536)
            if not chunk:
                return []
            data += chunk
        back = time.time()
    reply = json.loads(data)
    found = re.search(r"\[([\d.]+) ([\d.]+) ([\d.]+) ([\d.]+)\]", str(reply.get("error")))
    if not found:
        return []
    marks += [float(one) / 1000 for one in found.groups()] + [back, time.time()]
    return [ms(later - earlier) for earlier, later in zip(marks, marks[1:])]


def settle(control, since: float, quiet: float = 0.25, limit: float = 10, late: list | None = None) -> tuple[float, float]:
    """Seconds from `since` until the main thread last held a ping for more than a frame, and the longest hold.
    `late` gets each late ping: its wall time, when, how long, and how long each of STEPS took."""
    busy, longest = time.monotonic(), 0.0
    while True:
        asked, sent = time.monotonic(), time.time()
        handled = ping(control)
        now = time.monotonic()
        if late is not None and now - asked > FRAME:
            late.append([round(sent * 1000, 1), ms(asked - since), ms(now - asked), *handled])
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


# MARK: Where a burst's time goes

DRAWS = re.compile(r"ViewGraph|GraphHost|NSHostingView|CA::|NSDisplayCycle|layoutSubtree|layoutIfNeeded|displayIfNeeded|updateConstraints")
LOOP = re.compile(r"^(__CFRunLoop|__CFRUNLOOP_IS|_CFRunLoopRun|CFRunLoopRun|RunCurrentEventLoop)")


def named_frames(pid: int, addresses: list[str]) -> dict[str, tuple[str, str]]:
    """Each address's (image, symbol), by `atos` on the running app."""
    names: dict[str, tuple[str, str]] = {}
    for at in range(0, len(addresses), 2000):
        part = addresses[at:at + 2000]
        said = subprocess.run(["atos", "-p", str(pid), *(f"0x{a}" for a in part)], capture_output=True, text=True, timeout=300)
        lines = said.stdout.splitlines()
        if len(lines) != len(part):
            raise RuntimeError(f"atos named {len(lines)} of {len(part)}: {said.stderr[:300]}")
        for address, line in zip(part, lines):
            match = re.match(r"(.*?)\s+\(in ([^)]*)\)(?: \+ (\d+))?", line)
            symbol, image = (match[1], match[2]) if match else (line, "?")
            names[address] = (image, f"{symbol}+{match[3]}" if match and symbol == "ChromeMain" else symbol)
    return names


def kind(image: str, symbol: str) -> str:
    if "libBoaz" in image or image.startswith("Boaz"):
        return "Boaz"
    if "Chromium" in image:
        return "Chromium"
    return "drawing" if DRAWS.search(symbol) else ""


def why(pid: int, report: Path, began: float) -> dict:
    """Milliseconds of the main thread's work, by who called whom under the run loop, and by function (with everything
    it called). `began` is the burst's start in `time.time()`."""
    taken = []
    for line in report.read_text().splitlines():
        at, *frames = line.split()
        taken.append((float(at) - began * 1000, frames))
    names = named_frames(pid, sorted({frame for _, frames in taken for frame in frames}))
    chains: Counter = Counter()
    windows: dict[int, Counter] = {}
    functions: Counter = Counter()
    waiting = 0.0
    for i, (at, frames) in enumerate(taken):
        spent = min(taken[i + 1][0] - at, 25) if i + 1 < len(taken) else 1
        stack = [names[frame] for frame in frames]
        loop = next((n for n, (_, symbol) in enumerate(stack) if LOOP.match(symbol)), len(stack))
        if stack and stack[0][1].startswith(WAITS) and loop <= 5:
            waiting += spent
            continue
        inside = stack[:loop]
        chain: list[str] = []
        for image, symbol in reversed(inside):
            if (one := kind(image, symbol)) and (not chain or chain[-1] != one):
                chain.append(one)
        label = " > ".join(chain[:4]) or "system"
        chains[label] += spent
        windows.setdefault(int(at // 100) * 100, Counter())[label] += spent
        for name in {f"{symbol} ({image})" for image, symbol in inside}:
            functions[name] += spent
    return {"samples": len(taken), "waiting": waiting, "chains": chains, "windows": windows, "functions": functions}


def shown_why(launches: list[dict]) -> str:
    """The mean of the launches, and each launch's milliseconds for the chains."""
    count = len(launches)
    out = [f"WHY samples {[one['samples'] for one in launches]} waiting {[round(one['waiting']) for one in launches]}"]
    chains = sum((one["chains"] for one in launches), Counter())
    out += [f"WHY chain {total / count:7.1f} ms {[round(one['chains'][label]) for one in launches]} {label}"
            for label, total in chains.most_common(20)]
    for at in sorted({at for one in launches for at in one["windows"]}):
        window = sum((one["windows"].get(at, Counter()) for one in launches), Counter())
        parts = ", ".join(f"{label} {total / count:.0f}" for label, total in window.most_common(5))
        out.append(f"WHY at {at:5} ms: {parts}")
    functions = sum((one["functions"] for one in launches), Counter())
    out += [f"WHY boaz {total / count:7.1f} ms {name[:170]}"
            for name, total in functions.most_common() if "libBoaz" in name and total / count >= 1][:70]
    out += [f"WHY else {total / count:7.1f} ms {name[:170]}"
            for name, total in functions.most_common() if "libBoaz" not in name and total / count >= 6][:140]
    return "\n".join(out)


# MARK: Launch

def launch(app: Path, root: Path, options: list[str]) -> dict:
    """Process start to first window on screen. Cold drops the disk cache first (`purge`, where sudo needs no password);
    warm follows it, so the caches are filled."""
    window_wait = root.parent / "window-wait"
    if not window_wait.exists():
        subprocess.run(["swiftc", "-O", str(perf.WINDOW_WAIT), "-o", str(window_wait)], check=True)
    home = root / "homes/launch"
    perf.seed_home(home, today_tabs=50)
    result: dict = {}
    # The first launch in a new home also creates the profile, so it isn't counted.
    for kind in ("first", "cold", "warm"):
        if kind == "cold" and subprocess.run(["sudo", "-n", "purge"], capture_output=True).returncode != 0:
            continue
        trace = root / f"launch-{kind}.txt"
        began = time.monotonic()
        pid = start(app, home, *options, env={"BOAZ_LAUNCH_TRACE": trace})
        waited = subprocess.run([str(window_wait), str(pid), "60"], capture_output=True, text=True)
        elapsed = time.monotonic() - began
        if waited.returncode != 0:
            raise perf.Abort(waited.stderr.strip())
        time.sleep(2)
        perf.quit_app(app, pid)
        if kind == "first":
            continue
        result[f"{kind}_ms"] = ms(elapsed)
        seen = set()
        for line in trace.read_text().splitlines() if trace.exists() else []:
            at, _, name = line.partition(" ")
            if name not in seen:
                seen.add(name)
                result[f"{kind}_phase_{name}"] = int(at)
    return result


# MARK: Tabs

def tabs(app: Path, root: Path, options: list[str], pages: perf.PageServer, count: int, samples: int, profiled: bool) -> dict:
    home = root / f"homes/tabs-{count}"
    perf.seed_home(home, today_tabs=count, url_base=f"http://127.0.0.1:{pages.port}/")
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES", *options)
    result: dict = {}
    try:
        control = perf._automation_client().Control(pid)
        control.wait()
        perf.wait_for_automation_record(home)
        time.sleep(5)
        memory = footprint(app)
        result |= {"restored_total_mb": memory["total_mb"], "restored_app_mb": memory["app_mb"]}
        # From the middle, so rows above and below the open tab are in play.
        ring = [f"perf-today-{(count // 2 + i) % count}" for i in range(min(RING, count))]
        for tab in ring:
            control.select(tab)
            time.sleep(1)
        settle(control, time.monotonic())

        settled, held = [], []
        for i in range(samples):
            began = time.monotonic()
            control.select(ring[i * 3 % len(ring)])
            reply = time.monotonic() - began
            quiet, longest = settle(control, began)
            settled.append(quiet)
            held.append(max(longest, reply))
        result["switch_settled_ms"] = ms(statistics.median(settled))
        result["switch_longest_hold_ms"] = ms(statistics.median(held))

        # Without pings, which cost the main thread too.
        before = cpu(pid)
        for i in range(samples):
            control.select(ring[i * 3 % len(ring)])
            time.sleep(0.5)
        result["switch_cpu_ms"] = round((cpu(pid) - before) * 1000 / samples, 1)

        def switching() -> None:
            for i in range(10):
                control.select(ring[i * 3 % len(ring)])
                time.sleep(0.5)
        if profiled:
            print(f"PROFILE {root.name} switching among {count} tabs\n"
                  + sampled(pid, 5, root / f"switch-{count}.sample.txt", switching), flush=True)

        titled, settled = [], []
        for i in range(4):
            label = f"new-{count}-{i}"
            began = time.monotonic()
            control.open(pages.url(label))
            titled.append(perf._wait_for_title(home, f"Perf {label}", began))
            settled.append(settle(control, began)[0])
        # The first one also warms up what new tabs need.
        result["new_tab_title_ms"] = ms(statistics.median(titled[1:]))
        result["new_tab_settled_ms"] = ms(statistics.median(settled[1:]))

        time.sleep(5)
        before = cpu(pid)
        time.sleep(10)
        result["idle_cpu_percent"] = round((cpu(pid) - before) * 10, 1)

        for i in range(count):
            control.select(f"perf-today-{i}")
            time.sleep(0.3)
        time.sleep(5)
        memory = footprint(app)
        result |= {"visited_total_mb": memory["total_mb"], "visited_app_mb": memory["app_mb"]}
    finally:
        perf.quit_app(app, pid)
    return result


def burst(app: Path, root: Path, options: list[str], pages: perf.PageServer,
          routes: tuple[str, ...] = ("links", "socket")) -> dict:
    """BURST links at once, until every one is in the sidebar and the window answers within a frame again (#334).

    `links` come from the system, as another app's do, and a site rule puts them in the open space (without one, each
    opens a Quick Window). `socket` opens them with the control socket's own command, as #334 was reported: that
    opens tabs one by one and never takes the path of links from other apps."""
    return {f"{route}_{name}": value for route in routes
            for name, value in _burst(app, root, options, pages, route).items()}


def shown_waits(waits: list[tuple[float, float]]) -> dict:
    """The longest waits of the app's own test events, and how many went over 100 and 250 ms."""
    return {"longest": [round(wait) for wait, _ in sorted(waits, reverse=True)[:8]],
            "from_ms": [round(at) for _, at in sorted(waits, reverse=True)[:8]],
            "over_100": sum(wait > 100 for wait, _ in waits), "over_250": sum(wait > 250 for wait, _ in waits)}


def stages(report: Path, began: float) -> dict:
    """What `BurstStages` wrote about the burst that began at `began` (`time.time()`): the main thread's working time by
    stage, and its longest stretches. Instants are milliseconds from the start of the burst."""
    began *= 1000
    lines = [json.loads(line) for line in report.read_text().splitlines()] if report.exists() else []
    found: dict = {}
    turns = [turn for line in lines for turn in line["turns"] if turn["start"] + turn["length"] >= began]
    for line in lines:
        for name, one in line["stages"].items():
            if one["last"] < began:
                continue
            all_ = found.setdefault(name, {"count": 0, "total": 0, "own": 0, "longest": 0, "first": one["first"], "last": 0})
            for key in ("count", "total", "own"):
                all_[key] += one[key]
            all_["longest"], all_["last"] = max(all_["longest"], one["longest"]), max(all_["last"], one["last"])
            all_["first"] = min(all_["first"], one["first"])
    for one in found.values():
        one["first"], one["last"] = one["first"] - began, one["last"] - began
    waits = [(wait, due - began) for line in lines for due, wait in line.get("inputs", []) if due + wait >= began]
    busy = sum(turn["length"] for turn in turns)
    named: Counter = Counter()
    for turn in turns:
        named.update(turn["own"])

    def shown(value):
        return {key: shown(each) for key, each in value.items()} if isinstance(value, dict) else round(value, 1)

    longest = sorted(turns, key=lambda turn: -turn["length"])[:6]
    return {"turns": len(turns), "busy": shown(busy), "draw": shown(sum(turn["draw"] for turn in turns)),
            "probes": sum(line.get("probes", 0) for line in lines), "input_waits": shown_waits(waits),
            "in_stages": shown(dict(named.most_common())), "stages": shown(found),
            "longest_turns": [shown({**turn, "start": turn["start"] - began}) for turn in longest]}


def _burst(app: Path, root: Path, options: list[str], pages: perf.PageServer, route: str,
           profiled: bool = False, explained: list | None = None) -> dict:
    """`profiled` prints what the app's threads did over the burst's first ten seconds: its timings don't count."""
    home = root / f"homes/burst-{route}"
    perf.seed_home(home, today_tabs=1, route_host=BURST_HOST)
    urls = [f"http://{BURST_HOST}:{pages.port}/{root.name}-{route}-{i}" for i in range(BURST)]
    report = root / f"stages-{route}.jsonl"
    if "-BoazPerformanceSignposts" in options:
        options = [*options, "-BoazBurstStages", str(report)]
    samples = root / f"samples-{route}.txt"
    if explained is not None:
        options = [*options, "-BoazMainSamples", str(samples)]
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES", *options)
    try:
        control = perf._automation_client().Control(pid, timeout=120)
        control.wait()
        time.sleep(5)
        settle(control, time.monotonic())
        if explained is None and not profiled:
            # The same pings with nothing going on: how often the machine alone is late.
            idle, since, count = [], time.monotonic(), 0
            while time.monotonic() - since < 10:
                settle(control, since, quiet=-1, late=idle)
                count += 1
                time.sleep(0.002)
            print(f"IDLE {root.name} {route} pings {count} late {json.dumps(idle)}", flush=True)

        if profiled:
            def send():
                if route == "links":
                    subprocess.run(["open", "-a", str(app), *urls], check=True)
                    time.sleep(6)
                else:
                    for url in urls[:40]:
                        control.open(url)
            print(f"PROFILE burst {route}\n" + sampled(pid, 10, root / f"burst-{route}.sample.txt", send), flush=True)
            return {}

        def missing() -> int:
            shown = {tab["url"] for space in control.list() for tab in space["tabs"]}
            return sum(url not in shown for url in urls)

        began, clock = time.monotonic(), time.time()
        if route == "links":
            subprocess.run(["open", "-a", str(app), *urls], check=True)
        else:
            for url in urls:
                control.open(url)
        probe = dict.fromkeys(("input_longest_ms", "input_over_100", "input_over_250"))
        sent = time.monotonic() - began
        longest, left, behind = 0.0, None, None
        # A frozen window holds up this answer too, so it counts as a hold.
        while left != 0 and time.monotonic() - began < 90:
            asked = time.monotonic()
            left = missing()
            longest = max(longest, time.monotonic() - asked)
            behind = left if behind is None else behind
            time.sleep(0.02)
        listed = time.monotonic() - began
        if explained is not None:
            # Nothing else is asked of the app until the samples are in.
            for _ in range(200):
                if samples.exists():
                    break
                time.sleep(0.1)
            explained.append(why(pid, samples, clock))
        late: list = []
        quiet, hold = settle(control, began, quiet=1, limit=120, late=late)
        print(f"LATE {root.name} {route} {json.dumps(late)}", flush=True)
        # The burst's own pages: how many tabs really loaded, and when the first asked its server.
        asked = [first_asked[path] for url in urls if (path := "/" + url.rsplit("/", 1)[1]) in first_asked]
        if "-BoazBurstStages" in options:
            time.sleep(3)
            found = stages(report, clock)
            print(f"STAGES {root.name} {route} {json.dumps(found)}", flush=True)
            # Too few test events handled means the probe didn't run, not that nothing waited.
            if found["probes"] >= 50:
                waited = found["input_waits"]
                probe = {"input_longest_ms": max(waited["longest"], default=0), "input_over_100": waited["over_100"],
                         "input_over_250": waited["over_250"]}
        return {**probe, "sent_ms": ms(sent), "all_listed_ms": ms(listed), "answers_ms": ms(quiet),
                "longest_hold_ms": ms(max(longest, hold)), "missing_when_sent": behind, "missing_after_90_s": left,
                "pages_loaded": len(asked), "first_page_asked_ms": ms(min(asked) - clock) if asked else None}
    finally:
        perf.quit_app(app, pid)


def fetches(app: Path, root: Path, options: list[str], pages: perf.PageServer) -> dict:
    """How often one new tab's page is fetched, and by whom: its site has no icon. `localhost`, because Boaz
    remembers that the seeded tab's host has none."""
    home = root / "homes/fetches"
    perf.seed_home(home, today_tabs=1)
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES", *options)
    try:
        control = perf._automation_client().Control(pid)
        control.wait()
        control.open(f"http://localhost:{pages.port}/{root.name}")
        time.sleep(20)
    finally:
        perf.quit_app(app, pid)
    return {who: requests[(f"/{root.name}", who)] for who in ("tab", "app")}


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


def map_page(app: Path, root: Path, options: list[str]) -> dict:
    """The live Yad2 map: its load, then its frames while the wheel zooms. A bot check or no GPU shows in the result."""
    home = root / "homes/map"
    perf.seed_home(home, today_tabs=1)
    pid = start(app, home, "--boaz-automation", "-BoazAutomationControl", "YES", *options)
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


def summary(rounds: dict[str, list[dict]]) -> dict:
    """Each number of a row by arm, over the rounds, and every other arm's difference from `released` in the same round."""
    result: dict = {}
    for name in rounds["released"][0]:
        taken = {arm: [one.get(name) for one in each] for arm, each in rounds.items()}
        taken = {arm: values for arm, values in taken.items() if all(isinstance(value, (int, float)) for value in values)}
        if not taken:
            continue
        entry: dict = {arm: {"median": round(statistics.median(values), 1), "min": min(values), "max": max(values)}
                       for arm, values in taken.items()}
        for arm, base in (("pair", "old"), ("pair", "released"), ("pair", "links"), ("links", "old"), ("old", "released")):
            if arm in taken and base in taken:
                gaps = [round(a - b, 1) for a, b in zip(taken[arm], taken[base])]
                entry[f"{arm} - {base}"] = {"median": round(statistics.median(gaps), 1), "rounds": gaps,
                                            "agree": len(gaps) >= ROUNDS and (min(gaps) > 0 or max(gaps) < 0)}
        result[name] = entry
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dmg-tag", required=True)
    parser.add_argument("--ui-library", type=Path)
    parser.add_argument("--rounds", type=int, default=ROUNDS)
    parser.add_argument("--samples", type=int, default=10, help="switches in each round")
    parser.add_argument("--only", help=f"comma-separated rows: tabs (every count), {', '.join(ROWS_TAKEN)}")
    parser.add_argument("--run-dir", type=Path)
    args = parser.parse_args()
    wanted = args.only.split(",") if args.only else list(ROWS_TAKEN)
    if unknown := set(wanted) - {*ROWS_TAKEN, "tabs"}:
        parser.error(f"no such row: {', '.join(sorted(unknown))}")
    rows = [row for row in ROWS_TAKEN if row in wanted or (row.startswith("tabs_") and "tabs" in wanted)]
    root = args.run_dir or perf.DEFAULT_RUN_ROOT / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ-bench")
    root.mkdir(parents=True, exist_ok=True)

    dmg = perf.download_dmg(args.dmg_tag, perf.DEFAULT_RUN_ROOT / ".cache")
    released = perf.stage_isolated_copy(dmg, root / "app-released")
    arms: dict[str, tuple[Path, list[str]]] = {"released": (released, [])}
    if args.ui_library:
        branch = perf.stage_isolated_copy(dmg, root / "app-branch")
        use_library(branch, args.ui_library)
        # `old`: 0.5.31's way in this build. `links`: its rows, with links collected. `pair`: the native table, links collected.
        options = ["-BoazPerformanceSignposts", "YES", "-BoazLinkSlice", "10000"]
        arms |= {"old": (branch, [*options, "-BoazRowsThen", "YES", "-BoazLinksAtOnce", "YES"]),
                 "links": (branch, [*options, "-BoazRowsThen", "YES"]), "pair": (branch, options)}
    before, preferences = perf.run_precheck_guards(released)
    results: dict = {"build": args.dmg_tag, "machine": machine(), "started": datetime.now(timezone.utc).isoformat(), "rows": {}}
    failed = []

    pages = perf.start_page_server(CountingHandler)

    def measure(row: str, app: Path, where: Path, options: list[str], first: bool) -> dict:
        if row == "launch":
            return launch(app, where, options)
        if row.startswith("tabs_"):
            return tabs(app, where, options, pages, int(row[5:]), args.samples, first)
        if row == "burst":
            return burst(app, where, options, pages)
        if row in ("links", "late"):
            return burst(app, where, options, pages, ("links",))
        return fetches(app, where, options, pages) if row == "fetches" else map_page(app, where, options)

    try:
        for row in rows:
            # Launch and tabs: only what is out against this branch as it would ship (no signposts), to fit in one job.
            taking = {"released": (released, []), "pair": (arms["pair"][0], [])} \
                if "pair" in arms and (row == "launch" or row.startswith("tabs_")) else arms
            rounds: dict[str, list[dict]] = {arm: [] for arm in taking}
            # One row that can't be measured doesn't lose the others, but the run still fails.
            try:
                if row == "why":
                    app, options = arms["pair"]
                    explained: list[dict] = []
                    for turn in range(args.rounds):
                        where = root / f"why-links-{turn}"
                        where.mkdir(parents=True, exist_ok=True)
                        print(f"ROUND {turn} why {json.dumps(_burst(app, where, options, pages, 'links', explained=explained))}", flush=True)
                        shutil.rmtree(where / "homes", ignore_errors=True)
                    print(shown_why(explained), flush=True)
                    continue
                witness = None
                if row == "late":
                    # To find out why, not to compare: the witness takes some of the Mac for itself.
                    witness = subprocess.Popen([sys.executable, str(Path(__file__).with_name("witness.py")),
                                                f"/tmp/boaz-witness-{os.getpid()}.sock", str(root / "witness.jsonl")],
                                               start_new_session=True)
                for turn in range(1 if row in ONCE else args.rounds):
                    order = list(taking)[turn % len(taking):] + list(taking)[:turn % len(taking)]
                    for arm in order:
                        app, options = taking[arm]
                        where = root / f"{arm}-{row}-{turn}"
                        where.mkdir(parents=True, exist_ok=True)
                        rounds[arm].append(measure(row, app, where, options, turn == 0))
                        shutil.rmtree(where / "homes", ignore_errors=True)
                        print(f"ROUND {turn} {row} {arm} {json.dumps(rounds[arm][-1])}", flush=True)
                if witness:
                    os.killpg(witness.pid, signal.SIGTERM)
                    for line in (root / "witness.jsonl").read_text().splitlines():
                        print(f"WITNESS {line}", flush=True)
                if row == "burst" and "signposts" in arms:
                    app, options = arms["branch"]
                    for route in ("links", "socket"):
                        where = root / f"profile-{route}"
                        where.mkdir(parents=True, exist_ok=True)
                        _burst(app, where, options, pages, route, profiled=True)
                results["rows"][row] = rounds["released"][0] if row in ONCE and len(arms) == 1 else \
                    {arm: each[0] for arm, each in rounds.items()} if row in ONCE else summary(rounds)
                for name, entry in results["rows"][row].items():
                    print(f"PAIRED {row} {name} {json.dumps(entry)}", flush=True)
            except (Exception, SystemExit) as error:  # noqa: BLE001 - perf.Abort is a SystemExit
                traceback.print_exc()
                results["rows"][row] = {"error": str(error), "rounds": rounds}
                failed.append(row)
    finally:
        pages.stop()
        perf.run_postcheck_guards(before, preferences)
    (root / "bench.json").write_text(json.dumps(results, indent=2))
    print("BENCH " + json.dumps(results), flush=True)
    if failed:
        sys.exit(f"Not measured: {', '.join(failed)}")


if __name__ == "__main__":
    main()
