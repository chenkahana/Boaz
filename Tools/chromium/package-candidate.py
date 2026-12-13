#!/opt/homebrew/bin/python3.12
"""Package an already production-signed, notarized Boaz app without publishing."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib

from application_brand import validate_brand, validate_helper_brand
import re
import subprocess
import stat
import sys
import xml.etree.ElementTree as ET

ROOT = Path('/Volumes/BoazBuild/cef/direct')
HERE = Path(__file__).resolve().parent


def run(*command):
    result = subprocess.run(command, capture_output=True, check=False)
    if result.returncode:
        detail = (result.stderr or result.stdout).decode(errors='replace').strip()
        raise RuntimeError(f'{Path(command[0]).name} {command[1]} failed: {detail}')
    return result.stdout, result.stderr


# Finder lays out the mounted image: icon view on the pretzel background, the app on the left and Applications on
# the right, where dmg-background.png's arrow points (Tools/make-icon.swift draws it for these positions).
DMG_LAYOUT = """
on run {mountPoint}
    set theVolume to (POSIX file mountPoint) as alias
    tell application "Finder"
        open theVolume
        set theWindow to container window of item theVolume
        set current view of theWindow to icon view
        set toolbar visible of theWindow to false
        set statusbar visible of theWindow to false
        set pathbar visible of theWindow to false
        -- 660 x 400 points of content below the title bar.
        set bounds of theWindow to {200, 120, 860, 548}
        set viewOptions to icon view options of theWindow
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff" of item theVolume
        set position of item "Boaz.app" of item theVolume to {165, 190}
        set position of item "Applications" of item theVolume to {495, 190}
        -- Out of sight for people who show hidden files.
        repeat with hiddenName in {".background", ".fseventsd", ".DS_Store"}
            try
                set position of item hiddenName of item theVolume to {900, 900}
            end try
        end repeat
        update item theVolume without registering applications
        delay 1
        close theWindow
    end tell
