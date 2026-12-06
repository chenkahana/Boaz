#!/usr/bin/env python3
"""Tools/perf/profile.py: where launch and tab-open time goes, on the same isolated perf copy perf.py stages.

Run after `perf.py prepare` or `perf.py all` (the staged Boaz.app is in --run-dir). Stdlib only. Writes under
<run-dir>/profile/: call-tree samples (`sample`) of the app and its helpers during launch and during a burst of
tab opens, `footprint`/`vmmap` snapshots, and a best-effort Instruments Time Profiler trace of launch.
Never touches the installed Boaz or Chen's library: it reuses perf.py's guards and throwaway HOME.
"""
import argparse, json, subprocess, sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import perf  # noqa: E402


def sample_all(pid_list, seconds, out_dir, label):
    procs = []
    for pid in pid_list:
        out = out_dir / f"{label}.{pid}.sample.txt"
        procs.append(subprocess.Popen(["sample", str(pid), str(seconds), "-file", str(out)],
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    for p in procs:
        p.wait()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--tabs", type=int, default=30)
    args = ap.parse_args()
    run = Path(args.run_dir)
    app = perf._require_app(run)
    out = run / "profile"
    out.mkdir(exist_ok=True)
    perf.guard_no_other_dev_instance_running()
    home = run / "profile-home"
    perf.seed_home(home, visits=0, today_tabs=0)
    server = perf.start_page_server()
    summary = {}
    try:
        # 1. Launch: sample starts as soon as the pid exists, so it covers the first seconds.
        t0 = time.time()
        pid = perf.launch_app(app, home, automation=True)
        summary["launch_to_automation_ready_s"] = round(time.time() - t0, 3)
        sample_all([pid], 6, out, "launch")
        time.sleep(2)
        pids = perf.all_boaz_pids(app)
        summary["processes_after_launch"] = len(pids)
        (out / "footprint-after-launch.json").write_text(json.dumps(perf.footprint_snapshot(pids), indent=2))
        # 2. A burst of tab opens through the OS URL handler, sampled the whole time.
        before = time.time()
        sampler = subprocess.Popen(["sample", str(pid), "8", "-file", str(out / "tabopen-burst.sample.txt")],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for i in range(args.tabs):
            subprocess.run(["open", "-a", str(app), server.url(f"profile-{i}")], check=True)
        summary["tab_open_burst_s"] = round(time.time() - before, 3)
        sampler.wait()
        time.sleep(3)
        pids = perf.all_boaz_pids(app)
        summary["processes_after_tabs"] = len(pids)
        (out / "footprint-after-tabs.json").write_text(json.dumps(perf.footprint_snapshot(pids), indent=2))
        for pid2 in pids[:3]:
            with (out / f"vmmap-{pid2}.txt").open("w") as f:
                subprocess.run(["vmmap", "-summary", str(pid2)], stdout=f, stderr=subprocess.DEVNULL)
        perf.quit_app(app, pid)
    finally:
        server.stop()
    # 3. Best-effort Instruments trace of a second cold launch (may need developer tools access on the host).
    exe = app / "Contents/MacOS" / perf.read_cfbundle_executable(app)
    trace = out / "launch.trace"
    r = subprocess.run(["xctrace", "record", "--template", "Time Profiler", "--time-limit", "10s",
                        "--output", str(trace), "--launch", "--", str(exe), "--use-mock-keychain",
                        "-onboardingCompleted", "YES", "-ApplePersistenceIgnoreState", "YES"],
                       capture_output=True, text=True, env={**__import__("os").environ, "HOME": str(home)})
    summary["xctrace_exit"] = r.returncode
    (out / "xctrace.log").write_text((r.stdout or "") + (r.stderr or ""))
    subprocess.run(["pkill", "-f", str(app)], capture_output=True)
    (out / "summary.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
