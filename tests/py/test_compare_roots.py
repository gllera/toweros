"""tools/towerdev/compare_roots.py (tw compare-roots): the newc parser and its refusals, the allow globs and the
cleanup, without cpio or root. tests/compare-roots.test.sh (the builder image, as root) is the acceptance: the
whole tool against BusyBox cpio, and against the report the shell original printed for a mixture of changes."""

import contextlib
import io
import os
import shutil
import signal
import tempfile
import unittest
from pathlib import Path

from towerdev import compare_roots as cr

REPO = Path(__file__).resolve().parents[2]


def ent(name: bytes, mode: int, data: bytes = b"", *, namesize=None, filesize=None, area=None, fields=None) -> bytes:
    """One newc entry, as the shell test's ent() makes it; the keywords lie about a size or replace a header field."""
    ns = len(name) + 1 if namesize is None else namesize
    fs = len(data) if filesize is None else filesize
    h = b"070701" + b"".join(b"%08x" % v for v in (1, mode, 0, 0, 1, 0, fs, 0, 0, 0, 0, ns, 0))
    for i, v in (fields or {}).items():
        h = h[:6 + 8 * i] + v + h[14 + 8 * i:]
    a = name + b"\0" if area is None else area
    return h + a + b"\0" * (-(110 + len(a)) % 4) + data + b"\0" * (-len(data) % 4)


