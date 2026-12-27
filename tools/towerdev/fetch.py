"""tw fetch [--upstream-only] <id>: the fetch stage (design §2.4, R27), in toweros-builder WITH network; the build runs
it as `sh /src/tools/tw fetch …` from the snapshot. It replaced an sh original (removed after one green CI
cycle): the mounts, the files and their layout are its.
Mounts: /src (the snapshot, ro), /inputs (= cache/inputs/<id>/, rw). Writes /inputs as a frozen local Alpine mirror
plus the modules' upstream files:
  repo/{main,community}/x86_64/{APKINDEX.tar.gz, *.apk}   apk's own cached signed indexes + the closure of the base's
                                                          and every module's packages + the five fetched apks, from
                                                          one index snapshot
  upstream/fetch/<sha256>   each [fetch] of every module, upstream's and the site's own (TOWEROS_SITE, default example:
                            sites/<site>/modules/), enabled or not, named by its pinned sha256: image.sh lays them all
                            into the base (mod_fetch_all, R171)
  inputs.date (UTC ISO 8601 of the index fetch = TOWEROS_INPUTS_DATE), inputs.list ("sha256  relpath")
  inputs.key (inputs_key of the snapshot: the config that resolved repo/; build/reuse.sh compares it)
The closure is resolved against the cached indexes first (`apk fetch --simulate`, which downloads nothing); /inputs may
hold prev/, the previous inputs' repo/ and inputs.list that build.py hard-linked in (R191): an apk that list names,
whose checksum and size the new index gives as the previous one did (an index that fails the list: none of its repo) and
whose bytes, once linked, still have the list's sha256, is hard-linked from it, and only the others are downloaded (by
package name); prev/ is then removed. Every apk, reused or not, passes `apk verify`, and those the set installs a real
offline install from the frozen repos too; the fetched apks (config/fetched), and what the closure (resolved without the
set's `!name` constraints) adds that a `!name` keeps out of the install, rest on `apk verify` alone (and, when kept, on
the list's sha256). A [fetch] is downloaded and must have its pinned sha256 (a file of upstream/fetch/ already there is
kept when it has its pin, and fails the fetch otherwise); one with a checksums URL must pass that release file's line
for it too (sha256sum -c). --upstream-only (for --inputs-from builds): repo/, inputs.date and inputs.key are already
hard links of the old inputs; keep a pinned file whose content is its sha256 (one that is not fails), fetch any other,
drop the rest of upstream/, rewrite inputs.list.
The modules' packages and [fetch]es, the base's package set, the capability and key checks, inputs_key and the owner
of the outputs are build/common.sh's, called through shell.run_ash; apk, curl, tar and sha256sum -c run as they ran.
Exit 0 done, 1 any failure (the usage included); the build retries a full fetch once in a fresh container.
Environment: SRC (/src), TOWEROS_INPUTS (/inputs), TOWEROS_SITE (example), TMPDIR (/tmp: the scratch dir), HOST_UID and
HOST_GID (what owns the outputs: common.sh's own_outputs), TW_APK_KEYS (/etc/apk/keys: keys_check's, tests).
"""

import glob
import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from .shell import run_ash

APK = ["--arch", "x86_64", "--keys-dir", "/etc/apk/keys"]
APK_CACHE = "/var/cache/apk"
_WS = re.compile(r"[ \t\n]+")  # the shell's IFS: one word per package
_AWK_FS = re.compile(r"[ \t]+")  # awk's default field separator within a line


class Fail(Exception):
    """common.sh's die: `build: ERROR: MSG` on stderr, exit 1."""


def log(msg: str) -> None:
    print(msg, flush=True)


