import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('stage_application', Path(__file__).with_name('stage-application.py'))
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


class LaunchEnvironmentTests(unittest.TestCase):
    def test_absent_key_changes_nothing(self):
        self.assertEqual(stage.launch_environment({}), {})
        self.assertEqual(stage.launch_environment({'BOAZ_GOOGLE_API_KEY': '  '}), {})

    def test_key_becomes_google_api_key(self):
        key = 'A' * 39
        self.assertEqual(stage.launch_environment({'BOAZ_GOOGLE_API_KEY': key + '\n'}), {'GOOGLE_API_KEY': key})

    def test_malformed_key_fails_the_build(self):
        for bad in ('short', 'has spaces in it ' * 3, 'x' * 80):
            with self.assertRaises(RuntimeError):
                stage.launch_environment({'BOAZ_GOOGLE_API_KEY': bad})


if __name__ == '__main__':
    unittest.main()
