"""tw stage-inputs (tools/tw stage-inputs): which repo paths feed each stage (the image, each unit
suite), and a content key for each, by which a runner (tw test --changed) skips a stage whose inputs have not moved.
There is no rig stage and no boot path (R175), and no result store: a runner keeps its own (R198). It replaced an sh
original (removed after one green CI cycle): the CLI and the keys are its own, byte for byte.

The rules are public by default and a fork adds to them through towerdev.local (extension.py): the image set is
everything but IMAGE_NOT, which names the site only as `sites/<site>/` (TOWEROS_SITE, else local.DEFAULT_SITE, else
`example`), plus BUILD_TOOLS; and a unit suite's own paths are its SUITE_ERE row, the fork's rows tried before
upstream's. local.IMAGE_NOT, BUILD_TOOLS and SUITE_ERE add to upstream's, so a fork's file never edits this one, and
local.DEFAULT_SITE names the site; no other name of local.py is read here.

A path is classified as git spells it with core.quotePath=false (a name with a `"`, a `\\`, a control character or DEL
is C-quoted, `"…"`; every other byte, non-ASCII included, is itself), a line of `members` up to its last tab dropped.
The sets are regular expressions, compiled by Python's re (IMAGE_NOT uses one negative lookahead). The documented rules,
not a second implementation, are what tests/py/test_stage_inputs.py sweeps over the whole tree and the paths at each
set's edges.

One rule is the module's own. The image set is (all − IMAGE_NOT) ∪ BUILD_TOOLS: IMAGE_NOT leaves out tools/ whole,
and BUILD_TOOLS adds back what build.sh runs, a list in code.

Where the original sh was loose, this is strict, and every difference runs more: an argument holding a newline is
refused (exit 2), a git command failing after the revision checks exits 2, an --extra path with a blank or a glob
character is one file, any unforeseen error exits 2, never 1; a commit whose tree is empty keys no file line.
"""

import fnmatch
import hashlib
import os
import re
import subprocess
import sys
from collections.abc import Callable, Iterable, Sequence
from pathlib import Path

from towerdev import extension

USAGE = """usage: tools/tw stage-inputs COMMAND …
  tw stage-inputs in STAGE PATH                   rc 0 when PATH belongs to STAGE's input set (pure: no git)
  tw stage-inputs members STAGE                   stdin paths → the members (pure: no git)
  tw stage-inputs list STAGE [REV]                the tracked files of STAGE's input set at REV (default HEAD)
  tw stage-inputs diff STAGE BASE REV             the changed paths (BASE..REV) inside STAGE's set
  tw stage-inputs hash [--salt S]… [--extra FILE]… STAGE [REV]
                                                  the stage's key: sha256 over "<mode> <blob> <path>" of every
                                                  file of the set at REV, the stage name, the salts and the
                                                  extras' contents
STAGE: image or unit-<suite>.
Exit codes: 0 ok; 1 no (in: not a member); 2 usage or cannot key (an unknown stage, a missing extra, a bad rev): the
caller runs the stage.
Environment: SI_REPO (the git repo; default: this tree).
Any doubt → run: an unknown stage, an unknown suite or an unreadable input all mean "run".
"""

# ---------------------------------------------------------------- the input sets (paths relative to the repo root)
# image: everything that ends up in or shapes the image — build.sh, build/ (the stages, the manifest generator in
# image.sh, the builder Dockerfile), config/, rootfs/, modules/, sites/<site>/, .gitignore/.gitattributes, and
# BUILD_TOOLS — written as "all tracked files but the ones proven never to reach a build", so a new top-level path is
# an image input until ruled otherwise.
# tools/ (the VM tools and acceptance probes, the test and CI tooling in tools/towerdev/) never runs in a build,
# but BUILD_TOOLS below. sites/README.md and every sites/<dir>/ but the site's own are no image input: the image reads
# the one site's sites/<site>/ alone (R171), another's is an adopter's. The site is the environment's TOWEROS_SITE,
# else the fork's DEFAULT_SITE (towerdev.local), else `example`, as the build picks it; the lookahead names it.
# build/bump-lock.sh is the maintainer's, run by hand to write the lock and the Dockerfile (which are inputs): no build
# or boot test runs it.
SITE = os.environ.get("TOWEROS_SITE") or extension.attr("DEFAULT_SITE", "example")
_SITE_NOT = r"sites/(README\.md$|(?!" + re.escape(SITE) + r"/)[^/]+/)"
_IMAGE_NOT_UPSTREAM = (r"docs/|tests/|tools/|local/|\.github/|README\.md$|CLAUDE\.md$|CONTRIBUTING\.md$|UPGRADING\.md$|"
                       r"SECURITY\.md$|LICENSE$|build/bump-lock\.sh$|" + _SITE_NOT)
