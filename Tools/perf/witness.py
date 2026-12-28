"""Two processes that aren't Boaz, passing a line back and forth as bench.py's pings do: when they are late, the Mac is.
Writes one JSON line per late answer ({"late": [wall ms, ms]}) and, each second, who used the CPU ({"cpu": ...})."""
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time

FRAME = 16


def seconds(text: str) -> float:
    total = 0.0
    for part in re.split("[:-]", text):
        total = total * 60 + float(part)
    return total


def busy(before: dict) -> tuple[dict, dict]:
    """CPU ms each process used since `before`, the busiest first."""
    now, used = {}, {}
    for line in subprocess.run(["ps", "-Ao", "pid=,time=,comm="], capture_output=True, text=True).stdout.splitlines():
        pid, taken, name = line.split(None, 2)
        now[pid] = seconds(taken)
        if pid in before and (spent := now[pid] - before[pid]) >= 0.02:
            used[f"{name.rsplit('/', 1)[-1]}:{pid}"] = round(spent * 1000)
    return now, dict(sorted(used.items(), key=lambda one: -one[1])[:8])


def main(path: str, report: str) -> None:
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(path)
    listener.listen(16)
    if os.fork() == 0:
        while True:
            client, _ = listener.accept()
            client.recv(64)
            client.sendall(b"ok\n")
            client.close()
    with open(report, "a", buffering=1) as out:
        def follow() -> None:
            before: dict = {}
            while True:
                before, used = busy(before)
                out.write(json.dumps({"cpu": [round(time.time() * 1000), used]}) + "\n")
                time.sleep(1)

        threading.Thread(target=follow, daemon=True).start()
        while True:
            sent = time.time()
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                sock.connect(path)
                sock.sendall(b"ping\n")
                sock.recv(64)
            took = (time.time() - sent) * 1000
            if took > FRAME:
                out.write(json.dumps({"late": [round(sent * 1000, 1), round(took, 1)]}) + "\n")
            time.sleep(0.002)


main(sys.argv[1], sys.argv[2])
