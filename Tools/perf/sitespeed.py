#!/usr/bin/env python3
"""Hosted-Mac page-load profiler: Boaz (blocking on / off) vs Google Chrome on the same runner, same run.
Cold loads (fresh profile, cleared cache) of real sites over CDP. Reports FCP, LCP, load, request counts, bytes,
blocked requests, long tasks and the slowest requests, so a gap can be traced to network, blocking or renderer.
Hosted-VM numbers are never Chen-machine results; this finds *where* the time goes."""
import json, os, pathlib, shutil, statistics, subprocess, sys, tempfile, threading, time, urllib.request, http.server
from urllib.parse import urlparse

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "chromium"))
import perf  # noqa
import automation_client as ac  # noqa

SITES = {"ebay": "https://www.ebay.com/", "amazon": "https://www.amazon.com/", "nyt": "https://www.nytimes.com/"}  # amazon/nyt serve a bot wall to datacenter IPs: only eBay is a valid comparison
OBSERVER = """
(() => { const m = window.__m = {fcp:null, lcp:null, longtasks:0, longms:0, cls:0};
 try { new PerformanceObserver(l => { for (const e of l.getEntries()) if (e.name==='first-contentful-paint') m.fcp=e.startTime; }).observe({type:'paint', buffered:true}); } catch(e){}
 try { new PerformanceObserver(l => { for (const e of l.getEntries()) m.lcp=e.startTime; }).observe({type:'largest-contentful-paint', buffered:true}); } catch(e){}
 try { new PerformanceObserver(l => { for (const e of l.getEntries()) { m.longtasks++; m.longms += e.duration; } }).observe({type:'longtask', buffered:true}); } catch(e){}
 try { new PerformanceObserver(l => { for (const e of l.getEntries()) if(!e.hadRecentInput) m.cls+=e.value; }).observe({type:'layout-shift', buffered:true}); } catch(e){}
})();
"""

def measure(ws, url, settle=6.0, limit=40.0):
    reqs, fin, fail, resp = {}, {}, {}, {}
    state = {"load": None, "dcl": None}
    def on(msg):
        m, p = msg.get("method"), msg.get("params", {})
        if m == "Network.requestWillBeSent":
            reqs[p["requestId"]] = dict(url=p["request"]["url"], t=p["timestamp"], type=p.get("type"))
        elif m == "Network.responseReceived":
            r = p["response"]; resp[p["requestId"]] = dict(status=r.get("status"), proto=r.get("protocol"), cache=r.get("fromDiskCache") or r.get("fromServiceWorker"),
                                                            timing=r.get("timing"), t=p["timestamp"], mime=r.get("mimeType"))
        elif m == "Network.loadingFinished":
            fin[p["requestId"]] = dict(t=p["timestamp"], bytes=p.get("encodedDataLength", 0))
        elif m == "Network.loadingFailed":
            fail[p["requestId"]] = dict(t=p["timestamp"], err=p.get("errorText"), blocked=p.get("blockedReason"))
        elif m == "Page.loadEventFired": state["load"] = p["timestamp"]
        elif m == "Page.domContentEventFired": state["dcl"] = p["timestamp"]
    ws.on_event = on
    ws.call("Network.enable"); ws.call("Page.enable"); ws.call("Performance.enable")
    ws.call("Network.setCacheDisabled", cacheDisabled=False)
    ws.call("Network.clearBrowserCache"); ws.call("Network.clearBrowserCookies")
    ws.call("Page.addScriptToEvaluateOnNewDocument", source=OBSERVER)
    t0 = time.monotonic()
    ws.call("Page.navigate", url=url)
    while time.monotonic() - t0 < limit and state["load"] is None:
        ws.call("Runtime.evaluate", expression="1"); time.sleep(0.1)
    end = time.monotonic() + settle
    while time.monotonic() < end:
        ws.call("Runtime.evaluate", expression="1"); time.sleep(0.1)
    page = ws.call("Runtime.evaluate", expression="JSON.stringify({m:window.__m, href:location.href, title:document.title, n:performance.getEntriesByType('navigation')[0] && {ttfb:performance.getEntriesByType('navigation')[0].responseStart, dcl:performance.getEntriesByType('navigation')[0].domContentLoadedEventEnd, load:performance.getEntriesByType('navigation')[0].loadEventEnd}})", returnByValue=True)
    page = json.loads(page["result"]["value"])
    metrics = {x["name"]: x["value"] for x in ws.call("Performance.getMetrics")["metrics"]}
    first = min((r["t"] for r in reqs.values()), default=0)
    host = urlparse(url).hostname.split(".", 1)[-1]
    third = sum(1 for r in reqs.values() if host not in (urlparse(r["url"]).hostname or ""))
    blocked = [f for f in fail.values() if f.get("blocked") or "BLOCKED" in (f.get("err") or "")]
    slow = sorted(((fin[i]["t"] - r["t"], r["url"][:110], resp.get(i, {}).get("proto")) for i, r in reqs.items() if i in fin), reverse=True)[:8]
    protos = {}
    for r in resp.values(): protos[r.get("proto")] = protos.get(r.get("proto"), 0) + 1
    return dict(requests=len(reqs), finished=len(fin), failed=len(fail), blocked=len(blocked), third_party=third,
                bytes=sum(f["bytes"] for f in fin.values()), protos=protos,
                fcp_ms=page["m"]["fcp"] if page["m"] else None, lcp_ms=page["m"]["lcp"] if page["m"] else None,
                longtasks=page["m"]["longtasks"] if page["m"] else None, longms=page["m"]["longms"] if page["m"] else None,
                ttfb_ms=(page["n"] or {}).get("ttfb"), dcl_ms=(page["n"] or {}).get("dcl"), load_ms=(page["n"] or {}).get("load"),
                last_response_s=round(max((f["t"] for f in fin.values()), default=first) - first, 2),
                script_s=metrics.get("ScriptDuration"), layout_s=metrics.get("LayoutDuration"), task_s=metrics.get("TaskDuration"),
                final=page["href"], title=page["title"], slowest=[(round(a, 2), b, c) for a, b, c in slow])

