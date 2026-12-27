"""tw test [--changed] [--strict [--allow-skip SUITE[,…]]] [-j N] [SUITE…]: every unit suite in its environment, one command for all of them.

Runs the named suites (tests/<suite>.test.sh), or every one, each in the environment tests/unit-envs (and the fork's files) gives it
(towerdev.suites). Each container environment is one `docker run` in its own session:
  docker run --rm --network none --name tw-test-<pid>-<env>-<hex> [bt: --cpu-shares 512 [-e TOWEROS_CHECK_OUT=/o/<id>
      -v <root>/out/<id>:/o/<id>:ro [-e TOWEROS_CHECK_INPUTS=/i/<id> -v <root>/cache/inputs:/i:ro]]]
      -v <repo>:/w:ro [bt: -v <empty dir>:/w/out:ro] IMAGE sh /w/tests/run.sh [-r] -j N SUITE…
in two phases. First rt and bt at once, then the host suites in the repo, `sh tests/run.sh [-r] -j N SUITE…`, a child
tw waits on, in its own process group, with SIGINT not ignored (an `&` job of sh would have it ignored: CONTRIBUTING.md
"Tests"). Once rt and bt are done, a fork's own environments (towerdev.local's ENVS) at once, while the host suites
(one at a time, light) go on: a fork's families that wait in real time never run under rt's and bt's load. The images
are tagged and made before anything runs (towerdev.suites.env_image): rt is pulled and bt built when missing (a
changed Dockerfile is a new tag); a fork's are built every run (a cache hit in seconds), each after the images it is
built FROM (towerdev.local's ENV_BASES). The host suites run without the PYTHON* variables tools/tw sets for itself,
as a CI's host stage runs them. -j N: N suites at once in each environment; without it the host suites run one at a
time and each image at nproc/2, as R159's Cost has it for suites that wait in real time. --cpu-shares 512 is CI's
weight for the builder group (R159).

check-neg tampers with a real build: tw mounts the newest build, of this checkout's out/ or of a dir a fork adds
(towerdev.local's CHECK_NEG_ROOTS; on an equal id this checkout's), whose image inputs are the working tree's: `tw
stage-inputs hash image` of its manifest's TOWEROS_GIT_REV equals that of the working tree; that build alone, at /o. The
checkout's own out/ is hidden in bt behind an empty dir, since check-neg without TOWEROS_CHECK_OUT takes the newest
of /w/out, stale or not. With no match, check-neg SKIPs, and one stderr line says why (a build older than the tree
fails its baseline).

The working tree is keyed as a commit object of it as it is (tracked edits and untracked files, .gitignore honoured;
refs, index and files untouched), so an edit not yet committed counts. --strict passes -r to each tests/run.sh: a
suite that SKIPs fails. --allow-skip SUITE[,…] (repeatable; each SUITE or ENV/SUITE, the suite's own environment),
only with --strict, names suites whose skip is allowed: the run then judges the skips itself (no -r), still lists
them, and fails any other skipped suite (CI: `tw test --strict --allow-skip check-neg`, whose build CI never makes).
--changed runs only the suites whose key, `tw stage-inputs hash --salt 'env <what it runs on>' unit-<suite> REV`, is
none of the up to KEEP (8) keys stored, most recent first, one a line, at ${XDG_CACHE_HOME:-$HOME/.cache}/toweros-test/
<suite>. What a suite runs on: in a container, its environment's image tag (towerdev.suites.env_image: rt's FROM, bt's
Dockerfile sha256[:12], a fork's own) and the docker image id of that tag (`docker image inspect -f {{.Id}}`: a rebuilt
image under the same tag is a new one), with the same of each of a fork's ENV_BASES; on the host, PATH's
`python3 --version` and `git --version`. check-neg's key is salted with the build's id and SHA256SUMS too, as a CI
keys it (R157). A new image or interpreter reruns its suites as a new input does, and switching between branches does
not rerun what passed on each. A suite whose image is not there yet cannot be found unchanged, so it runs; once tw test
has made the image it is keyed, so that its pass is stored. A key is stored only when its suite passed without a skip
and only under --changed, and not when it moved while the suites ran: they read the live checkout, so a tree edited
meanwhile is not the one that was keyed, and a line names the suites. The git variables that point at a repository
(gitenv.GIT_REPO_VARS) are dropped from the host suites' environment and from tw's own git calls.

Writes: each environment's output to a temp dir, removed when all passed, named on a `logs:` line otherwise; the keys
above; git objects (the working tree's snapshot) under --changed or when check-neg runs.
Prints `== <env>: <tests/run.sh's last line>` for each environment, ` (skipped: a, b)` after it when a suite skipped,
and ` (N s)`, the seconds the environment took, last,
then `all passed` (` (skipped: <env>/<suite>, …)` after it when any did), or `FAILED: <env>/<suite>…` followed by the
failed suites' output and the logs line.
Exit: 0 all passed, 1 any failure, 2 usage (nothing run), 130 on INT and 143 on TERM, after killing its children.
"""

