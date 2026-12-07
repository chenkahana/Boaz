#!/usr/bin/env python3
"""Tools/perf/compare.py: Boaz vs Google Chrome on the same heavy sites, same machine, same network, same steps.

Both browsers get a throwaway profile, one first tab, then N more tabs of the same site, and are measured
through the same DevTools calls: load timing (navigation timing, first contentful paint), scroll frame gaps
(requestAnimationFrame during 5 s of scrolling), process count, memory footprint, CPU seconds, tab switch.
Boaz = the isolated perf copy staged by perf.py (throwaway HOME, dev identity). Chrome = --user-data-dir under the
run dir. Never touches a real profile. Hosted/disposable Mac only.
"""
import argparse, json, os, statistics, subprocess, sys, tempfile, time, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "chromium"))
import perf  # noqa: E402
import automation_client as ac  # noqa: E402

CTL = [None]
BLANK = [None]
CHROME = "/Applications/Google Chrome.app"
SCROLL_JS = """new Promise(r=>{const g=[];let l=performance.now(),t0=l;function f(t){g.push(t-l);l=t;
window.scrollBy(0,40);if(t-t0<5000)requestAnimationFrame(f);else r(JSON.stringify(g));}requestAnimationFrame(f);})"""
TIMING_JS = """JSON.stringify((()=>{const n=performance.getEntriesByType('navigation')[0]||{};
const p=performance.getEntriesByName('first-contentful-paint')[0];return {title:document.title,url:location.href,
dcl:n.domContentLoadedEventEnd,load:n.loadEventEnd,fcp:p&&p.startTime,
bytes:performance.getEntriesByType('resource').reduce((a,r)=>a+(r.transferSize||0),0),
resources:performance.getEntriesByType('resource').length,height:document.documentElement.scrollHeight}})())"""


def tree(root):
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,cputime="], capture_output=True, text=True).stdout.split("\n")
    rows = {}
    for l in out:
        p = l.split()
        if len(p) == 3:
            m, s = p[2].split(":")[-2:], 0
            secs = sum(float(x) * k for x, k in zip(reversed(p[2].split(":")), (1, 60, 3600)))
            rows[int(p[0])] = (int(p[1]), secs)
    keep, changed = {root}, True
    while changed:
        changed = False
        for pid, (pp, _) in rows.items():
            if pp in keep and pid not in keep:
                keep.add(pid)
                changed = True
    return sorted(keep & set(rows)), sum(rows[p][1] for p in keep if p in rows)


def pages(port, token):
    req = urllib.request.Request(f"http://127.0.0.1:{port}/json/list",
                                 headers={"Authorization": f"Bearer {token}"} if token else {})
    return [p for p in json.load(urllib.request.urlopen(req, timeout=10)) if p["type"] == "page"]


def sock(port, token, page):
    return ac.Socket(port, "/" + page["webSocketDebuggerUrl"].split("/", 3)[3], token)


def ev(ws, js):
    return ws.call("Runtime.evaluate", expression=js, awaitPromise=True, returnByValue=True)["result"]["value"]


def launch(kind, run, tag):
    home = run / "homes" / f"cmp-{tag}"
    if kind == "boaz":
        app = perf._require_app(run)
        perf.seed_home(home, today_tabs=0)
        extra_env = [x for kv in os.environ.get("BOAZ_ENV", "").split() for x in ("--env", kv)]
        subprocess.run(["open", "-n", "-a", str(app), "--env", f"HOME={home}", "--env", f"CFFIXED_USER_HOME={home}", *extra_env,
                        "--args", "--use-mock-keychain", "-onboardingCompleted", "YES",
                        "-ApplePersistenceIgnoreState", "YES", "-SUEnableAutomaticChecks", "NO", "--boaz-automation",
                        "-BoazAutomationControl", "YES", "-boaz.chromium.automation.enabled", "YES",
                        *os.environ.get("BOAZ_ARGS", "").split()], check=True)
        pid = perf.wait_for_pid(app)
        perf.wait_for_automation_record(home)
        port, token = ac.connection(str(perf.automation_record_dir(home)))
        CTL[0] = ac.Control(pid)
        CTL[0].wait(60)
        BLANK[0] = perf.start_page_server()
        CTL[0].open(BLANK[0].url("blank"))
        for _ in range(60):
            if pages(port, token):
                break
            time.sleep(0.5)
        return pid, port, token, app
    udd = run / "chrome-profiles" / tag
    udd.mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen([CHROME + "/Contents/MacOS/Google Chrome", f"--user-data-dir={udd}",
                             "--remote-debugging-port=9333", "--no-first-run", "--no-default-browser-check",
                             "--disable-sync", "about:blank"], stdout=open(run / f"chrome-{tag}.log", "w"),
                            stderr=subprocess.STDOUT)
    print(f"[compare] chrome pid {proc.pid}", flush=True)
    deadline = time.time() + 40
    while time.time() < deadline:
        try:
            if pages(9333, None):
                break
        except Exception:
            pass
        time.sleep(0.5)
    else:
        raise RuntimeError("chrome DevTools never came up")
    return proc.pid, 9333, None, CHROME


