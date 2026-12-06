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
instrument = {"time": "Time Profiler", "alloc": "Allocations", "launch": "App Launch"}[kind]
flags, marks, network = {}, {}, []
base = "http://127.0.0.1:18788"
lock = threading.Lock()

def event(event_name, **fields):
    with lock:
        with (out / "events.jsonl").open("a") as f:
            f.write(json.dumps({"event": event_name, "wall": time.time(), **fields}) + "\n")
    print(event_name, fields, flush=True)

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
    if name in ("alpha","beta"):
        color = "#df2626" if name=="alpha" else "#2544ed"
        return (html+f'<style>html,body{{background:{color};color:white}}</style><title>Boaz {name}</title><h1>Boaz {name}</h1>'+tail).encode()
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

trace=server=origin=None
result={"case":scenario,"instrument":instrument,"verified":False}
tools=Path(os.environ["EDI88_PROBE_BIN"])
def read_frame(name, mode):
    path=out/(name+".png")
    start=time.time()
    simctl("io",sim,"screenshot",str(path),timeout=8)
    end=time.time()
    label=checked([str(tools/"screen"),mode,str(path)],timeout=10)
    event("screen-sample",name=name,path=path.name,sampleStart=start,sampleEnd=end,reading=label)
    return label,start,end

def cold_frame():
    # An independently observable upper bound if the App Launch template lacks a supported table.
    baseline=read_frame("before-launch","text")
    def welcome(text):
        t=" ".join(text.lower().split())
        return "welcome to boaz" in t or ("welcome to" in t and "boaz" in t) or "no tab open" in t
    if welcome(baseline[0]):
        raise RuntimeError("welcome is visible before launch; invalid control")
    send=time.time()
    proc=group(["xcrun","simctl","launch",sim,bundle],"direct-cold-launch.log")
    negative=baseline
    try:
        for i in range(32):
            frame=read_frame(f"cold-frame-{i:02}","text")
            if welcome(frame[0]):
                proc.wait(timeout=30)
                if proc.returncode != 0: raise RuntimeError("simctl launch failed")
                raw=(out/"direct-cold-launch.log").read_text()
                ids=re.findall(re.escape(bundle)+r":\s*(\d+)",raw)
                if not ids: raise RuntimeError("app PID missing from launch receipt")
                pid=int(ids[-1])
                try:
                    origin=float(checked([str(tools/"process-start"),str(pid)],timeout=5))
                    if not send-1<=origin<=frame[2]: raise ValueError("process epoch not in capture")
                    method="process-start"
                except (ValueError,RuntimeError,sp.TimeoutExpired):
                    origin=send
                    method="simctl-command-dispatch"
                result.update(verified=True,method=method,boazPID=pid,
                    identifiableWelcomeFrameBoundsMs=[round(max(0,negative[1]-origin)*1000,2),round((frame[2]-origin)*1000,2)],
                    screenshotSampleWidthMs=round((frame[2]-frame[1])*1000,2),
                    matchText=frame[0],endpoint="first identifiable rendered Boaz screen; not exact compositor event")
                return
            negative=frame
        raise TimeoutError("Boaz Welcome text never appeared in screenshot sample")
    finally:
        if proc.poll() is None: stop(proc,grace=5)

def launch_template():
    t=Trace("app-launch",["--launch","--",bundle],22)
    try:
        t.wait_start()
        rc=t.finish()
    finally:
        if t.proc.poll() is None: t.finish()
    toc=out/"app-launch.toc.xml"
    result["traceExit"]=rc
    if not t.path.is_dir(): return
    c=command(["xcrun","xctrace","export","--input",str(t.path),"--toc","--output",str(toc)],timeout=35)
    (out/"app-launch.toc.log").write_text(c.stdout)
    if c.returncode: return
    root=ET.parse(toc).getroot()
    tables=sorted({x.get("schema","") for x in root.iter("table")})
    targets=[x for x in tables if re.search(r"(app.?launch|life.?cycle|first.?frame|render|launch)",x,re.I)]
    result["schemas"]=tables
    for schema in targets[:7]:
        if not re.fullmatch(r"[A-Za-z0-9_-]+",schema): continue
        f=out/(schema+".xml")
        try:
            c=command(["xcrun","xctrace","export","--input",str(t.path),"--xpath",
                       '/trace-toc/run/data/table[@schema="'+schema+'"]',"--output",str(f)],timeout=22)
            (out/(schema+".log")).write_text(c.stdout)
        except sp.TimeoutExpired:
            event("launch-export-timeout",schema=schema)
    # Do not infer first frame from trace duration or a schema name. Post-review must identify explicit endpoints.
    result["needsSemanticReview"]=True

