"""tools/towerdev/extension.py (a fork's one hook into tw) and the dispatcher that reads it. Each case copies the
package into a temporary dir, with or without a local.py, and runs `python3 -c` there with PYTHONPATH set, so the real
package's local.py never leaks into the "absent" case."""

import ast
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
DISPATCH = "import sys\nfrom towerdev.__main__ import main\nsys.exit(main(sys.argv[1:]))"


class ExtensionCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="tw-extension."))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        shutil.copytree(REPO / "tools/towerdev", self.tmp / "towerdev",
                        ignore=shutil.ignore_patterns("__pycache__", "local.py"))

    def run_py(self, code: str, *args: str) -> subprocess.CompletedProcess:
        env = dict(os.environ, PYTHONPATH=str(self.tmp), PYTHONSAFEPATH="1", PYTHONDONTWRITEBYTECODE="1")
        return subprocess.run([sys.executable, "-c", code, *args], env=env, capture_output=True, text=True)

    def test_local_absent_gives_none(self):
        r = self.run_py("from towerdev import extension\n"
                        "print(extension.local() is None, extension.attr('X', 7))")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "True 7"), r.stderr)

    def test_local_present_adds_command(self):
        (self.tmp / "towerdev/local.py").write_text('COMMANDS = {"hello": "hello"}\n')
        (self.tmp / "towerdev/hello.py").write_text("def main(argv):\n    print('hello', *argv)\n    return 3\n")
        r = self.run_py(DISPATCH, "hello", "a", "b")
        self.assertEqual((r.returncode, r.stdout.strip()), (3, "hello a b"), r.stderr)

    def test_without_local_ci_is_unknown(self):
        r = self.run_py(DISPATCH, "ci")
        self.assertEqual(r.returncode, 2)
        self.assertIn("unknown command: ci", r.stderr)

    def test_after_bless_listed(self):
        # deploy's hook (R196) is a name local.py may define: the docstring's list says it, its signature and reader
        lines = ast.get_docstring(ast.parse((REPO / "tools/towerdev/extension.py").read_text())).splitlines()
        at = [i for i, line in enumerate(lines) if line.split()[:1] == ["AFTER_BLESS"]]
        self.assertEqual(len(at), 1, lines)
        entry = lines[at[0]]
        for line in lines[at[0] + 1:]:  # its continuation lines, indented past the names
            if not line.startswith("   "):
                break
            entry += " " + line.strip()
        self.assertIn("(host, bid, root)", entry)
        self.assertIn("(deploy)", entry)

    def test_broken_local_import_raises(self):
        (self.tmp / "towerdev/local.py").write_text("import no_such_module_anywhere\n")
        r = self.run_py("from towerdev import extension\nprint(extension.local())")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no_such_module_anywhere", r.stderr)


if __name__ == "__main__":
    unittest.main()