TRACE_CATS = "devtools.timeline,disabled-by-default-devtools.timeline,cc,viz,gpu,benchmark,blink,latency"


def trace_scroll(ws, run, kind):
    """A second scroll under a DevTools trace (after the measured one, so the trace cannot disturb the fps numbers):
    time per event name on each thread, top 12 per thread."""
    events, done = [], []

    def on_event(m):
        if m.get("method") == "Tracing.dataCollected":
            events.extend(m["params"]["value"])
        elif m.get("method") == "Tracing.tracingComplete":
            done.append(1)
    ws.on_event = on_event
    try:
        ws.call("Tracing.start", traceConfig={"includedCategories": TRACE_CATS.split(",")}, transferMode="ReportEvents")
        ev(ws, SCROLL_JS)
        ws.call("Tracing.end")
        for _ in range(600):
            if done:
                break
            ev(ws, "1")
            time.sleep(0.1)
    except Exception as e:
        return {"error": repr(e)}
    finally:
        ws.on_event = None
    names = {}
    for e in events:
        if e.get("ph") == "M" and e.get("name") in ("thread_name", "process_name"):
            names[(e["pid"], e.get("tid") if e["name"] == "thread_name" else 0, e["name"])] = e["args"].get("name")
    per = {}
    for e in events:
        if e.get("ph") == "X" and e.get("dur"):
            tn = names.get((e["pid"], e["tid"], "thread_name"), str(e["tid"]))
            pn = names.get((e["pid"], 0, "process_name"), str(e["pid"]))
            d = per.setdefault(f"{pn}/{tn}", {})
            d[e["name"]] = d.get(e["name"], 0) + e["dur"] / 1000
    out = {k: {"busy_ms_top": sorted(((n, round(v, 1)) for n, v in d.items()), key=lambda x: -x[1])[:12]} for k, d in per.items()
           if sum(d.values()) > 50}
    (Path(run) / "mapprofile").mkdir(exist_ok=True)
    (Path(run) / "mapprofile" / f"trace-{kind}.json").write_text(json.dumps(out, indent=1))
    return {"events": len(events), "threads": len(out)}


def measure(kind, run, url, extra_tabs, tag):
    import signal
    def _boom(*_):
        raise TimeoutError("measure exceeded 8 minutes")
    signal.signal(signal.SIGALRM, _boom)
    signal.alarm(480)
    try:
        return _measure(kind, run, url, extra_tabs, tag)
    finally:
        signal.alarm(0)