# local.IMAGE_NOT: a fork's own alternatives (a string of `|`-joined EREs), OR-ed in
IMAGE_NOT = "^(" + "|".join(a for a in (_IMAGE_NOT_UPSTREAM, extension.attr("IMAGE_NOT", "")) if a) + ")"
# BUILD_TOOLS: the image's tools/ inputs, what build.sh runs: tools/tw build, and in the builder the snapshot's tools/tw
# fetch — the launcher, the package's __init__ and __main__, extension.py (which loads a fork's local.py) and the
# modules build.py and fetch.py import, closed over (tests/py/test_stage_inputs.py derives that closure from their
# imports and holds it to this list both ways: a module the build comes to import fails there; one it does not import
# is no image input and needs no edit here). local.BUILD_TOOLS, a fork's local.py among them, is added.
_BUILD_TOOLS_UPSTREAM = ("tools/tw", "tools/towerdev/__init__.py", "tools/towerdev/__main__.py",
                         "tools/towerdev/extension.py", "tools/towerdev/shell.py", "tools/towerdev/build.py",
                         "tools/towerdev/fetch.py")
# a fork's local.py is run by the build through extension (DEFAULT_SITE), so it is an image input when it exists
_LOCAL_TOOL = ("tools/towerdev/local.py",) if extension.local() is not None else ()
BUILD_TOOLS = _BUILD_TOOLS_UPSTREAM + tuple(dict.fromkeys(_LOCAL_TOOL + tuple(extension.attr("BUILD_TOOLS", ()))))
_BUILD_TOOLS_ERE = "|".join(re.escape(p) + "$" for p in BUILD_TOOLS)  # their alternatives, for the rows that run them
# docs/tower-health-report.md, rootfs/usr/local/bin/tower-health and tests/fixtures/tower-health/ are a contract with a
# consumer outside this repo's CI (the report's reader, judged by its own tests): they feed their own unit suite below,
# and a change to them is paired with a commit in that consumer's repo.
# every unit suite: the harness, the runner, any other tests/*.sh helper, lib.sh (harness.sh's TW_LIB), its own
# file and its own fixtures dir
UNIT_COMMON = r'^(tests/[^/]+\.sh$|rootfs/usr/lib/toweros/lib\.sh$)'
_SITE_CONF = "sites/" + re.escape(SITE) + r"/system\.conf"

