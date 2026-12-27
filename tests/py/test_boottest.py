"""tools/towerdev/boottest.py (tw boot-test): its serial console driver against a scripted line (a getty, a login and
a shell that answers the driver's framing), the guest-output parsers, and the CLI's refusals and pass record with the
boot itself stubbed (the real one needs /dev/kvm, Docker and minutes: it runs by hand, never in tw test)."""

import contextlib
import hashlib
import io
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

from towerdev import boottest

REPO = Path(__file__).resolve().parents[2]
# run()'s framing as the guest's shell sees one line: the start marker, the command in a subshell, the end marker
WRAP = re.compile(r"printf '\\nTB%s-(?P<tok>[0-9a-z]+)\\n' S; \( (?P<cmd>.*) \) < /dev/null 2>&1; "
                  r"printf '\\nTB%s-(?P=tok)-%s\\n' E \$\?")


class FakeLine:
    """A scripted serial line: a getty's prompt, login's Password:, then a shell. A line run() frames is answered with
    its markers around OUTPUTS[cmd] (rc, text; default 0 and nothing); any other line gets an empty answer. Output is
    handed out a few bytes per read, so markers and prompts arrive split. ECHO: the tty echoes each typed line first.
    PROMPTS: cmd → (rc, before, rest), a command that reads the console: its start marker and BEFORE (its prompt among
    it) come at once, REST and its end marker only once the end of input (Ctrl-D, b"\x04") is typed. ASKS false: login
    asks no password (busybox's, for an empty password field) and the shell's prompt comes at once; ANSWERS false: the
    shell prompts but answers no framed line."""

    def __init__(self, outputs: dict | None = None, echo: bool = False, banner: str = "OpenRC 0.6 ... [ ok ]\r\n",
                 password: str | None = None, prompts: dict | None = None, asks: bool = True, answers: bool = True):
        self.out = bytearray((banner + "toweros login: ").encode())
        self.outputs = outputs or {}
        self.prompts = prompts or {}  # PROMPTS (module docstring)
        self.held = b""  # a prompting command's rest, until the end of input
        self.echo = echo
        self.password = password  # None: any password logs in; else another gets busybox login's refusal
        self.asks, self.answers = asks, answers
        self.state = "login"
        self.typed: list[str] = []
        self.given = b""  # every byte handed out
        self.given_at_eof: bytes | None = None  # what had been handed out when Ctrl-D came

    def read(self, timeout: float) -> bytes:
        if not self.out:
            time.sleep(min(timeout, 0.01))
            return b""
        chunk = bytes(self.out[:5])
        del self.out[:5]
        self.given += chunk
        return chunk

    def write(self, data: bytes) -> None:
        line = data.decode().removesuffix("\r")
        self.typed.append(line)
        if self.echo and self.state != "password":
            self.out += (line + "\r\n").encode()
        if self.state == "login" and not self.asks:
            self.state = "shell"
            self.out += b"\r\nWelcome to towerOS\r\ntoweros:~# "
        elif self.state == "login":
            self.state = "password"
            self.out += b"Password: "
        elif self.state == "password" and self.password is not None and line != self.password:
            # busybox 1.37's login (alpine 3.24.2, measured): `\nLogin incorrect`, then getty's prompt again
            self.state = "login"
            self.out += b"\r\nLogin incorrect\r\ntoweros login: "
        elif self.state == "password":
            self.state = "shell"
            self.out += b"\r\nWelcome to towerOS\r\ntoweros:~# "
        elif not self.answers:
            pass
        elif line == "\x04":
            self.given_at_eof = self.given
            self.out += self.held
            self.held = b""
        else:
            m = WRAP.fullmatch(line)
            if m and m["cmd"] in self.prompts:
                rc, before, rest = self.prompts[m["cmd"]]
                self.out += f"\r\nTBS-{m['tok']}\r\n{before}".encode()
                self.held = f"{rest}\r\nTBE-{m['tok']}-{rc}\r\n".encode()
            elif m:
                rc, text = self.outputs.get(m["cmd"], (0, ""))
                self.out += f"\r\nTBS-{m['tok']}\r\n{text}\r\nTBE-{m['tok']}-{rc}\r\n".encode()


def console(line: FakeLine, log=None) -> boottest.Console:
    c = boottest.Console(line, log=log)
    c.secret_delay = 0
    c.answer_s = 0.5
    return c


class ConsoleCases(unittest.TestCase):
    def test_run_returns_rc_and_output(self):
        line = FakeLine({"zpool list -H -o name": (0, "nvme\r\nhdd\r\n"), "false": (1, ""),
                         "tower-init --yes": (2, "tower-init: refused\r\n")})
        c = console(line)
        c.login("root", "pw")
        self.assertEqual(line.typed[:2], ["root", "pw"], "the user, then the password at its prompt")
        self.assertEqual(c.run("zpool list -H -o name", 5), (0, "nvme\nhdd"))
        self.assertEqual(c.run("false", 5), (1, ""))
        self.assertEqual(c.run("tower-init --yes", 5), (2, "tower-init: refused"))
        self.assertEqual(c.run("true", 5), (0, ""), "a command with no script answers rc 0, no output")

    def test_run_ignores_kernel_noise_between_markers(self):
        out = ("nvme\r\n[   12.345678] zfs: module loaded\r\n<4>[  13.1] toweros-bless: soak\r\nhdd\r\n"
               "[ 1234.5] e1000e: link up\r\n")
        line = FakeLine({"zpool list -H -o name": (0, out)}, echo=True)
        c = console(line)
        c.login("root", "pw")
        self.assertEqual(c.run("zpool list -H -o name", 5), (0, "nvme\nhdd"),
                         "the kernel's lines go, the command's stay; the tty echo of the framed line never matches")

    def test_run_keeps_a_character_split_across_reads(self):
        # tower-config switch's summary line (`<id2> → <gen>: …`): the reads hand out 5 bytes, → is 3
        line = FakeLine({"tower-config switch": (0, "toweros-1 →→→ toweros-2: 1 path\r\n")})
        c = console(line)
        c.login("root", "pw")
        self.assertEqual(c.run("tower-config switch", 5), (0, "toweros-1 →→→ toweros-2: 1 path"))

    def test_run_types_an_enter_ahead_then_the_end_of_input_at_the_prompt(self):
        # tower-config switch reading the console: an Enter typed at once (a line typed ahead, which its drain must
        # discard), and Ctrl-D once its prompt is out, never before: then its last line, the end marker
        cmd = "tower-config switch --confirm-within 1m < /dev/tty"
        before = "toweros-1 → toweros-2: 1 path\r\npress Enter within 1 min to keep it; otherwise …\r\n"
        line = FakeLine(prompts={cmd: (0, before, "pending: tower-config confirm keeps it until 12:01:00")})
        log = io.BytesIO()
        c = console(line, log=log)
        c.login("root", "pw")
        n = len(line.typed)
        rc, out = c.run(cmd, 5, typed_ahead=r"press Enter within")
        self.assertEqual(rc, 0)
        self.assertTrue(out.startswith("toweros-1 → toweros-2: 1 path\npress Enter within"), out)
        self.assertTrue(out.endswith("\npending: tower-config confirm keeps it until 12:01:00"), out)
        framed, enter, eof = line.typed[n:]
        self.assertTrue(WRAP.fullmatch(framed), framed)
        self.assertEqual((enter, eof), ("", "\x04"), "an Enter right after the line, then the end of input")
        self.assertIn(b"press Enter within", line.given_at_eof, "Ctrl-D once the prompt was read, never before")
        self.assertIn("Enter, typed ahead", log.getvalue().decode())
        self.assertIn("Ctrl-D", log.getvalue().decode())

    def test_run_typed_ahead_ends_at_the_end_marker_with_no_prompt(self):
        # a switch that refuses before its prompt: its end marker, and no end of input typed
        cmd = "tower-config switch --confirm-within 1m < /dev/tty"
        line = FakeLine({cmd: (2, "tower-config: refused\r\n")})
        c = console(line)
        c.login("root", "pw")
        n = len(line.typed)
        self.assertEqual(c.run(cmd, 5, typed_ahead=r"press Enter within"), (2, "tower-config: refused"))
        self.assertEqual(line.typed[n + 1:], [""], "the Enter typed ahead, no Ctrl-D")

    def test_wait_for_timeout_raises(self):
        line = FakeLine()
        c = console(line)
        t0 = time.monotonic()
        with self.assertRaises(TimeoutError):
            c.wait_for(r"never printed", 0.3)
        self.assertLess(time.monotonic() - t0, 5)
        self.assertIn("login:", c.wait_for(r"login:", 5), "what was read stays for the next wait")

    def test_wait_for_consumes_through_the_match(self):
        c = console(FakeLine(banner="Linux version 6.18\r\nboot\r\n"))
        self.assertTrue(c.wait_for(r"Linux version", 5).endswith("Linux version"))
        with self.assertRaises(TimeoutError):
            c.wait_for(r"Linux version", 0.3)

    def test_a_login_returns_what_the_console_printed_up_to_gettys_prompt(self):
        line = FakeLine(banner="[    0.000001] cmdline\r\n[    2.4] toweros-early: efi_pstore enabled\r\n * ok\r\n")
        self.assertRegex(console(line).login("root", "pw", timeout=5),
                         r"(?s)^\[    0\.000001\] cmdline\n.*toweros-early: efi_pstore enabled\n \* ok\n.*login:$")

    def test_a_refused_login_raises_at_once(self):
        c = console(FakeLine(password="right-pw"))
        t0 = time.monotonic()
        with self.assertRaises(boottest.LoginRefused) as cm:
            c.login("root", "wrong-pw")
        self.assertLess(time.monotonic() - t0, 5, "login's refusal, not the 60 s wait for a shell prompt")
        self.assertIn("Login incorrect", str(cm.exception))
        c = console(FakeLine(password="right-pw"))
        c.login("root", "right-pw")
        self.assertEqual(c.run("true", 5), (0, ""))

    def test_a_login_that_does_not_complete_raises_a_failed_login(self):
        # no Password: (an empty password field: busybox's login asks none), or a shell that answers nothing: a failed
        # login, told apart from a getty that never prompted (TimeoutError: after `exit`, a shell that did not exit)
        self.assertTrue(issubclass(boottest.LoginRefused, boottest.LoginFailed), "a refused password is a failed login")
        self.assertEqual(boottest.Console(FakeLine()).answer_s, 60, "login's own answers come within 60 s")
        for line, why in ((FakeLine(asks=False), "/Password:/ on the serial line within 0.5 s after the user name"),
                          (FakeLine(answers=False), "on the serial line within 0.5 s from the shell")):
            c = console(line)
            t0 = time.monotonic()
            with self.assertRaises(boottest.LoginFailed) as cm:
                c.login("root", "pw")
            self.assertLess(time.monotonic() - t0, 5, "within answer_s")
            self.assertNotIsInstance(cm.exception, boottest.LoginRefused)
            self.assertNotIsInstance(cm.exception, TimeoutError)
            self.assertIn(why, str(cm.exception))
        mute = FakeLine()
        mute.out.clear()  # no getty prompt at all
        with self.assertRaises(TimeoutError):
            console(mute).login("root", "pw", 0.3)

    def test_log_keeps_the_line_but_never_the_password(self):
        log = io.BytesIO()
        c = console(FakeLine(), log=log)
        c.login("root", "s3cret-pw")
        c.run("true", 5)
        text = log.getvalue().decode()
        self.assertIn("toweros login:", text)
        self.assertNotIn("s3cret-pw", text)

    def test_closed_line_raises_eof(self):
        class Closed:
            def read(self, timeout):
                raise EOFError("qemu exited")

            def write(self, data):
                raise EOFError("qemu exited")

        with self.assertRaises(EOFError):
            boottest.Console(Closed()).wait_for("x", 5)

        with tempfile.TemporaryDirectory(prefix="tw-boot.") as d:
            bt = boottest.BootTest(Path(d), "0" * 40, False, "docker", "/dev/kvm")
            self.assertEqual(bt.qemu_said(), "", "no scratch yet")
            bt.scratch = Path(d)
            (bt.scratch / "qemu.log").write_text("qemu-system-x86_64: -netdev user: DNS must be different\n\n")
            with self.assertRaises(boottest.Fail) as cm:
                bt.checks(boottest.Console(Closed()), "toweros-20990101.1", "toweros-20990101.2")
        self.assertEqual(cm.exception.step, "boot1")
        self.assertTrue(cm.exception.why.endswith(": qemu-system-x86_64: -netdev user: DNS must be different"),
                        cm.exception.why)


