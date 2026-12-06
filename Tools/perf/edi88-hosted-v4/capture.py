import ctypes
import http.client
import json
import os
import re
import signal
import subprocess as sp
import sys
import threading
import time
import urllib.parse as url
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

scenario, kind, sim, app, out = sys.argv[1:]
out = Path(out).resolve()
out.mkdir(parents=True, exist_ok=True)
bundle = "com.chenkahana.boaz"
instrument = {"time": "Time Profiler", "alloc": "Allocations"}[kind]
flags, marks, network = {}, {}, []
base = "http://127.0.0.1:18788"
lock = threading.Lock()

def event(name, **fields):
    with lock:
        with (out / "events.jsonl").open("a") as f:
            f.write(json.dumps({"event": name, "wall": time.time(), **fields}) + "\n")
    print(name, fields, flush=True)

def command(args, **kw):
    return sp.run(args, text=True, stdout=sp.PIPE, stderr=sp.STDOUT, timeout=kw.pop("timeout", 35), **kw)

def group(args, log):
    f = open(out / log, "a")
    try:
        return sp.Popen(args, stdout=f, stderr=sp.STDOUT, stdin=sp.DEVNULL, start_new_session=True)
    finally:
        f.close()

def stop(p, sig=signal.SIGINT, grace=42):
    if p is None or p.poll() is not None:
        return None if p is None else p.returncode
    for s, timeout in [(sig, grace), (signal.SIGTERM, 6), (signal.SIGKILL, 3)]:
        try:
            os.killpg(p.pid, s)
            event("signal", pid=p.pid, signal=s.name, grace=timeout)
        except ProcessLookupError:
            pass
        try:
            return p.wait(timeout=timeout)
        except sp.TimeoutExpired:
            pass
    return None

class Notice:
    def __init__(self, name):
        self.token = ctypes.c_int()
        self.lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        self.lib.notify_register_check.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_int)]
        self.lib.notify_check.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
        if self.lib.notify_register_check(name.encode(), ctypes.byref(self.token)) != 0:
            raise RuntimeError("Darwin notification registration failed")
        self.fired()  # Initial notify_check is true by contract, not a recorder event.

    def fired(self):
        value = ctypes.c_int()
        return self.lib.notify_check(self.token, ctypes.byref(value)) == 0 and bool(value.value)

    def close(self):
        self.lib.notify_cancel(self.token)

class Trace:
    def __init__(self, label, target, seconds):
        self.path = out / (label + ".trace")
        self.label = label
        self.seconds = seconds
        self.start = None
        name = "com.chenkahana.boaz.edi88." + os.urandom(12).hex()
        self.note = Notice(name)
        cmd = ["xcrun", "xctrace", "record", "--device", sim, "--template", instrument,
               "--time-limit", f"{seconds}s", "--no-prompt", "--notify-tracing-started", name,
               "--output", str(self.path), *target]
        self.proc = group(cmd, label + ".recorder.log")
        event("recorder-spawn", label=label, pid=self.proc.pid, target=target, output=str(self.path))

    def wait_start(self, seconds=65):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if self.note.fired():
                self.start = time.time()
                event("recorder-start-notified", label=self.label)
                return True
            if self.proc.poll() is not None:
                break
            time.sleep(.1)
        event("recorder-start-not-observed", label=self.label, rc=self.proc.poll())
        return False

    def finish(self):
        if self.start is not None:
            # The CLI normally saves on its own. If it misses the requested limit,
            # ask for a clean stop and allow up to 42 s for the trace bundle to finalize.
            remaining = max(0, self.start + self.seconds + 4 - time.time())
            try:
                self.proc.wait(timeout=remaining)
            except sp.TimeoutExpired:
                pass
        else:
            event("recorder-start-deadline", label=self.label)
        rc = stop(self.proc)
        self.note.close()
        event("recorder-exit", label=self.label, rc=rc)
        return rc

