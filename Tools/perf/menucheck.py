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
    subprocess.run(["open", "-a", str(app), "https://example.com/"], check=False)
    time.sleep(10)
    out["helpers_before"] = subprocess.run(f"ps -axo pid,ppid,command | awk '$2=={pid}' | cut -c1-140", shell=True, capture_output=True, text=True).stdout.splitlines()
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
    keys = {}
    for title in ("Show Developer Tools", "Show JavaScript Console", "Inspect Element", "Responsive Viewport\u2026", "Mark Freeze Now (Samples All Processes)"):
        it = f'menu item "{title}" of menu 1 of menu bar item "Develop" of menu bar 1'
        keys[title] = [osa(q + f'get value of attribute "AXMenuItemCmdChar" of {it}')[0],
                       osa(q + f'get value of attribute "AXMenuItemCmdModifiers" of {it}')[0]]
    out["key_equivalents"] = keys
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
    time.sleep(12)
    tl = home / "Library/Logs/Boaz"
    out["files_at_12s"] = sorted(p.name for p in tl.glob("*")) if tl.exists() else []
    out["sample_procs_at_12s"] = subprocess.run("pgrep -fl '/usr/bin/sample' || true", shell=True, capture_output=True, text=True).stdout
    time.sleep(75)
    out["files_at_87s"] = sorted(p.name for p in tl.glob("*")) if tl.exists() else []
    # The recorder uses homeDirectoryForCurrentUser (the real account home), not the HOME override, so look in both.
    for label, base in (("real_home", Path.home()), ("test_home", home)):
        logs = base / "Library/Logs/Boaz"
        out["logs_" + label] = ([(p.name, p.stat().st_size) for p in sorted(logs.glob("*"))] if logs.exists() else "dir missing")
        for f in sorted(logs.glob("*.txt"))[:1] + sorted(logs.glob("*.jsonl"))[:1] + sorted(logs.glob("*.log"))[:1] if logs.exists() else []:
            out["head_" + label + "_" + f.name] = f.read_text(errors="replace").splitlines()[:6]
    out["alive_at_end"] = alive()
    import re
    names = out.get("files_at_87s", [])
    out["sample_pids"] = sorted({re.search(r"-(\d+)\.txt$", n).group(1) for n in names if n.startswith("hang-") and re.search(r"-(\d+)\.txt$", n)})
    out["sample_kinds"] = sorted({n.split("-", 2)[2].rsplit("-", 1)[0] for n in names if n.startswith("hang-")}) if names else []
    sj = home / "Library/Logs/Boaz/stalls.jsonl"
    out["stalls_jsonl"] = sj.read_text().splitlines()[:3] if sj.exists() else []
    print(json.dumps(out, indent=1))
    (run / "menucheck.json").write_text(json.dumps(out, indent=1))
    subprocess.run(["pkill", "-f", str(app)])

main()
