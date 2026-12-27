"""tw boot-test: the public boot test (design §5.3). The template site, sites/example/, built twice from REV, must boot
from a fresh stick on blank disks, make its pools with tower-init, boot again onto them, install the second build with
tower-update and bless it: an adopter's first day, in QEMU with KVM, run by hand (never in tw test or a fork's CI).

Usage:   tw boot-test [--keep] [REV]   (REV: HEAD) --keep keeps the scratch dir after a pass and names it
         tw boot-test --check [REV]    exit 0 when a pass is recorded for REV's sha, or for any sha whose recorded
                                       image key (`TOWEROS_SITE=example tw stage-inputs hash image`, the template's
                                       whatever a fork's DEFAULT_SITE) is REV's: the same image inputs, so a
                                       docs-only commit needs no new run; else 1; 2 usage or REV not a commit here.
                                       The key is the image's alone: a change to the test itself (this file,
                                       tools/boot.Dockerfile, compare_roots.py, tools/reproduce.allow) moves no key,
                                       and needs a run of its own. Needs neither KVM nor Docker, and writes nothing
Steps:   clone      `git clone --shared` of this checkout, REV checked out, in a scratch dir; its cache/ is a symlink to
                    this checkout's cache/ (the build's input cache: a fetch the checkout made is reused)
         build1     TOWEROS_SITE=example sh build.sh --local                  → id1
         build2     TOWEROS_SITE=example sh build.sh --local --inputs-from id1 → id2 (the inputs reused)
         reproduce  id2 is id1's base again (R191): the same modloop.squashfs bytes, and `tools/compare-roots.sh
                    --strict` of their rootfs.cpio.zst, run as root in the build's builder image, names no difference
                    that tools/reproduce.allow does not (the manifest's id and build instant, apk's log line): the
                    trees, the names' order, and every other entry's header fields and data
         seed       printf 'boot-test\\n' | sh build/seed.sh SEED: throwaway host keys, root's console password
         provision  sh build/provision.sh --local --seed SEED -o stick.img id1
         fat        a FAT image holding id2's version dir (out/<id2>/toweros/<id2>/, its seven files), made with
                    mtools in the boot image
         image      the boot image, toweros-boot:<sha256[:12] of tools/boot.Dockerfile>, built when missing
         then QEMU (q35, KVM, 4 GiB, 2 vCPUs, the image's OVMF, the serial line on stdio, no display) in that image,
         `docker run --rm -i --network none --device /dev/kvm`, with the stick as USB storage, two blank 8 GiB disks
         (NVMe serial BOOTNVME0, SATA serial BOOTHDD0), the FAT image (SATA, serial BOOTUPD0), and the template's
         MAC 02:00:00:00:00:01 on a virtio NIC whose user-mode network is the template's 192.0.2.0/24, its host
         192.0.2.1 answering as gw4 (its DNS is 192.0.2.3: QEMU refuses one equal to the host, and the guest, with
         no network beyond, resolves nothing). An SMBIOS type 11 string (io.systemd.boot.kernel-cmdline-extra) puts
         the kernel console and the getty on that serial line for every boot: the stick's entries, and the one
         tower-update writes, stay exactly a production stick's. Every boot's log must hold toweros-early's line that
         efi_pstore is enabled (PSTORE_ON) before the login prompt, or its step fails: without it a panic leaves no
         record (R206). The checks, on the serial console as root:
         boot1      a login prompt, then the login (the default runlevel finished, and import-hdd, which it leaves in
                    the background, ended: at every boot)
         sshd       `netstat -ltn` shows :22
         init       tower-init --yes --nvme /dev/disk/by-id/nvme-…BOOTNVME0 --hdd /dev/disk/by-id/ata-…BOOTHDD0: rc 0
         boot2      after `reboot`: `zpool list -H -o name` lists nvme and hdd, and every state dataset of
                    /usr/share/toweros/state-mounts is mounted where it says
         layer      gen_build of the stick's site/ on id1, in RAM: its layer.cpio.zst is the build box's, byte for byte
         update     the FAT disk mounted, id2 copied into /mnt/hdd/backups/toweros/, `tower-update id2`: rc 0, then
                    `reboot`
         bless      `tower-health once`: id2 is the running id, and its boot_trial line says done, within 20 minutes
         switch-revert
                    `tower-config edit` with an editor that adds TEST_KEY to [user root], then `tower-config switch
                    --confirm-within 1m < /dev/tty` (SWITCH_WINDOW) with an Enter typed right after the command, before
                    its prompt (a line typed ahead, which its drain discards), and the end of input (Ctrl-D) once
                    `press Enter within` shows: its last line `pending: …` and its exit 3 (SWITCH_PENDING), not kept.
                    The change runs live (the key in root's authorized_keys, sshd_config's `PermitRootLogin
                    prohibit-password`, `tower-config status` first `<gen> base <id2> pending switch, live: …`).
                    Nothing typed: the switch's timer
                    reboots the host (its line, then Linux version, each within BOOT_S + 120 s), gracefully (before
                    Linux version, on the serial console, OpenRC's `Remounting remaining filesystems read-only`, then
                    busybox init's `The system is going down NOW!`, then the kernel's `reboot: Restarting system`:
                    SHUTDOWN_SIGNS), its line `toweros-config: switch <gen> not confirmed by …: rebooting into <id2>`
                    (KERN_CRIT; the console's level set to 3 right after the switch returns, so that the console
                    prints it) on the console before the first sign, once the window is out and soon after: the timer
                    prints that line first, before its sync and its reboot, and it comes at least SWITCH_WINDOW_S -
                    SWITCH_SLACK_S and at most SWITCH_WINDOW_S + SWITCH_LATE_S after the switch returned, timed on the
                    guest's clock (from its uptime, read by the switch's own command line as it returns, to the
                    line's kernel timestamp), else on the host's (from its read of the switch's end marker to its read
                    of the line), which a line of the step's output says; its ok line names the clock. A reboot at
                    once, a few seconds early or minutes late fails: the shutdown's own seconds are not in the bounds.
                    Into id2 as it was (blessed, an entry with no counter: `boot_trial none`); the key is gone (the
                    template's root has no authorized_keys), and switch.sh's sw_verify holds the root to the live
                    layer manifest
         switch-keep
                    `tower-config edit` with an editor that enables the samba module with one account, `account =
                    tbshare:1001` (ACCOUNT_NAME, ACCOUNT_UID; its state is a dataset, nvme/sys/samba): site/ holds the
                    key still. `tower-config switch < /dev/null` (`<id2> → <gen>: …`, left pending: exit 3), then
                    `tower-config confirm` (`kept: next boot: <gen> (trial)`): live, sw_verify holds the root to the
                    switch's layer manifest, now the live one; the key; the account's line in /etc/shadow (the apply
                    wrote it, ACCOUNT_SHADOW), and root, logged out, logs in again on the console (its hash kept by
                    that write; a login prompt that does not come back within EXIT_LOGIN_S is a shell that did not
                    exit, a login that does not complete, Login incorrect, no Password: or no shell's answer, a failed
                    login); nvme/sys/samba known to zfs and mounted where state-mounts says, samba started (an hdd
                    service, hdd imported), and `tower-config status`'s `<gen> base <id2> trial live`
         kept-boot  `reboot`: <gen> runs as a pending trial (+2-1, no second bless wait), root's authorized_keys holds
                    the key, and the dataset is in state-mounts, known to zfs and mounted where state-mounts says
Writes:  ${XDG_CACHE_HOME:-~/.cache}/toweros-boot/<full sha>.pass on a pass (`PASS <sha> <utc> <id1> <id2> <s>s image=<key>`; the
         words before image= are what the record always held, image= the key of `TOWEROS_SITE=example tw
         stage-inputs hash image <sha>`), and
         <full sha>.serial.log beside it, everything the guest printed on its serial line (with `[boot-test] >>>`
         lines naming what was typed; never the password), from every run that booted. A scratch dir under TMPDIR:
         removed after a pass unless --keep, kept after a failure (named). In this checkout's cache/inputs/: the two
         builds' inputs, removed at the end whether the builds passed, failed or were stopped (each id a build's log
         named, and each build tag the clone made), and first any leftover of an earlier run (an id above every
         build tag). A TERM or INT during a build stops `sh build.sh` alone: a builder container it started may go
         on writing into its entry after that removal (build.sh's own limit; the next run's first step removes it).
         Docker: the boot image when missing; the boot container, removed at the end. stdout: one line per step,
         then `boot-test: PASS …` or `boot-test: FAIL at <step>: <why>` with the log to read.
Exit:    0 pass (the record written); 1 failed after writing (the step and the serial log's or step log's path); 2
         refused with nothing written: usage, REV not a commit here, no KVM device, no Docker; 130/143 on INT/TERM.
Env:     TB_KVM (/dev/kvm): the KVM device handed to the container (a missing one refuses); TB_DOCKER (docker): the
         Docker client; TMPDIR (/tmp): the scratch dir's parent (two builds, a 2 GiB stick and two sparse 8 GiB disks:
         a few GiB written); XDG_CACHE_HOME (~/.cache): the records; TOWEROS_BUILDER_DRIFT: handed to the two builds as
         it is (build.sh's: warn builds on a builder that build/builder.lock refuses). Every other TOWEROS_* variable
         of the caller is dropped.

Console(stream) drives the serial line. STREAM has read(timeout) → bytes (b"" when nothing came in time; EOFError
once the line is closed) and write(bytes). login(user, password) answers the getty and login and returns what the line
printed up to the getty's prompt (TimeoutError when that prompt does not come; LoginFailed when the login then does not
complete: no Password:, no shell, no answer from it; its LoginRefused when login answers `Login incorrect`, busybox's
refusal, instead of a shell prompt);
run(cmd, timeout) → (rc, output) frames CMD between a start and an end marker, the end one carrying its exit code,
and drops the kernel's log lines from the output; wait_for(regex, timeout) → the text read up to and through REGEX's
first match (re.M), raising TimeoutError. The markers are printed through printf '…TB%s-<token>…' S|E, so the typed
line (the tty's echo) never holds them, and the getty's and shell's prompts are never anchored: OpenRC's and the
kernel's output share their lines (measured on a serial console).
"""

