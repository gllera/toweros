"""tw compare-roots [--strict] OLD_CPIO_ZST NEW_CPIO_ZST ALLOW: how an image change is accepted (R171): the image
built before the change and after it must be one tree but for what the allow file names. This unpacks two
rootfs.cpio.zst, lists every path's type, mode, owner and content (sha256, or the link target), and prints each
difference the allow file does not cover. --strict (two builds of one commit, R191) holds the archives themselves too:
their names in one order, and each entry the allow file does not name byte for byte, header (every field: ino, mode,
uid, gid, nlink, mtime, filesize, the device's and rdev's major and minor, namesize, check), name, data and padding.

Usage:   tools/compare-roots.sh [--strict] OLD_CPIO_ZST NEW_CPIO_ZST ALLOW   (a wrapper: tools/tw compare-roots …)
Writes:  stdout, one line per uncovered difference:
           added PATH | removed PATH | changed PATH (what differs)
         (a content difference under an active/lines/union/except rule carries the first lines of a diff); with
         --strict also
           order N (OLD_NAME -> NEW_NAME)   the first place the names' order differs, N from 1 (`-` past an end)
           entry NAME (what differs)        an entry of both, named by no allow entry, whose bytes differ: each
                                            field "FIELD OLD -> NEW", "data differs", or "bytes differ" (padding)
         Scratch dirs under $TMPDIR, removed on every exit path. Nothing else.
Exit:    0 no uncovered difference, 1 some, 2 refused with nothing compared: usage, not root, an unreadable or
         malformed argument (an allow line, a path glob that is no glob), no scratch dir, or an archive that is not
         newc, has a malformed header or size (a name size over 4096 or with a NUL inside, data on an entry that is
         neither a file nor a link, a link over 4095 bytes), holds data after its trailer, an absolute or `..`
         name, a name with a tab, a name twice, a name below one of its links, or that BusyBox `cpio -t` reads
         differently from the parser.
Needs:   root (the owners must survive the unpack), zstd, cpio, grep, diff.
Env:     TMPDIR (/tmp) where the unpacked trees go.

ALLOW: one entry a line; a line whose first non-blank is `#` is a comment (every entry carries one saying why).
The value is everything after the keyword, so a path or a pattern may hold spaces.
  pkg NAME             a path NEW's apk db (lib/apk/db/installed: P:, F:, R:) gives to NAME may be added, only when
                       OLD's db lacks NAME (a package OLD has never excuses anything)
  path GLOB            a path matching the `case` glob may be added, changed or removed (`DIR/*` covers DIR's addition
                       or removal too, never a change to it)
  active PATH          compared as active lines (comments and blanks dropped, blanks collapsed), in order
  lines PATH           the same, as a sorted set
  union OLDPATH NEWPATH...   OLDPATH's active lines, sorted, equal the sorted union of the NEWPATHs'; a NEWPATH
                       that is added is covered by the entry when it holds
  except PATH ERE      lines matching ERE dropped on both sides, the rest compared in order
active, lines, union and except relax the content only: type, mode and owner are still compared. Under --strict, the
bytes of an entry whose path a path glob or a pkg covers, or that an active, lines, except or union entry names, are
left to the comparison of the trees; its name's place in the archive's order is held all the same, as every name's.
Paths are compared byte-wise; a name holding a tab is refused. The ERE is grep -E's (the filtering is grep's own).

The archive's names are read by the newc parser below, before anything is unpacked (BusyBox `cpio -t` strips a leading
/ and cannot be trusted with them); the unpack is `zstd -dc | cpio -idm` into the scratch dir.
"""

import hashlib
import os
import re
import shutil
import signal
import stat
import string
import subprocess
import sys
import tempfile

PROG = "compare-roots.sh"
USAGE = f"usage: {PROG} [--strict] OLD_CPIO_ZST NEW_CPIO_ZST ALLOW"
# POSIX [:space:]; the shell splits a rule line on space, tab and newline only
SPACE = " \t\n\v\f\r"
SPLIT = re.compile(r"[ \t\n]+")
COLLAPSE = re.compile(rb"[ \t\n\v\f\r]+")