# each unit suite's own extra paths: the first pattern (fnmatch, `case`'s glob) that matches the suite's name wins, the
# fork's rows (local.SUITE_ERE) before upstream's; an unknown suite takes everything (`.`)
UPSTREAM_SUITE_ERE: dict[str, str] = {
    "backstop": r'^rootfs/usr/libexec/toweros/backstop$',
    "bless": r'^(rootfs/(etc/init\.d/toweros-bless|usr/libexec/toweros/bless)|' + _SITE_CONF + r'|rootfs/usr/lib/toweros/sysconf\.awk)$',
    # the preflight validates system.conf (R171); build.sh runs tools/tw build, and the suite the real tw fetch
    # (rootfs/etc/motd here and in config's row: a path of the suite's own tree, which the lint cannot tell from this one's)
    "build-host": r'^(build/|build\.sh$|config/|modules/|sites/|tests/fixtures/sites/|rootfs/etc/motd$|rootfs/usr/lib/toweros/|rootfs/usr/share/toweros/system\.schema$|\.gitignore$|' + _BUILD_TOOLS_ERE + ')',
    # check-neg runs the tree's check.sh (--src: build/, config/) and mkstick.sh against a real out/<id>: the image
    # set (BUILD_TOOLS included); the runner adds that id (--salt) and its SHA256SUMS (--extra) to the key, R157
    # (the legacy's .gitattributes, which no tree has, is gone: a new image input moves B's id, so the salt)
    "check-neg": r'^(build/|build\.sh$|config/|modules/|sites/|rootfs/|\.gitignore$|' + _BUILD_TOOLS_ERE + ')',
    "compare-roots": r'^(tools/compare-roots\.sh|tools/tw$|tools/towerdev/|tests/fixtures/compare-roots/)',
    "config": r'^rootfs/(etc/motd|usr/(local/sbin/tower-config|lib/toweros/(gen|switch|switch-timer|layer|site)\.sh|lib/toweros/sysconf\.awk))$',
    "deadline": r'^rootfs/(etc/conf\.d/watchdog|etc/init\.d/watchdog|etc/inittab|usr/libexec/toweros/serial-getty|usr/local/sbin/toweros-deadline)$',
    # its fixture base holds the base policy's files (tests/harness.sh's fx_base_files copies them from rootfs/)
    "layer": r'^(rootfs/|modules/|sites/example/)',
    # layer-build's checks on the same fixture base (tests/layerlib.sh: UNIT_COMMON), with rootfs/ files a site copies
    "layer-checks": r'^rootfs/',
    "early": r'^rootfs/(etc/init\.d/toweros-early|usr/libexec/toweros/early)$',
    # the template and the full fixture site, built into a copy of the base (all of rootfs/) with the upstream modules,
    # judged by build/common.sh's site_validate and the generic layer checks; sites/README.md, its reference
    "example": r'^(rootfs/|modules/|sites/(example/|README\.md$)|build/common\.sh$|tests/fixtures/(sites|samba)/)',
    "gen": r'^rootfs/usr/lib/toweros/gen\.sh$',
    # tests/harness.sh is UNIT_COMMON; its site_val runs sysconf.awk (R171)
    "harness": r'^rootfs/usr/lib/toweros/sysconf\.awk$',
    "run": r'^$',  # tests/run.sh: UNIT_COMMON
    # tower-init sources site.sh after lib.sh: sc_name_ok's rule for a dataset
    "init": r'^rootfs/usr/(local/sbin/tower-init|lib/toweros/site\.sh)$',
    "import": r'^rootfs/(etc/init\.d/zfs-import|etc/init\.d/zfs-import-hdd|usr/libexec/toweros/import-hdd)$',
    "lib": r'^rootfs/usr/lib/toweros/lib\.sh$',
    # the schema: the upstream modules' options validate against it
    "modules": r'^(rootfs/usr/lib/toweros/|rootfs/usr/share/toweros/system\.schema$|modules/|tests/fixtures/samba/)',
    "mkstick": r'^build/mkstick\.sh$',
    # the runner and the base's checks (R194); its fixtures are tests/fixtures/preflight/
    "preflight": r'^rootfs/usr/(libexec/toweros/preflight$|share/toweros/preflight\.d/)',
    "prep-xml": r'^(rootfs/usr/local/sbin/prep-xml\.sh$|tests/fixtures/xml/)',
    # the base's cpio and the modloop's epoch: common.sh's root_cpio and builddate_epoch, in the builder, with the
    # libraries common.sh sources
    "reproducible": r'^(build/common\.sh|rootfs/usr/lib/toweros/(site|sections|modules|layer-checks)\.sh)$',
    # tower-reboot sources gen.sh after lib.sh: its refusals (gen_switch_pending, gen_twins)
    "reboot": r'^rootfs/usr/(local/sbin/tower-reboot|lib/toweros/gen\.sh)$',
    # samba_guard is in modules/samba/render.sh (R163, R171); the fixture is a made-up stand-in for the stock script,
    # the host values the full fixture site's
    "samba": r'^(tests/fixtures/(samba|sites)/|modules/|rootfs/usr/lib/toweros/)',
    # sections.test.sh renders the full fixture site's system.conf over the base's crontab and sshd_config
    "sections": r'^(rootfs/usr/lib/toweros/(sysconf\.awk|site\.sh|sections\.sh)$|rootfs/etc/(crontabs/root|ssh/sshd_config)$|tests/fixtures/sites/)',
    "state": r'^rootfs/etc/init\.d/(tower-state|pstore-archive)$',
    # its last case lints every suite's file
    "static": r'^(config/|modules/|sites/|rootfs/|build/(check|check-timers|common|image)\.sh$|tests/fixtures/sites/|tests/[^/]+\.test\.sh$)',
    "seed": r'^build/seed\.sh$',
    "stage-inputs": r'.',  # its lints read every suite, build/ and rootfs/
    "sysconf": r'^rootfs/usr/(lib/toweros/(sysconf\.awk|site\.sh)|share/toweros/system\.schema)$',
    "stick-check": r'^rootfs/usr/local/sbin/tower-stick-check$',
    # switch.sh is sourced after lib.sh, gen.sh and site.sh, whose parser reads the system.conf of both roots; it
    # sources its part switch-timer.sh and layer.sh, the records
    "switch": r'^rootfs/usr/lib/toweros/(switch\.sh|switch-timer\.sh|layer\.sh|gen\.sh|site\.sh|sysconf\.awk)$',
    "tower-health": r'^(rootfs/usr/local/bin/tower-health$|docs/tower-health-report\.md$|tests/fixtures/tower-health/)',
    # the package, its launcher, its unittest cases, the environments it reads, build.sh, which its build cases copy,
    # build/Dockerfile, whose FROM its testrun cases read, and the launchers whose modes and wrapping its launcher
    # cases check (lint-suites), and boot-test's image, whose FROM its case holds to the builder's; a fork's own files
    # are in its row (local.SUITE_ERE)
    # boottest's generation step enables samba with an account: its cases read module.conf, and run render.sh for the
    # shadow line the step greps for; its reproduce step's allow file, which its case parses; deploy's preflight
    # bootstrap runs the base's runner (R194), which its cases pack into a base
    "towerdev": r'^(tools/towerdev/|tools/tw$|tests/py/|tests/unit-envs$|build\.sh$|build/Dockerfile$|tools/compare-roots\.sh$|tools/boot\.Dockerfile$|tools/reproduce\.allow$|modules/samba/(module\.conf|render\.sh)$|rootfs/usr/libexec/toweros/preflight$)',
    # tower-update sources gen.sh: its build (gen_build) and its write (gen_install); one case runs the real
    # layer-build, with the libraries and the schema, on a site that carries an unknown key
    "update": r'^rootfs/usr/(local/sbin/tower-update$|lib/toweros/|libexec/toweros/layer-build$|share/toweros/system\.schema$)',
    "vm-backup": r'^rootfs/usr/local/sbin/tower-vm-backup$',
}
LOCAL_SUITE_ERE: dict[str, str] = dict(extension.attr("SUITE_ERE", {}))
SUITE_ERE: dict[str, str] = {**LOCAL_SUITE_ERE, **{k: v for k, v in UPSTREAM_SUITE_ERE.items() if k not in LOCAL_SUITE_ERE}}
EVERYTHING = "."  # an unknown suite's set, and the row of a suite that reads the whole repo
NOTHING = "^$"  # the row of a suite with no paths of its own (run: UNIT_COMMON is its set)

