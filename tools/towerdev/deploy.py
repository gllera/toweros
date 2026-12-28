"""tw deploy HOST ID [--reboot [--hibernate GUEST]… | --resume]: copy a build to the host and install it with
tower-update; with --reboot, then reboot the host into it and wait for its verdict (README section 6).

Usage:   tools/tw deploy HOST ID [--reboot [--hibernate GUEST]… | --resume]
         HOST  an ssh destination (root@192.0.2.10); ID  a build id (toweros-YYYYMMDD.N) whose base is
         out/ID/toweros/ID/ of this checkout.
Does:    1. checks here that ID's dir holds exactly the seven files tower-update takes and that `sha256sum -c
            SHA256SUMS` passes there;
         2. asks the host about DIR, /mnt/hdd/backups/toweros (where tower-update takes a build from), and DIR/ID: DIR
            must be a mounted zfs dataset, by tower-update's own rule (else refused: the hdd pool is not imported, and
            a copy would fill the RAM root); a DIR/ID that is this build's complete copy (the same SHA256SUMS, exactly
            the seven files, `sha256sum -c` passing) skips the copy, said so; any other DIR/ID is refused;
         3. otherwise copies in one ssh session: removes a leftover DIR/ID.tmp, unpacks a tar stream of the seven files
            into it, checks it with `sha256sum -c`, and renames it to DIR/ID, so a failure leaves no DIR/ID;
         4. the preflight's bootstrap (R194; preflight_bootstrap): on a host whose running base has no
            /usr/libexec/toweros/preflight, whose tower-update therefore runs none, runs the copied base's own there,
            unpacked from DIR/ID/rootfs.cpio.zst into a scratch dir under /var/tmp/toweros, removed after it; its lines
            printed, its refusal (2) the end, with nothing installed. A host whose base has one skips it: its
            tower-update runs the new base's (gen_build);
         5. runs `tower-update ID` on the host, its output passed through as it comes. Without --reboot it then prints
            one closing line: reboot the host to try the new generation (tower-reboot, or by hand on a base older than
            R195, which has none), and it never reboots;
         6. --reboot (R196): reads the host's boot id and clock, runs `tower-reboot` there (its lines passed through),
            then waits for the verdict of the boot that follows (wait_verdict) and, on `blessed`, runs the fork's hook
            AFTER_BLESS(HOST, ID, ROOT) (extension.py), ROOT this checkout, when local.py defines it. Each
            `--hibernate GUEST` (a libvirt domain name, any characters but a leading "-", repeatable, and only with
            --reboot: else the usage, exit 2) is passed to tower-reboot as it is, shell-quoted: a guest hibernated
            across the reboot instead of shut down (tower-reboot's header says what that costs it).
         --resume: steps 1 to 5 and tower-reboot skipped, nothing checked here: the wait and the hook alone, for a
         deploy whose process ended before its verdict (with the guest it ran in, say). A tower-reboot armed on the
         host is waited for from the boot it finds; else the boot it finds is judged at once (a pending trial waited
         for).
         A rerun after a refusal (the preflight's, tower-update's) skips the copy and runs the rest again.
The wait (wait_verdict): every TD_POLL_S s, one ssh session reads the host's boot id and `tower-reboot --status`, and
         on a boot other than the one tower-reboot was armed in, the booted generation's TOWEROS_ID and TOWEROS_BASE
         (/etc/toweros-manifest), tower-health's now, uptime_s, boot_trial and boot_entries, and which entry files of
         the stick boot base ID (/media/stick/loader/entries/*.conf, by entry_conf's `linux /toweros/ID/vmlinuz`). A
         session that fails is the reboot, never an error. While the armed boot runs: tower-reboot idle with a line
         that gives up (`not rebooting…`, `canceled …: not rebooting`, `the reboot did not happen…`) logged since the
         arming ends the wait: not rebooted. Any other boot is judged. Its TOWEROS_BASE not ID: not rebooted when an
         entry booting ID is untried (`<gen>+N.conf`, tries left and none done, whatever the generation's name: the
         host never booted ID's trial), else fell back (ID's entry `+0-N`, or none); neither while the stick's
         entries did not read (boot_entries `error`). ID's, with boot_trial `FILE done` or `none` and its counter-less
         entry TOWEROS_ID.conf among boot_entries: blessed (bless renamed the trial's entry so; one it failed is renamed
         +0 instead, which `done` alone does not tell). Else (pending, `?`, a manifest or report not read) it waits on:
         a failed trial reboots again, into the fallback, and the newest boot is judged. TD_TIMEOUT_S s on, the outcome
         is unknown, the last thing seen said.
Writes:  on the host, DIR/ID.tmp then DIR/ID (never DIR itself), the bootstrap's scratch dir, and what tower-update
         writes to the stick; with --reboot, what tower-reboot does. Nothing here, but what the hook does.
Exit:    0 installed (without --reboot), or blessed and the hook's 0 (or no hook); 2 refused with nothing written
         (usage, a bad id, TD_DEST, TD_ROOT, TD_POLL_S or TD_TIMEOUT_S, the local build missing or corrupt, DIR not a
         mounted zfs dataset, another DIR/ID on the host, the host not asked, the base's preflight run by the
         bootstrap, or tower-update's own 2, R186: it left the stick as it was), or, after the install, tower-reboot's
         refusal (its 2, or 127: the running base has none): installed, not rebooted, said; 1 failed after writing (the
         copy, the bootstrap that could not run, or tower-update's other codes: its own lines say why; ssh's own 255, a
         session that failed or dropped, is said so, as tower-update may have run to its end), tower-reboot's other
         codes, a boot id not read or either session timed out (60 s; installed; the reboot may come: --resume), and the
         wait's ends but blessed: fell back, not rebooted, the outcome unknown; or the hook's non-0, or its exception
         (the traceback's last line said); 130 interrupted before tower-update (nothing installed), while it ran (it
         goes on on the host), or in step 6, said by how far it got (nothing armed, tower-reboot running, the reboot
         armed and going on; in the hook, the base blessed). The form without --reboot exits as it did before R196, and
         reads neither knob of the wait.
Needs:   ssh and sha256sum here; awk, cmp, ls, sort, tr, rm, mkdir, tar, sha256sum, mv, mktemp, zstd, cpio and sh on
         the host (BusyBox has them, and a base has zstd); with --reboot or --resume cat, date, grep, sed, tower-health
         and tower-reboot (R195) there.
Env:     for tests, all: TD_SSH (ssh) the ssh program, run as `$TD_SSH HOST COMMAND`; TD_DEST
         (/mnt/hdd/backups/toweros) DIR, an absolute path of [A-Za-z0-9._/-] only (tower-update reads its fixed DIR);
         TD_ROOT (empty) the prefix of the host paths the bootstrap reads and writes, /usr/libexec/toweros/preflight
         and /var/tmp/toweros, and the wait reads, /proc/sys/kernel/random/boot_id, /etc/toweros-manifest and
         /media/stick/loader/entries, empty or such a path; TD_POLL_S (15) and TD_TIMEOUT_S (1800) the wait's poll and
         bound, whole seconds, read with --reboot or --resume alone.

Everything sent to the host's shell is built from the validated id, DIR, TD_ROOT and a boot id the host gave, held to a
boot id's form, and the guests' names, each through shlex.quote, alone.
"""