TYPE_NAMES = ((stat.S_ISREG, "regular file"), (stat.S_ISDIR, "directory"), (stat.S_ISLNK, "symbolic link"),
              (stat.S_ISCHR, "character special file"), (stat.S_ISBLK, "block special file"),
              (stat.S_ISFIFO, "fifo"), (stat.S_ISSOCK, "socket"))


class Refused(Exception):
    """Exit 2: nothing compared."""


# ------------------------------------------------------------------ the archive's names (newc)
HEADER = re.compile(rb"07070[12][0-9A-Fa-f]{104}")
MAX_NAME = 4096  # BusyBox keeps the low 13 bits of a name size; the longest path is PATH_MAX
MAX_LINK = 4095  # and of a symlink's size


def newc_entries(path: str):
    """Yield (name, mode, nlink, size) of every entry of the newc archive PATH up to its trailer, name as bytes. Reads only the
    headers. Raises ValueError (its text is the reason) when it is no newc archive, or one that BusyBox `cpio -i`
    could read differently from this: a header that is not 110 bytes of magic and hex digits, a name size over 4096
    or a name holding a NUL before its last byte, a size on anything but a regular file or a symlink (`cpio -i`
    never reads a directory's data), a symlink size over 4095 (it keeps 13 bits), data after the trailer."""
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        while True:
            h = f.read(110)
            if len(h) < 110 or not HEADER.fullmatch(h):
                raise ValueError("not a cpio archive")
            v = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
            mode, filesize, namesize = v[1], v[6], v[11]
            if namesize == 0 or namesize > MAX_NAME:
                raise ValueError("not a cpio archive (a name size out of range)")
            raw = f.read(namesize)
            if len(raw) < namesize or not raw.endswith(b"\0") or b"\0" in raw[:-1]:
                raise ValueError("not a cpio archive (a name without its NUL, or with one inside)")
            name = raw[:-1]
            f.seek((-(110 + namesize)) % 4, os.SEEK_CUR)
            if name == b"TRAILER!!!":
                while chunk := f.read(1 << 16):
                    if chunk.count(0) != len(chunk):
                        raise ValueError("holds data after its trailer")
                return
            if filesize and not (stat.S_ISREG(mode) or stat.S_ISLNK(mode)):
                raise ValueError("not a cpio archive (data on an entry that is neither a file nor a link)")
            if stat.S_ISLNK(mode) and filesize > MAX_LINK:
                raise ValueError("not a cpio archive (a link target out of range)")
            yield name, mode, v[4], filesize
            f.seek(filesize + (-filesize) % 4, os.SEEK_CUR)
            if f.tell() > size:
                raise ValueError("not a cpio archive")


def norm(name: bytes) -> tuple[bytes, ...]:
    return tuple(c for c in name.split(b"/") if c not in (b"", b"."))


def check_names(label: str, entries: list[tuple[bytes, int]]) -> None:
    """Refuse (Refused) an absolute name, a `..` component, a tab, a name given twice (after `./` and `//` are
    folded), or a name below one of the archive's links."""
    for name, *_ in entries:
        if name.startswith(b"/") or b".." in name.split(b"/"):
            raise Refused(f"{label}: holds an absolute or .. name")
    for name, *_ in entries:
        if b"\t" in name:
            raise Refused(f"{label}: holds a name with a tab")
    parts = [norm(e[0]) for e in entries]
    seen: set[tuple[bytes, ...]] = set()
    for p in parts:
        if p and p in seen:
            raise Refused(f"{label}: holds the name {os.fsdecode(b'/'.join(p))} twice")
        seen.add(p)
    links = {p for p, e in zip(parts, entries) if stat.S_ISLNK(e[1])}
    if links:
        for p in parts:
            if any(p[:i] in links for i in range(1, len(p))):
                raise Refused(f"{label}: holds a name below a link of the archive")