def export(trace):
    if not trace.path.is_dir():
        event("trace-path-missing", label=trace.label)
        return {}
    toc = out / (trace.label + ".toc.xml")
    try:
        c = command(["xcrun", "xctrace", "export", "--input", str(trace.path), "--toc", "--output", str(toc)], timeout=30)
        (out / (trace.label + ".toc.log")).write_text(c.stdout)
        if c.returncode != 0:
            return {}
        root = ET.parse(toc).getroot()
        tables = sorted({t.attrib.get("schema", "") for t in root.iter("table")})
        wanted = [s for s in tables if (s == "time-profile" if kind == "time" else re.search(r"alloc|malloc", s, re.I))]
        event("trace-tables", label=trace.label, all=tables, exported=wanted)
        counts = {}
        for scheme in wanted[:5]:
            if not re.fullmatch(r"[A-Za-z0-9_-]+", scheme):
                continue
            file = out / f"{trace.label}.{scheme}.sample.xml"
            xpath = '/trace-toc/run/data/table[@schema="' + scheme + '"]'
            c = command(["xcrun", "xctrace", "export", "--input", str(trace.path), "--xpath", xpath,
                         "--output", str(file)], timeout=38)
            (out / (trace.label + "." + scheme + ".export.log")).write_text(c.stdout)
            if c.returncode == 0:
                count = 0
                for _, node in ET.iterparse(file, events=("end",)):
                    count += node.tag == "row"
                    node.clear()
                counts[scheme] = count
        return counts
    except (OSError, ValueError, ET.ParseError, sp.TimeoutExpired) as error:
        event("trace-export-error", label=trace.label, error=str(error))
        return {}

def checked(args, timeout=60):
    r = command(args, timeout=timeout)
    if r.returncode:
        raise RuntimeError(f"{args!r}: {r.stdout[-4000:]}")
    return r.stdout.strip()

def simctl(*args, timeout=60):
    return checked(["xcrun", "simctl", *args], timeout=timeout)

def retry(label, fn, seconds=120):
    end = time.monotonic() + seconds
    last = None
    while time.monotonic() < end:
        try:
            v = fn()
            if v:
                return v
        except (OSError, RuntimeError, ValueError, sp.TimeoutExpired) as e:
            last = str(e)
        time.sleep(.4)
    raise TimeoutError(f"{label} did not become ready in {seconds}s; last={last}")

def container(kind_):
    return retry(kind_ + " app container", lambda: simctl("get_app_container", sim, bundle, kind_, timeout=22), 125)

def screenshot(name):
    try:
        simctl("io", sim, "screenshot", str(out / (name + ".png")), timeout=15)
    except (RuntimeError, sp.TimeoutExpired) as e:
        event("screenshot-failed", detail=str(e))

gate = threading.Event()
html = '<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">'
svg_head = b'<svg width="320" height="80" xmlns="http://www.w3.org/2000/svg"><rect width="320" height="80" fill="#6575dd"/><!--'
svg = svg_head + b"x" * (256*1024-len(svg_head)-len(b"--></svg>")) + b"--></svg>"
# Use one site-local shaped response, not system-wide network changes.
def page(name):
    tail = """
<script>
const workload = location.pathname.substring(1);
function send(data) { navigator.sendBeacon('/report', JSON.stringify({workload, ...data})); }
addEventListener('load', () => requestAnimationFrame(() => requestAnimationFrame(() => {
  const n = performance.getEntriesByType('navigation')[0];
  const asset = performance.getEntriesByName(location.origin + '/slow.svg')[0];
  send({stage:'paint', ttfb:n.responseStart, load:n.loadEventEnd,
        assetMs:asset ? asset.responseEnd - asset.responseStart : null,
        bytes:asset ? asset.encodedBodySize : null});
  if (workload !== 'scroll') return;
  fetch('/scroll-go').then(r=>r.text()).then(value=>{
    if(value!=='go') return;
    const ys=[], deltas=[]; let t0, prev;
    function step(t) {
      if(!t0)t0=t;
      if(prev)deltas.push(t-prev); prev=t;
      scrollTo(0, 75 * Math.floor((t-t0)/16));
      ys.push(scrollY);
      if(t-t0<6000) requestAnimationFrame(step);
      else send({stage:'scroll', frames:ys.length, y:Math.max(...ys),
                 elapsed:t-t0, slowFrames:deltas.filter(d=>d>33.4).length});
    }
    requestAnimationFrame(step);
  });
})));
</script>"""
    cards = "".join(f"<article>Boaz fixture {name} {i}</article>" for i in range(160))
    return (html + f"<title>Boaz {name}</title><h1>Boaz {name}</h1>"
           + "<style>article{height:150px;margin:8px;background:linear-gradient(45deg,#e4e5ff,#dfeee5);font:22px system-ui}</style>"
           + ('<img src="/slow.svg" alt="Throttled asset">' if name == "slow" else "") + cards + tail).encode()

