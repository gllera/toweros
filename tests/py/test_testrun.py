"""tools/towerdev/testrun.py (tw test) and suites.py, against fakes. Each case copies the package (without a local.py:
the public tool) and tools/tw into a fake repo whose tests/run.sh and towerdev/stage_inputs.py (tw stage-inputs) are
fakes, puts a fake docker
first on PATH, and runs `sh <fake repo>/tools/tw test …` as a process from outside the repo, with HOME, TMPDIR and
XDG_CACHE_HOME under the case's own temp dir. The fakes log to $FAKE/calls. A fork's hooks (ENVS, ENV_BASES,
CHECK_NEG_ROOTS, USAGE) are held here against a made-up local.py (Hooks); a fork's own environments and dirs are
held by the fork's tests, which add its local.py and fixtures to this fixture."""

import hashlib
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from towerdev import extension, suites

REPO = Path(__file__).resolve().parents[2]

# docker, faked: logs its argv; `image inspect [-f FMT] TAG` answers from $FAKE/images (its id: $FAKE/id.TAG); `run` writes its pid to $FAKE/dpid.<image>
# and runs the fake tests/run.sh with the args after /w/tests/run.sh, FAKE_IMG naming the image ($FAKE/await-host: once
# the host's tests/run.sh has written $FAKE/host-started, 10 s at most), and logs `hidden <image>` when a mount over
# /w/out is an empty dir; `build` logs its directory; build, pull, rm and the rest answer 0
FAKE_DOCKER = r"""#!/bin/sh
echo "docker $*" >> "$FAKE/calls"
case $1 in
image)
	for a; do t=$a; done
	grep -qxF "$t" "$FAKE/images" 2> /dev/null || exit 1
	[ "$3" = -f ] && { cat "$FAKE/id.$t" 2> /dev/null || echo "sha256:id-of-$t"; }
	exit 0 ;;
build) echo "build-cwd $PWD" >> "$FAKE/calls"; echo "$3" >> "$FAKE/images" ;;
pull) echo "$2" >> "$FAKE/images" ;;
run)
	img= prev=
	for a; do
		[ "$a" = /w/tests/run.sh ] && break
		[ "$a" = sh ] && img=$prev
		prev=$a
	done
	for a; do
		case $a in *:/w/out:ro) d=${a%:/w/out:ro}; [ -d "$d" ] && [ -z "$(ls -A "$d")" ] && echo "hidden $img" >> "$FAKE/calls" ;; esac
	done
	while [ "$1" != /w/tests/run.sh ]; do shift; done
	shift
	echo $$ > "$FAKE/dpid.$img"
	if [ -f "$FAKE/await-host" ]; then
		i=0
		while [ ! -f "$FAKE/host-started" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
	fi
	FAKE_IMG=$img sh "$FAKE/run.sh" "$@"
	;;
esac
"""

# tests/run.sh, faked: logs where it runs (FAKE_IMG, else host) and its args, then answers as the real one ends, from
# $FAKE/fail and $FAKE/skip (a suite a line), logging `end <where>` last. On the host it first writes its PYTHON*
# variables, its SigIgn mask and how many docker run
# processes its parent had, then $FAKE/host-started, then waits (10 s at most) for the $FAKE file that
# $FAKE/host-waits-for names; $FAKE/during, a script, is run while the suites do; $FAKE/hang: it writes its pid and its
# child's, the child sleeping
FAKE_RUN = r"""#!/bin/sh
where=${FAKE_IMG:-host}
echo "run.sh $where $*" >> "$FAKE/calls"
if [ "$where" = host ]; then
	env | grep '^PYTHON' > "$FAKE/host-env"
	env | grep '^GIT_\(DIR\|INDEX_FILE\|WORK_TREE\)=' > "$FAKE/host-git-env"
	sed -n 's/^SigIgn:[[:space:]]*//p' /proc/self/status > "$FAKE/host-sigign"
	n=0
	for s in /proc/[0-9]*/status; do
		[ "$(sed -n 's/^PPid:[[:space:]]*//p' "$s" 2> /dev/null)" = "$PPID" ] || continue
		tr '\0' ' ' < "${s%/status}/cmdline" 2> /dev/null | grep -q 'docker run' && n=$((n + 1))
	done
	echo "$n" > "$FAKE/host-saw"
	: > "$FAKE/host-started"
	if [ -f "$FAKE/host-waits-for" ]; then
		w=$FAKE/$(cat "$FAKE/host-waits-for") i=0
		while [ ! -f "$w" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
	fi
fi
[ -f "$FAKE/during" ] && sh "$FAKE/during"
if [ -f "$FAKE/hang" ]; then
	echo $$ > "$FAKE/pid.$where"
	sh -c 'echo $$ > "$1"; exec sleep 30' x "$FAKE/gc.$where"
fi
r=0
[ "$1" = -r ] && { r=1; shift; }
[ "$1" = -j ] && shift 2
f= s=
for a; do
	echo "== $a"
	grep -qxF "$a" "$FAKE/skip" 2> /dev/null && { echo "$a: SKIP: faked"; s="$s $a"; }
	grep -qxF "$a" "$FAKE/fail" 2> /dev/null && { echo "FAIL [x] $a, faked"; f="$f $a"; }
done
echo "end $where" >> "$FAKE/calls"
[ -n "$s" ] && echo "skipped (a SKIP: line):$s"
[ "$r" = 1 ] && f="$f$s"
[ -n "$f" ] && { echo "FAILED:$f"; exit 1; }
echo "all passed: $*"
"""

# towerdev/stage_inputs.py (tw stage-inputs), faked: `hash [--salt S] [--extra F] unit-SUITE REV` prints
# $FAKE/key.SUITE (rc 2 without one); `hash image REV` prints $FAKE/image.REV, else $FAKE/image.default (the working
# tree's snapshot: its rev is not known beforehand)
FAKE_SI = r"""import os
import sys
from pathlib import Path


def main(argv):
    fake = Path(os.environ["FAKE"])
    with open(fake / "calls", "a") as f:
        f.write(" ".join(["stage-inputs", *argv]) + "\n")
    a = argv[1:] if argv[:1] == ["hash"] else list(argv)
    while a[:1] in (["--salt"], ["--extra"]):
        a = a[2:]
    if not a:
        return 2
    if a[0] == "image":
        names = ([f"image.{a[1]}"] if len(a) > 1 else []) + ["image.default"]
    else:
        names = [f"key.{a[0].removeprefix('unit-')}"]
    for name in names:
        if (fake / name).is_file():
            sys.stdout.write((fake / name).read_text())
            return 0
    return 2
"""

