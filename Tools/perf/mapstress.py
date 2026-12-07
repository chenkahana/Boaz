#!/usr/bin/env python3
"""Tools/perf/mapstress.py: rapid pan and zoom on a map page, Boaz vs Chrome, same machine, same scripted input.
Input goes through DevTools Input.dispatchMouseEvent (drag = pan, mouseWheel = zoom), identical for both.
Measured in the page: frame gaps (rAF), long tasks, per-gesture latency (event sent -> next frame). Also records
the browser processes' command lines (flags) so GPU and rendering config can be compared. Hosted Mac only."""
import argparse, json, statistics, subprocess, sys, time, random
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare as C  # noqa: E402
import perf  # noqa: E402

PROBE = """(()=>{window.__g=[];window.__lt=[];let l=performance.now();
function f(t){window.__g.push([t,t-l]);l=t;requestAnimationFrame(f)}requestAnimationFrame(f);
try{new PerformanceObserver(l=>{for(const e of l.getEntries())window.__lt.push(e.duration)}).observe({entryTypes:['longtask']})}catch(e){}
return 'ok'})()"""
RESET = "(()=>{window.__g.length=0;window.__lt.length=0;return 1})()"
READ = "JSON.stringify({g:window.__g.map(x=>x[1]),lt:window.__lt})"


def stats(g, lt, wall):
    g = g[1:] or [0]
    s = sorted(g)
    return {"frames": len(g), "fps_avg": round(1000 * len(g) / sum(g), 1), "gap_ms_median": round(statistics.median(g), 1),
            "gap_ms_p95": round(s[int(len(s) * .95)], 1), "gap_ms_max": round(s[-1], 1),
            "over_100ms": sum(x > 100 for x in g), "over_500ms": sum(x > 500 for x in g),
            "longtasks": len(lt), "longtask_total_ms": round(sum(lt)), "longtask_max_ms": round(max(lt, default=0)),
            "frozen_ms_total": round(sum(x for x in g if x > 100)), "wall_s": round(wall, 1)}


def mouse(ws, typ, x, y, **k):
    ws.call("Input.dispatchMouseEvent", type=typ, x=x, y=y, **k)


def gestures(ws, w, h, seconds, mode):
    """mode pan: drag across the map back and forth. zoom: wheel in/out at the centre. mix: both, quickly."""
    cx, cy = w / 2, h / 2
    t0 = time.monotonic(); n = 0
    random.seed(7)
    while time.monotonic() - t0 < seconds:
        if mode in ("pan", "mix"):
            dx, dy = random.choice([(-1, 0), (1, 0), (0, -1), (0, 1), (1, 1), (-1, -1)])
            x, y = cx, cy
            mouse(ws, "mousePressed", x, y, button="left", buttons=1, clickCount=1)
            for i in range(1, 9):
                mouse(ws, "mouseMoved", x + dx * i * 40, y + dy * i * 30, button="left", buttons=1)
            mouse(ws, "mouseReleased", x + dx * 320, y + dy * 240, button="left", buttons=0, clickCount=1)
        if mode in ("zoom", "mix"):
            d = random.choice([-240, 240])
            for _ in range(4):
                mouse(ws, "mouseWheel", cx, cy, deltaX=0, deltaY=d)
        if mode == "smooth":  # trackpad-like: many small pixel-delta wheel events in one direction, then back
            d = random.choice([-6, 6])
            for _ in range(40):
                mouse(ws, "mouseWheel", cx, cy, deltaX=0, deltaY=d)
        if mode == "pinch":  # trackpad pinch arrives as ctrl+wheel with small deltas
            d = random.choice([-8, 8])
            for _ in range(40):
                mouse(ws, "mouseWheel", cx, cy, deltaX=0, deltaY=d, modifiers=2)
        n += 1
    return n


