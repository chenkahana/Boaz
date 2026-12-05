import plistlib
from pathlib import Path
import tempfile
import unittest

from application_brand import (DISPLAY_NAME, HELPER_VARIANTS, MAIN_EXECUTABLE,
                               POLICY_MANIFEST, stage_brand, validate_brand, validate_helper_brand)
from test_stage_launch_environment import stage


class ApplicationBrandTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name) / 'Boaz.app'
        self.macos = self.app / 'Contents/MacOS'
        self.macos.mkdir(parents=True)
        self.metadata = {
            'CFBundleExecutable': 'Chromium', 'CFBundleName': 'Chromium',
            'CFBundleIdentifier': 'com.chenkahana.boaz', 'CrProductDirName': 'Boaz/Chromium',
            'BoazDistributionChannel': 'production',
        }
        for name, data in (('Chromium', b'BROWSER'), ('boaz', b'CLI')):
            path = self.macos / name
            path.write_bytes(data)
            path.chmod(0o755)

    def write_plist(self):
        (self.app / 'Contents/Info.plist').write_bytes(plistlib.dumps(self.metadata))

    def test_stage_removes_policy_manifest_bundle(self):
        manifest = self.app / POLICY_MANIFEST
        (manifest / 'Contents/Resources/en.lproj').mkdir(parents=True)
        (manifest / 'Contents/Resources/org.chromium.Chromium.manifest').write_text('x')
        stage_brand(self.app, self.metadata)
        self.write_plist()
        self.assertFalse(manifest.exists() or manifest.is_symlink())
        validate_brand(self.app)

    def test_validate_rejects_policy_manifest(self):
        stage_brand(self.app, self.metadata)
        self.write_plist()
        (self.app / POLICY_MANIFEST).mkdir(parents=True)
        with self.assertRaises(RuntimeError):
            validate_brand(self.app)

    def test_stage_preserves_cli_and_identity(self):
        stage_brand(self.app, self.metadata)
        self.write_plist()
        validate_brand(self.app)
        self.assertNotEqual(MAIN_EXECUTABLE.casefold(), 'boaz')
        self.assertEqual((self.macos / 'boaz').read_bytes(), b'CLI')
        self.assertEqual((self.macos / MAIN_EXECUTABLE).read_bytes(), b'BROWSER')
        self.assertFalse((self.macos / 'Chromium').exists())
        self.assertEqual(self.metadata['CFBundleDisplayName'], DISPLAY_NAME)
        self.assertEqual(self.metadata['CFBundleIdentifier'], 'com.chenkahana.boaz')
        self.assertEqual(self.metadata['CrProductDirName'], 'Boaz/Chromium')
        self.assertEqual(self.metadata['BoazDistributionChannel'], 'production')

    def test_unexpected_destination_is_not_overwritten(self):
        target = self.macos / MAIN_EXECUTABLE
        target.write_bytes(b'conflict')
        with self.assertRaises(RuntimeError):
            stage_brand(self.app, self.metadata)
        self.assertEqual(target.read_bytes(), b'conflict')
        self.assertEqual((self.macos / 'Chromium').read_bytes(), b'BROWSER')

    def test_signing_validation_detects_renamed_back_or_missing_cli(self):
        stage_brand(self.app, self.metadata)
        self.write_plist()
        (self.macos / 'boaz').unlink()
        with self.assertRaises(RuntimeError):
            validate_brand(self.app)
        self.metadata['CFBundleExecutable'] = 'Chromium'
        self.write_plist()
        with self.assertRaises(RuntimeError):
            validate_brand(self.app)

    def test_localized_plist_does_not_override_outer_names(self):
        localization = self.app / 'Contents/Resources/en.lproj/InfoPlist.strings'
        localization.parent.mkdir(parents=True)
        localization.write_bytes(plistlib.dumps({
            'CFBundleDisplayName': 'Chromium',
            'CFBundleName': 'Chromium',
            'CFBundleExecutable': 'Chromium',
            'NSCameraUsageDescription': 'Chromium requests camera access.',
        }))
        stage.rebrand_localized_strings(self.app, {})
        data = plistlib.loads(localization.read_bytes())
        self.assertEqual(data, {'NSCameraUsageDescription': 'Boaz requests camera access.'})


class HelperBrandTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name) / 'Boaz.app'
        self.root = self.app / 'Contents/Frameworks/Chromium Framework.framework/Helpers'
        self.icon = Path(tmp.name) / 'Boaz.icns'
        self.icon.write_bytes(b'fixture icon')
        for n, suffix in enumerate(HELPER_VARIANTS):
            internal = f'Chromium Helper{suffix}'
            contents = self.root / f'{internal}.app' / 'Contents'
            macos = contents / 'MacOS'
            macos.mkdir(parents=True)
            binary = macos / internal
            binary.write_bytes(internal.encode())
            binary.chmod(0o755)
            info = {'CFBundleName': internal, 'CFBundleDisplayName': internal,
                    'CFBundleExecutable': internal, 'CFBundleIdentifier': f'org.chromium.synthetic.{n}'}
            (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
            locale = contents / 'Resources' / 'base.lproj'
            locale.mkdir(parents=True)
            (locale / 'InfoPlist.strings').write_bytes(plistlib.dumps(info))

    def test_all_nine_metadata_names_preserve_identity_and_binary(self):
        stage.rebrand_helpers(self.app, self.icon)
        validate_helper_brand(self.app)
        self.assertEqual(len(list(self.root.glob('*.app'))), 9)
        for n, suffix in enumerate(HELPER_VARIANTS):
            internal, name = f'Chromium Helper{suffix}', f'Boaz Helper{suffix}'
            contents = self.root / f'{internal}.app' / 'Contents'
            info = plistlib.loads((contents / 'Info.plist').read_bytes())
            locale = plistlib.loads((contents / 'Resources/base.lproj/InfoPlist.strings').read_bytes())
            self.assertEqual(info['CFBundleName'], name)
            self.assertEqual(locale['CFBundleName'], name)
            self.assertEqual(info['CFBundleIdentifier'], f'org.chromium.synthetic.{n}')
            self.assertEqual(info['CFBundleExecutable'], internal)
            self.assertNotIn('CFBundleExecutable', locale)
            self.assertEqual((contents / 'MacOS' / internal).read_bytes(), internal.encode())
            expected_display = 'Boaz' if suffix.endswith('Alerts)') else name
            self.assertEqual(info['CFBundleDisplayName'], expected_display)
            self.assertEqual(locale['CFBundleDisplayName'], expected_display)
            self.assertEqual((contents / 'Resources/Boaz.icns').exists(), suffix.endswith('Alerts)'))

    def test_extra_helper_variant_fails_before_branding(self):
        (self.root / 'Chromium Helper (Unexpected).app').mkdir()
        with self.assertRaisesRegex(RuntimeError, 'inventory changed'):
            stage.rebrand_helpers(self.app, self.icon)

    def test_signing_guard_rejects_changed_executable_even_with_branding(self):
        stage.rebrand_helpers(self.app, self.icon)
        p = self.root / 'Chromium Helper.app' / 'Contents/Info.plist'
        d = plistlib.loads(p.read_bytes())
        d['CFBundleExecutable'] = 'Boaz Helper'
        p.write_bytes(plistlib.dumps(d))
        with self.assertRaisesRegex(RuntimeError, 'Unexpected helper names'):
            validate_helper_brand(self.app)


if __name__ == '__main__':
    unittest.main()