# a made-up fork's local.py (Hooks): two environments of its own, the second's image built FROM the first's, one more
# dir for check-neg's build, and its help line
FAKE_LOCAL = '''ENVS = ("mine", "late")
UNIT_ENV_FILES = ("mine-envs",)
ENV_BASES = {"late": ("mine",)}
CHECK_NEG_ROOTS = ("~/elsewhere",)
USAGE = "  mine-cmd                                      a made-up fork's command\\n"


def env_image(repo, env):
    if env not in ENVS:
        raise ValueError(f"no image for environment {env!r}")
    return f"{env}-img:1", ["-f", f"{env}.Dockerfile", "."]
'''

UNIT_ENVS = """# the fixture's environments
host ci towerdev

bt mkstick check-neg
"""
SUITES = ("lib", "zzz", "mkstick", "check-neg", "ci")
K1, K2, K3 = "1" * 64, "2" * 64, "3" * 64
R1, R2 = "a" * 40, "b" * 40  # builds' TOWEROS_GIT_REV: R1's image key is the tree's (K1), R2's is not
HALF = max(1, (os.cpu_count() or 1) // 2)


def put(path: Path, text: str, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


def gone(pid: int) -> bool:
    """The process is absent or a zombie within ~3 s."""
    for _ in range(30):
        try:
            if Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] == "Z":
                return True
        except (OSError, IndexError):
            return True
        time.sleep(0.1)
    return False


class TwCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="tw-testrun."))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.fake = self.tmp / "fake"
        self.repo = self.tmp / "repo"
        self.home = self.tmp / "home"
        self.home.mkdir()
        bindir = self.tmp / "bin"
        put(bindir / "docker", FAKE_DOCKER, 0o755)
        put(self.fake / "run.sh", FAKE_RUN, 0o755)
        shutil.copytree(REPO / "tools/towerdev", self.repo / "tools/towerdev",
                        ignore=shutil.ignore_patterns("__pycache__", "local.py"))
        shutil.copy2(REPO / "tools/tw", self.repo / "tools/tw")
        put(self.repo / "rootfs/usr/lib/toweros/lib.sh", (REPO / "rootfs/usr/lib/toweros/lib.sh").read_text())
        put(self.repo / "build/Dockerfile", "# the builder\nFROM alpine:3.24.2@sha256:abcd\nFROM ignored\n")
        put(self.repo / "tests/unit-envs", UNIT_ENVS)
        for rel in suites.UNIT_ENV_FILES[1:]:  # a fork's environment files (its local.py names them), empty here
            put(self.repo / rel, "# a fork's environment file, empty here\n")
        put(self.repo / "tools/towerdev/stage_inputs.py", FAKE_SI)
        put(self.repo / "tests/run.sh", FAKE_RUN, 0o755)
        for s in SUITES:
            put(self.repo / f"tests/{s}.test.sh", "#!/bin/sh\n")
        self.tags = {e: suites.env_image(self.repo, e)[0] for e in ("rt", "bt")}
        put(self.fake / "images", "\n".join(self.tags.values()) + "\n")
        self.cache = self.tmp / "cache"
        self.env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", FAKE=str(self.fake), HOME=str(self.home),
                        TMPDIR=str(self.tmp), XDG_CACHE_HOME=str(self.cache), TW_PYTHON=sys.executable,
                        GIT_CONFIG_NOSYSTEM="1",
                        GIT_CEILING_DIRECTORIES=str(self.tmp))  # git finds no repo above the case's
        for k in ("PYTHONPATH", "PYTHONDONTWRITEBYTECODE"):  # tools/tw sets its own; the bytecode cache is tested
            self.env.pop(k, None)

    def argv(self, *args: str) -> list[str]:
        return ["sh", str(self.repo / "tools/tw"), "test", *args]

    def tw(self, *args: str, **kw) -> subprocess.CompletedProcess:
        r = subprocess.run(self.argv(*args), cwd=self.tmp, env=self.env, capture_output=True, text=True, timeout=60,
                           **kw)
        r.timed = r.stdout  # with each environment's ` (N s)`; the cases compare the lines without it
        r.stdout = re.sub(r"^(== .*) \(\d+ s\)$", r"\1", r.stdout, flags=re.M)
        return r

    def calls(self) -> list[str]:
        p = self.fake / "calls"
        return p.read_text().splitlines() if p.exists() else []

    def runs(self) -> list[str]:
        return [c for c in self.calls() if c.startswith("docker run ")]

    def run_of(self, env: str) -> str:
        found = [c for c in self.runs() if f" {self.tags[env]} sh /w/tests/run.sh " in c]
        self.assertEqual(len(found), 1, f"one docker run in {env}: {self.runs()}")
        return found[0]

    def git_init(self) -> None:
        self.env.update(GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        for cmd in (["init", "-q"], ["add", "-A"], ["commit", "-qm", "x"]):
            subprocess.run(["git", "-C", str(self.repo), *cmd], env=self.env, check=True, capture_output=True)

    def git(self, *args: str) -> str:
        return subprocess.run(["git", "-C", str(self.repo), *args], env=self.env, check=True, capture_output=True,
                              text=True).stdout

    def stored(self, suite: str) -> str | None:
        p = self.cache / "toweros-test" / suite
        return p.read_text().strip() if p.exists() else None

    def build(self, root: Path, bid: str, rev: str, inputs: bool = False) -> None:
        put(root / "out" / bid / "toweros" / bid / "manifest", f"TOWEROS_ID={bid}\nTOWEROS_GIT_REV={rev}\n")
        put(root / "out" / bid / "toweros" / bid / "SHA256SUMS", "sums\n")
        if inputs:
            (root / "cache/inputs" / bid).mkdir(parents=True)

    def image_keys(self) -> None:
        put(self.fake / "image.default", K1 + "\n")  # the working tree
        put(self.fake / f"image.{R1}", K1 + "\n")
        put(self.fake / f"image.{R2}", K2 + "\n")


class Envs(TwCase):
    def test_envs_from_unit_envs(self):
        want = {s: "host" for s in "stage-inputs build-host towerdev".split()}
        want.update({s: "bt" for s in "mkstick check-neg layer layer-checks compare-roots".split()})
        real = suites.load_envs(REPO)  # a fork adds its own suites (test_testrun_fork)
        self.assertEqual({s: e for s, e in real.items() if s in want}, want)
        # the fixture's comment and blank lines are skipped
        self.assertEqual(suites.load_envs(self.repo), {"ci": "host", "towerdev": "host", "mkstick": "bt",
                                                        "check-neg": "bt"})
        put(self.repo / "tests/unit-envs", "host ci\nbt lib")  # a last line with no newline
        self.assertEqual(suites.load_envs(self.repo), {"ci": "host", "lib": "bt"})
        put(self.repo / "tests/unit-envs", "host ci\nqq lib\n")
        with self.assertRaisesRegex(ValueError, "unknown environment 'qq'"):
            suites.load_envs(self.repo)
        put(self.repo / "tests/unit-envs", "host ci\nbt ci\n")
        with self.assertRaisesRegex(ValueError, "ci is already in host"):
            suites.load_envs(self.repo)

    def test_env_image_tags_as_ci(self):
        def sha12(p: str) -> str:
            return hashlib.sha256((self.repo / p).read_bytes()).hexdigest()[:12]
        self.assertEqual(suites.env_image(self.repo, "rt"), ("alpine:3.24.2@sha256:abcd", []))
        self.assertEqual(suites.env_image(self.repo, "bt"), (f"toweros-builder:{sha12('build/Dockerfile')}", ["build/"]))
        # the real tree: rt is build/Dockerfile's first FROM, as `sed -n 's/^FROM //p' | head -n 1` reads it
        froms = [ln[5:] for ln in (REPO / "build/Dockerfile").read_text().splitlines() if ln.startswith("FROM ")]
        self.assertEqual(suites.env_image(REPO, "rt"), (froms[0], []))
        with self.assertRaises(ValueError):
            suites.env_image(self.repo, "host")

    def test_container_envs_are_the_public_two_without_a_fork(self):
        self.assertEqual(suites.CONTAINER_ENVS[:2], ("rt", "bt"))
        self.assertEqual(suites.CONTAINER_ENVS[2:], tuple(extension.attr("ENVS", ())))

    def test_unlisted_suite_is_rt(self):
        envs = suites.load_envs(self.repo)
        self.assertEqual(suites.env_of(envs, "zzz"), "rt")
        self.assertEqual(suites.env_of(envs, "mkstick"), "bt")
        r = self.tw("-j", "2", "zzz")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.run_of("rt").endswith(f" {self.tags['rt']} sh /w/tests/run.sh -j 2 zzz"))
        self.assertEqual(len(self.runs()), 1)
        self.assertFalse([c for c in self.calls() if c.startswith("run.sh host")])