class Parsers(unittest.TestCase):
    def test_by_id_picks_the_whole_disk(self):
        ls = ("ata-QEMU_HARDDISK_BOOTHDD0\nata-QEMU_HARDDISK_BOOTHDD0-part1\nnvme-QEMU_NVMe_Ctrl_BOOTNVME0\n"
              "nvme-QEMU_NVMe_Ctrl_BOOTNVME0_1\nnvme-nvme.1b36-424f-00000001\nusb-QEMU_QEMU_HARDDISK_1-0:0\n")
        self.assertEqual(boottest.by_id(ls, "nvme", "BOOTNVME0"), "nvme-QEMU_NVMe_Ctrl_BOOTNVME0")
        self.assertEqual(boottest.by_id(ls, "ata", "BOOTHDD0"), "ata-QEMU_HARDDISK_BOOTHDD0")
        self.assertIsNone(boottest.by_id(ls, "ata", "BOOTUPD0"))

    def test_health_names_the_running_id_and_the_trial(self):
        rep = ("tower-health 1\nos toweros toweros-20990101.2\nboot_selected toweros-20990101.2+2-1.conf\n"
               "boot_trial toweros-20990101.2+2-1.conf done\nend\n")
        self.assertEqual(boottest.health(rep), ("toweros-20990101.2", "toweros-20990101.2+2-1.conf", "done"))
        self.assertEqual(boottest.health("os unknown\nboot_trial none\n"), (None, "none", None))

    def test_unmounted_state(self):
        state = "nvme/sys/qemu /var/lib/qemu\nnvme/sys/log /var/log\n"
        mounts = "nvme/sys/qemu /var/lib/qemu zfs rw 0 0\ntmpfs /var/log tmpfs rw 0 0\n"
        self.assertEqual(boottest.unmounted(state, mounts), ["nvme/sys/log /var/log"])
        self.assertEqual(boottest.unmounted(state, mounts + "nvme/sys/log /var/log zfs rw 0 0\n"), [])

    def test_sshd_listens(self):
        self.assertTrue(boottest.listens_22("tcp        0      0 0.0.0.0:22     0.0.0.0:*    LISTEN\n"))
        self.assertFalse(boottest.listens_22("tcp        0      0 0.0.0.0:2222   0.0.0.0:*    LISTEN\n"))

    def test_graceful_shutdown_signs(self):
        self.assertTrue(boottest.graceful(GRACEFUL), "a real run's timer reboot")
        mount_ro, down, restart = boottest.SHUTDOWN_SIGNS
        self.assertEqual(restart, "reboot: Restarting system", "the kernel's kernel_restart(): reboot(2) reached")
        self.assertFalse(boottest.graceful(GRACEFUL.replace(mount_ro, "")), "OpenRC's shutdown never got to mount-ro")
        self.assertFalse(boottest.graceful(GRACEFUL.replace(down, "")), "busybox init never went down")
        self.assertFalse(boottest.graceful(GRACEFUL.replace(restart, "")), "reboot(2) never reached")
        self.assertFalse(boottest.graceful(HUNG), "init went down, then hung until softdog's panic reset the host")
        self.assertFalse(boottest.graceful(f"{down}\n * {mount_ro} ... [ ok ]\n{restart}\nLinux version"),
                         "out of order")
        self.assertFalse(boottest.graceful(f"[ 1.0] {restart}\n * {mount_ro} ... [ ok ]\n{down}\nLinux version"),
                         "out of order: a reboot(2) before the shutdown (reboot -f), then a shutdown's lines")
        self.assertFalse(boottest.graceful(PANIC))
        self.assertFalse(boottest.graceful(RESET), "a reset prints nothing of a shutdown")
        self.assertFalse(boottest.graceful(""))

    def test_the_timer_lines_kernel_timestamp(self):
        # the timer's line as the console prints it (a real run's), and the fake's: its kernel timestamp, the time the
        # window is measured to on the guest's clock
        real = ("[  637.818990] toweros-config: switch toweros-20261211.3 not confirmed by 11:08:47: rebooting into "
                "toweros-20261211.2\r\n[  637.929780] watchdog: watchdog0: watchdog did not stop!\n")
        self.assertEqual(boottest.timer_stamp(real + GRACEFUL, "toweros-20261211.3", "toweros-20261211.2"), 637.81899)
        self.assertEqual(boottest.timer_stamp(TIMER_LINE + GRACEFUL, GENR, ID2), 600.104512)
        self.assertEqual(boottest.timer_stamp("TBE-62x5e1346c6-0" + TIMER_LINE + GRACEFUL, GENR, ID2), 600.104512,
                         "a kernel line that starts mid-line")
        unstamped = TIMER_LINE.split("] ", 1)[1]
        self.assertTrue(boottest.timer_line(unstamped + GRACEFUL, GENR, ID2))
        self.assertIsNone(boottest.timer_stamp(unstamped + GRACEFUL, GENR, ID2), "a console with no timestamps")
        self.assertIsNone(boottest.timer_stamp(TIMER_LINE.replace(GENR, GEN) + GRACEFUL, GENR, ID2), "not its line")
        self.assertIsNone(boottest.timer_stamp(GRACEFUL + TIMER_LINE, GENR, ID2), "after the shutdown: not the timer's")

    def test_the_uptime_after_a_command(self):
        # UPTIME_AFTER's line, the output's last: split off and read; a value that is not one number does not read
        # (the host's clock then), and an output without the line is left as it is
        self.assertEqual(boottest.uptime_after("a\npending: x\n\nTBUP 577.36"), ("a\npending: x", 577.36))
        self.assertEqual(boottest.uptime_after("pending: x\n\nTBUP "), ("pending: x", None), "cut did not read")
        self.assertEqual(boottest.uptime_after("pending: x\nTBUP 577.36 1100.22"), ("pending: x", None))
        self.assertEqual(boottest.uptime_after("pending: x"), ("pending: x", None))
        self.assertEqual(boottest.uptime_after("TBUP 1.00\npending: x"), ("TBUP 1.00\npending: x", None),
                         "the last line only")

    def test_the_uptime_is_read_by_the_commands_own_shell_and_its_rc_kept(self):
        # UPTIME_AFTER under a real shell, after a command that exits 3: its line, then that rc
        r = subprocess.run(["sh", "-c", f"echo 'pending: x'; (exit 3); {boottest.UPTIME_AFTER}"], capture_output=True,
                           text=True)
        self.assertEqual(r.returncode, 3, r.stderr)
        out, up = boottest.uptime_after(r.stdout.strip("\n"))
        self.assertEqual(out, "pending: x")
        self.assertIsNotNone(up, r.stdout)
        self.assertIn("2>/dev/null", boottest.UPTIME_AFTER, "a read that fails prints nothing into the output")
        self.assertNotIn("TBUP", boottest.UPTIME_AFTER, "printed through printf: the typed line never holds it")


