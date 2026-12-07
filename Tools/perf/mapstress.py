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

MAPXY = []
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


PREP = """(()=>{const out={removed:0};
for(const el of document.querySelectorAll('body *')){const cs=getComputedStyle(el);
 if(cs.position==='fixed'){const r=el.getBoundingClientRect();
  if(r.width*r.height>0.25*innerWidth*innerHeight&&r.top<=5&&r.left<=5){el.style.display='none';out.removed++;}
  else if(el.querySelector&&el.querySelector('[role=dialog],[class*=modal],[class*=Modal]')&&r.width>200&&r.height>200&&r.top>0&&r.left>0){el.style.display='none';out.removed++;}}}
const c=document.querySelector('canvas.mapboxgl-canvas')||document.querySelector('canvas');
if(c){c.scrollIntoView({block:'center'});const r=c.getBoundingClientRect();out.map=[r.left+r.width/2,r.top+r.height/2,r.width,r.height]}
return JSON.stringify(out)})()"""


def gestures(ws, w, h, seconds, mode):
    """mode pan: drag across the map back and forth. zoom: wheel in/out at the centre. mix: both, quickly."""
    cx, cy = MAPXY[0] if MAPXY else (w / 2, h / 2)
    t0 = time.monotonic(); n = 0
    random.seed(7)
    while time.monotonic() - t0 < seconds:
        if mode in ("pan", "mix"):
            dx, dy = random.choice([(-1, 0), (1, 0), (0, -1), (0, 1), (1, 1), (-1, -1)])
            x, y = cx, cy
            mouse(ws, "mousePressed", x, y, button="left", buttons=1, clickCount=1)
            for i in range(1, 9):
                mouse(ws, "mouseMoved", x + dx * i * 12, y + dy * i * 10, button="left", buttons=1)
            mouse(ws, "mouseReleased", x + dx * 96, y + dy * 80, button="left", buttons=0, clickCount=1)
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


def cpu_profile(ws, run_dir, w, h, seconds, tag):
    """V8 sampling profile of the page during zoom: top functions by self time, with script URL (injected scripts have none)."""
    try:
        ws.call("Profiler.enable")
        ws.call("Profiler.setSamplingInterval", interval=500)
        ws.call("Profiler.start")
        gestures(ws, w, h, seconds, "zoom")
        prof = ws.call("Profiler.stop")["profile"]
    except Exception as e:
        return {"error": repr(e)}
    nodes = {n["id"]: n for n in prof["nodes"]}
    selft = {}
    dts = prof.get("timeDeltas", [])
    for nid, dt in zip(prof.get("samples", []), dts):
        cf = nodes[nid]["callFrame"]
        key = (cf["functionName"] or "(anon)", cf["url"][-80:], cf["lineNumber"])
        selft[key] = selft.get(key, 0) + dt / 1000
    top = sorted(selft.items(), key=lambda x: -x[1])[:25]
    out = [{"fn": k[0], "url": k[1], "line": k[2], "self_ms": round(v)} for k, v in top]
    d = Path(run_dir) / "mapprofile"; d.mkdir(exist_ok=True)
    (d / f"cpuprofile-{tag}.json").write_text(json.dumps(out, indent=1))
    return {"total_ms": round(sum(selft.values())), "top5": out[:5]}


def shot(ws, run_dir, name):
    import base64
    r = ws.call("Page.captureScreenshot", format="png")
    d = Path(run_dir) / "mapprofile"; d.mkdir(exist_ok=True)
    (d / f"{name}.png").write_bytes(base64.b64decode(r["data"]))


class Net:
    def __init__(self):
        self.started = 0; self.failed = {}; self.hosts = {}
    def __call__(self, m):
        from urllib.parse import urlparse
        if m.get("method") == "Network.requestWillBeSent":
            self.started += 1
            h = urlparse(m["params"]["request"]["url"]).netloc
            self.hosts[h] = self.hosts.get(h, 0) + 1
        elif m.get("method") == "Network.loadingFailed":
            k = m["params"].get("blockedReason") or m["params"].get("errorText", "?")
            self.failed[k] = self.failed.get(k, 0) + 1
    def take(self):
        out = {"requests": self.started, "failed": dict(self.failed),
               "top_hosts": sorted(self.hosts.items(), key=lambda x: -x[1])[:6]}
        self.started = 0; self.failed = {}; self.hosts = {}
        return out