class Launcher(TwCase):
    """tools/tw: one interpreter per call, which checks its own version first and imports only the command it runs."""

    def test_main_parses_before_3_12(self):
        # the version check must be reached on an old python: towerdev/__init__.py and __main__.py parse as 3.4
        import ast
        for f in ("__init__.py", "__main__.py"):
            ast.parse((REPO / "tools/towerdev" / f).read_text(), feature_version=(3, 4))

    def test_only_the_command_run_is_imported(self):
        code = ("import runpy, sys; sys.argv = ['tw', '--help']\n"
                "try:\n    runpy.run_module('towerdev', run_name='__main__')\nexcept SystemExit:\n    pass\n"
                "print(' '.join(sorted(m for m in sys.modules if m.startswith('towerdev'))), file=sys.stderr)")
        r = subprocess.run([sys.executable, "-c", code], env=dict(self.env, PYTHONPATH=str(self.repo / "tools")),
                           capture_output=True, text=True)
        loaded = set(r.stderr.strip().splitlines()[-1].split())
        self.assertLessEqual(loaded, {"towerdev", "towerdev.__main__", "towerdev.extension", "towerdev.local"},
                             "tw --help imports no command module")
        self.assertIn("towerdev", loaded)

    def test_one_interpreter_and_the_bytecode_outside_the_tree(self):
        # a python that logs each start: tools/tw starts it once
        put(self.tmp / "py", f'#!/bin/sh\necho start >> "{self.fake}/py.starts"\nexec {sys.executable} "$@"\n', 0o755)
        self.env["TW_PYTHON"] = str(self.tmp / "py")
        r = self.tw("-j", "2", "lib")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.fake / "py.starts").read_text(), "start\n")
        self.assertEqual(list(self.repo.rglob("__pycache__")), [])
        self.assertTrue(list((self.cache / "toweros-pyc").rglob("testrun*.pyc")))

    def test_help_lists_the_public_commands_alone(self):
        r = subprocess.run(["sh", str(self.repo / "tools/tw"), "--help"], cwd=self.tmp, env=self.env,
                           capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([line.split()[0] for line in r.stdout.splitlines()[1:]],
                         ["test", "stage-inputs", "compare-roots", "build", "fetch", "deploy", "boot-test"])
        r = subprocess.run(["sh", str(self.repo / "tools/tw"), "ci", "run"], cwd=self.tmp, env=self.env,
                           capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 2)
        self.assertTrue(r.stderr.startswith("tw: unknown command: ci\nusage: tw COMMAND"), r.stderr)

    def test_old_python_refused_in_one_line(self):
        put(self.tmp / "py311", "#!/bin/sh\n[ \"$1\" = -m ] || exit 9\nm=$2\nshift 2\n"
            f"exec {sys.executable} -c 'import runpy, sys; sys.version_info = (3, 11, 9, \"final\", 0); "
            "m = sys.argv.pop(1); runpy.run_module(m, run_name=\"__main__\", alter_sys=True)' \"$m\" \"$@\"\n", 0o755)
        for py, found in ((self.tmp / "py311", "3.11.9"), (self.tmp / "nosuch", "none")):
            self.env["TW_PYTHON"] = str(py)
            r = self.tw("-j", "2", "lib")
            self.assertEqual((r.returncode, r.stdout, r.stderr),
                             (2, "", f"tw: python3 >= 3.12 is required (found {found})\n"))
        self.assertEqual(self.calls(), [])


class Runs(TwCase):
    def test_one_docker_run_per_env(self):
        r = self.tw("-j", "2", "lib", "zzz", "mkstick", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(len(self.runs()), 2, self.runs())
        for env, ss in (("rt", "lib zzz"), ("bt", "mkstick")):
            line = self.run_of(env)
            self.assertTrue(line.startswith("docker run --rm --network none --name tw-test-"), line)
            self.assertTrue(line.endswith(f" -v {self.repo}:/w:ro {self.tags[env]} sh /w/tests/run.sh -j 2 {ss}"), line)
        self.assertIn("--cpu-shares 512", self.run_of("bt"))
        self.assertIn("run.sh host -j 2 ci", self.calls())
        self.assertEqual(r.stdout.splitlines(), [
            "== rt: all passed: lib zzz",
            "== bt: all passed: mkstick",
            "== host: all passed: ci",
            "all passed",
        ])

    def test_j_defaults(self):
        # without -j: the host suites one at a time, each image at half the CPUs (R159's Cost)
        r = self.tw("lib", "mkstick", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.run_of("rt").endswith(f" sh /w/tests/run.sh -j {HALF} lib"))
        self.assertTrue(self.run_of("bt").endswith(f" sh /w/tests/run.sh -j {HALF} mkstick"))
        self.assertIn("run.sh host -j 1 ci", self.calls())

    def test_every_suite_when_none_is_named(self):
        r = self.tw("-j", "3")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.run_of("rt").endswith(" -j 3 lib zzz"))
        self.assertTrue(self.run_of("bt").endswith(" -j 3 check-neg mkstick"))
        self.assertIn("run.sh host -j 3 ci", self.calls())

    def test_host_suites_run_in_foreground_after_containers_start(self):
        put(self.fake / "await-host", "")  # each docker client waits until the host's tests/run.sh has started
        # tw itself starts with SIGINT ignored (as an `&` job of sh would): its children must not inherit that
        r = self.tw("-j", "2", "lib", "mkstick", "ci",
                    preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_IGN))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        # phase 1's two docker clients (rt, bt) were running, children of tw, when the host's tests/run.sh started
        self.assertEqual((self.fake / "host-saw").read_text().strip(), "2")
        mask = int((self.fake / "host-sigign").read_text().strip(), 16)
        self.assertEqual(mask & (1 << (signal.SIGINT - 1)), 0, f"SigIgn {mask:x}")

    def test_missing_image_is_built(self):
        put(self.fake / "images", "")
        r = self.tw("-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.calls()
        for c in (f"docker pull {self.tags['rt']}", f"docker build -t {self.tags['bt']} build/"):
            self.assertIn(c, calls)
            self.assertLess(calls.index(c), calls.index(self.runs()[0]), f"{c} before any docker run")
        self.assertIn(f"build-cwd {self.repo}", calls)
        put(self.fake / "images", "\n".join(self.tags.values()) + "\n")
        (self.fake / "calls").unlink()
        r = self.tw("-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual([c for c in self.calls() if c.startswith(("docker build", "docker pull"))], [],
                         "rt and bt are there: no pull, no build")
        # a changed Dockerfile is a new tag, so a missing image: built, and run
        put(self.repo / "build/Dockerfile", "FROM alpine:3.24.2@sha256:abcd\nRUN true\n")
        bt = suites.env_image(self.repo, "bt")[0]
        self.assertNotEqual(bt, self.tags["bt"])
        (self.fake / "calls").unlink()
        r = self.tw("-j", "2", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(f"docker build -t {bt} build/", self.calls())
        self.assertIn(f" {bt} sh /w/tests/run.sh ", self.runs()[0])

    def test_host_suites_get_no_python_variables(self):
        """tools/tw exports PYTHONPATH, PYTHONSAFEPATH and PYTHONPYCACHEPREFIX for itself; the host suites run without
        any PYTHON* variable, as CI's host stage runs them."""
        self.env.update(PYTHONWARNINGS="ignore", PYTHONDONTWRITEBYTECODE="1")
        r = self.tw("-j", "2", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.fake / "host-env").read_text(), "")

    def test_strict_passes_r(self):
        r = self.tw("--strict", "-j", "2", "lib", "mkstick", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.run_of("rt").endswith(" sh /w/tests/run.sh -r -j 2 lib"))
        self.assertTrue(self.run_of("bt").endswith(" sh /w/tests/run.sh -r -j 2 mkstick"))
        self.assertIn("run.sh host -r -j 2 ci", self.calls())
        (self.fake / "calls").unlink()
        put(self.fake / "skip", "lib\n")
        r = self.tw("--strict", "-j", "2", "lib")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(r.stdout.splitlines()[:2], ["== rt: FAILED: lib (skipped: lib)", "FAILED: rt/lib"])
        r = self.tw("-j", "2", "lib")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn(" -r ", self.runs()[-1])

    def test_allow_skip_allows_the_named_skip_and_still_lists_it(self):
        put(self.fake / "skip", "lib\nmkstick\n")
        r = self.tw("--strict", "--allow-skip", "mkstick", "-j", "2", "lib", "mkstick", "ci")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(r.stdout.splitlines()[:3], ["== rt: all passed: lib (skipped: lib)",
                                                      "== bt: all passed: mkstick (skipped: mkstick)",
                                                      "== host: all passed: ci"])
        self.assertIn("FAILED: rt/lib", r.stdout, "lib's skip is not allowed")
        self.assertNotIn("bt/mkstick", r.stdout.split("FAILED:")[1])
        for allow in ("lib,mkstick", "rt/lib,bt/mkstick"):
            r = self.tw("--strict", "--allow-skip", allow, "-j", "2", "lib", "mkstick")
            self.assertEqual(r.returncode, 0, allow + r.stdout + r.stderr)
            self.assertEqual(r.stdout.splitlines()[-1], "all passed (skipped: rt/lib, bt/mkstick)")
            self.assertNotIn(" -r ", self.runs()[-1], "tw judges the skips: -r would fail the allowed ones")
        r = self.tw("--strict", "--allow-skip", "lib", "--allow-skip", "mkstick", "-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_allow_skip_usage(self):
        for args, msg in ((["--allow-skip", "lib", "lib"], "--strict"), (["--strict", "--allow-skip", "nosuch"], "nosuch"),
                          (["--strict", "--allow-skip", "bt/lib", "lib"], "bt/lib")):
            r = self.tw(*args)
            self.assertEqual(r.returncode, 2, args)
            self.assertIn(msg, r.stderr)
        self.assertEqual(self.calls(), [])

    def test_each_environment_line_ends_with_its_seconds(self):
        r = self.tw("-j", "2", "lib", "mkstick", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertRegex(r.timed, r"(?m)^== rt: all passed: lib \(\d+ s\)$")
        self.assertRegex(r.timed, r"(?m)^== bt: all passed: mkstick \(\d+ s\)$")
        self.assertRegex(r.timed, r"(?m)^== host: all passed: ci \(\d+ s\)$")
        put(self.fake / "skip", "lib\n")
        r = self.tw("-j", "2", "lib")
        self.assertRegex(r.timed, r"(?m)^== rt: all passed: lib \(skipped: lib\) \(\d+ s\)$")

    def test_host_suites_and_tws_git_get_no_repository_variables(self):
        """A hook's GIT_DIR, GIT_INDEX_FILE and GIT_WORK_TREE never reach the host suites, nor tw's own git."""
        self.git_init()
        bogus = str(self.tmp / "no-such")
        self.env.update(GIT_DIR=bogus, GIT_INDEX_FILE=bogus + "/index", GIT_WORK_TREE=bogus)
        put(self.fake / "key.ci", K1 + "\n")
        r = self.tw("--changed", "-j", "2", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.fake / "host-git-env").read_text(), "")
        self.assertNotIn("cannot snapshot", r.stderr)
        self.assertEqual(self.stored("ci"), K1, "the working tree was keyed through the repo, not the hook's")

    def test_skips_are_shown(self):
        put(self.fake / "skip", "lib\nmkstick\n")
        r = self.tw("-j", "2", "lib", "zzz", "mkstick", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.splitlines(), [
            "== rt: all passed: lib zzz (skipped: lib)",
            "== bt: all passed: mkstick (skipped: mkstick)",
            "== host: all passed: ci",
            "all passed (skipped: rt/lib, bt/mkstick)",
        ])

    def test_failure_names_env_and_suite_and_shows_its_output(self):
        put(self.fake / "fail", "zzz\nci\n")
        r = self.tw("-j", "2", "lib", "zzz", "ci")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        out = r.stdout.splitlines()
        self.assertEqual(out[:3], ["== rt: FAILED: zzz", "== host: FAILED: ci", "FAILED: rt/zzz host/ci"])
        self.assertIn("FAIL [x] zzz, faked", out)
        self.assertIn("FAIL [x] ci, faked", out)
        self.assertNotIn("== lib", out)
        logs = [line for line in out if line.startswith("logs: ")]
        self.assertEqual(len(logs), 1)
        self.assertTrue(Path(logs[0][6:], "rt.log").is_file())
        self.assertTrue(logs[0][6:].startswith(str(self.tmp)))  # under TMPDIR: the case's own dir

    def test_usage(self):
        for args, msg in ((["nosuch"], "tw: no such suite: nosuch"), (["-j", "0"], "-j"), (["--bogus"], "--bogus")):
            r = self.tw(*args)
            self.assertEqual(r.returncode, 2, args)
            self.assertIn(msg, r.stderr)
        self.assertEqual(self.calls(), [])
        r = subprocess.run(["sh", str(self.repo / "tools/tw")], cwd=self.tmp, env=self.env, capture_output=True,
                           text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("tw test", r.stderr)

    def test_cwd_cannot_shadow_a_module(self):
        put(self.tmp / "argparse.py", "raise SystemExit('the cwd shadowed argparse')\n")
        put(self.tmp / "towerdev/__init__.py", "raise SystemExit('the cwd shadowed towerdev')\n")
        r = self.tw("-j", "2", "lib")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class CheckOut(TwCase):
    """check-neg's build: the newest of this checkout's out/ whose image key is the tree's (a fork's CHECK_NEG_ROOTS
    add dirs: Hooks)."""

    def bt_line(self, *suites_: str) -> tuple[str, str]:
        (self.fake / "calls").unlink(missing_ok=True)
        r = self.tw("-j", "2", *suites_)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return self.run_of("bt"), r.stderr

    def hides_out(self, bt: str) -> None:
        """bt's argv hides the repo's out/ behind an empty dir (the fake docker found it empty)."""
        self.assertRegex(bt, rf" -v {re.escape(str(self.repo))}:/w:ro -v {re.escape(str(self.tmp))}/tw-test\.[^/ ]+/"
                             rf"empty:/w/out:ro {re.escape(self.tags['bt'])} sh ")
        self.assertIn(f"hidden {self.tags['bt']}", self.calls())

    def test_stale_out_in_repo_is_hidden_from_bt(self):
        # check-neg without TOWEROS_CHECK_OUT takes the newest /w/out/toweros-*: a stale build there must not show
        self.image_keys()
        self.build(self.repo, "toweros-20261004.5", R2)
        self.git_init()
        bt, err = self.bt_line("lib", "check-neg")
        self.assertNotIn("TOWEROS_CHECK_OUT", bt)
        self.hides_out(bt)
        self.assertNotIn("/w/out", self.run_of("rt"))  # only bt (check-neg) reads it
        self.assertIn("check-neg: no build of this tree's image inputs (newest out/toweros-20261004.5", err)
        # no out/ in the repo: nothing to hide, and no mount (docker cannot make a mountpoint in a read-only /w)
        shutil.rmtree(self.repo / "out")
        bt, _ = self.bt_line("check-neg")
        self.assertNotIn("/w/out", bt)

    def test_matching_build_is_used(self):
        self.image_keys()
        self.build(self.repo, "toweros-20261004.9", R1)
        self.build(self.repo, "toweros-20261004.13", R2)  # newer, stale
        (self.repo / "out/toweros-20261004.20/toweros").mkdir(parents=True)  # no manifest: not a build
        self.build(self.repo, "toweros-junk", R1)  # not an id
        self.git_init()
        bt, err = self.bt_line("lib", "check-neg")
        self.assertIn(f" -e TOWEROS_CHECK_OUT=/o/toweros-20261004.9 -v {self.repo}/out/toweros-20261004.9:"
                      f"/o/toweros-20261004.9:ro -v {self.repo}:/w:ro ", bt)  # that build alone at /o
        self.hides_out(bt)  # and the rest of out/ hidden
        self.assertNotIn("check-neg:", err)
        self.assertNotIn("TOWEROS_CHECK_OUT", self.run_of("rt"))
        tree = [c for c in self.calls() if c.startswith("stage-inputs hash image ")]
        self.assertRegex(tree[0], r"^stage-inputs hash image [0-9a-f]{40}$")
        self.assertIn(f"stage-inputs hash image {R2}", self.calls())  # the newest first: stale, then .9

    def test_stale_build_is_skipped_with_a_line(self):
        self.image_keys()
        self.build(self.repo, "toweros-20261004.3", R2)
        self.build(self.repo, "toweros-20261004.13", R2)
        self.git_init()
        bt, err = self.bt_line("check-neg")
        self.assertNotIn("TOWEROS_CHECK_OUT", bt)
        self.assertNotIn(":/o/", bt)
        self.hides_out(bt)
        self.assertIn("check-neg: no build of this tree's image inputs (newest out/toweros-20261004.13 built from "
                      "bbbbbbb): skips\n", err)

    def test_no_build_or_no_key(self):
        bt, err = self.bt_line("check-neg")
        self.assertNotIn("TOWEROS_CHECK_OUT", bt)
        self.assertNotIn("/w/out", bt)
        self.assertIn("check-neg: no build in out/: skips\n", err)
        self.image_keys()
        self.build(self.repo, "toweros-20261004.9", R1)  # matching, but no git to key the tree with
        bt, err = self.bt_line("check-neg")
        self.assertNotIn("TOWEROS_CHECK_OUT", bt)
        self.assertIn("check-neg: cannot key the working tree's image inputs (git, tw stage-inputs): skips\n", err)
        self.hides_out(bt)

    def test_only_check_neg_looks_for_a_build(self):
        self.build(self.repo, "toweros-20261004.9", R1)
        bt, err = self.bt_line("mkstick")
        self.assertNotIn("TOWEROS_CHECK_OUT", bt)
        self.assertNotIn("check-neg:", err)
        self.hides_out(bt)  # bt hides out/ whatever it runs
        self.assertFalse([c for c in self.calls() if c.startswith("stage-inputs ")])


class Hooks(TwCase):
    """A fork's hooks (extension.py), from a made-up local.py in the fake repo: its environments run in the second
    phase, once rt and bt are done, in its ENVS order; an image is made after those of its ENV_BASES; CHECK_NEG_ROOTS
    adds a dir check-neg's build may come from; USAGE ends tw --help."""

    def setUp(self):
        super().setUp()
        put(self.repo / "tools/towerdev/local.py", FAKE_LOCAL)
        put(self.repo / "mine-envs", "mine m1\nlate l1\n")
        for s in ("m1", "l1"):
            put(self.repo / f"tests/{s}.test.sh", "#!/bin/sh\n")
        self.tags.update(mine="mine-img:1", late="late-img:1")
        with open(self.fake / "images", "a") as f:
            f.write("mine-img:1\nlate-img:1\n")

    def builds(self) -> list[str]:
        return [c for c in self.calls() if c.startswith(("docker build", "docker pull"))]

    def test_a_forks_environment_runs_after_rt_and_bt(self):
        r = self.tw("-j", "2", "lib", "mkstick", "m1", "ci")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.splitlines(), ["== rt: all passed: lib", "== bt: all passed: mkstick",
                                                 "== mine: all passed: m1", "== host: all passed: ci", "all passed"])
        calls = self.calls()
        self.assertTrue(self.run_of("mine").endswith(f" -v {self.repo}:/w:ro mine-img:1 sh /w/tests/run.sh -j 2 m1"))
        heavy_done = max(calls.index(f"end {self.tags[e]}") for e in ("rt", "bt"))
        self.assertGreater(calls.index(self.run_of("mine")), heavy_done, "mine starts after rt and bt end")
        self.assertEqual(self.builds(), ["docker build -t mine-img:1 -f mine.Dockerfile ."],
                         "a fork's image is built every run, and only for an environment that runs")
        self.assertLess(calls.index(self.builds()[0]), calls.index(self.runs()[0]), "built before any docker run")

    def test_an_image_is_made_after_its_bases(self):
        r = self.tw("-j", "2", "l1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        mine, late = "docker build -t mine-img:1 -f mine.Dockerfile .", "docker build -t late-img:1 -f late.Dockerfile ."
        self.assertEqual(self.builds(), [mine, late], "late's base first, though no suite runs in it")
        self.assertEqual(len(self.runs()), 1, self.runs())
        self.assertTrue(self.run_of("late").endswith(" late-img:1 sh /w/tests/run.sh -j 2 l1"))
        self.assertEqual(r.stdout.splitlines(), ["== late: all passed: l1", "all passed"])
        (self.fake / "calls").unlink()
        r = self.tw("-j", "2", "l1", "m1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.builds(), [mine, late], "each image once a run")
        self.assertEqual(r.stdout.splitlines(), ["== mine: all passed: m1", "== late: all passed: l1", "all passed"])

    def test_check_neg_roots_add_a_dir(self):
        self.image_keys()
        other = self.home / "elsewhere"
        self.build(self.repo, "toweros-20261004.13", R2)  # stale
        self.build(other, "toweros-20261004.4", R1, inputs=True)
        self.git_init()
        r = self.tw("-j", "2", "check-neg")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(f" -e TOWEROS_CHECK_OUT=/o/toweros-20261004.4 -v {other}/out/toweros-20261004.4:"
                      f"/o/toweros-20261004.4:ro -e TOWEROS_CHECK_INPUTS=/i/toweros-20261004.4 -v {other}/cache/inputs:"
                      "/i:ro ", self.run_of("bt"))
        self.assertNotIn("check-neg:", r.stderr)
        # none matches: the line names the newest of each place, the fork's as written in CHECK_NEG_ROOTS
        shutil.rmtree(other / "out")
        self.build(other, "toweros-20261004.5", R2)
        (self.fake / "calls").unlink()
        r = self.tw("-j", "2", "check-neg")
        self.assertNotIn("TOWEROS_CHECK_OUT", self.run_of("bt"))
        self.assertIn("check-neg: no build of this tree's image inputs (newest out/toweros-20261004.13 built from "
                      "bbbbbbb, ~/elsewhere/out/toweros-20261004.5 built from bbbbbbb): skips\n", r.stderr)
        shutil.rmtree(other / "out")
        shutil.rmtree(self.repo / "out")
        r = self.tw("-j", "2", "check-neg")
        self.assertIn("check-neg: no build in out/ or ~/elsewhere/out: skips\n", r.stderr)

    def test_a_forks_environment_keys_its_image_and_its_bases(self):
        self.git_init()
        r = self.tw("--changed", "-j", "2", "l1", "m1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        salts = [c.split(" unit-")[0] for c in self.calls() if c.startswith("stage-inputs hash ")]
        self.assertEqual(salts, ["stage-inputs hash --salt env late late-img:1 sha256:id-of-late-img:1 "
                                 "(mine mine-img:1 sha256:id-of-mine-img:1)",
                                 "stage-inputs hash --salt env mine mine-img:1 sha256:id-of-mine-img:1"],
                         "its env_image's tag, and those of the images it is built FROM (ENV_BASES)")

    def test_usage_ends_with_the_forks_lines(self):
        r = subprocess.run(["sh", str(self.repo / "tools/tw"), "--help"], cwd=self.tmp, env=self.env,
                           capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(r.stdout.endswith("  boot-test [--keep | --check] [REV]            the template boots, inits, "
                                          "updates and blesses (QEMU, KVM, Docker)\n  mine-cmd                       "
                                          "               a made-up fork's command\n"), r.stdout)


class Changed(TwCase):
    def test_key_stored_only_on_clean_pass(self):
        self.git_init()
        for s, k in (("lib", K1), ("zzz", K2), ("mkstick", K3), ("ci", K1)):
            put(self.fake / f"key.{s}", k + "\n")
        put(self.fake / "fail", "zzz\n")
        put(self.fake / "skip", "mkstick\n")
        r = self.tw("--changed", "-j", "2", "lib", "zzz", "mkstick", "ci")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(self.stored("lib"), K1)
        self.assertEqual(self.stored("ci"), K1)
        self.assertIsNone(self.stored("zzz"))  # failed
        self.assertIsNone(self.stored("mkstick"))  # skipped

    def test_changed_skips_unchanged_key(self):
        self.git_init()
        put(self.fake / "key.lib", K1 + "\n")
        put(self.fake / "key.mkstick", K2 + "\n")
        put(self.cache / "toweros-test/lib", K1 + "\n")
        put(self.cache / "toweros-test/mkstick", K3 + "\n")
        r = self.tw("--changed", "-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(len(self.runs()), 1, self.runs())
        self.assertTrue(self.run_of("bt").endswith(" -j 2 mkstick"))
        self.assertIn("1 suite(s) unchanged", r.stderr)
        hashes = [c for c in self.calls() if c.startswith("stage-inputs ")]
        self.assertEqual(len(hashes), 2, hashes)
        self.assertRegex(hashes[0], r"^stage-inputs hash --salt env rt alpine:3\.24\.2@sha256:abcd "
                                    r"sha256:id-of-alpine:3\.24\.2@sha256:abcd unit-lib [0-9a-f]{40}$",
                         "salted with its environment's image: rt's is build/Dockerfile's first FROM")
        self.assertEqual(self.stored("mkstick").split(), [K2, K3], "the new key first, the earlier one kept")
        (self.fake / "calls").unlink()
        r = self.tw("--changed", "-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.runs(), [])
        self.assertEqual(r.stdout.splitlines(), ["all passed"])

    def test_changed_keys_the_working_tree_not_head(self):
        self.git_init()
        put(self.fake / "key.lib", K1 + "\n")
        put(self.repo / "tests/lib.test.sh", "#!/bin/sh\n# edited\n")
        put(self.repo / "tests/new.txt", "untracked\n")
        before = self.git("status", "--porcelain")
        head = self.git("rev-parse", "HEAD").strip()
        r = self.tw("--changed", "-j", "2", "lib")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        [h] = [c for c in self.calls() if c.startswith("stage-inputs ")]
        rev = h.split()[-1]
        self.assertNotEqual(rev, head)
        self.assertEqual(self.git("show", f"{rev}:tests/lib.test.sh"), "#!/bin/sh\n# edited\n")
        self.assertEqual(self.git("show", f"{rev}:tests/new.txt"), "untracked\n")
        # nothing of the checkout moved: HEAD, the index, the files
        self.assertEqual(self.git("rev-parse", "HEAD").strip(), head)
        self.assertEqual(self.git("status", "--porcelain"), before)

    def test_eight_passing_keys_are_kept_most_recent_first(self):
        self.git_init()
        for i in range(1, 11):
            put(self.fake / "key.lib", f"{i:x}" * 64 + "\n")
            put(self.repo / "tests/lib.test.sh", f"#!/bin/sh\n# {i}\n")  # a changed key reruns it
            r = self.tw("--changed", "-j", "2", "lib")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.stored("lib").split(), [f"{i:x}" * 64 for i in range(10, 2, -1)])
        # an old key still stored skips the suite: switching back to a branch that passed reruns nothing
        put(self.fake / "key.lib", "5" * 64 + "\n")
        self.assertEqual(self.ran("lib"), [])
        put(self.fake / "key.lib", "2" * 64 + "\n")  # the ninth back: dropped
        self.assertEqual(self.ran("lib"), ["== rt: all passed: lib"])

    def test_a_rebuilt_image_under_the_same_tag_reruns_its_suites(self):
        self.real_stage_inputs()
        self.assertEqual(self.ran("lib", "mkstick"), ["== rt: all passed: lib", "== bt: all passed: mkstick"])
        self.assertEqual(self.ran("lib", "mkstick"), [])
        put(self.fake / f"id.{self.tags['bt']}", "sha256:rebuilt\n")
        self.assertEqual(self.ran("lib", "mkstick"), ["== bt: all passed: mkstick"])
        self.assertEqual(self.ran("lib", "mkstick"), [])

    def test_a_missing_image_leaves_its_suites_unkeyed_until_it_is_made(self):
        self.real_stage_inputs()
        (self.fake / "images").write_text("")
        self.assertEqual(self.ran("lib"), ["== rt: all passed: lib"])
        self.assertIsNotNone(self.stored("lib"), "keyed once the run made the image")
        self.assertEqual(self.ran("lib"), [])

    def test_check_neg_key_names_the_build(self):
        self.image_keys()
        self.build(self.repo, "toweros-20261004.2", R1)
        self.git_init()
        put(self.fake / "key.check-neg", K1 + "\n")
        r = self.tw("--changed", "-j", "2", "check-neg")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        [h] = [c for c in self.calls() if c.startswith("stage-inputs ") and " unit-" in c]
        sums = f"{self.repo}/out/toweros-20261004.2/toweros/toweros-20261004.2/SHA256SUMS"
        self.assertRegex(h, rf"^stage-inputs hash --salt env bt {re.escape(self.tags['bt'])} sha256:id-of-{re.escape(self.tags['bt'])} "
                            rf"--salt toweros-20261004\.2 --extra {re.escape(sums)} unit-check-neg [0-9a-f]{{40}}$")

    def real_stage_inputs(self) -> None:
        """The real tw stage-inputs in the fake repo, for a case that needs its keys to move with the tree."""
        shutil.copy2(REPO / "tools/towerdev/stage_inputs.py", self.repo / "tools/towerdev/stage_inputs.py")
        self.git_init()

    def ran(self, *suites_: str) -> list[str]:
        """`tw test --changed -j 2 SUITE…`: its `== <env>: …` lines, one for each environment whose suites ran."""
        r = self.tw("--changed", "-j", "2", *suites_)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return [line for line in r.stdout.splitlines() if line.startswith("== ")]

    def test_an_edit_during_the_run_is_not_recorded_as_passed(self):
        """The suites read the live checkout: a tree edited while they ran is not the one that was keyed."""
        self.real_stage_inputs()
        f = self.repo / "tests/lib.test.sh"
        put(f, "#!/bin/sh\n# broken\n")
        put(self.fake / "during", f"echo '# fixed' > '{f}'\n")
        r = self.tw("--changed", "-j", "2", "lib", "mkstick")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIsNone(self.stored("lib"), "the fixed tree passed, the broken one was keyed")
        self.assertIsNotNone(self.stored("mkstick"), "no input of its moved")
        self.assertIn("tw: --changed: inputs edited during the run, not recorded as passed: lib\n", r.stderr)
        (self.fake / "during").unlink()
        put(f, "#!/bin/sh\n# broken\n")
        self.assertEqual(self.ran("lib", "mkstick"), ["== rt: all passed: lib"], "the broken tree runs again")

    def test_a_new_image_reruns_its_suites(self):
        """A key holds its environment's image (suites.env_image's tag): a new builder Dockerfile reruns bt's suites, a
        new FROM rt's too, though build/Dockerfile is in neither suite's input set."""
        self.real_stage_inputs()
        both = ["== rt: all passed: lib", "== bt: all passed: mkstick"]
        self.assertEqual(self.ran("lib", "mkstick"), both)
        self.assertEqual(self.ran("lib", "mkstick"), [], "nothing moved: nothing runs")
        dockerfile = self.repo / "build/Dockerfile"
        dockerfile.write_text(dockerfile.read_text() + "RUN true\n")  # the builder's tag moves, its FROM does not
        self.assertEqual(self.ran("lib", "mkstick"), ["== bt: all passed: mkstick"], "a new builder: bt's suites")
        dockerfile.write_text(dockerfile.read_text().replace("alpine:3.24.2@sha256:abcd", "alpine:3.25.0@sha256:ef01"))
        self.assertEqual(self.ran("lib", "mkstick"), both, "a new FROM: rt's image, and the builder's tag with it")
        self.assertEqual(self.ran("lib", "mkstick"), [])

    def test_a_new_python3_or_git_reruns_the_host_suites(self):
        """A host suite's key holds the versions of the python3 and the git on PATH, which the host suites run."""
        self.real_stage_inputs()
        put(self.tmp / "bin/python3", '#!/bin/sh\n[ "$1" = --version ] && cat "$FAKE/python3-version"\n', 0o755)
        put(self.fake / "python3-version", "Python 3.12.3\n")
        self.assertEqual(self.ran("ci", "lib"), ["== rt: all passed: lib", "== host: all passed: ci"])
        self.assertEqual(self.ran("ci", "lib"), [])
        put(self.fake / "python3-version", "Python 3.13.1\n")
        self.assertEqual(self.ran("ci", "lib"), ["== host: all passed: ci"], "a new python3: the host suites alone")
        self.assertEqual(self.ran("ci", "lib"), [])


class Signals(TwCase):
    def signalled(self, sig: int, want: int) -> None:
        put(self.fake / "hang", "")
        p = subprocess.Popen(self.argv("-j", "2", "lib", "mkstick", "ci"), cwd=self.tmp, env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(lambda: p.poll() is None and p.kill())
        rt, bt = self.tags["rt"], self.tags["bt"]
        files = [f"{k}.{w}" for k in ("pid", "gc") for w in (rt, bt, "host")] + [f"dpid.{rt}", f"dpid.{bt}"]
        deadline = time.monotonic() + 15
        while not all((self.fake / f).is_file() and (self.fake / f).read_text().strip() for f in files):
            self.assertLess(time.monotonic(), deadline, f"children started: {sorted(os.listdir(self.fake))}")
            time.sleep(0.05)
        pids = {f: int((self.fake / f).read_text()) for f in files}
        p.send_signal(sig)
        out, err = p.communicate(timeout=30)
        self.assertEqual(p.returncode, want, out + err)
        for f, pid in pids.items():
            self.assertTrue(gone(pid), f"{f} ({pid}) still runs")
        [rm] = [c for c in self.calls() if c.startswith("docker rm -f ")]
        names = [c.split("--name ")[1].split()[0] for c in self.runs()]
        self.assertEqual(sorted(rm.split()[3:]), sorted(names))
        self.assertNotIn("all passed", out)
        self.assertEqual([d for d in os.listdir(self.tmp) if d.startswith("tw-test.")], [])  # its logs removed

    def test_int_exits_130_and_kills_children(self):
        self.signalled(signal.SIGINT, 130)

    def test_term_exits_143_and_kills_children(self):
        self.signalled(signal.SIGTERM, 143)


if __name__ == "__main__":
    unittest.main()