end run
"""


def detach_dmg(device):
    try:
        run('/usr/bin/hdiutil', 'detach', device)
    except RuntimeError:
        # An already detached image is safe to convert, but only after a fresh device check.
        info, _ = run('/usr/bin/hdiutil', 'info', '-plist')
        if any(entity.get('dev-entry') == device
               for image in plistlib.loads(info)['images'] for entity in image['system-entities']):
            raise


def styled_dmg(staging, dmg):
    """A compressed image whose Finder window shows the drag-to-Applications background. If Finder can't be
    scripted (no Automation permission), the image is still built, just without the layout."""
    background = staging / '.background'
    background.mkdir()
    run('/usr/bin/tiffutil', '-cathidpicheck', str(HERE / 'dmg-background.png'), str(HERE / 'dmg-background@2x.png'),
        '-out', str(background / 'background.tiff'))
    writable = dmg.with_name('Boaz-layout.dmg')
    run('/usr/bin/hdiutil', 'create', '-volname', 'Boaz', '-srcfolder', str(staging), '-fs', 'HFS+',
        '-format', 'UDRW', str(writable))
    attached, _ = run('/usr/bin/hdiutil', 'attach', '-readwrite', '-noverify', '-noautoopen', '-plist', str(writable))
    mounted = next(entity for entity in plistlib.loads(attached)['system-entities'] if 'mount-point' in entity)
    mount = mounted['mount-point']
    device = mounted['dev-entry']
    try:
        layout = subprocess.run(['/usr/bin/osascript', '-', mount], input=DMG_LAYOUT.encode(), capture_output=True,
                                timeout=120, check=False)
        if layout.returncode:
            print(f'warning: DMG window layout skipped: {layout.stderr.decode().strip()}', file=sys.stderr)
        subprocess.run(['/bin/sync'], check=False)
    finally:
        # The cosmetic Finder step can invalidate its mount-point path. Use the exact
        # image device returned by hdiutil; do not eject by volume name or ignore failure.
        detach_dmg(device)
    run('/usr/bin/hdiutil', 'convert', str(writable), '-format', 'UDZO', '-o', str(dmg))
    writable.unlink()


# Derives the public half of a `generate_keys -x` key file: a 32-byte seed, or the legacy 64-byte key plus public key.
SPARKLE_PUBLIC_KEY = """
import CryptoKit
import Foundation
let text = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(1) }
let key = raw.count == 96 ? raw.suffix(32) : try Curve25519.Signing.PrivateKey(rawRepresentation: raw).publicKey.rawRepresentation
print(key.base64EncodedString())
"""


def sparkle_signing(sparkle):
    """The Sparkle public key and sign_update options: the login keychain's key, or BOAZ_SPARKLE_KEY_FILE on CI."""
    key_file = os.environ.get('BOAZ_SPARKLE_KEY_FILE')
    if not key_file:
        key, _ = run(str(sparkle / 'generate_keys'), '-p')
        return key.decode().strip(), []
    result = subprocess.run(['/usr/bin/xcrun', 'swift', '-', key_file], input=SPARKLE_PUBLIC_KEY.encode(),
                            capture_output=True, check=False)
    if result.returncode:
        raise RuntimeError('Sparkle key file is unreadable')
    return result.stdout.decode().strip(), ['--ed-key-file', key_file]


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def inventory(app):
    entries = [{'path': '.', 'type': 'directory', 'mode': stat.S_IMODE(app.stat().st_mode)}]
    for directory, dirs, files in os.walk(app, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            relative = str(path.relative_to(app))
            mode = stat.S_IMODE(path.lstat().st_mode)
            if path.is_symlink():
                resolved = path.resolve(strict=True)
                if not resolved.is_relative_to(app):
                    raise RuntimeError('Application contains an escaping symlink')
                entries.append({'path': relative, 'type': 'symlink', 'mode': mode, 'symlink': os.readlink(path)})
            elif path.is_file():
                entries.append({'path': relative, 'type': 'file', 'mode': mode, 'sha256': digest(path), 'size': path.stat().st_size})
            elif path.is_dir():
                entries.append({'path': relative, 'type': 'directory', 'mode': mode})
            else:
                raise RuntimeError('Application contains an unsupported filesystem entry')
    return sorted(entries, key=lambda entry: entry['path'])


def package(args):
    app, output, sparkle = map(Path, (args.chromium_app, args.output, args.sparkle_bin))
    for path in (app, output, sparkle):
        if not path.is_absolute() or path.resolve() != path:
            raise RuntimeError('Paths must be absolute and canonical')
    if not output.is_relative_to(ROOT / 'artifacts') or output == ROOT / 'artifacts':
        raise RuntimeError('Output must be a new unpublished artifact directory')
    if output.exists() or output.is_symlink() or output.is_relative_to(app):
        raise RuntimeError('Refusing existing output or output inside application')
    with (app / 'Contents/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    expected = {'CFBundleIdentifier': 'com.chenkahana.boaz', 'BoazNativeApplication': True,
                'BoazDistributionChannel': 'production', 'CrProductDirName': 'Boaz/Chromium',
                'CFBundleShortVersionString': args.version}
    if any(info.get(key) != value for key, value in expected.items()):
        raise RuntimeError('Application is not the requested production Boaz version')
    build = str(info.get('CFBundleVersion', ''))
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', build):
        raise RuntimeError('Application has an invalid numeric build version')
    validate_brand(app)
    validate_helper_brand(app)
    executable = info.get('CFBundleExecutable', '')
    if not executable or Path(executable).name != executable:
        raise RuntimeError('Invalid application executable')
    required = ['Contents/Frameworks/libBoazApplicationUI.dylib',
                'Contents/Resources/BoazResources.bundle', 'Contents/Frameworks/Sparkle.framework',
                'Contents/Frameworks/Chromium Framework.framework', 'Contents/MacOS/boaz',
                f'Contents/MacOS/{executable}']
    if any(not (app / name).exists() for name in required):
        raise RuntimeError('Application is missing required packaged components')
    # WebKit fallback is compiled into the same UI library and uses macOS's
    # system framework; it is not a second bundled browser executable.
    linked, _ = run('/usr/bin/otool', '-L',
                    str(app / 'Contents/Frameworks/libBoazApplicationUI.dylib'))
    dependencies = {line.strip().split(' (', 1)[0]
                    for line in linked.decode('utf-8', errors='strict').splitlines()[1:]}
    if '/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit' not in dependencies:
        raise RuntimeError('Application UI is missing its system WebKit fallback dependency')
    for name in ('boaz', executable):
        if not (app / 'Contents/MacOS' / name).is_file() or not os.access(app / 'Contents/MacOS' / name, os.X_OK):
            raise RuntimeError('Required executable is unavailable')
    for tool in ('generate_keys', 'sign_update'):
        if not (sparkle / tool).is_file() or not os.access(sparkle / tool, os.X_OK):
            raise RuntimeError('Sparkle tools are unavailable')
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(app))
    _, details = run('/usr/bin/codesign', '-dv', '--verbose=4', str(app))
    details = details.decode('utf-8', errors='replace')
    if ('Authority=Developer ID Application:' not in details or
            'TeamIdentifier=DPF8459C2J' not in details or
            not re.search(r'flags=.*\bruntime\b', details)):
        raise RuntimeError('Developer ID team and hardened runtime verification failed')
    entitlements, _ = run('/usr/bin/codesign', '-d', '--entitlements', ':-', str(app))
    if entitlements and plistlib.loads(entitlements).get('com.apple.security.get-task-allow', False):
        raise RuntimeError('Debugging entitlement is not permitted')
    run('/usr/bin/xcrun', 'stapler', 'validate', str(app))
    run('/usr/sbin/spctl', '--assess', '--type', 'execute', str(app))
    public_key, signing = sparkle_signing(sparkle)
    if not info.get('SUPublicEDKey') or public_key != info['SUPublicEDKey']:
        raise RuntimeError('Application Sparkle public key does not match signing key')
    for path in app.rglob('*'):
        if path.is_symlink() or not path.is_file():
            continue
        with path.open('rb') as stream:
            magic = stream.read(4)
        if magic not in (b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'):
            continue
        nested, _ = run('/usr/bin/codesign', '-d', '--entitlements', ':-', str(path))
        if nested and plistlib.loads(nested).get('com.apple.security.get-task-allow', False):
            raise RuntimeError('Nested debugging entitlement is not permitted')
    before = inventory(app)
    output.mkdir(parents=True)
    receipt = {'version': args.version, 'build': build, 'source': str(app), 'published': False,
               'source_inventory': before, 'tools': {name: {'path': str(sparkle / name),
                   'sha256': digest(sparkle / name)} for name in ('generate_keys', 'sign_update')},
               'verification': ['deep-strict-signatures', 'Developer-ID-DPF8459C2J', 'hardened-runtime',
                                'no-get-task-allow', 'staple-valid', 'gatekeeper-approved', 'Sparkle-key-match'],
               'required_gates': ['essential-browsing-and-existing-feature-parity',
                   'protected-media-WebKit-fallback', 'existing-data-preservation-and-migration',
                   'private-profile-isolation', 'signed-notarized-clean-account-launch',
                   'Sparkle-upgrade', 'higher-version-WebKit-rollback'],
               'deferred_campaigns': ['strict-performance-budgets', '160-MB-DMG-size-budget',
                   'last-three-version-deltas-and-40-MB-size-budget',
                   'three-day-dogfooding', 'exhaustive-acceptance-matrix'],
               'fallback_dependency': 'system-WebKit-linked-by-BoazApplicationUI',
               'packaging_complete': False}
    receipt_path = output / 'candidate-receipt.json'
    receipt_path.write_text(json.dumps(receipt, indent=2) + '\n')
    staging = output / 'dmg'
    staging.mkdir()
    run('/usr/bin/ditto', str(app), str(staging / 'Boaz.app'))
    if inventory(staging / 'Boaz.app') != before or inventory(app) != before:
        raise RuntimeError('Application changed during packaging')
    (staging / 'Applications').symlink_to('/Applications')
    dmg = output / 'Boaz.dmg'
    styled_dmg(staging, dmg)
    size = dmg.stat().st_size
    sha = digest(dmg)
    (output / 'Boaz.dmg.sha256').write_text(f'{sha}  Boaz.dmg\n')
    signature, _ = run(str(sparkle / 'sign_update'), *signing, '-p', str(dmg))
    namespace = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
    ET.register_namespace('sparkle', namespace)
    rss = ET.Element('rss', version='2.0')
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'Boaz candidate'
    item = ET.SubElement(channel, 'item')
    ET.SubElement(item, 'title').text = f'Boaz {args.version}'
    ET.SubElement(item, f'{{{namespace}}}version').text = build
    ET.SubElement(item, f'{{{namespace}}}shortVersionString').text = args.version
    ET.SubElement(item, 'enclosure', {'url': dmg.as_uri(), 'length': str(size),
        'type': 'application/octet-stream', f'{{{namespace}}}edSignature': signature.decode().strip()})
    ET.ElementTree(rss).write(output / 'candidate-appcast.xml', encoding='utf-8', xml_declaration=True)
    receipt.update({'packaging_complete': True, 'dmg_sha256': sha, 'dmg_bytes': size,
                    'candidate_appcast': str(output / 'candidate-appcast.xml')})
    receipt_path.write_text(json.dumps(receipt, indent=2) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('version')
    parser.add_argument('--chromium-app', required=True)
    parser.add_argument('--output', required=True)
    parser.add_argument('--sparkle-bin', required=True)
    parser.add_argument('--no-publish', required=True, action='store_true')
    parser.add_argument('--guarded', action='store_true', help=argparse.SUPPRESS)
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', args.version):
        parser.error('VERSION must be numeric, with up to three components')
    if not args.guarded:
        return subprocess.call(['/opt/homebrew/bin/python3.12', str(HERE.parent / 'cef/run-build.py'), '--',
            '/opt/homebrew/bin/python3.12', str(Path(__file__).resolve()), *sys.argv[1:], '--guarded'])
    if Path.cwd() != ROOT.parent or os.environ.get('TMPDIR') != str(ROOT.parent / 'tmp'):
        raise RuntimeError('Packaging requires the verified SSD guard')
    with (ROOT.parent / '.build.lock').open('r') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            raise RuntimeError('Build guard is not holding its lock')
    package(args)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as error:
        print(f'Candidate packaging failed: {error}', file=sys.stderr)
        sys.exit(1)
