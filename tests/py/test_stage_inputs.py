"""tools/towerdev/stage_inputs.py (tw stage-inputs; a fork's wrapper of it is its own cases'): the
sets, keys, output and exit codes, against literals and against the tool's documented rules (the image set is all but
IMAGE_NOT plus BUILD_TOOLS; a key hashes the fixed preimage of tools/towerdev/stage_inputs.py, rebuilt here from the
repo's own history). The sh original these cases once compared it with is gone; the literals are what the two agreed on
while both existed. The script runs as a process, in this environment, with SI_REPO set as a runner sets it.

The rules are public by default and a fork's towerdev.local adds to them: the cases of class Rules run the module with
and without a (fake) local; the others run on this tree. There is no rig stage and no boot path (R175): a local's
BOOT_NOT or RIG_HARNESS changes nothing. A fork's own table of its sets is its own file (test_*_fork.py)."""

import ast
import contextlib
import hashlib
import importlib
import io
import os
from concurrent.futures import ThreadPoolExecutor
import re
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
import unittest.mock
from pathlib import Path

from towerdev import extension
from towerdev import stage_inputs as si
from towerdev import suites

REPO = Path(__file__).resolve().parents[2]
K1 = "1" * 64
STAGES = ("image",)  # the set that is a rule of the module's, not a suite's row


@contextlib.contextmanager
def reloaded(local=None, site=None):
    """towerdev.stage_inputs read again as if towerdev.local were LOCAL (a namespace, or None: a public checkout) and
    TOWEROS_SITE were SITE; si is that module for the block, the real one again after it."""
    env = {k: v for k, v in os.environ.items() if k != "TOWEROS_SITE"}
    if site:
        env["TOWEROS_SITE"] = site
    stack = contextlib.ExitStack()
    try:
        stack.enter_context(unittest.mock.patch.object(extension, "local", lambda: local))
        stack.enter_context(unittest.mock.patch.dict(os.environ, env, clear=True))
        yield importlib.reload(si)
    finally:
        stack.close()  # the patches off first, so the reload reads the real local and environment
        importlib.reload(si)


DISPATCH = {"tools/tw", "tools/towerdev/__main__.py", "tools/towerdev/extension.py"}  # what the build runs besides the closure

# the site's own paths and the names around it: every prefix of its name, its name with a character more or less
# (the lookahead of IMAGE_NOT names the site, so these are its edges)
_S = si.SITE
SITE_EDGES = [f"sites/{_S}/system.conf", f"sites/{_S}/checks.sh", f"sites/{_S}/rootfs/etc/motd",
              f"sites/{_S}/modules/m/module.conf", f"sites/{_S}x/system.conf", f"sites/{_S}2/checks.sh",
              f"sites/x{_S}/system.conf", f"sites/{_S[:-1]}x/x", f"sites/{_S}/README.md", f"sites/{_S}",
              f"sites/{_S}x"] + [f"sites/{_S[:i]}/x" for i in range(1, len(_S))]
# paths at the edges of each pattern, beside the tree's and its history's (as the script sees them)
EDGES = SITE_EDGES + """\
sites/a/system.conf sites/foo/system.conf sites/foo/checks.sh sites/README.md sites/README.mdx sites//x
rootfs/etc/conf.d/watchdog rootfs/etc/conf.d/watchdogx rootfs/etc/conf.d/sshd rootfs/etc/conf.d/sshdx
rootfs/etc/conf.d/libvirtd rootfs/etc/conf.d/libvirtdx rootfs/etc/hosts rootfs/etc/hostsx rootfs/etc/hostname
rootfs/etc/inittab rootfs/etc/inittabx rootfs/etc/modules rootfs/etc/modulesx rootfs/etc/ssh/x rootfs/etc/sshx
rootfs/etc/new.conf rootfs/mnt/user rootfs/mntx rootfs/usr/local/bin/x rootfs/usr/local/sbin/x
rootfs/usr/local/sbin/tower-init rootfs/usr/local/sbin/tower-initx rootfs/usr/local/sbin/tower-vm-backup
rootfs/usr/lib/toweros/lib.sh rootfs/usr/lib/toweros/lib.shx rootfs/usr/lib/toweros/new.sh
rootfs/usr/libexec/toweros/backstop rootfs/usr/libexec/toweros/backstop.bak rootfs/usr/libexec/toweros/early.bak
modules/m/perms modules/m/permsx modules/m/checks.sh modules/m/checks.shx modules/m/files/etc/conf.d/x
modules/m/files/etc/samba/smb.conf modules/m/files/etc/exports modules/m/files/etc/exportsx modules/m/files/etc/x
modules/m/module.conf modules/m/render.sh modules//perms modules/perms
build/check.sh build/check-timers.sh build/checkx.sh build/fetch.sh build/seed.sh build/mkstick.sh
build/mkstick.shx build.sh build.shx buildx.sh config/packages config/new .gitignore .gitignorex a/.gitignore
.gitattributes rootfs/.gitattributes
fork.sh fork.shx fork/x fork/rig.py forkx/y
tests/lib.test.sh tests/lib.test.shx tests/fixtures/lib/x tests/fixtures/libx/y tests/sub/x.sh tests/x.sh
tests/prep-xml.test.sh tests/prep-xmlX.test.sh tests/fixtures/prep-xmlX/a tests/py/x.py tests/harness.sh
docs/x docsx/y README.md README.mdx x/README.md CLAUDE.md fork/ci/run.sh fork/ci/unit-envs fork/ci/unit-envsx
fork/cix/y fork/ci/stage-inputs.sh fork/ci/stage-inputs.shx fork/ci/status.sh fork/ci/statusx.sh
tools/tw tools/twx tools/towerdev/x.py tools/towerdevx/y tools/site-tool.sh tools/site-tool.shx
tools/t tools/to tools/tow tools/towe tools/tower tools/towerd tools/towerde tools/towerdev tools/tw/x tools/x
tools/towerdev/build.py tools/towerdev/build.pyx tools/towerdev/fetch.py tools/towerdev/shell.py tools/towerdev/fci.py
tools/towerdev/testrun.py tools/towerdev/__main__.py tools/towerdev/__init__.py tools/towerdev/sub/x.py
tools/site-disk.sh tools/compare-roots.sh tools/compare-roots.shy tests/fixtures/xml/a.xml
kit1/x kit2/x kit3/x newtop/file ü rootfs/ü -x
""".split() + ["a b", "rootfs/etc/n e w", '"rootfs/etc/q\\"uote"', '"docs/back\\\\slash"', "meta\trootfs/x",
               "meta\tdocs/x", "", "\t"]


