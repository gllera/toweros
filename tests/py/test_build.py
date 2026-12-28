"""tools/towerdev/build.py (tw build, which build.sh runs) and fetch.py (tw fetch), against fakes. The build-host
suite is their acceptance (its cases run the real build.sh); these cases hold what that suite cannot see from
outside: the exit codes in one place, what the build never runs (git and ssh stubs log their argv: it is local only,
R175), the site name refused before any tag, and that every site and package fact comes from build/common.sh through
run_ash, never from Python reading system.conf. Each case copies the launcher, tools/tw and the package into a fake
repo whose build/common.sh and reuse.sh are fakes, with a bare origin it never uses, and puts fake docker, git (it
logs, then runs the real one) and ssh first on PATH. The fakes log to $FAKE/calls."""

import contextlib
import errno
import io
import os
import pty
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from towerdev import build, fetch

REPO = Path(__file__).resolve().parents[2]
SDE = "1790000000"  # 2026-09-21T14:13:20Z
D = "20260921"
MODULES = ("__init__", "__main__", "extension", "build", "fetch", "shell")  # what build.sh runs: tw and these (the image's tools/)

# build/common.sh, faked: the functions build.py and fetch.py call; a site dir's fetches.out is its site_fetches
# answer, a `refuse` file in it makes site_validate refuse with layer-build's lines, stdout and stderr interleaved (they
# must come out in the order written)
FAKE_COMMON = r"""# a fake build/common.sh
log() { printf '%s\n' "$*"; }
site_validate() {
	[ ! -f "$1/refuse" ] && return 0
	echo 'check: FAIL layer: refused'
	echo 'system.conf: [host] bogus: unknown key' >&2
	echo 'check: FAIL layer: refused again'
	return 1
}
site_fetches() { cat "$1/fetches.out" 2> /dev/null; return 0; }
site_packages() { echo pkg-a; }
package_set() { printf 'busybox !pyc '; }
cfg_list() { echo linux-lts; }
caps_check() { :; }
keys_check() { :; }
inputs_key() { echo "-  site:${TOWEROS_SITE:-example}"; }
own_outputs() { :; }
"""
FAKE_REUSE = '#!/bin/sh\n: > "$2/reuse.id"\necho "build: inputs: fetching: fake"\n'
# docker, faked: `run` plays the stage its args name (tw fetch, image.sh, check.sh) on the mounted dirs, or exits with
# $FAKE/<stage>.rc before it writes anything; after it wrote, $FAKE/<stage>.late.rc is its exit code and
# $FAKE/<stage>.signal the signals it sends the build (its parent) first; $FAKE/<stage>.hold: it writes its pid to
# $FAKE/<stage>.held and goes on once the hold is gone, whatever HUP it gets, as docker does (it passes it to the
# container, whose sh, PID 1 with no trap for it, never sees it); $FAKE/image.ro leaves the version dir read-only, as a
# container killed before its EXIT trap leaves it root's. `run … mv -- /out/A /out/B` is the builder's mv, as root.
FAKE_DOCKER = r"""#!/bin/sh
echo "docker $*" >> "$FAKE/calls"
case $1 in build) exit 0 ;; image) echo sha256:feed; exit 0 ;; run) ;; *) exit 1 ;; esac
in= out= tw= id= prev= what= mv=
for a; do
	case $prev in
	-v) case $a in *:/inputs | *:/inputs:ro) in=${a%%:/inputs*} ;; *:/out | *:/out:ro) out=${a%%:/out*} ;;
		*:/out/toweros | *:/out/toweros:ro) tw=${a%%:/out/toweros*} ;; esac ;;
	-e) case $a in TOWEROS_ID=*) id=${a#*=} ;; esac ;;
	/src/tools/tw) what=$a ;;
	esac
	case $what in mv) case $a in /out/*) mv="$mv $out${a#/out}" ;; esac ;; esac
	case $a in /src/build/image.sh) what=image ;; /src/build/check.sh) what=check ;; mv) what=mv ;; esac
	prev=$a
done
[ -f "$FAKE/$what.rc" ] && exit "$(cat "$FAKE/$what.rc")"
if [ -f "$FAKE/$what.hold" ]; then
	trap '' HUP
	echo $$ > "$FAKE/$what.held"
	i=0
	while [ -f "$FAKE/$what.hold" ] && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done
fi
case $what in
fetch) mkdir -p "$in/repo" && echo 2026-09-21T00:00:00Z > "$in/inputs.date" && : > "$in/inputs.list" ;;
image)
	v=${tw:-$out/toweros}/$id
	mkdir -p "$v" && echo k > "$v/vmlinuz" && (cd "$v" && sha256sum vmlinuz > SHA256SUMS) || exit 1
	[ ! -f "$FAKE/image.ro" ] || chmod 0555 "$v" ;;
mv) set -- $mv; chmod u+w "${1%/*}" && mv -- "$@" || exit 1 ;;
esac
[ -f "$FAKE/$what.signal" ] && for s in $(cat "$FAKE/$what.signal"); do kill -"$s" "$PPID"; done
[ -f "$FAKE/$what.late.rc" ] && exit "$(cat "$FAKE/$what.late.rc")"
exit 0
"""
BESZEL = "beszel\tbeszel-agent\t1.0\t" + "a" * 64 + "\thttps://example.invalid/b.tar.gz\t-\n"