import codecs
import hashlib
import os
import re
import secrets
import select
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from .build import ID, builder_image, id_key
from .gitenv import GIT_REPO_VARS

ROOT = Path(__file__).resolve().parents[2]
TOOLS = Path(__file__).resolve().parents[1]  # tools/, which holds this package: image_key's child's PYTHONPATH
USAGE = "usage: tw boot-test [--keep | --check] [REV]"
DOCKERFILE = "tools/boot.Dockerfile"
REPRODUCE_ALLOW = "tools/reproduce.allow"  # what two builds of one commit and its inputs may differ in (reproduce)
SITE = "example"
USER, PASSWORD = "root", "boot-test"  # the throwaway seed's console login
NVME_SERIAL, HDD_SERIAL, UPD_SERIAL = "BOOTNVME0", "BOOTHDD0", "BOOTUPD0"
MAC = "02:00:00:00:00:01"
NETDEV = "user,id=n0,net=192.0.2.0/24,host=192.0.2.1,dns=192.0.2.3"  # QEMU: dns must differ from host
DISK_BYTES = 8 << 30
VERSION_FILES = ("SHA256SUMS", "cmdline", "intel-ucode.img", "manifest", "modloop.squashfs", "rootfs.cpio.zst",
                 "vmlinuz")
CONSOLE = "console=ttyS0,115200n8"
HDDSRC = "/mnt/hdd/backups/toweros"
STICK = "/media/stick"
GEN_SCRATCH = "/run/tb-gen"  # gen_build's OUTDIR in the guest: RAM, absent until the build makes it
# the made-up key the edit adds to [user root]: one ssh-ed25519 key, which site.sh's authkey type accepts
TEST_KEY = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBootTestKeyBootTestKeyBootTestKeyBootTestKe boot-test@example"
# the EDITOR scripts of the two edits: the first adds the key, the second enables the module
EDIT_KEY, EDIT_MODULE = "/run/tb-edit-key.sh", "/run/tb-edit-module.sh"
# the upstream module the second edit enables: its state is a dataset that the switch makes and mounts live, and
# tower-state mounts at the next boot (a module's render.sh, its dataset and its mount, on a live host). It needs no
# option; the edit gives it one account, whose passwd and shadow lines its render.sh writes, so that the switch's apply
# writes /etc/shadow on a live host (root's live hash kept, §3.2) and root's console login is tried after it
MODULE, MODULE_DS = "samba", "nvme/sys/samba"
ACCOUNT_NAME, ACCOUNT_UID = "tbshare", 1001
ACCOUNT_SHADOW = rf"^{ACCOUNT_NAME}:!:[0-9]+:0:99999:7:::$"  # render.sh's shadow line for it: an ERE, and a re
SWITCH_WINDOW, SWITCH_WINDOW_S = "1m", 60  # switch-revert's --confirm-within, and its seconds
# tower-config switch's exit code when it leaves its switch pending, not kept (design §3.12c step 8, §3.12d)
SWITCH_PENDING = 3
# The window is timed from the switch's return to the timer's line (switch.sh's _sw_reboot prints it first, before its
# sync and reboot), on the guest's clock: from its uptime, read by the switch's own command line as it returns
# (UPTIME_AFTER), to the line's kernel timestamp. The kernel's timestamps run about 0.2 s ahead of /proc/uptime
# (measured under KVM). When either does not read, on the host's clock: from its read of the switch's end marker to its
# read of the line. Not at the first shutdown sign (the services' stops before it take seconds: a timer firing seconds
# early would pass there) nor at the Linux version line (the shutdown and the firmware add 20-30 s more).
# The timer fires more than the window after its last arm (sw_arm's deadline), and that arm comes before the switch's
# prompt: SWITCH_SLACK_S covers what follows it, before the window's start is read (the prompt, the end of input the
# host types at it, the switch's last line and exit; on the host's clock, its read of the end marker too). The guest's
# part is a few commands (the last line, the exit); the rest is the host's turnaround, from its read of `press Enter
# within` (Console polls every 0.5 s) to the Ctrl-D it types. That is the exposed part: a host stalled there for more
# than 2.2 to 3.2 s, less the guest's part (these 2 s, plus the second sw_arm adds to the deadline less the uptime's
# fraction at the arm, plus the stamps' 0.2 s lead), makes a correct run's line look early.
SWITCH_SLACK_S = 2
# appended to a command line, after the command: the guest's uptime once it returned, read by the same shell (no host
# round trip before it), on a line of its own, `TBUP <seconds>` (printed through printf, so that the typed line never
# holds it; a read that fails prints `TBUP ` alone), and then the command's own rc
UPTIME_AFTER = "rc=$?; printf '\\nTB%s %s\\n' UP \"$(cut -d' ' -f1 /proc/uptime 2>/dev/null)\"; exit $rc"
# The timer fires within about 2 s of the window after its last arm (the deadline's whole seconds, and a nap that
# wakes up to a second past it); the real runs' lines came 61-63 s after the switch returned. SWITCH_LATE_S covers that
# and a loaded host: a lost final arm (the deadline then the window + 300 s, armed before the effects) or a timer that
# sleeps past a deadline moved earlier is minutes late, a reboot later than the prompt promised
SWITCH_LATE_S = 10
EXIT_LOGIN_S = 60  # after `exit`, the login prompt comes back within this, else the step fails at once
# a graceful reboot on the serial console, in this order (every reboot of the real runs' serial logs prints all three):
# OpenRC's shutdown runlevel ran to its last service (mount-ro's line); busybox init, its ::shutdown: actions done, went
# down; the kernel's kernel_restart() (pr_emerg, printed at any console level), so reboot(2) was reached: init's last
# kill and sync done, the devices shut down. A kernel panic, a softdog reset or sysrq b (emergency_restart(), which
# prints none of them), a forced `reboot -f` (the third alone) or a shutdown that hung after init went down, until
# softdog reset the host (the first two alone), is not graceful
SHUTDOWN_SIGNS = ("Remounting remaining filesystems read-only", "The system is going down NOW!",
                  "reboot: Restarting system")