def report_mark(name,stage="paint",limit=75):
    return retry(name+" "+stage,lambda:marks.get((name,stage)),limit)

def memory(tag,pid):
    captured={"wall":time.time(),"boazPID":pid}
    for name,args,secs in [("vmmap",["/usr/bin/vmmap","-summary",str(pid)],28),
                           ("heap",["/usr/bin/heap","-s",str(pid)],18),
                           ("rss",["/bin/ps","-o","rss=","-p",str(pid)],6)]:
        try:
            r=command(args,timeout=secs)
            (out/f"memory-{tag}.{name}.txt").write_text(r.stdout)
            captured[name+"Exit"]=r.returncode
            if name=="vmmap" and not r.returncode:
                hit=re.search(r"(?im)^Physical footprint:\s*([\d.]+)\s*([KMGT]?)(?:i?B)?\b",r.stdout)
                if hit:
                    captured["physicalFootprintBytes"]=round(float(hit[1])*1024**{"":0,"K":1,"M":2,"G":3,"T":4}[hit[2].upper()])
            if name=="rss" and not r.returncode and r.stdout.strip().isdigit():
                captured["rssBytes"]=int(r.stdout.strip())*1024
        except (OSError,sp.TimeoutExpired) as e:
            (out/f"memory-{tag}.{name}.txt").write_text(str(e))
    result.setdefault("memory",{})[tag]=captured
    event("memory-snapshot",phase=tag,**captured)
def staged(pid, data):
    global server,origin
    origin=ReuseServer(("127.0.0.1",0),Upstream)
    threading.Thread(target=origin.serve_forever,daemon=True).start()
    server=ReuseServer(("127.0.0.1",18788),Fixture)
    threading.Thread(target=server.serve_forever,daemon=True).start()

def count_bz_rows(f,pid):
    """Only count unambiguous Boaz samples for an all-processes fallback."""
    seen=set()
    direct=matched=0
    for _,node in ET.iterparse(f,events=("end",)):
        if node.tag=="process":
            fmt=node.get("fmt","")
            if "boaz" in fmt.lower() and str(pid) in fmt:
                direct+=1
                if node.get("id"): seen.add(node.get("id"))
            elif node.get("ref") in seen:
                direct+=1
        if node.tag=="row":
            matched+=direct>0
            direct=0
            node.clear()
    return matched