BURST = """(async()=>{const out={};
for(const kind of ['blocked','allowed']){out[kind]={};
for(const n of [10,100,1000]){
 let lt=0,ltmax=0;const po=new PerformanceObserver(l=>{for(const e of l.getEntries()){lt++;ltmax=Math.max(ltmax,e.duration)}});try{po.observe({entryTypes:['longtask']})}catch(e){}
 let gaps=[],last=performance.now(),run=true;(function f(){const t=performance.now();gaps.push(t-last);last=t;if(run)requestAnimationFrame(f)})();
 const base=kind=='blocked'?'https://googleads.g.doubleclick.net/pagead/id?b=':'https://www.gstatic.com/generate_204?b=';
 const t0=performance.now();const times=[];
 await Promise.all(Array.from({length:n},(_,i)=>{const s=performance.now();return fetch(base+Date.now()+'_'+i,{mode:'no-cors',cache:'no-store'}).then(()=>{},()=>{}).then(()=>times.push(performance.now()-s))}));
 const total=performance.now()-t0;run=false;await new Promise(r=>setTimeout(r,100));po.disconnect();
 times.sort((a,b)=>a-b);const q=x=>Math.round(times[Math.min(times.length-1,Math.floor(x*times.length))]*10)/10;
 out[kind][n]={total_ms:Math.round(total),p50_ms:q(.5),p95_ms:q(.95),last_ms:q(1),per_req_ms:Math.round(total/n*100)/100,long_tasks:lt,long_task_max_ms:Math.round(ltmax),worst_frame_gap_ms:Math.round(Math.max(...gaps))};
 await new Promise(r=>setTimeout(r,1500));}}
return JSON.stringify(out)})()"""

RECALC = """(async()=>{const r=document.documentElement;const out={};
const run=(label,fn,n)=>{const t=performance.now();for(let i=0;i<n;i++){fn(i);void document.body.offsetHeight}return Math.round((performance.now()-t)/n*100)/100};
out.nodes=document.getElementsByTagName('*').length;
out.attr_toggle_ms_per_recalc=run('a',i=>r.setAttribute('data-t',i),60);
out.class_toggle_body_ms_per_recalc=run('c',i=>document.body.classList.toggle('bz-t'),60);
const d=document.createElement('div');d.className='bz-probe';d.style.cssText='position:absolute;left:-9999px';document.body.appendChild(d);
out.insert_remove_node_ms=run('n',i=>{const e=document.createElement('div');e.className='x'+i;e.id='y'+i;d.appendChild(e);d.removeChild(e)},200);
d.remove();return JSON.stringify(out)})()"""