def sha(p: str | Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while b := f.read(1 << 20):
            h.update(b)
    return h.hexdigest()


def words(s: str) -> list[str]:
    return [w for w in _WS.split(s) if w]


def lines(s: str) -> list[str]:
    """S's lines as `while read` and awk see them: split at newlines, a last line without one kept."""
    out = s.split("\n")
    return out[:-1] if out and out[-1] == "" else out


def call(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    sys.stdout.flush()
    return subprocess.run(cmd, check=False, **kw)


def rm_rf(p: str | Path) -> None:
    try:
        if os.path.isdir(p) and not os.path.islink(p):
            shutil.rmtree(p)
        else:
            os.unlink(p)
    except FileNotFoundError:
        pass


class Fetch:
    def __init__(self, ft: str):
        self.ft = ft
        self.src = os.environ.get("SRC") or "/src"
        self.inputs = os.environ.get("TOWEROS_INPUTS") or "/inputs"
        self.common = f"{self.src}/build/common.sh"
        self.env = dict(os.environ, SRC=self.src)
        self.site = os.environ.get("TOWEROS_SITE") or "example"

    def ash(self, fn: str, *args: str, quiet: bool = False) -> subprocess.CompletedProcess:
        """common.sh's FN(ARGS…) with SRC set, as the sh original called it: its stderr goes straight to the fetch's,
        and so does its stdout (in the order written; .stdout is None), unless QUIET: then its stdout is captured,
        returned and printed nowhere, as `$(FN …)` or `FN … > FILE` was."""
        sys.stdout.flush()
        sys.stderr.flush()
        try:
            return run_ash(self.common, fn, *args, env=self.env, stdout=subprocess.PIPE if quiet else None,
                           stderr=None)
        except UnicodeDecodeError:
            raise Fail(f"build/common.sh's {fn} printed a line that is not UTF-8") from None

    def run(self, argv: list[str]) -> int:
        upstream_only = bool(argv) and argv[0] == "--upstream-only"
        if upstream_only:
            argv = argv[1:]
        bid = argv[0] if argv else ""
        if not bid:
            raise Fail("usage: tw fetch [--upstream-only] <id>")
        inp = self.inputs
        if not os.path.isdir(inp):
            raise Fail(f"no {inp} mount")
        log(f"fetch: {bid}{' (upstream only)' if upstream_only else ''}")
        if self.ash("caps_check").returncode:
            raise Fail("capabilities")
        if self.ash("keys_check").returncode:
            raise Fail("the builder's apk keys do not match config/apk-keys.sha256")

        site = self.site
        sitedir = f"{self.src}/sites/{site}"
        if not os.path.isfile(f"{sitedir}/system.conf"):
            raise Fail(f"no sites/{site}/system.conf in the snapshot")
        # every module's, upstream's and the site's own, enabled or not: the base carries them all
        r = self.ash("site_packages", sitedir, quiet=True)
        if r.returncode:
            raise Fail(f"the packages of the modules (with sites/{site}'s own) do not resolve")
        modpkgs = r.stdout.rstrip("\n")
        r = self.ash("site_fetches", sitedir, quiet=True)
        if r.returncode:
            raise Fail(f"the [fetch]es of the modules (with sites/{site}'s own) do not resolve")
        fetches = lines(r.stdout)
        # the closure of the base's packages and the modules': image.sh installs both into the base, in one apk add
        r = self.ash("package_set", f"{self.src}/config", quiet=True)
        if r.returncode:
            raise Fail("the base's packages (config/packages) do not resolve")
        pkgs = words(f"{r.stdout.rstrip(chr(10))} {modpkgs}")
        log(f"fetch: site {site}" + (f", the modules' packages {modpkgs}" if modpkgs else ""))
        fetchset = [p for p in pkgs if not p.startswith("!")]
        r = self.ash("cfg_list", f"{self.src}/config/fetched", quiet=True)
        if r.returncode:
            raise Fail("cannot read config/fetched")
        fetched = words(r.stdout)
        fetched_text = "".join(f"{x} " for x in lines(r.stdout))  # the sh original's $FETCHED, in its messages

        if not upstream_only:
            self.full(pkgs, fetchset, fetched, fetched_text)
        elif not (os.path.isdir(f"{inp}/repo/main/x86_64") and os.path.isdir(f"{inp}/repo/community/x86_64")
                  and _nonempty(f"{inp}/inputs.date")):
            raise Fail(f"--upstream-only needs repo/ and inputs.date in {inp}")
        self.upstream(fetches)
        self.inputs_list()
        return 0

    # ---------------------------------------------------------------- 1–5: the frozen repos (R27, R191)
    def full(self, pkgs: list[str], fetchset: list[str], fetched: list[str], fetched_text: str) -> None:
        inp, ft = self.inputs, self.ft
        # 1. apk's own signed indexes, cached by `apk update`
        r = self.ash("eval", 'printf %s "$ALPINE_URL"', quiet=True)  # common.sh's one Alpine branch
        alpine = r.stdout
        if r.returncode or not alpine:
            raise Fail("build/common.sh names no ALPINE_URL")
        branch = alpine.rstrip("/").rsplit("/", 1)[-1]  # v3.24: the path segment each apk's URL holds
        repos = f"{ft}/repos"
        Path(repos).write_text(f"{alpine}/main\n{alpine}/community\n")
        os.makedirs(APK_CACHE, exist_ok=True)
        for f in glob.glob(f"{APK_CACHE}/APKINDEX.*"):
            try:
                os.unlink(f)
            except OSError:
                pass
        if call(["apk", "update", *APK, "--repositories-file", repos]).returncode:
            raise Fail("apk update failed")
        date = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        Path(f"{inp}/inputs.date").write_text(date + "\n")
        log(f"fetch: inputs.date {date}")
        r = self.ash("inputs_key", self.src, quiet=True)
        Path(f"{inp}/inputs.key").write_text(r.stdout)
        if r.returncode:
            raise Fail("writing inputs.key failed")

        # 2. freeze: each cached index into its repo
        pool = f"{inp}/pool"
        rm_rf(pool)
        rm_rf(f"{inp}/repo")
        for d in (pool, f"{inp}/repo/main/x86_64", f"{inp}/repo/community/x86_64"):
            os.makedirs(d, exist_ok=True)
        n = 0
        for idx in sorted(glob.glob(f"{APK_CACHE}/APKINDEX.*.tar.gz")):
            if not os.path.isfile(idx):
                continue
            index = call(["tar", "-xzOf", idx, "APKINDEX"], stdout=subprocess.PIPE).stdout
            r_ = "main" if b"P:busybox" in index.split(b"\n") else "community"
            dest = f"{inp}/repo/{r_}/x86_64/APKINDEX.tar.gz"
            if os.path.exists(dest):
                raise Fail(f"two cached indexes look like {r_}")
            try:
                shutil.copyfile(idx, dest)
            except OSError:
                raise Fail(f"cannot copy {idx} into repo/{r_}") from None
            desc = call(["tar", "-xzOf", idx, "DESCRIPTION"], stdout=subprocess.PIPE).stdout
            log(f"fetch: index {r_} {desc.decode('utf-8', 'surrogateescape').rstrip(chr(10))} {sha(idx)}")
            n += 1
        if n != 2:
            raise Fail(f"expected 2 cached indexes in {APK_CACHE}, found {n}")

        # 3. the closure and the five fetched apks, both resolved against those cached indexes: --simulate prints the
        #    URL of every file and downloads none; each goes to the repo its URL names
        urls = f"{ft}/urls"
        with open(urls, "wb") as u:
            if call(["apk", "fetch", *APK, "--repositories-file", repos, "--simulate", "-R", "--url", "-o", pool,
                     *fetchset], stdout=u).returncode:
                raise Fail("apk fetch of the package closure failed")
        with open(urls, "ab") as u:
            if call(["apk", "fetch", *APK, "--repositories-file", repos, "--simulate", "--url", "-o", pool, *fetched],
                    stdout=u).returncode:
                raise Fail(f"apk fetch of {fetched_text} failed")
        printed = Path(urls).read_bytes().decode("utf-8", "surrogateescape")
        place: dict[str, tuple[str, str]] = {}  # file → (its repo, its URL)
        for url in sorted({u for u in lines(printed) if re.fullmatch(r"https?://.*\.apk", u)}):
            m = re.fullmatch(rf".*/{re.escape(branch)}/([a-z]*)/x86_64/[^/]*", url)
            r_ = m.group(1) if m else ""
            if r_ not in ("main", "community"):
                raise Fail(f"cannot place {url}")
            place[url.rsplit("/", 1)[-1]] = (r_, url)

        # 4. the previous inputs' unchanged apks, hard-linked (R191); 5. the others downloaded, by package name (apk
        #    fetch takes no version: the cached indexes name the one the resolution printed)
        reused = self.reuse(place, pool)
        missing = sorted({_pkgname(f) for f in place if not os.path.lexists(f"{pool}/{f}")})
        if missing:
            with open(f"{ft}/downloaded", "wb") as u:
                if call(["apk", "fetch", *APK, "--repositories-file", repos, "--url", "-o", pool, *missing],
                        stdout=u).returncode:
                    raise Fail(f"apk fetch of {len(missing)} packages failed")
        log(f"fetch: {len(place)} apks, " + (f"{reused} unchanged since the previous inputs (hard links), "
                                             f"{len(place) - reused} downloaded" if os.path.isdir(f"{inp}/prev")
                                             else "all downloaded (no previous inputs)"))
        for f, (r_, url) in sorted(place.items()):
            if not os.path.isfile(f"{pool}/{f}"):
                raise Fail(f"apk fetch printed {url} but {f} is not in the pool")
            try:
                os.link(f"{pool}/{f}", f"{inp}/repo/{r_}/x86_64/{f}")
                os.unlink(f"{pool}/{f}")
            except OSError:
                raise Fail(f"cannot move {f} into repo/{r_}") from None
        left = os.listdir(pool)
        if left:  # ls -A, then the first 5 of ls
            raise Fail("files in the pool that no URL named: " + "\n".join(sorted(x for x in left if x[0] != ".")[:5]))
        os.rmdir(pool)
        rm_rf(f"{inp}/prev")
        for p in fetched:
            pattern = glob.escape(f"{inp}/repo/main/x86_64/{p}") + "-[0-9]*.apk"
            found = sorted(glob.glob(pattern))
            if len(found) != 1 or not os.path.isfile(found[0]):
                shown = " ".join(found) if found else f"{inp}/repo/main/x86_64/{p}-[0-9]*.apk"
                raise Fail(f"expected exactly one {p} apk in repo/main, found: {shown}")
        count = {r_: sum(1 for x in os.listdir(f"{inp}/repo/{r_}/x86_64") if not x.startswith(".") and
                         x.endswith(".apk")) for r_ in ("main", "community")}
        log(f"fetch: {count['main']} main + {count['community']} community apks")

        # 4. every signature (rc 1 = bad signature or file, rc 3 = untrusted key, pkg §5)
        apks = sorted(glob.glob(glob.escape(f"{inp}/repo") + "/*/x86_64/*.apk")) or [f"{inp}/repo/*/x86_64/*.apk"]
        vlog = f"{ft}/verify.log"
        with open(vlog, "wb") as v:
            verify = call(["apk", "verify", "--keys-dir", "/etc/apk/keys", *apks], stdout=v, stderr=subprocess.STDOUT)
        if verify.returncode:  # grep -v ': OK$'
            text = Path(vlog).read_bytes().decode("utf-8", "surrogateescape")
            sys.stderr.write("".join(x + "\n" for x in lines(text) if not x.endswith(": OK")))
            sys.stderr.flush()
            raise Fail("apk verify failed")

        # 5. proof: a real offline install of the set from the two frozen repos only
        frozen, proof, plog = f"{ft}/frozen.repos", f"{ft}/proof", f"{ft}/proof.log"
        Path(frozen).write_text(f"{inp}/repo/main\n{inp}/repo/community\n")
        rm_rf(proof)
        with open(plog, "wb") as pl:
            rc = call(["apk", "add", "--root", proof, "--initdb", *APK, "--no-cache", "--repositories-file", frozen,
                       *pkgs], stdout=pl, stderr=subprocess.STDOUT).returncode
        text = Path(plog).read_bytes().decode("utf-8", "surrogateescape")
        oks = [x for x in lines(text) if x.startswith("OK:")]
        if rc or not oks:
            sys.stderr.write("".join(x + "\n" for x in lines(text)[-20:]))
            sys.stderr.flush()
            raise Fail(f"the offline proof install failed (rc {rc})")
        log(f"fetch: proof {oks[-1]}")
        rm_rf(proof)

    def reuse(self, place: dict[str, tuple[str, str]], pool: str) -> int:
        """Each file of PLACE hard-linked from prev/ into the pool when the previous inputs' list, prev/inputs.list,
        names it, its entry (its P-V) has the same checksum (C:) and size (S:) in its repo's new index as in the
        previous one, prev/<repo>/x86_64/APKINDEX.tar.gz (which must have the list's sha256, or nothing of that repo
        is linked), it is a regular file of that size, and the pool's link has the list's sha256 (else it is unlinked
        again, and downloaded): the signed package the previous fetch froze (the control segment's checksum covers the
        data's). How many; 0 without prev/ or a readable prev/inputs.list. The caller checks every apk as a download:
        apk verify, and the proof install against the new indexes for those the set installs."""
        prev = f"{self.inputs}/prev"
        if not os.path.isdir(prev):
            return 0
        listed = _sums(f"{prev}/inputs.list")
        if listed is None:
            log("fetch: prev/ has no readable inputs.list: nothing of it reused")
            return 0
        n = 0
        for r_ in ("main", "community"):
            d = f"{r_}/x86_64"
            idx, want = f"{prev}/{d}/APKINDEX.tar.gz", listed.get(f"repo/{d}/APKINDEX.tar.gz")
            bad = ("is not in prev/inputs.list" if not want else "is missing" if not os.path.isfile(idx)
                   else "does not have its sha256 in prev/inputs.list" if sha(idx) != want else "")
            if bad:
                log(f"fetch: prev/{d}/APKINDEX.tar.gz {bad}: nothing of {r_} reused")
                continue
            old = _index_entries(idx)
            new = _index_entries(f"{self.inputs}/repo/{d}/APKINDEX.tar.gz")
            for f, (rf, _) in sorted(place.items()):
                p, e, want = f"{prev}/{d}/{f}", new.get(f), listed.get(f"repo/{d}/{f}")
                if rf != r_ or not e or old.get(f) != e or not want:
                    continue
                try:
                    st = os.lstat(p)
                except OSError:
                    continue
                if not (stat.S_ISREG(st.st_mode) and str(st.st_size) == e[1]):
                    continue
                try:
                    os.link(p, f"{pool}/{f}")
                except OSError:
                    raise Fail(f"cannot link the previous {f} into the pool") from None
                if sha(f"{pool}/{f}") != want:  # what is checked is the file the repo gets
                    try:
                        os.unlink(f"{pool}/{f}")
                    except OSError:
                        raise Fail(f"cannot unlink the previous {f} from the pool") from None
                    log(f"fetch: prev/{d}/{f} does not have its sha256 in prev/inputs.list: downloading it")
                    continue
                n += 1
        return n

    # ---------------------------------------------------------------- 6: the modules' [fetch]es
    def upstream(self, fetches: list[str]) -> None:
        """upstream/fetch/<sha256> (R171), each the module's pin and, with a checksums URL, its line in the release's
        checksums file (sha256sum -c, as beszel's before the site layer)."""
        inp, site = self.inputs, self.site
        up = f"{inp}/upstream"
        u = f"{up}/fetch"
        try:
            os.makedirs(u, exist_ok=True)
        except OSError:
            raise Fail(f"cannot create {u}") from None
        for name in _globbed(up):
            if name == "fetch":
                continue
            log(f"fetch: dropping upstream/{name} (not upstream/fetch/)")
            rm_rf(f"{up}/{name}")
        wanted = set()
        for line in fetches:  # cut -f4
            f = line.split("\t")
            wanted.add(line if len(f) == 1 else f[3] if len(f) > 3 else "")
        for name in _globbed(u):
            o = f"{u}/{name}"
            if name in wanted and os.path.isfile(o) and not os.path.islink(o):
                continue
            log(f"fetch: dropping upstream/fetch/{name} (no module's [fetch] pins it)")
            rm_rf(o)

        def pin_conf(m: str) -> str:
            """The module.conf that pins its [fetch]es, upstream (modules/) or the site's own (mod_all's order)."""
            if os.path.isfile(f"{self.src}/modules/{m}/module.conf"):
                return f"modules/{m}/module.conf"
            return f"sites/{site}/modules/{m}/module.conf"

        d = f"{self.ft}/dl"
        for line in fetches:
            # `IFS=<tab> read -r m n v pin url sums`: tabs are IFS white space (a run is one separator, the ends are
            # trimmed) and the last field takes the rest of the line
            m, n, v, pin, url, sums = (re.split(r"\t+", line.strip("\t"), maxsplit=5) + [""] * 6)[:6]
            if not m:
                continue
            f = f"{u}/{pin}"
            if os.path.isfile(f):
                if sha(f) != pin:
                    raise Fail(f"upstream/fetch/{pin} (module {m}, fetch {n}) does not match its pin, the sha256 in "
                               f"{pin_conf(m)}: a kept file changed")
                log(f"fetch: upstream {m}/{n} {v} {pin} (kept)")
                continue
            try:
                rm_rf(d)
                os.mkdir(d)
            except OSError:
                raise Fail(f"cannot create {d}") from None
            b = url.rsplit("/", 1)[-1]
            if b in ("", ".", ".."):
                raise Fail(f"module {m}, fetch {n}: no file name in {url}")
            if call(["curl", "-fsSL", "--retry", "3", "-o", f"{d}/{b}", url]).returncode:
                raise Fail(f"download of {m}/{n} ({url}) failed")
            if sums != "-":
                sb = sums.rsplit("/", 1)[-1]
                if call(["curl", "-fsSL", "--retry", "3", "-o", f"{d}/.checksums", sums]).returncode:
                    raise Fail(f"download of {m}/{n}'s checksums file ({sums}) failed")
                # the one line naming the download (sha256sum's text or binary mark); none, or two, is a failure
                text = Path(f"{d}/.checksums").read_bytes().decode("utf-8", "surrogateescape")
                named = [x for x in lines(text) if (_AWK_FS.split(x.strip(" \t")) + ["", ""])[1] in (b, "*" + b)]
                if len(named) != 1:
                    raise Fail(f"{m}/{n}: {sb} has no line for {b} (or more than one)")
                sumline = (named[0] + "\n").encode("utf-8", "surrogateescape")
                check = call(["sha256sum", "-c", "-"], cwd=d, input=sumline, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
                if check.returncode:
                    raise Fail(f"{m}/{n}: {b} fails {sb}")
            if sha(f"{d}/{b}") != pin:
                raise Fail(f"{m}/{n}: {b} does not match the pin, the sha256 in {pin_conf(m)}")
            try:
                shutil.move(f"{d}/{b}", f)
            except OSError:
                raise Fail(f"cannot move {b} to upstream/fetch/{pin}") from None
            log(f"fetch: upstream {m}/{n} {v} {pin}")
        rm_rf(d)

    # ---------------------------------------------------------------- 7: inputs.list
    def inputs_list(self) -> None:
        """inputs.list: `sha256  relpath` of every regular file under repo/ and upstream/, inputs.date and inputs.key,
        in byte order (find -type f | LC_ALL=C sort | xargs sha256sum), written last."""
        inp = self.inputs
        starts = ["repo", "upstream", "inputs.date"] + (["inputs.key"] if os.path.exists(f"{inp}/inputs.key") else [])
        files = []
        try:
            for s in starts:
                st = os.lstat(f"{inp}/{s}")
                if stat.S_ISREG(st.st_mode):
                    files.append(s)
                elif stat.S_ISDIR(st.st_mode):
                    for dirpath, dirnames, filenames in os.walk(f"{inp}/{s}"):
                        for name in dirnames + filenames:
                            p = os.path.join(dirpath, name)
                            if stat.S_ISREG(os.lstat(p).st_mode):
                                files.append(os.path.relpath(p, inp))
            files.sort(key=os.fsencode)
            with open(f"{inp}/inputs.list.tmp", "w", encoding="utf-8", errors="surrogateescape") as out:
                for p in files:
                    out.write(f"{sha(f'{inp}/{p}')}  {p}\n")
            os.replace(f"{inp}/inputs.list.tmp", f"{inp}/inputs.list")
        except OSError:
            raise Fail("writing inputs.list failed") from None
        du = call(["du", "-sk", inp], stdout=subprocess.PIPE).stdout.decode().split("\t")[0]
        log(f"fetch: inputs.list {len(files)} files, {du} KiB")


def _index_entries(idx: str) -> dict[str, tuple[str, str]]:
    """The APKINDEX member of IDX as {"<P>-<V>.apk": (C, S)}, one per entry with all four fields; {} when IDX has none
    (no file, no member: nothing is reused from it)."""
    r = call(["tar", "-xzOf", idx, "APKINDEX"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r.returncode:
        return {}
    out = {}
    for block in r.stdout.decode("utf-8", "surrogateescape").split("\n\n"):
        f = dict(x.split(":", 1) for x in block.split("\n") if len(x) > 1 and x[1] == ":")
        if all(k in f for k in "PVCS"):
            out[f"{f['P']}-{f['V']}.apk"] = (f["C"], f["S"])
    return out


def _sums(p: str) -> dict[str, str] | None:
    """A `sha256  relpath` list (inputs.list) as {relpath: sha256}, its other lines ignored; None when P cannot be
    read."""
    try:
        text = Path(p).read_text(encoding="utf-8", errors="surrogateescape")
    except OSError:
        return None
    return {m.group(2): m.group(1) for m in (re.fullmatch(r"([0-9a-f]{64})  (.+)", x) for x in lines(text)) if m}


def _pkgname(f: str) -> str:
    """The package name of an apk's file name, <name>-<version>-r<n>.apk (a version holds no '-')."""
    m = re.fullmatch(r"(.+)-[^-]+-r[0-9]+\.apk", f)
    if not m:
        raise Fail(f"cannot read a package name in {f}")
    return m.group(1)


def _globbed(d: str) -> list[str]:
    """The names `D/* D/.[!.]*` expand to: the visible ones sorted, then the hidden ones but `..*`."""
    try:
        names = os.listdir(d)
    except OSError:
        return []
    return sorted(x for x in names if not x.startswith(".")) + sorted(x for x in names if x.startswith(".")
                                                                      and not x.startswith(".."))


def _nonempty(p: str) -> bool:
    """[ -s P ]"""
    try:
        return os.stat(p).st_size > 0
    except OSError:
        return False


def run(argv: list[str]) -> int:
    """The fetch, its scratch dir under TMPDIR removed and its outputs given to HOST_UID on every exit."""
    try:
        ft = tempfile.mkdtemp(prefix="fetch.", dir=os.environ.get("TMPDIR") or "/tmp")
    except OSError:
        print("build: ERROR: mktemp failed", file=sys.stderr, flush=True)
        return 1
    f = Fetch(ft)
    try:
        return f.run(argv)
    except (Fail, OSError) as e:  # an OSError is a write or a read the sh original would have failed on too
        print(f"build: ERROR: {e}", file=sys.stderr, flush=True)
        return 1
    finally:
        shutil.rmtree(ft, ignore_errors=True)
        try:
            f.ash("own_outputs", f.inputs)
        except Fail as e:
            print(f"build: ERROR: {e}", file=sys.stderr, flush=True)


def main(argv: list[str]) -> int:
    sys.stdout.reconfigure(line_buffering=True, errors="surrogateescape")
    sys.stderr.reconfigure(errors="surrogateescape")
    return run(argv)