def traced_zoom(ws, run_dir, kind, w, h, seconds, tag=''):
    events, done = [], []
    def on_event(m):
        if m.get("method") == "Tracing.dataCollected": events.extend(m["params"]["value"])
        elif m.get("method") == "Tracing.tracingComplete": done.append(1)
    ws.on_event = on_event
    try:
        ws.call("Tracing.start", traceConfig={"includedCategories": C.TRACE_CATS.split(",")}, transferMode="ReportEvents")
        gestures(ws, w, h, seconds, "zoom")
        ws.call("Tracing.end")
        for _ in range(900):
            if done: break
            C.ev(ws, "1"); time.sleep(0.1)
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
    out = {k: {"busy_ms_total": round(sum(d.values())), "top": sorted(((n, round(v, 1)) for n, v in d.items()), key=lambda x: -x[1])[:20]}
           for k, d in per.items() if sum(d.values()) > 50}
    (Path(run_dir) / "mapprofile").mkdir(exist_ok=True)
    (Path(run_dir) / "mapprofile" / f"zoomtrace-{tag}.json").write_text(json.dumps(out, indent=1))
    return {"events": len(events), "threads": len(out)}


def run(kind, run_dir, url, tag, seconds):
    pid, port, token, app = C.launch(kind, run_dir, tag)
    res = {"browser": kind, "url": url}
    try:
        time.sleep(3)
        ws = C.sock(port, token, C.pages(port, token)[0])
        ws.call("Page.enable")
        ws.call("Emulation.setDeviceMetricsOverride", width=1000, height=640, deviceScaleFactor=2, mobile=False)
        ws.call("Page.navigate", url=url)
        t0 = time.monotonic()
        while time.monotonic() - t0 < 60:
            if C.ev(ws, "document.readyState") == "complete" and C.ev(ws, "location.href") != "about:blank":
                break
            time.sleep(0.2)
        time.sleep(10)
        w, h = [float(v) for v in json.loads(C.ev(ws, "JSON.stringify([innerWidth,innerHeight])"))]
        res["viewport"] = [w, h]
        res["flags"] = subprocess.run(["bash", "-c", "ps -axo pid,args | grep -i -E 'type=(gpu-process|renderer)|--type=gpu' | grep -v grep | head -4 | cut -c1-1500"], capture_output=True, text=True).stdout
        C.ev(ws, PROBE)
        time.sleep(2)
        for mode in ("pan", "zoom", "mix", "smooth", "pinch"):
            C.ev(ws, RESET)
            t = time.monotonic()
            try:
                n = gestures(ws, w, h, seconds, mode)
            except Exception as e:
                res[mode] = {"error": repr(e)}; continue
            wall = time.monotonic() - t
            time.sleep(1.5)  # let queued work drain; measures catch-up time too
            d = json.loads(C.ev(ws, READ))
            res[mode] = stats(d["g"], d["lt"], wall) | {"gesture_loops": n}
            res[mode]["drain_wall_s"] = round(time.monotonic() - t - wall, 1)
            # still responsive? time a trivial eval + frame
            t1 = time.monotonic()
            C.ev(ws, "new Promise(r=>requestAnimationFrame(()=>r(1)))")
            res[mode]["next_frame_after_input_s"] = round(time.monotonic() - t1, 3)
        res["zoom_trace"] = traced_zoom(ws, run_dir, kind, w, h, 8, tag)
        res["url_after"] = C.ev(ws, "location.href")
    except Exception as e:
        res["error"] = repr(e)
    finally:
        subprocess.run(["pkill", "-f", str(app) if kind == "boaz" else f"chrome-profiles/{tag}"], capture_output=True)
        time.sleep(3)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--url", required=True)
    ap.add_argument("--seconds", type=int, default=10)
    ap.add_argument("--rounds", type=int, default=2)
    a = ap.parse_args()
    rd = Path(a.run_dir)
    perf.guard_no_other_dev_instance_running()
    out = []
    import os
    for r in range(a.rounds):
        for label, kind, args in (("boaz", "boaz", ""), ("boaz-noblock", "boaz", "-blockTrackers NO"), ("chrome", "chrome", "")):
            os.environ["BOAZ_ARGS"] = args
            out.append(run(kind, rd, a.url, f"ms{label}{r}", a.seconds) | {"variant": label})
            print(json.dumps({k: v for k, v in out[-1].items() if k != "flags"}, indent=1), flush=True)
    (rd / "mapstress.json").write_text(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