# toweros-early's kmsg line once efi_pstore's backend is registered: the console of every boot shows it (R206)
PSTORE_ON = "toweros-early: efi_pstore enabled"
# what sw_verify needs, sourced in switch.sh's order
SW_LIBS = "; ".join(f". /usr/lib/toweros/{f}" for f in ("lib.sh", "gen.sh", "site.sh", "switch.sh"))
BOOT_S, LOGIN_S, RCIDLE_S, HDD_S, BLESS_S = 300, 600, 330, 120, 20 * 60
ID_LINE = re.compile(r"^build: id (toweros-[0-9]{8}\.[0-9]+)$", re.M)
ANSI = re.compile(r"\x1b(\[[0-9;?]*[ -/]*[@-~]|[()][0-9A-Za-z]|[=>78DEHMc])")
NOISE = re.compile(r"^\s*(<[0-9]+>)?\[\s*[0-9]+\.[0-9]+\]")  # a kernel log line: [   12.345678] …


class Refused(Exception):
    """Exit 2, nothing written."""


class LoginFailed(Exception):
    """A login that did not complete once getty's prompt came: no Password:, no shell, or a shell that did not answer
    (TimeoutError is for a getty prompt that never came)."""


class LoginRefused(LoginFailed):
    """login answered `Login incorrect`: the password does not match the hash in the guest's /etc/shadow."""


class Fail(Exception):
    """A step failed: exit 1. LOG: the file to read (a step's log, or the serial log)."""

    def __init__(self, step: str, why: str, log: Path | None = None):
        super().__init__(f"{step}: {why}")
        self.step, self.why, self.log = step, why, log


# ---------------------------------------------------------------- the records
def records_dir() -> Path:
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "toweros-boot"


def record_path(sha: str) -> Path:
    return records_dir() / f"{sha}.pass"


def passed(sha: str) -> bool:
    """A pass is recorded for the commit SHA (its full hex): its record's first line is `PASS <sha> …`."""
    try:
        words = record_path(sha).read_text(encoding="utf-8").split("\n", 1)[0].split()
    except (OSError, UnicodeDecodeError):
        return False
    return words[:2] == ["PASS", sha]