def put(p: Path, text: str, mode: int = 0o644) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    p.chmod(mode)


class BuildCase(unittest.TestCase):
    # the text of a minimal towerdev/local.py in the fake repo (a public checkout has none of its own); None: no local.
    # The default is a fork that still sets the retired mirror-mode hooks (R175): they change nothing.
    LOCAL: str | None = ('DEFAULT_BUILD_MODE = "mirror"\nBUILD_ENV = {"TOWEROS_MIRROR_HOST": "user@mirror"}\n\n\n'
                         'def preflight(build):\n    raise SystemExit("the retired preflight hook ran")\n')

    def seed_local(self) -> None:
        """Puts the fake repo's towerdev/local.py in place, before its first commit (test_build_fork.py: the real one)."""
        if self.LOCAL:
            put(self.repo / "tools/towerdev/local.py", self.LOCAL)

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-build.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.fake, self.repo, self.origin = self.tmp / "fake", self.tmp / "repo", self.tmp / "origin.git"
        bindir = self.tmp / "bin"
        self.fake.mkdir()
        realgit = shutil.which("git")
        put(bindir / "git", f'#!/bin/sh\necho "git $*" >> "$FAKE/calls"\nexec {realgit} "$@"\n', 0o755)
        put(bindir / "ssh", '#!/bin/sh\necho "ssh $*" >> "$FAKE/calls"\necho "beszel version 1.0"\n', 0o755)
        put(bindir / "docker", FAKE_DOCKER, 0o755)
        (self.repo / "tools/towerdev").mkdir(parents=True)
        shutil.copy2(REPO / "build.sh", self.repo / "build.sh")
        shutil.copy2(REPO / "tools/tw", self.repo / "tools/tw")
        for m in MODULES:
            shutil.copy2(REPO / f"tools/towerdev/{m}.py", self.repo / f"tools/towerdev/{m}.py")
        self.seed_local()
        put(self.repo / "sites/example/system.conf", "[host]\nname = example\n")
        put(self.repo / "sites/alt/system.conf", "[host]\nname = alt\n")
        put(self.repo / "build/common.sh", FAKE_COMMON)
        put(self.repo / "build/reuse.sh", FAKE_REUSE, 0o755)
        put(self.repo / "build/Dockerfile", "FROM scratch\n")
        put(self.repo / ".gitignore", "/out/\n/cache/\n")
        put(self.repo / "sites/t/system.conf", "[host]\nname = t\n")
        put(self.repo / "sites/t/fetches.out", BESZEL)
        put(self.repo / "sites/bad/system.conf", "[host]\nname = bad\n")
        put(self.repo / "sites/bad/refuse", "")
        self.realenv = dict(os.environ, HOME=str(self.tmp / "home"), XDG_CACHE_HOME=str(self.tmp / "cache"),
                            XDG_CONFIG_HOME=str(self.tmp / "home/.config"),
                            GIT_CONFIG_GLOBAL=str(self.tmp / "home/.gitconfig"),
                            TMPDIR=str(self.tmp), GIT_CONFIG_NOSYSTEM="1", GIT_CEILING_DIRECTORIES=str(self.tmp),
                            GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t",
                            GIT_COMMITTER_EMAIL="t@t", FAKE=str(self.fake))
        for k in ("PYTHONPATH", "PYTHONDONTWRITEBYTECODE", "TOWEROS_SITE", "TOWEROS_LOG", "TOWEROS_DRY_RUN",
                  "SOURCE_DATE_EPOCH", "TOWEROS_MIRROR_HOST", "TOWEROS_MIRROR"):  # tools/tw sets its own PYTHONPATH
            self.realenv.pop(k, None)
        (self.tmp / "home").mkdir()
        self.real_git("init", "-q", "-b", "main", str(self.repo), cwd=self.tmp)
        self.real_git("add", "-A")
        self.real_git("commit", "-qm", "init")
        self.real_git("init", "-q", "--bare", str(self.origin), cwd=self.tmp)
        self.real_git("remote", "add", "origin", str(self.origin))
        self.real_git("push", "-q", "origin", "main")
        self.env = dict(self.realenv, PATH=f"{bindir}:{os.environ['PATH']}", TW_PYTHON=sys.executable,
                        SOURCE_DATE_EPOCH=SDE, TOWEROS_ARCH="x86_64", TOWEROS_MIRROR_HOST="user@mirror",
                        TOWEROS_MIRROR=str(self.tmp / "mirror"), TOWEROS_SITE="t")

    def real_git(self, *args: str, cwd: Path | None = None) -> str:
        return subprocess.run(["git", *args], cwd=cwd or self.repo, env=self.realenv, check=True, capture_output=True,
                              text=True).stdout

    def build_sh(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(["sh", str(self.repo / "build.sh"), *args], cwd=self.tmp, env=self.env,
                              capture_output=True, text=True, timeout=120)

    def calls(self) -> list[str]:
        p = self.fake / "calls"
        return p.read_text().splitlines() if p.exists() else []

    @staticmethod
    def facts_printed(out: str) -> list[str]:
        """OUT's lines that are site_fetches' answers (the sh original printed none)."""
        return [x for x in out.split("\n") if x.startswith("beszel\t")]

    def tags(self) -> tuple[str, str]:
        """(this clone's toweros-* tags, origin's), one per line."""
        return (self.real_git("tag", "-l", "toweros-*"),
                self.real_git("ls-remote", "--tags", "--refs", "origin", "refs/tags/toweros-*"))


class ExitCodes(BuildCase):
    def test_exit_codes_0_1_2(self):
        r = self.build_sh()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(r.stdout.endswith(f"build: done toweros-{D}.1\n"), r.stdout)
        self.assertEqual(self.facts_printed(r.stdout), [], "site_fetches is read, never printed")
        log = self.repo / f"out/toweros-{D}.1/build.log"
        self.assertEqual(log.read_text(), r.stdout, "everything printed is in out/<id>/build.log")
        self.assertFalse((self.repo / f"out/toweros-{D}.1/toweros/toweros-{D}.1/NOT-MIRRORED").exists())

        put(self.fake / "check.rc", "1\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(f"build: ERROR: check stage failed: out/toweros-{D}.2 is not a good build", r.stdout)
        self.assertEqual(r.stderr, "", "the tee wrapper prints everything on stdout, as build.sh's did")

        (self.fake / "check.rc").unlink()
        r = self.build_sh("--local")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(r.stdout.endswith(f"build: done toweros-{D}.3\n"), r.stdout)
        self.assertEqual([p.name for p in (self.repo / "out").iterdir() if p.name.startswith(".")], [],
                         "no stray log or snapshot in out/")

        for args in (["--frobnicate"], ["--site"], ["--fetch", "--inputs-from", f"toweros-{D}.1"], ["--no-mirror"]):
            r = self.build_sh(*args)
            self.assertEqual(r.returncode, 2, args)
            self.assertIn("usage: build.sh [--site NAME] [--inputs-from <id> | --fetch] [--local]", r.stdout, args)
        r = self.build_sh("--inputs-from", "latest")
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]),
                         (1, "build: ERROR: --inputs-from: 'latest' is not a build id"))


