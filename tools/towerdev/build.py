"""tw build [--site NAME] [--inputs-from <id> | --fetch] [--local]: the host driver of the towerOS image build
(design §2), which build.sh runs. On any x86_64 Docker box with git, the standard library only. --site NAME (default
TOWEROS_SITE, else a fork's DEFAULT_SITE, else example) is the site image.sh builds generation 1's layer from, beside
the generic base: sites/NAME/ (R171, R174); every container gets it as TOWEROS_SITE. It replaced an sh original: the
CLI, the knobs, the containers, the tag rules, the log and the exit codes are its. --local (R170) is accepted and
changes nothing: the build is local only (R175).
Steps:
  preflight (§2.1): clean tree, the site, none of its files ignored or hidden by git (but for JUNK), and its
    system.conf (validated as layer-build validates it, common.sh's site_validate)
  builder image (§2.3): built from build/ (no attestation), its packages held to build/builder.lock (lock_check:
    refused when one that writes the image drifted, unless TOWEROS_BUILDER_DRIFT=warn; nothing tagged or fetched)
  id allocation (§2.2): the next toweros-YYYYMMDD.N (UTC, from SOURCE_DATE_EPOCH), above every build tag of this
    clone, and neither out/<id> nor cache/inputs/<id> there yet, whose annotated tag is made here and pushed nowhere;
    then a `git archive` snapshot of that tag, the only tree any container sees
  fetch (§2.4: the snapshot's `tools/tw fetch`, fetch.py; skipped automatically when the newest earlier inputs equal
    what a fetch would start from, else started from their unchanged apks, unless --fetch: build/reuse.sh, R104,
    R191) → image (§2.5, with the commit's committer time as TOWEROS_COMMIT_EPOCH) → check (§5.2) containers
The tree must be committed, not pushed. Nothing is deleted but the check's stick: out/<id>/ is the build,
`build/provision.sh` writes a stick from it (with the seed `build/seed.sh` makes), and its toweros/<id>/ is what
tower-update installs from the host's hdd/backups/toweros/; out/<id>/stick.img, the image stage's stick with no seed
that the check stage reads, is removed once that stage passes (R197). The version dir is written as
out/<id>/unchecked/<id>/ (the containers see it at /out/toweros/<id>/) and becomes out/<id>/toweros/<id>/ when the check
stage has passed: whatever ends the build before (a SIGKILL, a crash of the box), no unchecked one is where
provision.sh, tw deploy and a copy by hand take it from. One that did not pass (the image or the check stage failed,
docker could not be started, or a signal, a closed terminal's HUP among them, stopped either) is quarantined too: its
SHA256SUMS becomes SHA256SUMS.failed, so that no provision.sh and no tower-update takes a copy of it (both want exactly
the seven files, SHA256SUMS verified); its tag and the rest of out/<id>/ stay.
Every build is the release profile: R5's compression levels, TOWEROS_PROFILE=release in the manifest (§2.11, R162).
The site's facts are build/common.sh's, called through shell.run_ash: Python reads no system.conf.
Exit: 0 built; 2 the usage (nothing run); 1 anything else; 128+N stopped by signal N (INT, TERM, or HUP unless it was
ignored on entry: nohup), once the stage that runs has ended.
Everything printed goes to out/<id>/build.log too: the first process runs the build as its child, under a tee, with
TOWEROS_LOG naming the log (out/.build.*, moved to out/<id>/build.log once the id exists; a build refused before
allocation leaves no log). Environment (tests and other hosts):
  SOURCE_DATE_EPOCH  the build instant (default: now)        TOWEROS_DRY_RUN=1  stop after the snapshot, no docker
  TOWEROS_ARCH       overrides `uname -m` (must be x86_64)   TOWEROS_SITE  the site (default: DEFAULT_SITE, else example)
  TOWEROS_BUILDER_DRIFT  refuse (default) or warn: a builder whose packages that write the image are not
                     build/builder.lock's builds anyway, the drift in the manifest's # builder line (§2.3)
"""

import hashlib
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from fnmatch import fnmatchcase
from pathlib import Path

from . import extension
from .shell import run_ash