class Cli(unittest.TestCase):
    """main(): refusals before anything is written, and the pass record (the boot itself stubbed)."""

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-boot.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.repo = self.tmp / "repo"
        env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "TB_", "XDG_"))}
        env.update(XDG_CACHE_HOME=str(self.tmp / "cache"), TMPDIR=str(self.tmp), GIT_CONFIG_GLOBAL=os.devnull,
                   GIT_CONFIG_NOSYSTEM="1", GIT_CEILING_DIRECTORIES=str(self.tmp))
        p = mock.patch.dict(os.environ, env, clear=True)
        p.start()
        self.addCleanup(p.stop)
        for args in (["init", "-q", "-b", "main", str(self.repo)], ["-C", str(self.repo), "-c", "user.name=t", "-c",
                     "user.email=t@example.org", "commit", "-q", "--allow-empty", "-m", "c"]):
            subprocess.run(["git", *args], check=True, capture_output=True)
        self.sha = subprocess.run(["git", "-C", str(self.repo), "rev-parse", "HEAD"], check=True, capture_output=True,
                                  text=True).stdout.strip()
        (self.tmp / "kvm").write_text("")
        docker = self.tmp / "docker"
        docker.write_text("#!/bin/sh\nexit 0\n")
        docker.chmod(0o755)
        os.environ.update(TB_KVM=str(self.tmp / "kvm"), TB_DOCKER=str(docker))
        self.record = self.tmp / "cache/toweros-boot" / f"{self.sha}.pass"

    def main(self, *argv: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = boottest.main(list(argv), root=self.repo)
        return rc, out.getvalue(), err.getvalue()

    def test_refuses_without_kvm(self):
        os.environ["TB_KVM"] = "/nonexistent"
        with mock.patch.object(boottest.BootTest, "run", side_effect=AssertionError("never booted")):
            rc, out, err = self.main()
        self.assertEqual(rc, 2, out + err)
        self.assertIn("/nonexistent", err)
        self.assertFalse((self.tmp / "cache").exists(), "nothing written")

    def test_refusals(self):
        with mock.patch.object(boottest.BootTest, "run", side_effect=AssertionError("never booted")):
            for argv in (("--bogus",), ("a", "b"), ("--keep", "--keep"), ("no-such-rev",)):
                rc, out, err = self.main(*argv)
                self.assertEqual(rc, 2, f"{argv}: {out}{err}")
            os.environ["TB_DOCKER"] = str(self.tmp / "no-docker")
            rc, out, err = self.main()
            self.assertEqual(rc, 2, "no Docker")
        self.assertFalse((self.tmp / "cache").exists(), "nothing written")
        self.assertEqual(self.main("--help")[0], 0)

    def test_pass_record_written_only_on_pass(self):
        with mock.patch.object(boottest.BootTest, "run",
                               side_effect=boottest.Fail("bless", "toweros-20990101.2 was not blessed")):
            rc, out, err = self.main()
        self.assertEqual(rc, 1, out + err)
        self.assertIn("boot-test: FAIL at bless: toweros-20990101.2 was not blessed", out + err)
        self.assertFalse(self.record.exists(), "a failure records nothing")
        with mock.patch.object(boottest.BootTest, "run", return_value=("toweros-20990101.1", "toweros-20990101.2")):
            rc, out, err = self.main("HEAD")
        self.assertEqual(rc, 0, out + err)
        self.assertIn("boot-test: PASS", out)
        self.assertTrue(self.record.is_file())
        self.assertEqual(self.record.read_text().split()[:2], ["PASS", self.sha])
        self.assertTrue(boottest.passed(self.sha))
        self.assertFalse(boottest.passed("0" * 40))
        words = self.record.read_text().split()
        self.assertEqual(len(words), 7, "PASS <sha> <utc> <id1> <id2> <s>s image=<key>")
        self.assertEqual(words[3:5], ["toweros-20990101.1", "toweros-20990101.2"])
        self.assertRegex(words[5], r"^\d+s$")
        self.assertRegex(words[6], r"^image=[0-9a-f]{64}$")
        self.assertEqual(boottest.recorded_key(self.sha), words[6][len("image="):])

    def commit(self, *paths: str) -> str:
        for p in paths:
            (self.repo / p).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / p).write_text(f"{p} {time.time_ns()}\n")
        for args in (["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "-m", "c"]):
            subprocess.run(["git", "-C", str(self.repo), *args], check=True, capture_output=True)
        return subprocess.run(["git", "-C", str(self.repo), "rev-parse", "HEAD"], check=True, capture_output=True,
                              text=True).stdout.strip()

    def pass_for(self, rev: str = "HEAD") -> None:
        with mock.patch.object(boottest.BootTest, "run", return_value=("toweros-20990101.1", "toweros-20990101.2")):
            self.assertEqual(self.main(rev)[0], 0)

    def test_check_finds_a_pass_by_sha_or_by_image_key(self):
        with mock.patch.object(boottest.BootTest, "run", side_effect=AssertionError("never booted")):
            self.assertEqual(self.main("--check")[0], 1, "no pass recorded")
        self.commit("build/x.sh")
        self.pass_for()
        passed_sha = self.sha_of("HEAD")
        docs = self.commit("docs/note.md")  # no image input moved
        image = self.commit("rootfs/etc/new.conf")  # an image input
        with mock.patch.object(boottest.BootTest, "run", side_effect=AssertionError("never booted")):
            for rev, want in ((passed_sha, 0), (docs, 0), (image, 1), ("HEAD", 1), (self.sha, 1)):
                rc, out, err = self.main("--check", rev)
                self.assertEqual(rc, want, f"{rev}: {out}{err}")
            self.assertEqual(self.main("--check", "no-such-rev")[0], 2)
            for argv in (("--check", "--keep"), ("--keep", "--check"), ("--check", "--check"), ("--check", "a", "b")):
                self.assertEqual(self.main(*argv)[0], 2, argv)
        self.assertEqual([p.name for p in (self.tmp / "cache/toweros-boot").iterdir()], [f"{passed_sha}.pass"],
                         "--check writes nothing")

    def test_check_works_without_kvm_or_docker_and_reads_an_old_record(self):
        os.environ.update(TB_KVM="/nonexistent", TB_DOCKER=str(self.tmp / "no-docker"))
        self.record.parent.mkdir(parents=True)
        self.record.write_text(f"PASS {self.sha} 2026-12-01T00:00:00Z toweros-1.1 toweros-1.2 900s\n")  # no image=
        self.assertEqual(self.main("--check")[0], 0, "by its own sha")
        later = self.commit("docs/n.md")
        self.assertEqual(self.main("--check", later)[0], 1, "an old record names no image key")

    def sha_of(self, rev: str) -> str:
        return subprocess.run(["git", "-C", str(self.repo), "rev-parse", rev], check=True, capture_output=True,
                              text=True).stdout.strip()


class ForkSite(unittest.TestCase):
    """The image key a pass records and --check compares is the template's, the site boot-test builds, whatever a
    fork's DEFAULT_SITE: in a fork whose local.py names its own site, a commit that changes sites/example/ alone needs
    a new run, and one that changes the fork's site alone does not. Each step runs as `python3 -m towerdev` from the
    fork's own copy of the package, so that its local.py is the one every import reads, as in a fork's checkout."""

    # main() with the boot stubbed, in the fork's package
    PASS = ("import sys\nfrom unittest import mock\nfrom towerdev import boottest\n"
            "with mock.patch.object(boottest.BootTest, 'run', return_value=('toweros-20990101.1', 'toweros-20990101.2')):\n"
            "    sys.exit(boottest.main(sys.argv[1:]))\n")

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-boot.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.repo = self.tmp / "fork"
        shutil.copytree(REPO / "tools/towerdev", self.repo / "tools/towerdev",
                        ignore=shutil.ignore_patterns("__pycache__", "local.py"))
        (self.repo / "tools/towerdev/local.py").write_text('DEFAULT_SITE = "lab"\n')
        for site in ("example", "lab"):
            (self.repo / "sites" / site).mkdir(parents=True)
            (self.repo / "sites" / site / "system.conf").write_text(f"[host]\nname = {site}\n")
        (self.tmp / "kvm").write_text("")
        docker = self.tmp / "docker"
        docker.write_text("#!/bin/sh\nexit 0\n")
        docker.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "TB_", "XDG_", "TOWEROS_", "SI_"))}
        self.env.update(XDG_CACHE_HOME=str(self.tmp / "cache"), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                        GIT_CEILING_DIRECTORIES=str(self.tmp), PYTHONPATH=str(self.repo / "tools"),
                        PYTHONSAFEPATH="1", PYTHONDONTWRITEBYTECODE="1", TB_KVM=str(self.tmp / "kvm"),
                        TB_DOCKER=str(docker))
        self.git("init", "-q", "-b", "main")
        self.a = self.commit()

    def git(self, *args: str) -> str:
        return subprocess.run(["git", "-C", str(self.repo), "-c", "user.name=t", "-c", "user.email=t@example.org",
                               *args], check=True, capture_output=True, text=True, env=self.env).stdout.strip()

    def commit(self, *sites: str) -> str:
        for site in sites:
            with open(self.repo / "sites" / site / "system.conf", "a") as f:
                f.write(f"# {time.time_ns()}\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "c")
        return self.git("rev-parse", "HEAD")

    def py(self, *args: str, **env: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, *args], env={**self.env, **env}, cwd=self.tmp, capture_output=True,
                              text=True, timeout=120)

    def key(self, rev: str, **env: str) -> str:
        p = self.py("-m", "towerdev", "stage-inputs", "hash", "image", rev, **env)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout.strip()

    def test_the_key_is_the_templates_whatever_the_forks_default_site(self):
        example, lab = self.key(self.a, TOWEROS_SITE="example"), self.key(self.a)
        self.assertNotEqual(example, lab, "fixture: the fork's local.py is read, and its site keys the image")
        p = self.py("-c", self.PASS, self.a)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        rec = (self.tmp / "cache/toweros-boot" / f"{self.a}.pass").read_text().split()
        self.assertEqual(rec[-1], f"image={example}", "the record holds the template's key")
        fork_site = self.commit("lab")
        template = self.commit("example")
        for rev, want in ((self.a, 0), (fork_site, 0), (template, 1)):
            p = self.py("-m", "towerdev", "boot-test", "--check", rev)
            self.assertEqual(p.returncode, want, f"--check {rev}: {p.stdout}{p.stderr}")
        p = self.py("-m", "towerdev", "boot-test", "--check", template, TOWEROS_SITE="lab")
        self.assertEqual(p.returncode, 1, "an exported TOWEROS_SITE keys no other site either")


class Cleanup(unittest.TestCase):
    """cleanup(): the builds' cache/inputs entries go whatever became of the builds, and nothing of the checkout's."""

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-boot.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "TB_", "XDG_"))}
        env.update(XDG_CACHE_HOME=str(self.tmp / "xdg"), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                   GIT_CEILING_DIRECTORIES=str(self.tmp))
        p = mock.patch.dict(os.environ, env, clear=True)
        p.start()
        self.addCleanup(p.stop)
        self.root, self.scratch = self.tmp / "checkout", self.tmp / "scratch"
        self.src = self.scratch / "src"
        self.scratch.mkdir()
        self.run_git("init", "-q", "-b", "main", str(self.root))
        self.run_git("-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q",
                     "--allow-empty", "-m", "c")
        self.run_git("-C", str(self.root), "tag", "toweros-20990101.1")  # the checkout's own build
        self.run_git("clone", "-q", "--shared", str(self.root), str(self.src))
        self.run_git("-C", str(self.src), "tag", "toweros-20990101.2")  # a build the run allocated, its log lost
        self.inputs = self.root / "cache/inputs"
        for n in (1, 2, 3, 4):
            (self.inputs / f"toweros-20990101.{n}/repo").mkdir(parents=True)
        # build1 fails after build.py named its id (at its image or check stage), the clone untagged for it here
        (self.src / "build.sh").write_text("echo 'build: date 2099-01-01T00:00:00Z'\n"
                                           "echo 'build: id toweros-20990101.3'\necho 'build: image failed'\nexit 1\n")

    @staticmethod
    def run_git(*args: str) -> None:
        subprocess.run(["git", *args], check=True, capture_output=True)

    def boot_test(self) -> boottest.BootTest:
        bt = boottest.BootTest(self.root, "0" * 40, False, "docker", "/dev/kvm")
        bt.scratch, bt.src = self.scratch, self.src
        return bt

    def left(self) -> list[str]:
        return sorted(p.name for p in self.inputs.iterdir())

    def test_failed_build_leaves_no_cache_entry(self):
        bt = self.boot_test()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(boottest.Fail) as cm:
            bt.build("build1")
        self.assertEqual(cm.exception.step, "build1")
        self.assertEqual(bt.ids, ["toweros-20990101.3"], "the id the failed build's log named")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            bt.cleanup(False)
        self.assertEqual(self.left(), ["toweros-20990101.1", "toweros-20990101.4"],
                         "the logged id's entry and the clone's own tag's go; the checkout's and nobody's stay")
        self.assertIn("scratch kept", out.getvalue())
        self.assertTrue(self.scratch.is_dir(), "a failure keeps the scratch")

    def test_a_build_gets_the_builder_drift_knob_and_no_other_toweros_variable(self):
        (self.src / "build.sh").write_text("env | grep '^TOWEROS_' | sort > seen\necho 'build: id toweros-20990101.3'\n")
        os.environ.update(TOWEROS_SITE="mine", TOWEROS_DRY_RUN="1", TOWEROS_ARCH="riscv64", TOWEROS_LOG="/x")
        for drift, want in ((None, []), ("warn", ["TOWEROS_BUILDER_DRIFT=warn"]), ("refuse", ["TOWEROS_BUILDER_DRIFT=refuse"])):
            os.environ.pop("TOWEROS_BUILDER_DRIFT", None)
            if drift:
                os.environ["TOWEROS_BUILDER_DRIFT"] = drift
            for args in ((), ("--inputs-from", "toweros-20990101.3")):
                with self.subTest(drift=drift, args=args), contextlib.redirect_stdout(io.StringIO()):
                    self.boot_test().build("build1", *args)
                    self.assertEqual((self.src / "seen").read_text().splitlines(), [*want, "TOWEROS_SITE=example"])

    def test_cleanup_takes_no_tag_when_the_lists_are_unreadable(self):
        shutil.rmtree(self.src / ".git")
        bt = self.boot_test()
        bt.ids = ["toweros-20990101.3"]
        with contextlib.redirect_stdout(io.StringIO()):
            bt.cleanup(True)
        self.assertEqual(self.left(), ["toweros-20990101.1", "toweros-20990101.2", "toweros-20990101.4"],
                         "the clone's tags unreadable: the logged ids alone")
        self.assertFalse(self.scratch.exists(), "a pass removes the scratch")