_SUITE_NAME = re.compile(r"[A-Za-z0-9._-]+")
_TEST_SH = re.compile(r"\.test\.sh$")


class Refused(ValueError):
    """Usage, or a key that cannot be made: exit 2, the caller runs the stage."""


# ---------------------------------------------------------------- membership (pure: no git)
def suite_ere(suite: str) -> str:
    """The suite's own extra paths (an ERE): its SUITE_ERE row, else `.` (everything) for an unknown suite."""
    for pattern, ere in SUITE_ERE.items():  # the fork's rows come first
        if fnmatch.fnmatchcase(suite, pattern):
            return ere
    return EVERYTHING


def valid_stage(stage: str) -> bool:
    return stage == "image" or (stage.startswith("unit-") and bool(_SUITE_NAME.fullmatch(stage[5:])))


def predicate(stage: str) -> Callable[[str], bool]:
    """STAGE's membership test of one path (no newline in it). Refused for an unknown stage."""
    image_not, build_tools = re.compile(IMAGE_NOT), frozenset(BUILD_TOOLS)

    def image(p: str) -> bool:  # (all − IMAGE_NOT) ∪ BUILD_TOOLS
        return p in build_tools or not image_not.search(p)

    if stage == "image":
        return image
    if valid_stage(stage):
        suite = stage[5:]
        common, own = re.compile(UNIT_COMMON), re.compile(suite_ere(suite))
        own_file = re.compile(rf"^tests/{re.escape(suite)}\.test\.sh$")
        own_fixtures = re.compile(rf"^tests/fixtures/{re.escape(suite)}/")
        return lambda p: bool((common.search(p) and (not _TEST_SH.search(p) or own_file.search(p)))
                              or own_fixtures.search(p) or own.search(p))
    raise Refused(f"unknown stage: '{stage}'")


