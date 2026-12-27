"""tools/towerdev/fetch.py's full fetch, Fetch.full (design §2.4: the frozen repos), against a stub apk first on PATH,
as the build-host suite stubs docker. The cases hold what a real fetch decides on apk's word alone: which cached index
is main (the one with a `P:busybox` line) and which community, that there are exactly two, where each apk URL the
resolution (`apk fetch --simulate`) printed goes (its branch and repo, read from the URL), which of the previous
inputs' apks (prev/) it keeps (named by their inputs.list, the same checksum and size in both indexes and still that
list's sha256, R191), that it downloads the others by name, that the pool holds nothing no URL named, and that a failed
`apk verify` fails the fetch with its non-OK lines. apk's cache dir is a temp dir (fetch.APK_CACHE patched);
build/common.sh is a fake with ALPINE_URL and inputs_key. The stub
reads its answers from $FAKE:
  idx/<name>     the indexes `apk update` caches, as APKINDEX.<name>.tar.gz
  fetch1.urls    the lines `apk fetch --simulate -R` (the closure) prints, fetch0.urls those of the fetched apks'
  (a download)   `apk fetch NAME…` prints each line of both files whose apk is a NAME's (its file name less
                 -<version>-r<n>.apk) and leaves that file in the pool, its URL its content, unless its name is a line
                 of notinpool
  pool/          files a download leaves in the pool besides those
  bad            names `apk verify` calls bad (rc 1)
  add.rc         the proof install's rc (default 0, with an `OK:` line)"""

import contextlib
import io
import os
import re
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from towerdev import fetch

ALPINE = "https://dl-cdn.alpinelinux.org/alpine/v3.24"
FAKE_COMMON = f'ALPINE_URL={ALPINE}\ninputs_key() {{ echo "0000  config/packages"; }}\n'
STUB_APK = r"""#!/bin/sh
echo "apk $*" >> "$FAKE/calls"
cmd=$1
shift
case $cmd in
update)
	for f in "$FAKE"/idx/*; do [ -f "$f" ] && cp "$f" "$APK_CACHE_DIR/APKINDEX.${f##*/}.tar.gz"; done
	exit 0 ;;
fetch)
	o= r=0 sim=0 names=
	while [ $# -gt 0 ]; do
		case $1 in
		-o | --arch | --keys-dir | --repositories-file) [ "$1" = -o ] && o=$2; shift 2 ;;
		-R) r=1; shift ;;
		--simulate) sim=1; shift ;;
		-*) shift ;;
		*) names="$names $1"; shift ;;
		esac
	done
	if [ "$sim" = 1 ]; then
		[ -f "$FAKE/fetch$r.urls" ] && cat "$FAKE/fetch$r.urls"
		exit 0
	fi
	cat "$FAKE"/fetch1.urls "$FAKE"/fetch0.urls 2> /dev/null | while IFS= read -r u; do
		case $u in *.apk) ;; *) continue ;; esac
		n=$(printf '%s\n' "${u##*/}" | sed 's/-[^-]*-r[0-9]*\.apk$//')
		case " $names " in *" $n "*) ;; *) continue ;; esac
		echo "$u"
		grep -qxF "${u##*/}" "$FAKE/notinpool" 2> /dev/null || echo "$u" > "$o/${u##*/}"
	done
	for f in "$FAKE"/pool/* "$FAKE"/pool/.[!.]*; do [ -f "$f" ] && cp "$f" "$o/"; done
	exit 0 ;;
verify)
	shift 2
	rc=0
	for f; do
		if grep -qxF "${f##*/}" "$FAKE/bad" 2> /dev/null; then echo "$f: BAD signature"; rc=1; else echo "$f: OK"; fi
	done
	exit $rc ;;
add)
	echo "(1/3) Installing busybox"
	rc=$(cat "$FAKE/add.rc" 2> /dev/null || echo 0)
	[ "$rc" = 0 ] && echo "OK: 5 MiB in 3 packages"
	exit "$rc" ;;
esac
exit 1
"""
PKGS = ["busybox", "htop"]  # the closure's roots
FETCHED = ["linux-lts"]  # config/fetched


def put(p: Path, text: str, mode: int = 0o644) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    p.chmod(mode)