import argparse
import functools
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from . import extension, suites
from .gitenv import clean
from .shell import run_ash

REPO = Path(__file__).resolve().parents[2]
CONTAINER_ENVS = suites.CONTAINER_ENVS
ORDER = CONTAINER_ENVS + ("host",)
# the container envs' phases: a fork's own environments (towerdev.local's ENVS, in its order) start once rt and bt are
# done, never under their load (a fork's families that wait in real time flake under it); the host suites, one at a
# time, span both
PHASES = (("rt", "bt"), tuple(extension.attr("ENVS", ())))
SKIP_LINE = "skipped (a SKIP: line):"
POLL = 0.05  # s between looks at the children and at a signal
KEEP = 8  # passing keys kept a suite under --changed
GRACE = 5  # s the host suites get to act on INT or TERM before SIGKILL


class _Signalled(Exception):
    def __init__(self, signum: int):
        super().__init__(signum)
        self.signum = signum


def _parse(argv: list[str]) -> argparse.Namespace:
    p = argparse.ArgumentParser(prog="tw test", description="Run the unit suites (tests/<suite>.test.sh), each in its "
                                "environment (tests/unit-envs): the containers at once, then the host suites.")
    p.add_argument("--changed", action="store_true",
                   help="only the suites whose stage-inputs key (of the working tree, and of the image or host "
                   "python3 and git they run on) moved since they last passed")
    p.add_argument("--strict", action="store_true", help="pass -r to tests/run.sh: a suite that skips fails (CI's way)")
    p.add_argument("--allow-skip", action="append", default=[], metavar="SUITE[,…]",
                   help="with --strict: a skip of these suites (SUITE or ENV/SUITE) is allowed, and still listed")
    p.add_argument("-j", type=int, metavar="N", help="suites at once in each environment (default: the host suites "
                   "one at a time, each image at half the CPUs)")
    p.add_argument("suites", nargs="*", metavar="SUITE", help="tests/SUITE.test.sh (default: every suite)")
    a = p.parse_intermixed_args(argv)
    a.allow_skip = [w for v in a.allow_skip for w in v.split(",") if w]
    if a.allow_skip and not a.strict:
        p.error("--allow-skip is for --strict: without it a skip never fails")
    if a.j is not None and a.j < 1:
        p.error(f"-j wants a positive number, got {a.j}")
    return a


def cache_dir() -> Path:
    """${XDG_CACHE_HOME:-$HOME/.cache}/toweros-test: the --changed keys, one file a suite."""
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "toweros-test"


def _stored(suite: str) -> list[str]:
    """The passing keys stored for SUITE, most recent first (up to KEEP); none when unreadable."""
    try:
        return (cache_dir() / suite).read_text().split()[:KEEP]
    except OSError:
        return []