def _path_of(record: str) -> str:
    return record.rsplit("\t", 1)[-1]  # awk -F '\t' { p = $NF }: a "<meta>\t" prefix is not the path


def members(stage: str, paths: Iterable[str]) -> list[str]:
    """The members of STAGE's set among PATHS, in their order. Each item is a line of the legacy's `members`: a path,
    or "<meta>\\t<path>" (the part after the last tab is classified, the item is kept whole). Refused for an unknown
    stage."""
    member = predicate(stage)
    return [r for r in paths if member(_path_of(r))]


# ---------------------------------------------------------------- git
_CQ = {0x07: b"a", 0x08: b"b", 0x09: b"t", 0x0A: b"n", 0x0B: b"v", 0x0C: b"f", 0x0D: b"r", 0x22: b'"', 0x5C: b"\\"}


def git_quote(path: bytes) -> bytes:
    """PATH as git prints it with core.quotePath=false and no -z (quote.c's quote_c_style): unchanged unless it holds a
    byte below 0x20, `"`, `\\` or DEL; then in double quotes, those bytes escaped (\\t, \\", \\\\, else octal)."""
    if not any(c < 0x20 or c in (0x22, 0x5C, 0x7F) for c in path):
        return path
    out = bytearray(b'"')
    for c in path:
        if c in _CQ:
            out += b"\\" + _CQ[c]
        elif c < 0x20 or c == 0x7F:
            out += b"\\%03o" % c
        else:
            out.append(c)
    return bytes(out + b'"')


def _dec(b: bytes) -> str:
    return b.decode("utf-8", "surrogateescape")


def _git(repo: Path, *args: str) -> bytes:
    r = subprocess.run(["git", "-C", str(repo), "-c", "core.quotePath=false", *args], stdin=subprocess.DEVNULL,
                       stdout=subprocess.PIPE, check=False)
    if r.returncode != 0:
        raise Refused(f"git {args[0]} failed")
    return r.stdout


