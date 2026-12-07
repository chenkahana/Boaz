#!/usr/bin/env python3
"""Reads the real menu bar of the built app (System Events accessibility), turns the stall recorder on from the
Develop menu, marks a freeze, and lists what landed in the throwaway home's Library/Logs/Boaz. Hosted Mac only."""
import json, subprocess, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
import perf

def osa(script):
    r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=60)
    return (r.stdout.strip(), r.stderr.strip())

def main():
    run = Path(sys.argv[1])
    app = run / "Boaz.app"
    home = run / "menucheck-home"
    pid = perf.launch_app(app, home)
    time.sleep(12)
    out = {"pid": pid, "process": perf.read_cfbundle_executable(app)}
    out["processes"] = osa('tell application "System Events" to get name of every process whose background only is false')
    q = f'tell application "System Events" to tell (first process whose unix id is {pid}) to '
    out["menubar"] = osa(q + 'get name of every menu bar item of menu bar 1')
    out["develop"] = osa(q + 'get name of every menu item of menu 1 of menu bar item "Develop" of menu bar 1')
    rec = 'menu item "Record Stalls and Hangs (Local File)" of menu 1 of menu bar item "Develop" of menu bar 1'
    mark = 'menu item "Mark Freeze Now (Samples All Processes)" of menu 1 of menu bar item "Develop" of menu bar 1'
    out["mark_enabled_before"] = osa(q + f'get enabled of {mark}')
    out["rec_mark_before"] = osa(q + f'get value of attribute "AXMenuItemMarkChar" of {rec}')
    def alive():
        return subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode == 0
    out["alive_before_click"] = alive()
    marker = time.time()
    ctl = 'menu item "Disable JavaScript" of menu 1 of menu bar item "Develop" of menu bar 1'
    out["click_control_disable_js"] = osa(q + f'click {ctl}')
    time.sleep(3)
    out["alive_after_control"] = alive()
    if out["alive_after_control"]:
        out["click_control_disable_js_again"] = osa(q + f'click {ctl}')
        time.sleep(2)
    out["alive_before_rec"] = alive()
    out["click_rec"] = osa(q + f'click {rec}')
    out["alive_after_click"] = []
    for _ in range(6):
        time.sleep(0.5)
        out["alive_after_click"].append(alive())
    time.sleep(20)
    lg = subprocess.run(["log", "show", "--last", "2m", "--style", "compact", "--predicate",
                         'process == "Boaz Browser" OR eventMessage CONTAINS[c] "Boaz Browser"'],
                        capture_output=True, text=True, timeout=90).stdout.splitlines()
    out["log_tail"] = lg[-60:]
    reports = []
    for d in (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports")):
        for f in sorted(d.glob("*")) if d.exists() else []:
            if f.stat().st_mtime >= marker - 60 and "Boaz" in f.name:
                reports.append(f)
    out["crash_reports"] = [str(f) for f in reports]
    for f in reports[:1]:
        txt = f.read_text(errors="replace")
        out["crash_head"] = txt[:6000]
    if not alive():
        print(json.dumps(out, indent=1)); (run / "menucheck.json").write_text(json.dumps(out, indent=1)); return
    out["rec_mark_after"] = osa(q + f'get value of attribute "AXMenuItemMarkChar" of {rec}')
    out["mark_enabled_after"] = osa(q + f'get enabled of {mark}')
    subprocess.run(["screencapture", "-x", str(run / "menucheck.png")])
    out["click_mark"] = osa(q + f'click {mark}')
    time.sleep(25)
    logs = home / "Library/Logs/Boaz"
    out["logs"] = sorted(p.name for p in logs.glob("*")) if logs.exists() else "no Library/Logs/Boaz in the test home"
    f = logs / "stalls.jsonl"
    if f.exists():
        out["stalls_lines"] = f.read_text().splitlines()[:5]
    print(json.dumps(out, indent=1))
    (run / "menucheck.json").write_text(json.dumps(out, indent=1))
    subprocess.run(["pkill", "-f", str(app)])

main()