import datetime
import io
import os
import re
import shlex
import subprocess
import sys
import tarfile
import time
import traceback
from pathlib import Path

from towerdev import extension

ROOT = Path(__file__).resolve().parents[2]
ID = re.compile(r"toweros-[0-9]{8}\.[0-9]+")
DIR = re.compile(r"/[A-Za-z0-9._/-]*")
HOST = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._@:%\[\]-]*")  # never an option, never a space or a shell character
DEFAULT_DEST = "/mnt/hdd/backups/toweros"
FILES = ("SHA256SUMS", "cmdline", "intel-ucode.img", "manifest", "modloop.squashfs", "rootfs.cpio.zst", "vmlinuz")
USAGE = "usage: tw deploy HOST ID [--reboot [--hibernate GUEST]… | --resume]\n"
BOOT_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")  # /proc/sys/kernel/random/boot_id
GAVE_UP = re.compile(r"not rebooting|^the reboot did not happen")  # tower-reboot's log: its worker ended, no reboot
UNTRIED = re.compile(r"toweros-[0-9]{8}\.[0-9]+\+[1-9][0-9]*\.conf")  # an entry with tries left and none done
SSH_TIMEOUT_S = 60  # the boot id's read and tower-reboot's session, each
OLD_BASE = "a base without tower-reboot (older than R195): reboot it by hand"  # where a line says to run it there
# the host's answer about DIR and DIR/ID; stdin is this build's SHA256SUMS. DIR is a zfs mount point by tower-update's
# step 3 rule; "same" is this build's complete copy, by tower-update's step 4 listing and its `sha256sum -c`
PROBE = ("if ! awk -v s={dest} '$2 == s && $3 == \"zfs\" {{ f = 1 }} END {{ exit !f }}' /proc/self/mounts 2> /dev/null"
         "; then echo notzfs; elif [ ! -e {t} ]; then echo none; elif ! cmp -s - {t}/SHA256SUMS; then echo differ; "
         "elif [ \"$(ls -A {t} | LC_ALL=C sort | tr '\\n' ' ')\" = '{names} ' ] && "
         "(cd {t} && sha256sum -c SHA256SUMS > /dev/null 2>&1); then echo same; else echo partial; fi")