def git(repo: Path, *args: str, env: dict | None = None) -> bytes:
    return subprocess.run(["git", "-C", str(repo), "-c", "core.quotePath=false", *args], check=True,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env).stdout


def has_git(repo: Path) -> bool:
    try:
        return subprocess.run(["git", "-C", str(repo), "rev-parse", "--verify", "-q", "HEAD^{commit}"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False



def lines(out: bytes) -> list[bytes]:
    """OUT's lines, split at \\n alone (bytes.splitlines would split at \\r too)."""
    return out.split(b"\n")[:-1] if out else []


def tree_order(repo: Path, rev: str = "HEAD") -> list[bytes]:
    return lines(git(repo, "ls-tree", "-r", "--full-tree", "--name-only", rev))


def dec(p: bytes) -> str:
    return p.decode("utf-8", "surrogateescape")


_TW_CMD = re.compile(r'tools/tw"\s*,\s*"([^"]+)"')  # a tw command a module runs: "/src/tools/tw", "fetch"
_DYNAMIC = {"importlib", "runpy"}  # an import the closure cannot follow
_EXTENSION = "extension"  # the one module that may import dynamically: it loads towerdev.local, a fork's file, by name


def build_closure(pkg: Path) -> set[str]:
    """The modules of PKG (towerdev) that the build runs: from __main__.py's COMMANDS, the module of `build` (build.sh
    runs `tw build`) and of every tw command a module of the closure runs (build.py runs the snapshot's `tools/tw
    fetch` in the builder), closed over their imports (ast), with __init__. Fails closed, AssertionError: an import
    neither of the standard library nor of a module file of PKG (tools/tw puts tools/ on PYTHONPATH: `import foo` would
    read tools/foo.py, no image input), a relative import above PKG, a dynamic import, an unknown tw command."""
    commands = None
    for node in ast.walk(ast.parse((pkg / "__main__.py").read_text())):
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "COMMANDS" for t in node.targets):
            commands = ast.literal_eval(node.value)
    assert isinstance(commands, dict), "__main__.py has no COMMANDS dict"

    def module(name: str, where: str) -> str:
        assert name and "." not in name and (pkg / f"{name}.py").is_file(), f"{where}: towerdev.{name} is no module file"
        return name

    todo, seen = [module(commands.get("build", ""), "tw build")], {"__init__"}
    while todo:
        m = todo.pop()
        if m in seen:
            continue
        seen.add(m)
        src = (pkg / f"{m}.py").read_text()
        for cmd in _TW_CMD.findall(src):
            assert cmd in commands, f"{m}.py runs tw {cmd}, which __main__.py does not know"
            todo.append(module(commands[cmd], f"{m}.py: tw {cmd}"))
        for node in ast.walk(ast.parse(src, f"{m}.py")):
            if isinstance(node, ast.Name) and node.id == "__import__":
                raise AssertionError(f"{m}.py: __import__, a dynamic import")
            if isinstance(node, ast.Import):
                for a in node.names:
                    top, _, rest = a.name.partition(".")
                    if top == "towerdev":  # import towerdev: __init__ alone
                        todo += [module(rest, f"{m}.py")] if rest else []
                    else:
                        assert top in sys.stdlib_module_names and (top not in _DYNAMIC or m == _EXTENSION), f"{m}.py: import {a.name}"
            elif isinstance(node, ast.ImportFrom):
                assert node.level <= 1, f"{m}.py: a relative import above the package"
                top, _, rest = (node.module or "").partition(".")
                if node.level == 1 and not node.module:  # from . import x: a module, or a name of __init__
                    todo += [a.name for a in node.names if (pkg / f"{a.name}.py").is_file()]
                elif node.level == 1:  # from .x import y
                    todo.append(module(node.module, f"{m}.py"))
                elif top == "towerdev":
                    todo += [module(rest, f"{m}.py")] if rest else [a.name for a in node.names
                                                                    if (pkg / f"{a.name}.py").is_file()]
                else:
                    assert top in sys.stdlib_module_names and top not in _DYNAMIC, f"{m}.py: from {node.module} import"
    return seen


def documented(stage: str, order: list[bytes]) -> list[bytes]:
    """The image set among ORDER, from the module's data alone as its header words the rule: (all but IMAGE_NOT) plus
    BUILD_TOOLS."""
    assert stage == "image"
    image_not, tools = re.compile(si.IMAGE_NOT), set(si.BUILD_TOOLS)

    def path(record: bytes) -> str:  # a "<meta>\t<path>" record is classified by what follows its last tab
        return dec(record).rsplit("\t", 1)[-1]

    return [r for r in order if path(r) in tools or not image_not.search(path(r))]


def expected(stage: str, order: list[bytes]) -> list[bytes]:
    """STAGE's members among ORDER (git-spelled paths): the documented rule for the image, the module's own membership
    (the golden tables pin it) for a unit suite."""
    if stage in STAGES:
        want = documented(stage, order)
        assert want == [p for p in order if si.members(stage, [dec(p)])], stage
        return want
    return [p for p in order if si.members(stage, [dec(p)])]


class Rules(unittest.TestCase):
    """The module's rules read through towerdev.local: a public checkout (no local) and a fork (a fake local)."""

    def test_image_set_has_default_site_only(self):
        with reloaded(None) as m:
            self.assertEqual(m.SITE, "example")
            self.assertEqual(m.members("image", ["sites/example/system.conf", "sites/example/rootfs/etc/motd"]),
                             ["sites/example/system.conf", "sites/example/rootfs/etc/motd"])
            for p in ("sites/other/system.conf", "sites/README.md", "sites/examplex/system.conf", "sites/e/x",
                      "docs/x", "tests/x", "tools/x", "local/x", ".github/x", "README.md", "CLAUDE.md",
                      "CONTRIBUTING.md", "UPGRADING.md", "SECURITY.md", "LICENSE"):
                self.assertEqual(m.members("image", [p]), [], p)
            for p in ("sites/example", "sites//x", "newtop/file", "LICENSEX", "x/LICENSE", "fork.sh", "fork/ci/run.sh",
                      "fork/x"):
                self.assertEqual(m.members("image", [p]), [p], f"{p}: no fork rule here")

    def test_image_set_follows_local_site(self):
        local = types.SimpleNamespace(DEFAULT_SITE="hv1")
        with reloaded(local) as m:
            self.assertEqual(m.members("image", ["sites/hv1/x", "sites/hv1/system.conf"]),
                             ["sites/hv1/x", "sites/hv1/system.conf"])
            self.assertEqual(m.members("image", ["sites/example/x", "sites/hv1x/x"]), [])
        with reloaded(local, site="other") as m:  # TOWEROS_SITE wins, as the build's own pick does
            self.assertEqual(m.members("image", ["sites/other/x", "sites/hv1/x"]), ["sites/other/x"])

    def test_local_adds_its_alternatives(self):
        local = types.SimpleNamespace(IMAGE_NOT=r"fork/|f\.sh$", BUILD_TOOLS=("tools/towerdev/local.py",))
        with reloaded(local) as m:
            self.assertEqual(m.members("image", ["fork/x", "f.sh", "g.sh", "docs/x"]), ["g.sh"])
            self.assertEqual(m.members("image", ["tools/towerdev/local.py", "tools/towerdev/other.py"]),
                             ["tools/towerdev/local.py"])
            for stage in ("unit-build-host", "unit-check-neg"):  # the rows that run the build's tools name local.py too
                self.assertEqual(m.members(stage, ["tools/towerdev/local.py"]), ["tools/towerdev/local.py"], stage)
        with reloaded(None) as m:
            self.assertEqual(m.members("image", ["fork/x", "tools/towerdev/local.py"]), ["fork/x"])
            for stage in ("unit-build-host", "unit-check-neg"):
                self.assertEqual(m.members(stage, ["tools/towerdev/local.py"]), [], stage)
            self.assertEqual(m.members("image", ["sites/example/checks.sh"]), ["sites/example/checks.sh"])

    def test_local_py_is_a_build_tool_whenever_it_exists(self):
        """build.py imports extension, which loads local.py (DEFAULT_SITE): a fork that lists nothing still keys it,
        and one that lists it gets it once."""
        with reloaded(types.SimpleNamespace()) as m:
            self.assertEqual(m.BUILD_TOOLS, m._BUILD_TOOLS_UPSTREAM + ("tools/towerdev/local.py",))
            self.assertEqual(m.members("image", ["tools/towerdev/local.py"]), ["tools/towerdev/local.py"])
        with reloaded(types.SimpleNamespace(BUILD_TOOLS=("tools/towerdev/local.py", "tools/x.py"))) as m:
            self.assertEqual(m.BUILD_TOOLS, m._BUILD_TOOLS_UPSTREAM + ("tools/towerdev/local.py", "tools/x.py"))
        with reloaded(None) as m:
            self.assertEqual(m.BUILD_TOOLS, m._BUILD_TOOLS_UPSTREAM)

    def test_reloaded_restores_after_a_failure(self):
        real = (si.SITE, si.IMAGE_NOT, si.members("image", ["h/x"]), si.members("image", ["sites/other/x"]))
        with self.assertRaises(AssertionError):
            with reloaded(types.SimpleNamespace(DEFAULT_SITE="zz", IMAGE_NOT="h/"), site="other") as m:
                self.assertEqual(m.SITE, "other")
                self.fail("on purpose")
        self.assertEqual((si.SITE, si.IMAGE_NOT, si.members("image", ["h/x"]), si.members("image", ["sites/other/x"])),
                         real)
        self.assertNotIn("TOWEROS_SITE", {k for k in os.environ if os.environ[k] == "other"})

    def test_no_rig_stage(self):
        """R175: `rig` is no stage, with or without a local, one that names a rig harness included: every command
        refuses it as any unknown stage, exit 2."""
        for local in (None, types.SimpleNamespace(RIG_HARNESS=r"^h/", BOOT_NOT=r"rootfs/etc/hosts$")):
            with reloaded(local) as m:
                self.assertFalse(m.valid_stage("rig"), local)
                self.assertTrue(m.valid_stage("image") and m.valid_stage("unit-lib"))
                with self.assertRaises(m.Refused):
                    m.members("rig", ["h/x", "rootfs/x"])
                for argv in (["in", "rig", "rootfs/x"], ["members", "rig"], ["list", "rig"], ["hash", "rig"],
                             ["diff", "rig", "HEAD", "HEAD"]):
                    err = io.StringIO()
                    with contextlib.redirect_stderr(err):
                        self.assertEqual(m.main(argv), 2, (local, argv))
                    self.assertIn("unknown stage: 'rig'", err.getvalue(), (local, argv))

    def test_local_boot_not_and_rig_harness_change_nothing(self):
        """R175: no boot path and no rig set. A local defining BOOT_NOT or RIG_HARNESS (a fork's file from before)
        changes no set and fails no lint: its rows are read by nothing, a dead one is linted by nothing, and the
        module keeps no BOOT_NOT, RIG_HARNESS or BOOT of its own."""
        paths = EDGES + ["harness/a", "nosuch/x", "rootfs/etc/hosts"]
        stages = ["image", "unit-zzz-unknown"] + [f"unit-{s}" for s in suites.all_suites(REPO)]
        with reloaded(None) as m:
            plain = {stage: m.members(stage, paths) for stage in stages}
            rows = m.row_alternatives()
        local = types.SimpleNamespace(BOOT_NOT=r"rootfs/etc/hosts$|nosuch/gone$", RIG_HARNESS=r"^(harness/|nosuch/)")
        with reloaded(local) as m:
            for name in ("BOOT_NOT", "RIG_HARNESS", "BOOT", "_BOOT_NOT_UPSTREAM", "_BOOT_NOT_LOCAL"):
                self.assertFalse(hasattr(m, name), name)
            for stage in stages:
                self.assertEqual(m.members(stage, paths), plain[stage], stage)
            self.assertEqual([r for r in m.row_alternatives() if "towerdev/local\\.py" not in r[1] and r[0] != "local BUILD_TOOLS"], rows,
                             "a local's BOOT_NOT adds no row to the dead-row lint") 
            self.assertFalse([r for r, _ in m.row_alternatives() if "BOOT" in r or "RIG" in r])

    def test_local_rows_first(self):
        with reloaded(None) as m:
            upstream = m.suite_ere("lib")
            self.assertEqual(upstream, m.UPSTREAM_SUITE_ERE["lib"])
            self.assertEqual(m.suite_ere("fork-ci"), ".", "a suite with no row takes everything")
            self.assertEqual(m.LOCAL_SUITE_ERE, {})
        local = types.SimpleNamespace(SUITE_ERE={"lib": r"^mine/$", "fork-ci": r"^fork/ci/", "kit-*": r"^r/"})
        with reloaded(local) as m:
            self.assertEqual(m.suite_ere("lib"), r"^mine/$", "the fork's row beats upstream's of the same name")
            self.assertEqual(m.suite_ere("fork-ci"), r"^fork/ci/")
            self.assertEqual(m.suite_ere("kit-rig"), r"^r/")
            self.assertEqual(m.suite_ere("early"), m.UPSTREAM_SUITE_ERE["early"], "the rest are upstream's")
            self.assertEqual(m.members("unit-fork-ci", ["fork/ci/run.sh", "rootfs/x"]), ["fork/ci/run.sh"])
            alts = {(row, a) for row, a in m.row_alternatives()}
            self.assertIn(("local suite lib", r"^mine/$"), alts)
            self.assertNotIn(("suite lib", upstream), [(r, a) for r, a in m.row_alternatives() if r != "suite lib"])

    def test_upstream_rows_name_no_fork_path(self):
        """Upstream's rows (and so a public checkout's dead-row lint) name nothing only a fork has: here the made-up
        fork paths of EDGES and the fork's hook; a fork's own names are its own cases'."""
        with reloaded(None) as m:
            text = " ".join(m.UPSTREAM_SUITE_ERE.values()) + m.IMAGE_NOT + m._BUILD_TOOLS_ERE
            for word in ("fork", "site-tool", "site-disk", "kit1", "local\\.py"):
                self.assertNotIn(word, text)
            # the one site upstream's rows may name is its template's
            self.assertEqual(set(re.findall(r"sites/\(?([a-z0-9][a-z0-9_-]*)", text)), {"example"})
            self.assertEqual([r for r, _ in m.row_alternatives() if r.startswith("local")], [])


class Scripts(unittest.TestCase):
    """Runs tw stage-inputs; SI_REPO is the case's."""
    repo = REPO

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-si.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.env = dict(os.environ, SI_REPO=str(self.repo), TW_PYTHON=sys.executable, PYTHONDONTWRITEBYTECODE="1")
        self.env.pop("PYTHONPATH", None)  # tools/tw sets its own

    def run_si(self, *args: str, stdin: bytes = b"") -> subprocess.CompletedProcess:
        return subprocess.run(["sh", str(REPO / "tools/tw"), "stage-inputs", *args], input=stdin, capture_output=True,
                              env=self.env)

    def out(self, *args: str, stdin: bytes = b"") -> bytes:
        r = self.run_si(*args, stdin=stdin)
        self.assertEqual(r.returncode, 0, f"{args}: {r.stderr.decode()}")
        return r.stdout

    def outs(self, calls: list[tuple], stdin: bytes = b"") -> dict[tuple, list[bytes]]:
        """arg tuple → the lines of out(), the calls run at once (each a process of its own)."""
        with ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
            futures = {c: ex.submit(self.out, *c, stdin=stdin) for c in calls}
        return {c: lines(f.result()) for c, f in futures.items()}

    def rebuilt_key(self, stage: str, files: list[bytes], salts: tuple = (), extras: tuple = ()) -> str:
        """The fixed preimage (`stage-inputs v1 <stage>`, a `salt` line per line of each salt, an `extra` line per
        extra, `files`, then `<mode> <blob> <path>`), rebuilt from the repo's own tree."""
        keep = set(files)
        pre = [b"stage-inputs v1 " + stage.encode()]
        for s in salts:
            pre += [b"salt " + line for line in s.encode().split(b"\n")]
        pre += [b"extra " + hashlib.sha256(Path(e).read_bytes()).hexdigest().encode() for e in extras]
        pre.append(b"files")
        for rec in lines(git(self.repo, "ls-tree", "-r", "--full-tree", "HEAD")):
            meta, _, path = rec.partition(b"\t")
            if path in keep:
                mode, _, oid = meta.split(b" ")
                pre.append(b" ".join((mode, oid, path)))
        return hashlib.sha256(b"\n".join(pre) + b"\n").hexdigest()


class Data(unittest.TestCase):
    def test_image_follows_its_rule_on_the_edges(self):
        order = [p.encode("utf-8", "surrogateescape") for p in EDGES]
        for stage in STAGES:
            self.assertEqual([p.encode("utf-8", "surrogateescape") for p in si.members(stage, EDGES)],
                             documented(stage, order), stage)

    def test_alternatives(self):
        self.assertEqual(si.alternatives(r"^a(b|c(d|e)$)f"), [r"^abf", r"^acd$f", r"^ace$f"])
        self.assertEqual(si.alternatives(r"^(x|t([^o/][^/]*)?)/|^y$"), [r"^x/", r"^t([^o/][^/]*)?/", r"^y$"])
        self.assertEqual(si.alternatives(r"^[]|(]x\.(p|q)"), [r"^[]|(]x\.p", r"^[]|(]x\.q"])
        self.assertEqual(si.alternatives(r"^(a|(?!b/)c)x"), [r"^ax", r"^(?!b/)cx"], "a lookahead is one literal")
        for ere in [si.IMAGE_NOT, *si.SUITE_ERE.values()]:  # their union is the row's set
            union = re.compile("|".join(f"(?:{a})" for a in si.alternatives(ere)))
            for p in EDGES:
                self.assertEqual(bool(union.search(p)), bool(re.search(ere, p)), (ere, p))

    def test_git_quote(self):
        self.assertEqual(si.git_quote("a b/ü/-x".encode()), "a b/ü/-x".encode())
        self.assertEqual(si.git_quote(b'q"\\\t\n\x01\x7f\xff'), b'"q\\"\\\\\\t\\n\\001\\177\xff"')

    def test_new_image_file_needs_no_row(self):
        """A new file under an image input's tree, or a new top-level path, is an image input with no row to add."""
        for p in ("rootfs/etc/new.conf", "rootfs/usr/lib/toweros/new.sh", "newtop/file", "build/fetch.sh",
                  f"sites/{si.SITE}/rootfs/etc/motd", "modules/m/perms", ".gitattributes", "rootfs/etc/ssh/sshd_config",
                  "build/check.sh", "modules/m/checks.sh", f"sites/{si.SITE}/checks.sh"):
            self.assertEqual(si.members("image", [p]), [p])

    def test_build_tools_are_the_builds_import_closure(self):
        """BUILD_TOOLS is what build.sh runs: tools/tw and __main__, and the closure of the modules of the tw commands
        the build runs (build, and the fetch build.py runs in the builder) over their imports; both ways, so a module
        the build comes to import fails here (fail closed) and a module it does not import needs no edit."""
        self.assertRegex((REPO / "build.sh").read_text(), r'/tools/tw" build "\$@"\n$', "build.sh runs tw build")
        closure = {f"tools/towerdev/{m}.py" for m in build_closure(REPO / "tools/towerdev")}
        local_py = {"tools/towerdev/local.py"} if extension.local() is not None else set()  # the build runs it through extension
        upstream = set(si.BUILD_TOOLS) - set(extension.attr("BUILD_TOOLS", ()))
        self.assertLessEqual(closure | DISPATCH | local_py, upstream)
        self.assertLessEqual(upstream, closure | DISPATCH | local_py)
        self.assertEqual(upstream - local_py, set(si._BUILD_TOOLS_UPSTREAM))
        self.assertEqual(len(set(si.BUILD_TOOLS)), len(si.BUILD_TOOLS))
        self.assertLessEqual({"tools/towerdev/build.py", "tools/towerdev/fetch.py"}, closure)

    def test_build_closure_fails_closed(self):
        """The closure follows a new import of the package, and refuses what it cannot follow."""
        with tempfile.TemporaryDirectory(prefix="tw-closure.") as d:
            pkg = Path(d)
            (pkg / "__init__.py").write_text("")
            (pkg / "__main__.py").write_text('COMMANDS = {"build": "build", "fetch": "fetch", "test": "testrun"}\n')
            (pkg / "fetch.py").write_text("import os\nfrom .shell import run_ash\n")
            (pkg / "shell.py").write_text("import subprocess\n")
            for name in ("extra", "more", "testrun"):
                (pkg / f"{name}.py").write_text("import json\n")
            (pkg / "build.py").write_text('import re\ncall(["-v", "x", "/src/tools/tw", "fetch", "--upstream-only"])\n')
            self.assertEqual(build_closure(pkg), {"__init__", "build", "fetch", "shell"})
            for body, got in (("from . import extra\n", "extra"), ("import towerdev.extra\n", "extra"),
                              ("from towerdev import extra\n", "extra"), ("from .extra import x\n", "extra"),
                              ('call(["/src/tools/tw", "test"])\n', "testrun")):
                (pkg / "build.py").write_text(body)
                self.assertIn(got, build_closure(pkg), body)
            (pkg / "build.py").write_text("from . import extra\n")
            (pkg / "extra.py").write_text("from . import more\n")
            self.assertIn("more", build_closure(pkg), "the closure is transitive")
            (pkg / "build.py").write_text("import towerdev\nimport os.path\n")
            self.assertEqual(build_closure(pkg), {"__init__", "build"})
            for body in ("import importlib\n", "x = __import__('towerdev.extra')\n", "from importlib import import_module\n",
                         "import tomllib_not_stdlib\n", "import compare_roots\n", "from .. import x\n",
                         "from .nosuch import x\n", 'call(["/src/tools/tw", "nosuch"])\n'):
                (pkg / "build.py").write_text(body)
                with self.assertRaises(AssertionError, msg=body):
                    build_closure(pkg)

    def test_build_tools_sets(self):
        """BUILD_TOOLS are image inputs and in the build-host and check-neg sets; no other tools/ path is an image
        input, a new module of the package included (it is in the towerdev set, and needs no row)."""
        for stage in ("image", "unit-build-host", "unit-check-neg"):
            self.assertEqual(si.members(stage, list(si.BUILD_TOOLS)), list(si.BUILD_TOOLS), stage)
        new = ["tools/towerdev/newmod.py", "tools/towerdev/sub/x.py", "tools/towerdev/build.pyx", "tools/twx",
               "tools/new.sh", "meta\ttools/towerdev/newmod.py"]
        for stage in (*STAGES, "unit-build-host", "unit-check-neg"):
            self.assertEqual(si.members(stage, new), [], stage)
        self.assertEqual(si.members("unit-towerdev", new[:3]), new[:3])
        if has_git(REPO):  # the tracked files, as every set is
            tracked = [dec(p) for p in lines(git(REPO, "ls-files", "--", "tools"))]
        else:  # an export without .git: the files on disk
            tracked = sorted(str(p.relative_to(REPO)) for p in (REPO / "tools").rglob("*")
                             if p.is_file() and "__pycache__" not in p.parts)
        self.assertEqual(si.members("image", tracked), sorted(si.BUILD_TOOLS), "no other tools/ file is an image input")

    def test_other_site_is_not_image(self):
        site = si.SITE
        for p in ("sites/foo/system.conf", "sites/foo/checks.sh", f"sites/{site}x/system.conf", f"sites/{site[0]}/system.conf"):
            for stage in STAGES:
                self.assertEqual(si.members(stage, [p]), [], (stage, p))
        self.assertEqual(si.members("image", [f"sites/{site}/system.conf"]), [f"sites/{site}/system.conf"])

    def test_unknown_stage_refused(self):
        for stage in ("smoke", "rig", "docs", "unit-", "unit-a/b", "unit-a\nb", "rigs"):
            with self.assertRaises(si.Refused, msg=repr(stage)):
                si.members(stage, ["x"])


class Members(Scripts):
    def test_members_on_history_and_edges(self):
        paths = list(EDGES)
        if has_git(REPO):  # every path the history ever held, the deleted files' included
            paths += sorted({p.decode("utf-8", "surrogateescape")
                             for p in lines(git(REPO, "log", "--format=", "--name-only", "HEAD")) if p})
        data = "".join(p + "\n" for p in paths).encode("utf-8", "surrogateescape")
        order = lines(data)
        stages = [*STAGES, "unit-zzz-unknown"] + [f"unit-{s}" for s in suites.all_suites(REPO)]
        stages += [f"unit-{p.replace('*', 'x')}" for p in si.SUITE_ERE if f"unit-{p}" not in stages]
        got = self.outs([("members", stage) for stage in stages], stdin=data)
        for stage in stages:
            self.assertEqual(got["members", stage], expected(stage, order), stage)
        self.assertGreater(len(order), 300 if has_git(REPO) else 100)  # the history adds most

    def test_in_matches_members(self):
        cases = [("image", "rootfs/x", 0), ("image", "docs/x", 1), ("unit-run", "", 1),
                 ("unit-lib", "docs/x\nrootfs/usr/lib/toweros/lib.sh", 0), ("rig", "rootfs/etc/inittab", 2)]
        for stage, path, rc in cases:
            self.assertEqual(self.run_si("in", stage, path).returncode, rc, (stage, path))


@unittest.skipUnless(has_git(REPO), "the repo has no git here (its tree is what these cases check)")
class Tree(Scripts):
    def test_list_and_key_are_the_sets_over_the_tree(self):
        order = tree_order(REPO)
        stages = [*STAGES, "unit-zzz-unknown"] + [f"unit-{s}" for s in suites.all_suites(REPO)]
        got = self.outs([(cmd, stage) for stage in stages for cmd in ("list", "hash")])
        for stage in stages:
            want = expected(stage, order)
            self.assertEqual(got["list", stage], want, stage)
            self.assertEqual(got["hash", stage], [self.rebuilt_key(stage, want).encode()], stage)
        self.assertGreater(len(got["list", "image"]), 50)
        sums = self.tmp / "SHA256SUMS"
        sums.write_bytes(b"x  toweros-20261004.1/a\n")
        for stage, salts, args in (("unit-check-neg", ("toweros-20261004.1",),
                                    ["--salt", "toweros-20261004.1", "--extra", str(sums), "unit-check-neg"]),
                                   ("image", ("a b", "c\nd", ""),
                                    ["--salt", "a b", "--salt", "c\nd", "--salt", "", "--extra", str(sums),
                                     "--extra", str(sums), "image", "HEAD"])):
            extras = (sums,) * args.count("--extra")
            key = self.rebuilt_key(stage, got["list", stage], salts, extras)
            self.assertEqual(self.out("hash", *args).decode().strip(), key, args)
        self.assertEqual(self.out("hash", "--", "unit-lib", "").decode().strip(),
                         self.rebuilt_key("unit-lib", got["list", "unit-lib"]))

    def test_build_tools_are_tracked_image_inputs(self):
        """Over the tree: every BUILD_TOOLS path is tracked and in the image set."""
        self.assertLessEqual({p.encode() for p in si.BUILD_TOOLS}, set(lines(self.out("list", "image"))))

    def test_diff_is_the_changed_paths_in_the_set(self):
        """BASE is HEAD's 40th ancestor; a history shorter than that (a fresh public copy) diffs from a root commit of
        the empty tree, made in a shared clone (the repo itself is never written)."""
        repo, rev = REPO, git(REPO, "rev-parse", "HEAD").strip().decode()
        base = git(REPO, "rev-list", "--max-count=1", "--skip=40", "HEAD").strip().decode()
        if not base:
            repo = self.tmp / "clone"
            git(self.tmp, "clone", "-q", "--shared", "--no-checkout", str(REPO), str(repo))
            empty = git(repo, "hash-object", "-t", "tree", "-w", os.devnull).strip().decode()
            env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t",
                       GIT_COMMITTER_EMAIL="t@t")
            base = git(repo, "commit-tree", empty, "-m", "the empty tree", env=env).strip().decode()
            self.env["SI_REPO"] = str(repo)
        order = lines(git(repo, "diff", "--no-renames", "--name-only", base, rev, "--"))
        self.assertGreater(len(order), 10)
        stages = [*STAGES, "unit-zzz-unknown"] + [f"unit-{s}" for s in suites.all_suites(REPO)]
        got = self.outs([("diff", stage, base, rev) for stage in stages])
        for stage in stages:
            self.assertEqual(got["diff", stage, base, rev], expected(stage, order), stage)


