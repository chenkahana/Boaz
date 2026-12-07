import json, os, pathlib, re, subprocess as sp, sys, time
sim, app, out, probe = sys.argv[1:]
out = pathlib.Path(out)
out.mkdir(parents=True, exist_ok=True)
bid = 'com.chenkahana.boaz'
result = {"verified": False, "metric": "first app-side root-view draw callback, not compositor presentation"}
def simctl(*args, timeout=30, env=None):
    return sp.run(["xcrun","simctl",*args], capture_output=True, text=True, timeout=timeout, check=True, env=env).stdout
try:
    simctl("install",sim,app,timeout=60)
    data = pathlib.Path(simctl("get_app_container",sim,bid,"data").strip())
    marker = data/"Documents/edi88-first-render.json"
    assert not marker.exists(), "launch marker is not fresh"
    launch_env = dict(os.environ, SIMCTL_CHILD_EDI88_FIRST_RENDER="1")
    dispatch = time.time()
    launch_text = simctl("launch",sim,bid,env=launch_env)
    launch_return = time.time()
    (out/"launch.log").write_text(launch_text)
    pid = int(re.search(r":\s*(\d+)\s*$",launch_text).group(1))
    result.update(pid=pid, launchCommandStartedWall=dispatch, launchCommandReturnedWall=launch_return)
    proc = sp.run([probe,str(pid)],capture_output=True,text=True,timeout=8)
    (out/"process-start.log").write_text(proc.stdout+proc.stderr)
    deadline = time.monotonic()+60
    while not marker.is_file() and time.monotonic()<deadline:
        time.sleep(0.1)
    if not marker.is_file():
        raise TimeoutError("no root-view draw marker after 60 seconds")
    info = json.loads(marker.read_text())
    (out/"render-marker.json").write_text(json.dumps(info,indent=2)+"\n")
    wall = float(info["wall"])
    assert info["event"] == "root-view-first-draw" and int(info["pid"]) == pid and dispatch <= wall <= time.time()
    result.update(verified=True, firstRootDrawWall=wall, launchDispatchToRootDrawMs=round((wall-dispatch)*1000,3))
    if proc.returncode==0:
        started=float(proc.stdout.strip())
        result["kernelProcessStartWall"]=started
        if dispatch-0.005 <= started <= min(launch_return+0.005,wall):
            result["kernelProcessStartToRootDrawMs"]=round((wall-started)*1000,3)
        else:
            result["kernelStartRejected"]="kernel start timestamp outside validated launch interval"
    else:
        result["kernelStartUnavailable"]=proc.returncode
except Exception as e:
    result["error"]=f"{type(e).__name__}: {e}"
finally:
    try:
        log=simctl("spawn",sim,"log","show","--last","4m","--style","compact","--predicate",'subsystem == "com.chenkahana.boaz.edi88"',timeout=25)
        (out/"unified-render.log").write_text(log)
    except Exception as e:
        (out/"unified-render.log").write_text(str(e))
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result,sort_keys=True),flush=True)
sys.exit(0 if result["verified"] else 1)
