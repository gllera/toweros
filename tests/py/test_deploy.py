"""tools/towerdev/deploy.py (tw deploy): the copy and the install against a fake ssh (TD_SSH) that runs the remote
command text locally, with a temp dir standing in for the host's DIR (TD_DEST), a fake tower-update on the fake host's
PATH and the fake host's mount table in a file of the test's, which the fake host's awk reads for /proc/self/mounts.
The fake host's root (TD_ROOT) holds /usr/libexec/toweros/preflight, as a base from R194 on does, unless a preflight
case removes it: then this tree's runner, in a real zstd newc rootfs.cpio.zst, runs on the fake host (cpio, zstd).
The reboot and its wait (--reboot, --resume, R196): the fake host's boot (TD_ROOT's boot_id and toweros-manifest, the
report its fake tower-health prints, what its fake tower-reboot --status says) moves on by FAKE_STEPS, one step per
ssh session once its fake tower-reboot armed (FAKE_ARMED); the fork's hook comes from a made-up towerdev.local."""

import contextlib
import io
import os
import shlex
import shutil
import stat
import subprocess
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

from towerdev import __main__ as tw_main
from towerdev import deploy, extension

REPO = Path(__file__).resolve().parents[2]
ID = "toweros-20261213.1"
FILES = ("SHA256SUMS", "cmdline", "intel-ucode.img", "manifest", "modloop.squashfs", "rootfs.cpio.zst", "vmlinuz")
OLD = "toweros-20261212.1"  # the base the fake host runs before the deploy
OLD_BASE_CLAUSE = "a base without tower-reboot (older than R195): reboot it by hand"  # each line that says to run it
BOOT0 = "0e0e0e0e-0000-4000-8000-000000000000"  # its boot_id; BOOT1 and BOOT2 the boots that follow
BOOT1 = "1e1e1e1e-1111-4111-8111-111111111111"
BOOT2 = "2e2e2e2e-2222-4222-8222-222222222222"
# fake ssh: HOST COMMAND, the command run here with the fake host's bin first on PATH. Once FAKE_ARMED exists (the fake
# tower-reboot armed), each session first takes FAKE_STEPS' first line, the last one for good: "down" (no answer, ssh's
# 255), "-" (the host as it is) or a state of FAKE_STATES copied over the fake host's root, its stick replacing the
# fake host's whole
FAKE_SSH = """#!/bin/sh
shift
if [ -e "$FAKE_ARMED" ] && [ -s "$FAKE_STEPS" ]; then
	s=$(head -n 1 "$FAKE_STEPS")
	[ "$(wc -l < "$FAKE_STEPS")" -le 1 ] || sed -i 1d "$FAKE_STEPS"
	case $s in
	down) exit 255 ;;
	-) ;;
	*) rm -rf "$TD_ROOT/media/stick" && cp -R "$FAKE_STATES/$s/." "$TD_ROOT/" ;;
	esac
fi
PATH="$FAKE_BIN:$PATH" exec sh -c "$1"
"""
# fake tower-reboot: --status says the host's rbstatus (idle without one); else logged, then armed or FAKE_RB_RC
FAKE_REBOOT = """#!/bin/sh
if [ "$1" = --status ]; then
	cat "$TD_ROOT/rbstatus" 2> /dev/null || echo idle
	exit 0
fi
{ printf 'tower-reboot'; for a in "$@"; do printf ' [%s]' "$a"; done; echo; } >> "$FAKE_LOG"
case ${FAKE_RB_RC:-0} in
0) : > "$FAKE_ARMED"
	echo "armed (pid 4242): stopping the guests without autostart (at most 600 s), then rebooting; log: x" ;;
127) exit 127 ;;
*) echo "tower-reboot: another stick writer is running" >&2; exit "$FAKE_RB_RC" ;;
esac
"""
FAKE_HEALTH = '#!/bin/sh\n[ "$1" = once ] || exit 2\ncat "$TD_ROOT/health"\n'
LATER = "2099-01-01T00:00:00Z"  # a log line's time after any arming; EARLIER one before it
EARLIER = "2000-01-01T00:00:00Z"
FAKE_UPDATE = '#!/bin/sh\necho "$@" >> "$FAKE_LOG"\nexit "${FAKE_RC:-0}"\n'
# the fake host's awk: the real one, its /proc/self/mounts argument read from $FAKE_MOUNTS
FAKE_AWK = """#!/bin/sh
n=$#
while [ "$n" -gt 0 ]; do
	a=$1
	shift
	[ "$a" != /proc/self/mounts ] || a=$FAKE_MOUNTS
	set -- "$@" "$a"
	n=$((n - 1))
done
exec %s "$@"
"""


def script(path: Path, text: str):
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