def backstop(label: str, cpio: str, entries: list[tuple[bytes, int, int, int]]) -> None:
    """Refuse (Refused) unless the lines of BusyBox's own `cpio -t` on the stream EQUAL the parser's names, less the
    regular entries of nlink > 1 and size 0 (the deferred hard links, which -t does not print), in order and with
    their multiplicity. The limit: -t cannot see a hidden deferred hard link, nor data hidden in a directory or
    device entry; those classes rest on newc_entries' strict checks alone."""
    with open(cpio, "rb") as inp:
        t = subprocess.run(["cpio", "-t"], stdin=inp, capture_output=True)
    want = b"".join(n + b"\n" for n, mode, nlink, size in entries if not (stat.S_ISREG(mode) and nlink > 1 and not size))
    if t.returncode != 0 or t.stdout != want:
        raise Refused(f"{label}: cpio and the parser read different names")


def unpack(zst: str, dest: str, wk: str, strict: bool = False) -> list:
    """ZST unpacked into DEST, after its names pass; with STRICT, its newc_records ([] without)."""
    cpio = os.path.join(wk, "cpio")
    with open(cpio, "wb") as out:
        if subprocess.run(["zstd", "-dc", zst], stdout=out, stderr=subprocess.DEVNULL).returncode != 0:
            raise Refused(f"{zst}: does not decompress")
    try:
        entries = list(newc_entries(cpio))
    except ValueError as e:
        raise Refused(f"{zst}: {e}") from None
    check_names(zst, entries)
    backstop(zst, cpio, entries)
    with open(cpio, "rb") as inp:
        r = subprocess.run(["cpio", "-idm"], stdin=inp, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=dest)
    if r.returncode != 0:
        raise Refused(f"{zst}: does not unpack")
    records = newc_records(cpio) if strict else []
    os.unlink(cpio)
    return records


# ------------------------------------------------------------------ --strict: the archive's entries, byte for byte
FIELDS = ("ino", "mode", "uid", "gid", "nlink", "mtime", "filesize", "devmajor", "devminor", "rdevmajor", "rdevminor",
          "namesize", "check")


def newc_records(path: str) -> list[tuple[bytes, tuple[int, ...], str, str]]:
    """(name, the 13 header fields, the data's sha256, the sha256 of the entry's every byte: header, name, padding,
    data, padding) of each entry of PATH in its order, the trailer included. PATH is one newc_entries accepted."""
    out = []
    with open(path, "rb") as f:
        while True:
            h = f.read(110)
            v = tuple(int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13))
            area = f.read(v[11] + (-(110 + v[11])) % 4)
            data = f.read(v[6])
            pad = f.read((-v[6]) % 4)
            name = area[:v[11] - 1]
            out.append((name, v, hashlib.sha256(data).hexdigest(), hashlib.sha256(h + area + data + pad).hexdigest()))
            if name == b"TRAILER!!!":
                return out


def strict_report(old: list, new: list, names, out) -> int:
    """OLD's and NEW's newc_records compared: the first place their names' order differs, then each entry of both whose
    path NAMES (a path, as tree_list keys it) does not name and whose bytes differ. 1 when OUT was given a line."""
    bad = 0
    on, nn = [r[0] for r in old], [r[0] for r in new]
    if on != nn:
        i = next((i for i, (a, b) in enumerate(zip(on, nn)) if a != b), min(len(on), len(nn)))
        a, b = (os.fsdecode(x[i]) if i < len(x) else "-" for x in (on, nn))
        out(f"order {i + 1} ({a} -> {b})")
        bad = 1
    newer = {r[0]: r for r in new}
    for name, f, dsum, rsum in old:
        n = newer.get(name)
        if n is None or n[3] == rsum or names(os.fsdecode(b"/".join(norm(name)))):
            continue
        why = "".join(f" {k} {a} -> {b};" for k, a, b in zip(FIELDS, f, n[1]) if a != b)
        if n[2] != dsum:
            why += " data differs;"
        out(f"entry {os.fsdecode(name)} ({why.lstrip() or 'bytes differ;'})")
        bad = 1
    return bad


