"""Assert the real Boaz extension action gate on a fixture-only development instance.

Launch only through the guarded fixture runner in a dedicated disposable macOS
user/guest, with the mock safe-storage backend and -BoazTraceExtensionLifecycle.
Supply that development bundle, its process ID, and its stderr log here. This
test opens only loopback fixture pages and closes only its own tabs.
"""
import argparse
import collections
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import plistlib
import subprocess
import sys
from threading import Thread
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools" / "chromium"))
from automation_client import Control


def require_fixture(app, pid):
    app = app.resolve(strict=True)
    if app.is_relative_to("/Applications") or app.is_relative_to(Path.home() / "Applications"):
        raise SystemExit("Refusing to test an installed app.")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if (info["CFBundleIdentifier"], info["BoazDistributionChannel"]) != (
        "com.chenkahana.boaz.chromium.dev", "development"
    ):
        raise SystemExit("Refusing a non-development bundle.")
    name = info.get("CFBundleExecutable")
    if not isinstance(name, str) or Path(name).name != name or name in ("", ".", ".."):
        raise SystemExit("Invalid development executable name.")
    executable = app / "Contents/MacOS" / name
    process = subprocess.check_output(
        ["/bin/ps", "-p", str(pid), "-o", "command="], text=True
    ).strip()
    if not process.startswith(f"{executable} ") or not all(
        arg in process for arg in (
            "-BoazUITest YES", "-BoazAutomationControl YES",
            "-BoazTraceExtensionLifecycle", "--use-mock-keychain",
        )
    ):
        raise SystemExit("Expected the explicitly flagged fixture process.")


def traces(log, offset):
    with log.open("rb") as stream:
        stream.seek(offset)
        for raw in stream:
            if not raw.endswith(b"\n"):  # Wait for the next poll if NSLog is still writing.
                break
            line = raw.decode("utf-8", errors="replace")
            if "BOAZ_EXTENSION_TRACE " in line:
                yield dict(token.split("=", 1) for token in line.split(
                    "BOAZ_EXTENSION_TRACE ", 1
                )[1].split())


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        endpoint = self.path
        if endpoint not in ("/redirect", "/final", "/direct"):
            self.send_response(404)
            self.end_headers()
            return
        host = self.headers.get("Host", "").partition(":")[0]
        self.server.hits.append((endpoint, host, 302 if endpoint == "/redirect" else 200))
        if endpoint == "/redirect":
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/final")
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            return
        time.sleep(0.6)  # Let Boaz observe the pending navigation before the commit.
        body = b"<title>Extension lifecycle fixture</title><h1>Fixture</h1>"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "text/html")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def selected_trace(rows):
    # The debug build uses per-process opaque tab IDs. Anchor this test on the first
    # selection after our open request; a later selection of a different tab must
    # not accidentally substitute that tab's successful commit.
    selected = next((r["tab"] for r in rows if r["event"] == "selection"), None)
    return [r for r in rows if selected not in (None, "none") and r["tab"] == selected]


def settled_commit(rows):
    commits = [
        (i, r["documentGeneration"]) for i, r in enumerate(rows)
        if r["event"] == "document-commit" and r["documentGeneration"] not in ("none", "0")
    ]
    if not commits:
        return None
    index, generation = commits[-1]
    last = rows[-1]
    if last["loading"] == last["awaitingPaint"] == "false" and last["documentGeneration"] == generation:
        return rows[index], last
    return None


def validate_case(rows, expected_hits, actual_hits):
    assert actual_hits == expected_hits, (actual_hits, expected_hits)
    commit, last = settled_commit(rows)
    for event in (commit, last):
        assert event["adapter"] == "chromium", event
        assert event["lifecycle"] == "active", event
        assert event["handlePresent"] == event["toolbarAvailable"] == "true", event
    # This marker is inferred by Swift from two adjacent pending-host snapshots;
    # the bridge may deliver only the newest one for a quick redirect. The server's
    # 302 and 200 requests and exact committed URL establish the redirect instead.
    if len(expected_hits) == 1:
        assert not any(r["event"] == "pending-host-change" for r in rows), rows
    return last


def open_tab_rows(control):
    return [row for space in control.list() for row in space.get("tabs", [])]


def run_case(control, server, log, endpoint, expect_redirect, timeout=15):
    offset = log.stat().st_size
    hits_offset = len(server.hits)
    tab = control.open(f"http://127.0.0.1:{server.server_port}{endpoint}")
    if not tab:
        raise AssertionError("Fixture socket did not return a new tab ID")
    try:
        expected_host, expected_path = ("localhost", "/final") if expect_redirect else ("127.0.0.1", "/direct")
        expected_url = f"http://{expected_host}:{server.server_port}{expected_path}"
        deadline = time.monotonic() + timeout
        seen_selected = False
        while time.monotonic() < deadline:
            selected_window = any(w.get("selected") == tab for w in control.windows())
            seen_selected |= selected_window
            final_url_seen = any(row.get("id") == tab and row.get("url") == expected_url
                                 for row in open_tab_rows(control))
            rows = selected_trace(list(traces(log, offset)))
            if selected_window and final_url_seen and settled_commit(rows):
                break
            time.sleep(0.15)
        else:
            raise AssertionError(f"{endpoint}: no settled fixture commit at expected URL (selected={seen_selected}); events="
                                 f"{collections.Counter(r['event'] for r in rows)}; HTTP hits={server.hits[hits_offset:]}")
        expected_hits = [("/redirect", "127.0.0.1", 302), ("/final", "localhost", 200)] if expect_redirect \
            else [("/direct", "127.0.0.1", 200)]
        last = validate_case(rows, expected_hits, server.hits[hits_offset:])
        print(f"{endpoint}: {collections.Counter(r['event'] for r in rows)}, "
              f"host generation {last['hostGeneration']}, document {last['documentGeneration']}, "
              f"enabled gate after commit: {last['toolbarAvailable']}")
    finally:
        control.close(tab)
        # Native archiving is async. Let the fixture's own tab disappear before testing the next case.
        closed_by = time.monotonic() + 5
        while any(row.get("id") == tab for row in open_tab_rows(control)):
            if time.monotonic() >= closed_by:
                raise AssertionError(f"{endpoint}: fixture tab did not finish closing")
            time.sleep(0.15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--log", type=Path, required=True)
    args = parser.parse_args()
    require_fixture(args.app, args.pid)
    control = Control(args.pid, timeout=6)
    control.wait(seconds=12)
    with ThreadingHTTPServer(("127.0.0.1", 0), Site) as server:
        server.hits = []
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            failures = []
            for endpoint, expect_redirect in (("/direct", False), ("/redirect", True)):
                try:
                    run_case(control, server, args.log, endpoint, expect_redirect)
                except (AssertionError, RuntimeError, OSError) as error:
                    failures.append(f"{endpoint}: {error}")
            if failures:
                raise AssertionError(f"{failures}; HTTP hits={server.hits}")
            print(f"PASS: non-redirect control and cross-host 302→200; hits={server.hits}")
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
