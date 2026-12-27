"""tools/towerdev/suites.py: the environment files (tests/unit-envs, then the fork's UNIT_ENV_FILES) and the images."""

import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from towerdev import suites


def put(p: Path, text: str) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


class LoadEnvs(unittest.TestCase):
    def setUp(self):
        self.repo = Path(tempfile.mkdtemp(prefix="tw-suites."))
        self.addCleanup(shutil.rmtree, self.repo, True)

    def test_public_envs_only(self):
        put(self.repo / "tests/unit-envs", "# c\nhost a\n\nbt b\n")
        with mock.patch.object(suites, "UNIT_ENV_FILES", ("tests/unit-envs",)):
            self.assertEqual(suites.load_envs(self.repo), {"a": "host", "b": "bt"})

    def test_fork_file_appended(self):
        put(self.repo / "tests/unit-envs", "host a\nbt b\n")
        put(self.repo / "fork/unit-envs", "xt c\n")
        with mock.patch.object(suites, "UNIT_ENV_FILES", ("tests/unit-envs", "fork/unit-envs")), \
                mock.patch.object(suites, "ENVS", ("host", "bt", "xt")):
            self.assertEqual(suites.load_envs(self.repo), {"a": "host", "b": "bt", "c": "xt"})

    def test_duplicate_across_files_refused(self):
        put(self.repo / "tests/unit-envs", "host a\n")
        put(self.repo / "fork/unit-envs", "bt a\n")
        with mock.patch.object(suites, "UNIT_ENV_FILES", ("tests/unit-envs", "fork/unit-envs")):
            with self.assertRaises(ValueError) as cm:
                suites.load_envs(self.repo)
        self.assertIn("fork/unit-envs:1", str(cm.exception))
        self.assertIn("tests/unit-envs", str(cm.exception))

    def test_unknown_env_names_its_file(self):
        put(self.repo / "tests/unit-envs", "host a\nqq b\n")
        with mock.patch.object(suites, "UNIT_ENV_FILES", ("tests/unit-envs",)):
            with self.assertRaisesRegex(ValueError, "tests/unit-envs:2: unknown environment 'qq'"):
                suites.load_envs(self.repo)

    def test_env_image_delegates_to_local(self):
        with mock.patch.object(suites.extension, "attr",
                               lambda n, d: (lambda r, e: ("t", [e])) if n == "env_image" else d):
            self.assertEqual(suites.env_image(self.repo, "zz"), ("t", ["zz"]))

    def test_env_image_without_local_refuses(self):
        with mock.patch.object(suites.extension, "attr", lambda n, d: d):
            with self.assertRaisesRegex(ValueError, "no image for environment 'zz'"):
                suites.env_image(self.repo, "zz")


if __name__ == "__main__":
    unittest.main()