class Reproduce(unittest.TestCase):
    """reproduce(): id2, built from id1's inputs, has id1's modloop bytes, and compare-roots (Docker stubbed: it records
    its arguments, prints $TMP/cr.out and exits $TMP/cr.rc) finds nothing beyond tools/reproduce.allow."""

    def setUp(self):
        d = tempfile.TemporaryDirectory(prefix="tw-boot.")
        self.addCleanup(d.cleanup)
        self.tmp = Path(d.name)
        self.scratch = self.tmp / "scratch"
        self.src = self.scratch / "src"
        (self.src / "build").mkdir(parents=True)
        (self.src / "build/Dockerfile").write_text("FROM alpine\n")
        for i in (ID1, ID2):
            v = self.src / "out" / i / "toweros" / i
            v.mkdir(parents=True)
            (v / "modloop.squashfs").write_bytes(b"modloop")
            (v / "rootfs.cpio.zst").write_bytes(i.encode())
        self.docker = self.tmp / "docker"
        self.docker.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > {self.tmp}/argv\ncat {self.tmp}/cr.out 2> /dev/null\n'
                               f'exit "$(cat {self.tmp}/cr.rc 2> /dev/null || echo 0)"\n')
        self.docker.chmod(0o755)

    def reproduce(self) -> tuple[boottest.Fail | None, str]:
        bt = boottest.BootTest(self.tmp / "checkout", "0" * 40, False, str(self.docker), "/dev/kvm")
        bt.scratch, bt.src = self.scratch, self.src
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            try:
                bt.reproduce(ID1, ID2)
            except boottest.Fail as e:
                return e, out.getvalue()
        return None, out.getvalue()

    def argv(self) -> list[str]:
        return (self.tmp / "argv").read_text().splitlines()

    def test_the_same_modloop_and_root_pass(self):
        e, out = self.reproduce()
        self.assertIsNone(e, e and e.why)
        self.assertRegex(out, rf"^boot-test: reproduce: {ID2} is {ID1}'s base again: modloop [0-9a-f]{{12}}…, its cpio "
                              r"entry for entry \(order, headers, data\) but for tools/reproduce\.allow \([0-9]+ s\)$")
        v1, v2 = (self.src / "out" / i / "toweros" / i for i in (ID1, ID2))
        builder = "toweros-builder:" + hashlib.sha256(b"FROM alpine\n").hexdigest()[:12]
        self.assertEqual(self.argv(), ["run", "--rm", "--network", "none", "-v", f"{self.src}:/src:ro",
                                       "-v", f"{v1}:/a:ro", "-v", f"{v2}:/b:ro", builder, "sh",
                                       "/src/tools/compare-roots.sh", "--strict", "/a/rootfs.cpio.zst",
                                       "/b/rootfs.cpio.zst", "/src/tools/reproduce.allow"],
                         "compare-roots --strict of id1's and id2's cpio, as root in the build's builder, offline, "
                         "read-only")

    def test_another_modloop_fails_before_compare_roots(self):
        (self.src / "out" / ID2 / "toweros" / ID2 / "modloop.squashfs").write_bytes(b"other")
        e, _ = self.reproduce()
        self.assertIsNotNone(e)
        self.assertEqual(e.step, "reproduce")
        self.assertIn(f"{ID2}'s modloop.squashfs is not {ID1}'s", e.why)
        self.assertFalse((self.tmp / "argv").exists(), "compare-roots does not run")

    def test_a_difference_compare_roots_reports_fails_with_it(self):
        (self.tmp / "cr.out").write_text("changed etc/hostname (content a -> b;)\nadded usr/bin/new\n")
        (self.tmp / "cr.rc").write_text("1\n")
        e, _ = self.reproduce()
        self.assertIsNotNone(e)
        self.assertEqual(e.step, "reproduce")
        self.assertEqual(e.why, f"{ID2}'s root differs from {ID1}'s beyond tools/reproduce.allow: changed etc/hostname "
                                "(content a -> b;) | added usr/bin/new")
        self.assertEqual(e.log, self.scratch / "reproduce.log")

    def test_a_strict_difference_fails_with_it(self):
        (self.tmp / "cr.out").write_text("entry etc/hostname (mtime 1 -> 2;)\norder 7 (dev/zero -> etc)\n")
        (self.tmp / "cr.rc").write_text("1\n")
        e, _ = self.reproduce()
        self.assertIsNotNone(e)
        self.assertEqual(e.why, f"{ID2}'s root differs from {ID1}'s beyond tools/reproduce.allow: entry etc/hostname "
                                "(mtime 1 -> 2;) | order 7 (dev/zero -> etc)")

    def test_a_refused_comparison_fails(self):
        (self.tmp / "cr.out").write_text("compare-roots: run it as root (the owners are part of the comparison)\n")
        (self.tmp / "cr.rc").write_text("2\n")
        e, _ = self.reproduce()
        self.assertIsNotNone(e)
        self.assertEqual(e.why, f"compare-roots of {ID1} and {ID2} did not run through: compare-roots: run it as root "
                                "(the owners are part of the comparison)")

    def test_it_runs_after_the_second_build_and_before_the_seed(self):
        bt = boottest.BootTest(self.tmp / "checkout", "0" * 40, False, str(self.docker), "/dev/kvm")
        steps: list[str] = []
        with mock.patch.object(bt, "clone", lambda: None), \
                mock.patch.object(bt, "build", lambda step, *a: steps.append(step) or {"build1": ID1}.get(step, ID2)), \
                mock.patch.object(bt, "reproduce", lambda a, b: steps.append(f"reproduce {a} {b}")), \
                mock.patch.object(bt, "sh", lambda step, *a, **k: steps.append(step)), \
                mock.patch.object(bt, "image", lambda: "tag"), mock.patch.object(bt, "fat", lambda *a: None), \
                mock.patch.object(tempfile, "mkdtemp", lambda prefix: str(self.scratch)), \
                contextlib.redirect_stdout(io.StringIO()):
            self.scratch.mkdir(exist_ok=True)
            shutil.rmtree(self.scratch / "w", ignore_errors=True)
            bt.host_steps()
        self.assertEqual(steps[:4], ["build1", "build2", f"reproduce {ID1} {ID2}", "seed"])

    def test_the_allow_file_names_the_manifest_and_apks_log_alone_each_with_its_why(self):
        from towerdev import compare_roots
        allow = REPO / boottest.REPRODUCE_ALLOW
        rules = compare_roots.parse_allow(str(allow))
        self.assertEqual([(kw, rest.split()[0]) for kw, rest in rules],
                         [("except", "etc/toweros-manifest"), ("except", "var/log/apk.log")])
        lines = allow.read_text().splitlines()
        for n, line in enumerate(lines):
            if line and not line.startswith("#"):
                self.assertTrue(lines[n - 1].startswith("# ----"), f"{line}: its why on the lines above it")
        ere = rules[0][1].split(None, 1)[1]
        for header in ("TOWEROS_ID=toweros-20990101.2", "TOWEROS_BUILD_DATE=2099-01-01T00:00:00Z",
                       "TOWEROS_EPOCH=4070908800", f"# inputs-from {ID1}"):
            self.assertRegex(header, ere)
        for header in ("TOWEROS_GIT_REV=" + "0" * 40, "TOWEROS_INPUTS_DATE=2099-01-01T00:00:00Z",
                       "TOWEROS_MODLOOP_SHA256=" + "0" * 64, "# builder toweros-builder:x image=y tools=z",
                       "# pkg busybox-1.37.0-r31 x86_64 {busybox} (GPL-2.0-only) [installed]", "TOWEROS_KVER=6.18"):
            self.assertNotRegex(header, ere, "the same in both builds: compared")


class Image(unittest.TestCase):
    def test_boot_image_is_the_builders_alpine(self):
        def first_from(p: Path) -> str:
            return next(line for line in p.read_text().splitlines() if line.startswith("FROM "))

        self.assertEqual(first_from(REPO / "tools/boot.Dockerfile"), first_from(REPO / "build/Dockerfile"),
                         "the pinned Alpine of build/Dockerfile")
        self.assertRegex(boottest.image_tag(REPO), r"^toweros-boot:[0-9a-f]{12}$")


if __name__ == "__main__":
    unittest.main()


ID1, ID2 = "toweros-20990101.1", "toweros-20990101.2"
GENR, GEN = "toweros-20990101.3", "toweros-20990101.4"  # the switch left unconfirmed, and the one kept
# the base's state datasets, and with the samba module's the generation's (the second edit enables it)
SM_BASE = "nvme/sys/qemu /etc/libvirt/qemu\nnvme/sys/libvirt /var/lib/libvirt\nnvme/sys/log /var/log\n"
SM_GEN = SM_BASE + "nvme/sys/samba /var/lib/samba\n"
# what the console hands on before a boot's Linux version line (CRs dropped): lines of a real run's timer reboot
# (switch-revert's, the pass at 34c58c0; some elided, the firmware's cut short), its graceful shutdown; and a kernel
# panic's (made up), which has none
GRACEFUL = (" * Stopping zfs-zed ... [ ok ]\n * Stopping sshd ... [ ok ]\n"
            " * Stopping udev ... [ ok ]\n"
            " * nowayout: stopping the daemon schedules a softdog panic and board reset in ~6 min\n"
            " * Stopping busybox watchdog (softdog, nowayout) ... * start-stop-daemon: no matching processes found\n"
            " [ ok ]\n * Terminating remaining processes ... [ ok ]\n * Killing remaining processes ... [ ok ]\n"
            " * Remounting remaining filesystems read-only ... *   Remounting /.modloop read only ... [ ok ]\n"
            " *   Remounting /media/stick read only ... [ ok ]\n [ ok ]\n"
            "The system is going down NOW!\nSent SIGTERM to all processes\nSent SIGKILL to all processes\n"
            "Requesting system reboot\n[  635.145040] reboot: Restarting system\n"
            "BdsDxe: starting Boot0002\n[    0.000000] Linux version")
PANIC = ("[  412.104512] Kernel panic - not syncing: softdog: Initiating panic\n"
         "[  412.104599] Rebooting in 10 seconds..\nBdsDxe: starting Boot0002\n[    0.000000] Linux version")
# a reset (sysrq b, a softdog's) prints nothing of a shutdown: the firmware's lines, then the next boot's
RESET = "BdsDxe: starting Boot0002\n[    0.000000] Linux version"
# busybox init went down, then its final kill or sync hung before reboot(2): softdog's panic reset the host (made up)
HUNG = (GRACEFUL[:GRACEFUL.index("Sent SIGKILL")] + "[  998.104512] Kernel panic - not syncing: softdog: Initiating "
        "panic\n[  998.104599] Rebooting in 10 seconds..\n" + RESET)
# the switch timer's line (switch.sh's, KERN_CRIT: the console prints it at `dmesg -n 3`) as the console shows it,
# before the shutdown's output; FakeCon stamps it with the guest's uptime when it prints it
TIMER_LINE = f"[  600.104512] toweros-config: switch {GENR} not confirmed by 12:01:00: rebooting into {ID2}\n"
# the timer's reboot in a good run: its line comes this long after the switch returned (the real runs: 61-63 s)
TIMER_S = boottest.SWITCH_WINDOW_S + 1.5
STOP_S = 10  # from the timer's line to the first shutdown sign: the services' stops (made up)
SHUT_S = 25  # from the first shutdown sign to the next boot's Linux version line (kept-boot's real run: 27 s in all)
UPTIME0 = 500.0  # the guest's uptime when FakeCon's clock reads 0
# the unconfirmed switch as checks() types it: the guest's uptime read by the same shell once it returned
SWITCH1 = f"tower-config switch --confirm-within {boottest.SWITCH_WINDOW} < /dev/tty; {boottest.UPTIME_AFTER}"