# ------------------------------------------------------------------ one record a path: type, mode, owner, content
def sha256_of(p: str) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while b := f.read(1 << 20):
            h.update(b)
    return h.hexdigest()


def record(p: str, st: os.stat_result) -> tuple[str, str, str, str]:
    t = next((n for test, n in TYPE_NAMES if test(st.st_mode)), "unknown")
    content = "-"
    try:
        if stat.S_ISREG(st.st_mode):
            content = sha256_of(p)
        elif stat.S_ISLNK(st.st_mode):
            content = os.fsdecode(os.readlink(p))
        elif stat.S_ISCHR(st.st_mode) or stat.S_ISBLK(st.st_mode):
            content = f"{os.major(st.st_rdev):x}:{os.minor(st.st_rdev):x}"
    except OSError:
        pass
    return t, format(st.st_mode & 0o7777, "o"), f"{st.st_uid}:{st.st_gid}", content


def tree_list(root: str) -> dict[str, tuple[str, str, str, str]]:
    out: dict[str, tuple[str, str, str, str]] = {}
    stack = [""]
    while stack:
        rel = stack.pop()
        with os.scandir(os.path.join(root, rel) if rel else root) as it:
            for e in it:
                r = os.path.join(rel, e.name) if rel else e.name
                st = e.stat(follow_symlinks=False)
                out[r] = record(e.path, st)
                if stat.S_ISDIR(st.st_mode):
                    stack.append(r)
    return out


# ------------------------------------------------------------------ the allow file
CLASSES = {"alnum": "a-zA-Z0-9", "alpha": "a-zA-Z", "digit": "0-9", "lower": "a-z", "upper": "A-Z",
           "space": " \\t\\n\\r\\f\\v", "punct": re.escape(string.punctuation), "xdigit": "0-9A-Fa-f"}


def bracket(g: str, i: int) -> tuple[str, int] | None:
    """The bracket expression whose body starts at g[i] (after the `[`): (its regex, the index after its `]`), or None
    when it is never closed (the `[` is then a plain character). Supports `!` or `^`, a leading `]`, ranges, \\x and
    the POSIX classes [:alnum:] [:alpha:] [:digit:] [:lower:] [:upper:] [:space:] [:punct:] [:xdigit:]; any other
    [:name:] raises ValueError."""
    j = i
    neg = g[j:j + 1] in ("!", "^")
    j += neg
    items, first = [], True
    while j < len(g):
        c = g[j]
        if c == "]" and not first:
            return "[" + ("^" if neg else "") + "".join(items) + "]", j + 1
        first = False
        if g.startswith("[:", j):
            k = g.find(":]", j + 2)
            if k >= 0:
                name = g[j + 2:k]
                if name not in CLASSES:
                    raise ValueError(f"unknown character class [:{name}:]")
                items.append(CLASSES[name])
                j = k + 2
                continue
        if c == "\\" and j + 1 < len(g):
            j += 1
            c = g[j]
        elif c == "-" and items and j + 1 < len(g) and g[j + 1] != "]":
            items.append("-")  # a range a-z
            j += 1
            continue
        items.append(re.escape(c))
        j += 1
    return None


def glob_re(g: str) -> re.Pattern[str]:
    """A sh `case` pattern: * ? [set] [!set] and \\x; `*` and `?` match `/` too. ValueError on an unknown [:class:]."""
    out, i = [], 0
    while i < len(g):
        c = g[i]
        i += 1
        if c == "*":
            out.append(".*")
        elif c == "?":
            out.append(".")
        elif c == "\\" and i < len(g):
            out.append(re.escape(g[i]))
            i += 1
        elif c == "[" and (b := bracket(g, i)):
            out.append(b[0])
            i = b[1]
        else:
            out.append(re.escape(c))
    return re.compile("".join(out), re.DOTALL)