def pages(port, token=None):
    req = urllib.request.Request(f"http://127.0.0.1:{port}/json/list", headers={"Authorization": f"Bearer {token}"} if token else {})
    return [t for t in json.load(urllib.request.urlopen(req, timeout=10)) if t["type"] == "page"]

def attach(port, token, wait=40):
    end = time.monotonic() + wait
    while time.monotonic() < end:
        try:
            ps = pages(port, token)
            if ps: return ac.Socket(port, "/" + ps[0]["webSocketDebuggerUrl"].split("/", 3)[3], token or "x")
        except Exception: pass
        time.sleep(0.5)
    raise RuntimeError("no page target")

SEED_HOME = None
DIAG = []

def diagnose(home, app):
    lines = []
    for cmd in (["ls", "-laR", str(home / "Library")], ["pgrep", "-fl", "Boaz"], ["sh", "-c", "ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -5"]):
        r = subprocess.run(cmd, capture_output=True, text=True)
        lines.append("$ " + " ".join(cmd) + "\n" + (r.stdout + r.stderr)[-3000:])
    return "\n".join(lines)

def run_boaz(app, blocking, url, blank):
    home = pathlib.Path(tempfile.mkdtemp(prefix="bz-home-")) / "h"
    shutil.copytree(SEED_HOME, home, symlinks=True)
    pid = None
    try:
        if blocking:
            pid = perf.launch_app(app, home, automation=True)
        else:
            args = ["--use-mock-keychain", "-onboardingCompleted", "YES", "-ApplePersistenceIgnoreState", "YES", "-SUEnableAutomaticChecks", "NO",
                    "--boaz-automation", "-blockTrackers", "NO"]
            subprocess.run(["open", "-n", "-a", str(app), "--env", f"HOME={home}", "--env", f"CFFIXED_USER_HOME={home}", "--args", *args], check=True)
            pid = perf.wait_for_pid(app); perf.wait_for_automation_record(home, 30)
        subprocess.run(["open", "-a", str(app), blank], check=True)
        time.sleep(3)
        port, token = ac.connection(str(perf.automation_record_dir(home)))
        ws = attach(port, token)
        return measure(ws, url)
    except (Exception, perf.Abort) as e:
        DIAG.append(dict(blocking=blocking, err=str(e)[:200], diag=diagnose(home, app)))
        raise
    finally:
        if pid:
            try: perf.quit_app(app, pid)
            except Exception: subprocess.run(["kill", "-9", str(pid)])
        subprocess.run(["pkill", "-f", "Boaz Chromium"], capture_output=True)
        shutil.rmtree(home.parent, ignore_errors=True)