def index(path: Path, desc: str, apkindex: str) -> bytes:
    """An APKINDEX.tar.gz with DESCRIPTION and APKINDEX members at PATH; its bytes."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(path, "w:gz") as t:
        for name, text in (("DESCRIPTION", desc), ("APKINDEX", apkindex)):
            data = text.encode()
            info = tarfile.TarInfo(name)
            info.size = len(data)
            t.addfile(info, io.BytesIO(data))
    return path.read_bytes()


class FullFetch(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-fetch.")
        self.addCleanup(d.cleanup)
        t = Path(d.name)
        self.fake, self.src, self.inp, self.ft, self.cache = t / "fake", t / "src", t / "inputs", t / "ft", t / "cache"
        for p in (self.fake / "idx", self.fake / "pool", self.inp, self.ft, self.cache):
            p.mkdir(parents=True)
        put(self.src / "build/common.sh", FAKE_COMMON)
        put(t / "bin/apk", STUB_APK, 0o755)
        env = {"PATH": f"{t / 'bin'}:{os.environ['PATH']}", "FAKE": str(self.fake), "APK_CACHE_DIR": str(self.cache),
               "SRC": str(self.src), "TOWEROS_INPUTS": str(self.inp)}
        for p in (mock.patch.dict(os.environ, env), mock.patch.object(fetch, "APK_CACHE", str(self.cache))):
            p.start()
            self.addCleanup(p.stop)
        # a good snapshot: main (it has busybox) cached under a name that sorts after community's
        self.main = index(self.fake / "idx/zz", "v3.24.2-74-gmain", "C:x\nP:busybox\nV:1.37.0-r0\n\nP:linux-lts\n")
        self.community = index(self.fake / "idx/aa", "v3.24.2-73-gcomm", "C:y\nP:busybox-extras\nP:htop\n")
        self.urls(1, f"{ALPINE}/main/x86_64/busybox-1.37.0-r0.apk", f"{ALPINE}/community/x86_64/htop-3.4.1-r0.apk")
        self.urls(0, f"{ALPINE}/main/x86_64/linux-lts-6.18.1-r0.apk")

    def urls(self, closure: int, *lines: str) -> None:
        put(self.fake / f"fetch{closure}.urls", "".join(x + "\n" for x in lines))

    def full(self) -> tuple[str | None, str, str]:
        """Fetch.full on the fixture: (its Fail's message or None, stdout, stderr)."""
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                fetch.Fetch(str(self.ft)).full(PKGS, PKGS, FETCHED, "linux-lts ")
                why = None
            except fetch.Fail as e:
                why = str(e)
        return why, out.getvalue(), err.getvalue()

    def repo(self, r: str) -> list[str]:
        return sorted(os.listdir(self.inp / "repo" / r / "x86_64"))

    def test_a_good_snapshot_freezes_both_repos(self):
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual((self.inp / "repo/main/x86_64/APKINDEX.tar.gz").read_bytes(), self.main)
        self.assertEqual((self.inp / "repo/community/x86_64/APKINDEX.tar.gz").read_bytes(), self.community)
        self.assertEqual(self.repo("main"), ["APKINDEX.tar.gz", "busybox-1.37.0-r0.apk", "linux-lts-6.18.1-r0.apk"])
        self.assertEqual(self.repo("community"), ["APKINDEX.tar.gz", "htop-3.4.1-r0.apk"])
        self.assertFalse((self.inp / "pool").exists(), "the emptied pool is removed")
        self.assertRegex((self.inp / "inputs.date").read_text(), r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\n$")
        self.assertEqual((self.inp / "inputs.key").read_text(), "0000  config/packages\n")
        self.assertIn("fetch: index main v3.24.2-74-gmain ", out)
        self.assertIn("fetch: 2 main + 1 community apks\n", out)
        self.assertIn("fetch: 3 apks, all downloaded (no previous inputs)\n", out)
        self.assertIn("fetch: proof OK: 5 MiB in 3 packages\n", out)
        calls = (self.fake / "calls").read_text().splitlines()
        verify = [c for c in calls if c.startswith("apk verify ")]
        self.assertEqual(len(verify), 1, calls)
        self.assertEqual(len(re.findall(r"\.apk\b", verify[0])), 3, "every apk is verified")
        self.assertEqual((self.ft / "frozen.repos").read_text(), f"{self.inp}/repo/main\n{self.inp}/repo/community\n",
                         "the proof installs from the two frozen repos alone")
        fetches = [c for c in calls if c.startswith("apk fetch ")]
        self.assertEqual(fetches, [
            f"apk fetch {' '.join(fetch.APK)} --repositories-file {self.ft}/repos --simulate -R --url -o {self.inp}/pool "
            "busybox htop",
            f"apk fetch {' '.join(fetch.APK)} --repositories-file {self.ft}/repos --simulate --url -o {self.inp}/pool "
            "linux-lts",
            f"apk fetch {' '.join(fetch.APK)} --repositories-file {self.ft}/repos --url -o {self.inp}/pool "
            "busybox htop linux-lts"],
            "the closure and the fetched apks resolved (no download), then every file downloaded, by package name "
            "(apk fetch takes no version)")

    def test_main_is_the_index_with_busybox(self):
        # only a line `P:busybox` makes main: busybox-extras, a busybox in another field or a longer name do not
        self.main = index(self.fake / "idx/zz", "m", "P:busybox-static\nD:busybox\n")
        why, out, err = self.full()
        self.assertEqual(why, "two cached indexes look like community", out + err)
        for f in (self.fake / "idx").iterdir():
            f.unlink()
        index(self.fake / "idx/aa", "a", "P:busybox\n")
        index(self.fake / "idx/zz", "z", "P:musl\nP:busybox\n")
        why, out, err = self.full()
        self.assertEqual(why, "two cached indexes look like main", out + err)

    def test_exactly_two_indexes(self):
        (self.fake / "idx/aa").unlink()
        why, out, err = self.full()
        self.assertEqual(why, f"expected 2 cached indexes in {self.cache}, found 1", out + err)
        (self.fake / "idx/zz").unlink()
        why, out, err = self.full()
        self.assertEqual(why, f"expected 2 cached indexes in {self.cache}, found 0", out + err)
        index(self.fake / "idx/aa", "a", "P:htop\n")
        index(self.fake / "idx/mm", "m", "P:busybox\n")
        index(self.fake / "idx/zz", "z", "P:vim\n")
        why, out, err = self.full()
        self.assertEqual(why, "two cached indexes look like community", "a third index is a second of a kind")

    def test_each_url_goes_where_its_branch_and_repo_say(self):
        for url in (f"{ALPINE.replace('v3.24', 'edge')}/main/x86_64/x-1-r0.apk",  # another branch
                    f"{ALPINE}0/main/x86_64/x-1-r0.apk",  # v3.240: the branch is a whole path segment
                    f"{ALPINE}/testing/x86_64/x-1-r0.apk",  # a repo that is neither main nor community
                    f"{ALPINE}/main/aarch64/x-1-r0.apk"):  # another arch
            with self.subTest(url=url):
                self.urls(1, f"{ALPINE}/main/x86_64/busybox-1.37.0-r0.apk", url)
                why, out, err = self.full()
                self.assertEqual(why, f"cannot place {url}", out + err)
        # lines that are no apk URL are not placed; the same URL twice is placed once
        self.urls(1, "fetching the closure", f"{ALPINE}/main/x86_64/busybox-1.37.0-r0.apk",
                  f"{ALPINE}/community/x86_64/htop-3.4.1-r0.apk", f"{ALPINE}/community/x86_64/htop-3.4.1-r0.apk")
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual(self.repo("community"), ["APKINDEX.tar.gz", "htop-3.4.1-r0.apk"])
        # a URL whose file apk fetch did not leave in the pool
        put(self.fake / "notinpool", "htop-3.4.1-r0.apk\n")
        why, out, err = self.full()
        self.assertEqual(why, f"apk fetch printed {ALPINE}/community/x86_64/htop-3.4.1-r0.apk but htop-3.4.1-r0.apk is "
                              "not in the pool", out + err)

    def test_one_apk_per_fetched_package(self):
        self.urls(0, f"{ALPINE}/main/x86_64/linux-lts-6.18.1-r0.apk", f"{ALPINE}/main/x86_64/linux-lts-6.18.2-r0.apk")
        why, out, err = self.full()
        self.assertTrue(why and why.startswith("expected exactly one linux-lts apk in repo/main, found: "), why)
        self.urls(0, f"{ALPINE}/community/x86_64/linux-lts-6.18.1-r0.apk")
        why, out, err = self.full()
        self.assertEqual(why, f"expected exactly one linux-lts apk in repo/main, found: {self.inp}/repo/main/x86_64/"
                              "linux-lts-[0-9]*.apk", "a fetched apk outside main")

    def test_nothing_is_left_in_the_pool(self):
        put(self.fake / "pool/stray-1-r0.apk", "x")
        why, out, err = self.full()
        self.assertEqual(why, "files in the pool that no URL named: stray-1-r0.apk", out + err)
        (self.fake / "pool/stray-1-r0.apk").unlink()
        put(self.fake / "pool/.partial", "x")
        why, out, err = self.full()
        self.assertEqual(why, "files in the pool that no URL named: ", "a hidden leftover fails too")

    def test_a_failed_verify_fails_with_its_lines(self):
        put(self.fake / "bad", "htop-3.4.1-r0.apk\n")
        why, out, err = self.full()
        self.assertEqual(why, "apk verify failed", out + err)
        self.assertEqual(err, f"{self.inp}/repo/community/x86_64/htop-3.4.1-r0.apk: BAD signature\n",
                         "the non-OK lines alone")
        self.assertNotIn("fetch: proof", out, "no proof install after a failed verify")

    # ---------------------------------------------------------------- the previous inputs' unchanged apks (R191)
    BB, HT, LL = "busybox-1.37.0-r0.apk", "htop-3.4.1-r0.apk", "linux-lts-6.18.1-r0.apk"

    @staticmethod
    def entry(p: str, v: str, c: str, size: int) -> str:
        return f"C:{c}\nP:{p}\nV:{v}\nS:{size}\nT:a package\n\n"

    def snapshot(self, bb: str = "Q1bb=", ht: str = "Q1ht=", ll: str = "Q1ll=", size: int = 4) -> None:
        """dl-cdn's indexes now: busybox and linux-lts in main, htop in community, each of SIZE bytes."""
        self.main = index(self.fake / "idx/zz", "v3.24.2-90-gmain", self.entry("busybox", "1.37.0-r0", bb, size)
                          + self.entry("linux-lts", "6.18.1-r0", ll, size))
        self.community = index(self.fake / "idx/aa", "v3.24.2-90-gcomm", self.entry("htop", "3.4.1-r0", ht, size))

    def prev(self, bb: str = "Q1bb=", ht: str = "Q1ht=", ll: str = "Q1ll=", ht_size: int = 4) -> dict[str, int]:
        """The previous inputs' repo/ and inputs.list as build.py links them, prev/<repo>/x86_64/ and prev/inputs.list:
        its indexes (htop's size HT_SIZE, the others' 4), an apk of its entry's size per entry, and the list of those
        files' sha256 (`repo/<repo>/x86_64/<file>`); each apk's inode."""
        p = self.inp / "prev"
        index(p / "main/x86_64/APKINDEX.tar.gz", "v3.24.2-74-gmain", self.entry("busybox", "1.37.0-r0", bb, 4)
              + self.entry("linux-lts", "6.18.1-r0", ll, 4))
        index(p / "community/x86_64/APKINDEX.tar.gz", "v3.24.2-73-gcomm", self.entry("htop", "3.4.1-r0", ht, ht_size))
        ino = {}
        for r, f, size in (("main", self.BB, 4), ("main", self.LL, 4), ("community", self.HT, ht_size)):
            put(p / r / "x86_64" / f, "old" + "!" * (size - 4) + "\n")
            ino[f] = os.stat(p / r / "x86_64" / f).st_ino
        put(p / "inputs.list", "".join(f"{fetch.sha(p / r / 'x86_64' / f)}  repo/{r}/x86_64/{f}\n" for r, f in (
            ("community", "APKINDEX.tar.gz"), ("community", self.HT), ("main", "APKINDEX.tar.gz"), ("main", self.BB),
            ("main", self.LL))))
        return ino

    def unlist(self, rel: str) -> None:
        """REL's line dropped from prev/inputs.list."""
        p = self.inp / "prev/inputs.list"
        p.write_text("".join(x + "\n" for x in p.read_text().splitlines() if not x.endswith(f"  {rel}")))

    def downloads(self) -> list[str]:
        """The names the download (the apk fetch that is no --simulate) asked for; [] when none ran."""
        calls = (self.fake / "calls").read_text().splitlines()
        real = [c for c in calls if c.startswith("apk fetch ") and "--simulate" not in c]
        self.assertLessEqual(len(real), 1, calls)
        return real[0].split(f"-o {self.inp}/pool ")[1].split() if real else []

    def test_unchanged_apks_are_hard_linked_from_the_previous_inputs(self):
        self.snapshot(ll="Q1new=")
        ino = self.prev()
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual(os.stat(self.inp / "repo/main/x86_64" / self.BB).st_ino, ino[self.BB],
                         "busybox: the same checksum and size in both indexes: the previous file, hard-linked")
        self.assertEqual(os.stat(self.inp / "repo/community/x86_64" / self.HT).st_ino, ino[self.HT], "htop too")
        self.assertEqual((self.inp / "repo/main/x86_64" / self.LL).read_text(), f"{ALPINE}/main/x86_64/{self.LL}\n",
                         "linux-lts, another checksum now: downloaded")
        self.assertEqual(self.downloads(), ["linux-lts"], "the download asks for the changed package alone")
        self.assertIn("fetch: 3 apks, 2 unchanged since the previous inputs (hard links), 1 downloaded\n", out)
        self.assertFalse((self.inp / "prev").exists(), "prev/ is removed: no inputs.list names it")
        self.assertIn("fetch: proof OK", out, "verified and proven as any fetch")

    def test_all_unchanged_downloads_nothing(self):
        self.snapshot()
        ino = self.prev()
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual(self.downloads(), [], "no download runs")
        for r, f in (("main", self.BB), ("main", self.LL), ("community", self.HT)):
            self.assertEqual(os.stat(self.inp / "repo" / r / "x86_64" / f).st_ino, ino[f], f)
        self.assertIn("fetch: 3 apks, 3 unchanged since the previous inputs (hard links), 0 downloaded\n", out)
        self.assertEqual((self.inp / "repo/main/x86_64/APKINDEX.tar.gz").read_bytes(), self.main,
                         "the new index is frozen, not the previous one")

    def test_a_changed_or_unproven_apk_is_downloaded(self):
        url = f"{ALPINE}/community/x86_64/{self.HT}\n"
        for case in ("checksum", "index size", "file size", "no file", "no index", "another repo", "a link"):
            with self.subTest(case=case):
                for d in ("prev", "repo"):
                    fetch.rm_rf(self.inp / d)
                (self.fake / "calls").unlink(missing_ok=True)
                self.snapshot()
                # index size: the previous index's other size, and a file of that size
                self.prev(ht="Q1old=" if case == "checksum" else "Q1ht=", ht_size=5 if case == "index size" else 4)
                hp = self.inp / "prev/community/x86_64" / self.HT
                if case == "file size":  # listed with its own sha256: the size alone keeps it out
                    put(hp, "longer\n")
                    self.unlist(f"repo/community/x86_64/{self.HT}")
                    with open(self.inp / "prev/inputs.list", "a", encoding="utf-8") as lf:
                        lf.write(f"{fetch.sha(hp)}  repo/community/x86_64/{self.HT}\n")
                elif case == "no file":
                    hp.unlink()
                elif case == "no index":
                    (self.inp / "prev/community/x86_64/APKINDEX.tar.gz").unlink()
                elif case == "another repo":
                    os.rename(hp, self.inp / "prev/main/x86_64" / self.HT)
                elif case == "a link":  # to a good file, its own size the index's (a 4-byte target)
                    hp.rename(hp.parent / "good")
                    hp.symlink_to("good")
                why, out, err = self.full()
                self.assertIsNone(why, out + err)
                self.assertEqual(self.downloads(), ["htop"])
                self.assertEqual((self.inp / "repo/community/x86_64" / self.HT).read_text(), url)
                self.assertIn("fetch: 3 apks, 2 unchanged since the previous inputs (hard links), 1 downloaded\n", out)
                self.assertNotIn(f"prev/community/x86_64/{self.HT} does not have its sha256", out,
                                 "an earlier check keeps it out before it is linked")

    def test_an_apk_the_previous_list_does_not_name_is_downloaded(self):
        # a file left in the previous repo/ (or put there) after its fetch: sha256sum -c inputs.list never read it
        self.snapshot()
        ino = self.prev()
        self.unlist(f"repo/community/x86_64/{self.HT}")
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual(self.downloads(), ["htop"])
        self.assertNotEqual(os.stat(self.inp / "repo/community/x86_64" / self.HT).st_ino, ino[self.HT], "not linked")
        self.assertEqual((self.inp / "repo/community/x86_64" / self.HT).read_text(),
                         f"{ALPINE}/community/x86_64/{self.HT}\n")
        self.assertEqual(os.stat(self.inp / "repo/main/x86_64" / self.BB).st_ino, ino[self.BB], "the named ones are")
        self.assertIn("fetch: 3 apks, 2 unchanged since the previous inputs (hard links), 1 downloaded\n", out)

    def test_an_apk_whose_bytes_fail_the_previous_list_is_downloaded(self):
        # the same size, the indexes agree, the list names it: its bytes, once linked, are not the list's
        self.snapshot()
        ino = self.prev()
        put(self.inp / "prev/community/x86_64" / self.HT, "odd\n")
        why, out, err = self.full()
        self.assertIsNone(why, out + err)
        self.assertEqual(self.downloads(), ["htop"], "the pool's link is gone, so the download asks for it")
        self.assertEqual((self.inp / "repo/community/x86_64" / self.HT).read_text(),
                         f"{ALPINE}/community/x86_64/{self.HT}\n", "the download, written to a file of its own")
        self.assertNotEqual(os.stat(self.inp / "repo/community/x86_64" / self.HT).st_ino, ino[self.HT])
        self.assertIn(f"fetch: prev/community/x86_64/{self.HT} does not have its sha256 in prev/inputs.list: "
                      "downloading it\n", out)
        self.assertEqual(os.stat(self.inp / "repo/main/x86_64" / self.BB).st_ino, ino[self.BB], "the others are kept")
        self.assertIn("fetch: 3 apks, 2 unchanged since the previous inputs (hard links), 1 downloaded\n", out)

    def test_no_previous_list_reuses_nothing(self):
        for case in ("no list", "an unreadable list"):
            with self.subTest(case=case):
                for d in ("prev", "repo"):
                    fetch.rm_rf(self.inp / d)
                (self.fake / "calls").unlink(missing_ok=True)
                self.snapshot()
                self.prev()
                (self.inp / "prev/inputs.list").unlink()
                if case == "an unreadable list":
                    (self.inp / "prev/inputs.list").mkdir()
                why, out, err = self.full()
                self.assertIsNone(why, out + err)
                self.assertEqual(self.downloads(), ["busybox", "htop", "linux-lts"], "every apk downloaded")
                self.assertIn("fetch: prev/ has no readable inputs.list: nothing of it reused\n", out)
                self.assertIn("fetch: 3 apks, 0 unchanged since the previous inputs (hard links), 3 downloaded\n", out)
                self.assertFalse((self.inp / "prev").exists())

    def test_a_previous_index_that_fails_the_list_reuses_nothing_of_its_repo(self):
        for case, why_ in (("changed", "does not have its sha256 in prev/inputs.list"),
                           ("unlisted", "is not in prev/inputs.list")):
            with self.subTest(case=case):
                for d in ("prev", "repo"):
                    fetch.rm_rf(self.inp / d)
                (self.fake / "calls").unlink(missing_ok=True)
                self.snapshot()
                ino = self.prev()
                if case == "changed":  # the same entries in another index file
                    index(self.inp / "prev/community/x86_64/APKINDEX.tar.gz", "v3.24.2-99-gcomm",
                          self.entry("htop", "3.4.1-r0", "Q1ht=", 4))
                else:
                    self.unlist("repo/community/x86_64/APKINDEX.tar.gz")
                why, out, err = self.full()
                self.assertIsNone(why, out + err)
                self.assertEqual(self.downloads(), ["htop"], "htop's repo reuses nothing")
                self.assertIn(f"fetch: prev/community/x86_64/APKINDEX.tar.gz {why_}: nothing of community reused\n",
                              out)
                for f in (self.BB, self.LL):
                    self.assertEqual(os.stat(self.inp / "repo/main/x86_64" / f).st_ino, ino[f], "main's are kept")
                self.assertIn("fetch: 3 apks, 2 unchanged since the previous inputs (hard links), 1 downloaded\n",
                              out)

    def test_a_failed_proof_fails(self):
        put(self.fake / "add.rc", "1\n")
        why, out, err = self.full()
        self.assertEqual(why, "the offline proof install failed (rc 1)", out + err)
        self.assertEqual(err, "(1/3) Installing busybox\n", "the install's last lines")


if __name__ == "__main__":
    unittest.main()