def run(kind, run_dir, url, tag, seconds):
    pid, port, token, app = C.launch(kind, run_dir, tag)
    res = {"browser": kind, "url": url}
    try:
        time.sleep(3)
        ws = C.sock(port, token, C.pages(port, token)[0])
        ws.call("Page.enable")
        ws.call("Emulation.setDeviceMetricsOverride", width=1000, height=640, deviceScaleFactor=2, mobile=False)
        import os as _os
        thr = next((float(kv.split("=")[1]) for kv in _os.environ.get("BOAZ_ENV", "").split() if kv.startswith("MAPSTRESS_THROTTLE=")), 0)
        if thr > 1:
            ws.call("Emulation.setCPUThrottlingRate", rate=thr); res["cpu_throttle"] = thr
        res["gpu"] = subprocess.run(["bash", "-c", "system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Chipset|Metal|Resolution|Vendor|Cores|Refresh' | head -8"], capture_output=True, text=True).stdout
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
        import os, subprocess as sp
        tabs = next((int(kv.split("=")[1]) for kv in os.environ.get("BOAZ_ENV", "").split() if kv.startswith("MAPSTRESS_TABS=")), 0)
        if tabs:
            for i in range(tabs):
                if kind == "boaz": C.CTL[0].open(url)
                else: sp.run([C.CHROME + "/Contents/MacOS/Google Chrome", f"--user-data-dir={run_dir / 'chrome-profiles' / tag}", url], check=True, timeout=20)
                time.sleep(2)
            time.sleep(20)
            ws.call("Page.bringToFront")
            time.sleep(3)
            res["extra_tabs"] = tabs
        prep = json.loads(C.ev(ws, PREP)); res["prep"] = prep
        MAPXY.clear()
        if prep.get("map"): MAPXY.append((prep["map"][0], prep["map"][1]))
        time.sleep(2)
        C.ev(ws, PROBE)
        time.sleep(1)
        ws.call("Network.enable")
        net = Net(); ws.on_event = net
        for mode in ("pan", "zoom", "mix", "smooth", "pinch"):
            C.ev(ws, RESET)
            net.take()
            if mode in ("zoom", "pinch"): shot(ws, run_dir, f"{tag}-{mode}-before")
            t = time.monotonic()
            try:
                n = gestures(ws, w, h, seconds, mode)
            except Exception as e:
                res[mode] = {"error": repr(e)}; continue
            wall = time.monotonic() - t
            if mode in ("zoom", "pinch"): shot(ws, run_dir, f"{tag}-{mode}-after")
            res.setdefault("net", {})[mode] = net.take()
            time.sleep(1.5)  # let queued work drain; measures catch-up time too
            d = json.loads(C.ev(ws, READ))
            res[mode] = stats(d["g"], d["lt"], wall) | {"gesture_loops": n}
            res[mode]["drain_wall_s"] = round(time.monotonic() - t - wall, 1)
            # still responsive? time a trivial eval + frame
            t1 = time.monotonic()
            C.ev(ws, "new Promise(r=>requestAnimationFrame(()=>r(1)))")
            res[mode]["next_frame_after_input_s"] = round(time.monotonic() - t1, 3)
        ws.on_event = None
        try:
            res["burst"] = json.loads(C.ev(ws, BURST))
        except Exception as e:
            res["burst"] = {"error": repr(e)}
        try:
            m0 = {x["name"]: x["value"] for x in ws.call("Performance.getMetrics")["metrics"]} if ws.call("Performance.enable") is not None else {}
            res["recalc"] = json.loads(C.ev(ws, RECALC))
            m1 = {x["name"]: x["value"] for x in ws.call("Performance.getMetrics")["metrics"]}
            res["recalc"]["style_recalc_s_total"] = round(m1.get("RecalcStyleDuration", 0), 3)
            res["recalc"]["style_recalc_count"] = m1.get("RecalcStyleCount")
            res["recalc"]["layout_s_total"] = round(m1.get("LayoutDuration", 0), 3)
        except Exception as e:
            res["recalc"] = {"error": repr(e)}
        res["cpu_profile"] = cpu_profile(ws, run_dir, w, h, 8, tag)
        res["zoom_trace"] = traced_zoom(ws, run_dir, kind, w, h, 8, tag)
        res["url_after"] = C.ev(ws, "location.href")
    except Exception as e:
        res["error"] = repr(e)
    finally:
        subprocess.run(["pkill", "-f", str(app) if kind == "boaz" else f"chrome-profiles/{tag}"], capture_output=True)
        time.sleep(3)
    return res


BTN = """(()=>{const f=s=>{const e=document.querySelector(s);if(!e)return null;const r=e.getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]};
return JSON.stringify({in:f('.mapboxgl-ctrl-zoom-in'),out:f('.mapboxgl-ctrl-zoom-out')})})()"""


def mapsig(ws):
    import base64, hashlib
    r = ws.call("Page.captureScreenshot", format="jpeg", quality=30)
    return hashlib.md5(base64.b64decode(r["data"])).hexdigest()[:8]