def _rev_ok(repo: Path, rev: str) -> None:
    r = subprocess.run(["git", "-C", str(repo), "rev-parse", "-q", "--verify", f"{rev}^{{commit}}"],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    if r.returncode != 0:
        raise Refused(f"unknown revision: {rev}")


def _paths(out: bytes) -> list[bytes]:
    """The paths of -z output, each as git would print it without -z."""
    return [git_quote(p) for p in out.split(b"\0") if p]


def _keyed_stage(stage: str) -> None:
    """A stage, every one of which has a key: Refused for an unknown one."""
    if not valid_stage(stage):
        raise Refused(f"unknown stage: '{stage}'")


def list_files(repo: Path, stage: str, rev: str = "HEAD") -> list[bytes]:
    """The tracked files of STAGE's set at REV, as git prints them, in git ls-tree order."""
    member = predicate(stage)
    _rev_ok(repo, rev)
    return [p for p in _paths(_git(repo, "ls-tree", "-r", "-z", "--full-tree", "--name-only", rev)) if member(_dec(p))]


def diff(repo: Path, stage: str, base: str, rev: str) -> list[bytes]:
    """The paths changed BASE..REV inside STAGE's set; a deleted or renamed file counts on the side it was on."""
    member = predicate(stage)
    _rev_ok(repo, base)
    _rev_ok(repo, rev)
    out = _git(repo, "diff", "-z", "--no-renames", "--name-only", base, rev, "--")
    return [p for p in _paths(out) if member(_dec(p))]


def _readable(f: str | os.PathLike) -> bool:
    return os.path.isfile(f) and os.access(f, os.R_OK)


def preimage(repo: Path, stage: str, rev: str = "HEAD", salts: Sequence[str] = (),
             extras: Sequence[str | os.PathLike] = ()) -> bytes:
    """What key() hashes. Fixed (R160: every stored key was keyed with it, tw test --changed's and a boot-test
    pass's image=): `stage-inputs v1 <stage>`, a `salt <s>` line per line of each salt, an `extra <sha256>` line per
    extra, `files`, then `<mode> <blob> <path>` of each member at REV in git ls-tree order, the path as git prints it.
    With no salt and no extra (every key but check-neg's) it is the header, `files` and the file lines; a change to it
    moves every key, and no stored one matches again."""
    _keyed_stage(stage)
    for e in extras:
        if not _readable(e):
            raise Refused(f"cannot read extra input {os.fsdecode(e)}")
    member = predicate(stage)
    _rev_ok(repo, rev)
    out = [b"stage-inputs v1 " + stage.encode() + b"\n"]
    for s in salts:  # printf '%s' "$_salts" | sed 's/^/salt /': a salt with a newline is two lines
        out += [b"salt " + line + b"\n" for line in os.fsencode(s).split(b"\n")]
    for e in extras:
        out.append(b"extra " + hashlib.sha256(Path(e).read_bytes()).hexdigest().encode() + b"\n")
    out.append(b"files\n")
    for rec in _git(repo, "ls-tree", "-r", "-z", "--full-tree", rev).split(b"\0"):
        if not rec:
            continue
        meta, _, raw = rec.partition(b"\t")
        mode, _type, oid = meta.split(b" ")
        path = git_quote(raw)
        if member(_dec(path)):
            out.append(b"%s %s %s\n" % (mode, oid, path))
    return b"".join(out)


def key(repo: Path, stage: str, rev: str = "HEAD", salts: Sequence[str] = (),
        extras: Sequence[str | os.PathLike] = ()) -> str:
    """STAGE's key at REV (image, unit-*): sha256 of preimage(), hex."""
    return hashlib.sha256(preimage(repo, stage, rev, salts, extras)).hexdigest()


# ---------------------------------------------------------------- the lint's view: each alternative of a row
def _bracket_end(s: str, i: int) -> int:
    """The index of the `]` closing the bracket expression that opens at s[i]."""
    j = i + 1
    if j < len(s) and s[j] == "^":
        j += 1
    if j < len(s) and s[j] == "]":
        j += 1
    while s[j] != "]":
        j += 1
    return j


def _parse(s: str, i: int) -> tuple[list, int]:
    """The alternation at s[i:] up to its `)` or the end: a list of branches, each a list of items, an item a literal
    string or (its branches, its text) for an unquantified group; a quantified group and a `(?…)` are literals."""
    branches: list[list] = [[]]
    while i < len(s) and s[i] != ")":
        c = s[i]
        if c == "|":
            branches.append([])
            i += 1
        elif c == "(" and s.startswith("(?", i):  # a lookahead or other `(?…)`: one literal, taken whole
            depth, j = 0, i
            while True:
                if s[j] == "\\":
                    j += 1
                elif s[j] == "(":
                    depth += 1
                elif s[j] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            branches[-1].append(s[i:j + 1])
            i = j + 1
        elif c == "(":
            start = i
            inner, i = _parse(s, i + 1)
            i += 1  # its ")"
            if i < len(s) and s[i] in "?*+{":
                end = s.index("}", i) + 1 if s[i] == "{" else i + 1
                branches[-1].append(s[start:end])
                i = end
            else:
                branches[-1].append((inner, s[start:i]))
        elif c == "\\":
            branches[-1].append(s[i:i + 2])
            i += 2
        elif c == "[":
            j = _bracket_end(s, i)
            branches[-1].append(s[i:j + 1])
            i = j + 1
        else:
            branches[-1].append(c)
            i += 1
    return branches, i


def _expand(branches: list) -> list[str]:
    out: list[str] = []
    for items in branches:
        parts = [""]
        for item in items:
            alts = [item] if isinstance(item, str) else _expand(item[0])
            parts = [p + a for p in parts for a in alts]
        out += parts
    return out


def alternatives(ere: str) -> list[str]:
    """ERE's alternatives, each an ERE of its own: every branch of every unquantified group taken apart, so that
    `^a(b|c)$` is `^ab$` and `^ac$`; their union is ERE's set."""
    branches, _ = _parse(ere, 0)
    return _expand(branches)


def row_alternatives() -> list[tuple[str, str]]:
    """(row, alternative) for every path of BUILD_TOOLS and every alternative of each suite row but `.` and `^$`,
    upstream's, then the fork's (labelled `local …`) when there is a local.py: what tests/stage-inputs.test.sh's
    lint-dead-rows holds to a tracked file each (IMAGE_NOT keeps its lookahead and the fork's archived dirs on
    purpose)."""
    local_tools = "|".join(re.escape(p) + "$" for p in BUILD_TOOLS[len(_BUILD_TOOLS_UPSTREAM):])
    rows = [("BUILD_TOOLS", "^(" + "|".join(re.escape(p) + "$" for p in _BUILD_TOOLS_UPSTREAM) + ")")]
    rows += [(f"suite {s}", e) for s, e in UPSTREAM_SUITE_ERE.items() if e not in (EVERYTHING, NOTHING)]
    if extension.local() is not None:
        if local_tools:
            rows.append(("local BUILD_TOOLS", "^(" + local_tools + ")"))
        rows += [(f"local suite {s}", e) for s, e in LOCAL_SUITE_ERE.items() if e not in (EVERYTHING, NOTHING)]
    return [(name, a) for name, ere in rows for a in alternatives(ere)]


# ---------------------------------------------------------------- the CLI
def _out(lines: Iterable[bytes]) -> None:
    sys.stdout.buffer.write(b"".join(line + b"\n" for line in lines))


def _hash_cmd(repo: Path, args: list[str]) -> int:
    salts: list[str] = []
    extras: list[str] = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--salt":
            if i + 1 >= len(args):
                raise Refused("--salt needs a value")
            salts.append(args[i + 1])
            i += 2
        elif a == "--extra":
            if i + 1 >= len(args):
                raise Refused("--extra needs a file")
            if not _readable(args[i + 1]):
                raise Refused(f"cannot read extra input {args[i + 1]}")
            extras.append(args[i + 1])
            i += 2
        elif a == "--":
            i += 1
            break
        elif a.startswith("-"):
            raise Refused(f"unknown option {a}")
        else:
            break
    rest = args[i:]  # STAGE [REV]; more words are ignored, as the legacy did
    stage = rest[0] if rest else ""
    rev = rest[1] if len(rest) > 1 and rest[1] else "HEAD"
    _out([key(repo, stage, rev, salts, extras).encode()])
    return 0


def _run(argv: list[str]) -> int:
    repo = Path(os.environ.get("SI_REPO") or Path(__file__).resolve().parents[2])
    cmd, args = (argv[0], argv[1:]) if argv else ("", [])
    if cmd == "in":
        if len(args) != 2:
            raise Refused("usage: in STAGE PATH")
        records = (args[1] + "\n").split("\n")[:-1]  # printf '%s\n' "$3" | awk: a line a record
        return 0 if any(members(args[0], records)) else 1  # [ -n "$(…)" ]: a member line that is not empty
    if cmd == "members":
        if len(args) != 1:
            raise Refused("usage: members STAGE < paths")
        predicate(args[0])  # the stage is checked before stdin is read
        data = sys.stdin.buffer.read()
        lines = data.split(b"\n")
        if data.endswith(b"\n"):
            lines.pop()
        elif not data:
            lines = []
        _out(r.encode("utf-8", "surrogateescape") for r in members(args[0], [_dec(b) for b in lines]))
        return 0
    if cmd == "list":
        if not args:
            raise Refused("usage: list STAGE [REV]")
        predicate(args[0])
        _out(list_files(repo, args[0], args[1] if len(args) > 1 and args[1] else "HEAD"))
        return 0
    if cmd == "diff":
        if len(args) != 3:
            raise Refused("usage: diff STAGE BASE REV")
        _out(diff(repo, *args))
        return 0
    if cmd == "hash":
        return _hash_cmd(repo, args)
    if cmd in ("-h", "--help"):
        sys.stdout.write(USAGE)
        return 0
    raise Refused("usage: tw stage-inputs in|members|list|diff|hash … (--help)")


def main(argv: list[str]) -> int:
    """tw stage-inputs ARGS…: the exit code (USAGE)."""
    try:
        rc = _run(argv)
        sys.stdout.flush()
        return rc
    except Refused as e:
        sys.stdout.flush()
        print(f"stage-inputs: {e}", file=sys.stderr)
        return 2
    except BrokenPipeError:  # a reader that stopped early (… | head): no traceback, as awk would die of SIGPIPE
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        return 1
    except (OSError, ValueError) as e:  # anything else unforeseen (an extra gone since its check, odd git output): 2,
        print(f"stage-inputs: {e}", file=sys.stderr)  # the caller runs the stage, never 1 (`in`: no)
        return 2