# the bootstrap's host side (R194): nothing when the running base has a preflight; else the copied base's runner, its
# checks and its manifest unpacked from {t}/rootfs.cpio.zst into a scratch dir (zstd's failure told by a marker, as
# gen.sh's _gen_unpack tells it, and what follows the cpio's trailer drained), the runner run on it, the dir removed.
# Exit: the runner's 0 or 2; 0 too for a base with no runner; 1 when it could not run
PREFLIGHT = """[ ! -e {r}/usr/libexec/toweros/preflight ] || exit 0
mkdir -p {r}/var/tmp/toweros && d=$(mktemp -d {r}/var/tmp/toweros/deploy-preflight.XXXXXX) || exit 1
: > "$d/.unzstd"
{{ zstd -dc {t}/rootfs.cpio.zst && rm -f "$d/.unzstd"; }} | (cd "$d" &&
	cpio -idm usr/libexec/toweros/preflight 'usr/share/toweros/preflight.d/*' etc/toweros-manifest 2> /dev/null
	c=$?; cat > /dev/null; exit $c)
if [ $? -ne 0 ] || [ -e "$d/.unzstd" ]; then
	rm -rf "$d"; echo "tw deploy: cannot unpack {t}/rootfs.cpio.zst" >&2; exit 1
fi
c=0
if [ -f "$d/usr/libexec/toweros/preflight" ]; then
	echo "the host's base has no preflight: running {id}'s (R194)"
	sh "$d/usr/libexec/toweros/preflight" --root "$d" < /dev/null
	c=$?
fi
rm -rf "$d"
exit $c
"""
# the wait (R196): the host's boot id and clock, read before tower-reboot is armed
BOOT = "cat {r}/proc/sys/kernel/random/boot_id && date -u +%s"
# one poll: the boot id and tower-reboot --status ("reboot " before each of its lines), then, on a boot other than {old}
# (a boot id, held to BOOT_ID's form, or - for none), the booted generation's ids, the tower-health lines a verdict
# reads, and each entry file of the stick that boots base {id} (its linux line, entry_conf's), a "boots_id FILE" line
POLL = """b=$(cat {r}/proc/sys/kernel/random/boot_id) || exit 1
echo "boot_id $b"
tower-reboot --status 2> /dev/null | sed 's/^/reboot /'
[ "$b" != {old} ] || exit 0
grep -E '^TOWEROS_(ID|BASE)=' {r}/etc/toweros-manifest
tower-health once 2> /dev/null | grep -E '^(now|uptime_s|boot_trial|boot_entries) '
for f in {r}/media/stick/loader/entries/*.conf; do
	grep -qxF 'linux /toweros/{id}/vmlinuz' "$f" 2> /dev/null && echo "boots_id ${{f##*/}}"
done
exit 0
"""


