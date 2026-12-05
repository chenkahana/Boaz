"""Match the Chrome Web Store target before interacting with its listing."""
from urllib.parse import urlsplit


def store_target_matches(candidate_url, extension_id):
    # The store can add a human-readable slug and tracking query on navigation.
    if not isinstance(candidate_url, str) or any(ord(c) <= 32 or ord(c) == 127 for c in candidate_url):
        return False
    try:
        url = urlsplit(candidate_url)
    except ValueError:
        return False
    if url.scheme != 'https' or url.netloc.lower() != 'chromewebstore.google.com':
        return False
    path = url.path[:-1] if url.path.endswith('/') else url.path
    parts = path.split('/')
    return (len(parts) in (3, 4) and parts[:2] == ['', 'detail']
            and all(parts[2:]) and parts[-1] == extension_id)
