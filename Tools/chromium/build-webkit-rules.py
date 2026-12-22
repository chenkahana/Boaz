#!/usr/bin/env python3
"""Regenerate the WebKit content blocker (Apps/Browser/content_blocker.json) from the Mac engine's rules.txt.

The WebKit builds (iPhone, and the Mac's WebKit configuration) get the same rules the Chromium build blocks with:
- the input must be the pinned rules.txt (its SHA-256 is checked against adblock/assets.lock.json);
- the converter runs on the same pinned, patched adblock-rust source, staged by build-adblock.py's vendor_source();
- the Boaz tracker-hosts section is left to the app, which compiles those hosts from ContentBlocking.domains.

usage: build-webkit-rules.py --rules /path/to/assets-…/rules.txt
Writes Apps/Browser/content_blocker.json and webkit-rules/webkit-rules.lock.json.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CRATE = HERE / 'adblock'
# Outside adblock/, whose files key the prebuilt Chromium base (chromium-base.py): nothing here changes that build.
CONVERTER = HERE / 'webkit-rules'
OUTPUT = REPO / 'Apps/Browser/content_blocker.json'
LOCK = CONVERTER / 'webkit-rules.lock.json'
MAX_INPUT = 64 * 1024 * 1024


def digest(data):
    return hashlib.sha256(data).hexdigest()


def load_build_adblock():
    spec = importlib.util.spec_from_file_location('build_adblock', HERE / 'build-adblock.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--rules', required=True, help='The pinned rules.txt from prepare-assets.py output')
    parser.add_argument('--keep-stage', action='store_true', help='Keep the staging directory for inspection')
    args = parser.parse_args()

    rules_path = Path(args.rules)
    if rules_path.stat().st_size > MAX_INPUT:
        raise ValueError('rules.txt exceeds the input limit')
    rules = rules_path.read_bytes()
    assets = json.loads((CRATE / 'assets.lock.json').read_bytes())
    if digest(rules) != assets['files']['rules.txt']['sha256']:
        raise ValueError('rules.txt does not match the pinned assets.lock.json; regenerate it with prepare-assets.py')

    root = Path(tempfile.mkdtemp(prefix='boaz-webkit-rules-')).resolve()
    try:
        (root / 'adblock').mkdir()
        stage = root / 'run/source'
        shutil.copytree(CRATE, stage, ignore=shutil.ignore_patterns('target'))
        shutil.copytree(CONVERTER, stage / 'webkit', ignore=shutil.ignore_patterns('target'))
        manifest = load_build_adblock().vendor_source(stage, root)
        crate = stage / 'webkit'
        env = dict(os.environ, CARGO_TARGET_DIR=str(root / 'target'))
        subprocess.run(['cargo', 'build', '--locked', '--release'], cwd=crate, env=env, check=True)
        binary = root / 'target/release/boaz-webkit-rules'
        output = root / 'content_blocker.json'
        report = root / 'report.json'
        subprocess.run([str(binary), str(rules_path), str(output), str(report)], check=True)

        summary = json.loads(report.read_bytes())
        encoded = output.read_bytes()
        if summary['input_sha256'] != digest(rules) or summary['output_sha256'] != digest(encoded):
            raise ValueError('Converter report does not match its input/output')
        rustc = subprocess.check_output(['rustc', '-V'], text=True).strip()
        lock = {
            'schema_version': 1,
            'output': str(OUTPUT.relative_to(REPO)),
            'rules_txt_sha256': summary['input_sha256'],
            'assets_lock_sha256': digest((CRATE / 'assets.lock.json').read_bytes()),
            'adblock_revision': manifest['revision'],
            'patches_lock_sha256': digest((CRATE / 'patches.lock.json').read_bytes()),
            'converter': {name: digest((CONVERTER / name).read_bytes())
                          for name in ('Cargo.toml', 'Cargo.lock', 'src/main.rs')},
            'rustc': rustc,
            'result': {key: value for key, value in summary.items() if key not in ('schema_version', 'input_sha256')},
        }
        OUTPUT.write_bytes(encoded)
        LOCK.write_text(json.dumps(lock, indent=2, sort_keys=True) + '\n')
        print(json.dumps({'status': 'written', 'output': str(OUTPUT.relative_to(REPO)),
                          'webkit_rules': summary['webkit_rules'], 'output_sha256': summary['output_sha256']}))
        return 0
    finally:
        if args.keep_stage:
            print('stage kept at', root, file=sys.stderr)
        else:
            shutil.rmtree(root, ignore_errors=True)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.CalledProcessError) as error:
        print('WebKit rule generation failed: ' + str(error), file=sys.stderr)
        sys.exit(1)