def _measure(kind, run, url, extra_tabs, tag):
    print(f'[compare] start {kind} {url}', flush=True)
    pid, port, token, app = launch(kind, run, tag)
    res = {"browser": kind, "url": url}
    try:
        time.sleep(3)
        ws = sock(port, token, pages(port, token)[0])
        ws.call("Page.enable")
        ws.call("Performance.enable")
        t0 = time.monotonic()
        ws.call("Page.navigate", url=url)
        loaded = None
        while time.monotonic() - t0 < 60:
            if ev(ws, "document.readyState") == "complete" and ev(ws, "location.href") != "about:blank":
                loaded = time.monotonic() - t0
                break
            time.sleep(0.1)
        print('[compare] navigated', flush=True)
        res["wall_to_readyState_complete_s"] = round(loaded, 2) if loaded else None
        time.sleep(8)
        res["timing"] = json.loads(ev(ws, TIMING_JS))
        def metrics():
            r = ws.call("Performance.getMetrics")
            return {m["name"]: m["value"] for m in r.get("metrics", [])}
        res["page_metrics_after_load"] = metrics()
        _, cpu0 = tree(pid)
        m0 = metrics()
        gaps = json.loads(ev(ws, SCROLL_JS))[1:]
        m1 = metrics()
        res["page_metrics_scroll_delta"] = {k: round(m1[k] - m0.get(k, 0), 3) for k in m1 if k.endswith("Duration") or k in ("Nodes", "JSHeapUsedSize")}
        _, cpu1 = tree(pid)
        res["scroll"] = {"frames": len(gaps), "fps_avg": round(1000 * len(gaps) / sum(gaps), 1),
                         "gap_ms_median": round(statistics.median(gaps), 1),
                         "gap_ms_p95": round(sorted(gaps)[int(len(gaps) * .95)], 1),
                         "over_33ms": sum(g > 33.4 for g in gaps), "over_100ms": sum(g > 100 for g in gaps),
                         "cpu_seconds_during_scroll": round(cpu1 - cpu0, 2)}
        res["trace"] = trace_scroll(ws, run, kind)
        p1, _ = tree(pid)
        res["one_tab"] = {"processes": len(p1), **{k: v for k, v in
                          perf.footprint_snapshot(p1).items() if k != "per_process"}}
        tab_ids = []
        for i in range(extra_tabs):
            (tab_ids.append(CTL[0].open(url))) if kind == "boaz" else subprocess.run([CHROME + "/Contents/MacOS/Google Chrome", f"--user-data-dir={run / 'chrome-profiles' / tag}", url], check=True, timeout=20)
            time.sleep(2)
        time.sleep(25)
        p2, c2 = tree(pid)
        time.sleep(10)
        _, c3 = tree(pid)
        snap = perf.footprint_snapshot(p2)
        res["many_tabs"] = {"tabs_requested": extra_tabs + 1, "tabs_open": len(pages(port, token)),
                            "processes": len(p2), "footprint_bytes": snap["current_bytes"],
                            "idle_cpu_percent_10s": round((c3 - c2) / 10 * 100, 1)}
        sw = []
        for rnd in range(2):
            for pg in pages(port, token):
                s = sock(port, token, pg)
                t0 = time.monotonic()
                s.call("Page.bringToFront")
                ev(s, "new Promise(r=>requestAnimationFrame(()=>r('1')))")
                sw.append(time.monotonic() - t0)
        sw.sort()
        res["many_tabs"]["tab_switch_s"] = {"n": len(sw), "median": round(statistics.median(sw), 3),
                                            "p95": round(sw[int(len(sw) * .95)], 3), "max": round(sw[-1], 3)}
        if kind == "boaz" and tab_ids:
            # Returning to every tab opened above (some may have been closed to a saved copy by the page budget):
            # time from select to a visible, loaded page.
            back = []
            for tid in tab_ids:
                t0 = time.monotonic()
                CTL[0].select(tid)
                ok = None
                while time.monotonic() - t0 < 20:
                    for pg in pages(port, token):
                        try:
                            sk = sock(port, token, pg)
                            if ev(sk, "document.visibilityState+' '+document.readyState") == "visible complete":
                                ok = time.monotonic() - t0
                                break
                        except Exception:
                            pass
                    if ok is not None:
                        break
                    time.sleep(0.05)
                back.append(round(ok, 3) if ok is not None else None)
            res["return_to_tab_s"] = back
    except Exception as e:  # keep the other browser's numbers
        res["error"] = repr(e)
    finally:
        subprocess.run(["pkill", "-f", str(app) if kind == "boaz" else f"chrome-profiles/{tag}"], capture_output=True)
        time.sleep(3)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--sites", default="https://www.yad2.co.il/")
    ap.add_argument("--extra-tabs", type=int, default=9)
    args = ap.parse_args()
    run = Path(args.run_dir)
    perf.guard_no_other_dev_instance_running()
    results = []
    for si, url in enumerate(args.sites.split(",")):
        for kind in ("boaz", "chrome"):
            results.append(measure(kind, run, url, args.extra_tabs, f"{kind}{si}"))
            print(json.dumps(results[-1], indent=1), flush=True)
    (run / "compare.json").write_text(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
