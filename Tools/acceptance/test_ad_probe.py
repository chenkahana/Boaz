import unittest

from ad_probe import AD_URL, AdProbe, qualifying_block, request_script


class AdProbeTests(unittest.TestCase):
    def setUp(self):
        self.probe = AdProbe()
        self.emit('requestWillBeSent', request={'url': AD_URL})

    def emit(self, method, request_id='ad', **params):
        self.probe.observe({'method': 'Network.' + method,
                            'params': {'requestId': request_id, **params}})

    def test_origin_delivery_is_not_blocked(self):
        self.emit('responseReceived', response={'url': AD_URL, 'status': 200})
        result = self.probe.outcome('load')
        self.assertEqual(result, 'origin-delivered')
        self.assertFalse(qualifying_block('origin-delivered', result))

    def test_load_event_for_surrogate_is_a_block_when_baseline_delivered(self):
        self.emit('requestWillBeSent', request={'url': 'chrome-extension://fixture/adsbygoogle.js'},
                  redirectResponse={'url': AD_URL})
        self.emit('responseReceived', response={'url': 'chrome-extension://fixture/adsbygoogle.js',
                                               'status': 200})
        result = self.probe.outcome('load')
        self.assertEqual(result, 'extension-redirect')
        self.assertTrue(qualifying_block('origin-delivered', result))
        self.assertFalse(qualifying_block('inconclusive', result))
        self.assertTrue(qualifying_block('client-blocked', result))

    def test_explicit_client_block_qualifies_with_baseline(self):
        self.emit('loadingFailed', errorText='net::ERR_BLOCKED_BY_CLIENT')
        self.assertTrue(qualifying_block('origin-delivered', self.probe.outcome('error')))
        self.assertFalse(qualifying_block('client-blocked', self.probe.outcome('error')))  # no extension proof

    def test_unrelated_events_and_network_failure_are_inconclusive(self):
        self.emit('loadingFailed', request_id='unrelated', errorText='net::ERR_BLOCKED_BY_CLIENT')
        self.emit('loadingFailed', errorText='net::ERR_NAME_NOT_RESOLVED')
        self.assertEqual(self.probe.outcome('error'), 'inconclusive')
        self.assertEqual(self.probe.outcome('timeout'), 'inconclusive')

    def test_http_redirect_or_origin_error_is_not_a_block(self):
        redirected = 'https://example.com/ads.js'
        self.emit('requestWillBeSent', request={'url': redirected}, redirectResponse={'url': AD_URL})
        self.emit('responseReceived', response={'url': redirected, 'status': 200})
        self.assertEqual(self.probe.outcome('load'), 'inconclusive')
        self.emit('responseReceived', response={'url': AD_URL, 'status': 404})
        self.assertEqual(self.probe.outcome('error'), 'inconclusive')

    def test_script_keeps_the_exact_ad_url_and_reports_load_separately(self):
        scripts = []
        self.assertEqual(request_script(lambda text: scripts.append(text) or 'load'), 'load')
        self.assertIn(AD_URL, scripts[0])
        self.assertIn("['load', 'error']", scripts[0])
