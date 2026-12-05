"""Wait for a bounded, consistent view of persisted extension settings."""
import json
import time


def wait_for_extension_flush(read_second, read_default, ids, *, timeout=20.0, interval=0.5, clock=time.monotonic, sleep=time.sleep):
    ids = list(ids)
    start = clock()
    deadline = start + timeout
    last_pair = None
    while True:
        try:
            second = read_second()
            default = read_default()
        except (FileNotFoundError, json.JSONDecodeError):
            pass
        else:
            last_pair = (second, default)
            second_ok = all(
                second.get(i, {}).get('location') == 4 and not second.get(i, {}).get('disable_reasons')
                for i in ids
            )
            default_ok = all(
                default.get(i, {}).get('location') != 4
                for i in ids
            )
            if second_ok and default_ok:
                return True, second, default
        now = clock()
        if now >= deadline:
            if last_pair is not None:
                return False, last_pair[0], last_pair[1]
            return False, {}, {}
        remaining = deadline - now
        sleep(min(interval, remaining))
