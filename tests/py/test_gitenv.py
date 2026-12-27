"""tools/towerdev/gitenv.py: the environment without the variables that point git at a repository."""

import unittest
from unittest import mock

from towerdev import boottest, gitenv


class Clean(unittest.TestCase):
    def test_drops_exactly_the_repository_variables(self):
        env = {v: "x" for v in gitenv.GIT_REPO_VARS} | {"GIT_AUTHOR_NAME": "t", "PATH": "/bin", "GIT_CONFIG_NOSYSTEM": "1"}
        self.assertEqual(gitenv.clean(env), {"GIT_AUTHOR_NAME": "t", "PATH": "/bin", "GIT_CONFIG_NOSYSTEM": "1"})
        self.assertEqual(len(env), len(gitenv.GIT_REPO_VARS) + 3, "the argument is left alone")

    def test_defaults_to_the_process_environment(self):
        with mock.patch.dict("os.environ", {"GIT_DIR": "/x", "KEEP": "1"}):
            out = gitenv.clean()
        self.assertNotIn("GIT_DIR", out)
        self.assertEqual(out["KEEP"], "1")

    def test_boot_test_uses_the_same_list(self):
        self.assertIs(boottest.GIT_REPO_VARS, gitenv.GIT_REPO_VARS)


if __name__ == "__main__":
    unittest.main()