def valid_ere(ere: str) -> bool:
    r = subprocess.run(["grep", "-Eq", "--", ere], input=b"x\n", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return r.returncode <= 1


def parse_allow(path: str) -> list[tuple[str, str]]:
    with open(path, "rb") as f:
        text = f.read().decode("utf-8", "surrogateescape")
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    rules = []
    for n, line in enumerate(lines, 1):
        line = line[:-1] if line.endswith("\r") else line
        words = [w for w in SPLIT.split(line) if w]
        if not words or words[0].startswith("#"):
            continue
        kw = words[0]
        rest = line.lstrip(SPACE)[len(kw):].strip(SPACE)
        where = f"{path}:{n}"
        if kw == "pkg":
            if len(words) != 2:
                raise Refused(f"{where}: pkg takes one name")
        elif kw in ("path", "active", "lines"):
            if not rest:
                raise Refused(f"{where}: {kw} needs a value")
            if kw == "path":
                try:
                    glob_re(rest)
                except (ValueError, re.error) as e:
                    raise Refused(f"{where}: path: {e}") from None
        elif kw == "union":
            if len(words) < 3:
                raise Refused(f"{where}: union needs OLDPATH and at least one NEWPATH")
        elif kw == "except":
            if len(words) < 3:
                raise Refused(f"{where}: except needs PATH and an ERE")
            ere = rest.lstrip(SPACE)[len(words[1]):].lstrip(SPACE)
            if not valid_ere(ere):
                raise Refused(f"{where}: except: not a valid ERE: {ere}")
        else:
            raise Refused(f"{where}: unknown keyword {kw}")
        rules.append((kw, rest))
    return rules


# ------------------------------------------------------------------ the comparison
def norm_active(data: bytes) -> list[bytes]:
    """Comments and blanks dropped, blanks collapsed, in order."""
    out = []
    for ln in data.split(b"\n"):
        ln = COLLAPSE.sub(b" ", ln)
        ln = ln[1:] if ln.startswith(b" ") else ln
        ln = ln[:-1] if ln.endswith(b" ") else ln
        if ln and not ln.startswith(b"#"):
            out.append(ln)
    return out


def is_regular(p: str) -> bool:
    try:
        return stat.S_ISREG(os.lstat(p).st_mode)
    except OSError:
        return False


def read(p: str) -> bytes:
    with open(p, "rb") as f:
        return f.read()


class Comparer:
    def __init__(self, old_dir: str, new_dir: str, wk: str, rules: list[tuple[str, str]]):
        self.od, self.nd, self.wk, self.rules = old_dir, new_dir, wk, rules
        self.old = tree_list(old_dir)
        self.new = tree_list(new_dir)
        self.globs = [(glob_re(r), r) for k, r in rules if k == "path"]
        self.pkgpaths = self.pkg_paths()
        self.cdiff = ""
        self.relaxed = False

    def pkg_paths(self) -> set[str]:
        names = set()
        odb = os.path.join(self.od, "lib/apk/db/installed")
        have = {ln[2:] for ln in read(odb).decode("utf-8", "surrogateescape").split("\n") if ln.startswith("P:")} \
            if is_regular(odb) else set()
        for k, r in self.rules:
            if k == "pkg" and r not in have:
                names.add(r)
        ndb = os.path.join(self.nd, "lib/apk/db/installed")
        out: set[str] = set()
        if not names or not is_regular(ndb):
            return out
        on, d = False, ""
        for ln in read(ndb).decode("utf-8", "surrogateescape").split("\n"):
            if ln.startswith("P:"):
                on, d = ln[2:] in names, ""
            elif ln.startswith("F:"):
                d = ln[2:]
                if on and d:
                    out.add(d)
            elif ln.startswith("R:") and on:
                out.add((d + "/" if d else "") + ln[2:])
        return out

    # -- content relaxations
    def _diff(self, a: list[bytes], b: list[bytes]) -> str:
        pa, pb = os.path.join(self.wk, "c.old"), os.path.join(self.wk, "c.new")
        for p, ls in ((pa, a), (pb, b)):
            with open(p, "wb") as f:
                f.write(b"".join(x + b"\n" for x in ls))
        # relative names, so the header is the same every run (the shell original printed the scratch dir's)
        r = subprocess.run(["diff", "c.old", "c.new"], capture_output=True, cwd=self.wk)
        return "\n".join("    " + ln for ln in r.stdout.decode("utf-8", "replace").splitlines()[:12])

    def content_equal(self, kw: str, p: str, *args: str) -> bool:
        """True when the files agree under the relaxation; on False self.cdiff says how they differ."""
        miss = ""
        if kw == "union":
            if not is_regular(os.path.join(self.od, p)):
                miss = p
            for n in args:
                if not is_regular(os.path.join(self.nd, n)):
                    miss = n
        elif not (is_regular(os.path.join(self.od, p)) and is_regular(os.path.join(self.nd, p))):
            miss = p
        if miss:
            self.cdiff = f"    not a regular file in both trees: {miss}"
            return False
        op, np_ = os.path.join(self.od, p), os.path.join(self.nd, p)
        if kw == "active":
            a, b = norm_active(read(op)), norm_active(read(np_))
        elif kw == "lines":
            a, b = sorted(set(norm_active(read(op)))), sorted(set(norm_active(read(np_))))
        elif kw == "except":
            a, b = (self.grep_v(args[0], f) for f in (op, np_))
            if a is None or b is None:
                self.cdiff = "    grep failed on the ERE"
                return False
        else:
            a = sorted(set(norm_active(read(op))))
            b = sorted({ln for n in args for ln in norm_active(read(os.path.join(self.nd, n)))})
        if a == b:
            return True
        self.cdiff = self._diff(a, b)
        return False

    @staticmethod
    def grep_v(ere: str, path: str) -> list[bytes] | None:
        r = subprocess.run(["grep", "-Ev", "--", ere, path], capture_output=True)
        if r.returncode > 1:
            return None
        return r.stdout.split(b"\n")[:-1] if r.stdout else []

    # -- the entries
    def try_rule(self, kw: str, rest: str, kind: str, p: str, o: tuple, n: tuple) -> int:
        """0 the entry covers the difference, 1 it applies and does not, 2 it does not apply."""
        words = [w for w in SPLIT.split(rest) if w]
        if kw in ("active", "lines"):
            if rest != p:
                return 2
        elif kw == "except":
            first = re.split(r"[ \t]", rest, maxsplit=1)[0]
            if first != p:
                return 2
            ere = rest[len(first):].lstrip(SPACE)
        elif kw == "union":
            if words[0] != p:
                # a NEWPATH OLD lacks: covered when the union holds
                if kind != "added" or p not in words:
                    return 2
                return 0 if self.content_equal("union", words[0], *words[1:]) else 1
        else:
            return 2
        self.relaxed = True
        if kind != "changed" or o[0] != "regular file" or n[0] != "regular file":
            return 1
        if kw == "except":
            same = self.content_equal("except", p, ere)
        elif kw == "union":
            same = self.content_equal("union", words[0], *words[1:])
        else:
            same = self.content_equal(kw, p)
        if o[1:3] != n[1:3]:
            return 1
        return 0 if same else 1

    def names(self, p: str) -> bool:
        """Whether an allow entry names P (--strict leaves its bytes to the comparison of the trees): a path glob or a
        pkg path covers it, or it is the path of an active, lines, except or union entry."""
        if p in self.pkgpaths or any(rx.fullmatch(p) for rx, _ in self.globs):
            return True
        for kw, rest in self.rules:
            if kw in ("active", "lines") and rest == p:
                return True
            if kw == "except" and re.split(r"[ \t]", rest, maxsplit=1)[0] == p:
                return True
            if kw == "union" and p in [w for w in SPLIT.split(rest) if w]:
                return True
        return False

    def covered(self, kind: str, p: str, o: tuple, n: tuple) -> bool:
        for rx, r in self.globs:
            if rx.fullmatch(p):
                return True
            # DIR/* covers DIR itself, the directory that comes with its first file
            if r.endswith("/*") and kind != "changed" and p == r[:-2]:
                return True
        if kind == "added" and p in self.pkgpaths:
            return True
        for kw, rest in self.rules:
            c = self.try_rule(kw, rest, kind, p, o, n)
            if c != 2:
                return c == 0
        return False

    def report(self, out) -> int:
        dash = ("-",) * 4
        diffs = []
        for p, o in self.old.items():
            if p not in self.new:
                diffs.append(("removed", p, o, dash))
            elif o != self.new[p]:
                diffs.append(("changed", p, o, self.new[p]))
        diffs += [("added", p, dash, n) for p, n in self.new.items() if p not in self.old]
        diffs.sort(key=lambda d: os.fsencode(d[1]))
        bad = 0
        for kind, p, o, n in diffs:
            self.cdiff, self.relaxed = "", False
            if self.covered(kind, p, o, n):
                continue
            bad = 1
            if kind != "changed":
                out(f"{kind} {p}")
                continue
            why = ""
            if o[0] != n[0]:
                why += f" type {o[0]} -> {n[0]};"
            if o[1] != n[1]:
                why += f" mode {o[1]} -> {n[1]};"
            if o[2] != n[2]:
                why += f" owner {o[2]} -> {n[2]};"
            if self.cdiff:
                why += " content differs;"
            elif o[3] != n[3] and not self.relaxed:
                why += f" content {o[3]} -> {n[3]};"
            out(f"changed {p} ({why.lstrip()})")
            if self.cdiff:
                out(self.cdiff)
        return bad


def make_scratch(n: int) -> list[str]:
    """N scratch dirs under $TMPDIR (/tmp); Refused when it cannot make them (those it made are removed)."""
    base = os.environ.get("TMPDIR") or "/tmp"
    dirs: list[str] = []
    try:
        for _ in range(n):
            dirs.append(tempfile.mkdtemp(prefix="compare-roots.", dir=base))
    except OSError as e:
        cleanup(dirs)
        raise Refused(f"{base}: cannot make a scratch dir: {e.strerror}") from None
    return dirs


def cleanup(dirs: list[str]) -> None:
    """Remove DIRS. SIGINT and SIGTERM wait until all are gone, then arrive (the handler or the default runs)."""
    old = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
    try:
        for d in dirs:
            shutil.rmtree(d, ignore_errors=True)
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, old)


