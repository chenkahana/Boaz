"""Names shared by native bundle staging and signing.

Do not use "Boaz" for the main executable: an installed CLI symlink targets
Contents/MacOS/boaz, which would resolve to the browser on case-insensitive
volumes. Keep that CLI path and the Chromium framework/helper paths unchanged.
"""

import os
from pathlib import Path
import plistlib

DISPLAY_NAME = 'Boaz'
MAIN_EXECUTABLE = 'Boaz Browser'


def stage_brand(app: Path, metadata: dict) -> None:
    """Rename the main executable in the *unsigned staged copy* only."""
    if metadata.get('CFBundleExecutable') != 'Chromium':
        raise RuntimeError('Expected the pinned Chromium main executable')
    macos = app / 'Contents/MacOS'
    source, target = (macos / name for name in ('Chromium', MAIN_EXECUTABLE))
    if source.is_symlink() or not source.is_file() or not os.access(source, os.X_OK):
        raise RuntimeError('Invalid Chromium main executable in staged bundle')
    if target.exists() or target.is_symlink():
        raise RuntimeError('Boaz main executable conflicts with base application')
    source.rename(target)
    metadata.update(CFBundleExecutable=MAIN_EXECUTABLE, CFBundleName=DISPLAY_NAME,
                    CFBundleDisplayName=DISPLAY_NAME)


def validate_brand(app: Path) -> None:
    """Fail closed if the staged/signed artifact loses the main basename."""
    with (app / 'Contents/Info.plist').open('rb') as stream:
        metadata = plistlib.load(stream)
    if any(metadata.get(key) != value for key, value in {
        'CFBundleExecutable': MAIN_EXECUTABLE,
        'CFBundleName': DISPLAY_NAME,
        'CFBundleDisplayName': DISPLAY_NAME,
    }.items()):
        raise RuntimeError('Missing Boaz executable/display branding')
    for name in (MAIN_EXECUTABLE, 'boaz'):
        path = app / 'Contents/MacOS' / name
        if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
            raise RuntimeError(f'Missing separate executable: {name}')


# These suffixes are the pinned macOS helpers, including both code paths for
# non-Aperitif/Aperitif renderer, GPU, utility, and notifications, plus CDM.
HELPER_VARIANTS = ('', ' (Renderer)', ' (GPU)', ' (Alerts)', ' (CDM)',
                   ' (Aperitif)', ' (Aperitif Renderer)', ' (Aperitif GPU)', ' (Aperitif Alerts)')


def helper_bundles(app: Path):
    root = app / 'Contents/Frameworks/Chromium Framework.framework/Helpers'
    expected = {f'Chromium Helper{suffix}.app' for suffix in HELPER_VARIANTS}
    actual = {path.name for path in root.glob('Chromium Helper*.app')}
    if actual != expected:
        raise RuntimeError('Pinned Chromium helper inventory changed; review branding and signing')
    for suffix in HELPER_VARIANTS:
        internal = f'Chromium Helper{suffix}'
        display = f'Boaz Helper{suffix}'
        # macOS notification attribution is deliberately the outer app's name.
        user_visible = DISPLAY_NAME if suffix.endswith('Alerts)') else display
        yield root / f'{internal}.app', internal, display, user_visible


def validate_helper_brand(app: Path) -> None:
    for helper, executable, name, display_name in helper_bundles(app):
        with (helper / 'Contents/Info.plist').open('rb') as stream:
            metadata = plistlib.load(stream)
        if any(metadata.get(key) != value for key, value in {
            'CFBundleExecutable': executable,
            'CFBundleName': name,
            'CFBundleDisplayName': display_name,
        }.items()):
            raise RuntimeError(f'Unexpected helper names: {helper.name}')
        binary = helper / 'Contents/MacOS' / executable
        if binary.is_symlink() or not binary.is_file() or not os.access(binary, os.X_OK):
            raise RuntimeError(f'Expected helper executable at its pinned path: {helper.name}')
