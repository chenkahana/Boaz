import unittest
from pathlib import Path
from unittest import mock

import perf

HOME = Path("/unused")
SEEDED = {"id": "seeded", "title": "Perf", "url": "https://example.com/"}


def tab(title, url):
    return {"id": "new", "title": title, "url": url}


class NewTabTitleTests(unittest.TestCase):
    def polls_until_match(self, states):
        """Feeds one /json/list state per poll and returns how many polls the wait needed."""
        with mock.patch.object(perf, "page_targets", side_effect=[[SEEDED, s] for s in states]) as targets, \
                mock.patch.object(perf.time, "sleep"):
            perf._wait_for_new_title(HOME, {"seeded"}, perf.time.monotonic())
            return targets.call_count

    def test_waits_past_the_titles_chromium_reports_while_loading(self):
        # The states headless Chromium 131 reported for a redirect to a page whose <title> arrives late.
        landing = "http://127.0.0.1:65530/wiki/Landing%20Page?q=1"
        self.assertEqual(self.polls_until_match([
            tab("about:blank", "about:blank"),
            tab("", "http://127.0.0.1:65530/redir/x"),
            tab("127.0.0.1:65530/wiki/Landing Page?q=1", landing),
            tab("Real Title", landing),
        ]), 4)

    def test_real_titles_match_on_the_first_poll(self):
        for title, url in (("Apple", "https://www.apple.com/"),
                           ("Hacker News", "https://news.ycombinator.com/"),
                           ("example.com: an example", "https://example.com/")):
            with self.subTest(title=title):
                self.assertEqual(self.polls_until_match([tab(title, url)]), 1)

    def test_site_root_address_is_a_placeholder(self):
        for title in ("www.apple.com", "apple.com", "https://www.apple.com/"):
            with self.subTest(title=title):
                self.assertTrue(perf.is_placeholder_title(title, "https://www.apple.com/"))

    def test_an_earlier_tab_changing_its_title_does_not_end_the_wait(self):
        url = "https://www.apple.com/"
        renamed = {**SEEDED, "title": "Example Domain"}
        with mock.patch.object(perf, "page_targets",
                               side_effect=[[renamed], [renamed, tab("Apple", url)]]) as targets, \
                mock.patch.object(perf.time, "sleep"):
            perf._wait_for_new_title(HOME, {"seeded"}, perf.time.monotonic())
        self.assertEqual(targets.call_count, 2)

    def test_a_new_tab_with_the_same_title_as_an_earlier_tab_ends_the_wait(self):
        self.assertEqual(self.polls_until_match([tab(SEEDED["title"], "https://example.com/")]), 1)

    def test_a_page_that_never_gets_a_title_aborts(self):
        url = "http://127.0.0.1:65530/slow"
        with mock.patch.object(perf, "page_targets", return_value=[SEEDED, tab("127.0.0.1:65530/slow", url)]):
            with self.assertRaises(perf.Abort):
                perf._wait_for_new_title(HOME, {"seeded"}, perf.time.monotonic(), timeout=0.1)


if __name__ == "__main__":
    unittest.main()