# the wait for a boot's default runlevel, then for the import of hdd that its last services leave in the background
RC_WAIT, HDD_WAIT = (f"while pgrep -f {what} > /dev/null; do sleep 1; done" for what in ("'openrc default'", "import-hdd"))


# toweros-early's line about efi_pstore as a boot's console shows it: enabled; and what a kernel that refused it left
PSTORE_LINE = "[    2.720647] toweros-early: efi_pstore enabled (pstore_disable=N)"
PSTORE_OFF = "[    2.720647] toweros-early: efi_pstore: no backend registered: panics leave no record"


def zfs_mounts(state: str) -> str:
    return "".join(f"{ds} {mp} zfs rw 0 0\n" for ds, mp in (ln.split() for ln in state.splitlines()))


def switch_out(gen: str, window: str, summary: str) -> str:
    """tower-config switch's lines with its stdin at an end: the effects', the summary, the prompt, then pending."""
    return (f"building\nswitch: reload sshd: ok\n{ID2} → {gen}: {summary}\n"
            f"press Enter within {window} to keep it; otherwise the host reboots into {ID2}\n"
            f"pending: tower-config confirm keeps it until 12:01:00; otherwise the host reboots into {ID2}")


class FakeCon:
    """A console that records what checks() sends and answers from canned outputs: `tower-health once` from the
    queue HEALTH, `cat` of state-mounts from the queue STATE (its last one again once it is the only one left), and
    /proc/mounts as every one of its datasets mounted; everything else with rc 0 and nothing, but for the switch.
    A `tower-config switch` lays TEST_KEY into the live root and leaves its generation pending, exit 3 (GENR with
    --confirm-within, GEN without), `tower-config confirm` keeps it, `tower-config status` says which, and a grep of
    root's authorized_keys finds the key while it is live. A boot (a wait for Linux version, its timeout recorded:
    `boot <s>`) ends a pending switch: the key goes with it (REVERTS false: it stays), a kept one's stays. RC: exact
    commands' answers; LIKE: the answers of the commands that hold a key of it; ABSENT: the answer of `test -e
    authorized_keys && grep` once the key is gone (rc 1: no file, as the template has none).
    Its clock (monotonic(), checks()'s time while run_checks patches it in) moves 1 s a command, SWITCH_S more for a
    switch; a pending switch's boot (the timer's reboot) prints SHUTDOWN (by default the timer's line, then a
    graceful shutdown) up to its Linux version line, each wait_for reading it on to its regex's first match: the
    timer's line (the text's start when it has none) TIMER_S after the switch returned, the first shutdown sign
    STOP_S on, the Linux version line SHUT_S after that; another boot prints GRACEFUL, 30 s on. A wait_for whose regex
    does not match, or whose match comes later than its timeout, raises TimeoutError as Console's does. The guest's
    uptime is the clock plus UPTIME0: a command line that reads /proc/uptime (UPTIME_AFTER) ends its output with
    `TBUP <it, as the command ended>` (UPTIME: `TBUP <UPTIME>` instead, as when it does not read), and the timer's
    reboot stamps each switch line of SHUTDOWN with it as the line is printed (GUEST_S: GUEST_S after the uptime read
    instead, the guest's clock apart from the host's). STALL_S: the host's turnaround after a switch's end marker, the
    time before its next command starts.
    LOGIN_HANGS: login() times out, as it does when the shell did not exit; LOGIN_FAILS: it raises LoginFailed with
    that text (a login that did not complete); either once `exit` was sent. The timeouts login() was given are kept.
    TYPED: what run() was given as typed_ahead, per command. The module's edit script carrying an `account =` makes
    its switch write the account's line into the live /etc/shadow (WRITES_SHADOW false: it does not) and keep root's
    hash (LOCKS_ROOT: it locks root, as a write of the layer's own root fields would); login() is refused while root's
    hash is lost, and each boot sets it again (toweros-early's chpasswd -e). `login` is an event. PSTORE: early's line
    about efi_pstore, which a boot's login() returns among what the console printed before getty's prompt; a list, one a
    boot (its last one again), None for a boot that printed none.
    Each boot imports hdd in the background (import-hdd), past its default runlevel's end: until a wait for it to end,
    zpool lists nvme alone, /mnt/hdd takes no copy and samba, an hdd service, does not run. HDD_IMPORTS false: it ends
    with no hdd. The timeouts run() was given are kept, per command."""

    def __init__(self, health: list[str], rc: dict | None = None, state: list[str] | None = None,
                 like: dict | None = None, reverts: bool = True, absent: tuple = (1, ""), timer_s: float = TIMER_S,
                 switch_s: float = 0, shutdown: str = TIMER_LINE + GRACEFUL, writes_shadow: bool = True,
                 locks_root: bool = False, login_hangs: bool = False, login_fails: str | None = None,
                 uptime: str | None = None, guest_s: float | None = None, stall_s: float = 0,
                 pstore: tuple = (PSTORE_LINE,), hdd_imports: bool = True):
        self.pstore = list(pstore)
        self.hdd_imports, self.hdd = hdd_imports, False  # hdd: imported and mounted, samba started
        self.timeouts: dict[str, float] = {}
        self.cmds: list[str] = []
        self.typed: dict[str, str | None] = {}
        self.events: list[str] = []
        self.health = list(health)
        self.rc = rc or {}
        self.like = like or {}
        self.state = list(state or [SM_BASE, SM_GEN])
        self.last_state = self.state[0]
        self.reverts, self.absent = reverts, absent
        self.key = False  # TEST_KEY in the live authorized_keys
        self.switch = self.gen = None  # the switch: None, "pending" or "kept"; its generation
        self.clock, self.t_switch = 0.0, None  # the time; when the last switch returned
        self.timer_s, self.switch_s, self.shutdown = timer_s, switch_s, shutdown
        self.uptime, self.guest_s, self.up_read = uptime, guest_s, None  # UPTIME, GUEST_S; the uptime last read
        self.stall_s, self.after_switch = stall_s, False
        self.writes_shadow, self.locks_root = writes_shadow, locks_root
        self.login_hangs, self.login_fails, self.login_timeouts = login_hangs, login_fails, []
        self.text = None  # a pending switch's boot's console text, while it is read (to self.pos), from self.t_fire
        self.account_edit = False  # the module's edit script carries an account
        self.account = False  # the account's line in the live /etc/shadow
        self.hash = True  # root's hash in the live /etc/shadow

    def monotonic(self) -> float:
        return self.clock

    def wait_for(self, regex, timeout):
        timed_out = TimeoutError(f"no /{regex}/ on the serial line within {timeout:g} s")
        if self.text is None:
            self.events.append(f"boot {timeout:g}")
            pending = self.switch == "pending"
            self.switch = None
            self.hash = True
            if not pending:  # an operator's `reboot` (or the first boot): what it printed is not read
                m = re.compile(regex, re.M).search(GRACEFUL)
                if m is None:
                    raise timed_out
                self.clock += 30
                return GRACEFUL[:m.end()]
            if self.reverts:
                self.key = False
            self.t_fire = max(self.clock, self.t_switch + self.timer_s)
            stamp = self.t_fire + UPTIME0
            if self.guest_s is not None and self.up_read is not None:
                stamp = self.up_read + self.guest_s
            self.text = re.sub(r"\[\s*[0-9]+\.[0-9]+\](?= toweros-config: switch )", f"[{stamp:12.6f}]",
                               self.shutdown)
            self.pos = 0
        else:  # the rest of the timer's reboot, after the mark
            self.events.append(f"linux {timeout:g}")
        m = re.compile(regex, re.M).search(self.text, self.pos)
        if m is None or self.printed_at(m.start()) > self.clock + timeout:
            self.text = None
            raise timed_out
        self.clock = max(self.clock, self.printed_at(m.start()))
        out, self.pos = self.text[self.pos:m.end()], m.end()
        if out.endswith("Linux version"):
            self.text = None
        return out

    def printed_at(self, at: int) -> float:
        """When the timer's reboot printed its text's offset AT (the class docstring's timeline)."""
        sign, linux = self.text.find(boottest.SHUTDOWN_SIGNS[0]), self.text.find("Linux version")
        if 0 <= linux <= at:
            return self.t_fire + STOP_S + SHUT_S
        if 0 <= sign <= at:
            return self.t_fire + STOP_S
        return self.t_fire

    def login(self, user, password, timeout=0):
        self.events.append("login")
        self.login_timeouts.append(timeout)
        if self.login_hangs and "exit" in self.events:
            raise TimeoutError(f"no /login:/ on the serial line within {timeout:g} s")
        if self.login_fails and "exit" in self.events:
            raise boottest.LoginFailed(self.login_fails)
        if not self.hash:
            raise boottest.LoginRefused(f"{user}'s login was refused: Login incorrect")
        if "exit" in self.events and self.events[-2] == "exit":
            return "localhost login:"  # no boot: a shell that ended
        self.hdd = False
        said = self.pstore.pop(0) if len(self.pstore) > 1 else self.pstore[0]
        return " * Starting toweros-early ...\n" + (f"{said}\n" if said else "") + " [ ok ]\nlocalhost login:"

    def send(self, text, secret=False):
        self.events.append(text)

    def run(self, cmd, timeout, typed_ahead=None):
        self.cmds.append(cmd)
        self.events.append(cmd)
        self.typed[cmd] = typed_ahead
        self.timeouts[cmd] = timeout
        if self.after_switch:
            self.clock += self.stall_s
        self.after_switch = cmd.startswith("tower-config switch")
        rc, out = self.answer(cmd)
        if "/proc/uptime" in cmd:  # read by the command line's own shell as the command ends (UPTIME_AFTER)
            self.up_read = self.clock + UPTIME0
            out += f"\n\nTBUP {self.up_read:.2f}" if self.uptime is None else f"\n\nTBUP {self.uptime}"
        return rc, out

    def answer(self, cmd):
        """run()'s (rc, output) for CMD, the clock moved on."""
        self.clock += 1
        if f"> {boottest.EDIT_MODULE} " in cmd:
            self.account_edit = "account = " in cmd
        if cmd.startswith("tower-config switch"):
            self.clock += self.switch_s
            self.t_switch = self.clock
            if "--confirm-within" not in cmd and self.account_edit:
                self.account = self.writes_shadow
                self.hash = not self.locks_root
        if cmd in self.rc:
            return self.rc[cmd]
        for k, v in self.like.items():
            if k in cmd:
                return v
        if cmd.startswith("grep ") and cmd.endswith(" /etc/shadow"):
            return (0, "") if self.account else (1, "")
        if cmd == HDD_WAIT:
            self.hdd = self.hdd_imports
            return 0, ""
        if not self.hdd and ("/mnt/hdd/" in cmd or cmd == f"rc-service {boottest.MODULE} status"):
            return 1, "hdd is not imported"
        if cmd == "netstat -ltn":
            return 0, "tcp 0 0 0.0.0.0:22 0.0.0.0:* LISTEN"
        if cmd == "ls /dev/disk/by-id/":
            return 0, "ata-QEMU_HARDDISK_BOOTHDD0\nnvme-QEMU_NVMe_Ctrl_BOOTNVME0\nata-QEMU_HARDDISK_BOOTUPD0"
        if cmd == "zpool list -H -o name":
            return 0, "nvme\nhdd" if self.hdd else "nvme"
        if cmd == "tower-health once":
            return 0, self.health.pop(0)
        if cmd == "cat /usr/share/toweros/state-mounts":
            self.last_state = self.state.pop(0) if len(self.state) > 1 else self.state[0]
            return 0, self.last_state
        if cmd == "cat /proc/mounts":
            return 0, zfs_mounts(self.last_state)
        if cmd.startswith("tower-config switch"):
            self.key, self.switch = True, "pending"
            if "--confirm-within" in cmd:
                self.gen = GENR
                out = switch_out(GENR, "1 min", "1 path, sshd reload")
            else:
                self.gen = GEN
                out = switch_out(GEN, "2 min", "module samba, 4 paths, dataset nvme/sys/samba, samba start")
            return 3, out
        if cmd == "tower-config confirm":
            self.switch = "kept"
            return 0, f"gen: wrote gen/{self.gen}/\nkept: next boot: {self.gen} (trial)"
        if cmd == "tower-config status":
            first = {"pending": [f"{self.gen} base {ID2} pending switch, live: confirm by 12:01:00, or the host "
                                 f"reboots into {ID2}"], "kept": []}.get(self.switch, [])
            gen = [f"{self.gen} base {ID2} trial live"] if self.switch == "kept" else []
            return 0, "\n".join(first + gen + [f"{ID2} base {ID2} blessed running", f"{ID1} base {ID1} blessed",
                                               "site: as live"])
        if "grep -F" in cmd and boottest.TEST_KEY in cmd and "/root/.ssh/authorized_keys" in cmd:
            # the template gives root no key: without the switch's there is no authorized_keys at all
            if self.key:
                return 0, boottest.TEST_KEY
            if cmd.startswith("test -e /root/.ssh/authorized_keys && "):
                return self.absent
            return 2, "grep: /root/.ssh/authorized_keys: No such file or directory"
        return 0, ""