USAGE = "usage: build.sh [--site NAME] [--inputs-from <id> | --fetch] [--local]"
ID = re.compile(r"toweros-([0-9]{8})\.([0-9]+)")  # common.sh's ID_BRE; id_key is its sort_ids
SITE_NAME = re.compile(r"[a-z0-9][a-z0-9_-]*")
# what may lie ignored in a site's directory without a word: gen.sh's gen_site_copy's names (macOS's, a cut tower-config
# edit's), Windows's, and editors' backups, swaps and locks
JUNK = ("._*", ".DS_Store", "*.tower-config.tmp", "Thumbs.db", "desktop.ini", "*~", ".*.sw[a-p]", ".#*", "#*#")
NETWORK_NONE = ["--network", "none", "--memory", "2g", "--memory-swap", "2g"]


class Fail(Exception):
    """common.sh's die / die_rc: `build: ERROR: MSG` on stderr, exit RC. A Usage prints the usage instead."""

    def __init__(self, msg: str, rc: int = 1):
        super().__init__(msg)
        self.rc = rc

    def report(self) -> None:
        print(f"build: ERROR: {self}", file=sys.stderr, flush=True)


class Usage(Fail):
    def __init__(self):
        super().__init__(USAGE, 2)

    def report(self) -> None:
        print(USAGE, file=sys.stderr, flush=True)


class Interrupted(BaseException):
    """SIGINT, SIGTERM or SIGHUP: the build stops once the command it waits on has ended (the snapshot is removed)."""

    def __init__(self, signum: int):
        super().__init__(signum)
        self.rc = 128 + signum


def log(msg: str) -> None:
    print(msg, flush=True)


def id_key(bid: str) -> tuple[str, int, str]:
    """sort_ids's order (date, then N, numerically) of a build id, the whole id last as sort's own tie-break."""
    m = ID.fullmatch(bid)
    return (m.group(1), int(m.group(2)), bid) if m else ("", -1, bid)


def builder_image(dockerfile: Path) -> str:
    """toweros-builder at the sha256[:12] of DOCKERFILE (build/Dockerfile): tw build's and tw test's bt image, so a
    changed Dockerfile is a new tag. OSError when it cannot be read."""
    return f"toweros-builder:{hashlib.sha256(Path(dockerfile).read_bytes()).hexdigest()[:12]}"


def attestation_off(env: dict[str, str]) -> list[str]:
    """`--provenance=false --sbom=false` when `docker build` is BuildKit's (the buildx plugin answers `docker buildx
    version` and DOCKER_BUILDKIT is not 0): its provenance and SBOM attestations carry their build time, one new image
    id per build of one recipe in the containerd image store. The legacy builder writes none and refuses both flags."""
    if env.get("DOCKER_BUILDKIT") == "0" or call(["docker", "buildx", "version"], stdout=subprocess.DEVNULL,
                                                  stderr=subprocess.DEVNULL, env=env).returncode:
        return []
    return ["--provenance=false", "--sbom=false"]


def _rc(code: int) -> int:
    return 128 - code if code < 0 else code  # a child killed by signal N: the shell's 128+N


# ---------------------------------------------------------------- commands
# A signal that arrives while a command runs waits for it: the command (docker run, git tag) got the terminal's
# signal too and ends on its own; the build then stops through its own cleanup.
_running = False
_pending: int | None = None


def _handle(handler) -> None:
    """HANDLER for the signals that stop a build: INT, TERM and HUP (the terminal went away), but for a HUP that is
    ignored already (nohup), which this process and its children go on ignoring."""
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        if s != signal.SIGHUP or signal.getsignal(s) != signal.SIG_IGN:
            signal.signal(s, handler)


def _stop(signum: int) -> None:
    """Interrupted, and no signal after it, so that the cleanup runs to its end: a closed terminal sends several HUPs
    (the kernel's, the one _tee passes on, the shell's as it exits)."""
    _handle(signal.SIG_IGN)
    raise Interrupted(signum)


def _on_signal(signum: int, _frame) -> None:
    global _pending
    if _running:
        _pending = signum
        return
    _stop(signum)


