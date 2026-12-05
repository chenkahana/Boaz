import json
from pathlib import Path
import unittest

from store_target import store_target_matches

FIXTURE = Path(__file__).parent / 'fixtures/web-store/targets.json'


class SavedStoreTargetsTests(unittest.TestCase):
    def test_listing_redirects_remain_eligible(self):
        fixture = json.loads(FIXTURE.read_text())
        for url in fixture['allowed']:
            with self.subTest(url=url):
                self.assertTrue(store_target_matches(url, fixture['extensionID']))

    def test_search_wrong_listing_or_wrong_origin_stays_ineligible(self):
        fixture = json.loads(FIXTURE.read_text())
        for url in fixture['rejected']:
            with self.subTest(url=url):
                self.assertFalse(store_target_matches(url, fixture['extensionID']))