def with_scratch(n: int, work):
    """WORK(dirs) with N scratch dirs, all removed on every way out. SIGINT and SIGTERM are held back while the dirs
    are made, so a signal never finds some made and not yet covered; it arrives once they are."""
    dirs: list[str] = []
    try:
        old = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
        try:
            dirs.extend(make_scratch(n))
        finally:
            signal.pthread_sigmask(signal.SIG_SETMASK, old)
        return work(dirs)
    finally:
        cleanup(dirs)


def run(old_z: str, new_z: str, allow: str, strict: bool = False) -> int:
    if os.getuid() != 0:
        raise Refused("run it as root (the owners are part of the comparison)")
    for f in (old_z, new_z, allow):
        if not os.path.isfile(f):
            raise Refused(f"{f}: no such file")
    for c in ("zstd", "cpio", "grep", "diff"):
        if not shutil.which(c):
            raise Refused(f"{c}: not found")

    def work(dirs: list[str]) -> int:
        old_d, new_d, wk = dirs
        rules = parse_allow(allow)
        old_r = unpack(old_z, old_d, wk, strict)
        new_r = unpack(new_z, new_d, wk, strict)
        cmp = Comparer(old_d, new_d, wk, rules)

        def out(s: str) -> None:
            sys.stdout.buffer.write(os.fsencode(s) + b"\n")

        bad = cmp.report(out)
        if strict:
            bad |= strict_report(old_r, new_r, cmp.names, out)
        sys.stdout.buffer.flush()
        return bad

    return with_scratch(3, work)


def main(argv: list[str]) -> int:
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        strict = bool(argv) and argv[0] == "--strict"
        if len(argv) - strict != 3:
            raise Refused(USAGE)
        return run(*argv[strict:], strict=strict)
    except Refused as e:
        sys.stderr.write(f"compare-roots: {e}\n")
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