HEAP = "(()=>{const m=performance.memory;return m?m.usedJSHeapSize:0})()"


def procs(kind, app, tag):
    pat = str(app) if kind == "boaz" else f"chrome-profiles/{tag}"
    out = subprocess.run(["ps", "-axo", "rss=,pcpu=,args="], capture_output=True, text=True).stdout
    r = {"renderer_rss_mb": 0, "gpu_rss_mb": 0, "browser_rss_mb": 0, "renderer_n": 0, "gpu_cpu": 0, "renderer_cpu": 0}
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3 or pat not in parts[2]: continue
        rss, cpu, args = int(parts[0]) / 1024, float(parts[1]), parts[2]
        if "--type=renderer" in args or "(Renderer)" in args: r["renderer_rss_mb"] += rss; r["renderer_n"] += 1; r["renderer_cpu"] += cpu
        elif "--type=gpu" in args or "(GPU)" in args: r["gpu_rss_mb"] += rss; r["gpu_cpu"] += cpu
        elif "--type=" not in args and "Helper" not in args: r["browser_rss_mb"] += rss
    sw = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout
    import re as _re
    m = _re.search(r"used = ([\d.]+)M", sw)
    if m: r["swap_used_mb"] = float(m.group(1))
    return {k: round(v, 1) for k, v in r.items()}


class HangWatch:
    """Answers one question: does the browser ever stop answering for more than `limit` seconds? A second DevTools
    connection pings the page (Runtime.evaluate, renderer main thread) and the browser (Browser.getVersion, browser
    UI thread) every 0.5 s. A separate thread watches the oldest unanswered ping; at limit it takes `sample` stacks of
    the browser, GPU and renderer processes while the hang is happening, and records vm_stat and swap."""
    def __init__(self, run_dir, kind, app, tag, port, token, limit=2.0):
        import threading
        self.dir = Path(run_dir) / "hangs"; self.dir.mkdir(exist_ok=True)
        self.kind, self.app, self.tag, self.limit = kind, app, tag, limit
        self.events, self.pings, self.inflight, self.stop, self.sampled = [], [], None, False, 0
        self.ws = C.sock(port, token, C.pages(port, token)[0])
        self.t = threading.Thread(target=self.ping, daemon=True); self.t.start()
        self.w = threading.Thread(target=self.watch, daemon=True); self.w.start()

    def ping(self):
        n = 0
        while not self.stop:
            what = ("page", "Runtime.evaluate", {"expression": "1"}) if n % 2 == 0 else ("browser", "Browser.getVersion", {})
            n += 1
            t = time.monotonic(); self.inflight = (t, what[0])
            try: self.ws.call(what[1], **what[2])
            except Exception as e: self.events.append({"t": round(t, 1), "who": what[0], "error": repr(e)[:120]}); time.sleep(1)
            dt = time.monotonic() - t; self.inflight = None
            self.pings.append((what[0], dt))
            if dt >= self.limit: self.events.append({"at": time.strftime("%H:%M:%S"), "who": what[0], "hang_s": round(dt, 1)})
            time.sleep(0.5)

    def procs(self):
        pat = str(self.app) if self.kind == "boaz" else f"chrome-profiles/{self.tag}"
        out = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True).stdout
        rows = [(int(l.split(None, 1)[0]), l.split(None, 1)[1]) for l in out.splitlines() if pat in l]
        rank = lambda r: 0 if ("gpu" in r[1].lower()) else 1 if ("renderer" in r[1].lower()) else 2 if "--type=" not in r[1] and "Helper" not in r[1] else 3
        return sorted(rows, key=rank)[:5]

    def watch(self):
        while not self.stop:
            time.sleep(0.5)
            cur = self.inflight
            if cur and time.monotonic() - cur[0] >= self.limit and self.sampled < 3 and cur[0] != getattr(self, "_last", None):
                self._last = cur[0]; self.sampled += 1
                tag = f"{self.tag}-hang{self.sampled}"
                info = {"at": time.strftime("%H:%M:%S"), "blocked": cur[1]}
                info["vm_stat"] = subprocess.run(["bash", "-c", "vm_stat | head -8; sysctl vm.swapusage; memory_pressure -Q 2>/dev/null | tail -2"], capture_output=True, text=True).stdout
                info["procs"] = [f"{pid} {a[:90]}" for pid, a in self.procs()]
                for pid, a in self.procs():
                    try: subprocess.run(["sample", str(pid), "2", "-file", str(self.dir / f"{tag}-{pid}.txt")], capture_output=True, timeout=20)
                    except Exception: pass
                (self.dir / f"{tag}.json").write_text(json.dumps(info, indent=1))
                self.events.append({"sampled": tag})

    def summary(self):
        self.stop = True
        by = {}
        for who, dt in self.pings: by.setdefault(who, []).append(dt)
        return {"pings": {k: {"n": len(v), "max_s": round(max(v), 2), "over_1s": sum(x > 1 for x in v), "over_2s": sum(x > 2 for x in v)} for k, v in by.items()},
                "events": self.events}