def refuse(msg):
    sys.stderr.write("tw deploy: %s\n" % msg)
    return 2


def ssh(host, command, stdin=subprocess.DEVNULL, capture=False, capture_err=False, timeout=None):
    """`$TD_SSH HOST COMMAND` with stdin (bytes or DEVNULL); returns the CompletedProcess (stdout when capture, stderr
    when capture_err); TIMEOUT s on, killed: subprocess.TimeoutExpired."""
    argv = [os.environ.get("TD_SSH") or "ssh", host, command]
    out, err = subprocess.PIPE if capture else None, subprocess.PIPE if capture_err else None
    if isinstance(stdin, bytes):
        return subprocess.run(argv, input=stdin, stdout=out, stderr=err, timeout=timeout)
    return subprocess.run(argv, stdin=stdin, stdout=out, stderr=err, timeout=timeout)


def preflight_bootstrap(host, bid, target, hroot):
    """Step 4 (R194): the copied base's preflight, run on a host whose running base has none; its lines (stdout, then
    stderr) printed here. None to go on; else the exit code (2 refused, 1 it could not run), said."""
    r = ssh(host, PREFLIGHT.format(r=hroot, t=target, id=bid), capture=True, capture_err=True)
    sys.stdout.write(r.stdout.decode(errors="replace"))
    sys.stdout.flush()
    sys.stderr.write(r.stderr.decode(errors="replace"))
    if r.returncode == 0:
        return None
    if r.returncode == 2:
        sys.stderr.write("tw deploy: %s's preflight refused %s (rc 2): nothing installed; fix what it said, then rerun "
                         "tw deploy (the copy is kept, and the rerun skips it)\n" % (bid, host))
        return 2
    sys.stderr.write("tw deploy: %s's preflight could not run on %s (%s %d): nothing installed; rerun tw deploy "
                     "(the copy is kept, and the rerun skips it)\n"
                     % (bid, host, "ssh exit" if r.returncode == 255 else "rc", r.returncode))
    return 1


def utc(t):
    """A time tower-reboot writes (date -u +%FT%TZ) in epoch seconds; None for anything else."""
    try:
        return datetime.datetime.strptime(t, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.UTC).timestamp()
    except ValueError:
        return None


