import contextlib
import importlib.util
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import unittest
import urllib.request

path = Path(__file__).with_name("extension-lifecycle-fixture.py")
spec = importlib.util.spec_from_file_location("extension_fixture", path)
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)

def row(event, **overrides):
    return dict(dict(event=event, tab="a", host="candidate", hostGeneration="0",
                     documentGeneration="1", handlePresent="true", adapter="chromium",
                     lifecycle="active", loading="false", awaitingPaint="false",
                     drawn="true", toolbarAvailable="true"), **overrides)

class MockControl:
    def __init__(self, log):
        self.log = log
        self.active = None
        self.closed = []

    def open(self, url):
        # Exercise actual loopback fixture (status handling, origin redirect, and body).
        with urllib.request.urlopen(url,timeout=4) as page:
            self.url = page.geturl()
            self.body = page.read()
        self.active = "fixture-test-id"
        rows=[row("selection", documentGeneration="none", handlePresent="false", toolbarAvailable="false"),
              row("document-commit", loading="true"),row("load-paint-change")]
        with self.log.open("a") as stream:
            for r in rows:
                print("prefix BOAZ_EXTENSION_TRACE "+" ".join(f"{k}={v}" for k,v in r.items()), file=stream)
        return self.active

    def windows(self):
        return [{"selected": self.active}]

    def list(self):
        return [{"tabs":[{"id": self.active,"url": self.url}] if self.active else []}]

    def close(self, tab):
        assert self.active == tab
        self.closed.append(tab)
        self.active = None

class FixtureTest(unittest.TestCase):
    def test_direct_and_redirect_use_actual_loopback(self):
        with TemporaryDirectory() as d, fixture.ThreadingHTTPServer(("127.0.0.1", 0), fixture.Site) as server:
            server.hits=[]
            log=Path(d)/"log"
            log.write_text("")
            ctrl=MockControl(log)
            Thread(target=server.serve_forever,daemon=True).start()
            try:
                fixture.run_case(ctrl,server,log,"/direct",False)
                fixture.run_case(ctrl,server,log,"/redirect",True)
                self.assertIn(b'Fixture',ctrl.body)
                self.assertEqual(ctrl.closed, ["fixture-test-id"]*2)
                self.assertEqual(server.hits,[("/direct","127.0.0.1",200),("/redirect","127.0.0.1",302),("/final","localhost",200)])
            finally:
                server.shutdown()

    def test_commit_from_other_tab_cannot_pass(self):
        result=fixture.selected_trace([row("selection"),row("selection",tab="b"),row("document-commit",tab="b")])
        self.assertIsNone(fixture.settled_commit(result))

    def test_no_commit_from_loading_only(self):
        self.assertIsNone(fixture.settled_commit([row("selection"),row("load-paint-change",loading="true")]))

    def test_actual_disabled_gate_fails(self):
        with self.assertRaises(AssertionError):
            fixture.validate_case([row("selection"),row("document-commit"),row("load-paint-change",toolbarAvailable="false")],[],[])

    def test_wrong_redirect_host_fails(self):
        with self.assertRaises(AssertionError):
            fixture.validate_case([row("selection"),row("document-commit")],
                                  [("/redirect","127.0.0.1",302),("/final","localhost",200)],
                                  [("/redirect","127.0.0.1",302),("/final","127.0.0.1",200)])

    def test_partial_log_is_not_parsed_or_lost(self):
        with TemporaryDirectory() as d:
            log=Path(d)/"log"
            log.write_text("leading multibyte: 🧪\n")
            offset=log.stat().st_size
            with log.open("a") as stream:
                stream.write("BOAZ_EXTENSION_TRACE event=selection tab=t host")
            self.assertEqual(list(fixture.traces(log,offset)),[])
            with log.open("a") as stream:
                stream.write("=none\n")
            self.assertEqual(list(fixture.traces(log,offset)),[{"event":"selection","tab":"t","host":"none"}])

if __name__ == "__main__":
    unittest.main(verbosity=2)
