"""The launchers of tools/towerdev: build.sh and tools/compare-roots.sh run tools/tw, which runs `python3 -m towerdev`.
Each is tracked executable (the docs run `./build.sh` and `tools/tw test`), and each wrapper runs tw through `sh`, so
no wrapper needs tw's own exec bit. A fork's own wrappers are its own cases' (a subclass naming them in WRAPPERS)."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TW = "tools/tw"
REFUSAL = "tw: python3 >= 3.12 is required (found none)\n"  # tools/tw's line: it ran, and found no interpreter


def has_git() -> bool:
    try:
        return subprocess.run(["git", "-C", str(REPO), "rev-parse", "--verify", "-q", "HEAD^{commit}"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


class Launchers(unittest.TestCase):
    WRAPPERS: tuple[str, ...] = ("build.sh", "tools/compare-roots.sh")  # the wrappers these cases check, repo-relative

    def launchers(self) -> list[str]:
        return [*self.WRAPPERS, TW]

    @unittest.skipUnless(has_git(), "the repo has no git here (the modes are git's)")
    def test_tracked_executable(self):
        out = subprocess.run(["git", "-C", str(REPO), "ls-files", "-s", "--", *self.launchers()], check=True,
                             capture_output=True, text=True).stdout
        modes = {line.split("\t", 1)[1]: line.split()[0] for line in out.splitlines()}
        self.assertEqual(modes, {p: "100755" for p in self.launchers()})

    def test_wrappers_run_tw_through_sh(self):
        with tempfile.TemporaryDirectory(prefix="tw-launch.") as d:
            t = Path(d)
            for p in self.launchers():
                (t / p).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(REPO / p, t / p)  # no mode: tw is not executable here
            env = dict(os.environ, TW_PYTHON=str(t / "nosuch"), HOME=d)
            env.pop("SI_REPO", None)
            for w in self.WRAPPERS:
                r = subprocess.run(["sh", str(t / w)], capture_output=True, text=True, env=env, cwd="/",
                                   stdin=subprocess.DEVNULL, timeout=30)
                self.assertEqual((r.returncode, r.stderr, r.stdout), (2, REFUSAL, ""), w)


if __name__ == "__main__":
    unittest.main()