class Deploy(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-dp.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.root = self.tmp / "repo"
        self.build = self.root / "out" / ID / "toweros" / ID
        self.build.mkdir(parents=True)
        for f in FILES[1:]:
            (self.build / f).write_text("content of %s\n" % f)
        r = subprocess.run(["sha256sum", *FILES[1:]], cwd=self.build, capture_output=True, text=True, check=True)
        (self.build / "SHA256SUMS").write_text(r.stdout)
        self.dest = self.tmp / "host" / "backups"
        self.dest.mkdir(parents=True)
        self.mounts = self.tmp / "mounts"
        self.mount_table("hdd/backups/toweros %s zfs rw,xattr,posixacl 0 0" % self.dest)
        self.hroot = self.tmp / "hostroot"  # TD_ROOT: the fake host's running base carries a preflight
        (self.hroot / "usr/libexec/toweros").mkdir(parents=True)
        (self.hroot / "usr/libexec/toweros/preflight").write_text("exit 9\n")  # never run: the host's tower-update's
        self.pflog = self.tmp / "preflight.log"
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        script(self.bin / "ssh", FAKE_SSH)
        script(self.bin / "tower-update", FAKE_UPDATE)
        script(self.bin / "awk", FAKE_AWK % shutil.which("awk"))
        script(self.bin / "tower-reboot", FAKE_REBOOT)
        script(self.bin / "tower-health", FAKE_HEALTH)
        self.log = self.tmp / "update.log"
        self.armed = self.tmp / "armed"
        self.steps = self.tmp / "steps"
        self.states = self.tmp / "states"
        self.host_state(self.hroot, BOOT0, OLD, entries=OLD + ".conf")  # the old base, blessed
        p = mock.patch.dict(os.environ, {"TD_SSH": str(self.bin / "ssh"), "TD_DEST": str(self.dest),
                                         "FAKE_BIN": str(self.bin), "FAKE_LOG": str(self.log),
                                         "FAKE_MOUNTS": str(self.mounts), "TD_ROOT": str(self.hroot),
                                         "FAKE_PF_LOG": str(self.pflog), "FAKE_ARMED": str(self.armed),
                                         "FAKE_STEPS": str(self.steps), "FAKE_STATES": str(self.states),
                                         "TD_POLL_S": "0"})
        p.start()
        self.addCleanup(p.stop)
        for k in ("FAKE_RC", "FAKE_RB_RC", "TD_TIMEOUT_S"):
            os.environ.pop(k, None)
        # the fork's hook: none, whatever local.py this checkout has (a fork's real one never runs here)
        self.hooks = []
        p = mock.patch.object(extension, "local", return_value=types.SimpleNamespace())
        p.start()
        self.addCleanup(p.stop)

    def host_state(self, d: Path, boot_id, base, gen=None, trial="none", entries="", rbstatus="idle\n", bases=None):
        """A boot of the fake host in D: BOOT_ID, generation GEN (BASE's id by default) of BASE, tower-health's
        boot_trial TRIAL and boot_entries ENTRIES, tower-reboot --status RBSTATUS; the stick holds each of ENTRIES, its
        text entry_conf's, booting the base BASES names for it, else its own id's (a generation named after its base);
        ENTRIES "error" is a stick not mounted (no entries dir), "none" one without a versioned entry."""
        e = d / "media/stick/loader/entries"
        shutil.rmtree(d / "media/stick", ignore_errors=True)
        (d / "media/stick").mkdir(parents=True)
        if entries != "error":
            e.mkdir(parents=True)
        for f in entries.split() if entries not in ("error", "none") else ():
            g = f.split("+")[0].removesuffix(".conf")
            b = (bases or {}).get(f, g)
            (e / f).write_text("title towerOS %s\nlinux /toweros/%s/vmlinuz\ninitrd /toweros/%s/intel-ucode.img\n"
                               "initrd /toweros/%s/rootfs.cpio.zst\ninitrd /gen/%s/layer.cpio.zst\noptions quiet\n"
                               % (g, b, b, b, g))
        (d / "proc/sys/kernel/random").mkdir(parents=True, exist_ok=True)
        (d / "proc/sys/kernel/random/boot_id").write_text(boot_id + "\n")
        (d / "etc").mkdir(exist_ok=True)
        (d / "etc/toweros-manifest").write_text("TOWEROS_ID=%s\nTOWEROS_BASE=%s\nTOWEROS_EPOCH=1\n"
                                                % (gen or base, base))
        (d / "health").write_text("tower-health 1\nnow 4000000000\nuptime_s 100\nos toweros %s\nboot_id %s\n"
                                  "boot_trial %s\nboot_entries %s\nend\n" % (gen or base, boot_id, trial, entries))
        (d / "rbstatus").write_text(rbstatus)

    def boots(self, *steps, **states):
        """FAKE_STEPS: STEPS, one per session once armed; each of STATES (NAME=host_state's keywords) a step's name."""
        for name, kw in states.items():
            self.host_state(self.states / name, **kw)
        self.steps.write_text("".join(s + "\n" for s in steps))

    def hook(self, rc=0, exc=None):
        """The fork's AFTER_BLESS, which logs its call to self.hooks and returns RC (or raises EXC)."""
        def after_bless(host, bid, root):
            self.hooks.append((host, bid, root))
            if exc:
                raise exc
            return rc
        extension.local.return_value = types.SimpleNamespace(AFTER_BLESS=after_bless)

    def mount_table(self, *lines):
        """The fake host's /proc/self/mounts: tmpfs on / and LINES."""
        self.mounts.write_text("".join(x + "\n" for x in ("rootfs / tmpfs rw,size=8g 0 0",) + lines))

    def run_deploy(self, *args, host="root@192.0.2.10", id=ID):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = deploy.main([*args, host, id], root=self.root)
        return rc, out.getvalue(), err.getvalue()

    def host_tree(self):
        """Every path under the fake host's DIR."""
        return sorted(str(p.relative_to(self.dest)) for p in self.dest.rglob("*"))

    def calls(self):
        return self.log.read_text().split("\n")[:-1] if self.log.exists() else []

    def preflight_base(self, check, runner=True):
        """The host's base without a preflight (one before R194); the build's rootfs.cpio.zst a root holding this tree's
        runner (unless not RUNNER), a check R999.sh that logs its PF_BASE and its base's manifest to FAKE_PF_LOG, then
        runs CHECK, the base's manifest and a file the bootstrap leaves packed; SHA256SUMS sealed again."""
        (self.hroot / "usr/libexec/toweros/preflight").unlink()
        r = self.tmp / "root"
        d = r / "usr/share/toweros/preflight.d"
        d.mkdir(parents=True)
        (r / "usr/libexec/toweros").mkdir(parents=True)
        if runner:
            shutil.copy(REPO / "rootfs/usr/libexec/toweros/preflight", r / "usr/libexec/toweros/preflight")
        (d / "R999.sh").write_text('echo "$PF_BASE $(cat "$PF_BASE/etc/toweros-manifest")" >> "$FAKE_PF_LOG"\n' + check)
        (r / "etc").mkdir()
        (r / "etc/toweros-manifest").write_text("TOWEROS_ID=%s\n" % ID)
        (r / "usr/libexec/toweros/layer-build").write_text("not unpacked\n")
        names = "".join(str(p.relative_to(r)) + "\n" for p in sorted(r.rglob("*")))
        cpio = subprocess.run(["cpio", "-o", "-H", "newc"], cwd=r, input=names.encode(), capture_output=True,
                              check=True)
        zst = subprocess.run(["zstd", "-q", "-c"], input=cpio.stdout, capture_output=True, check=True)
        (self.build / "rootfs.cpio.zst").write_bytes(zst.stdout)
        r = subprocess.run(["sha256sum", *FILES[1:]], cwd=self.build, capture_output=True, text=True, check=True)
        (self.build / "SHA256SUMS").write_text(r.stdout)

    def scratch_left(self):
        """What the bootstrap left in the fake host's /var/tmp/toweros."""
        s = self.hroot / "var/tmp/toweros"
        return sorted(os.listdir(s)) if s.exists() else []

    def test_fresh_copy_then_install(self):
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertEqual(sorted(os.listdir(self.dest / ID)), sorted(FILES))
        self.assertEqual((self.dest / ID / "vmlinuz").read_text(), "content of vmlinuz\n")
        self.assertFalse((self.dest / (ID + ".tmp")).exists())
        self.assertEqual(self.calls(), [ID])
        self.assertIn("reboot", out.splitlines()[-1])
        self.assertIn("--reboot", out.splitlines()[-1])  # the one command that reboots and waits (R196)
        self.assertIn(OLD_BASE_CLAUSE, out.splitlines()[-1])  # a running base may have no tower-reboot

    def test_rerun_skips_the_copy(self):
        self.assertEqual(self.run_deploy()[0], 0)
        mark = self.dest / ID / "vmlinuz"
        os.utime(mark, (1, 1))  # a copy would replace it: another inode, the tar's mtime 0
        ino = mark.stat().st_ino
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertEqual((mark.stat().st_ino, mark.stat().st_mtime), (ino, 1))
        self.assertIn("skipping the copy", out)
        self.assertEqual(self.calls(), [ID, ID])

    def test_differing_remote_refused(self):
        (self.dest / ID).mkdir(parents=True)
        (self.dest / ID / "SHA256SUMS").write_text("other\n")
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 2)
        self.assertEqual(os.listdir(self.dest / ID), ["SHA256SUMS"])
        self.assertEqual((self.dest / ID / "SHA256SUMS").read_text(), "other\n")
        self.assertEqual(self.calls(), [])

    def test_leftover_tmp_replaced(self):
        (self.dest / (ID + ".tmp")).mkdir(parents=True)
        (self.dest / (ID + ".tmp") / "junk").write_text("x")
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertEqual(sorted(os.listdir(self.dest)), [ID])
        self.assertEqual(sorted(os.listdir(self.dest / ID)), sorted(FILES))

    def test_corrupt_local_refused(self):
        (self.build / "vmlinuz").write_text("tampered\n")
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 2)
        self.assertEqual(self.host_tree(), [])

    def test_missing_or_extra_local_file_refused(self):
        (self.build / "manifest").unlink()
        self.assertEqual(self.run_deploy()[0], 2)
        (self.build / "manifest").write_text("content of manifest\n")
        (self.build / "NOT-MIRRORED").write_text("")
        self.assertEqual(self.run_deploy()[0], 2)
        self.assertEqual(self.host_tree(), [])

    def test_missing_build_refused(self):
        self.assertEqual(self.run_deploy(id="toweros-20261213.9")[0], 2)

    def test_bad_arguments_refused(self):
        self.assertEqual(self.run_deploy(id="../etc")[0], 2)
        self.assertEqual(self.run_deploy(id="toweros-20261213.1; reboot")[0], 2)
        for argv in (["--dest", str(self.dest), "h", ID], ["onlyhost"], ["-x", "h", ID], ["-oProxyCommand=x", ID]):
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(deploy.main(argv, root=self.root), 2, argv)
        for dest in ("relative/dir", "/a b", "/a;b", "/a/../b"):
            with mock.patch.dict(os.environ, {"TD_DEST": dest}), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(deploy.main(["h", ID], root=self.root), 2, dest)
        self.assertEqual(self.host_tree(), [])
        self.assertEqual(self.calls(), [])

    def test_dest_not_a_zfs_mount_refused(self):
        # the hdd pool not imported: DIR is a plain dir of the RAM root, or absent; never made, nothing copied into it
        for table in ((), ("hdd/backups %s zfs rw 0 0" % self.dest.parent,), ("/dev/sdb1 %s ext4 rw 0 0" % self.dest,)):
            with self.subTest(table=table):
                self.mount_table(*table)
                rc, out, err = self.run_deploy()
                self.assertEqual(rc, 2)
                self.assertIn("not a mounted zfs dataset", err)
                self.assertEqual(self.host_tree(), [])
        self.dest.rmdir()
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 2)
        self.assertFalse(self.dest.exists())
        self.assertEqual(self.calls(), [])

    def test_same_sums_but_not_the_complete_copy_refused(self):
        # an interrupted copy by hand that put SHA256SUMS first; one whose file is damaged; one with a stray file
        def only_sums(d):
            for f in FILES[1:]:
                (d / f).unlink()

        def damaged(d):
            (d / "vmlinuz").write_text("damaged\n")

        def stray(d):
            (d / "NOT-MIRRORED").write_text("")

        for spoil in (only_sums, damaged, stray):
            with self.subTest(spoil.__name__):
                shutil.rmtree(self.dest / ID, ignore_errors=True)
                self.log.unlink(missing_ok=True)
                shutil.copytree(self.build, self.dest / ID)
                spoil(self.dest / ID)
                before = {p: (self.dest / ID / p).read_bytes() for p in os.listdir(self.dest / ID)}
                rc, out, err = self.run_deploy()
                self.assertEqual(rc, 2)
                self.assertIn("not this build's complete copy", err)
                self.assertEqual({p: (self.dest / ID / p).read_bytes() for p in os.listdir(self.dest / ID)}, before)
                self.assertEqual(self.calls(), [])

    def test_failed_copy_leaves_no_dir(self):
        script(self.bin / "sha256sum", "#!/bin/sh\nexit 1\n")  # the host's check fails
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 1)
        self.assertFalse((self.dest / ID).exists())
        self.assertFalse((self.dest / (ID + ".tmp")).exists())
        self.assertEqual(self.calls(), [])

    def test_tower_update_failure_is_1_and_rerun_skips_copy(self):
        os.environ["FAKE_RC"] = "1"
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 1)
        self.assertNotIn("reboot", out)
        self.assertIn("fix what it said, then rerun tw deploy", err)
        del os.environ["FAKE_RC"]
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertIn("skipping the copy", out)

    def test_tower_update_refusal_is_2_and_rerun_skips_copy(self):
        # tower-update's own 2 (R186) is kept: this run left the stick as it was
        os.environ["FAKE_RC"] = "2"
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 2, err)
        self.assertNotIn("reboot", out)
        self.assertIn("fix what it said, then rerun tw deploy", err)
        del os.environ["FAKE_RC"]
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertIn("skipping the copy", out)

    def test_a_dropped_session_says_tower_update_may_have_finished(self):
        os.environ["FAKE_RC"] = "255"  # ssh's own: the session failed or dropped
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 1)
        self.assertIn("ssh exit 255", err)
        self.assertIn("may have run to its end", err)
        self.assertNotIn("fix what it said", err)

    @unittest.skipUnless(shutil.which("cpio") and shutil.which("zstd"), "needs cpio and zstd (the fake host unpacks)")
    def test_preflight_bootstrap_runs_when_host_lacks_it(self):
        # R194's bootstrap: the host's tower-update runs no preflight, so the copied base's runs on the host before it
        self.preflight_base('echo "WARN R999: a warning"\n')
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        runs = self.pflog.read_text().splitlines()
        self.assertEqual(len(runs), 1, runs)
        scratch, manifest = runs[0].split(" ", 1)
        self.assertEqual(Path(scratch).parent, self.hroot / "var/tmp/toweros")
        self.assertEqual(manifest, "TOWEROS_ID=%s" % ID)  # PF_BASE holds the base's manifest (ovmf.sh reads it)
        self.assertIn("preflight: WARN R999: a warning\n", out)
        self.assertLess(out.index("preflight: WARN R999"), out.index("installed %s" % ID))
        self.assertEqual(self.calls(), [ID])
        self.assertEqual(self.scratch_left(), [])

    @unittest.skipUnless(shutil.which("cpio") and shutil.which("zstd"), "needs cpio and zstd (the fake host unpacks)")
    def test_preflight_bootstrap_unpacks_only_the_runner_its_checks_and_manifest(self):
        self.preflight_base('f=$(cd "$PF_BASE" && find . -type f | LC_ALL=C sort | tr "\\n" " ")\n'
                            'echo "WARN R999: $f"\n')
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertIn("preflight: WARN R999: ./etc/toweros-manifest ./usr/libexec/toweros/preflight "
                      "./usr/share/toweros/preflight.d/R999.sh \n", out)

    @unittest.skipUnless(shutil.which("cpio") and shutil.which("zstd"), "needs cpio and zstd (the fake host unpacks)")
    def test_preflight_bootstrap_refusal_exits_2(self):
        self.preflight_base('echo "FAIL R999: the host is not ready"\n')
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 2, err)
        self.assertIn("preflight: FAIL R999: the host is not ready\n", out)
        self.assertIn("%s's preflight refused root@192.0.2.10 (rc 2): nothing installed" % ID, err)
        self.assertNotIn("reboot", out)
        self.assertEqual(self.calls(), [])  # no tower-update
        self.assertEqual(self.scratch_left(), [])
        self.assertEqual(sorted(os.listdir(self.dest / ID)), sorted(FILES))  # the copy kept for the rerun

    @unittest.skipUnless(shutil.which("cpio") and shutil.which("zstd"), "needs cpio and zstd (the fake host unpacks)")
    def test_preflight_bootstrap_skipped_when_host_has_it(self):
        # a host whose base carries a runner: its tower-update runs the new base's, so deploy does not
        self.preflight_base('echo "FAIL R999: never run"\n')
        (self.hroot / "usr/libexec/toweros/preflight").write_text("exit 9\n")
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.pflog.exists())
        self.assertNotIn("preflight", out)
        self.assertEqual(self.calls(), [ID])
        self.assertEqual(self.scratch_left(), [])

    @unittest.skipUnless(shutil.which("cpio") and shutil.which("zstd"), "needs cpio and zstd (the fake host unpacks)")
    def test_preflight_bootstrap_base_without_one(self):
        # a base with no runner (one before R194, deployed again): nothing to run
        self.preflight_base('echo "FAIL R999: never run"\n', runner=False)
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.pflog.exists())
        self.assertEqual(self.calls(), [ID])
        self.assertEqual(self.scratch_left(), [])

    def test_preflight_bootstrap_unpack_failure_is_1(self):
        # the host lacks a runner and the copy's rootfs.cpio.zst does not unpack: nothing installed, the scratch removed
        (self.hroot / "usr/libexec/toweros/preflight").unlink()
        rc, out, err = self.run_deploy()
        self.assertEqual(rc, 1)
        self.assertIn("cannot unpack %s/%s/rootfs.cpio.zst" % (self.dest, ID), err)
        self.assertIn("%s's preflight could not run on root@192.0.2.10" % ID, err)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.scratch_left(), [])

    def test_an_interrupt_during_tower_update_says_it_goes_on(self):
        real = deploy.ssh

        def ssh(host, command, *a, **kw):
            if command.startswith("tower-update "):
                raise KeyboardInterrupt
            return real(host, command, *a, **kw)

        with mock.patch.object(deploy, "ssh", ssh):
            rc, out, err = self.run_deploy()
        self.assertEqual(rc, 130)
        self.assertIn("tower-update %s goes on on root@192.0.2.10" % ID, err)

    def test_an_interrupt_before_tower_update_says_nothing_installed(self):
        real = deploy.ssh
        (self.hroot / "usr/libexec/toweros/preflight").unlink()  # the bootstrap's session runs too
        for step, start in (("the probe", "if ! awk "), ("the copy", "set -e; rm -rf "), ("the preflight", "[ ! -e ")):
            def ssh(host, command, *a, start=start, **kw):
                if command.startswith(start):
                    raise KeyboardInterrupt
                return real(host, command, *a, **kw)

            with self.subTest(step), mock.patch.object(deploy, "ssh", ssh):
                rc, out, err = self.run_deploy()
                self.assertEqual(rc, 130)
                self.assertEqual(err, "\ntw deploy: interrupted: nothing installed on root@192.0.2.10; rerun tw deploy "
                                      "(it replaces a half-made copy)\n")
                self.assertEqual(self.calls(), [])  # no tower-update

    def test_an_interrupt_during_the_local_check_says_nothing_installed(self):
        real = subprocess.run

        def run(argv, *a, **kw):
            if argv[0] == "sha256sum":
                raise KeyboardInterrupt
            return real(argv, *a, **kw)

        with mock.patch.object(deploy.subprocess, "run", run):
            rc, out, err = self.run_deploy()
        self.assertEqual(rc, 130)
        self.assertIn("interrupted: nothing installed on root@192.0.2.10", err)
        self.assertEqual(self.host_tree(), [])

    def test_tw_help_has_the_whole_synopsis(self):
        synopsis = deploy.USAGE.removeprefix("usage: tw ").rstrip()
        self.assertIn("  %s " % synopsis, tw_main.USAGE)
        self.assertIn("#   tw %s " % synopsis, (REPO / "tools/tw").read_text())

    # ---------------------------------------------------------------- --reboot and --resume (R196)
    def boot_states(self):
        """The boots a deploy of ID meets: the old one with its tower-reboot armed, ID's trial pending, ID blessed, and
        the fallback to OLD once ID's trial failed (bless marked its entry +0)."""
        armed = "%s armed (pid 4242): stopping the guests without autostart (at most 600 s), then rebooting\n" % LATER
        return dict(
            stopping=dict(boot_id=BOOT0, base=OLD, entries=OLD + ".conf",
                          rbstatus="armed 4242 since %s\n%s%s shutdown sent to guest-a (no autostart)\n"
                          % (LATER, armed, LATER)),
            pending=dict(boot_id=BOOT1, base=ID, trial=ID + "+2-1.conf pending",
                         entries="%s+2-1.conf %s.conf" % (ID, OLD)),
            blessed=dict(boot_id=BOOT1, base=ID, trial=ID + "+2-1.conf done", entries="%s.conf %s.conf" % (ID, OLD)),
            fallback=dict(boot_id=BOOT2, base=OLD, entries="%s+0-1.conf %s.conf" % (ID, OLD)))

    def test_reboot_blessed_runs_hook(self):
        self.hook()
        self.boots("stopping", "stopping", "down", "pending", "pending", "blessed", **self.boot_states())
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls(), [ID, "tower-reboot"])
        self.assertLess(out.index("armed (pid 4242)"), out.index("blessed"))
        self.assertIn("pending", out)
        self.assertIn("%s blessed on root@192.0.2.10" % ID, out)
        self.assertEqual(self.hooks, [("root@192.0.2.10", ID, self.root)])

    def test_deploy_passes_hibernate(self):
        # --hibernate GUEST, repeatable, goes to the host's tower-reboot whole (a name with a space or a quote stays
        # one argument); it needs --reboot, and --resume takes none
        self.boots("stopping", "stopping", "down", "pending", "pending", "blessed", **self.boot_states())
        rc, out, err = self.run_deploy("--reboot", "--hibernate", "guest a", "--hibernate", "it's")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls(), [ID, "tower-reboot [--hibernate] [guest a] [--hibernate] [it's]"])  # each argument whole
        for argv in (["--hibernate", "g"], ["--resume", "--hibernate", "g"], ["--reboot", "--hibernate"],
                     ["--reboot", "--hibernate", "-x"], ["--reboot", "--hibernate", ""]):
            self.log.unlink(missing_ok=True)
            with self.subTest(argv=argv):
                with contextlib.redirect_stderr(io.StringIO()) as e:
                    self.assertEqual(deploy.main([*argv, "root@192.0.2.10", ID], root=self.root), 2)
                self.assertIn("usage: tw deploy", e.getvalue())
                self.assertEqual(self.calls(), [])

    def test_hibernate_kept_in_the_follow_up_commands(self):
        # the commands deploy tells the operator to run by hand carry the --hibernate guests, quoted
        os.environ["FAKE_RB_RC"] = "2"
        rc, out, err = self.run_deploy("--reboot", "--hibernate", "guest a")
        self.assertEqual(rc, 2)
        self.assertIn("ssh root@192.0.2.10 %s" % shlex.quote("tower-reboot --hibernate 'guest a'"), err)

    def test_reboot_fell_back(self):
        # the host answers again, but its booted base is still the old one: ID's trial failed
        self.hook()
        self.boots("down", "old", old=dict(boot_id=BOOT1, base=OLD, entries="%s+0-3.conf %s.conf" % (ID, OLD)))
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("fell back to %s" % OLD, err)
        self.assertEqual(self.hooks, [])

    def test_reboot_second_reboot_into_the_fallback(self):
        # ID's trial boots, then fails: the host reboots again, into OLD; the newest boot is judged
        self.hook()
        self.boots("down", "pending", "pending", "down", "fallback", **self.boot_states())
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("pending", out)
        self.assertIn("fell back to %s" % OLD, err)
        self.assertEqual(self.hooks, [])

    def test_reboot_trial_marked_bad_is_not_blessed(self):
        # bless failed the trial: its counted entry is gone (boot_trial done) but renamed +0, not counter-less
        self.hook()
        st = self.boot_states()
        st["marked"] = dict(boot_id=BOOT1, base=ID, trial=ID + "+2-1.conf done",
                            entries="%s+0-1.conf %s.conf" % (ID, OLD))
        self.boots("down", "marked", "marked", "down", "fallback", **st)
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("fell back to %s" % OLD, err)
        self.assertEqual(self.hooks, [])

    def test_reboot_host_silent(self):
        os.environ["TD_TIMEOUT_S"] = "0"
        self.boots("down")
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("outcome unknown", err)
        self.assertIn("no answer", err)  # the last thing seen
        self.assertIn("tw deploy root@192.0.2.10 %s --resume" % ID, err)

    def test_reboot_not_rebooted(self):
        # tower-reboot gave up (a guest still runs): the old boot stays, idle; a give-up line older than the arming is
        # not this run's
        self.hook()
        st = self.boot_states()
        st["stale"] = dict(boot_id=BOOT0, base=OLD, entries=OLD + ".conf",
                           rbstatus="idle\n%s not rebooting: guest-b still runs after 600 s\n" % EARLIER)
        st["gaveup"] = dict(boot_id=BOOT0, base=OLD, entries=OLD + ".conf",
                            rbstatus="idle\n%s shutdown sent to guest-a (no autostart)\n"
                            "%s not rebooting: guest-a still runs after 600 s\n" % (LATER, LATER))
        self.boots("stopping", "stale", "gaveup", **st)
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("not rebooted: guest-a still runs after 600 s", err)
        self.assertNotIn("guest-b", err)
        self.assertIn("pending", err)  # installed: the trial waits for the next reboot
        self.assertIn(OLD_BASE_CLAUSE, err)
        self.assertEqual(self.calls(), [ID, "tower-reboot"])
        self.assertEqual(self.hooks, [])

    def test_reboot_refused_by_tower_reboot(self):
        os.environ["FAKE_RB_RC"] = "2"
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 2)
        self.assertIn("tower-reboot: another stick writer is running", err)  # its own line, passed through
        self.assertIn("installed", err)
        self.assertIn("not rebooted", err)
        self.assertEqual(self.calls(), [ID, "tower-reboot"])
        self.assertFalse(self.armed.exists())

    def test_reboot_on_a_base_without_tower_reboot(self):
        os.environ["FAKE_RB_RC"] = "127"  # the host's running base predates tower-reboot
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 2)
        self.assertIn("no tower-reboot", err)
        self.assertIn("--resume", err)

    def test_reboot_unconfirmed_is_1(self):
        # tower-reboot's 1 (its worker did not announce itself): it may reboot all the same, so --resume is said
        os.environ["FAKE_RB_RC"] = "1"
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("did not confirm its arming (rc 1)", err)
        self.assertIn("tw deploy root@192.0.2.10 %s --resume" % ID, err)
        # no boot id read: tower-reboot is not run
        del os.environ["FAKE_RB_RC"]
        self.log.unlink()
        (self.hroot / "proc/sys/kernel/random/boot_id").unlink()
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("cannot read root@192.0.2.10's boot id", err)
        self.assertEqual(self.calls(), [ID])

    def test_reboot_not_run_after_a_failed_install(self):
        os.environ["FAKE_RC"] = "1"
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertEqual(self.calls(), [ID])

    def test_resume_skips_install(self):
        self.host_state(self.hroot, **self.boot_states()["blessed"])
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls(), [])  # neither tower-update nor tower-reboot
        self.assertEqual(self.host_tree(), [])  # no copy
        self.assertIn("%s blessed on root@192.0.2.10" % ID, out)

    def test_resume_waits_for_an_armed_reboot(self):
        # tower-reboot armed: the wait runs from the boot it finds, which is no fallback
        self.armed.touch()
        self.boots("stopping", "stopping", "down", "blessed", **self.boot_states())
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls(), [])

    def test_resume_waits_while_pending(self):
        self.armed.touch()
        self.boots("pending", "pending", "blessed", **self.boot_states())
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 0, err)
        self.assertIn("pending", out)

    def test_resume_on_the_old_base(self):
        # nothing armed, the old base runs, ID's entry marked +0: a fallback, unless tower-reboot gave up since this
        # boot began
        self.host_state(self.hroot, BOOT0, OLD, entries="%s+0-3.conf %s.conf" % (ID, OLD),
                        rbstatus="idle\n%s not rebooting: guest-a still runs after 600 s\n" % EARLIER)
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("fell back to %s" % OLD, err)
        self.host_state(self.hroot, BOOT0, OLD, entries=OLD + ".conf",
                        rbstatus="idle\n%s not rebooting: guest-a still runs after 600 s\n" % LATER)
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("not rebooted: guest-a still runs after 600 s", err)

    def test_resume_untried_trial_not_fell_back(self):
        # installed, never rebooted: the old base runs and ID's entry is untried (+3, no -D), so the host did not fall
        # back; its entry is tied to ID by the base it boots, whatever the generation's name (gen_mint may mint another)
        for name in (ID, "toweros-20261214.1"):
            with self.subTest(gen=name):
                self.host_state(self.hroot, BOOT0, OLD, entries="%s+3.conf %s.conf" % (name, OLD),
                                bases={name + "+3.conf": ID})
                rc, out, err = self.run_deploy("--resume")
                self.assertEqual(rc, 1)
                self.assertIn("not rebooted: %s's trial is installed and untried (%s+3.conf)" % (ID, name), err)
                self.assertIn("ssh root@192.0.2.10 tower-reboot", err)
                self.assertIn(OLD_BASE_CLAUSE, err)  # the running base may predate tower-reboot
                self.assertNotIn("fell back", err)
        # an untried entry of another base is not ID's: a fallback
        self.host_state(self.hroot, BOOT0, OLD, entries="toweros-20261214.1+3.conf %s+0-3.conf %s.conf" % (ID, OLD))
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("fell back to %s" % OLD, err)

    def test_resume_stick_not_read_waits(self):
        # the old base runs but its stick's entries did not read (boot_entries error): neither verdict, so it waits
        os.environ["TD_TIMEOUT_S"] = "0"
        self.host_state(self.hroot, BOOT0, OLD, entries="error")
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("outcome unknown", err)
        self.assertIn("stick", err)

    def test_reboot_into_another_base_with_the_trial_untried(self):
        # the host rebooted, but into OLD with ID's entry still untried (a pin, say): not the trial's failure
        self.hook()
        st = self.boot_states()
        st["pinned"] = dict(boot_id=BOOT1, base=OLD, entries="%s+3.conf %s.conf" % (ID, OLD))
        self.boots("down", "pinned", **st)
        rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 1)
        self.assertIn("not rebooted: %s's trial is installed and untried (%s+3.conf)" % (ID, ID), err)
        self.assertNotIn("fell back", err)
        self.assertEqual(self.hooks, [])

    def test_hook_absent_ok(self):
        self.host_state(self.hroot, **self.boot_states()["blessed"])
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual((rc, err), (0, ""))
        self.assertNotIn("AFTER_BLESS", out)

    def test_hook_failure_exit_1(self):
        self.host_state(self.hroot, **self.boot_states()["blessed"])
        self.hook(rc=3)
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("AFTER_BLESS returned 3", err)
        self.assertEqual(len(self.hooks), 1)
        self.hook(exc=ValueError("boom"))
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 1)
        self.assertIn("ValueError: boom", err)  # the traceback's last line, never a crash
        self.assertNotIn("Traceback", err)

    def test_reboot_and_resume_arguments(self):
        for argv in (["--reboot", "--resume", "h", ID], ["--reboot", "--reboot", "h", ID], ["--resum", "h", ID],
                     ["h", ID, "-x"], ["--reboot", "h"]):
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(deploy.main(argv, root=self.root), 2, argv)
        for k, v in (("TD_POLL_S", "x"), ("TD_TIMEOUT_S", "-1"), ("TD_TIMEOUT_S", "1.5")):
            with mock.patch.dict(os.environ, {k: v}), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(deploy.main(["--resume", "h", ID], root=self.root), 2, (k, v))
        self.assertEqual(self.calls(), [])
        # the form without --reboot reads neither knob: it installs as before R196
        with mock.patch.dict(os.environ, {"TD_POLL_S": "x", "TD_TIMEOUT_S": "-1"}):
            rc, out, err = self.run_deploy()
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls(), [ID])

    def test_an_interrupt_while_waiting_says_resume(self):
        # the interrupt is in deploy's sleep alone (its `time`, not the module's sleep, which subprocess's wait calls
        # too, for an ssh that ends a moment after its output does, as here and on a loaded box)
        script(self.bin / "ssh", FAKE_SSH.replace('exec sh -c "$1"', 'sh -c "$1"\nrc=$?\nexec > /dev/null 2>&1\n'
                                                  'sleep 0.1\nexit $rc'))
        self.boots("stopping", **self.boot_states())
        waits = types.SimpleNamespace(monotonic=time.monotonic, sleep=mock.Mock(side_effect=KeyboardInterrupt))
        with mock.patch.object(deploy, "time", waits):
            rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 130)
        self.assertIn("goes on", err)
        self.assertIn("tw deploy root@192.0.2.10 %s --resume" % ID, err)

    def test_an_interrupt_before_the_arming_says_nothing_armed(self):
        real = deploy.ssh

        def ssh(host, command, *a, **kw):
            if command.startswith("cat ") and "boot_id" in command:
                raise KeyboardInterrupt
            return real(host, command, *a, **kw)

        with mock.patch.object(deploy, "ssh", ssh):
            rc, out, err = self.run_deploy("--reboot")
        self.assertEqual(rc, 130)
        self.assertIn("nothing was armed", err)
        self.assertNotIn("goes on", err)
        self.assertEqual(self.calls(), [ID])

    def test_an_interrupt_in_the_hook_says_blessed(self):
        self.host_state(self.hroot, **self.boot_states()["blessed"])
        self.hook(exc=KeyboardInterrupt())
        rc, out, err = self.run_deploy("--resume")
        self.assertEqual(rc, 130)
        self.assertIn("%s is blessed on root@192.0.2.10" % ID, err)
        self.assertIn("AFTER_BLESS", err)
        self.assertNotIn("--resume", err)

    def test_a_hung_session_before_the_wait_is_a_failed_one(self):
        # the boot id's read and tower-reboot's session have a timeout: one that expires is a failed session
        real = deploy.ssh
        for cmd, said, called in (("cat ", "cannot read root@192.0.2.10's boot id (timed out)", [ID]),
                                  ("tower-reboot", "did not confirm its arming (timed out)", [ID])):
            with self.subTest(cmd=cmd):
                self.log.unlink(missing_ok=True)

                def ssh(host, command, *a, timeout=None, **kw):
                    if command.startswith(cmd) and "--status" not in command:
                        self.assertIsNotNone(timeout)
                        raise subprocess.TimeoutExpired(command, timeout)
                    return real(host, command, *a, timeout=timeout, **kw)

                with mock.patch.object(deploy, "ssh", ssh):
                    rc, out, err = self.run_deploy("--reboot")
                self.assertEqual(rc, 1)
                self.assertIn(said, err)
                self.assertIn("--resume", err)
                self.assertEqual(self.calls(), called)


if __name__ == "__main__":
    unittest.main()
