"""Scratch (#216): where Safe Browsing stops in the signed dry-run app. Prints no key: only presence, lengths, HTTP
statuses, Google's error reasons and the chrome://safe-browsing page with anything key-shaped masked."""
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'Tools/chromium'))
import automation_client  # noqa: E402

APP = pathlib.Path('/Applications/Boaz.app')
CHROMIUM = pathlib.Path.home() / 'Library/Application Support/Boaz/Chromium'
OUT = pathlib.Path(os.environ['RUNNER_TEMP']) / 'probe'
KEY = plistlib.loads((APP / 'Contents/Info.plist').read_bytes()).get('LSEnvironment', {}).get('GOOGLE_API_KEY', '')
MASK = re.compile(r'AIza[0-9A-Za-z_\-]{20,}')


def masked(text):
    return MASK.sub('<key>', text.replace(KEY, '<key>') if KEY else text)


def say(line):
    print(masked(line), flush=True)


# (a) The key against the Safe Browsing API itself.
for name, url in [('v4 threatLists', 'https://safebrowsing.googleapis.com/v4/threatLists?key='),
                  ('v5 hashList', 'https://safebrowsing.googleapis.com/v5/hashList/se?key=')]:
    try:
        with urllib.request.urlopen(url + KEY, timeout=30) as response:
            say(f'(a) {name}: HTTP {response.status}, {len(response.read())} bytes')
    except urllib.error.HTTPError as error:
        body = error.read().decode('utf-8', 'replace')
        try:
            detail = json.loads(body).get('error', {})
            reasons = [d.get('reason') for d in detail.get('details', []) if isinstance(d, dict) and d.get('reason')]
            say(f'(a) {name}: HTTP {error.code} {detail.get("status")} {reasons} {detail.get("message", "")[:200]}')
        except ValueError:
            say(f'(a) {name}: HTTP {error.code}')

# (b) The key in the running app's environment, with HOME as a control that ps -E works.
subprocess.run(['open', '-a', str(APP), 'https://example.com/'], check=True)
time.sleep(20)
main = subprocess.run(['pgrep', '-f', '^/Applications/Boaz.app/Contents/MacOS/'], capture_output=True, text=True).stdout.split()
for pid in main[:3]:
    env = subprocess.run(['ps', '-E', '-ww', '-p', pid, '-o', 'command='], capture_output=True, text=True).stdout
    words = env.split()
    keys = [w for w in words if w.startswith('GOOGLE_API_KEY=')]
    say(f'(b) pid {pid} {words[0] if words else "?"}: HOME in env {any(w.startswith("HOME=") for w in words)}, '
        f'GOOGLE_API_KEY in env {bool(keys)}, length {len(keys[0]) - 15 if keys else 0}')

# (c) chrome://safe-browsing in the app, through Local Automation.
record = None
for _ in range(60):
    try:
        record = automation_client.connection(CHROMIUM / 'Automation')
        break
    except SystemExit:
        time.sleep(1)
if not record:
    say('(c) no Local Automation record')
    sys.exit(0)
port, token = record
time.sleep(240)  # Give the database manager time to try an update.
for url, name in [('chrome://safe-browsing/#tab-db-manager', 'db-manager'), ('chrome://safe-browsing/', 'main')]:
    try:
        text = automation_client.evaluate(port, token, url, 'Promise.resolve(JSON.stringify(document.body.innerText))', 6)
    except Exception as error:  # noqa: BLE001
        text = f'failed: {error}'
    (OUT / f'safe-browsing-{name}.txt').write_text(masked(text))
    say(f'(c) {url}: {len(text)} chars saved')
subprocess.run(['screencapture', '-x', str(OUT / '3-safe-browsing-page.png')], check=False)