def report(running: str, trial: str, state: str = "") -> str:
    return f"tower-health 1\nos toweros {running}\nboot_trial {trial} {state}\nend\n"


# bless keeps id2; the switch's timer reboots into it, blessed (sd-boot sets no LoaderBootCountPath for an entry
# with no counter: boot_trial none); then the kept generation boots as a pending trial
GOOD_HEALTH = [report(ID2, ID2 + "+2-1.conf", "done"), report(ID2, "none"), report(GEN, GEN + "+2-1.conf", "pending")]


class GuestChecks(unittest.TestCase):
    """checks(): the host builds the layer the build box made; a switch left unconfirmed reverts at its timer's
    reboot, and a confirmed one runs live, then boots as a generation."""

    def run_checks(self, con: FakeCon) -> None:
        """checks() against CON; self.said: the lines it printed (say())."""
        bt = object.__new__(boottest.BootTest)
        bt.serial, bt.scratch = Path("/nonexistent/serial.log"), None
        self.said = []
        with mock.patch.object(boottest, "BLESS_S", 1000), mock.patch.object(boottest, "say", self.said.append), \
                mock.patch.object(boottest, "time", types.SimpleNamespace(monotonic=con.monotonic)):
            bt.checks(con, ID1, ID2)

    def good(self, **kw) -> FakeCon:
        return FakeCon(list(GOOD_HEALTH), **kw)

    def fails_at(self, con: FakeCon, step: str) -> boottest.Fail:
        with self.assertRaises(boottest.Fail) as cm:
            self.run_checks(con)
        self.assertEqual(cm.exception.step, step, cm.exception.why)
        return cm.exception

    def at(self, con: FakeCon, needle: str) -> int:
        hits = self.hits(con, needle)
        self.assertEqual(len(hits), 1, f"{needle!r} in {hits} of {con.events}")
        return hits[0]

    def hits(self, con: FakeCon, needle: str) -> list[int]:
        return [i for i, c in enumerate(con.events) if needle in c]

    def test_every_boot_must_show_that_efi_pstore_is_enabled(self):
        # five boots: the first, onto the pools, id2's trial, the switch timer's, the kept generation's
        steps = ["boot1", "boot2", "bless", "switch-revert", "kept-boot"]
        self.assertEqual(boottest.PSTORE_ON, "toweros-early: efi_pstore enabled", "as the early suite holds it")
        con = self.good()
        self.run_checks(con)
        self.assertEqual(con.events.count("login"), len(steps) + 1, "a login a boot, and one after `exit`")
        for n, step in enumerate(steps):
            for line, said in ((PSTORE_OFF, "toweros-early: efi_pstore: no backend registered: panics leave no record"),
                               (None, "no line of efi_pstore")):
                with self.subTest(step=step, line=line):
                    e = self.fails_at(self.good(pstore=(*[PSTORE_LINE] * n, line, PSTORE_LINE)), step)
                    self.assertIn("`toweros-early: efi_pstore enabled`", e.why)
                    self.assertIn(said, e.why)
                    self.assertEqual(e.log, Path("/nonexistent/serial.log"))

    def test_every_boot_waits_until_import_hdd_has_ended(self):
        # after `openrc default`, whose zfs-import-hdd starts it: before that one's end it may not run yet
        con = self.good()
        self.run_checks(con)
        self.assertEqual(self.hits(con, "import-hdd"), [i + 1 for i in self.hits(con, "openrc default")])
        self.assertEqual(con.cmds.count(HDD_WAIT), 5, "the five boots")
        for i in self.hits(con, HDD_WAIT):
            self.assertEqual(con.events[i - 2:i], ["login", RC_WAIT], "nothing before them")
        self.assertTrue(60 <= con.timeouts[HDD_WAIT] <= 600, con.timeouts[HDD_WAIT])

    def test_an_hdd_that_does_not_import_fails_the_boot_onto_the_pools(self):
        e = self.fails_at(self.good(hdd_imports=False), "boot2")
        self.assertEqual(e.why, "zpool list shows ['nvme'], not nvme and hdd")

    def test_the_hosts_layer_is_compared_with_the_build_boxs_after_the_first_reboot(self):
        con = self.good()
        self.run_checks(con)
        build = self.at(con, "gen_build")
        self.assertIn(f"gen_build /media/stick/toweros/{ID1} /media/stick/site {ID1} ", con.events[build])
        self.assertIn(". /usr/lib/toweros/lib.sh", con.events[build])
        self.assertLess(con.events[build].index("lib.sh"), con.events[build].index("gen.sh"))
        scratch = re.search(rf"{ID1} (/\S+?)\s*\)?$", con.events[build])
        self.assertTrue(scratch, con.events[build])
        cmp_ = self.at(con, "cmp ")
        self.assertEqual(con.events[cmp_], f"cmp {scratch[1]}/layer.cpio.zst /media/stick/gen/{ID1}/layer.cpio.zst")
        self.assertGreater(build, self.at(con, "zpool list"))
        self.assertLess(cmp_, self.at(con, f"tower-update {ID2}"))

    def test_a_switch_reverts_unconfirmed_then_one_confirmed_boots(self):
        con = self.good()
        self.run_checks(con)
        update = self.at(con, f"tower-update {ID2}")
        edit1 = self.at(con, f"EDITOR={boottest.EDIT_KEY} tower-config edit")
        switch1 = self.at(con, "tower-config switch --confirm-within 1m < /dev/tty")
        wait = self.at(con, f"boot {boottest.BOOT_S + 120:g}")
        edit2 = self.at(con, f"EDITOR={boottest.EDIT_MODULE} tower-config edit")
        switch2 = self.at(con, "tower-config switch < /dev/null")
        confirm = self.at(con, "tower-config confirm")
        reboot = con.events.index("reboot", confirm)
        self.assertTrue(update < edit1 < switch1 < wait < edit2 < switch2 < confirm < reboot,
                        [update, edit1, switch1, wait, edit2, switch2, confirm, reboot])
        self.assertEqual(con.events[reboot + 1], f"boot {boottest.BOOT_S:g}")
        self.assertEqual(boottest.SWITCH_WINDOW, "1m")
        self.assertNotIn("reboot", con.events[switch1:wait], "no input: the switch's timer reboots the host")
        self.assertEqual([c for c in con.events[update:] if c == "reboot"], ["reboot", "reboot"],
                         "after tower-update, the bless boot's and the kept generation's")
        # one bless wait, then a check of the timer's reboot into id2 and one of the kept generation's boot
        health = [i for i, c in enumerate(con.events) if c == "tower-health once"]
        self.assertEqual(len(health), 3)
        self.assertTrue(health[0] < edit1 < wait < health[1] < edit2 < reboot < health[2])
        self.assertNotIn("sleep 30", con.cmds, "the bless wait ended at once: no other wait")
        self.assertIn("grep -F", con.cmds[-1])
        self.assertIn("/root/.ssh/authorized_keys", con.cmds[-1])

    def test_the_unconfirmed_switch_runs_live_then_its_files_equal_id2s_manifest(self):
        con = self.good()
        self.run_checks(con)
        switch1, wait = self.at(con, "--confirm-within"), self.at(con, f"boot {boottest.BOOT_S + 120:g}")
        live = con.events[switch1 + 1:wait]
        self.assertTrue(any("grep -F" in c and boottest.TEST_KEY in c for c in live), live)
        self.assertIn("grep -qx 'PermitRootLogin prohibit-password' /etc/ssh/sshd_config", live)
        self.assertIn("tower-config status", live)
        verify = self.hits(con, "sw_verify /etc/toweros/layer.manifest")[0]
        self.assertTrue(wait < verify < self.at(con, f"EDITOR={boottest.EDIT_MODULE} tower-config edit"))
        libs = [f". /usr/lib/toweros/{f}" for f in ("lib.sh", "gen.sh", "site.sh", "switch.sh")]
        self.assertEqual([con.events[verify].index(x) for x in libs], sorted(con.events[verify].index(x) for x in libs))

    def test_the_kept_switch_holds_the_live_root_to_its_layer_manifest(self):
        con = self.good()
        self.run_checks(con)
        confirm = self.at(con, "tower-config confirm")
        reboot = con.events.index("reboot", confirm)
        verify = self.hits(con, "sw_verify /etc/toweros/layer.manifest")
        self.assertEqual(len(verify), 2, "after the timer's reboot, and on the root the kept switch laid")
        self.assertTrue(confirm < verify[1] < reboot, (confirm, verify, reboot))
        self.assertEqual(con.events[verify[1]], con.events[verify[0]], "the same: the libraries, the live manifest")

    def test_a_kept_switch_whose_root_differs_from_its_manifest_fails(self):
        con = self.good()
        real = con.run

        def run(cmd, timeout, **kw):
            if "sw_verify" in cmd and con.switch == "kept":
                return 1, "switch: /etc/samba/smb.conf differs from the layer manifest"
            return real(cmd, timeout, **kw)

        con.run = run
        e = self.fails_at(con, "switch-keep")
        self.assertIn("/etc/samba/smb.conf", e.why)

    def test_the_editor_script_inserts_the_key_right_after_the_user_root_header(self):
        con = self.good()
        self.run_checks(con)
        script = next(c for c in con.cmds if "sed" in c and "user root" in c)
        self.assertIn(boottest.TEST_KEY, script)
        self.assertIn(f"> {boottest.EDIT_KEY} ", script)
        self.assertNotIn("[module", script, "the first edit adds the key alone")
        self.assertRegex(script, r"/\^\\\[user root\\\]/a ")
        # a made-up key the schema's authkey type accepts: a whole ed25519 one, 51 bytes
        self.assertRegex(boottest.TEST_KEY, r"^ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-P][A-Za-z0-9+/]{42} [^ ]+$")

    def test_the_editor_script_enables_a_module_whose_state_is_a_dataset(self):
        con = self.good()
        self.run_checks(con)
        script = next(c for c in con.cmds if f"[module {boottest.MODULE}]" in c)
        self.assertIn(">> \"$1\"", script)
        self.assertIn(f"> {boottest.EDIT_MODULE} ", script)
        self.assertNotIn("sed", script, "the second edit appends the module alone: the key is in site/ already")
        # samba: a [dataset] in its module.conf, and no option it requires
        self.assertEqual(boottest.MODULE, "samba")
        conf = (REPO / "modules/samba/module.conf").read_text()
        self.assertIn(f"[dataset {boottest.MODULE_DS}]", conf)
        self.assertNotIn("required = yes", conf)

    def test_the_kept_switch_made_the_dataset_live_and_the_generation_mounts_it(self):
        con = self.good()
        self.run_checks(con)
        confirm = self.at(con, "tower-config confirm")
        reboot = con.events.index("reboot", confirm)
        made = [i for i, c in enumerate(con.events) if c == f"zfs list -H -o name {boottest.MODULE_DS}"]
        self.assertEqual(len(made), 2)
        self.assertTrue(confirm < made[0] < reboot < made[1], (confirm, made, reboot))
        self.assertTrue(confirm < self.at(con, f"rc-service {boottest.MODULE} status") < reboot)
        reads = [i for i, c in enumerate(con.events) if c == "cat /usr/share/toweros/state-mounts"]
        self.assertEqual(len(reads), 3)  # boot2's, the switch's live root's, and the generation's after its reboot
        self.assertTrue(confirm < reads[1] < reboot < reads[2])
        for r in reads[1:]:
            self.assertGreater(con.events.index("cat /proc/mounts", r), r)

    def test_a_key_left_after_the_timers_reboot_fails(self):
        e = self.fails_at(self.good(reverts=False), "switch-revert")
        self.assertIn("authorized_keys", e.why)

    def test_the_key_is_gone_with_no_authorized_keys_or_no_line_of_it(self):
        con = self.good()
        self.run_checks(con)
        gone = self.at(con, "test -e /root/.ssh/authorized_keys && grep -F")
        self.assertTrue(self.at(con, f"boot {boottest.BOOT_S + 120:g}") < gone < self.hits(con, "sw_verify")[0])
        e = self.fails_at(self.good(absent=(2, "grep: /root/.ssh/authorized_keys: Permission denied")),
                          "switch-revert")
        self.assertIn("Permission denied", e.why)

    def test_a_switch_that_is_not_left_pending_fails(self):
        out = f"{ID2} → {GENR}: 1 path, sshd reload\nkept: next boot: {GENR} (trial)"
        self.fails_at(self.good(rc={SWITCH1: (0, out)}),
                      "switch-revert")
        # ...its exit code a pending one's, its last line not
        e = self.fails_at(self.good(rc={SWITCH1: (3, out)}), "switch-revert")
        self.assertIn(f"did not leave {GENR} pending", e.why)

    def test_a_pending_switch_must_exit_3(self):
        # tower-config switch exits 3 when it leaves its switch pending (0 is a kept one): each step holds it to that
        out = switch_out(GENR, "1 min", "1 path, sshd reload")
        e = self.fails_at(self.good(rc={SWITCH1: (0, out)}), "switch-revert")
        self.assertIn("exited 0, not 3", e.why)
        out = switch_out(GEN, "2 min", "module samba, 4 paths, dataset nvme/sys/samba, samba start")
        e = self.fails_at(self.good(rc={"tower-config switch < /dev/null": (0, out)}), "switch-keep")
        self.assertIn("exited 0, not 3", e.why)

    def test_a_switch_that_refuses_fails_with_its_rc_and_its_own_output(self):
        # UPTIME_AFTER keeps the switch's rc (its line still printed): the step fails on it, the uptime's line not shown
        e = self.fails_at(self.good(rc={SWITCH1: (2, "tower-config: switch: refused: no change")}), "switch-revert")
        self.assertIn("exited 2", e.why)
        self.assertIn("tower-config: switch: refused: no change", e.why)
        self.assertNotIn("TBUP", e.why)

    def test_the_timers_reboot_must_boot_id2_unconfirmed(self):
        for rep in (report(GENR, GENR + "+3.conf", "pending"), report(ID2, ID2 + "+2-1.conf", "pending")):
            health = [GOOD_HEALTH[0], rep, GOOD_HEALTH[2]]
            self.fails_at(FakeCon(health), "switch-revert")

    def test_a_reboot_before_the_window_is_out_fails(self):
        bound = boottest.SWITCH_WINDOW_S - boottest.SWITCH_SLACK_S
        self.assertEqual((boottest.SWITCH_WINDOW, boottest.SWITCH_WINDOW_S), ("1m", 60))
        self.assertTrue(0 < boottest.SWITCH_SLACK_S <= 2, "the slack covers the console's timing, nothing more")
        for early in (5, bound - 0.5):  # a timer that reboots at once; one a moment short of the window
            e = self.fails_at(self.good(timer_s=early), "switch-revert")
            self.assertIn(f"the timer's line came {early:.1f} s after the switch returned", e.why)
            self.assertIn(boottest.SWITCH_WINDOW, e.why)
            self.assertIn(f"not sooner than {bound} s after it", e.why)
        self.run_checks(self.good(timer_s=bound))

    def test_a_reboot_late_past_the_window_fails(self):
        # the timer's line must also come within SWITCH_LATE_S of the window: a final re-arm lost (the deadline the
        # window + 300 s, armed before the effects) or a timer that sleeps past a deadline moved earlier is minutes late
        late = boottest.SWITCH_WINDOW_S + boottest.SWITCH_LATE_S
        self.assertTrue(0 < boottest.SWITCH_LATE_S <= 15, "the timer fires within ~2 s of the window: a loaded host")
        for t in (boottest.SWITCH_WINDOW_S + 300, late + 0.5):
            e = self.fails_at(self.good(timer_s=t), "switch-revert")
            self.assertIn(f"the timer's line came {t:.1f} s after the switch returned", e.why)
            self.assertIn(f"no later than {late} s after it", e.why)
            self.assertIn(boottest.SWITCH_WINDOW, e.why)
        self.assertLess(boottest.SWITCH_WINDOW_S + 300, boottest.BOOT_S + 120, "inside the wait for its line")
        self.run_checks(self.good(timer_s=late))

    def test_a_timer_line_that_does_not_come_within_the_wait_fails(self):
        # FakeCon keeps Console's timeouts: a line past the wait is a TimeoutError, the step's failure
        e = self.fails_at(self.good(timer_s=boottest.BOOT_S + 120 + 30), "switch-revert")
        self.assertIn(f"within {boottest.BOOT_S + 120} s", e.why)
        # the timer's line, its shutdown, then no next boot at all
        e = self.fails_at(self.good(shutdown=TIMER_LINE + GRACEFUL[:GRACEFUL.index("BdsDxe")]), "switch-revert")
        self.assertIn("no /Linux version/ on the serial line", e.why)

    def test_the_window_is_timed_on_the_guests_clock(self):
        # the guest's uptime is read by the switch's own command line as it returns (no host round trip before it),
        # and the window runs from it to the timer's line's kernel timestamp: the host's reads are not in it
        con = self.good()
        self.run_checks(con)
        switch1 = self.at(con, "--confirm-within")
        self.assertEqual(con.events[switch1], SWITCH1)
        self.assertIn("/proc/uptime", boottest.UPTIME_AFTER)
        self.assertEqual(self.hits(con, "/proc/uptime"), [switch1], "read by no later command")
        ok = next(s for s in self.said if "the timer rebooted gracefully" in s)
        self.assertIn(f"its line {TIMER_S:.1f} s after the switch returned (the guest's clock)", ok)
        self.assertFalse([s for s in self.said if "host's clock" in s], self.said)
        # a host that stalls 5 s after the switch's end marker, before its next command: the window's start stays
        con = self.good(stall_s=5)
        self.run_checks(con)
        ok = next(s for s in self.said if "the timer rebooted gracefully" in s)
        self.assertIn(f"its line {TIMER_S:.1f} s after the switch returned (the guest's clock)", ok)
        # the guest's clock wins: early or late there fails, however the host read it
        bound, late = (boottest.SWITCH_WINDOW_S - boottest.SWITCH_SLACK_S,
                       boottest.SWITCH_WINDOW_S + boottest.SWITCH_LATE_S)
        for guest_s in (bound - 0.5, late + 0.5):
            e = self.fails_at(self.good(guest_s=guest_s), "switch-revert")
            self.assertIn(f"the timer's line came {guest_s:.1f} s after the switch returned (the guest's clock)",
                          e.why)
        # the host's read late or early by more than the slack: the guest's clock holds the window
        for host_s in (bound - 8, late + 8):
            con = self.good(timer_s=host_s, guest_s=TIMER_S)
            self.run_checks(con)
            ok = next(s for s in self.said if "the timer rebooted gracefully" in s)
            self.assertIn(f"its line {TIMER_S:.1f} s after the switch returned (the guest's clock)", ok)

    def test_the_hosts_clock_when_the_guests_does_not_read(self):
        # no uptime, or a console that prints no timestamps: the window runs from the host's read of the switch's end
        # marker to its read of the timer's line, and the step says so
        bound = boottest.SWITCH_WINDOW_S - boottest.SWITCH_SLACK_S
        host = "the host's clock: the guest's uptime or the line's timestamp did not read"
        unstamped = TIMER_LINE.split("] ", 1)[1] + GRACEFUL
        said = ("switch-revert: the window is timed on the host's clock: the guest's uptime or the timer's line's "
                "timestamp did not read")
        for kw in ({"uptime": ""}, {"uptime": "577.36 1100.22"}, {"shutdown": unstamped}):
            with self.assertRaises(boottest.Fail) as cm:
                self.run_checks(self.good(timer_s=bound - 0.5, guest_s=TIMER_S, **kw))
            self.assertEqual(cm.exception.step, "switch-revert", cm.exception.why)
            self.assertIn(f"the timer's line came {bound - 0.5:.1f} s after the switch returned ({host})",
                          cm.exception.why)
            self.assertIn(said, self.said, "said before the bounds are checked")
            self.run_checks(self.good(guest_s=bound - 0.5, **kw))
            ok = next(s for s in self.said if "the timer rebooted gracefully" in s)
            self.assertIn(f"its line {TIMER_S:.1f} s after the switch returned ({host})", ok)
            self.assertEqual(self.said.count(said), 1, self.said)

    def test_the_bound_is_the_timers_line_read_time(self):
        # the timer's line comes 50 s after the switch returned, the first shutdown sign 10 s on, past the bound: the
        # timer fired early (the old measure, at the sign, passed it; at Linux version, 25 s more, too)
        self.assertEqual(boottest.SHUTDOWN_SIGNS[0], "Remounting remaining filesystems read-only")
        e = self.fails_at(self.good(timer_s=50), "switch-revert")
        self.assertIn("50.0 s after", e.why)
        self.assertIn(f"toweros-config: switch {GENR} not confirmed by", e.why, "the timer's line is the bound")
        self.assertTrue(boottest.SWITCH_WINDOW_S - boottest.SWITCH_SLACK_S <= TIMER_S
                        <= boottest.SWITCH_WINDOW_S + boottest.SWITCH_LATE_S)
        con = self.good()
        self.run_checks(con)  # the line past the window, and the shutdown's own time after it, pass
        self.assertEqual(len([c for c in con.events if c.startswith("linux ")]), 1)

    def test_a_reboot_without_the_timers_line_is_not_timed(self):
        # an early reboot that prints no timer line is not the timer's: the bound needs the line, and the step says so
        for text in (GRACEFUL, TIMER_LINE.replace(GENR, GEN) + GRACEFUL):
            e = self.fails_at(self.good(timer_s=5, shutdown=text), "switch-revert")
            self.assertIn("did not show the timer's line", e.why)
            self.assertNotIn(" s after the switch returned", e.why)

    def test_the_unconfirmed_switch_reads_the_console_with_an_enter_typed_ahead(self):
        # An Enter typed before the prompt (its drain discards it) must not keep the switch: it still reverts
        con = self.good()
        self.run_checks(con)
        self.assertIn(SWITCH1, con.typed)
        typed = con.typed[SWITCH1]
        self.assertTrue(typed and re.search(typed, switch_out(GENR, "1 min", "1 path")), typed)
        self.assertIsNone(con.typed["tower-config switch < /dev/null"], "the kept switch reads no console")

    def test_the_console_prints_the_timers_line_while_the_test_waits(self):
        # the console's level set again right after the switch returned, long before its timer's line is due
        con = self.good()
        self.run_checks(con)
        switch1, level = self.at(con, "--confirm-within"), self.at(con, "dmesg -n 3")
        self.assertEqual(level, switch1 + 1, con.events)
        self.assertLess(level, self.at(con, f"boot {boottest.BOOT_S + 120:g}"))

    def test_the_timers_line_must_come_before_the_shutdown(self):
        sign = boottest.SHUTDOWN_SIGNS[0]
        late = GRACEFUL.replace(boottest.SHUTDOWN_SIGNS[1], TIMER_LINE + boottest.SHUTDOWN_SIGNS[1])
        self.assertNotEqual(late, GRACEFUL)
        other = TIMER_LINE.replace(GENR, GEN)
        into = TIMER_LINE.replace(f"into {ID2}", f"into {ID1}")
        for text in (GRACEFUL, other + GRACEFUL, into + GRACEFUL,
                     GRACEFUL.replace(sign, f"{sign}\n" + TIMER_LINE.rstrip("\n") + f" {sign}", 1)):
            e = self.fails_at(self.good(shutdown=text), "switch-revert")
            self.assertIn(f"toweros-config: switch {GENR} not confirmed by", e.why)
            self.assertIn(sign, e.why)
        self.assertTrue(boottest.timer_line(TIMER_LINE + GRACEFUL, GENR, ID2))
        self.assertFalse(boottest.timer_line(TIMER_LINE.replace(ID2, ID2 + "1") + GRACEFUL, GENR, ID2),
                         "another id that starts with it")
        self.assertFalse(boottest.timer_line(late, GENR, ID2), "after the sign")

    def test_a_console_that_never_shows_the_sign_fails_gracefully_named(self):
        e = self.fails_at(self.good(shutdown=PANIC), "switch-revert")
        self.assertIn("graceful", e.why)

    def test_the_window_counts_from_the_switchs_return(self):
        # a switch whose apply and effects took 100 s, its timer's reboot 30 s after it returned: early, however long
        # the switch itself ran
        e = self.fails_at(self.good(switch_s=100, timer_s=30), "switch-revert")
        self.assertIn("30.0 s after", e.why)

    def test_a_reboot_without_a_graceful_shutdown_fails(self):
        # each a text that ends in the next boot's Linux version, as the real console's does: a panic, a reset, a
        # shutdown that busybox init never took down, and one that init took down and that hung before reboot(2)
        # (the timer's line first: all but the third sign)
        for text in (PANIC, RESET, GRACEFUL.replace(boottest.SHUTDOWN_SIGNS[1], ""), TIMER_LINE + HUNG,
                     TIMER_LINE + GRACEFUL.replace(boottest.SHUTDOWN_SIGNS[2], "")):
            e = self.fails_at(self.good(shutdown=text), "switch-revert")
            self.assertIn("graceful", e.why)
            for sign in boottest.SHUTDOWN_SIGNS:
                self.assertIn(sign, e.why)

    def test_the_login_after_exit_comes_back_within_its_bound_or_fails_named(self):
        self.assertEqual(boottest.EXIT_LOGIN_S, 60)
        con = self.good()
        self.run_checks(con)
        self.assertEqual(con.login_timeouts.count(boottest.EXIT_LOGIN_S), 1, con.login_timeouts)
        e = self.fails_at(self.good(login_hangs=True), "switch-keep")
        self.assertIn("exit", e.why)
        self.assertIn(f"{boottest.EXIT_LOGIN_S} s", e.why)
        self.assertIn(f"no /login:/ on the serial line within {boottest.EXIT_LOGIN_S} s", e.why,
                      "the TimeoutError's own text: which prompt did not come")
        # a login that did not complete (here no Password:, as for an empty password field) is not a shell that did
        # not exit
        why = "no /Password:/ on the serial line within 60 s after the user name"
        e = self.fails_at(self.good(login_fails=why), "switch-keep")
        self.assertIn(why, e.why)
        self.assertIn("root's login after `exit` did not complete", e.why)
        self.assertNotIn("did not exit", e.why)

    def test_a_root_that_differs_from_id2s_manifest_fails(self):
        con = self.good(like={"sw_verify": (1, "switch: /etc/hostname differs from the layer manifest")})
        e = self.fails_at(con, "switch-revert")
        self.assertIn("/etc/hostname", e.why)

    def test_the_module_edit_gives_it_an_account(self):
        con = self.good()
        self.run_checks(con)
        script = next(c for c in con.cmds if f"> {boottest.EDIT_MODULE} " in c)
        account = f"{boottest.ACCOUNT_NAME}:{boottest.ACCOUNT_UID}"
        self.assertIn(f"[module {boottest.MODULE}]\\naccount = {account}\\n", script)
        # an account the schema's account type takes (site.sh's sc_type_ok), and an option samba declares
        self.assertRegex(account, r"^[a-z_][a-z0-9_-]{0,31}:[0-9]+$")
        conf = (REPO / "modules/samba/module.conf").read_text()
        self.assertRegex(conf, r"\[option account\]\ntype = account\n")

    def test_the_shadow_line_the_step_looks_for_is_render_shs(self):
        # samba's render.sh, its build edit of the init script stubbed, writes the account's lines into a scratch root
        with tempfile.TemporaryDirectory(prefix="tw-boot.") as d:
            (Path(d) / "etc").mkdir()
            (Path(d) / "etc/shadow").write_text("root:*:0:0:::::\n")
            (Path(d) / "etc/passwd").write_text("root:x:0:0:root:/root:/bin/sh\n")
            env = {"PATH": os.environ["PATH"], "SAMBA_RENDER_LIB": "1", "LAYER": d, "OPT__epoch": "1700000000",
                   "OPT_account": f"{boottest.ACCOUNT_NAME}:{boottest.ACCOUNT_UID}"}
            subprocess.run(["sh", "-c", '. "$1"; samba_guard() { :; }; samba_render', "sh",
                            str(REPO / "modules/samba/render.sh")], env=env, check=True, capture_output=True)
            shadow = (Path(d) / "etc/shadow").read_text().splitlines()
        self.assertEqual(len(shadow), 2, shadow)
        self.assertRegex(shadow[1], boottest.ACCOUNT_SHADOW)
        self.assertNotRegex(shadow[0], boottest.ACCOUNT_SHADOW)

    def test_the_kept_switch_wrote_shadow_and_root_logs_in_again(self):
        con = self.good()
        self.run_checks(con)
        confirm = self.at(con, "tower-config confirm")
        reboot = con.events.index("reboot", confirm)
        grep = self.at(con, f"grep -qE {shlex.quote(boottest.ACCOUNT_SHADOW)} /etc/shadow")
        exit_ = con.events.index("exit", confirm)
        logins = [i for i, c in enumerate(con.events) if c == "login"]
        self.assertTrue(confirm < grep < exit_ < reboot, (confirm, grep, exit_, reboot))
        self.assertIn(exit_ + 1, logins, "a fresh console login right after the logout")
        self.assertEqual([i for i in logins if confirm < i < reboot], [exit_ + 1])
        self.assertTrue(con.account and con.hash)

    def test_a_switch_that_did_not_write_the_accounts_shadow_line_fails(self):
        e = self.fails_at(self.good(writes_shadow=False), "switch-keep")
        self.assertIn("/etc/shadow", e.why)

    def test_a_switch_that_lost_roots_hash_fails(self):
        e = self.fails_at(self.good(locks_root=True), "switch-keep")
        self.assertIn("Login incorrect", e.why)
        self.assertIn("/etc/shadow", e.why)

    def test_a_confirm_that_does_not_keep_it_fails(self):
        self.fails_at(self.good(rc={"tower-config confirm": (0, "pending")}), "switch-keep")

    def test_a_module_service_that_did_not_start_fails(self):
        self.fails_at(self.good(rc={f"rc-service {boottest.MODULE} status": (3, " * status: stopped")}),
                      "switch-keep")

    def test_a_kept_switch_status_must_name_it_the_live_trial(self):
        con = self.good()
        real = con.run

        def run(cmd, timeout, **kw):
            rc, out = real(cmd, timeout, **kw)
            return (rc, out.replace(" trial live", " trial")) if cmd == "tower-config status" else (rc, out)

        con.run = run
        self.fails_at(con, "switch-keep")
        self.assertTrue(con.typed[SWITCH1], "the override passes typed_ahead on: the console was the one it read")

    def test_a_switch_without_the_modules_dataset_fails(self):
        e = self.fails_at(self.good(state=[SM_BASE, SM_BASE]), "switch-keep")
        self.assertIn(boottest.MODULE_DS, e.why)

    def test_a_generation_without_the_modules_dataset_fails(self):
        e = self.fails_at(self.good(state=[SM_BASE, SM_GEN, SM_BASE]), "kept-boot")
        self.assertIn(boottest.MODULE_DS, e.why)

    def test_a_dataset_not_mounted_fails(self):
        e = self.fails_at(self.good(rc={"cat /proc/mounts": (0, zfs_mounts(SM_BASE))}), "switch-keep")
        self.assertIn("nvme/sys/samba /var/lib/samba", e.why)

    def test_a_dataset_zfs_does_not_know_fails(self):
        con = self.good(rc={f"zfs list -H -o name {boottest.MODULE_DS}": (1, "dataset does not exist")})
        self.fails_at(con, "switch-keep")

    def test_mount_of(self):
        self.assertEqual(boottest.mount_of(SM_GEN, "nvme/sys/samba"), "/var/lib/samba")
        self.assertIsNone(boottest.mount_of(SM_BASE, "nvme/sys/samba"))
        self.assertIsNone(boottest.mount_of("# nvme/sys/samba /x\n", "nvme/sys/samba"))

    def test_a_generation_that_is_not_a_pending_trial_fails(self):
        self.fails_at(FakeCon(GOOD_HEALTH[:2] + [report(GEN, GEN + "+2-1.conf", "done")]), "kept-boot")

    def test_a_layer_that_differs_fails(self):
        con = self.good(rc={f"cmp /run/tb-gen/layer.cpio.zst /media/stick/gen/{ID1}/layer.cpio.zst": (1, "differ")})
        with self.assertRaises(boottest.Fail):
            self.run_checks(con)