class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *unused):
        pass
    def send(self, code, data, ctype, paced=False):
        self.send_response(code)
        self.send_header("Content-Type",ctype)
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.end_headers()
        if not paced:
            self.wfile.write(data)
        else:
            start = time.monotonic()
            for offset in range(0,len(data),8192):
                b = data[offset:offset+8192]
                self.wfile.write(b)
                self.wfile.flush()
                budget = start + min(offset+len(b),len(data))/98304
                time.sleep(max(0,budget-time.monotonic()))
    def do_GET(self):
        route = url.urlsplit(self.path).path
        event("fixture-get", path=route)
        if route in ("/alpha","/beta","/scroll"):
            self.send(200,page(route[1:]),"text/html; charset=UTF-8")
        elif route in ("/slow","/slow.svg"):
            c = http.client.HTTPConnection("127.0.0.1", origin.server_port, timeout=5)
            try:
                c.request("GET",route)
                response=c.getresponse()
                data=response.read()
                time.sleep(.650)
                self.send(response.status,data,response.getheader("Content-Type"),paced=route=="/slow.svg")
                event("proxy-sent",path=route,bytes=len(data))
            finally:
                c.close()
        elif route == "/scroll-go":
            self.send(200,b"go" if gate.wait(180) else b"timeout","text/plain")
        else:
            self.send(204,b"","text/plain")
    def do_POST(self):
        data = json.loads(self.rfile.read(min(16384,int(self.headers["Content-Length"]))))
        data["wall"] = time.time()
        with lock:
            marks[(data["workload"],data["stage"])] = data
        event("page-report", report=data)
        self.send(204,b"","text/plain")

class ReuseServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

class Upstream(Fixture):
    def do_GET(self):
        if self.path == "/slow":
            self.send(200,page("slow"),"text/html; charset=UTF-8")
        elif self.path == "/slow.svg":
            self.send(200,svg,"image/svg+xml")
        else:
            self.send(404,b"not found","text/plain")

