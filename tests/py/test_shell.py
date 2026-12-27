"""tools/towerdev/shell.py: run_ash, Python's one way into the ash libraries (it calls them, it never copies a rule)."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from towerdev.shell import run_ash

REPO = Path(__file__).resolve().parents[2]


class RunAsh(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-shell.")
        self.addCleanup(d.cleanup)
        self.lib = Path(d.name) / "lib.sh"
        self.lib.write_text(
            "x=from-the-lib\n"
            "args() { for a; do printf '[%s]\\n' \"$a\"; done; }\n"
            "fails() { echo out; echo err >&2; return 3; }\n"
            "where() { pwd; echo \"${TW_X:-unset}\"; }\n"
        )

    def test_run_ash_passes_args_verbatim(self):
        r = run_ash(str(self.lib), "args", "a b", "$x", "'q'", "-n", "", "*")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "[a b]\n[$x]\n['q']\n[-n]\n[]\n[*]\n")
        self.assertEqual(r.stderr, "")

    def test_run_ash_returns_rc(self):
        r = run_ash(str(self.lib), "fails")
        self.assertEqual(r.returncode, 3)
        self.assertEqual(r.stdout, "out\n")
        self.assertEqual(r.stderr, "err\n")

    def test_run_ash_passes_output_through(self):
        # stdout=None, stderr=None: the function writes to this process's own, in order (a child python's, merged)
        code = ("import sys; from towerdev.shell import run_ash; "
                f"r = run_ash({str(self.lib)!r}, 'fails', stdout=None, stderr=None); "
                "sys.exit(10 + r.returncode if r.stdout is None and r.stderr is None else 1)")
        r = subprocess.run([sys.executable, "-c", code], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                           env=dict(os.environ, PYTHONPATH=str(REPO / "tools")))
        self.assertEqual((r.returncode, r.stdout), (13, "out\nerr\n"))

    def test_run_ash_env_and_cwd(self):
        d = self.lib.parent
        r = run_ash(str(self.lib), "where", env={"PATH": "/usr/bin:/bin", "TW_X": "y"}, cwd=str(d))
        self.assertEqual(r.stdout, f"{d}\ny\n")

    def test_run_ash_calls_lib_sh(self):
        lib = str(REPO / "rootfs/usr/lib/toweros/lib.sh")
        self.assertEqual(run_ash(lib, "id_cmp", "toweros-20261004.13", "toweros-20261004.9").stdout, ">\n")
        self.assertEqual(run_ash(lib, "id_cmp", "toweros-x", "toweros-20261004.9").returncode, 2)


if __name__ == "__main__":
    unittest.main()