def build_roots(repo: Path) -> list[tuple[Path, str]]:
    """(root, how to name it) of the dirs whose out/ may hold check-neg's build: this checkout, then each of a fork's
    CHECK_NEG_ROOTS (towerdev.local: paths, `~` expanded), named as written."""
    return [(repo, "")] + [(Path(p).expanduser(), p.rstrip("/") + "/") for p in extension.attr("CHECK_NEG_ROOTS", ())]


def _manifest_rev(manifest: Path) -> str | None:
    try:
        for line in manifest.read_text(errors="replace").splitlines():
            if line.startswith("TOWEROS_GIT_REV="):
                return line[len("TOWEROS_GIT_REV="):].strip() or None
    except OSError:
        pass
    return None


def _verdict(text: str, rc: int, names: list[str]) -> tuple[str, set[str], set[str]]:
    """(the last line, the failed suites, the skipped ones) of a tests/run.sh output that exited RC for NAMES. No
    `all passed:` with rc 0 and no `FAILED:` line to name them: every suite failed."""
    lines = text.rstrip("\n").splitlines()
    last = lines[-1] if lines else f"(no output, rc {rc})"
    skipped = set(lines[-2][len(SKIP_LINE):].split()) if len(lines) > 1 and lines[-2].startswith(SKIP_LINE) else set()
    if rc == 0 and last.startswith("all passed:"):
        return last, set(), skipped
    if rc != 0 and last.startswith("FAILED:"):
        return last, (set(last[len("FAILED:"):].split()) & set(names)) or set(names), skipped
    return last, set(names), skipped


def _blocks(text: str, wanted: set[str]) -> list[str]:
    """The `== <suite>` blocks of WANTED in a tests/run.sh output."""
    out, keep = [], False
    for line in text.splitlines():
        if line.startswith("== "):
            keep = line[3:] in wanted
        elif line.startswith((SKIP_LINE, "FAILED:", "all passed:")):
            keep = False
        if keep:
            out.append(line)
    return out


def _host_env() -> dict[str, str]:
    """The host suites' environment: tw's own without the PYTHON* variables tools/tw sets for itself, as CI's host stage
    runs them, and without the git variables of a hook's repository."""
    return {k: v for k, v in clean().items() if not k.startswith("PYTHON")}


def _killpg(pgid: int, sig: int) -> None:
    try:
        os.killpg(pgid, sig)
    except (ProcessLookupError, PermissionError):
        pass