# what the odd-path repo (OddPaths.setUp) lists, as the sh original printed it
ODD_IMAGE = {
    "c1": [b'-x', b'a b', b'"docs/del\\177"', b'"rootfs/back\\\\slash"', b'rootfs/etc/inittab', b'rootfs/etc/n e w',
           b'"rootfs/etc/q\\"uote"', b'"rootfs/n\\nl"', b'rootfs/usr/lib/toweros/lib.sh', b'rootfs/\xff\xfe',
           b'"tests/fixtures/lib/t\\tab"', b'\xc3\xbc'],
    "head": [b'-x', b'-y z', b'a b', b'"docs/del\\177"', b'"rootfs/back\\\\slash"', b'rootfs/etc/inittab',
             b'rootfs/etc/n e w', b'"rootfs/etc/q\\"uote"', b'"rootfs/n\\nl"', b'rootfs/usr/lib/toweros/lib.sh',
             b'rootfs/\xff\xfe', b'"tests/fixtures/lib/t\\tab"'],
}
ODD_LIB = [b'rootfs/usr/lib/toweros/lib.sh', b'tests/fixtures/lib/\xc3\xbc x', b'tests/lib.test.sh']
ODD_CHECK_NEG = [b'rootfs/etc/inittab', b'rootfs/etc/n e w', b'rootfs/usr/lib/toweros/lib.sh', b'rootfs/\xff\xfe']
ODD_UNKNOWN = {
    "c1": [b'-x', b'a b', b'docs/d', b'"docs/del\\177"', b'"rootfs/back\\\\slash"', b'rootfs/etc/inittab',
           b'rootfs/etc/n e w', b'"rootfs/etc/q\\"uote"', b'"rootfs/n\\nl"', b'rootfs/usr/lib/toweros/lib.sh',
           b'rootfs/\xff\xfe', b'"tests/fixtures/lib/t\\tab"', b'tests/fixtures/lib/\xc3\xbc x', b'tests/lib.test.sh',
           b'\xc3\xbc'],
    "head": [b'-x', b'-y z', b'a b', b'docs/d', b'"docs/del\\177"', b'"rootfs/back\\\\slash"', b'rootfs/etc/inittab',
             b'rootfs/etc/n e w', b'"rootfs/etc/q\\"uote"', b'"rootfs/n\\nl"', b'rootfs/usr/lib/toweros/lib.sh',
             b'rootfs/\xff\xfe', b'"tests/fixtures/lib/t\\tab"', b'tests/fixtures/lib/\xc3\xbc x',
             b'tests/lib.test.sh'],
}
# the keys depend on modes, blob ids and paths alone, so they are the same in every checkout of that content
ODD_KEYS = {
    ("c1", "image"): "1cce411a28b6d9869612e0a2ddf322914c9baaf310e7d8cc0eae6dd149a76105",
    ("c1", "unit-lib"): "587f1ef3d19be4f6cc77660029b82f5f5326c43ac866ce3a923599119953a646",
    ("c1", "unit-zzz-unknown"): "087f902fe7aa51f4de66f507cb3db40e33b409718dba5c6b6957e57fb7862aac",
    ("c1", "unit-check-neg"): "0c2e245bdd809507e9a6cc22203c2f2ffce43dd2b637f11d630ffd17e9afe341",
    ("head", "image"): "1e322bdffafc944e22ff4a445d0d793610081ed73b076ae7e82b906c8501fd6c",
    ("head", "unit-lib"): "587f1ef3d19be4f6cc77660029b82f5f5326c43ac866ce3a923599119953a646",
    ("head", "unit-zzz-unknown"): "d8aefe02eacb5042a675ed9cbad01d85b7200abdb9dae07fa8ed49d3a4cf2c3d",
    ("head", "unit-check-neg"): "6491526a17044566125a9c5fb5a91074bacb46ef0926f94189b1d8b1af527c0c",
}