class NewcNames(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-cr.")
        self.addCleanup(d.cleanup)
        self.d = Path(d.name)

    def archive(self, *entries: bytes, tail: bytes = b"\0" * 512) -> str:
        p = self.d / "a.cpio"
        p.write_bytes(b"".join(entries) + ent(b"TRAILER!!!", 0) + tail)
        return str(p)

    def names(self, *entries: bytes) -> list[tuple[bytes, int]]:
        return [e[:2] for e in cr.newc_entries(self.archive(*entries))]

    def test_newc_names_parsed_without_cpio(self):
        got = self.names(ent(b"etc", 0o40755), ent(b"etc/hostname", 0o100644, b"tower\n"),
                         ent(b"usr/bin/sh", 0o120777, b"busybox"), ent(b"odd name\\x", 0o100644, b"12345"))
        self.assertEqual(got, [(b"etc", 0o40755), (b"etc/hostname", 0o100644), (b"usr/bin/sh", 0o120777),
                               (b"odd name\\x", 0o100644)])
        cr.check_names("a", got)
        # hostile names are refused from the parser's result alone: nothing is unpacked
        for n in (b"../evil", b"etc/../../evil", b"/abs", b"a\tb"):
            with self.assertRaises(cr.Refused, msg=n):
                cr.check_names("a", self.names(ent(n, 0o100644)))
        with self.assertRaisesRegex(cr.Refused, "below a link"):
            cr.check_names("a", self.names(ent(b"./a", 0o120777, b"/x"), ent(b"a/f", 0o100644, b"pwn")))
        # the link may come after its child
        with self.assertRaisesRegex(cr.Refused, "below a link"):
            cr.check_names("a", self.names(ent(b"a/f", 0o100644), ent(b"a", 0o120777)))
        # a link and a sibling with a common prefix is no match
        cr.check_names("a", self.names(ent(b"a", 0o120777, b"/x"), ent(b"ab/f", 0o100644)))
        # not newc: junk, bad hex, no trailer
        for bad in (b"", b"junk" * 40, b"070701" + b"zz" * 52 + b"x", ent(b"x", 0o100644, b"abc")):
            (self.d / "b").write_bytes(bad)
            with self.assertRaises(ValueError, msg=bad):
                list(cr.newc_entries(str(self.d / "b")))

    def refused(self, *entries: bytes, tail: bytes = b"\0" * 512):
        return self.assertRaises(ValueError, lambda: list(cr.newc_entries(self.archive(*entries, tail=tail))))

    def test_what_busybox_reads_differently_is_refused(self):
        hidden = ent(b"../HIDDEN", 0o100644, b"pwn")
        # a name size wider than 13 bits (BusyBox keeps the low 13), a directory with data, a wide symlink size
        self.refused(ent(b"d", 0o40755, namesize=0x2002, area=b"d\0" + hidden + b"\0" * 0x2000))
        self.refused(ent(b"d", 0o40755, hidden))
        self.refused(ent(b"s", 0o120777, b"targ" + hidden, filesize=0x2004))
        self.refused(ent(b"s", 0o120777, b"x" * 4096))
        self.assertEqual(self.names(ent(b"s", 0o120777, b"x" * 4095))[0][0], b"s")
        # a NUL inside the name, not at its end
        self.refused(ent(b"ab", 0o40755, namesize=5, area=b"ab\0c\0"))
        # int(x, 16) takes all of these; a header field is 8 hex digits and nothing else
        for bad in (b" 0000004", b"+0000004", b"0000_004", b"-0000001", b"0x000004", b"0000004\n", b"0000 004"):
            self.refused(ent(b"etc", 0o40755, fields={5: bad}))
        self.assertEqual(self.names(ent(b"etc", 0o40755, fields={5: b"0000aBcD"})), [(b"etc", 0o40755)])

    def test_huge_sizes_are_refused_before_any_read(self):
        reads = []
        real_open = open

        class Spy:
            def __init__(self, f):
                self.f = f

            def read(self, n=-1):
                reads.append(n)
                return self.f.read(n)

            def __getattr__(self, a):
                return getattr(self.f, a)

            def __enter__(self):
                return self

            def __exit__(self, *a):
                self.f.close()

        cr.open = lambda *a, **k: Spy(real_open(*a, **k))
        self.addCleanup(lambda: delattr(cr, "open"))
        self.refused(ent(b"etc", 0o40755, namesize=0xFFFFFFFF))
        self.assertLessEqual(max(reads), 4096)

    def test_data_after_the_trailer(self):
        self.assertEqual(self.names(ent(b"etc", 0o40755)), [(b"etc", 0o40755)])
        with self.assertRaisesRegex(ValueError, "after its trailer"):
            list(cr.newc_entries(self.archive(ent(b"etc", 0o40755), tail=b"\0" * 600 + ent(b"x", 0o100644))))
        self.assertEqual(self.names(ent(b"etc", 0o40755), ), [(b"etc", 0o40755)])
        self.assertEqual([e[0] for e in cr.newc_entries(self.archive(ent(b"etc", 0o40755), tail=b"\0" * 70000))],
                         [b"etc"])

    def test_duplicate_names_are_refused(self):
        for a, b in ((b"etc/x", b"etc/x"), (b"etc/x", b"./etc//x"), (b"a/b/", b"a/b"), (b"./a", b"a/./")):
            with self.assertRaisesRegex(cr.Refused, "twice"):
                cr.check_names("a", self.names(ent(a, 0o100644), ent(b, 0o100644)))
        cr.check_names("a", self.names(ent(b"etc/x", 0o100644), ent(b"etc/y", 0o100644), ent(b"etc", 0o40755)))

    def test_glob_posix_classes(self):
        def m(g, p):
            return bool(cr.glob_re(g).fullmatch(p))

        self.assertTrue(m("opt/[[:digit:]]", "opt/5"))
        self.assertFalse(m("opt/[[:digit:]]", "opt/d]"))
        self.assertFalse(m("opt/[[:digit:]]", "opt/d"))
        self.assertTrue(m("o[[:alpha:][:digit:]_]x", "o_x") and m("o[[:alpha:][:digit:]_]x", "oax"))
        self.assertTrue(m("[![:upper:]]*", "abc") and not m("[![:upper:]]*", "Abc"))
        for cls, yes, no in (("alnum", "a", "-"), ("alpha", "Z", "1"), ("lower", "q", "Q"), ("upper", "Q", "q"),
                             ("space", " ", "x"), ("punct", "!", "a"), ("xdigit", "f", "g")):
            self.assertTrue(m(f"[[:{cls}:]]", yes), cls)
            self.assertFalse(m(f"[[:{cls}:]]", no), cls)
        self.assertTrue(m("a[a-c]", "ab") and not m("a[a-c]", "ad") and m("a[]x]", "a]") and m("a[!]x]", "ab"))
        with self.assertRaises(ValueError):
            cr.glob_re("opt/[[:nosuch:]]")

    def test_cleanup_finishes_when_a_signal_arrives(self):
        ds = [tempfile.mkdtemp(prefix="tw-cr-c.", dir=self.d) for _ in range(3)]
        real = cr.shutil.rmtree
        first = []

        def rmtree(p, **k):
            if not first:
                first.append(p)
                os.kill(os.getpid(), signal.SIGTERM)
            real(p, **k)

        old = signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(SystemExit(143)))
        self.addCleanup(signal.signal, signal.SIGTERM, old)
        cr.shutil.rmtree = rmtree
        self.addCleanup(setattr, cr.shutil, "rmtree", real)
        with self.assertRaises(SystemExit):  # the signal is delivered when the cleanup is done
            cr.cleanup(ds)
        self.assertEqual([d for d in ds if os.path.exists(d)], [])

    def test_entries_carry_nlink_and_size(self):
        a = self.archive(ent(b"a", 0o100644, b"xyz", fields={4: b"00000002"}), ent(b"b", 0o40755))
        self.assertEqual(list(cr.newc_entries(a)), [(b"a", 0o100644, 2, 3), (b"b", 0o40755, 1, 0)])

    @unittest.skipUnless(shutil.which("cpio"), "needs cpio (the backstop runs cpio -t)")
    def test_backstop_is_exact_not_a_subsequence(self):
        # cpio -t prints a regular entry unless it is a deferred hard link (nlink > 1, size 0): the parser's names
        # minus those must EQUAL its lines. A name the parser read twice that cpio printed once (a lenient parser's
        # view of a "samename" archive) is a subsequence of the parser's names, but not equal.
        f = self.archive(ent(b"x", 0o100644, b"1"), ent(b"y", 0o100644, b"2"), ent(b"z", 0o100644, b"3"))
        ok = [(b"x", 0o100644, 1, 1), (b"y", 0o100644, 1, 1), (b"z", 0o100644, 1, 1)]
        cr.backstop("a", f, ok)
        twice = ok[:2] + ok[1:2] + ok[2:]
        it = iter(e[0] for e in twice)  # the subsequence rule of the first round let it through
        self.assertTrue(all(any(n == m for m in it) for n in (b"x", b"y", b"z")))
        with self.assertRaisesRegex(cr.Refused, "different names"):
            cr.backstop("a", f, twice)

    def test_reversed_glob_range_is_a_refusal(self):
        (self.d / "allow").write_text("# x\npath opt/[z-a]\n")
        with self.assertRaisesRegex(cr.Refused, "allow:2: path"):
            cr.parse_allow(str(self.d / "allow"))

    def test_a_signal_while_the_scratch_dirs_are_made(self):
        made, real = [], cr.tempfile.mkdtemp

        def mkdtemp(**k):
            made.append(real(**k))
            if len(made) == 2:
                os.kill(os.getpid(), signal.SIGTERM)
            return made[-1]

        old = signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(SystemExit(143)))
        self.addCleanup(signal.signal, signal.SIGTERM, old)
        os.environ["TMPDIR"] = str(self.d)
        self.addCleanup(os.environ.pop, "TMPDIR")
        cr.tempfile.mkdtemp = mkdtemp
        self.addCleanup(setattr, cr.tempfile, "mkdtemp", real)
        with self.assertRaises(SystemExit):
            cr.with_scratch(3, lambda dirs: self.fail("the signal must stop it before the work"))
        self.assertEqual(len(made), 3)  # the signal waited for the third dir, then everything was removed
        self.assertEqual([d for d in made if os.path.exists(d)], [])

    def test_missing_tmpdir_is_a_refusal(self):
        old = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = str(self.d / "nonexistent")
        self.addCleanup(lambda: os.environ.__setitem__("TMPDIR", old) if old else os.environ.pop("TMPDIR"))
        with self.assertRaisesRegex(cr.Refused, "scratch"):
            cr.make_scratch(3)