def run_chrome(url):
    chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    prof = tempfile.mkdtemp(prefix="chrome-prof-")
    port = 9333
    p = subprocess.Popen([chrome, f"--remote-debugging-port={port}", f"--user-data-dir={prof}", "--no-first-run", "--no-default-browser-check",
                          "--disable-background-networking=false", "about:blank"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        ws = attach(port, None)
        return measure(ws, url)
    finally:
        p.terminate()
        try: p.wait(10)
        except Exception: p.kill()
        shutil.rmtree(prof, ignore_errors=True)

def med(rows, k):
    v = [r[k] for r in rows if r.get(k) is not None]
    return round(statistics.median(v), 1) if v else None

def main():
    dmg, out, n = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), int(sys.argv[3])
    out.mkdir(parents=True, exist_ok=True)
    app = perf.stage_isolated_copy(dmg, out.parent / "stage")
    global SEED_HOME
    SEED_HOME = out.parent / "seedhome"
    perf.seed_home(SEED_HOME, today_tabs=1)
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers(); self.wfile.write(b"<title>blank</title>ok")
        def log_message(self, *a): pass
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H); threading.Thread(target=srv.serve_forever, daemon=True).start()
    blank = f"http://127.0.0.1:{srv.server_port}/"
    configs = {"chrome": lambda u: run_chrome(u), "boaz_block_on": lambda u: run_boaz(app, True, u, blank), "boaz_block_off": lambda u: run_boaz(app, False, u, blank)}
    res = {s: {c: [] for c in configs} for s in SITES}
    errors = []
    for i in range(n + 1):  # first round is a discarded warm-up
        for s, u in SITES.items():
            for c, fn in configs.items():
                try:
                    r = fn(u); r["warmup"] = i == 0
                    print("SAMPLE", s, c, i, json.dumps({k: r[k] for k in ("fcp_ms", "lcp_ms", "load_ms", "requests", "blocked", "bytes", "final")}), flush=True)
                    if i > 0: res[s][c].append(r)
                    else: res[s].setdefault("_warm_" + c, r)
                except (Exception, perf.Abort) as e:
                    errors.append(dict(site=s, cfg=c, round=i, err=str(e))); print("ERROR", s, c, i, e, flush=True)
        (out / "results.json").write_text(json.dumps(dict(res=res, errors=errors, diag=DIAG), indent=1))
        if DIAG and i == 0 and not any(r for s_ in SITES for r in res[s_]["boaz_block_on"]) and len([e for e in errors if e["cfg"] == "boaz_block_on"]) >= 3:
            print("Boaz never started under automation; stopping after warm-up round"); break
    md = ["| site | config | n | FCP ms | LCP ms | load ms | TTFB ms | requests | blocked | 3rd-party | MB | long-task ms | script s | layout s | last response s |", "|" + "---|" * 15]
    for s in SITES:
        for c in configs:
            rows = res[s][c]
            md.append(f"| {s} | {c} | {len(rows)} | " + " | ".join(str(med(rows, k)) for k in ("fcp_ms", "lcp_ms", "load_ms", "ttfb_ms", "requests", "blocked", "third_party")) +
                      f" | {round(med(rows, 'bytes') / 1e6, 2) if med(rows, 'bytes') else None} | " + " | ".join(str(med(rows, k)) for k in ("longms", "script_s", "layout_s", "last_response_s")) + " |")
    (out / "summary.md").write_text("\n".join(md) + "\n")
    print("\n".join(md))
    if errors: print("ERRORS", json.dumps(errors)[:3000])
main()
