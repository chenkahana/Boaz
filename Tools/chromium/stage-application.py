#!/opt/homebrew/bin/python3.12
"""Assemble an unpublished development app from completed Chromium and UI builds."""
import argparse
import hashlib
import json
import os
import plistlib
import re
from pathlib import Path
import shutil
import subprocess

from application_brand import helper_bundles, stage_brand, validate_brand, validate_helper_brand

ROOT = Path('/Volumes/BoazBuild/cef/direct')
HERE = Path(__file__).resolve().parent


def checked(path):
    path = Path(path)
    if not path.is_absolute() or path.resolve() != path or not path.is_relative_to(ROOT):
        raise RuntimeError(f'Artifact must be a canonical path under {ROOT}: {path}')
    return path


def blocking_assets(blocker_receipt):
    lock = json.loads((HERE / 'adblock/assets.lock.json').read_text())
    if (lock.get('schema_version') != 1 or
            lock.get('native_library_sha256') != blocker_receipt['library_sha256']):
        raise RuntimeError('Blocking assets require their validated native library')
    directory = checked(lock['artifact_directory'])
    files = lock.get('files', {})
    if not {'rules.txt', 'resources.json', 'assets.json', 'NOTICE'}.issubset(files):
        raise RuntimeError('Blocking asset inventory is incomplete')
    result = {}
    total = 0
    for name, expected in files.items():
        if not re.fullmatch(r'[A-Za-z0-9_.-]+', name) or name in ('.', '..'):
            raise RuntimeError('Invalid blocking asset filename')
        size = expected['size_bytes']
        if type(size) is not int or size < 0 or size > 16 * 1024 * 1024:
            raise RuntimeError('Blocking asset size exceeds bounds')
        total += size
        if total > 32 * 1024 * 1024:
            raise RuntimeError('Blocking asset inventory exceeds bounds')
        path = checked(directory / name)
        if not path.is_file() or path.stat().st_size != size:
            raise RuntimeError('Blocking asset type or size changed')
        with path.open('rb') as stream:
            data = stream.read(size + 1)
        if len(data) != size or hashlib.sha256(data).hexdigest() != expected['sha256']:
            raise RuntimeError('Blocking asset checksum changed')
        result[name] = data
    return result


def load_strings(path):
    """Any .strings file (text, XML or binary) as a dictionary."""
    return json.loads(subprocess.run(['/usr/bin/plutil', '-convert', 'json', '-o', '-', str(path)],
                                     check=True, capture_output=True).stdout)


def rebrand_localized_strings(app, distribution):
    """Localized InfoPlist.strings override Info.plist, so macOS permission prompts, Finder's Get Info and file types
    said Chromium. Boaz's own usage descriptions win, the Chromium copyright stays in chrome://credits, and the rest
    names Boaz."""
    for path in (app / 'Contents/Resources').glob('*.lproj/InfoPlist.strings'):
        dropped = {'CFBundleGetInfoString', 'NSHumanReadableCopyright', 'CFBundleName',
                   'CFBundleDisplayName', 'CFBundleExecutable', *distribution}
        localized = {key.replace('Chromium', 'Boaz'): value.replace('Chromium', 'Boaz')
                     for key, value in load_strings(path).items() if key not in dropped}
        with path.open('wb') as stream:
            plistlib.dump(localized, stream, fmt=plistlib.FMT_BINARY)


GOOGLE_API_KEY_FORMAT = re.compile(r'[A-Za-z0-9_-]{30,60}')


def launch_environment(environ):
    """The Google API key Chromium reads at launch, for the production app's Info.plist (LSEnvironment).

    Safe Browsing needs an API key and the base is not built with one. Chromium takes GOOGLE_API_KEY from its
    environment, so the release build passes the key in BOAZ_GOOGLE_API_KEY (the repository secret GOOGLE_API_KEY) and
    it lands in the signed app, not in git. It is a restricted key (Safe Browsing API only), which any shipped
    browser exposes anyway. Nothing here prints it. Without the variable the app is unchanged. A value that does not
    look like a key fails the build instead of shipping a broken one.
    """
    key = (environ.get('BOAZ_GOOGLE_API_KEY') or '').strip()
    if not key:
        return {}
    if not GOOGLE_API_KEY_FORMAT.fullmatch(key):
        raise RuntimeError('BOAZ_GOOGLE_API_KEY is not shaped like a Google API key; not shipping it')
    return {'GOOGLE_API_KEY': key}