trace = server = origin = None
result={"case":scenario,"instrument":instrument,"verified":False}
try:
    command(["xcrun","simctl","uninstall",sim,bundle],timeout=45)
    simctl("install",sim,app,timeout=95)
    installed = Path(container("app"))
    data = Path(container("data"))
    event("container-ready",executables=sorted(x.name for x in installed.iterdir() if x.is_file()),data=True)
    if scenario == "cold":
        exe = installed / "Boaz"
        if not exe.is_file():
            raise RuntimeError("installed Boaz executable missing")
        # Reuse the actual cold-launch syntax from the first successful capture. The fallback uses
        # the exact installed executable (not the ambiguous .app folder and not a build-side path).
        for i,target in enumerate((bundle,str(exe)),1):
            trace = Trace(f"cold-{kind}-{i}",["--launch","--",target],23)
            started = trace.wait_start()
            if started:
                screenshot(f"cold-{i}")
            rc=trace.finish()
            counts=export(trace)
            toc=out / f"cold-{kind}-{i}.toc.xml"
            product=toc.exists() and bool(re.search(r'Boaz|com\.chenkahana\.boaz',toc.read_text(errors="replace"),re.I))
            event("cold-evidence", target=target, recorder_notified=started, target_found=product, counts=counts,rc=rc)
            if product and sum(counts.values())>0:
                result.update(verified=True,samples=counts,launchTarget=target)
                break
            trace = None
            command(["xcrun","simctl","terminate",sim,bundle],timeout=25)
    else:
        origin=ReuseServer(("127.0.0.1",0),Upstream)
        threading.Thread(target=origin.serve_forever,daemon=True).start()
        server=ReuseServer(("127.0.0.1",18788),Fixture)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        docs=data/"Documents"; docs.mkdir(exist_ok=True)
        mlog=docs/"edi88-model.jsonl"
        cmdfile=docs/"edi88-command.txt"
        # This launches the app directly, with a small simulator-only launch-argument driver.
        launch=simctl("launch",sim,bundle,"-EDI88Hosted",timeout=90)
        event("direct-launch",output=launch)
        pid=int(launch.rsplit(":",1)[1].strip())
        def model(token="", stage="library-ready"):
            if not mlog.exists(): return None
            for ln in mlog.read_text().splitlines()[::-1]:
                try: obj=json.loads(ln)
                except ValueError: continue
                if obj["event"]==stage and obj["token"]==token and obj["pid"]==pid:
                    return obj
            return None
        def open_page(name,tag):
            dest=base+"/"+name
            tmp=cmdfile.with_suffix(".tmp")
            tmp.write_text(tag+"\n"+dest)
            tmp.replace(cmdfile)
            def active():
                x=model(tag,"settled")
                return x if x and x["active"]==dest and x.get("activeID") and dest in x["tabs"] else None
            v=retry("active "+name,active,65)
            event("active-tab-verified",model=v)
            return v
        def page_mark(name,stage="paint",limit=70):
            return retry(name+" "+stage,lambda:marks.get((name,stage)),limit)
        retry("Boaz library",model,160)
        startpage="scroll" if scenario=="scroll" else "alpha"
        a=open_page(startpage,"seed-a")
        page_mark(startpage)
        if scenario=="switch":
            b=open_page("beta","seed-b")
            page_mark("beta")
            assert a["activeID"]!=b["activeID"] and len(b["tabs"])==2
        screenshot("verified-seed")
        trace=Trace(f"{scenario}-{kind}",["--attach",str(pid)],120 if scenario=="switch" else 55)
        if not trace.wait_start(): raise RuntimeError("no recorder start")
        start=time.time()
        if scenario=="switch":
            captures=[open_page(p,f"switch-{i}") for i,p in enumerate(("alpha","beta","alpha","beta"))]
            expected=[a["activeID"],b["activeID"]]*2
            assert [m["activeID"] for m in captures]==expected and all(len(m["tabs"])==2 for m in captures)
            selected=[model(f"switch-{i}","selected")["elapsed_ms"] for i in range(4)]
            result["workload"]={"modelSelectionMs":selected,"sameRetainedIDs":True}
        elif scenario=="scroll":
            gate.set()
            p=page_mark("scroll","scroll",24)
            assert p["frames"]>10 and p["y"]>1000
            result["workload"]=p
        else:
            open_page("slow","throttle")
            p=page_mark("slow","paint",30)
            assert p["ttfb"]>=550 and p["bytes"]==len(svg) and p["assetMs"]>=2000
            result["workload"]=p
        end=time.time()
        assert trace.start<=start<end<=trace.start+trace.seconds
        assert trace.proc.poll() is None, "recorder quit before action completed"
        event("workload-overlap",recordingStart=trace.start,actionStart=start,actionEnd=end)
        screenshot("workload-complete")
        rc=trace.finish()
        counts=export(trace)
        result.update(verified=sum(counts.values())>0,samples=counts,boazPID=pid,
                      actionStart=start,actionEnd=end,recordingStart=trace.start)
except Exception as e:
    result["error"]=f"{type(e).__name__}: {e}"
    event("capture-error",**result)
    if trace is not None and trace.proc.poll() is None:
        trace.finish()
        result["partialSamples"]=export(trace)
finally:
    if "mlog" in locals() and mlog.exists():
        (out/"model.jsonl").write_bytes(mlog.read_bytes())
    if server:
        gate.set()
        server.shutdown()
        server.server_close()
    if origin:
        origin.shutdown()
        origin.server_close()
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    event("disposition",**result)
