"""Scratch (#216) v3: why Safe Browsing never downloads lists in the signed dry-run app. Prints no key: everything
saved or printed goes through `masked`, and the raw net log stays outside the uploaded folder."""
import collections
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'Tools/chromium'))
import automation_client  # noqa: E402

APP = pathlib.Path('/Applications/Boaz.app')
CHROMIUM = pathlib.Path.home() / 'Library/Application Support/Boaz/Chromium'
OUT = pathlib.Path(os.environ['RUNNER_TEMP']) / 'probe'
RAW = pathlib.Path(os.environ['RUNNER_TEMP']) / 'raw'
NETLOG = RAW / 'netlog.json'
KEY = plistlib.loads((APP / 'Contents/Info.plist').read_bytes()).get('LSEnvironment', {}).get('GOOGLE_API_KEY', '')
MASK = re.compile(r'AIza[0-9A-Za-z_\-]{20,}')


def masked(text):
    return MASK.sub('<key>', text.replace(KEY, '<key>') if KEY else text)


def say(line):
    print(masked(str(line)), flush=True)


def boaz_running():
    return subprocess.run(['pgrep', '-f', '^/Applications/Boaz.app/Contents/MacOS/'], capture_output=True).returncode == 0


RAW.mkdir(parents=True, exist_ok=True)
OUT.mkdir(parents=True, exist_ok=True)

# Debug pages on, in the fresh profile's Local State, before the first launch.
CHROMIUM.mkdir(parents=True, exist_ok=True)
(CHROMIUM / 'Local State').write_text(json.dumps({'internal_only_uis_enabled': True}))

subprocess.run(['open', '-a', str(APP), 'https://example.com/', '--args',
                f'--log-net-log={NETLOG}', '--net-log-capture-mode=Default', '--disable-features=SafeBrowsingLocalListsUseSBv5'], check=True)
record = None
for _ in range(90):
    try:
        record = automation_client.connection(CHROMIUM / 'Automation')
        break
    except SystemExit:
        time.sleep(1)
say(f'automation record: {bool(record)}; net log started: {NETLOG.exists()}')
say('Local State internal_only_uis_enabled now: '
    + str(json.loads((CHROMIUM / 'Local State').read_text() or '{}').get('internal_only_uis_enabled')))

time.sleep(360)  # Chromium's first list update is scheduled 1-5 minutes after start.

listing = sorted(str(p.relative_to(CHROMIUM)) + f' {p.stat().st_size}' for p in (CHROMIUM / 'Safe Browsing').rglob('*'))
say(f'Safe Browsing folder after 6 min: {listing or "empty"}')

if record:
    port, token = record
    script = 'Promise.resolve(JSON.stringify(document.body.innerText + "\\n----- all tabs -----\\n" + document.body.textContent))'
    for url in ['chrome://safe-browsing/']:
        try:
            text = automation_client.evaluate(port, token, url, script, 8)
        except Exception as error:  # noqa: BLE001
            text = f'failed: {error}'
        (OUT / 'chrome-safe-browsing.txt').write_text(masked(text))
        say(f'chrome://safe-browsing: {len(text)} chars; first lines:')
        for line in [l for l in text.splitlines() if l.strip()][:40]:
            say('  | ' + line[:200])
    subprocess.run(['screencapture', '-x', str(OUT / '3-chrome-safe-browsing.png')], check=False)

# Quit so the net log is closed, then read the Safe Browsing requests from it.
subprocess.run(['osascript', '-e', 'tell application id "com.chenkahana.boaz" to quit'], check=False)
for _ in range(30):
    if not boaz_running():
        break
    time.sleep(1)
raw = NETLOG.read_text(errors='replace') if NETLOG.exists() else ''
say(f'net log: {len(raw)} bytes')
try:
    log = json.loads(raw)
except ValueError:
    fixed = raw.rstrip().rstrip(',')
    log = json.loads(fixed + ']}')  # A net log cut off before its closing brackets.
types = {v: k for k, v in log.get('constants', {}).get('logEventTypes', {}).items()}
by_source = collections.defaultdict(list)
for event in log.get('events', []):
    by_source[event.get('source', {}).get('id')].append(event)
found = 0
summary = []
for source, events in by_source.items():
    urls = [e.get('params', {}).get('url', '') for e in events if 'url' in e.get('params', {})]
    if not any('safebrowsing' in u or 'googleapis' in u for u in urls):
        continue
    found += 1
    url = urls[0].split('?')[0]
    errors = sorted({e['params']['net_error'] for e in events if 'net_error' in e.get('params', {})})
    statuses = [h[0] for e in events for h in [e.get('params', {}).get('headers', [])] if isinstance(h, list) and h
                and str(h[0]).startswith('HTTP/')]
    summary.append(f'{url} net_errors={errors} status={statuses[:2]} events={len(events)}')
say(f'net log: {found} request(s) to Google APIs')
for line in summary[:30]:
    say('  ' + line)
(OUT / 'netlog-safe-browsing.txt').write_text(masked('\n'.join(summary) or 'no requests to safebrowsing/googleapis'))