class OddPaths(Scripts):
    """A temp repo holding paths with a space, a non-ASCII letter, a leading dash and the bytes git quotes."""

    def setUp(self):
        super().setUp()
        self.repo = self.tmp / "repo"
        self.env["SI_REPO"] = str(self.repo)
        genv = dict(self.env, HOME=str(self.tmp), GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="t",
                    GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        self.env.update(genv)
        names = ["a b", "ü", "-x", "rootfs/etc/n e w", "rootfs/etc/inittab", "rootfs/usr/lib/toweros/lib.sh",
                 "tests/lib.test.sh", "tests/fixtures/lib/ü x", "docs/d", 'rootfs/etc/q"uote', "rootfs/back\\slash",
                 "tests/fixtures/lib/t\tab", "rootfs/n\nl", "docs/del\x7f"]
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True, env=genv)
        for n in names + [os.fsdecode(b"rootfs/\xff\xfe")]:
            p = self.repo / n
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(os.fsencode(n) + b"\n")
        (self.repo / "-x").chmod(0o755)
        git(self.repo, "add", "-A", env=genv)
        git(self.repo, "commit", "-q", "-m", "one", env=genv)
        self.c1 = git(self.repo, "rev-parse", "HEAD").strip().decode()
        (self.repo / "rootfs/etc/n e w").write_text("2\n")
        (self.repo / "ü").unlink()
        (self.repo / "-y z").write_text("new\n")
        git(self.repo, "add", "-A", env=genv)
        git(self.repo, "commit", "-q", "-m", "two", env=genv)

    def test_git_quote_is_gits(self):
        raw = [p for p in git(self.repo, "ls-tree", "-r", "-z", "--full-tree", "--name-only", "HEAD").split(b"\0") if p]
        self.assertEqual([si.git_quote(p) for p in raw], tree_order(self.repo))
        self.assertIn(b'"rootfs/etc/q\\"uote"', tree_order(self.repo))

    def test_odd_paths_list_and_hash(self):
        for tag, rev in (("c1", self.c1), ("head", "HEAD")):
            for stage, want in [(s, ODD_IMAGE[tag]) for s in STAGES] + [
                    ("unit-lib", ODD_LIB), ("unit-zzz-unknown", ODD_UNKNOWN[tag]), ("unit-check-neg", ODD_CHECK_NEG)]:
                self.assertEqual(lines(self.out("list", stage, rev)), want, (stage, tag))
                self.assertEqual(self.out("hash", stage, rev).decode().strip(), ODD_KEYS[tag, stage], (stage, tag))
        changed = [b'-y z', b'rootfs/etc/n e w', b'\xc3\xbc']
        for stage, want in [(s, changed) for s in STAGES] + [("unit-lib", []),
                                                             ("unit-check-neg", [b'rootfs/etc/n e w']),
                                                             ("unit-zzz-unknown", changed)]:
            self.assertEqual(lines(self.out("diff", stage, self.c1, "HEAD")), want, stage)
        self.assertIn(b"a b\n", self.out("list", "image"))