def poll(host, bid, hroot, old, timeout):
    """One poll of the wait: {boot_id, TOWEROS_ID, TOWEROS_BASE, now, uptime_s, boot_trial, boot_entries: str,
    reboot: tower-reboot --status's lines, boots_id: the stick's entry files that boot base BID}, or None when the host
    did not answer (a session that failed or timed out, or no boot id)."""
    try:
        r = ssh(host, POLL.format(r=hroot, old=old or "-", id=bid), capture=True, capture_err=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None
    st = {"reboot": [], "boots_id": []}
    for line in r.stdout.decode(errors="replace").splitlines() if r.returncode == 0 else ():
        if line.startswith(("reboot ", "boots_id ")):
            k, _, v = line.partition(" ")
            st[k].append(v)
        elif line.startswith(("TOWEROS_ID=", "TOWEROS_BASE=")):
            k, _, v = line.partition("=")
            st.setdefault(k, v.strip())
        else:
            k, _, v = line.partition(" ")
            st.setdefault(k, v.strip())
    return st if BOOT_ID.fullmatch(st.get("boot_id", "")) else None


def gave_up(status, since):
    """tower-reboot --status's lines STATUS: idle, the messages of its log lines that give up logged at SINCE (epoch
    seconds) or later, less a leading "not rebooting: "; [] when it is armed, or for none."""
    if since is None or status[:1] != ["idle"]:
        return []
    out = []
    for line in status[1:]:
        t, _, msg = line.partition(" ")
        if (utc(t) or -1) >= since and GAVE_UP.search(msg):
            out.append(msg.removeprefix("not rebooting: "))
    return out


def judge(st, bid):
    """A boot other than the armed one, by its poll ST: ("blessed" | "fell-back BASE" | "not-rebooted WHY" | None to
    wait on, what it is)."""
    base = st.get("TOWEROS_BASE") or st.get("TOWEROS_ID")
    gen = st.get("TOWEROS_ID") or base
    if not base:
        return None, "booted, its manifest not read"
    if base != bid:
        # ID's trial untried (an entry booting base ID with tries left and none done, whatever its generation's name:
        # gen_mint may mint another) is no fallback: the host has not booted it. A fallback needs the stick read
        seen = "booted %s on %s" % (gen, base)
        if st.get("boot_entries", "error") == "error":
            return None, seen + ", its stick's entries not read"
        untried = [f for f in st["boots_id"] if UNTRIED.fullmatch(f)]
        if untried:
            return "not-rebooted %s's trial is installed and untried (%s); the host runs %s on %s" % (
                bid, " ".join(untried), gen, base), seen
        return "fell-back " + base, seen
    trial = st.get("boot_trial", "?").split()
    seen = "booted %s on %s: boot_trial %s" % (gen, bid, " ".join(trial) or "?")
    # blessed: bless renamed the counted entry to the counter-less one (a failed trial's is renamed +0: done all the
    # same); none, an uncounted boot, is ID blessed only with that entry (else an unrenamed trial bless still judges)
    if (trial == ["none"] or trial[1:] == ["done"]) and gen + ".conf" in st.get("boot_entries", "").split():
        return "blessed", seen
    return None, seen


def wait_verdict(host, bid, hroot="", old=None, since=None, timeout_s=1800, poll_s=15):
    """The wait (the header's rules): "blessed", "fell-back BASE", "not-rebooted LINE[; LINE…]" or "unknown SEEN", the
    last thing seen. OLD the boot id tower-reboot was armed in and SINCE the host's clock then (epoch seconds), or None
    (--resume): then a tower-reboot found armed sets both (its arming's time), and else the boot found is judged at
    once, a boot of another base found not rebooted when tower-reboot gave up since that boot began (its lines said).
    Each new state is printed."""
    start = time.monotonic()
    end = start + timeout_s
    last = None
    while True:
        st = poll(host, bid, hroot, old, max(5, min(90, end - time.monotonic())))
        verdict = None
        if st is None:
            seen = "no answer (rebooting)"
        else:
            status = st["reboot"] or ["idle"]
            a = status[0].split()
            if old is None and len(a) == 4 and a[0] == "armed":
                old, since = st["boot_id"], utc(a[3])
            if st["boot_id"] == old:
                lines = gave_up(status, since)
                if lines:
                    return "not-rebooted " + "; ".join(lines)
                seen = "not rebooted yet: tower-reboot %s%s" % (
                    status[0], "; its log: %s" % status[-1].partition(" ")[2] if len(status) > 1 else "")
            else:
                verdict, seen = judge(st, bid)
                if verdict and verdict.split()[0] in ("fell-back", "not-rebooted") and old is None \
                        and st.get("now", "").isdigit() and st.get("uptime_s", "").isdigit():
                    lines = gave_up(status, int(st["now"]) - int(st["uptime_s"]))
                    if lines:
                        verdict = "not-rebooted " + "; ".join(lines)
        if seen != last:
            print("%s (+%d s): %s" % (host, time.monotonic() - start, seen), flush=True)
            last = seen
        if verdict:
            return verdict
        if time.monotonic() >= end:
            return "unknown " + seen
        time.sleep(min(poll_s, max(0, end - time.monotonic())))


def after_bless(host, bid, root):
    """The fork's AFTER_BLESS(HOST, ID, ROOT), when local.py defines it: 0 none or its 0; else 1, said (its exception
    as the traceback's last line); 130 interrupted."""
    hook = extension.attr("AFTER_BLESS", None)
    if hook is None:
        return 0
    print("running the fork's AFTER_BLESS", flush=True)
    try:
        rc = hook(host, bid, root)
    except KeyboardInterrupt:
        sys.stderr.write("\ntw deploy: interrupted in AFTER_BLESS: %s is blessed on %s; the hook did not finish\n"
                         % (bid, host))
        return 130
    except (Exception, SystemExit) as e:
        sys.stderr.write("tw deploy: AFTER_BLESS failed: %s (%s is blessed on %s)\n"
                         % (traceback.format_exception_only(e)[-1].strip(), bid, host))
        return 1
    if rc != 0:
        sys.stderr.write("tw deploy: AFTER_BLESS returned %r (%s is blessed on %s)\n" % (rc, bid, host))
        return 1
    return 0


def rb_cmd(hibernate):
    """The tower-reboot command line that arms the reboot: each guest to hibernate shell-quoted."""
    return "tower-reboot" + "".join(" --hibernate " + shlex.quote(g) for g in hibernate)


def verdict_end(host, bid, root, verdict, timeout_s, hibernate=()):
    """The wait's verdict said, then the hook on a bless: the exit code."""
    kind, _, what = verdict.partition(" ")
    resume = "tw deploy %s %s --resume" % (host, bid)
    if kind == "blessed":
        print("%s blessed on %s" % (bid, host), flush=True)
        return after_bless(host, bid, root)
    if kind == "fell-back":
        sys.stderr.write("tw deploy: %s fell back to %s: %s's trial was not blessed (its verdict is in "
                         "/var/log/toweros/bless.log there)\n" % (host, what, bid))
    elif kind == "not-rebooted":
        sys.stderr.write("tw deploy: not rebooted: %s\ntw deploy: %s is installed on %s, its trial pending for the "
                         "next reboot: ssh %s %s (once nothing holds the reboot; %s), then %s waits for its "
                         "verdict\n" % (what, bid, host, host, shlex.quote(rb_cmd(hibernate)), OLD_BASE, resume))
    else:
        sys.stderr.write("tw deploy: outcome unknown after %d s, the last seen: %s; %s waits again\n"
                         % (timeout_s, what, resume))
    return 1


def reboot_and_wait(host, bid, hroot, root, timeout_s, poll_s, hibernate=()):
    """Step 6: the boot id and clock, tower-reboot, the wait, the verdict and the hook: the exit code. An interrupt is
    130, said by how far it got: nothing armed, tower-reboot running, or armed (the reboot goes on)."""
    resume = "tw deploy %s %s --resume" % (host, bid)
    stage = "read"
    try:
        try:
            r = ssh(host, BOOT.format(r=hroot), capture=True, capture_err=True, timeout=SSH_TIMEOUT_S)
            got = r.stdout.decode(errors="replace").split() if r.returncode == 0 else []
            how = "ssh exit %d" % r.returncode
        except subprocess.TimeoutExpired:
            got, how = [], "timed out"
        if len(got) != 2 or not BOOT_ID.fullmatch(got[0]) or not got[1].isdigit():
            sys.stderr.write("tw deploy: cannot read %s's boot id (%s): %s is installed, not rebooted; ssh %s "
                             "%s, then %s waits for its verdict\n"
                             % (host, how, bid, host, shlex.quote(rb_cmd(hibernate)), resume))
            return 1
        stage = "arming"
        try:
            cmd = rb_cmd(hibernate)
            r = ssh(host, cmd, capture=True, capture_err=True, timeout=SSH_TIMEOUT_S)  # returns within
            sys.stdout.write(r.stdout.decode(errors="replace"))  # seconds: its lines said after it
            sys.stdout.flush()
            sys.stderr.write(r.stderr.decode(errors="replace"))
            rc, how = r.returncode, "%s %d" % ("ssh exit" if r.returncode == 255 else "rc", r.returncode)
        except subprocess.TimeoutExpired:
            rc, how = None, "timed out"
        if rc in (2, 127):
            if rc == 2:
                why = "tower-reboot refused on %s (rc 2, its line above says why)" % host
                then = "deal with that, then ssh %s %s" % (host, shlex.quote(rb_cmd(hibernate)))
            else:
                why = "the running base of %s has no tower-reboot (it predates R195)" % host
                then = "reboot the host by hand (its guests without autostart shut down first)"
            sys.stderr.write("tw deploy: %s: %s is installed, not rebooted, its trial pending; %s, then %s waits for "
                             "its verdict\n" % (why, bid, then, resume))
            return 2
        if rc != 0:
            sys.stderr.write("tw deploy: tower-reboot on %s did not confirm its arming (%s): it may reboot the host "
                             "all the same (tower-reboot --status there says); %s waits for its verdict\n"
                             % (host, how, resume))
            return 1
        stage = "armed"
        print("waiting for %s to reboot into %s and bless it (at most %d s)" % (host, bid, timeout_s), flush=True)
        verdict = wait_verdict(host, bid, hroot, got[0], int(got[1]), timeout_s, poll_s)
    except KeyboardInterrupt:
        sys.stderr.write("\ntw deploy: interrupted: %s is installed on %s, its trial pending; %s\n" % (bid, host, {
            "read": "nothing was armed: ssh %s %s, then %s waits for its verdict" % (host, shlex.quote(rb_cmd(hibernate)),
                                                                                resume),
            "arming": "tower-reboot was running there: tower-reboot --status says whether it armed; %s waits for "
                      "its verdict" % resume,
            "armed": "the reboot tower-reboot armed goes on without this session; %s waits for its verdict" % resume,
        }[stage]))
        return 130
    return verdict_end(host, bid, root, verdict, timeout_s, hibernate)


def tar_stream(base):
    """The seven files as a ustar stream, owner root, the mode a plain file has."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for name in FILES:
            ti = t.gettarinfo(str(base / name), arcname=name)
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = ""
            ti.mode = 0o644
            ti.mtime = 0
            with open(base / name, "rb") as f:
                t.addfile(ti, f)
    return buf.getvalue()


def main(argv, *, root=None):
    root = Path(root) if root else ROOT
    dest = os.environ.get("TD_DEST") or DEFAULT_DEST
    hroot = os.environ.get("TD_ROOT") or ""
    flags, hibernate, rest, i = [], [], [], 0
    while i < len(argv):
        if argv[i] == "--hibernate":  # its guest is the next word: never empty, never an option
            if i + 1 >= len(argv) or not argv[i + 1] or argv[i + 1].startswith("-"):
                sys.stderr.write(USAGE)
                return 2
            hibernate.append(argv[i + 1])
            i += 1
        elif argv[i] in ("--reboot", "--resume"):
            flags.append(argv[i])
        else:
            rest.append(argv[i])
        i += 1
    argv = rest
    if len(argv) != 2 or argv[0].startswith("-") or len(flags) > 1 or (hibernate and flags != ["--reboot"]):
        sys.stderr.write(USAGE)
        return 2
    host, bid = argv
    knobs = {}
    for k, default in (("TD_POLL_S", "15"), ("TD_TIMEOUT_S", "1800")) if flags else ():  # the wait's: read with it
        v = os.environ.get(k) or default
        if not re.fullmatch(r"[0-9]+", v):
            return refuse("%s must be whole seconds: %s" % (k, v))
        knobs[k] = int(v)
    if not ID.fullmatch(bid):
        return refuse("not a build id (toweros-YYYYMMDD.N): %s" % bid)
    if not DIR.fullmatch(dest) or ".." in dest.split("/"):
        return refuse("TD_DEST must be an absolute path of [A-Za-z0-9._/-]: %s" % dest)
    if hroot and (not DIR.fullmatch(hroot) or ".." in hroot.split("/")):
        return refuse("TD_ROOT must be empty or an absolute path of [A-Za-z0-9._/-]: %s" % hroot)
    if not HOST.fullmatch(host):
        return refuse("not an ssh destination: %s" % host)
    dest = dest.rstrip("/") or "/"
    hroot = hroot.rstrip("/")
    if flags == ["--resume"]:
        print("waiting for %s's verdict on %s (at most %d s)" % (host, bid, knobs["TD_TIMEOUT_S"]), flush=True)
        try:
            verdict = wait_verdict(host, bid, hroot, None, None, knobs["TD_TIMEOUT_S"], knobs["TD_POLL_S"])
        except KeyboardInterrupt:
            sys.stderr.write("\ntw deploy: interrupted; tw deploy %s %s --resume waits again\n" % (host, bid))
            return 130
        return verdict_end(host, bid, root, verdict, knobs["TD_TIMEOUT_S"])
    base = root / "out" / bid / "toweros" / bid
    if not base.is_dir():
        return refuse("no build %s here (%s)" % (bid, base))
    have = sorted(os.listdir(base))
    if have != sorted(FILES):
        return refuse("%s holds %s, not exactly the seven files tower-update takes (%s)"
                      % (base, " ".join(have), " ".join(FILES)))
    try:
        if subprocess.run(["sha256sum", "-c", "SHA256SUMS"], cwd=base, stdout=subprocess.DEVNULL,
                          stderr=subprocess.PIPE).returncode != 0:
            return refuse("%s does not pass sha256sum -c SHA256SUMS" % base)

        sums = (base / "SHA256SUMS").read_bytes()
        target = "%s/%s" % (dest, bid)
        tmp = target + ".tmp"
        r = ssh(host, PROBE.format(dest=dest, t=target, names=" ".join(sorted(FILES))), sums, capture=True)
        rc, state = r.returncode, r.stdout.decode(errors="replace").strip() if r.returncode == 0 else ""
        if state not in ("notzfs", "same", "differ", "partial", "none"):
            return refuse("could not ask %s about %s (ssh exit %d)" % (host, target, rc))
        if state == "notzfs":
            return refuse("%s on %s is not a mounted zfs dataset (is the hdd pool imported?): nothing copied"
                          % (dest, host))
        if state == "differ":
            return refuse("%s on %s differs from this build: remove it there first, or deploy another id"
                          % (target, host))
        if state == "partial":
            return refuse("%s on %s has this build's SHA256SUMS but is not this build's complete copy (an interrupted "
                          "copy?): remove it there first" % (target, host))
        if state == "same":
            print("%s on %s is this build's complete copy: skipping the copy" % (target, host), flush=True)
        else:
            copy = ("set -e; rm -rf %s; mkdir %s; "
                    "if tar -xf - -C %s && (cd %s && sha256sum -c SHA256SUMS >/dev/null) && mv %s %s; "
                    "then :; else rm -rf %s; exit 1; fi" % (tmp, tmp, tmp, tmp, tmp, target, tmp))
            r = ssh(host, copy, tar_stream(base))
            if r.returncode != 0:
                sys.stderr.write("tw deploy: the copy to %s failed (ssh exit %d); %s was not made\n"
                                 % (host, r.returncode, target))
                return 1
            print("copied %s to %s:%s" % (bid, host, target), flush=True)

        rc = preflight_bootstrap(host, bid, target, hroot)
        if rc is not None:
            return rc
    except KeyboardInterrupt:
        sys.stderr.write("\ntw deploy: interrupted: nothing installed on %s; rerun tw deploy (it replaces a half-made "
                         "copy)\n" % host)
        return 130
    try:
        rc = ssh(host, "tower-update %s" % bid).returncode
    except KeyboardInterrupt:
        sys.stderr.write("\ntw deploy: interrupted: tower-update %s goes on on %s without this session; rerun tw "
                         "deploy to see how it ended\n" % (bid, host))
        return 130
    if rc == 255:
        sys.stderr.write("tw deploy: the ssh session to %s failed or dropped (ssh exit 255): tower-update %s may have "
                         "run to its end there; rerun tw deploy to see (the copy is kept, and the rerun skips it)\n"
                         % (host, bid))
        return 1
    if rc == 2:
        sys.stderr.write("tw deploy: tower-update %s refused on %s (rc 2, nothing written to the stick): fix what it "
                         "said, then rerun tw deploy (the copy is kept, and the rerun skips it)\n" % (bid, host))
        return 2
    if rc != 0:
        sys.stderr.write("tw deploy: tower-update %s failed on %s (rc %d): fix what it said, then rerun tw "
                         "deploy (the copy is kept, and the rerun skips it)\n" % (bid, host, rc))
        return 1
    if flags != ["--reboot"]:
        print("installed %s on %s: reboot the host to try it: ssh %s tower-reboot, then tw deploy %s %s --resume waits "
              "for its verdict (tw deploy --reboot does both after the install; %s)"
              % (bid, host, host, host, bid, OLD_BASE))
        return 0
    return reboot_and_wait(host, bid, hroot, root, knobs["TD_TIMEOUT_S"], knobs["TD_POLL_S"], hibernate)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