def call(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    """subprocess.run(CMD) with stdout and stderr inherited unless KW says; never raises on a non-zero exit."""
    global _running, _pending
    sys.stdout.flush()
    _running = True
    try:
        r = subprocess.run(cmd, check=False, **kw)
    finally:
        _running = False
    if _pending is not None:
        signum, _pending = _pending, None
        _stop(signum)
    return r


def output(cmd: list[str], **kw) -> tuple[int, str]:
    """(rc, stdout without its trailing newlines, as $(…) gives it); stderr inherited unless KW says."""
    r = call(cmd, stdout=subprocess.PIPE, **kw)
    return _rc(r.returncode), r.stdout.decode("utf-8", "surrogateescape").rstrip("\n")


def ash(lib: str, fn: str, *args: str, cwd: Path, quiet: bool = False) -> subprocess.CompletedProcess:
    """run_ash(LIB, FN, ARGS…) as the sh original called the function: its stderr goes straight to the build's, and
    so does its stdout (both in the order written; the result's .stdout is None), unless QUIET: then its stdout is
    captured, returned and printed nowhere, as `$(FN …)` was."""
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        return run_ash(lib, fn, *args, cwd=str(cwd), stdout=subprocess.PIPE if quiet else None, stderr=None)
    except UnicodeDecodeError:
        raise Fail(f"{lib}'s {fn} printed a line that is not UTF-8") from None


def _rm_rf(p: Path) -> None:
    try:
        if p.is_dir() and not p.is_symlink():
            shutil.rmtree(p, ignore_errors=True)
        else:
            p.unlink()
    except OSError:
        pass


# ---------------------------------------------------------------- the build
class Build:
    def __init__(self, root: Path, argv: list[str]):
        self.root = root
        self.common = str(root / "build/common.sh")
        self.inputs_from, self.force_fetch = "", False
        self.site = os.environ.get("TOWEROS_SITE") or extension.attr("DEFAULT_SITE", "example")
        args = list(argv)
        while args:
            a = args.pop(0)
            if a in ("--site", "--inputs-from"):
                if not args:
                    raise Usage()
                if a == "--site":
                    self.site = args.pop(0)
                else:
                    self.inputs_from = args.pop(0)
            elif a == "--local":  # R175: the only mode; accepted, and it changes nothing
                pass
            elif a == "--fetch":
                self.force_fetch = True
            else:
                raise Usage()
        if self.inputs_from and not ID.fullmatch(self.inputs_from):
            raise Fail(f"--inputs-from: '{self.inputs_from}' is not a build id")
        if self.inputs_from and self.force_fetch:
            raise Usage()

    def git(self, *args: str, **kw) -> subprocess.CompletedProcess:
        return call(["git", *args], cwd=self.root, **kw)

    def run(self) -> int:
        self.preflight()
        dry = os.environ.get("TOWEROS_DRY_RUN", "0") == "1"
        if not dry:
            self.builder()
        bid = self.allocate()
        w = self.snapshot(bid)
        if dry:
            log("build: dry run: stopping before docker")
            return 0
        try:
            return self.stages(bid, w)
        finally:
            shutil.rmtree(self.root / w, ignore_errors=True)

    # ---------------------------------------------------------------- preflight (§2.1)
    def preflight(self) -> None:
        frm = f" --inputs-from {self.inputs_from}" if self.inputs_from else ""
        log(f"build: start {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} on {socket.gethostname()}{frm}")
        arch = os.environ.get("TOWEROS_ARCH") or os.uname().machine
        if arch != "x86_64":
            raise Fail(f"the build host is {arch}: the image stages run x86_64 apk install scripts and beszel-agent, "
                       "so they need an x86_64 Docker box")

        r = self.git("rev-parse", "--git-dir", stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                     env=dict(os.environ, LC_ALL="C"))
        if r.returncode:
            why = r.stderr.decode("utf-8", "surrogateescape").strip()
            if "not a git repository (or any" in why:  # no .git here nor above
                why = why.split("\n")[0]
                raise Fail(f"git reads no repository here ({why}): the build is of a commit, which a downloaded "
                           "archive lacks: use git clone")
            log(why)  # another user's checkout (safe.directory), a worktree whose repository is gone: git says the cure
            raise Fail("git cannot read this repository (its lines above)")
        if (self.git("diff", "--quiet").returncode or self.git("diff", "--cached", "--quiet").returncode
                or output(["git", "status", "--porcelain"], cwd=self.root)[1]):
            sys.stderr.flush()
            self.git("status", "--short", stdout=2)
            raise Fail("dirty tree: commit first: the build is of the committed tree")
        rc, self.rev = output(["git", "rev-parse", "HEAD"], cwd=self.root)
        if rc:
            raise Fail("git rev-parse HEAD failed")
        log(f"build: rev {self.rev}")
        # the commit's committer time: every mtime of the base is clamped to it (image.sh step 14, R191)
        rc, self.commit_epoch = output(["git", "show", "-s", "--format=%ct", self.rev], cwd=self.root)
        if rc or not self.commit_epoch.isdigit():
            raise Fail(f"cannot read the committer time of {self.rev}")
        self.drift = os.environ.get("TOWEROS_BUILDER_DRIFT") or "refuse"
        if self.drift not in ("refuse", "warn"):
            raise Fail(f"TOWEROS_BUILDER_DRIFT={self.drift}: it is refuse (the default) or warn")

        # the site (R171): a plain name with a system.conf in the committed tree
        site = self.site
        if not SITE_NAME.fullmatch(site):
            raise Fail(f"--site '{site}' is not a site name ([a-z0-9][a-z0-9_-]*)")
        sitedir = self.root / "sites" / site
        if not (sitedir / "system.conf").is_file():
            raise Fail(f"no sites/{site}/system.conf: --site names a directory of sites/")
        os.environ["TOWEROS_SITE"] = site
        log(f"build: site {site}")
        # what the dirty-tree test does not see and git archive would leave out with no word: a site's file that an
        # ignore rule (the user's own too) or status.showUntrackedFiles hides, but for JUNK
        rc, hidden = output(["git", "status", "--porcelain", "--untracked-files=all", "--ignored", "--",
                             f"sites/{site}"], cwd=self.root)
        if rc:
            raise Fail(f"git status of sites/{site} failed")
        lines = [x for x in hidden.split("\n") if x and not _is_junk(x[3:].strip('"'))]
        if lines:
            log("\n".join(lines))
            raise Fail(f"sites/{site} holds files git ignores or hides (the lines above), which the build of the "
                       "committed tree would leave out: move away what the site does not need, and commit what it does "
                       "(git add -f)")
        # its system.conf and its files' names, judged here as layer-build (image.sh step 12) would judge them, with the
        # same lines: a refusal costs no id, no fetch and no base build
        if ash(self.common, "site_validate", str(sitedir), str(self.root), cwd=self.root).returncode:
            raise Fail(f"sites/{site} is refused (the lines above): nothing was tagged, fetched or built")
        log(f"build: sites/{site}/system.conf validates")

        if self.inputs_from:
            # the inputs of an earlier build, on this box only; a copy that fails is left for the operator to look at
            frm, old = self.inputs_from, self.root / "cache/inputs" / self.inputs_from
            if not old.is_dir():
                raise Fail(f"no cache/inputs/{frm} on this box (inputs stay on the box that built them): build without "
                           "--inputs-from, or --fetch")
            if call(["sha256sum", "-c", "inputs.list"], cwd=old, stdout=subprocess.DEVNULL).returncode:
                raise Fail(f"cache/inputs/{frm} fails its inputs.list")
            if not (old / "repo").is_dir() or not _nonempty(old / "inputs.date"):
                raise Fail(f"cache/inputs/{frm} has no repo/ or inputs.date")

    # ---------------------------------------------------------------- id allocation (§2.2)
    def local_tags(self, pattern: str) -> str:
        """The build tags taken, as git prints them: those of this clone."""
        rc, out = output(["git", "for-each-ref", "--format=%(refname)", pattern], cwd=self.root)
        if rc:
            raise Fail("git for-each-ref failed")
        return out

    @staticmethod
    def ids_only(text: str) -> list[str]:
        return [t for t in (line.rsplit("refs/tags/", 1)[-1] for line in text.split("\n")) if ID.fullmatch(t)]

    def allocate(self) -> str:
        sde = os.environ.get("SOURCE_DATE_EPOCH") or str(int(time.time()))
        os.environ["SOURCE_DATE_EPOCH"] = sde
        try:
            when = datetime.fromtimestamp(int(sde), timezone.utc) if re.fullmatch(r"-?[0-9]+", sde) else None
        except (OverflowError, OSError, ValueError):
            when = None
        if when is None:
            raise Fail(f"bad SOURCE_DATE_EPOCH '{sde}'")
        self.sde, date = sde, when.strftime("%Y%m%d")
        log(f"build: date {when.strftime('%Y-%m-%dT%H:%M:%SZ')}")
        if int(sde) < int(self.commit_epoch):
            log(f"build: WARNING: the build's time is before the commit's ({self.commit_epoch}): is this box's clock "
                "behind? The files the build writes carry the clock's time, below the commit's, and the clamp leaves "
                "them (image.sh step 14): this build will not reproduce")

        taken = self.ids_only(self.local_tags(f"refs/tags/toweros-{date}.*"))
        n = max((int(t.rsplit(".", 1)[1]) for t in taken), default=0) + 1
        bid = f"toweros-{date}.{n}"
        newest = max(self.ids_only(self.local_tags("refs/tags/toweros-*")), key=id_key, default=None)
        if newest and id_key(bid) <= id_key(newest):
            raise Fail(f"{bid} sorts below the newest build tag {newest} (is this box's clock behind?): sd-boot "
                       "would never boot it (R30)")
        # new to this clone's tags, but out/ and cache/inputs/ may hold it (another clone's build sharing them, or a
        # leftover): the build would write into it, and the fetch would empty it
        for where in ("out", "cache/inputs"):
            if os.path.lexists(self.root / where / bid):
                raise Fail(f"{where}/{bid} already exists, though no tag of this clone is {bid} (another clone's "
                           "build, or a leftover): move it away, then build again")
        # above every tag of this clone, so new: made, never forced
        if self.git("tag", "-a", bid, "-m", f"build {bid}", self.rev, stdout=subprocess.DEVNULL).returncode:
            raise Fail(f"git tag {bid} failed")
        log(f"build: id {bid}")

        # the log now belongs to the id
        try:
            (self.root / "out" / bid).mkdir(parents=True)
        except OSError:
            raise Fail(f"cannot create out/{bid}") from None
        try:
            shutil.move(os.environ["TOWEROS_LOG"], self.root / "out" / bid / "build.log")
        except (OSError, KeyError):
            raise Fail(f"cannot move the log to out/{bid}/build.log") from None
        return bid

    # ---------------------------------------------------------------- snapshot (§2.2)
    def snapshot(self, bid: str) -> str:
        """out/.w.XXXXXXXX (relative to the root, as logged) holding src/, `git archive` of the tag."""
        try:
            w = os.path.relpath(tempfile.mkdtemp(prefix=".w.", dir=self.root / "out"), self.root)
        except OSError:
            raise Fail("mktemp failed") from None
        try:
            (self.root / w / "src").mkdir()
        except OSError:
            raise Fail(f"mkdir {w}/src failed") from None
        tar = f"{w}/src.tar"
        if self.git("archive", "--format=tar", "-o", tar, bid).returncode:
            raise Fail(f"git archive {bid} failed")
        if call(["tar", "-x", "-C", f"{w}/src", "-f", tar], cwd=self.root).returncode:
            raise Fail("unpacking the snapshot failed")
        (self.root / tar).unlink(missing_ok=True)
        log(f"build: snapshot {w}")
        return w

    # ---------------------------------------------------------------- builder image (§2.3)
    def builder(self) -> None:
        """toweros-builder from the checkout's build/ (the tree is clean: the snapshot's is the same), and its packages
        held to build/builder.lock (common.sh's lock_check, R191) before an id is tagged or an input fetched: a refused
        builder costs no id and no fetch. Built without SOURCE_DATE_EPOCH (BuildKit would stamp the image with it, one
        new image id per build, 2026-10-13) and without the attestations (attestation_off)."""
        try:
            tag = builder_image(self.root / "build/Dockerfile")
        except OSError:
            raise Fail("cannot read build/Dockerfile") from None
        log(f"build: builder {tag}")
        env = {k: v for k, v in os.environ.items() if k != "SOURCE_DATE_EPOCH"}
        if call(["docker", "build", "-q", *attestation_off(env), "-t", tag, str(self.root / "build")],
                stdout=subprocess.DEVNULL, env=env).returncode:
            raise Fail(f"docker build of {tag} failed: nothing was tagged or fetched")
        rc, img = output(["docker", "image", "inspect", "-f", "{{.Id}}", tag])
        if rc:
            raise Fail(f"docker image inspect {tag} failed")
        if call(["docker", "run", "--rm", *NETWORK_NONE, "-e", f"TOWEROS_BUILDER_DRIFT={self.drift}",
                 "-v", f"{self.root / 'build'}:/src/build:ro", tag,
                 "sh", "-c", '. /src/build/common.sh && lock_check /src/build/builder.lock', "lock_check"]).returncode:
            raise Fail("the builder's packages are not build/builder.lock's (the lines above): nothing was tagged or "
                       "fetched")
        self.builder_tag, self.builder_id = tag, img

    # ---------------------------------------------------------------- the containers
    def stages(self, bid: str, w: str) -> int:
        root, src = self.root, self.root / w / "src"
        builder, img = self.builder_tag, self.builder_id

        out, cache = root / "out" / bid, root / "cache/inputs" / bid

        def stage(opts: list[str], *script: str) -> bool:
            return call(["docker", "run", "--rm", *opts, "-e", f"TOWEROS_ID={bid}", "-e", f"TOWEROS_GIT_REV={self.rev}",
                         "-e", f"SOURCE_DATE_EPOCH={self.sde}", "-e", f"TOWEROS_SITE={self.site}",
                         "-e", f"HOST_UID={os.getuid()}", "-e", f"HOST_GID={os.getgid()}", "-v", f"{src}:/src:ro",
                         builder, "sh", *script]).returncode == 0

        # fetch (§2.4)
        try:
            (root / "cache/inputs").mkdir(parents=True, exist_ok=True)
        except OSError:
            raise Fail("cannot create cache/inputs") from None
        # automatic reuse (R104): with neither --inputs-from nor --fetch, reuse.sh picks the newest earlier inputs (of
        # an id below this one) when a fetch would change nothing; the build then goes exactly as --inputs-from <id>.
        # When a fetch would, the fetch starts from those inputs' apks (R191, reuse.from): their repo/ hard-linked as
        # prev/ and their inputs.list as prev/inputs.list, whose apks the fetch keeps where the list names them, the new
        # index gives the same checksum and size and their bytes still have the list's sha256; it downloads every
        # [fetch] (a few MB). --fetch reuses nothing
        frm, prev = self.inputs_from, ""
        if frm:
            pass
        elif self.force_fetch:
            log("build: inputs: fetching: --fetch")
        else:
            env = dict(os.environ, TOWEROS_CACHE=str(root / "cache/inputs"))
            if call(["sh", str(src / "build/reuse.sh"), str(src), str(root / w), bid], env=env).returncode:
                raise Fail("the reuse check failed")
            try:
                frm = (root / w / "reuse.id").read_text().rstrip("\n")
                prev = "" if frm else (root / w / "reuse.from").read_text().rstrip("\n")
            except OSError:
                frm = prev = ""
        if frm:
            log(f"build: inputs from {frm} (repo/, inputs.date and inputs.key hard-linked)")
            old = root / "cache/inputs" / frm
            _rm_rf(cache)
            try:
                (cache / "upstream").mkdir(parents=True, exist_ok=True)
            except OSError:
                raise Fail(f"cannot create {cache}") from None
            if call(["cp", "-al", str(old / "repo"), str(cache / "repo")]).returncode:
                raise Fail("cp -al repo failed")
            if call(["cp", "-l", str(old / "inputs.date"), str(cache / "inputs.date")]).returncode:
                raise Fail("cp -l inputs.date failed")
            if (old / "inputs.key").exists() and \
                    call(["cp", "-l", str(old / "inputs.key"), str(cache / "inputs.key")]).returncode:
                raise Fail("cp -l inputs.key failed")
            # the [fetch]es by sha256 (R171); a pre-R171 upstream/<name>-<version>/ is not carried over
            if (old / "upstream/fetch").is_dir() and \
                    call(["cp", "-al", str(old / "upstream/fetch"), str(cache / "upstream") + "/"]).returncode:
                raise Fail("cp -al upstream/fetch failed")
            # the fetch keeps a file that still has its pinned sha256 (verified), fetches every other pin
            if not stage(["-v", f"{cache}:/inputs"], "/src/tools/tw", "fetch", "--upstream-only", bid):
                raise Fail("fetch (upstream) failed")
        else:
            for attempt in (1, 2):
                _rm_rf(cache)
                try:
                    cache.mkdir(parents=True, exist_ok=True)
                except OSError:
                    raise Fail(f"cannot create {cache}") from None
                if prev:
                    pv = root / "cache/inputs" / prev
                    if call(["cp", "-al", str(pv / "repo"), str(cache / "prev")]).returncode:
                        raise Fail("cp -al repo failed")
                    if call(["cp", "-l", str(pv / "inputs.list"), str(cache / "prev/inputs.list")]).returncode:
                        raise Fail("cp -l inputs.list failed")
                if stage(["-v", f"{cache}:/inputs"], "/src/tools/tw", "fetch", bid):
                    break
                if attempt == 2:
                    raise Fail("fetch failed twice")
                # the retry downloads every file: a reused one cannot fail it a second time
                log("build: fetch failed; retrying once in a fresh container" + (", with nothing reused" if prev else ""))
                prev = ""

        # image (§2.5) and check (§5.2), the version dir under unchecked/ until both have passed (/out/toweros is that
        # directory in the containers); a build that does not pass both is quarantined there
        unchecked, checked = out / "unchecked", out / "toweros"
        try:
            unchecked.mkdir()
            checked.mkdir()  # the mount's place, which docker cannot make in the check's read-only /out
        except OSError as e:
            raise Fail(f"cannot create {e.filename}") from None
        what = "image"
        try:
            if not stage([*NETWORK_NONE, "-e", f"TOWEROS_BUILDER_TAG={builder}", "-e", f"TOWEROS_BUILDER_IMAGE={img}",
                          "-e", f"TOWEROS_BUILDER_DRIFT={self.drift}",
                          "-e", f"TOWEROS_INPUTS_FROM={frm}", "-e", f"TOWEROS_COMMIT_EPOCH={self.commit_epoch}",
                          "-v", f"{cache}:/inputs:ro", "-v", f"{out}:/out", "-v", f"{unchecked}:/out/toweros"],
                         "/src/build/image.sh"):
                raise Fail("image stage failed")
            what = "check"
            if not stage([*NETWORK_NONE, "-v", f"{cache}:/inputs:ro", "-v", f"{out}:/out:ro",
                          "-v", f"{unchecked}:/out/toweros:ro"], "/src/build/check.sh", bid):
                raise Fail(f"check stage failed: out/{bid} is not a good build")
        except BaseException as e:  # a Fail, an OSError (docker could not be started), a signal: whatever it is
            self.quarantine(bid, builder, f"interrupted (signal {e.rc - 128}) in the {what} stage"
                            if isinstance(e, Interrupted) else f"{what} stage failed")
            raise
        os.rename(unchecked / bid, checked / bid)
        unchecked.rmdir()

        # image.sh's stick (step 16), which the check's class 12 read: nothing reads it after (provision.sh makes the
        # sticks), so a build that passed keeps none (R197); one that failed keeps it with the rest of out/<id>/
        try:
            (out / "stick.img").unlink(missing_ok=True)
        except OSError as e:
            log(f"build: cannot remove out/{bid}/stick.img ({e.strerror}): remove it by hand, never flash it")
        log(f"build: out/{bid} is the build; a stick from it: the seed once, `sh build/seed.sh DIR`, then "
            f"`sh build/provision.sh --seed DIR -o stick.img {bid}`")
        log(f"build: done {bid}")
        return 0

    def quarantine(self, bid: str, builder: str, why: str) -> None:
        """out/<bid>/unchecked/<bid>/SHA256SUMS → SHA256SUMS.failed, once the image stage has written it (its step 15):
        every provision.sh and tower-update then refuse a copy of the version dir, which must hold exactly the seven
        files with SHA256SUMS verified. Nothing else changes. The containers run as root and image.sh's EXIT trap gives
        /out to HOST_UID (common.sh's own_outputs), so the host renames it; a container killed before its trap leaves
        the dir root's, and then the builder renames it, as root. A rename that fails both ways is one line saying so."""
        rel = f"out/{bid}/unchecked/{bid}"
        v = self.root / rel
        if not os.path.isfile(v / "SHA256SUMS"):
            return  # no version dir a provision.sh or a tower-update would take
        try:
            os.rename(v / "SHA256SUMS", v / "SHA256SUMS.failed")
        except PermissionError:
            o = f"/out/unchecked/{bid}"
            try:
                ok = call(["docker", "run", "--rm", "--network", "none", "-v", f"{self.root / 'out' / bid}:/out",
                           builder, "mv", "--", f"{o}/SHA256SUMS", f"{o}/SHA256SUMS.failed"],
                          stdout=subprocess.DEVNULL).returncode == 0
            except OSError:
                ok = False
            if not ok:
                log(f"build: cannot quarantine {rel}/: rename its SHA256SUMS to SHA256SUMS.failed by hand")
                return
        except OSError as e:
            log(f"build: cannot quarantine {rel}/ ({e.strerror}): rename its SHA256SUMS to SHA256SUMS.failed by hand")
            return
        log(f"build: quarantined {rel}/: {why}: its SHA256SUMS is SHA256SUMS.failed, which provision.sh and "
            "tower-update refuse")


def _is_junk(path: str) -> bool:
    """A file of a site that nobody means to build (JUNK, by its name, or under a __pycache__)."""
    *dirs, name = path.split("/")
    return "__pycache__" in dirs or any(fnmatchcase(name, j) for j in JUNK)


def _nonempty(p: Path) -> bool:
    """[ -s P ]"""
    try:
        return p.stat().st_size > 0
    except OSError:
        return False


def run(argv: list[str], root: Path | None = None) -> int:
    """The build itself, its log at TOWEROS_LOG: no tee, no signal handlers (tests call it in-process)."""
    root = Path(root) if root else Path(os.path.abspath(__file__)).parents[2]
    os.chdir(root)
    try:
        return Build(root, argv).run()
    except Fail as e:
        e.report()
        return e.rc
    except OSError as e:  # a file the build reads or writes: one line, no traceback
        Fail(str(e)).report()
        return 1


# ---------------------------------------------------------------- the log wrapper
def _tee(root: Path, argv: list[str]) -> int:
    """Runs the build as a child under a tee, so that everything (containers included) lands in the log: stdout and
    stderr, merged, to this stdout and to out/.build.*, which the child moves to out/<id>/build.log; a log the child
    did not move (a build refused before its id) is removed. The child's exit code."""
    try:
        (root / "out").mkdir(parents=True, exist_ok=True)
    except OSError:
        Fail(f"cannot create {root}/out").report()
        return 1
    try:
        fd, logpath = tempfile.mkstemp(prefix=".build.", dir=root / "out")
    except OSError:
        Fail("mktemp failed").report()
        return 1
    env = dict(os.environ, TOWEROS_LOG=logpath, PYTHONPATH=str(root / "tools"))
    out = sys.stdout.buffer
    # installed before the child starts, so no signal finds this process without them. The child gets the
    # terminal's INT itself and stops cleanly, so INT is caught and dropped here (a handler, not SIG_IGN: the child
    # starts with the default disposition); a TERM or a HUP sent here is passed on, at once if it came before the
    # child (a closed terminal's HUP reaches the child itself too: _stop)
    child: list[subprocess.Popen] = []
    early: list[int] = []

    def relay(signum: int, _frame) -> None:
        if signum != signal.SIGINT:
            if child:
                child[0].send_signal(signum)
            else:
                early.append(signum)

    _handle(relay)
    with os.fdopen(fd, "ab", buffering=0) as lf:
        p = subprocess.Popen([sys.executable, "-m", "towerdev", "build", *argv], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, env=env, cwd=root)
        child.append(p)
        if early:
            p.send_signal(early[0])
        while chunk := os.read(p.stdout.fileno(), 65536):
            lf.write(chunk)
            if out is not None:
                try:
                    out.write(chunk)
                    out.flush()
                except OSError:  # this stdout is gone (a closed terminal); the log still gets everything
                    out = None
                    os.dup2(os.open(os.devnull, os.O_WRONLY), 1)  # what it holds yet: a failed flush at exit is rc 120
        rc = _rc(p.wait())
    try:
        os.unlink(logpath)
    except FileNotFoundError:
        pass
    return rc


def main(argv: list[str]) -> int:
    root = Path(os.path.abspath(__file__)).parents[2]
    if not os.environ.get("TOWEROS_LOG"):
        return _tee(root, argv)
    sys.stdout.reconfigure(line_buffering=True, errors="surrogateescape")
    sys.stderr.reconfigure(errors="surrogateescape")
    _handle(_on_signal)
    try:
        return run(argv, root)
    except Interrupted as e:
        Fail(f"interrupted (signal {e.rc - 128})").report()
        return e.rc