def image_key(root: Path, sha: str) -> str | None:
    """`TOWEROS_SITE=example tw stage-inputs hash image SHA` of ROOT: the key of the image this test builds and boots,
    whose site is SITE, never a fork's DEFAULT_SITE. None when it cannot be made (whatever git or the key's rules
    refuse: no key, no match by image). A child of this package (TOOLS), not stage_inputs in this process, which
    picked its site when it was imported; its environment is _env's, so the git variables of a hook's repository do
    not reach it either."""
    env = _env(TOWEROS_SITE=SITE, SI_REPO=str(root), PYTHONPATH=str(TOOLS), PYTHONSAFEPATH="1")
    cache = Path(env.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    env.setdefault("PYTHONPYCACHEPREFIX", str(cache / "toweros-pyc"))  # as tools/tw sets it
    try:
        p = subprocess.run([sys.executable, "-m", "towerdev", "stage-inputs", "hash", "image", sha], env=env,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                           timeout=300)
    except (OSError, subprocess.SubprocessError):
        return None
    k = p.stdout.strip()
    return k if p.returncode == 0 and re.fullmatch(r"[0-9a-f]{64}", k) else None


def recorded_key(sha: str) -> str | None:
    """The image key a pass of SHA recorded (its record's `image=<key>` word), None when none."""
    try:
        words = record_path(sha).read_text(encoding="utf-8").split("\n", 1)[0].split()
    except (OSError, UnicodeDecodeError):
        return None
    return next((w[len("image="):] for w in words[2:] if w.startswith("image=")), None) if words[:2] == ["PASS", sha] else None


def check(root: Path, sha: str) -> bool:
    """A pass is recorded for SHA, or for a commit whose recorded image key is SHA's."""
    if passed(sha):
        return True
    want = image_key(root, sha)
    if want is None:
        return False
    for rec in records_dir().glob("*.pass"):
        other = rec.name[:-len(".pass")]
        if passed(other) and recorded_key(other) == want:
            return True
    return False


def image_tag(root: Path) -> str:
    return "toweros-boot:" + hashlib.sha256((Path(root) / DOCKERFILE).read_bytes()).hexdigest()[:12]


# ---------------------------------------------------------------- the serial console
class ProcStream:
    """A Console stream over a process's stdin and stdout (the boot container's `-serial stdio`)."""

    def __init__(self, proc: subprocess.Popen):
        self.proc = proc
        self.fd = proc.stdout.fileno()
        os.set_blocking(self.fd, False)

    def read(self, timeout: float) -> bytes:
        r, _, _ = select.select([self.fd], [], [], max(0.0, timeout))
        if not r:
            return b""
        try:
            data = os.read(self.fd, 65536)
        except BlockingIOError:
            return b""
        if not data:
            raise EOFError("the serial line closed: QEMU exited")
        return data

    def write(self, data: bytes) -> None:
        try:
            self.proc.stdin.write(data)
            self.proc.stdin.flush()
        except (BrokenPipeError, OSError, ValueError):
            raise EOFError("the serial line closed: QEMU exited") from None


class Console:
    """The guest's serial console (module docstring). LOG, a binary file, gets every byte read and a line per line
    typed (never a secret)."""

    def __init__(self, stream, log=None):
        self.stream, self.log = stream, log
        self.buf = ""  # read, without ANSI sequences and CRs, not yet consumed by a wait
        self.tail = ""  # an escape sequence cut by the end of the last read
        self.dec = codecs.getincrementaldecoder("utf-8")(errors="replace")
        self.n = 0
        self.secret_delay = 1.5  # login prints Password: before it turns the echo off
        self.answer_s = 60  # once getty's prompt is answered: login's Password:, the shell's prompt and its answer

    def _note(self, text: str) -> None:
        if self.log:
            self.log.write(f"\n[boot-test] >>> {text}\n".encode())
            self.log.flush()

    def send(self, text: str, secret: bool = False) -> None:
        self._note("(the password)" if secret else text)
        self.stream.write(text.encode() + b"\r")

    def key(self, data: bytes, what: str) -> None:
        """DATA typed as it is, no Enter after it; WHAT names it in the log."""
        self._note(what)
        self.stream.write(data)

    def _read(self, deadline: float) -> None:
        data = self.stream.read(min(max(deadline - time.monotonic(), 0.0), 0.5))
        if not data:
            return
        if self.log:
            self.log.write(data)
            self.log.flush()
        text = self.tail + self.dec.decode(data)
        cut = text.rfind("\x1b")
        if cut >= 0 and not ANSI.match(text, cut) and len(text) - cut < 16:
            text, self.tail = text[:cut], text[cut:]
        else:
            self.tail = ""
        self.buf += ANSI.sub("", text).replace("\r", "")

    def _expect(self, regex: str, timeout: float) -> tuple[str, re.Match]:
        """(the text before REGEX's first match, the match), both consumed; TimeoutError when it does not come."""
        rx = re.compile(regex, re.M)
        deadline = time.monotonic() + timeout
        while True:
            m = rx.search(self.buf)
            if m:
                before = self.buf[:m.start()]
                self.buf = self.buf[m.end():]
                return before, m
            if time.monotonic() >= deadline:
                raise TimeoutError(f"no /{regex}/ on the serial line within {timeout:g} s")
            self._read(deadline)

    def wait_for(self, regex: str, timeout: float) -> str:
        before, m = self._expect(regex, timeout)
        return before + m.group(0)

    def login(self, user: str, password: str, timeout: float = LOGIN_S) -> str:
        """Answers the getty and login (prompts unanchored), then quiets the session: no echo, no prompt, the kernel's
        messages off the console; returns, once the shell answers a framed command, the text read up to and through
        getty's prompt. TimeoutError when that prompt does not come within TIMEOUT; then LoginFailed when the login
        does not complete within answer_s a step: no Password: (busybox's login asks none for an empty password field),
        no shell prompt, a shell that does not answer; its LoginRefused when login answers `Login incorrect` (busybox's,
        on a line of its own) instead of a shell prompt."""
        up = self.wait_for(r"login:", timeout)
        self.send(user)
        at = "after the user name"
        try:
            self.wait_for(r"Password:", self.answer_s)
            time.sleep(self.secret_delay)
            self.send(password, secret=True)
            at = "after the password (no shell)"
            _, m = self._expect(r":\S*[#$] |^Login incorrect$", self.answer_s)
            if m.group(0).startswith("Login"):
                raise LoginRefused(f"{user}'s login was refused: Login incorrect")
            self.send("stty -echo; PS1= PS2=; dmesg -n 1")
            at = "from the shell"
            rc, out = self.run("true", self.answer_s)
        except TimeoutError as e:
            raise LoginFailed(f"{user}'s login did not complete: {e} {at}") from None
        if rc:
            raise LoginFailed(f"{user}'s login did not complete: the shell answered rc {rc} to true: {out}")
        return up

    def run(self, cmd: str, timeout: float, typed_ahead: str | None = None) -> tuple[int, str]:
        """CMD (one line) in a subshell, stdin /dev/null, stderr on stdout: (its exit code, its output without the
        kernel's lines and without leading and trailing blank lines).

        TYPED_AHEAD, a regex, is for a CMD that reads the console itself (`< /dev/tty`). An Enter is typed right after
        the line, before CMD can read anything: a line typed ahead. Then, once TYPED_AHEAD shows in CMD's output, the
        end of input (Ctrl-D) is typed; when CMD ends first, nothing more is typed.

        The Enter waits for CMD because the tty stays canonical. Once login()'s stty has turned the echo off, busybox
        ash's line editor stands aside and reads the shell's line with one plain read. A canonical tty answers that read
        with the shell's line alone, and the Enter stays queued (traced with strace on busybox 1.37, alpine:3.24.2)."""
        self.n += 1
        tok = f"{self.n}x{secrets.token_hex(4)}"
        self.send(f"printf '\\nTB%s-{tok}\\n' S; ( {cmd} ) < /dev/null 2>&1; printf '\\nTB%s-{tok}-%s\\n' E $?")
        if typed_ahead:
            self.key(b"\r", "(Enter, typed ahead)")
        deadline = time.monotonic() + timeout
        self._expect(rf"^TBS-{tok}$", timeout)
        end = rf"^TBE-{tok}-(?P<rc>[0-9]+)$"
        body, m = self._expect(f"{end}|{typed_ahead}" if typed_ahead else end, max(deadline - time.monotonic(), 0.0))
        if m.group("rc") is None:  # TYPED_AHEAD's match: the end of input, then the rest
            body += m.group(0)
            self.key(b"\x04", "(Ctrl-D: the end of input)")
            rest, m = self._expect(end, max(deadline - time.monotonic(), 0.0))
            body += rest
        lines = [line for line in body.split("\n") if not NOISE.match(line)]
        return int(m.group("rc")), "\n".join(lines).strip("\n")


# ---------------------------------------------------------------- what the guest prints
def by_id(listing: str, kind: str, serial: str) -> str | None:
    """The /dev/disk/by-id name (from `ls`) of the whole disk KIND-…SERIAL: a partition, a namespace suffix or another
    serial's name never."""
    names = sorted(n for n in listing.split() if re.fullmatch(rf"{re.escape(kind)}-\S*{re.escape(serial)}", n))
    return names[0] if names else None


def listens_22(netstat: str) -> bool:
    return any(len(f) >= 4 and f[0].startswith("tcp") and f[3].endswith(":22") and "LISTEN" in f
               for f in (line.split() for line in netstat.splitlines()))


def unmounted(state_mounts: str, proc_mounts: str) -> list[str]:
    """The `DATASET MOUNTPOINT` lines of state-mounts that /proc/mounts does not show mounted as zfs."""
    have = {tuple(f[:3]) for f in (line.split() for line in proc_mounts.splitlines()) if len(f) >= 3}
    out = []
    for line in state_mounts.splitlines():
        f = line.split()
        if len(f) >= 2 and (f[0], f[1], "zfs") not in have:
            out.append(f"{f[0]} {f[1]}")
    return out


def mount_of(state_mounts: str, dataset: str) -> str | None:
    """DATASET's mount point in state-mounts (its `DATASET MOUNTPOINT` line), or None."""
    for line in state_mounts.splitlines():
        f = line.split()
        if len(f) >= 2 and f[0] == dataset:
            return f[1]
    return None


def graceful(text: str) -> bool:
    """TEXT, what the console printed before a boot's Linux version line, shows SHUTDOWN_SIGNS in their order."""
    at = 0
    for sign in SHUTDOWN_SIGNS:
        at = text.find(sign, at)
        if at < 0:
            return False
        at += len(sign)
    return True


def _timer_match(text: str, gen: str, into: str) -> re.Match | None:
    """timer_line()'s line in TEXT, its kernel timestamp the group `stamp` when the console printed one, or None."""
    m = re.search(rf"(?:\[\s*(?P<stamp>[0-9]+\.[0-9]+)\] )?toweros-config: switch {re.escape(gen)} not confirmed by "
                  rf"[0-9:]+: rebooting into {re.escape(into)}(?![.0-9])", text)
    sign = text.find(SHUTDOWN_SIGNS[0])
    return m if m is not None and 0 <= sign and m.end() <= sign else None


def timer_line(text: str, gen: str, into: str) -> bool:
    """TEXT, what the console printed before a boot's Linux version line, shows the switch timer's line (switch.sh's,
    KERN_CRIT: `toweros-config: switch GEN not confirmed by AT: rebooting into INTO`) before SHUTDOWN_SIGNS[0]."""
    return _timer_match(text, gen, into) is not None


def timer_stamp(text: str, gen: str, into: str) -> float | None:
    """The kernel timestamp (`[  637.818990] `, the guest's seconds since its boot) the console printed timer_line()'s
    line with, or None (no such line, or none printed before it)."""
    m = _timer_match(text, gen, into)
    return float(m["stamp"]) if m is not None and m["stamp"] else None


def uptime_after(out: str) -> tuple[str, float | None]:
    """(OUT without its last line when that is UPTIME_AFTER's, the guest's uptime in seconds that line gives): OUT as
    it is when its last line is not UPTIME_AFTER's, and None for an uptime that is not one number."""
    head, _, last = out.rpartition("\n")
    if not last.startswith("TBUP"):
        return out, None
    m = re.fullmatch(r"TBUP ([0-9]+(?:\.[0-9]+)?)", last)
    return head.rstrip("\n"), float(m[1]) if m else None


def health(report: str) -> tuple[str | None, str | None, str | None]:
    """(the running id from `os toweros <id>`, boot_trial's file or none, its state) of a tower-health report."""
    run = trial = state = None
    for line in report.splitlines():
        f = line.split()
        if len(f) == 3 and f[:2] == ["os", "toweros"]:
            run = f[2]
        elif f and f[0] == "boot_trial":
            trial, state = (f + [None, None])[1:3]
    return run, trial, state


# ---------------------------------------------------------------- the run
def _env(**extra: str) -> dict:
    env = {k: v for k, v in os.environ.items() if not k.startswith("TOWEROS_") and k not in GIT_REPO_VARS}
    env.update(extra)
    return env


def say(msg: str) -> None:
    print(f"boot-test: {msg}", flush=True)


class BootTest:
    def __init__(self, root: Path, sha: str, keep: bool, docker: str, kvm: str):
        self.root, self.sha, self.keep, self.docker, self.kvm = Path(root), sha, keep, docker, kvm
        self.scratch: Path | None = None
        self.src: Path | None = None  # the clone, <scratch>/src
        self.serial = records_dir() / f"{sha}.serial.log"
        self.container = f"toweros-boot-{sha[:12]}-{os.getpid()}"
        self.ids: list[str] = []

    # ------------------------------------------------------------ host steps
    def sh(self, step: str, cmd: list[str], *, cwd: Path | None = None, env: dict | None = None,
           data: bytes | None = None, timeout: float | None = None) -> str:
        """CMD with its output in <scratch>/<step>.log; Fail on a non-zero exit. Returns the output."""
        log = self.scratch / f"{step}.log"
        with open(log, "ab") as f:
            try:
                r = subprocess.run(cmd, cwd=cwd, env=env or _env(), input=data, stdout=f, stderr=subprocess.STDOUT,
                                   stdin=None if data is not None else subprocess.DEVNULL, timeout=timeout)
            except (OSError, subprocess.TimeoutExpired) as e:
                raise Fail(step, f"{cmd[0]}: {e}", log) from None
        if r.returncode:
            raise Fail(step, f"{' '.join(cmd[:3])}… exited {r.returncode}", log)
        return log.read_text(encoding="utf-8", errors="replace")

    def git(self, *args: str) -> str:
        r = subprocess.run(["git", "-C", str(self.src), *args], env=_env(), capture_output=True, text=True)
        if r.returncode:
            raise Fail("clone", f"git {args[0]}: {r.stderr.strip()}")
        return r.stdout

    def clone(self) -> None:
        cache = self.root / "cache"
        cache.mkdir(exist_ok=True)
        self.sh("clone", ["git", "clone", "-q", "--shared", "--no-checkout", str(self.root), str(self.src)])
        self.git("checkout", "-q", "--detach", self.sha)
        (self.src / "cache").symlink_to(cache)
        with open(self.src / ".git/info/exclude", "a") as f:  # build.sh refuses a dirty tree; /cache/ is no symlink
            f.write("/cache\n")
        # leftovers of an earlier run (an id above every build tag): build.py refuses an id whose entry is there (R188)
        tags = [t for t in self.git("for-each-ref", "--format=%(refname:short)", "refs/tags/toweros-*").split()
                if ID.fullmatch(t)]
        top = max((id_key(t) for t in tags), default=("", -1, ""))
        for d in sorted((cache / "inputs").glob("toweros-*")) if (cache / "inputs").is_dir() else ():
            if ID.fullmatch(d.name) and id_key(d.name) > top:
                say(f"clone: removing cache/inputs/{d.name}, an earlier run's leftover")
                shutil.rmtree(d, ignore_errors=True)

    def build(self, step: str, *args: str) -> str:
        t0 = time.monotonic()
        env = _env(TOWEROS_SITE=SITE, GIT_COMMITTER_NAME="tw boot-test", GIT_COMMITTER_EMAIL="boot-test@localhost")
        if "TOWEROS_BUILDER_DRIFT" in os.environ:  # the caller's one build knob: build.sh's refusal names it
            env["TOWEROS_BUILDER_DRIFT"] = os.environ["TOWEROS_BUILDER_DRIFT"]
        log = self.scratch / f"{step}.log"
        try:
            self.sh(step, ["sh", "build.sh", "--local", *args], cwd=self.src, env=env)
        finally:  # build.py names the id as it allocates it, before fetch, image and check: a failed build has one too
            try:
                ids = ID_LINE.findall(log.read_text(encoding="utf-8", errors="replace"))
            except OSError:
                ids = []
            self.ids += [i for i in ids if i not in self.ids]
        if not ids:
            raise Fail(step, "the build named no id", log)
        say(f"{step}: {ids[-1]} ({time.monotonic() - t0:.0f} s)")
        return ids[-1]

    def reproduce(self, id1: str, id2: str) -> None:
        """The step reproduce: ID2, built from ID1's inputs, has ID1's modloop.squashfs, byte for byte, and its
        rootfs.cpio.zst differs from ID1's in nothing but what REPRODUCE_ALLOW names: compare-roots --strict, as root
        in the builder image the builds used, with the clone's own tools and allow file mounted read-only, compares
        the trees and then the archives, their names in one order and every other entry byte for byte (each header
        field: ino, mode, owner, nlink, mtime, sizes, device numbers; the data). Fail otherwise, with the first
        differences compare-roots printed."""
        t0 = time.monotonic()
        v1, v2 = (self.src / "out" / i / "toweros" / i for i in (id1, id2))
        m1, m2 = (_sha256(v / "modloop.squashfs") for v in (v1, v2))
        if m1 != m2:
            raise Fail("reproduce", f"{id2}'s modloop.squashfs is not {id1}'s ({m2[:12]}… vs {m1[:12]}…): the same "
                       "kernel and zfs inputs gave other bytes")
        log = self.scratch / "reproduce.log"
        try:
            self.sh("reproduce", [self.docker, "run", "--rm", "--network", "none", "-v", f"{self.src}:/src:ro",
                                  "-v", f"{v1}:/a:ro", "-v", f"{v2}:/b:ro", builder_image(self.src / "build/Dockerfile"),
                                  "sh", "/src/tools/compare-roots.sh", "--strict", "/a/rootfs.cpio.zst",
                                  "/b/rootfs.cpio.zst", f"/src/{REPRODUCE_ALLOW}"])
        except Fail as e:
            text = log.read_text(encoding="utf-8", errors="replace") if log.is_file() else ""
            seen = [ln for ln in text.splitlines()
                    if ln.startswith(("added ", "removed ", "changed ", "entry ", "order "))]
            why = (f"{id2}'s root differs from {id1}'s beyond {REPRODUCE_ALLOW}: {' | '.join(seen[:3])}" if seen
                   else f"compare-roots of {id1} and {id2} did not run through: {_last(text) if text else e.why}")
            raise Fail("reproduce", why, log) from None
        say(f"reproduce: {id2} is {id1}'s base again: modloop {m1[:12]}…, its cpio entry for entry (order, headers, "
            f"data) but for {REPRODUCE_ALLOW} ({time.monotonic() - t0:.0f} s)")

    def image(self) -> str:
        tag = image_tag(self.root)
        if subprocess.run([self.docker, "image", "inspect", tag], stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode:
            self.sh("image", [self.docker, "build", "-q", "-t", tag, "-"], data=(self.root / DOCKERFILE).read_bytes())
        return tag

    def fat(self, tag: str, id2: str) -> None:
        vdir = self.src / "out" / id2 / "toweros" / id2
        size = sum((vdir / f).stat().st_size for f in VERSION_FILES)
        mib = max(64, size * 11 // 10 // (1 << 20) + 32)
        script = ('set -e; export MTOOLS_SKIP_CHECK=1; truncate -s "${MIB}M" /w/update.img; '
                  'mkfs.vfat -F 32 -n TBUPDATE /w/update.img; '
                  'mmd -i /w/update.img "::/$ID"; for f in $FILES; do mcopy -i /w/update.img "/v/$f" "::/$ID/$f"; '
                  'done; mdir -i /w/update.img "::/$ID"')
        self.sh("fat", [self.docker, "run", "--rm", "--network", "none", "-e", f"MIB={mib}", "-e", f"ID={id2}",
                        "-e", f"FILES={' '.join(VERSION_FILES)}", "-v", f"{self.w}:/w", "-v", f"{vdir}:/v:ro", tag,
                        "sh", "-c", script])

    def qemu_script(self) -> str:
        extra = "io.systemd.boot.kernel-cmdline-extra=" + CONSOLE.replace(",", ",,")
        args = ["qemu-system-x86_64", "-name", "toweros-boot", "-machine", "q35,accel=kvm", "-cpu", "host",
                "-m", "4096", "-smp", "2", "-no-user-config", "-nodefaults", "-display", "none", "-vga", "std",
                "-drive", "if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE.fd",
                "-drive", "if=pflash,format=raw,file=/w/efivars.fd",
                "-smbios", f"type=11,value={extra}",
                "-device", "qemu-xhci,id=xhci",
                "-drive", "if=none,id=stick,format=raw,file=/w/stick.img",
                "-device", "usb-storage,bus=xhci.0,drive=stick,bootindex=0",
                "-drive", "if=none,id=nv0,format=raw,file=/w/nvme.img",
                "-device", f"nvme,drive=nv0,serial={NVME_SERIAL}",
                "-drive", "if=none,id=hd0,format=raw,file=/w/hdd.img",
                "-device", f"ide-hd,bus=ide.0,drive=hd0,serial={HDD_SERIAL}",
                "-drive", "if=none,id=up0,format=raw,file=/w/update.img",
                "-device", f"ide-hd,bus=ide.1,drive=up0,serial={UPD_SERIAL}",
                "-netdev", NETDEV, "-device", f"virtio-net-pci,netdev=n0,mac={MAC}",
                "-serial", "stdio"]
        return "set -e; cp /usr/share/OVMF/OVMF_VARS.fd /w/efivars.fd; exec " + shlex.join(args)

    def host_steps(self) -> tuple[str, str]:
        self.scratch = Path(tempfile.mkdtemp(prefix=f"toweros-boot.{self.sha[:12]}."))
        self.src, self.w, seed = self.scratch / "src", self.scratch / "w", self.scratch / "seed"
        self.w.mkdir()
        say(f"{self.sha[:12]}: scratch {self.scratch}")
        self.clone()
        id1 = self.build("build1")
        id2 = self.build("build2", "--inputs-from", id1)
        self.reproduce(id1, id2)
        self.sh("seed", ["sh", "build/seed.sh", str(seed)], cwd=self.src, data=f"{PASSWORD}\n".encode())
        self.sh("provision", ["sh", "build/provision.sh", "--local", "--seed", str(seed), "-o",
                              str(self.w / "stick.img"), id1], cwd=self.src)
        say("seed, provision: stick.img")
        tag = self.image()
        self.fat(tag, id2)
        for disk in ("nvme.img", "hdd.img"):
            with open(self.w / disk, "wb") as f:
                f.truncate(DISK_BYTES)
        say(f"image {tag}; fat, disks ready")
        return id1, id2

    # ------------------------------------------------------------ the guest
    def guest(self, tag: str, id1: str, id2: str) -> None:
        self.serial.parent.mkdir(parents=True, exist_ok=True)
        with open(self.serial, "wb") as log, open(self.scratch / "qemu.log", "ab") as err:
            proc = subprocess.Popen([self.docker, "run", "--rm", "-i", "--network", "none", "--name", self.container,
                                     "--device", f"{self.kvm}:/dev/kvm", "-v", f"{self.w}:/w", tag,
                                     "sh", "-c", self.qemu_script()],
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, env=_env())
            try:
                self.checks(Console(ProcStream(proc), log=log), id1, id2)
            finally:
                subprocess.run([self.docker, "rm", "-f", self.container], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
                try:
                    proc.wait(timeout=60)
                except subprocess.TimeoutExpired:
                    proc.kill()

    def checks(self, con: Console, id1: str, id2: str) -> None:
        step = "boot1"
        t0 = time.monotonic()

        def ok(what: str) -> None:
            nonlocal t0
            say(f"{step}: {what} ({time.monotonic() - t0:.0f} s)")
            t0 = time.monotonic()

        def run(cmd: str, timeout: float = 60, typed_ahead: str | None = None) -> tuple[int, str]:
            return con.run(cmd, timeout, typed_ahead=typed_ahead)

        def must(cmd: str, timeout: float = 60, typed_ahead: str | None = None) -> str:
            rc, out = run(cmd, timeout, typed_ahead)
            if rc:
                raise Fail(step, f"`{cmd}` exited {rc}: {_last(out)}", self.serial)
            return out

        def boot(within: float = BOOT_S, mark: str | None = None) -> tuple[str, float]:
            """The next boot's Linux version line, root's login, the default runlevel done and the import of hdd ended,
            whatever its result: (what the console printed before that line, through it; the time it was read). With
            MARK, a regex, the time of its first read instead (the Linux version line may come first: no MARK, the
            time of that line), then the line. Fail when the console did not show PSTORE_ON between that line and
            getty's prompt."""
            down = con.wait_for(rf"{mark}|Linux version" if mark else r"Linux version", within)
            seen = time.monotonic()
            if not down.endswith("Linux version"):
                down += con.wait_for(r"Linux version", within)
            up = con.login(USER, PASSWORD)
            if PSTORE_ON not in up:
                said = re.findall(r"toweros-early: efi_pstore[^\n]*", up)
                raise Fail(step, f"no `{PSTORE_ON}` on the console before the login prompt: a panic of this boot would "
                           f"leave no record ({said[-1] if said else 'no line of efi_pstore at all'})", self.serial)
            must("while pgrep -f 'openrc default' > /dev/null; do sleep 1; done", RCIDLE_S)
            # zfs-import-hdd starts import-hdd in the background, by design: hdd, /mnt/hdd and hdd's services (samba,
            # nfs) are there, or are not to come, only once it has ended. Its name is in the forked child's command
            # line too, before its exec
            must("while pgrep -f import-hdd > /dev/null; do sleep 1; done", HDD_S)
            return down, seen

        def editor(path: str, line: str) -> None:
            """PATH: an EDITOR script that runs LINE on the file it is handed ($1)."""
            must(f"printf '%s\\n' '#!/bin/sh' {shlex.quote(line)} > {path} && chmod 755 {path}")

        def switched(cmd: str, rc: int, out: str) -> str:
            """The generation CMD, a tower-config switch, laid live (`<id2> → <gen>: …`), its switch left pending (no
            input: its exit code SWITCH_PENDING, its last line `pending: …`)."""
            if rc != SWITCH_PENDING:
                raise Fail(step, f"`{cmd}` exited {rc}, not {SWITCH_PENDING} (a switch left pending): {_last(out)}",
                           self.serial)
            m = re.search(rf"^{re.escape(id2)} → ({ID.pattern}): ", out, re.M)
            if not m:
                raise Fail(step, f"tower-config switch did not say `{id2} → <gen>: …`: {_last(out)}", self.serial)
            last = (out.splitlines() or [""])[-1]
            if not last.startswith("pending: "):
                raise Fail(step, f"tower-config switch did not leave {m[1]} pending: {last}", self.serial)
            return m[1]

        def dataset_mounted() -> str:
            """MODULE_DS's mount point in state-mounts, and every state dataset mounted where state-mounts says."""
            state_mounts = must("cat /usr/share/toweros/state-mounts")
            mp = mount_of(state_mounts, MODULE_DS)
            if mp is None:
                raise Fail(step, f"{MODULE_DS} is not in /usr/share/toweros/state-mounts: the {MODULE} module's "
                           "dataset is missing", self.serial)
            gone = unmounted(state_mounts, must("cat /proc/mounts"))
            if gone:
                raise Fail(step, f"state not mounted: {', '.join(gone)}", self.serial)
            return mp

        try:
            boot()
            ok(f"{id1} booted, root logged in on the serial console")
            step = "sshd"
            out = must("netstat -ltn")
            if not listens_22(out):
                raise Fail(step, f"nothing listens on :22: {_last(out)}", self.serial)
            ok("sshd listens on :22")
            step = "init"
            ls = must("ls /dev/disk/by-id/")
            nv, hd = by_id(ls, "nvme", NVME_SERIAL), by_id(ls, "ata", HDD_SERIAL)
            if not (nv and hd):
                raise Fail(step, f"no by-id name for {NVME_SERIAL} or {HDD_SERIAL}: {' '.join(ls.split())}",
                           self.serial)
            must(f"tower-init --yes --nvme /dev/disk/by-id/{nv} --hdd /dev/disk/by-id/{hd}", 300)
            ok("tower-init made nvme and hdd")
            con.send("reboot")
            step = "boot2"
            boot()
            pools = set(must("zpool list -H -o name").split())
            if not {"nvme", "hdd"} <= pools:
                raise Fail(step, f"zpool list shows {sorted(pools)}, not nvme and hdd", self.serial)
            gone = unmounted(must("cat /usr/share/toweros/state-mounts"), must("cat /proc/mounts"))
            if gone:
                raise Fail(step, f"state not mounted: {', '.join(gone)}", self.serial)
            ok("nvme and hdd imported, the state mounted")
            step = "layer"
            must(f". /usr/lib/toweros/lib.sh; . /usr/lib/toweros/gen.sh; gen_build {STICK}/toweros/{id1} "
                 f"{STICK}/site {id1} {GEN_SCRATCH}", 600)
            must(f"cmp {GEN_SCRATCH}/layer.cpio.zst {STICK}/gen/{id1}/layer.cpio.zst")
            must(f"rm -rf {GEN_SCRATCH}")
            ok("the host's layer is byte-equal to the build box's")
            step = "update"
            upd = by_id(ls, "ata", UPD_SERIAL)
            if not upd:
                raise Fail(step, f"no by-id name for {UPD_SERIAL}", self.serial)
            must(f"mkdir -p /mnt/tbupd && mount -t vfat -o ro /dev/disk/by-id/{upd} /mnt/tbupd")
            must(f"cp -r /mnt/tbupd/{id2} {HDDSRC}/ && umount /mnt/tbupd", 300)
            must(f"tower-update {id2}", 600)
            ok(f"tower-update installed {id2}")
            con.send("reboot")
            step = "bless"
            t_reboot = time.monotonic()
            boot()
            ok(f"{id2} booted")
            while True:
                rep = must("tower-health once", 120)
                running, trial, state = health(rep)
                if running != id2:
                    raise Fail(step, f"the running id is {running}, not {id2} (the trial did not boot)", self.serial)
                if trial and trial.startswith(id2 + "+") and state == "done":
                    ok(f"bless renamed {trial}: {id2} is blessed")
                    break
                if time.monotonic() - t_reboot > BLESS_S:
                    raise Fail(step, f"{id2} was not blessed within {BLESS_S // 60} minutes (boot_trial {trial} "
                               f"{state})", self.serial)
                must("sleep 30", 60)
            step = "switch-revert"
            editor(EDIT_KEY, f"sed -i '/^\\[user root\\]/a key = {TEST_KEY}' \"$1\"")
            must(f"EDITOR={EDIT_KEY} tower-config edit", 600)
            # its stdin the console: an Enter typed at once, before it can read one (a line typed ahead, which its drain
            # discards: no confirm), then the end of input at its prompt: left pending. Its own shell then reads the
            # guest's uptime, the window's start on the guest's clock (UPTIME_AFTER: no host round trip before it)
            switch = f"tower-config switch --confirm-within {SWITCH_WINDOW} < /dev/tty"
            rc, out = run(f"{switch}; {UPTIME_AFTER}", 900, typed_ahead=r"press Enter within")
            returned = time.monotonic()  # its window was armed before its last line: no reboot is due sooner
            out, up0 = uptime_after(out)
            genr = switched(switch, rc, out)
            # at once, well inside the window: the console prints the kernel's messages up to KERN_CRIT again (quiet's
            # level; the login's `dmesg -n 1` hid them), the timer's line among them
            must("dmesg -n 3")
            must(f"grep -F {shlex.quote(TEST_KEY)} /root/.ssh/authorized_keys")
            must("grep -qx 'PermitRootLogin prohibit-password' /etc/ssh/sshd_config")
            first = (must("tower-config status").splitlines() or [""])[0]
            if not first.startswith(f"{genr} base {id2} pending switch, live"):
                raise Fail(step, f"tower-config status does not show {genr} pending live first: {first}", self.serial)
            ok(f"{id2} → {genr} runs live, unconfirmed")
            # no input: the timer reboots the host once the window is out, gracefully (and the shutdown is done); the
            # window timed at its line, the timer's first act. The wait is long enough to see a timer minutes late
            down, seen = boot(BOOT_S + 120, mark=re.escape(f"toweros-config: switch {genr} not confirmed by "))
            if not graceful(down):
                raise Fail(step, "no graceful shutdown before the reboot: the serial console did not show "
                           f"{' then '.join(repr(s) for s in SHUTDOWN_SIGNS)} before Linux version (a reset, a panic, "
                           "a forced reboot or a shutdown that hung before reboot(2): not the timer's)", self.serial)
            if not timer_line(down, genr, id2):
                raise Fail(step, f"the console did not show the timer's line `toweros-config: switch {genr} not "
                           f"confirmed by …: rebooting into {id2}` before {SHUTDOWN_SIGNS[0]!r}: the reboot was not "
                           "the switch timer's", self.serial)
            stamp = timer_stamp(down, genr, id2)
            if up0 is not None and stamp is not None:
                waited, clock = stamp - up0, "the guest's clock"
            else:  # the old measure, said at once: a guest path that stopped reading shows in every run's output
                waited = seen - returned
                clock = "the host's clock: the guest's uptime or the line's timestamp did not read"
                say(f"{step}: the window is timed on the host's clock: the guest's uptime or the timer's line's "
                    "timestamp did not read")
            came = f"the timer's line came {waited:.1f} s after the switch returned ({clock})"
            line = f"`toweros-config: switch {genr} not confirmed by …`"
            if waited < SWITCH_WINDOW_S - SWITCH_SLACK_S:
                raise Fail(step, f"{came}, before its {SWITCH_WINDOW} window was out ({line} not sooner than "
                           f"{SWITCH_WINDOW_S - SWITCH_SLACK_S} s after it)", self.serial)
            if waited > SWITCH_WINDOW_S + SWITCH_LATE_S:
                raise Fail(step, f"{came}, past its {SWITCH_WINDOW} window: the host rebooted later than the switch's "
                           f"prompt promised ({line} no later than {SWITCH_WINDOW_S + SWITCH_LATE_S} s after it)",
                           self.serial)
            running, trial, state = health(must("tower-health once", 120))
            if running != id2:
                raise Fail(step, f"the running id is {running}, not {id2}: the timer's reboot did not boot {id2}",
                           self.serial)
            if trial != "none" and not (trial and trial.startswith(id2 + "+") and state == "done"):
                raise Fail(step, f"boot_trial is {trial} {state}: {id2} booted as a trial", self.serial)
            # the key gone: no line holds it, or no authorized_keys at all (the template gives root no key)
            ak = "/root/.ssh/authorized_keys"
            rc, out = run(f"test -e {ak} && grep -F {shlex.quote(TEST_KEY)} {ak}")
            if rc == 0:
                raise Fail(step, f"the key is still in root's authorized_keys after the timer's reboot into {id2}",
                           self.serial)
            if rc != 1:
                raise Fail(step, f"grep of root's authorized_keys exited {rc}: {_last(out)}", self.serial)
            must(f"{SW_LIBS}; sw_verify /etc/toweros/layer.manifest", 300)
            ok(f"the timer rebooted gracefully into {id2}, its line {waited:.1f} s after the switch returned "
               f"({clock}); its files as its layer manifest holds them")
            step = "switch-keep"
            editor(EDIT_MODULE, f"printf '\\n[module {MODULE}]\\naccount = {ACCOUNT_NAME}:{ACCOUNT_UID}\\n' >> \"$1\"")
            must(f"EDITOR={EDIT_MODULE} tower-config edit", 600)
            switch = "tower-config switch < /dev/null"
            gen = switched(switch, *run(switch, 900))
            out = must("tower-config confirm", 600)
            if not re.search(rf"^kept: next boot: {re.escape(gen)} \(trial\)$", out, re.M):
                raise Fail(step, f"tower-config confirm did not say `kept: next boot: {gen} (trial)`: {_last(out)}",
                           self.serial)
            # the live root as the switch laid it: every path of the live layer manifest, now the switch's (busybox's
            # mv -fT, cp -p and chown -h, and shadow's root fields, on a real system), the state paths aside
            must(f"{SW_LIBS}; sw_verify /etc/toweros/layer.manifest", 300)
            must(f"grep -F {shlex.quote(TEST_KEY)} /root/.ssh/authorized_keys")
            # the apply wrote /etc/shadow (the account's line is new), and root's hash survived it: a fresh console
            # login reads it (busybox's login refuses the password against a locked root:*:)
            must(f"grep -qE {shlex.quote(ACCOUNT_SHADOW)} /etc/shadow")
            con.send("exit")
            try:
                con.login(USER, PASSWORD, EXIT_LOGIN_S)
            except TimeoutError as e:
                raise Fail(step, f"the login prompt did not come back within {EXIT_LOGIN_S} s after `exit` (the "
                           f"shell did not exit): {e}", self.serial) from None
            except LoginRefused as e:
                raise Fail(step, f"{e}: the live write of /etc/shadow lost root's hash", self.serial) from None
            except LoginFailed as e:
                raise Fail(step, f"root's login after `exit` did not complete (the live write of /etc/shadow, an "
                           f"empty password field among its faults): {e}", self.serial) from None
            must(f"zfs list -H -o name {MODULE_DS}")
            dataset_mounted()
            must(f"rc-service {MODULE} status")
            st = must("tower-config status")
            if not re.search(rf"^{re.escape(gen)} base {re.escape(id2)} trial live$", st, re.M):
                raise Fail(step, f"tower-config status does not show `{gen} base {id2} trial live`: {_last(st, 5)}",
                           self.serial)
            ok(f"{id2} → {gen} kept: {MODULE} runs live, {MODULE_DS} mounted, /etc/shadow written ({ACCOUNT_NAME}) and "
               f"root logs in again, {gen} the next boot's trial")
            step = "kept-boot"
            con.send("reboot")
            boot()
            ok(f"{gen} booted")
            running, trial, state = health(must("tower-health once", 120))
            if running != gen:
                raise Fail(step, f"the running id is {running}, not {gen} (the trial did not boot)", self.serial)
            if (trial, state) != (f"{gen}+2-1.conf", "pending"):
                raise Fail(step, f"boot_trial is {trial} {state}, not {gen}+2-1.conf pending", self.serial)
            must(f"zfs list -H -o name {MODULE_DS}")
            mp = dataset_mounted()
            ok(f"{MODULE_DS} mounted at {mp}")
            must(f"grep -F {shlex.quote(TEST_KEY)} /root/.ssh/authorized_keys")
            ok(f"{gen} runs as a pending trial, with the new key in root's authorized_keys")
        except (TimeoutError, LoginFailed) as e:
            raise Fail(step, str(e), self.serial) from None
        except EOFError as e:
            raise Fail(step, f"{e}{self.qemu_said()}", self.serial) from None

    def qemu_said(self) -> str:
        """`: <QEMU's last stderr line>`, or nothing."""
        if self.scratch is None:
            return ""
        try:
            lines = (self.scratch / "qemu.log").read_text(errors="replace").strip().splitlines()
        except OSError:
            return ""
        return f": {lines[-1]}" if lines else ""

    # ------------------------------------------------------------ all of it
    def run(self) -> tuple[str, str]:
        id1, id2 = self.host_steps()
        self.guest(image_tag(self.root), id1, id2)
        return id1, id2

    def cleanup(self, passed_: bool) -> None:
        """The builds' entries in the shared input cache go, whether they passed, failed or were stopped (an entry
        named by an id the checkout may allocate later would stop that id's own build: build.py refuses an id whose
        entry is there, R188): every id a build's log named, and every build tag the clone has and the checkout lacks
        (build.py tags the id before it names it).
        The scratch dir goes after a pass unless --keep."""
        made = set(self.ids)
        theirs, ours = _build_tags(self.root), _build_tags(self.src) if self.src is not None else None
        if theirs is not None and ours is not None:  # either unreadable: the logged ids alone (never a checkout's)
            made |= ours - theirs
        for i in sorted(made):
            entry = self.root / "cache/inputs" / i
            if ID.fullmatch(i) and (entry.is_dir() or entry.is_symlink()):
                _rmtree(entry)
        if self.scratch is None:
            return
        if passed_ and not self.keep:
            _rmtree(self.scratch)
        else:
            say(f"scratch kept: {self.scratch} (remove it when done)")


def _rmtree(p: Path) -> None:
    def onexc(func, path, exc):  # a file made read-only by a build: make its dir writable and retry once
        try:
            os.chmod(os.path.dirname(path), 0o700)
            func(path)
        except OSError:
            pass

    shutil.rmtree(p, onexc=onexc)


def _build_tags(repo: Path) -> set[str] | None:
    """REPO's build tags (toweros-<date>.<n>), or None when git cannot list them."""
    if not (repo / ".git").exists():
        return None
    r = subprocess.run(["git", "-C", str(repo), "for-each-ref", "--format=%(refname:short)", "refs/tags/toweros-*"],
                       env=_env(), stdin=subprocess.DEVNULL, capture_output=True, text=True)
    return None if r.returncode else {t for t in r.stdout.split() if ID.fullmatch(t)}


def _sha256(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while b := f.read(1 << 20):
            h.update(b)
    return h.hexdigest()


def _last(text: str, n: int = 3) -> str:
    lines = [line for line in text.splitlines() if line.strip()]
    return " | ".join(lines[-n:]) if lines else "(no output)"


# ---------------------------------------------------------------- the CLI
def _parse(argv: list[str]) -> tuple[bool, str, bool] | None:
    """(keep, rev, check), None for help; Refused for a usage error."""
    keep, rev, chk = False, None, False
    for a in argv:
        if a in ("-h", "--help"):
            return None
        if a == "--keep" and not keep and not chk:
            keep = True
        elif a == "--check" and not chk and not keep:
            chk = True
        elif not a.startswith("-") and rev is None and a and "\n" not in a:
            rev = a
        else:
            raise Refused(USAGE)
    return keep, rev or "HEAD", chk


def _preflight(root: Path, rev: str) -> tuple[str, str, str]:
    """(the commit's full sha, the Docker client, the KVM device); Refused when one is missing."""
    kvm = os.environ.get("TB_KVM") or "/dev/kvm"
    if not os.path.exists(kvm):
        raise Refused(f"no KVM device {kvm} (TB_KVM): QEMU needs KVM")
    docker = os.environ.get("TB_DOCKER") or "docker"
    try:
        r = subprocess.run([docker, "info"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        r = None
    if r is None or r.returncode:
        raise Refused(f"no Docker ({docker} info failed; TB_DOCKER)")
    r = subprocess.run(["git", "-C", str(root), "rev-parse", "-q", "--verify", f"{rev}^{{commit}}"], env=_env(),
                       capture_output=True, text=True)
    if r.returncode:
        raise Refused(f"{rev}: not a commit in {root}")
    return r.stdout.strip(), docker, kvm


def _commit(root: Path, rev: str) -> str:
    r = subprocess.run(["git", "-C", str(root), "rev-parse", "-q", "--verify", f"{rev}^{{commit}}"], env=_env(),
                       capture_output=True, text=True)
    if r.returncode:
        raise Refused(f"{rev}: not a commit in {root}")
    return r.stdout.strip()


def _check_cmd(root: Path, rev: str) -> int:
    sha = _commit(root, rev)
    ok = check(root, sha)
    print(f"boot-test: {'a pass is recorded' if ok else 'no pass recorded'} for {sha[:12]} or its image inputs")
    return 0 if ok else 1


def main(argv: list[str], *, root=None) -> int:
    root = Path(root or ROOT)
    try:
        parsed = _parse(argv)
        if parsed is None:
            print(USAGE)
            return 0
        keep, rev, chk = parsed
        if chk:
            return _check_cmd(root, rev)
        sha, docker, kvm = _preflight(root, rev)
    except Refused as e:
        print(f"boot-test: {e}", file=sys.stderr)
        return 2

    def stop(signum, _frame):
        raise KeyboardInterrupt(signum)

    old = signal.signal(signal.SIGTERM, stop)
    bt = BootTest(root, sha, keep, docker, kvm)
    t0 = time.monotonic()
    ok = False
    try:
        id1, id2 = bt.run()
        rec = record_path(sha)
        rec.parent.mkdir(parents=True, exist_ok=True)
        tmp = rec.with_name(rec.name + ".tmp")
        utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        key = image_key(root, sha)
        tmp.write_text(f"PASS {sha} {utc} {id1} {id2} {time.monotonic() - t0:.0f}s" + (f" image={key}" if key else "") + "\n")
        os.replace(tmp, rec)
        ok = True
        say(f"PASS {sha[:12]}: {id1} and {id2} reproduced, {id1} booted, made its pools, installed {id2}, blessed it, "
            f"switched it live ({time.monotonic() - t0:.0f} s); record {rec}")
        return 0
    except Fail as e:
        say(f"FAIL at {e.step}: {e.why}")
        if e.log:
            say(f"read {e.log}")
        return 1
    except KeyboardInterrupt as e:
        signum = e.args[0] if e.args and isinstance(e.args[0], int) else signal.SIGINT
        say(f"interrupted (signal {signum})")
        return 128 + signum
    finally:
        signal.signal(signal.SIGTERM, old)
        bt.cleanup(ok)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
