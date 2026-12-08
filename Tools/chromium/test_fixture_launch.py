import importlib.util
from pathlib import Path
import plistlib
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("fixture_launch", Path(__file__).with_name("fixture-launch.py"))
launch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launch)


class FixtureLaunchTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name).resolve()
        self.app = self.root / "Fake.app"
        self.binary = self.app / "Contents/MacOS/Chromium"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_bytes(b"test data, never executed")
        self.binary.chmod(0o700)
        self.info = {"CFBundleIdentifier": launch.DEV_ID, "BoazDistributionChannel": "development",
                     "BoazNativeApplication": True, "CrProductDirName": launch.PRODUCT,
                     "CFBundleExecutable": "Chromium"}
        self.write_info()

    def write_info(self):
        with (self.app / "Contents/Info.plist").open("wb") as output:
            plistlib.dump(self.info, output)

    def test_only_disposable_data_and_mock_are_planned(self):
        argv, env = launch.launch_plan(launch.executable_for(self.app), self.root / "throwaway")
        home = Path(env["HOME"])
        self.assertEqual(home, Path(env["CFFIXED_USER_HOME"]))
        self.assertEqual(argv[1], f"--user-data-dir={home}/Library/Application Support/{launch.PRODUCT}")
        self.assertIn("--use-mock-keychain", argv)
        self.assertIn("-BoazUITest", argv)

    def test_production_and_wrong_product_rejected(self):
        self.info["BoazDistributionChannel"] = "production"
        self.write_info()
        with self.assertRaisesRegex(ValueError, "development-channel"):
            launch.executable_for(self.app)
        self.info.update(BoazDistributionChannel="development", CrProductDirName="Other")
        self.write_info()
        with self.assertRaisesRegex(ValueError, "development-channel"):
            launch.executable_for(self.app)

    def test_executable_symlink_rejected(self):
        target = self.root / "external"
        self.binary.rename(target)
        self.binary.symlink_to(target)
        with self.assertRaisesRegex(ValueError, "symlink"):
            launch.executable_for(self.app)

    @patch.object(launch.pwd, "getpwnam")
    def test_protected_user_any_alias_shared_home_or_root_rejected(self, accounts):
        protected = SimpleNamespace(pw_uid=501, pw_dir="/Users/protected")
        other = SimpleNamespace(pw_uid=502, pw_dir="/Users/disposable")
        accounts.side_effect = [protected, other, protected, protected, protected,
                                SimpleNamespace(pw_uid=502, pw_dir=protected.pw_dir),
                                protected, SimpleNamespace(pw_uid=0, pw_dir="/var/root"),
                                protected, other, protected, other]
        launch.require_disposable_user("protected", "fixture", 502, 502)
        for actual in (501, 502, 0, 503):
            with self.assertRaisesRegex(ValueError, "separate disposable"):
                launch.require_disposable_user("protected", "fixture", actual, actual)

        with self.assertRaisesRegex(ValueError, "active GUI session"):
            launch.require_disposable_user("protected", "fixture", 502, 501)

    @patch.object(launch.subprocess, "Popen")
    def test_default_is_plan_only(self, popen):
        with patch("sys.argv", ["fixture-launch.py", "--app", str(self.app)]), patch("builtins.print"):
            launch.main()
        popen.assert_not_called()


if __name__ == "__main__":
    unittest.main()