if __name__ == "__main__":
    unittest.main()


class Strict(unittest.TestCase):
    """--strict (R191, boot-test's reproduce): the two archives' entries byte for byte, every header field, the data
    and the order, but for the paths the allow file names."""

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-cr.")
        self.addCleanup(d.cleanup)
        self.d = Path(d.name)

    def records(self, name: str, *entries: bytes) -> list:
        p = self.d / name
        p.write_bytes(b"".join(entries) + ent(b"TRAILER!!!", 0))
        list(cr.newc_entries(str(p)))  # an archive the parser accepts, as unpack() requires first
        return cr.newc_records(str(p))

    def report(self, old: list, new: list, named=()) -> tuple[int, list[str]]:
        lines: list[str] = []
        return cr.strict_report(old, new, lambda p: p in named, lines.append), lines

    BASE = (ent(b".", 0o40755), ent(b"etc", 0o40755), ent(b"etc/hostname", 0o100644, b"tower\n"),
            ent(b"etc/manifest", 0o100644, b"id 1\n"))

    def test_records_carry_every_field_and_the_trailer(self):
        r = self.records("a", ent(b"f", 0o100644, b"xyz", fields={0: b"00000007", 5: b"6553f100"}))
        self.assertEqual([x[0] for x in r], [b"f", b"TRAILER!!!"])
        self.assertEqual(r[0][1], (7, 0o100644, 0, 0, 1, 0x6553F100, 3, 0, 0, 0, 0, 2, 0))

    def test_the_same_archive_passes(self):
        a = self.records("a", *self.BASE)
        self.assertEqual(self.report(a, self.records("b", *self.BASE)), (0, []))

    def test_a_changed_mtime_fails(self):
        a = self.records("a", *self.BASE)
        b = self.records("b", *self.BASE[:2], ent(b"etc/hostname", 0o100644, b"tower\n", fields={5: b"00000001"}),
                         self.BASE[3])
        self.assertEqual(self.report(a, b), (1, ["entry etc/hostname (mtime 0 -> 1;)"]))

    def test_a_changed_inode_fails(self):
        a = self.records("a", *self.BASE)
        b = self.records("b", ent(b".", 0o40755, fields={0: b"00000002"}), *self.BASE[1:])
        self.assertEqual(self.report(a, b), (1, ["entry . (ino 1 -> 2;)"]))

    def test_every_field_is_named(self):
        a = self.records("a", ent(b"n", 0o20666))
        b = self.records("b", ent(b"n", 0o20666, fields={2: b"00000001", 4: b"00000002", 7: b"00000008",
                                                          9: b"00000001", 10: b"00000003"}))
        self.assertEqual(self.report(a, b)[1],
                         ["entry n (uid 0 -> 1; nlink 1 -> 2; devmajor 0 -> 8; rdevmajor 0 -> 1; rdevminor 0 -> 3;)"])

    def test_data_and_padding(self):
        a = self.records("a", ent(b"f", 0o100644, b"abc"))
        self.assertEqual(self.report(a, self.records("b", ent(b"f", 0o100644, b"abd")))[1], ["entry f (data differs;)"])
        padded = ent(b"f", 0o100644, b"abc")[:-1] + b"x"
        self.assertEqual(self.report(a, self.records("c", padded))[1], ["entry f (bytes differ;)"])

    def test_the_order_fails(self):
        a = self.records("a", *self.BASE)
        b = self.records("b", self.BASE[0], self.BASE[2], self.BASE[1], self.BASE[3])
        self.assertEqual(self.report(a, b), (1, ["order 2 (etc -> etc/hostname)"]))
        c = self.records("c", *self.BASE[:3])
        self.assertEqual(self.report(a, c)[1], ["order 4 (etc/manifest -> TRAILER!!!)"])

    def test_a_named_path_is_left_to_the_tree_comparison(self):
        a = self.records("a", *self.BASE)
        b = self.records("b", *self.BASE[:3], ent(b"etc/manifest", 0o100644, b"id 2\n", fields={5: b"00000009"}))
        self.assertEqual(self.report(a, b, named=("etc/manifest",)), (0, []))
        self.assertEqual(self.report(a, b)[0], 1)

    def test_names_follow_the_allow_entries(self):
        (self.d / "o").mkdir()
        (self.d / "n").mkdir()
        rules = [("except", "etc/toweros-manifest ^(TOWEROS_ID=)"), ("active", "etc/a b"), ("lines", "etc/l"),
                 ("union", "etc/u etc/u1 etc/u2"), ("path", "var/cache/*")]
        c = cr.Comparer(str(self.d / "o"), str(self.d / "n"), str(self.d), rules)
        for p in ("etc/toweros-manifest", "etc/a b", "etc/l", "etc/u", "etc/u2", "var/cache/x"):
            self.assertTrue(c.names(p), p)
        for p in ("etc", "etc/toweros-manifest2", "etc/a", "var/cache", "TRAILER!!!", ""):
            self.assertFalse(c.names(p), p)

    def test_usage_takes_strict_first(self):
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(cr.main(["a", "b"]), 2)
            self.assertEqual(cr.main(["--strict", "a", "b"]), 2)
            self.assertEqual(cr.main(["a", "--strict", "b", "c"]), 2)
        self.assertIn("usage: compare-roots.sh [--strict] OLD_CPIO_ZST", err.getvalue())