class Quarantine(BuildCase):
    """A build that did not pass its check stage (the image or the check stage failed, or a signal stopped either)
    leaves its version dir with SHA256SUMS.failed instead of SHA256SUMS: every provision.sh and tower-update want
    exactly the seven files, SHA256SUMS verified, so neither takes it. Nothing else is renamed or deleted."""
    def setUp(self):
        super().setUp()
        self.sums = subprocess.run(["sha256sum"], input="k\n", capture_output=True, text=True,
                                   check=True).stdout.split()[0] + "  vmlinuz\n"

    def vdir(self, under: str = "toweros") -> Path:
        return self.repo / f"out/toweros-{D}.1/{under}/toweros-{D}.1"

    def assertQuarantined(self, r: subprocess.CompletedProcess, why: str) -> None:
        self.assertFalse(self.vdir().exists(), "what no check passed never has the name provision.sh and tw deploy read")
        v = self.vdir("unchecked")
        self.assertFalse((v / "SHA256SUMS").exists(), r.stdout)
        self.assertEqual((v / "SHA256SUMS.failed").read_text(), self.sums, "the sums are renamed, unchanged")
        self.assertEqual((v / "vmlinuz").read_text(), "k\n", "the rest of the version dir is kept")
        self.assertTrue((self.repo / f"out/toweros-{D}.1/build.log").is_file(), "and the log")
        self.assertIn(f"\nbuild: quarantined out/toweros-{D}.1/unchecked/toweros-{D}.1/: {why}: its SHA256SUMS is "
                      "SHA256SUMS.failed, which provision.sh and tower-update refuse\n", r.stdout)
        self.assertEqual(self.tags()[0], f"toweros-{D}.1\n", "the tag stays")

    def test_good_build_keeps_its_sums(self):
        r = self.build_sh()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.vdir() / "SHA256SUMS").read_text(), self.sums)
        self.assertFalse((self.vdir() / "SHA256SUMS.failed").exists())
        self.assertFalse(self.vdir("unchecked").parent.exists(), "nothing is left of its unchecked name")
        self.assertNotIn("quarantined", r.stdout)

    def test_a_killed_build_leaves_no_version_dir(self):
        """SIGKILL (or a crash of the box) runs no cleanup, and the container goes on to the end of its stage: the
        version dir it finishes, sums valid, is not where provision.sh, tw deploy and a copy by hand take one from."""
        hold, held = self.fake / "image.hold", self.fake / "image.held"
        put(hold, "")
        p = subprocess.Popen(["sh", str(self.repo / "build.sh")], cwd=self.tmp, env=self.env, start_new_session=True,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.monotonic() + 30
        while not (held.exists() and held.read_text()) and time.monotonic() < end:
            time.sleep(0.05)
        docker = int(held.read_text())
        child = int(Path(f"/proc/{docker}/stat").read_text().rsplit(")", 1)[1].split()[1])
        os.kill(p.pid, signal.SIGKILL)
        os.kill(child, signal.SIGKILL)
        p.wait()
        hold.unlink()
        while Path(f"/proc/{docker}").exists() and time.monotonic() < end:
            time.sleep(0.05)
        self.assertFalse(self.vdir().exists())
        self.assertEqual((self.vdir("unchecked") / "SHA256SUMS").read_text(), self.sums, "the container ended its stage")

    def test_failed_check_quarantines(self):
        put(self.fake / "check.late.rc", "1\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertQuarantined(r, "check stage failed")
        self.assertTrue(r.stdout.endswith(f"build: ERROR: check stage failed: out/toweros-{D}.1 is not a good build\n"),
                        r.stdout)

    def test_failed_image_quarantines(self):
        put(self.fake / "image.late.rc", "1\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertQuarantined(r, "image stage failed")
        self.assertEqual([c for c in self.calls() if "check.sh" in c], [], "no check stage")

    def test_image_failed_before_its_version_dir(self):
        put(self.fake / "image.rc", "1\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertFalse(self.vdir().exists())
        self.assertNotIn("quarantined", r.stdout, "nothing to quarantine")

    def interrupted(self, stage: str, sig: str, rc: int) -> None:
        """SIG reaches the build while STAGE's container runs (the fake sends it, then ends with rc 0): the build stops
        once the stage has ended, with 128+N, and the version dir is quarantined: no check passed."""
        put(self.fake / f"{stage}.signal", sig + "\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, rc, r.stdout + r.stderr)
        self.assertQuarantined(r, f"interrupted (signal {rc - 128}) in the {stage} stage")
        self.assertTrue(r.stdout.endswith(f"build: ERROR: interrupted (signal {rc - 128})\n"), r.stdout)

    def test_interrupt_in_the_image_stage_quarantines(self):
        self.interrupted("image", "INT", 130)
        self.assertEqual([c for c in self.calls() if "check.sh" in c], [], "no check stage")

    def test_interrupt_in_the_check_stage_quarantines(self):
        self.interrupted("check", "TERM", 143)

    def test_a_hangup_quarantines_as_a_term_does(self):
        self.interrupted("check", "HUP", 129)

    def test_a_hangup_ignored_on_entry_stays_ignored(self):
        """nohup: the build goes on to its end."""
        put(self.fake / "check.signal", "HUP\n")
        r = subprocess.run(["sh", "-c", "trap '' HUP; exec sh \"$1\"", "sh", str(self.repo / "build.sh")], cwd=self.tmp,
                           env=self.env, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.vdir() / "SHA256SUMS").read_text(), self.sums)

    def closed_terminal(self, stage: str) -> None:
        """The build's terminal goes away while STAGE's container runs: the kernel sends HUP to the whole foreground
        group. The build waits for the stage, whose container goes on, then stops as after any signal."""
        hold, held = self.fake / f"{stage}.hold", self.fake / f"{stage}.held"
        put(hold, "")
        pid, fd = pty.fork()
        if pid == 0:
            try:
                os.chdir(self.tmp)
                os.execvpe("sh", ["sh", str(self.repo / "build.sh")], self.env)
            finally:
                os._exit(127)
        end = time.monotonic() + 30
        while not held.exists() and time.monotonic() < end:
            time.sleep(0.05)
        os.close(fd)
        time.sleep(0.3)  # every process of the group has its HUP before the stage ends
        hold.unlink()
        rc = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        self.assertTrue(held.exists(), f"the {stage} stage ran")
        self.assertEqual(rc, 129)
        log = (self.repo / f"out/toweros-{D}.1/build.log").read_text()
        self.assertQuarantined(subprocess.CompletedProcess([], rc, log), f"interrupted (signal 1) in the {stage} stage")
        self.assertTrue(log.endswith("build: ERROR: interrupted (signal 1)\n"), log)
        self.assertEqual([p.name for p in (self.repo / "out").iterdir()], [f"toweros-{D}.1"], "no snapshot is left")

    def test_a_terminal_closed_in_the_image_stage_quarantines(self):
        self.closed_terminal("image")

    def test_a_terminal_closed_in_the_check_stage_quarantines(self):
        self.closed_terminal("check")

    def test_a_second_signal_does_not_stop_the_cleanup(self):
        """A closed terminal sends the build several HUPs: its own, the one its log wrapper passes on, its shell's."""
        put(self.fake / "image.ro", "")
        put(self.fake / "mv.signal", "HUP HUP\n")
        self.interrupted("image", "HUP", 129)
        self.assertEqual([p.name for p in (self.repo / "out").iterdir()], [f"toweros-{D}.1"], "no snapshot is left")

    def test_a_docker_that_cannot_start_quarantines(self):
        """No fork, or docker's binary being replaced: an OSError, not an exit code."""
        real = build.call

        def call(cmd, **kw):
            if "/src/build/check.sh" in cmd:
                raise OSError(errno.EAGAIN, "Resource temporarily unavailable")
            return real(cmd, **kw)
        self.addCleanup(os.chdir, os.getcwd())
        put(self.repo / "out/.build.test", "")
        out = io.StringIO()
        with (mock.patch.dict(os.environ, self.env | {"TOWEROS_LOG": str(self.repo / "out/.build.test")}, clear=True),
              mock.patch.object(build, "call", call), contextlib.redirect_stdout(out),
              contextlib.redirect_stderr(out)):
            rc = build.run([], self.repo)
        self.assertEqual(rc, 1, out.getvalue())
        self.assertQuarantined(subprocess.CompletedProcess([], rc, out.getvalue()), "check stage failed")
        self.assertIn("Resource temporarily unavailable", out.getvalue())

    @unittest.skipIf(os.geteuid() == 0, "root renames in a read-only dir")
    def test_root_owned_version_dir_is_renamed_by_the_builder(self):
        put(self.fake / "image.ro", "")
        put(self.fake / "check.late.rc", "1\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        v = f"/out/unchecked/toweros-{D}.1"
        mv = [c for c in self.calls() if c.endswith(f" mv -- {v}/SHA256SUMS {v}/SHA256SUMS.failed")]
        self.assertEqual(len(mv), 1, self.calls())
        self.assertIn("--network none", mv[0])
        self.assertIn(f"-v {self.repo}/out/toweros-{D}.1:/out ", mv[0])
        self.assertQuarantined(r, "check stage failed")


class Local(BuildCase):
    def test_build_never_pushes_or_mirrors(self):
        for args in ((), ("--local",)):
            r = self.build_sh(*args)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.calls()
        self.assertTrue(any(c.startswith("git tag -a toweros-") for c in calls), calls)
        for word in ("git push", "git fetch", "git ls-remote", "ssh ", "mirror.sh"):
            self.assertEqual([c for c in calls if c.startswith(word)], [], word)
        self.assertNotIn("hub", r.stdout)
        self.assertEqual(self.facts_printed(r.stdout), [])
        self.assertEqual(self.tags(), (f"toweros-{D}.1\ntoweros-{D}.2\n", ""), "the tags are in the clone alone")


class SiteName(BuildCase):
    def test_site_name_refused_before_tag(self):
        for site, line in (("../t", "build: ERROR: --site '../t' is not a site name ([a-z0-9][a-z0-9_-]*)"),
                           ("T", "build: ERROR: --site 'T' is not a site name ([a-z0-9][a-z0-9_-]*)"),
                           ("", "build: ERROR: --site '' is not a site name ([a-z0-9][a-z0-9_-]*)"),
                           ("t\nt", "build: ERROR: --site 't\nt' is not a site name ([a-z0-9][a-z0-9_-]*)"),
                           ("nosuch", "build: ERROR: no sites/nosuch/system.conf: --site names a directory of sites/"),
                           ("bad", "build: ERROR: sites/bad is refused (the lines above): nothing was "
                                   "tagged, fetched or built")):
            for mode in ("--local", "--fetch"):
                r = self.build_sh(mode, "--site", site)
                self.assertEqual(r.returncode, 1, (site, mode))
                self.assertTrue(r.stdout.endswith(line + "\n"), (site, mode, r.stdout))
        refusal = ["check: FAIL layer: refused", "system.conf: [host] bogus: unknown key",
                   "check: FAIL layer: refused again", "build: ERROR: sites/bad is refused (the lines "
                   "above): nothing was tagged, fetched or built"]
        self.assertEqual(r.stdout.split("\n")[-5:-1], refusal, "site_validate's lines, stdout and stderr, in order")
        self.assertEqual([c for c in self.calls() if c.startswith(("git tag", "git push", "docker", "ssh"))], [])
        self.assertEqual(self.tags(), ("", ""))
        self.assertEqual(list((self.repo / "out").iterdir()), [], "no log is left of a build refused before its id")


class CommittedTree(BuildCase):
    """The build is of the committed tree: what it would leave out of the site, or a tree that is no git repository, is
    refused before any tag, in a line that says so."""
    def assertRefused(self, r: subprocess.CompletedProcess, *lines: str) -> None:
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(r.stdout.split("\n")[-len(lines) - 1:-1], list(lines), r.stdout)
        self.assertEqual([c for c in self.calls() if c.startswith(("git tag", "docker"))], [])

    def test_a_site_file_git_ignores(self):
        put(self.tmp / "ignore", "*.key\n")
        put(self.tmp / "home/.gitconfig", f"[core]\n\texcludesFile = {self.tmp}/ignore\n")
        put(self.repo / "sites/alt/other.key", "another site's\n")  # not in this build
        put(self.repo / "rootfs/x.key", "not the site's\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        (self.fake / "calls").unlink()
        put(self.repo / "sites/t/rootfs/etc/my.key", "k\n")
        r = self.build_sh()
        self.assertRefused(r, "!! sites/t/rootfs/etc/my.key",
                           "build: ERROR: sites/t holds files git ignores or hides (the lines above), which the build "
                           "of the committed tree would leave out: move away what the site does not need, and commit "
                           "what it does (git add -f)")
        self.real_git("add", "-f", "sites/t/rootfs/etc/my.key")
        self.real_git("commit", "-qm", "the key")
        r = self.build_sh()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_a_site_git_status_hides(self):
        put(self.tmp / "home/.gitconfig", "[status]\n\tshowUntrackedFiles = no\n")
        put(self.repo / "sites/new/system.conf", "[host]\nname = new\n")
        r = self.build_sh()  # the site built is whole
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        (self.fake / "calls").unlink()
        r = self.build_sh("--site", "new")
        self.assertRefused(r, "?? sites/new/system.conf",
                           "build: ERROR: sites/new holds files git ignores or hides (the lines above), which the "
                           "build of the committed tree would leave out: move away what the site does not need, and "
                           "commit what it does (git add -f)")

    def test_junk_git_ignores_refuses_nothing(self):
        # what macOS, Windows, editors and Python leave beside a site's files: no site means them, and the commit, and
        # so the image, holds none
        junk = (".DS_Store", "rootfs/.DS_Store", "rootfs/etc/._motd", "._system.conf", ".system.conf.swp",
                "rootfs/etc/.motd.swo", "system.conf~", "rootfs/a b~", ".#system.conf", "#system.conf#", "Thumbs.db",
                "rootfs/desktop.ini", "system.conf.tower-config.tmp", "modules/m/__pycache__/a.cpython-312.pyc")
        put(self.tmp / "ignore", "*\n")
        put(self.tmp / "home/.gitconfig", f"[core]\n\texcludesFile = {self.tmp}/ignore\n")
        for j in junk:
            put(self.repo / "sites/t" / j, "junk\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("!! ", r.stdout)
        (self.fake / "calls").unlink()
        # names that only look like it are a site's own, and are named without the junk
        real = ("rootfs/etc/.env", "rootfs/etc/DS_Store", "rootfs/etc/x.swp", "rootfs/x~/my.key")
        for f in real:
            put(self.repo / "sites/t" / f, "k\n")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual([x for x in r.stdout.split("\n") if x.startswith("!! ")],
                         [f"!! sites/t/{f}" for f in sorted(real)])

    def test_a_tree_without_git(self):
        shutil.rmtree(self.repo / ".git")
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        lines = r.stdout.split("\n")
        self.assertEqual(len(lines), 3, r.stdout)  # the start line and the refusal, each with its newline
        self.assertRegex(lines[1], r"^build: ERROR: git reads no repository here \(.+\): the build is of a commit, "
                                   r"which a downloaded archive lacks: use git clone$")

    def test_a_repository_git_refuses_to_read(self):
        # it is there, so no archive and no git clone: git's own lines, whose cure is the right one
        self.env["GIT_TEST_ASSUME_DIFFERENT_OWNER"] = "1"  # git's own hook: the checkout is another user's
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("\nfatal: detected dubious ownership in repository at ", r.stdout)
        self.assertIn("git config --global --add safe.directory ", r.stdout)
        self.assertTrue(r.stdout.endswith("\nbuild: ERROR: git cannot read this repository (its lines above)\n"),
                        r.stdout)
        del self.env["GIT_TEST_ASSUME_DIFFERENT_OWNER"]
        shutil.rmtree(self.repo / ".git")
        put(self.repo / ".git", f"gitdir: {self.tmp}/gone/.git/worktrees/w\n")  # a worktree whose repository went away
        r = self.build_sh()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        # git's words for it are its own: an older one names the repository that is gone, git 2.56 the .git file
        self.assertRegex(r.stdout, rf"\nfatal: [^\n]*{re.escape(str(self.tmp))}/(gone/\.git/worktrees/w|repo/\.git)\n"
                                   r"build: ERROR: git cannot read this repository \(its lines above\)\n\Z")


# every file Python opens while a case runs (the "open" audit event: open(), io.open, os.open)
_OPENED: list[str] | None = None


def _audit(event: str, args: tuple) -> None:
    if event == "open" and _OPENED is not None and isinstance(args[0], (str, bytes, os.PathLike)):
        _OPENED.append(os.fsdecode(args[0]))


class Facts(BuildCase):
    hooked = False

    def setUp(self):
        super().setUp()
        if not Facts.hooked:
            sys.addaudithook(_audit)
            Facts.hooked = True
        self.addCleanup(os.chdir, os.getcwd())
        self.ash: list[tuple[str, str]] = []
        real = build.run_ash

        def spy(lib, fn, *args, **kw):
            self.ash.append((lib, fn))
            return real(lib, fn, *args, **kw)
        for mod in (build, fetch):
            p = mock.patch.object(mod, "run_ash", spy)
            p.start()
            self.addCleanup(p.stop)

    def opened(self, f, *args) -> tuple[int, list[str]]:
        global _OPENED
        _OPENED = []
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                rc = f(*args)
            return rc, _OPENED
        finally:
            _OPENED = None

    def test_python_facts_come_from_common_sh(self):
        (self.repo / "out").mkdir()
        put(self.repo / "out/.build.test", "")
        with mock.patch.dict(os.environ, self.env | {"TOWEROS_LOG": str(self.repo / "out/.build.test"),
                                                     "TOWEROS_DRY_RUN": "1"}, clear=True):
            rc, opened = self.opened(build.run, [], self.repo)
        self.assertEqual(rc, 0)
        common = str(self.repo / "build/common.sh")
        self.assertLessEqual({"site_validate"}, {fn for lib, fn in self.ash if lib == common})
        self.assertEqual([p for p in opened if p.endswith("system.conf")], [], "Python opens no system.conf")

        self.ash.clear()
        inputs = self.tmp / "inputs"
        for r in ("main", "community"):
            (inputs / f"repo/{r}/x86_64").mkdir(parents=True)
        put(inputs / "inputs.date", "2026-09-21T00:00:00Z\n")
        put(self.repo / "sites/t/fetches.out", "")
        env = self.env | {"SRC": str(self.repo), "TOWEROS_INPUTS": str(inputs)}
        with mock.patch.dict(os.environ, env, clear=True):
            rc, opened = self.opened(fetch.run, ["--upstream-only", f"toweros-{D}.1"])
        self.assertEqual(rc, 0)
        self.assertLessEqual({"site_packages", "site_fetches", "package_set", "caps_check", "keys_check", "cfg_list"},
                             {fn for lib, fn in self.ash if lib == common})
        self.assertEqual([p for p in opened if p.endswith("system.conf")], [], "Python opens no system.conf")
        self.assertEqual((inputs / "inputs.list").read_text().split("  ")[1], "inputs.date\n")
        for src in ("build.py", "fetch.py"):  # no parser of its own: sysconf.awk is common.sh's to run
            self.assertNotIn("sysconf", (REPO / "tools/towerdev" / src).read_text(), src)


class DefaultSite(BuildCase):
    """The site comes from the flag, the environment and a fork's towerdev.local, in that order; without them: site
    example. The mode is always local (R175), whatever a fork's local.py says."""

    def dry(self, *args: str, drop: tuple[str, ...] = ("TOWEROS_SITE",)) -> subprocess.CompletedProcess:
        self.env["TOWEROS_DRY_RUN"] = "1"
        for k in drop:
            self.env.pop(k, None)
        return self.build_sh(*args)


class WithoutLocal(DefaultSite):
    LOCAL = None

    def test_default_site_example_without_local(self):
        r = self.dry()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("build: site example\n", r.stdout)

    def test_local_only_without_local(self):
        r = self.dry()
        self.assertEqual([c for c in self.calls() if c.startswith(("git push", "git fetch", "ssh "))], [])
        self.assertEqual(self.tags(), (f"toweros-{D}.1\n", ""), "the tag is in the clone alone")


class FromLocal(DefaultSite):
    LOCAL = ('DEFAULT_SITE = "alt"\nDEFAULT_BUILD_MODE = "mirror"\nBUILD_ENV = {"TOWEROS_MIRROR_HOST": "user@mirror"}\n\n\n'
             'def preflight(build):\n    raise SystemExit("the retired preflight hook ran")\n')

    def test_default_site_from_local_and_no_mirror_mode(self):
        r = self.dry()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("build: site alt\n", r.stdout)
        self.assertEqual([c for c in self.calls() if c.startswith(("git push", "git fetch", "ssh ", "mirror.sh"))], [],
                         "DEFAULT_BUILD_MODE, BUILD_ENV and preflight of a fork's local.py mean nothing")
        self.assertEqual(self.tags(), (f"toweros-{D}.1\n", ""))


if __name__ == "__main__":
    unittest.main()
