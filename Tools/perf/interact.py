#!/usr/bin/env python3
"""Tools/perf/interact.py: tab switch (reload or not), scroll smoothness, throttled page load.

Same isolated perf copy and throwaway HOME as perf.py (run after `perf.py prepare`). Uses the development-only
tab control socket and the automation channel, so no Accessibility grant is needed. Results: <run-dir>/interact.json.
"""
import argparse, http.server, json, statistics, sys, threading, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "chromium"))
import perf  # noqa: E402
import automation_client as ac  # noqa: E402

HITS = {}
LOCK = threading.Lock()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        label = self.path.strip("/") or "0"
        with LOCK:
            HITS[label] = HITS.get(label, 0) + 1
        if label == "long":
            body = ("<html><title>Long</title><body style='margin:0'>" +
                    "".join(f"<div style='height:400px;background:hsl({i*7%360},60%,70%)'><img width=300 height=300 "
                            f"src='data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22/%3E'>Block {i}</div>"
                            for i in range(200)) + "</body></html>").encode()
        else:
            body = f"<html><title>Switch {label}</title><body><h1>{label}</h1></body></html>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_a):
        pass


def stats(xs):
    xs = sorted(xs)
    return {"n": len(xs), "median": round(statistics.median(xs), 4), "min": round(xs[0], 4),
            "max": round(xs[-1], 4), "p95": round(xs[min(len(xs) - 1, int(len(xs) * 0.95))], 4)}


SCROLL_JS = """new Promise(r=>{const gaps=[];let last=performance.now(),t0=last;
function f(t){gaps.push(t-last);last=t;window.scrollBy(0,40);
if(t-t0<4000)requestAnimationFrame(f);else r(JSON.stringify({gaps}));}requestAnimationFrame(f);})"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--tabs", type=int, default=8)
    ap.add_argument("--rounds", type=int, default=3)
    args = ap.parse_args()
    run = Path(args.run_dir)
    app = perf._require_app(run)
    perf.guard_no_other_dev_instance_running()
    home = run / "homes" / "interact"
    perf.seed_home(home, today_tabs=0)
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    import subprocess
    subprocess.run(["open", "-n", "-a", str(app), "--env", f"HOME={home}", "--env", f"CFFIXED_USER_HOME={home}",
                    "--args", "--use-mock-keychain", "-onboardingCompleted", "YES", "-ApplePersistenceIgnoreState",
                    "YES", "-SUEnableAutomaticChecks", "NO", "--boaz-automation", "-BoazAutomationControl", "YES",
                    "-boaz.chromium.automation.enabled", "YES"], check=True)
    pid = perf.wait_for_pid(app)
    perf.wait_for_automation_record(home)
    ctl = ac.Control(pid)
    out = {}
    try:
        ctl.wait(60)
        ids = [ctl.open(f"{base}/t{i}") for i in range(args.tabs)]
        time.sleep(3)
        switch, reloads = [], 0
        total = 0
        for r in range(args.rounds):
            for i in ids:
                with LOCK:
                    before = sum(HITS.get(f"t{k}", 0) for k in range(args.tabs))
                t0 = time.monotonic()
                ctl.select(i)
                switch.append(time.monotonic() - t0)
                time.sleep(1.5)
                with LOCK:
                    after = sum(HITS.get(f"t{k}", 0) for k in range(args.tabs))
                reloads += 1 if after > before else 0
                total += 1
        out["tab_switch"] = {"select_call_s": stats(switch), "switches": total, "network_reloads_detected": reloads}
        # Scroll
        lt = ctl.open(f"{base}/long")
        time.sleep(3)
        ctl.select(lt)
        time.sleep(1)
        port, token = ac.connection(str(perf.automation_record_dir(home)))
        req = __import__("urllib.request").request.Request(f"http://127.0.0.1:{port}/json/list",
                                                           headers={"Authorization": f"Bearer {token}"})
        pages = [p for p in json.load(__import__("urllib.request").request.urlopen(req)) if p["type"] == "page"
                 and p["title"] == "Long"]
        ws = ac.Socket(port, "/" + pages[0]["webSocketDebuggerUrl"].split("/", 3)[3], token)
        gaps = json.loads(ws.call("Runtime.evaluate", expression=SCROLL_JS, awaitPromise=True,
                                  returnByValue=True)["result"]["value"])["gaps"][1:]
        out["scroll"] = {"frames": len(gaps), "fps_avg": round(1000 * len(gaps) / sum(gaps), 1),
                         "gap_ms": stats(gaps), "frames_over_33ms": sum(1 for g in gaps if g > 33.4),
                         "frames_over_100ms": sum(1 for g in gaps if g > 100)}
        # Throttled page load (fast 3G-ish: 150 ms RTT, 1.6 Mbps down)
        loads = []
        for url in perf.REAL_SITES[:4]:
            ws.call("Network.enable")
            ws.call("Network.clearBrowserCache")
            ws.call("Network.emulateNetworkConditions", offline=False, latency=150,
                    downloadThroughput=200000, uploadThroughput=100000)
            ws.call("Page.navigate", url=url)
            time.sleep(15)
            v = ws.call("Runtime.evaluate", expression="JSON.stringify((()=>{const n=performance.getEntriesByType('navigation')[0]||{};"
                        "const p=performance.getEntriesByName('first-contentful-paint')[0];return {dcl:n.domContentLoadedEventEnd,"
                        "load:n.loadEventEnd,fcp:p&&p.startTime}})())", returnByValue=True)["result"]["value"]
            loads.append({"url": url, **json.loads(v)})
        out["throttled_page_load_ms"] = loads
    finally:
        try:
            ctl.quit()
        except Exception:
            pass
        httpd.shutdown()
        subprocess.run(["pkill", "-f", str(app)], capture_output=True)
    (run / "interact.json").write_text(json.dumps(out, indent=2))
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