class ExitCodes(Scripts):
    @unittest.skipUnless(has_git(REPO), "needs git")
    def test_exit_codes(self):
        sums = self.tmp / "sums"
        sums.write_text("s\n")
        cases = {
            0: [["in", "image", "rootfs/x"], ["hash", "image"], ["list", "unit-lib"], ["--help"],
                ["hash", "--extra", str(sums), "unit-check-neg", "HEAD"]],
            1: [["in", "image", "docs/x"], ["in", "unit-lib", "rootfs/etc/inittab"]],
            2: [[], ["nosuch"], ["in", "smoke", "rootfs/x"], ["in", "image"], ["members"], ["hash", "rig"],
                ["hash", "nosuch"], ["hash"], ["hash", "image", "deadbeef"], ["hash", "--extra", str(self.tmp / "no"),
                "image"], ["hash", "--salt"], ["hash", "--bogus", "image"], ["list"], ["list", "x"],
                ["list", "image", "nosuchrev"], ["diff", "image", "HEAD"], ["diff", "docs", "HEAD", "HEAD"],
                ["in", "rig", "rootfs/x"], ["list", "rig"], ["diff", "rig", "HEAD", "HEAD"],
                ["ledger"], ["gate"], ["changed", "HEAD", "HEAD"],
                # no result store (R198): a runner keeps its own
                ["lookup", "unit-lib", K1], ["record", "unit-lib", K1, "PASS", "abcdef0", "x"]],
        }
        for rc, argvs in cases.items():
            for argv in argvs:
                r = self.run_si(*argv)
                self.assertEqual(r.returncode, rc, argv)
                if rc == 2:
                    self.assertRegex(r.stderr.decode(), r"^stage-inputs: ", argv)
                    self.assertEqual(r.stdout, b"", argv)


if __name__ == "__main__":
    unittest.main()