mlog=None
try:
    command(["xcrun","simctl","uninstall",sim,bundle],timeout=45)
    simctl("install",sim,app,timeout=95)
    installed=Path(container("app"))
    data=Path(container("data"))
    event("container-ready",app=installed.name)
    if scenario=="cold-frame":
        cold_frame()
    elif scenario=="app-launch":
        launch_template()
    else:
        staged(None,data)
        docs=data/"Documents"; docs.mkdir(exist_ok=True)
        mlog=docs/"edi88-model.jsonl"
        command_file=docs/"edi88-command.txt"
        launched=simctl("launch",sim,bundle,"-EDI88Hosted",timeout=85)
        pid=int(re.findall(re.escape(bundle)+r":\s*(\d+)",launched)[-1])
        result["boazPID"]=pid
        event("direct-launch",pid=pid)
        def model(token="",stage="library-ready"):
            if not mlog.exists(): return None
            for line in mlog.read_text().splitlines()[::-1]:
                try: item=json.loads(line)
                except ValueError: continue
                if item["token"]==token and item["event"]==stage and item["pid"]==pid:return item
            return None
        def issue(name,token):
            dest=base+"/"+name
            tmp=command_file.with_suffix(".tmp")
            t=time.time()
            tmp.write_text(f"{token}\n{dest}")
            tmp.replace(command_file)
            event("model-command",token=token,dispatch=t,target=dest)
            return t
        def active(name,token,limit=32):
            def go():
                m=model(token,"settled")
                return m if m and m["active"]==base+"/"+name and m["activeID"] and base+"/"+name in m["tabs"] else None
            return retry("active "+name,go,limit)
        def tab(name,token):
            issue(name,token)
            x=active(name,token)
            event("active-tab-verified",model=x)
            return x
        retry("library initialized",model,165)
        if scenario=="memory":
            memory("launch",pid)
            trace=Trace("attached-boaz-allocations",["--attach",str(pid)],24)
            trace.wait_start(seconds=42)
            rc=trace.finish()
            counts=export(trace)
            result.update(allocationRows=counts,allocationRecorderExit=rc,allocationSamplesVerified=sum(counts.values())>0)
            try:
                gate.set()
                tab("scroll","mem-scroll")
                report_mark("scroll")
                p=report_mark("scroll","scroll",38)
                if p["y"]<=1000: raise RuntimeError("scroll movement not verified")
                result["scroll"]=p
                memory("after-scroll",pid)
            except Exception as e:
                result["scrollError"]=str(e)
            try:
                a=tab("alpha","mem-alpha");report_mark("alpha")
                b=tab("beta","mem-beta");report_mark("beta")
                ret=tab("alpha","mem-return")
                if not (ret["activeID"]==a["activeID"] and a["activeID"]!=b["activeID"]):
                    raise RuntimeError("did not switch to a retained tab")
                result["retainedSwitch"]=True
                screenshot("memory-after-retained-switch")
                memory("after-switch",pid)
            except Exception as e:
                result["switchError"]=str(e)
            result["verified"]=sum(counts.values())>0 or all(
                "physicalFootprintBytes" in result["memory"].get(p,{}) for p in ("launch","after-scroll","after-switch"))
        else:
            a=tab("alpha","seed-a");report_mark("alpha")
            b=tab("beta","seed-b");report_mark("beta")
            if a["activeID"]==b["activeID"]: raise RuntimeError("expected two distinct tabs")
            ids=dict(alpha=a["activeID"],beta=b["activeID"])
            seed=read_frame("visible-seed-beta","color")
            if seed[0]!="beta": raise RuntimeError("seed Beta color not visible")
            match_label="switch-app"
            trace=Trace(match_label,["--attach",str(pid)],95)
            if not trace.wait_start(seconds=45):
                trace.finish()
                match_label="switch-all-fallback"
                trace=Trace(match_label,["--all-processes"],95)
                if not trace.wait_start(seconds=45):
                    raise RuntimeError("neither app attach nor system recorder confirmed start")
            result["targetMode"]=match_label
            measurements=[]
            action_start=time.time()
            for idx,name in enumerate(("alpha","beta","alpha")):
                if not trace.start or trace.proc.poll() is not None or time.time()>trace.start+trace.seconds-12:
                    event("stop-switch-before-end",completed=len(measurements))
                    break
                token=f"switch-{idx}"
                sent=issue(name,token)
                negative=None
                latest=None
                stop_at=time.monotonic()+11
                while time.monotonic()<stop_at:
                    observation=read_frame(f"{token}-{len(list(out.glob(token+'-*.png'))):02}","color")
                    if observation[0]==name:
                        latest=observation
                        break
                    negative=observation
                if not latest:
                    event("target-color-not-observed",token=token)
                    break
                settled=active(name,token,limit=8)
                if settled["activeID"]!=ids[name]:
                    event("retained-id-mismatch",token=token,selected=settled["activeID"],expected=ids[name])
                    break
                before=model(token,"before-select")
                if not before: raise RuntimeError("model invocation timestamp missing")
                t0=before["wall"]
                # A screenshot reports its acquisition interval, not an exact frame timestamp.
                lo=max(0,((negative[1] if negative else t0)-t0)*1000)
                hi=(latest[2]-t0)*1000
                if hi<0: raise RuntimeError("visible switch preceded invocation timestamp")
                row={"target":name,"nativeSelectionToVisibleBoundsMs":[round(lo,2),round(hi,2)],
                     "deliveryAndVisibleUpperBoundMs":round((latest[2]-sent)*1000,2),
                     "observationWallEnd":latest[2]}
                measurements.append(row)
                event("verified-retained-switch",**row)
            action_end=time.time()
            result.update(switches=measurements,recordingStart=trace.start,actionStart=action_start,actionEnd=action_end)
            rc=trace.finish();counts=export(trace)
            toc=out/(match_label+".toc.xml")
            toctext=toc.read_text(errors="replace") if toc.exists() else ""
            if match_label=="switch-app":
                boaz_rows=counts.get("time-profile",0) if "Boaz" in toctext and str(pid) in toctext else 0
            else:
                sample=out/(match_label+".time-profile.sample.xml")
                boaz_rows=count_bz_rows(sample,pid) if sample.exists() else 0
            result.update(samples=counts,boazRows=boaz_rows,recorderExit=rc,
                        verified=bool(measurements and boaz_rows and trace.start<=action_start<=action_end<=trace.start+trace.seconds))
except Exception as e:
    result["error"]=f"{type(e).__name__}: {e}"
    event("capture-error",**result)
    if trace is not None and trace.proc.poll() is None:
        trace.finish()
        result["partialSamples"]=export(trace)
finally:
    if mlog and mlog.exists():
        (out/"model.jsonl").write_bytes(mlog.read_bytes())
    if server:
        gate.set()
        server.shutdown();server.server_close()
    if origin:
        origin.shutdown();origin.server_close()
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    event("disposition",**result)