def rebrand_helpers(app, icon):
    """Set Finder/bundle names; keep the Mach-O basename, identities and lookup paths pinned."""
    for helper, executable, name, display_name in helper_bundles(app):
        contents = helper / 'Contents'
        with (contents / 'Info.plist').open('rb') as stream:
            metadata = plistlib.load(stream)
        if metadata.get('CFBundleExecutable') != executable:
            raise RuntimeError(f'Unexpected runtime executable: {helper.name}')
        metadata.update(CFBundleName=name, CFBundleDisplayName=display_name)
        is_alerts = executable.endswith('Alerts)')
        if is_alerts:
            metadata['CFBundleIconFile'] = 'Boaz.icns'
            metadata.pop('CFBundleIconName', None)
            shutil.copy2(icon, contents / 'Resources/Boaz.icns')
        with (contents / 'Info.plist').open('wb') as stream:
            plistlib.dump(metadata, stream)
        for path in (contents / 'Resources').glob('*.lproj/InfoPlist.strings'):
            localized = load_strings(path)
            localized.update(CFBundleName=name, CFBundleDisplayName=display_name)
            # The executable identity is intentionally read from the base Info.plist.
            localized.pop('CFBundleExecutable', None)
            with path.open('wb') as stream:
                plistlib.dump(localized, stream, fmt=plistlib.FMT_BINARY)
    validate_helper_brand(app)


