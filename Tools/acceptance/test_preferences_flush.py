import json
import unittest

from preferences_flush import wait_for_extension_flush


class FakeTime:
    def __init__(self):
        self.now = 0.0
        self.sleeps = []

    def clock(self):
        return self.now

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


class PreferencesFlushTests(unittest.TestCase):
    enabled = {'a': {'location': 4}, 'b': {'location': 4, 'disable_reasons': []}}

    def poll(self, second, default, *, clock=None, timeout=20, interval=.5):
        clock = clock or FakeTime()
        return wait_for_extension_flush(second, default, iter(['a', 'b']),
                                        clock=clock.clock, sleep=clock.sleep,
                                        interval=interval, timeout=timeout)

    def test_no_wait_when_initial_samples_are_ready(self):
        clock = FakeTime()
        self.assertEqual(self.poll(lambda: self.enabled, dict, clock=clock),
                         (True, self.enabled, {}))
        self.assertEqual(clock.sleeps, [])

    def test_waits_beyond_old_five_second_delay(self):
        clock = FakeTime()
        second = lambda: self.enabled if clock.now >= 10.5 else {'a': {'location': 4}}
        self.assertEqual(self.poll(second, dict, clock=clock), (True, self.enabled, {}))
        self.assertEqual(clock.now, 10.5)

    def test_checks_default_and_enabled_state_at_deadline(self):
        clock = FakeTime()
        second = lambda: self.enabled if clock.now >= 1.1 else {
            'a': {'location': 4}, 'b': {'location': 4, 'disable_reasons': [1]}}
        default = lambda: {} if clock.now >= 1.1 else {'a': {'location': 4}}
        self.assertEqual(self.poll(second, default, clock=clock, timeout=1.1),
                         (True, self.enabled, {}))
        self.assertEqual(clock.now, 1.1)
        self.assertAlmostEqual(clock.sleeps[-1], .1)

    def test_transient_read_error_preserves_only_last_complete_pair(self):
        clock = FakeTime()
        stale = {'a': {'location': 4}}

        def default():
            if clock.now == .5:
                raise FileNotFoundError
            if clock.now > .5:
                raise json.JSONDecodeError('in progress', '', 0)
            return {'b': {'location': 4}}

        second = lambda: stale if clock.now == 0 else self.enabled
        self.assertEqual(self.poll(second, default, clock=clock, timeout=1.1),
                         (False, stale, {'b': {'location': 4}}))
        self.assertEqual(clock.now, 1.1)

    def test_no_readable_snapshot_and_non_transient_errors(self):
        def missing():
            raise FileNotFoundError

        def denied():
            raise PermissionError

        self.assertEqual(self.poll(missing, dict, timeout=0), (False, {}, {}))
        with self.assertRaises(PermissionError):
            self.poll(denied, dict)