class _Run:
    def __init__(self, repo: Path, args: argparse.Namespace):
        self.repo, self.args = repo, args
        self.allow = set(args.allow_skip)  # SUITE or ENV/SUITE
        self.judge = bool(args.strict and self.allow)  # tw judges the skips itself: -r would fail the allowed ones too
        self.r = ["-r"] if args.strict and not self.judge else []
        self.host_j = args.j or 1
        self.image_j = args.j or max(1, (os.cpu_count() or 1) // 2)
        self.signum = 0
        self.docker: list[subprocess.Popen] = []  # docker clients (and image builds), each its own session's leader
        self.host: list[subprocess.Popen] = []  # the host tests/run.sh, its own process group's leader
        self.names: list[str] = []  # the containers started
        self.began: dict[int, float] = {}  # child pid → when it started (time.monotonic)
        self.ended: dict[int, float] = {}  # child pid → when a wait first saw it done
        self.took: dict[str, float] = {}  # env → seconds its tests/run.sh took
        self.logs = Path(tempfile.mkdtemp(prefix="tw-test."))
        self._snapshot: tuple[bool, str | None] = (False, None)
        self._images: dict[str, tuple[str | None, str]] = {}  # env → _image()'s answer, made once a run
        self._idents: dict[str, str | None] = {}  # env → _ident()'s answer, made once a run

    # ---- signals: the handler only notes one; _check, between steps and in every wait, acts on it
    def on_signal(self, signum: int, _frame) -> None:
        self.signum = self.signum or signum

    def _check(self) -> None:
        if self.signum:
            raise _Signalled(self.signum)

    def _wait(self, procs: list[subprocess.Popen]) -> None:
        while True:
            self._check()
            now = time.monotonic()
            for p in self.docker + self.host:
                if p.pid not in self.ended and p.poll() is not None:
                    self.ended[p.pid] = now
            if all(p.poll() is not None for p in procs):
                return
            time.sleep(POLL)

    def _quiet(self, cmd: list[str], **kw) -> subprocess.CompletedProcess[str]:
        """A short helper command, in its own process group (a Ctrl-C reaches tw alone, which then stops)."""
        kw.setdefault("env", clean())
        try:
            r = subprocess.run(cmd, cwd=self.repo, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                               process_group=0, **kw)
        except OSError as e:
            r = subprocess.CompletedProcess(cmd, 127, "", str(e))
        self._check()
        return r

    def _spawn(self, cmd: list[str], log: Path, host: bool = False, env: dict | None = None) -> subprocess.Popen:
        with open(log, "wb") as f:
            p = subprocess.Popen(cmd, cwd=self.repo, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT,
                                 env=env, restore_signals=True,
                                 **({"process_group": 0} if host else {"start_new_session": True}))
        self.began[p.pid] = time.monotonic()
        (self.host if host else self.docker).append(p)
        return p

    def kill(self, signum: int) -> None:
        """The docker clients' (and builds') sessions get SIGKILL and the host suites' process group SIGNUM, then the
        containers the killed clients left running are removed; the host group gets SIGKILL after GRACE seconds. A
        child already reaped is never signalled (its id may be another process's by now)."""
        for p in self.docker:
            if p.poll() is None:
                _killpg(p.pid, signal.SIGKILL)
        live_host = [p for p in self.host if p.poll() is None]
        for p in live_host:
            _killpg(p.pid, signum)
        for p in self.docker:
            p.wait()
        if self.names:  # a container whose client was killed keeps running: --rm removes it once it is dead
            try:
                subprocess.run(["docker", "rm", "-f", *self.names], stdin=subprocess.DEVNULL, capture_output=True,
                               timeout=60, process_group=0)
            except (OSError, subprocess.TimeoutExpired):
                pass
        end = time.monotonic() + GRACE
        for p in live_host:
            try:
                p.wait(timeout=max(0.0, end - time.monotonic()))
            except subprocess.TimeoutExpired:
                _killpg(p.pid, signal.SIGKILL)
                p.wait()
        shutil.rmtree(self.logs, ignore_errors=True)

    # ---- the working tree's keys
    def _worktree_rev(self) -> str | None:
        """A commit object of the working tree as it is, made once, in a scratch index (a copy of the real one, for its
        stat cache), with fixed metadata so the same tree gives the same commit. None when git cannot make it."""
        done, rev = self._snapshot
        if not done:
            rev = self._make_snapshot()
            self._snapshot = (True, rev)
        return rev

    def _make_snapshot(self) -> str | None:
        git = ["git", "-C", str(self.repo)]
        src = self._quiet(git + ["rev-parse", "--git-path", "index"])
        if src.returncode != 0:
            return None
        with tempfile.TemporaryDirectory(prefix="tw-index.") as d:
            idx = Path(d, "index")
            real = self.repo / src.stdout.strip()  # relative to the repo, or absolute (a linked worktree's)
            if real.is_file():
                shutil.copyfile(real, idx)
            env = dict(clean(), GIT_INDEX_FILE=str(idx))
            if self._quiet(git + ["add", "-A"], env=env).returncode != 0:
                return None
            tree = self._quiet(git + ["write-tree"], env=env)
            if tree.returncode != 0:
                return None
            who = dict(clean(), GIT_AUTHOR_NAME="tw", GIT_AUTHOR_EMAIL="tw@localhost", GIT_AUTHOR_DATE="@0 +0000",
                       GIT_COMMITTER_NAME="tw", GIT_COMMITTER_EMAIL="tw@localhost", GIT_COMMITTER_DATE="@0 +0000")
            c = self._quiet(git + ["-c", "commit.gpgSign=false", "commit-tree", tree.stdout.strip(), "-m",
                                   "tw test: the working tree"], env=who)
            return c.stdout.strip() if c.returncode == 0 else None

    def _hash(self, stage: str, rev: str, extra: list[str] | None = None) -> str | None:
        """`tw stage-inputs hash [EXTRA…] STAGE REV` of this repo, or None when it cannot key."""
        r = self._quiet(["sh", str(self.repo / "tools/tw"), "stage-inputs", "hash", *(extra or []), stage, rev],
                        env=dict(clean(), SI_REPO=str(self.repo)))
        k = r.stdout.strip()
        return k if r.returncode == 0 and re.fullmatch(r"[0-9a-f]{64}", k) else None

    # ---- check-neg's build
    def _check_out(self) -> tuple[Path, str] | None:
        """(the root whose out/ holds it, its id) of the newest build of the working tree's image inputs; None, and one
        stderr line saying why, when there is none."""
        lib = str(self.repo / "rootfs/usr/lib/toweros/lib.sh")
        cands = []  # (root, label, id, rev), this checkout's first
        for root, label in build_roots(self.repo):
            out = root / "out"
            for d in sorted(out.glob("toweros-*")) if out.is_dir() else []:
                rev = _manifest_rev(d / "toweros" / d.name / "manifest")
                if rev and run_ash(lib, "id_cmp", d.name, d.name).returncode == 0:
                    cands.append((root, label, d.name, rev))
        self._check()
        if not cands:
            places = " or ".join(f"{label}out" if label else "out/" for _root, label in build_roots(self.repo))
            print(f"check-neg: no build in {places}: skips", file=sys.stderr)
            return None

        def newest_first(a, b):
            return {">": -1, "<": 1}.get(run_ash(lib, "id_cmp", a[2], b[2]).stdout.strip(), 0)

        cands.sort(key=functools.cmp_to_key(newest_first))  # stable: on an equal id, this checkout's first
        rev = self._worktree_rev()
        tree = self._hash("image", rev) if rev else None
        if tree is None:
            print("check-neg: cannot key the working tree's image inputs (git, tw stage-inputs): skips",
                  file=sys.stderr)
            return None
        keys: dict[str, str | None] = {}
        for root, _label, bid, brev in cands:
            if brev not in keys:
                keys[brev] = self._hash("image", brev)
            if keys[brev] == tree:
                return root, bid
        newest = []  # the newest candidate of each place, this checkout's first (cands is newest first)
        for _root, label in build_roots(self.repo):
            for _r, lab, bid, brev in cands:
                if lab == label:
                    newest.append(f"{label}out/{bid} built from {brev[:7]}")
                    break
        print(f"check-neg: no build of this tree's image inputs (newest {', '.join(newest)}): skips", file=sys.stderr)
        return None

    # ---- --changed
    def _ident(self, env: str) -> str | None:
        """What ENV's suites run on, for their keys' salt, so that a new one reruns them: a container environment's
        image tag (suites.env_image: rt's FROM, bt's Dockerfile sha256[:12], a fork's own) and its docker image id (a
        rebuilt image under the same tag is a new one) with the identities of its ENV_BASES (towerdev.local) in
        parentheses; the host's `python3 --version` and `git --version` (PATH's, which the host suites run). None when
        it cannot be told: the suite is not keyed, and runs."""
        if env not in self._idents:
            self._idents[env] = None  # what a cycle of ENV_BASES finds
            self._idents[env] = self._make_ident(env)
        return self._idents[env]

    def _make_ident(self, env: str) -> str | None:
        if env == "host":
            env_ = _host_env()  # as the host suites run
            said = []
            for tool in ("python3", "git"):
                r = self._quiet([tool, "--version"], env=env_)
                said.append(" ".join((r.stdout or r.stderr).split()) if r.returncode == 0 else f"no {tool}")
            return "host " + ", ".join(said)
        try:
            tag, _ = suites.env_image(self.repo, env)
        except (OSError, ValueError):
            return None
        r = self._quiet(["docker", "image", "inspect", "-f", "{{.Id}}", tag])
        image_id = r.stdout.strip()
        if r.returncode != 0 or not image_id:
            return None  # no image yet (or no docker): the suite runs unkeyed, and keys the next run
        out = f"{env} {tag} {image_id}"
        for b in extension.attr("ENV_BASES", {}).get(env, ()):
            base = self._ident(b)
            if base is None:
                return None
            out += f" ({base})"
        return out

    def _changed(self, names: list[str], envs: dict[str, str],
                 build: tuple[Path, str] | None) -> tuple[dict[str, str], set[str]]:
        """(suite → its key, the suites whose key is the stored one). A key is salted with its environment's
        identity (_ident), so a suite reruns on a new image or interpreter as on a new input."""
        rev = self._worktree_rev()
        if rev is None:
            print("tw: --changed: git cannot snapshot the working tree: every suite runs", file=sys.stderr)
            return {}, set()
        keys, same = {}, set()
        for s in names:
            ident = self._ident(suites.env_of(envs, s))
            if ident is None:
                continue
            extra = ["--salt", f"env {ident}"]
            if s == "check-neg" and build:
                root, bid = build
                extra += ["--salt", bid, "--extra", str(root / "out" / bid / "toweros" / bid / "SHA256SUMS")]
            k = self._hash(f"unit-{s}", rev, extra)
            if k is None:
                continue
            keys[s] = k
            if k in _stored(s):
                same.add(s)
        return keys, same

    def _unmoved(self, keys: dict[str, str], ok: list[str], envs: dict[str, str],
                 build: tuple[Path, str] | None) -> dict[str, str]:
        """KEYS without those of the passed suites (OK) that are another now: the tree was edited during the run, and
        what passed is not what was keyed."""
        (_, rev), self._snapshot = self._snapshot, (False, None)
        if not keys or self._worktree_rev() == rev:
            return keys
        self._idents = {}  # build/Dockerfile names two of them
        now = self._changed([s for s in ok if s in keys], envs, build)[0]
        moved = [s for s in ok if s in keys and now.get(s) != keys[s]]
        if moved:
            print(f"tw: --changed: inputs edited during the run, not recorded as passed: {' '.join(moved)}",
                  file=sys.stderr)
        return {s: k for s, k in keys.items() if s not in moved}

    def _store(self, keys: dict[str, str], clean: list[str]) -> None:
        d = cache_dir()
        for s in clean:
            if s in keys:
                d.mkdir(parents=True, exist_ok=True)
                tmp = d / f".{s}.{os.getpid()}"
                tmp.write_text("".join(k + "\n" for k in ([keys[s]] + [o for o in _stored(s) if o != keys[s]])[:KEEP]))
                os.replace(tmp, d / s)

    # ---- the run
    def _image(self, env: str) -> tuple[str | None, str]:
        """(ENV's image tag, or None; why not): rt pulled and bt built when missing; a fork's built every run (a cache
        hit in seconds), after the images of its ENV_BASES (towerdev.local), which it is built FROM. Made once a run."""
        if env not in self._images:
            self._images[env] = (None, f"no image: {env}'s ENV_BASES lead back to it")  # what a cycle finds
            self._images[env] = self._make_image(env)
        return self._images[env]

    def _make_image(self, env: str) -> tuple[str | None, str]:
        try:
            tag, argv = suites.env_image(self.repo, env)
        except (OSError, ValueError) as e:
            return None, f"no image: {e}"
        for b in extension.attr("ENV_BASES", {}).get(env, ()):  # the images ENV's is built FROM, made first
            base, why = self._image(b)
            if base is None:
                return None, why
        if env in ("rt", "bt") and self._quiet(["docker", "image", "inspect", tag]).returncode == 0:
            return tag, ""
        cmd = ["docker", "build", "-t", tag, *argv] if argv else ["docker", "pull", tag]
        print(f"tw: {' '.join(cmd)}", file=sys.stderr)
        log = self.logs / f"image-{env}.log"
        env_ = {k: v for k, v in os.environ.items() if k != "SOURCE_DATE_EPOCH"} if env == "bt" else None
        p = self._spawn(cmd, log, env=env_)  # bt without SOURCE_DATE_EPOCH, as a CI builds it
        self._wait([p])
        return (tag, "") if p.returncode == 0 else (None, f"`{' '.join(cmd)}` failed (rc {p.returncode}): {log}")

    def _docker_run(self, env: str, tag: str, names: list[str], build: tuple[Path, str] | None) -> subprocess.Popen:
        name = f"tw-test-{os.getpid()}-{env}-{os.urandom(3).hex()}"
        cmd = ["docker", "run", "--rm", "--network", "none", "--name", name]
        hide = []
        if env == "bt":
            cmd += ["--cpu-shares", "512"]
            if build:  # the chosen build alone, at /o
                root, bid = build
                cmd += ["-e", f"TOWEROS_CHECK_OUT=/o/{bid}", "-v", f"{root}/out/{bid}:/o/{bid}:ro"]
                if (root / "cache/inputs" / bid).is_dir():
                    cmd += ["-e", f"TOWEROS_CHECK_INPUTS=/i/{bid}", "-v", f"{root}/cache/inputs:/i:ro"]
            # the checkout's own builds hidden: without TOWEROS_CHECK_OUT check-neg takes the newest of /w/out, a
            # stale one too. An empty dir over it; only over one that is there (docker cannot make a mountpoint in a
            # read-only /w)
            out = self.repo / "out"
            if out.is_dir() or out.is_symlink():
                empty = self.logs / "empty"
                empty.mkdir(exist_ok=True)
                hide = ["-v", f"{empty}:/w/out:ro"]
        cmd += ["-v", f"{self.repo}:/w:ro", *hide, tag,
                "sh", "/w/tests/run.sh", *self.r, "-j", str(self.image_j), *names]
        self.names.append(name)
        return self._spawn(cmd, self.logs / f"{env}.log")

    def go(self, names: list[str], envs: dict[str, str]) -> int:
        plan = {e: [s for s in names if suites.env_of(envs, s) == e] for e in ORDER}
        build = self._check_out() if "check-neg" in plan["bt"] else None
        self._check()
        keys: dict[str, str] = {}
        if self.args.changed:
            keys, same = self._changed(names, envs, build)
            if same:
                print(f"tw: --changed: {len(same)} suite(s) unchanged since they last passed: "
                      f"{' '.join(s for s in names if s in same)}", file=sys.stderr)
            plan = {e: [s for s in ss if s not in same] for e, ss in plan.items()}
        if not any(plan.values()):
            print("all passed")
            shutil.rmtree(self.logs, ignore_errors=True)
            return 0
        results: dict[str, tuple[int | None, str]] = {}  # env → (rc, its output; rc None: why it did not run)
        tags: dict[str, str] = {}
        docker_ok = shutil.which("docker") is not None
        for e in CONTAINER_ENVS:
            if plan[e]:
                tag, why = self._image(e) if docker_ok else (None, "no docker here")
                if tag:
                    tags[e] = tag
                else:
                    results[e] = (None, why)
        if self.args.changed and self._worktree_rev():  # an image made just now keys the suites its absence left unkeyed
            todo = [s for s in names if s not in keys and self._idents.get(suites.env_of(envs, s), 1) is None
                    and any(s in plan[e] for e in plan)]
            if todo:
                self._idents = {e: v for e, v in self._idents.items() if v is not None}
                keys.update(self._changed(todo, envs, build)[0])
        # phase 1: rt and bt at once, then the host suites in the foreground (one at a time, light); phase 2, as soon
        # as rt and bt are done, while the host suites go on: a fork's own environments, never under rt's and bt's load
        host = None
        for phase in PHASES:
            started = [(e, self._docker_run(e, tags[e], plan[e], build)) for e in phase if e in tags]
            self._check()
            if phase == PHASES[0] and plan["host"]:  # without tools/tw's PYTHON*, as CI's host stage runs them
                host = self._spawn(["sh", "tests/run.sh", *self.r, "-j", str(self.host_j), *plan["host"]],
                                   self.logs / "host.log", host=True,
                                   env=_host_env())
            self._wait([p for _, p in started])
            for e, p in started:
                results[e] = (p.returncode, (self.logs / f"{e}.log").read_text(errors="replace"))
                self._time(e, p)
        if host:
            self._wait([host])
            results["host"] = (host.returncode, (self.logs / "host.log").read_text(errors="replace"))
            self._time("host", host)
        return self._report(plan, results, keys, envs, build)

    def _time(self, env: str, p: subprocess.Popen) -> None:
        self.took[env] = self.ended.get(p.pid, time.monotonic()) - self.began[p.pid]

    def _report(self, plan: dict[str, list[str]], results: dict[str, tuple[int | None, str]],
                keys: dict[str, str], envs: dict[str, str], build: tuple[Path, str] | None) -> int:
        failed, ok, shown, skips = [], [], [], []
        for e in ORDER:
            if not plan[e]:
                continue
            rc, text = results[e]
            if rc is None:
                last, bad, skipped = text, set(plan[e]), set()
            else:
                last, bad, skipped = _verdict(text, rc, plan[e])
            sk = [s for s in plan[e] if s in skipped]
            if self.judge:  # a skip is a failure unless it is allowed
                bad = bad | {s for s in sk if s not in self.allow and f"{e}/{s}" not in self.allow}
            took = f" ({self.took[e]:.0f} s)" if e in self.took else ""
            print(f"== {e}: {last}" + (f" (skipped: {', '.join(sk)})" if sk else "") + took)
            skips += [f"{e}/{s}" for s in sk]
            failed += [f"{e}/{s}" for s in plan[e] if s in bad]
            ok += [s for s in plan[e] if s not in bad and s not in skipped]
            if bad:
                blocks = _blocks(text, bad) if rc is not None else []
                shown += blocks or text.rstrip("\n").splitlines()[-20:]
        self._store(self._unmoved(keys, ok, envs, build), ok)
        if not failed:
            print("all passed" + (f" (skipped: {', '.join(skips)})" if skips else ""))
            shutil.rmtree(self.logs, ignore_errors=True)
            return 0
        print("FAILED: " + " ".join(failed))
        for line in shown:
            print(line)
        print(f"logs: {self.logs}")
        return 1


def main(argv: list[str]) -> int:
    args = _parse(argv)  # SystemExit(2) on a usage error
    try:
        envs = suites.load_envs(REPO)
    except (OSError, ValueError) as e:
        print(f"tw: {e}", file=sys.stderr)
        return 2
    known = suites.all_suites(REPO)
    names = list(dict.fromkeys(args.suites)) or known
    missing = [s for s in names if s not in known]
    if missing:
        print(f"tw: no such suite: {' '.join(missing)} (no tests/<suite>.test.sh)", file=sys.stderr)
        return 2
    for a in args.allow_skip:
        env, _, name = a.rpartition("/")
        if name not in known or (env and env != suites.env_of(envs, name)):
            print(f"tw: --allow-skip {a}: no such suite" + (f" in {env}" if env else ""), file=sys.stderr)
            return 2
    run = _Run(REPO, args)
    old = {s: signal.signal(s, run.on_signal) for s in (signal.SIGINT, signal.SIGTERM)}
    try:
        rc = run.go(names, envs)
    except _Signalled as e:
        run.kill(e.signum)
        print(f"tw: {signal.Signals(e.signum).name}: every suite stopped", file=sys.stderr)
        return 128 + e.signum
    finally:
        for s, h in old.items():
            signal.signal(s, h)
    return 128 + run.signum if run.signum else rc