def assemble(base, receipt, output, native_launch=False, production_version=None, production_build=None):
    base, receipt, output = map(checked, (base, receipt, output))
    expected_name = 'Boaz.app' if production_version else 'Chromium.app'
    if output.name != expected_name:
        raise RuntimeError(f'Output must name the application bundle {expected_name}, not its parent directory')
    if output.exists() or output.is_symlink():
        raise RuntimeError('Refusing to overwrite an existing application artifact')
    record = json.loads(receipt.read_text())
    library = checked(record['immutable_copy'])
    native_receipt = json.loads((ROOT / 'native-built.json').read_text())
    ui_header_sha256 = record.get('abi_header_sha256')
    ui_library_sha256 = record.get('ui_library_sha256')
    if not all(isinstance(value, str) and re.fullmatch(r'[0-9a-f]{64}', value)
               for value in (ui_header_sha256, ui_library_sha256)):
        raise RuntimeError('UI receipt lacks verified header/library provenance; rebuild the UI')
    if ui_header_sha256 != native_receipt.get('host', {}).get('files', {}).get('boaz_host.h'):
        raise RuntimeError('UI bridge header differs from the completed native build')
    if not library.is_file() or library.is_symlink():
        raise RuntimeError('UI receipt library is not a regular file')
    with library.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != ui_library_sha256:
            raise RuntimeError('UI library differs from its completed build receipt')
    source_lock = json.loads((HERE / 'source.lock.json').read_text())
    framework = base / 'Contents/Frameworks/Chromium Framework.framework/Versions' / source_lock['chromium_version'] / 'Chromium Framework'
    with framework.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != native_receipt['framework_sha256']:
            raise RuntimeError('Base application differs from the completed native build receipt')
    blocker_receipt = native_receipt['blocking']
    blocker = checked(blocker_receipt['library'])
    if (blocker.name != 'libboaz_adblock.dylib' or
            hashlib.sha256(blocker.read_bytes()).hexdigest() != blocker_receipt['library_sha256']):
        raise RuntimeError('Completed content-blocking library checksum differs')
    verified_assets = blocking_assets(blocker_receipt)
    cli = checked(record['cli'])
    if not cli.is_file() or not os.access(cli, os.X_OK):
        raise RuntimeError('Completed UI build must include the executable CLI')
    resources = [checked(item['staged']) for item in record['resources_and_frameworks']]
    distribution = record.get('distribution_info')
    if not isinstance(distribution, dict) or not distribution.get('SUPublicEDKey'):
        raise RuntimeError('Build receipt requires resolved Boaz distribution metadata')
    if not any(item.name == 'Boaz.icns' and item.is_file() for item in resources):
        raise RuntimeError('Build receipt requires the Boaz application icon')
    bundle = next((p for p in resources if p.name == 'BoazResources.bundle'), None)
    # Receipts from before the Dock tile plug-in existed stage without it.
    dock_tile = next((p for p in resources if p.suffix == '.docktileplugin'), None)
    sparkle = next((p for p in resources if p.name == 'Sparkle.framework'), None)
    if bundle is None or sparkle is None or not library.is_file():
        raise RuntimeError('Completed UI build must include its library, resources, and Sparkle')
    for name in ('Assets.car', 'easylist_min_content_blocker.json'):
        if not (bundle / 'Contents/Resources' / name).is_file():
            raise RuntimeError(f'Missing Boaz resource: {name}')
    if not (base / 'Contents/MacOS/Chromium').is_file():
        raise RuntimeError('Expected the pinned Chromium development app')
    output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/usr/bin/ditto', '--clone', str(base), str(output)], check=True)
    if native_launch:
        info = output / 'Contents/Info.plist'
        with info.open('rb') as stream:
            metadata = plistlib.load(stream)
        metadata.update({'CFBundleIdentifier': 'com.chenkahana.boaz.chromium.dev',
                         'BoazNativeApplication': True, 'BoazDistributionChannel': 'development',
                         'CrProductDirName': 'Boaz Chromium Development'})
        metadata['CFBundleIconFile'] = 'Boaz.icns'
        metadata.pop('CFBundleIconName', None)
        if dock_tile is not None:
            metadata['NSDockTilePlugIn'] = dock_tile.name
        # Receipts from before the UI build recorded its commit leave it out; Report a Problem says "unknown".
        if isinstance(record.get('commit'), str) and re.fullmatch(r'[0-9a-f]{7,40}', record['commit']):
            metadata['BoazCommit'] = record['commit']
        if production_version:
            metadata.update({key: value for key, value in distribution.items() if key.startswith('SU')})
            metadata.update({'CFBundleIdentifier': 'com.chenkahana.boaz', 'BoazDistributionChannel': 'production',
                             'CrProductDirName': 'Boaz/Chromium',
                             'CFBundleShortVersionString': production_version, 'CFBundleVersion': production_build})
            environment = launch_environment(os.environ)
            if environment:
                metadata['LSEnvironment'] = {**metadata.get('LSEnvironment', {}), **environment}
        else:
            metadata['SUEnableAutomaticChecks'] = False
            metadata.pop('SUFeedURL', None)
        metadata['CFBundleURLTypes'] = distribution.get('CFBundleURLTypes', [])
        schemes = {scheme for entry in metadata['CFBundleURLTypes']
                   for scheme in entry.get('CFBundleURLSchemes', [])}
        if not {'http', 'https'}.issubset(schemes):
            raise RuntimeError('Boaz distribution must register both HTTP and HTTPS')
        for key, value in list(metadata.items()):
            if key.startswith('NS') and key.endswith('UsageDescription') and isinstance(value, str):
                metadata[key] = value.replace('Chromium', 'Boaz')
        for key, value in distribution.items():
            if key.startswith('NS') and key.endswith('UsageDescription'):
                metadata[key] = value
        metadata['LSApplicationCategoryType'] = 'public.app-category.productivity'
        url_types = metadata['CFBundleURLTypes']
        url_types.append({'CFBundleURLName': 'Boaz commands', 'CFBundleTypeRole': 'Viewer',
                          'CFBundleURLSchemes': ['boaz']})
        for declaration in metadata.get('UTExportedTypeDeclarations', []):
            if 'UTTypeDescription' in declaration:
                declaration['UTTypeDescription'] = declaration['UTTypeDescription'].replace('Chromium', 'Boaz')
        # Boaz's own types from project.yml, such as the sidebar's drag type: macOS leaves an undeclared type out of a drag.
        ours = distribution.get('UTExportedTypeDeclarations', [])
        identifiers = {declaration['UTTypeIdentifier'] for declaration in ours}
        metadata['UTExportedTypeDeclarations'] = [
            declaration for declaration in metadata.get('UTExportedTypeDeclarations', [])
            if declaration.get('UTTypeIdentifier') not in identifiers] + ours
        stage_brand(output, metadata)
        with info.open('wb') as stream:
            plistlib.dump(metadata, stream)
        rebrand_localized_strings(output, distribution)
        rebrand_helpers(output, next(item for item in resources if item.name == 'Boaz.icns'))
    cli_target = output / 'Contents/MacOS/boaz'
    if cli_target.exists() or cli_target.is_symlink():
        raise RuntimeError('CLI conflicts with base application')
    shutil.copy2(cli, cli_target)
    if native_launch:
        validate_brand(output)
    frameworks, destination = output / 'Contents/Frameworks', output / 'Contents/Resources'
    for item in [library, blocker, *resources]:
        if item.name == 'Assets.car':
            continue  # The catalog belongs to BoazResources.bundle.
        parent = (frameworks if item.suffix in ('.dylib', '.framework') else
                  output / 'Contents/PlugIns' if item.suffix == '.docktileplugin' else destination)
        parent.mkdir(exist_ok=True)
        target = parent / item.name
        if target.exists() or target.is_symlink():
            raise RuntimeError(f'Artifact conflicts with Chromium resource: {target}')
        if item.is_dir():
            shutil.copytree(item, target, symlinks=True)
        else:
            shutil.copy2(item, target)
    blocking_destination = destination / 'BoazBlocking'
    blocking_destination.mkdir()
    for name, data in verified_assets.items():
        with (blocking_destination / name).open('xb') as stream:
            stream.write(data)
    with (frameworks / library.name).open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != ui_library_sha256:
            raise RuntimeError('Staged UI library differs from its completed build receipt')
    manifest = {'application': str(output), 'base': str(base), 'ui_receipt': str(receipt),
                'ui_sha256': ui_library_sha256, 'abi_header_sha256': ui_header_sha256,
                'blocking_sha256': blocker_receipt['library_sha256'],
                'blocking_assets': {name: hashlib.sha256(data).hexdigest() for name, data in verified_assets.items()},
                'signed': False, 'published': False, 'production_metadata': bool(production_version),
                'remaining': ('Developer ID signing, notarization, upgrade and existing-feature acceptance.'
                              if production_version else 'Development signing and local runtime acceptance.')}
    with output.with_suffix('.assembly.json').open('x') as stream:
        json.dump(manifest, stream, indent=2)
    print(json.dumps(manifest, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base-app', required=True)
    parser.add_argument('--ui-receipt', required=True)
    parser.add_argument('--output', required=True)
    parser.add_argument('--native-launch', action='store_true', help='Requires packaged-launch-capable host; uses isolated development identity')
    parser.add_argument('--production-version')
    parser.add_argument('--production-build')
    parser.add_argument('--guarded', action='store_true', help=argparse.SUPPRESS)
    args = parser.parse_args()
    if bool(args.production_version) != bool(args.production_build):
        parser.error('Production version and build must be supplied together')
    if args.production_version and (not args.native_launch or
            not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,3}', args.production_version) or
            not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,3}', args.production_build)):
        parser.error('Production metadata requires native launch and numeric version/build values')
    if not args.guarded:
        command = ['/opt/homebrew/bin/python3.12', str(HERE.parent / 'cef/run-build.py'), '--',
                   '/opt/homebrew/bin/python3.12', str(Path(__file__).resolve()), '--guarded',
                   '--base-app', args.base_app, '--ui-receipt', args.ui_receipt, '--output', args.output] + (['--native-launch'] if args.native_launch else [])
        if args.production_version:
            command += ['--production-version', args.production_version, '--production-build', args.production_build]
        return subprocess.call(command)
    if Path.cwd() != ROOT.parent or os.environ.get('TMPDIR') != str(ROOT.parent / 'tmp'):
        raise RuntimeError('Assembly requires the verified SSD guard')
    assemble(args.base_app, args.ui_receipt, args.output, args.native_launch, args.production_version, args.production_build)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