def tour(kind, run_dir, url, tag, minutes):
    """Chen's repro, looped: zoom in and out, pan to a NEW area outside the loaded region, zoom again, repeat.
    The pan direction rotates so the map walks outward and every cycle loads tiles it has not seen. Per cycle:
    frame stats, tile requests, JS heap, renderer/GPU memory and CPU, the map's address (bBox) as proof it moved."""
    pid, port, token, app = C.launch(kind, run_dir, tag)
    res = {"browser": kind, "url": url, "minutes": minutes, "cycles": []}
    hog = None
    try:
        import os as _o
        pct = next((int(kv.split("=")[1]) for kv in _o.environ.get("BOAZ_ENV", "").split() if kv.startswith("MAPTOUR_HOG_PCT=")), 0)
        if pct:
            mem = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout)
            gb = mem * pct / 100 / 2**30
            res["hog_gb"] = round(gb, 1); res["ram_gb"] = round(mem / 2**30, 1)
            code = "import os,time\nb=[]\nfor _ in range(int(%d)):\n    b.append(os.urandom(1<<20))\nopen('/tmp/hog-ready','w').write('1')\ntime.sleep(3600)" % int(gb * 1024)
            hog = subprocess.Popen([sys.executable, "-c", code])
            for _ in range(120):
                if _o.path.exists("/tmp/hog-ready"): break
                time.sleep(1)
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
        prep = json.loads(C.ev(ws, PREP)); res["prep"] = prep
        MAPXY.clear()
        if prep.get("map"): MAPXY.append((prep["map"][0], prep["map"][1]))
        mw, mh = (prep.get("map") or [0, 0, 800, 500])[2:4]
        cx, cy = MAPXY[0] if MAPXY else (500, 320)
        time.sleep(2)
        C.ev(ws, PROBE)
        ws.call("Network.enable")
        net = Net(); ws.on_event = net
        shot(ws, run_dir, f"{tag}-start")
        hw = HangWatch(run_dir, kind, app, tag, port, token)
        dirs = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
        start = time.monotonic(); i = 0
        while time.monotonic() - start < minutes * 60:
            dx, dy = dirs[i % len(dirs)]
            C.ev(ws, RESET); net.take()
            t1 = time.monotonic()
            btn = json.loads(C.ev(ws, BTN)); sig = [mapsig(ws)]

            def zoom(sign, steps):
                for _ in range(steps):
                    for _ in range(3): mouse(ws, "mouseWheel", cx, cy, deltaX=0, deltaY=sign * 240)
                    time.sleep(0.3)
                    b = btn["in" if sign < 0 else "out"]
                    if b:
                        mouse(ws, "mousePressed", b[0], b[1], button="left", buttons=1, clickCount=1)
                        mouse(ws, "mouseReleased", b[0], b[1], button="left", buttons=0, clickCount=1)
                        time.sleep(0.3)
            zoom(-1, 3); sig.append(mapsig(ws))      # zoom in
            zoom(1, 3); sig.append(mapsig(ws))       # zoom out
            for _ in range(4):                       # pan far, outside what is loaded
                x, y = cx - dx * mw * 0.3, cy - dy * mh * 0.3
                mouse(ws, "mousePressed", x, y, button="left", buttons=1, clickCount=1)
                for k in range(1, 13):
                    mouse(ws, "mouseMoved", x + dx * mw * 0.6 * k / 12, y + dy * mh * 0.6 * k / 12, button="left", buttons=1)
                    time.sleep(0.012)
                mouse(ws, "mouseReleased", x + dx * mw * 0.6, y + dy * mh * 0.6, button="left", buttons=0, clickCount=1)
                time.sleep(0.4)
            sig.append(mapsig(ws))
            zoom(-1, 2); sig.append(mapsig(ws))      # zoom in again on the new area
            time.sleep(0.6)
            wall = time.monotonic() - t1
            d = json.loads(C.ev(ws, READ))
            st = stats(d["g"], d["lt"], wall)
            tf = time.monotonic(); C.ev(ws, "new Promise(r=>requestAnimationFrame(()=>r(1)))")
            href = C.ev(ws, "location.href")
            import re
            bb = re.search(r"bBox=([^&]+)", href)
            res["cycles"].append({"cycle": i, "t_s": round(time.monotonic() - start), "fps": st["fps_avg"], "gap_max_ms": st["gap_ms_max"],
                                  "over_100ms": st["over_100ms"], "over_500ms": st["over_500ms"], "frozen_ms": st["frozen_ms_total"],
                                  "longtasks": st["longtasks"], "longtask_max_ms": st["longtask_max_ms"],
                                  "next_frame_s": round(time.monotonic() - tf, 3), "net": net.take()["requests"],
                                  "heap_mb": round(float(C.ev(ws, HEAP)) / 1048576, 1), "bbox": bb.group(1) if bb else None, "map_sigs": sig, "zoom_moved": sig[1] != sig[0], "pan_moved": sig[3] != sig[2]} | procs(kind, app, tag))
            print(json.dumps(res["cycles"][-1]), flush=True)
            res["cycles"][-1]["gpu_pids"] = [pid for pid, a in hw.procs() if "gpu" in a.lower()]
            if i % 8 == 0: shot(ws, run_dir, f"{tag}-cycle{i}")
            i += 1
        shot(ws, run_dir, f"{tag}-end")
        res["hangs"] = hw.summary()
        if hog: hog.kill()
        res["crash_reports"] = subprocess.run(["bash", "-c", "ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -5"], capture_output=True, text=True).stdout.split()
        ws.on_event = None
    except Exception as e:
        res["error"] = repr(e)
    finally:
        if hog: hog.kill()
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
    a.rounds = a.rounds
    perf.guard_no_other_dev_instance_running()
    out = []
    import os
    mins = next((int(kv.split("=")[1]) for kv in os.environ.get("BOAZ_ENV", "").split() if kv.startswith("MAPTOUR_MINUTES=")), 0)
    if mins:
        variants = [("boaz-noblock", "boaz", "-blockTrackers NO"), ("chrome", "chrome", "")]
        if "MAPTOUR_ON=1" in os.environ.get("BOAZ_ENV", ""): variants.insert(0, ("boaz", "boaz", ""))
        for label, kind, args in variants:
            os.environ["BOAZ_ARGS"] = args
            out.append(tour(kind, rd, a.url, f"tour{label}", mins) | {"variant": label})
            (rd / "maptour.json").write_text(json.dumps(out, indent=1))
        return
    for r in range(a.rounds):
        for label, kind, args in (("boaz", "boaz", ""), ("boaz-noblock", "boaz", "-blockTrackers NO"), ("chrome", "chrome", "")):
            os.environ["BOAZ_ARGS"] = args
            out.append(run(kind, rd, a.url, f"ms{label}{r}", a.seconds) | {"variant": label})
            print(json.dumps({k: v for k, v in out[-1].items() if k != "flags"}, indent=1), flush=True)
    (rd / "mapstress.json").write_text(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
