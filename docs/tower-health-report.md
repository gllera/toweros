# tower-health report format v1 (+ towerOS lines)

The canonical spec of what `/usr/local/bin/tower-health` prints (design §3.14, R32). The script is
`rootfs/usr/local/bin/tower-health`; its suite is `tests/tower-health.test.sh` with fixtures under
`tests/fixtures/tower-health/`. The consumer is a monitoring host outside this repo: it runs the report over ssh,
judges it with rules of its own (design §3.14 lists one such monitor's) and holds a contract test that reads this
repo's goldens (below).

## Invocation

- **Forced command** of the monitor's key, a `[user root] key` line of the site's `system.conf`:
  `from="192.0.2.40",restrict,command="/usr/local/bin/tower-health" ssh-ed25519 AAAA... monitor`.
- **Mode** = `${SSH_ORIGINAL_COMMAND:-${1:-once}}`:
  - `once`: one report, SMART read now, exit 0;
  - `stream`: one report every `TH_INTERVAL` s (60). SMART is re-read every `TH_SMART_EVERY` s (1800) and
    cached in between. A disk that errors is retried once, in the next block. The loop ends when stdout goes
    away;
  - anything else: `tower-health 1` / `error unknown-mode` / `end`, exit 2. The mode is only compared, never
    evaluated.
- **Shell.** Strictly POSIX sh. It runs under busybox ash with busybox tools (towerOS); its suite also runs it
  under `bash --posix` and dash. It does not source `lib.sh`.
- **Read-only.** It writes no file and never wakes a disk (`smartctl -n standby`). Every external probe has a
  hard `timeout`. A failed probe becomes a fact line instead of cutting the report short.

## Format

Line-oriented, one fact per line, fields separated by single spaces. No value contains a blank (blanks
become `_`), and a value that could not be read is `?`. The one exception is `vm_backup`'s source, a ZFS name that
may hold blanks (`nvme/vms/guest a/disk0`): it is the rest of its line, kept as it is, so that line can never gain
a trailing field. Consumers ignore unknown keys. A line whose key is `error` makes the consumer reject the whole report,
so no fact line ever starts with `error`.

```
tower-health 1
now <epoch seconds, the host's clock>
host <hostname>
os toweros <TOWEROS_ID from /etc/toweros-manifest> | os unknown
boot_id <contents of /proc/sys/kernel/random/boot_id>
uptime_s <integer seconds from /proc/uptime>
mem_total_kb <MemTotal>
mem_avail_kb <MemAvailable>
oom_kill <from /proc/vmstat>
mce_lines <count of dmesg lines matching -iE 'mce:|machine check'> | mce_lines error
zpool_x healthy | nopools | unhealthy <pool> [<pool>...] | error      (or: zpool_list_error rc=N)
pool <name> <health> <used_bytes> <avail_bytes> <checkpoint>         (one per imported pool; zfs_get_error <pool> rc=N
                                                                      before it when used/avail are '?')
… the towerOS lines (next section), only on towerOS …
smart <id> <class> <at_epoch> <state> [k=v ...]                      (one per disk)
end
```

- `pool`: health and checkpoint (`-` or bytes) from `zpool list -Hp -o name,health,checkpoint`; used/avail
  from `zfs get -Hp -o property,value used,available <pool>`.
- `smart`:
  - `<id>` is the `/dev/disk/by-id` basename, `ata-*` or `nvme-*`. Partitions, `nvme-eui.*`, `nvme-nvme.*`,
    `usb-*` and `wwn-*` are excluded, and names are de-duplicated by link target (the first name wins).
  - `<class>` is `ata` or `nvme`.
  - `<at_epoch>` is when this disk was read.
  - `<state>` is one of:
    - `ok`, followed by k=v;
    - `standby` (smartctl exit 2 + STANDBY/SLEEP);
    - `error rc=<exit code>`.
  - ata k=v: `health temp realloc pending offline_unc selftest`. temp is raw 194, else raw 190.
  - nvme k=v: `health temp media_err crit_warn spare spare_thresh used_pct selftest`.
  - `selftest` is one of `none ok fail running unknown`.

## towerOS lines (design §3.14)

These lines are emitted only when `/etc/toweros-manifest` is readable, the same condition as `os toweros`. They
come after the `pool` lines and before the `smart` lines. Without the manifest the report says `os unknown` and has
none of them (`expected/once-nomanifest.report`).

```
toweros_built <epoch of TOWEROS_BUILD_DATE> | ?
toweros_inputs <epoch of TOWEROS_INPUTS_DATE> | ?
boot_selected <LoaderEntrySelected> | none | ?
boot_trial <basename of LoaderBootCountPath> pending|done|?  |  boot_trial none  |  boot_trial ?
boot_entries <versioned entry files, newest first, space-separated> | none | error
loader_vars <present among LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout LoaderEntryOneShot> | none | ?
cmdline_flags <toweros.* words of /proc/cmdline, in cmdline order> | none | ?
early ok | <reason> | ?
last_shutdown clean | unclean | unknown | none | ?
pstore_records <count of entries in /sys/fs/pstore> | ?
watchdog watchdog0 <state> nowayout=<0|1|?> timeout=<s|?> daemon=<0|1> identity=<identity|?> | watchdog none
stick_check <epoch> ok|fail <n-versions> | none
vm_backup <epoch> ok|fail <source>   (one per source)  |  vm_backup none
```

| Line | Source and rules |
|---|---|
| `toweros_built`, `toweros_inputs` | The manifest's first `TOWEROS_BUILD_DATE=` / `TOWEROS_INPUTS_DATE=` line, with optional quotes stripped. The value must be exactly `YYYY-MM-DDTHH:MM:SSZ` (UTC) and is converted by arithmetic, not by `date -d` (busybox and GNU parse differently). Anything else gives `?`. With `--inputs-from`, inputs < built (the monitor ages the inputs date, R31) |
| `boot_selected` | efivar `LoaderEntrySelected-<sd-boot GUID>`: 4 attribute bytes, then UTF-16LE with the NULs dropped (`<id>.conf`, lower-case). `none` = the variable is absent (not started by sd-boot). `?` = present but unreadable, or efivarfs is not mounted (see *Mounted* below) |
| `boot_trial` | efivar `LoaderBootCountPath` (`\loader\entries\<file>`): its basename, then `pending` while `$stick/loader/entries/<file>` still exists, `done` once it is gone (bless renamed it; the variable lasts the whole boot), `?` when the stick listing failed. `boot_trial none` = absent (not a counted boot); `boot_trial ?` = unreadable, or efivarfs not mounted |
| `boot_entries` | One `timeout 10 ls -1 $stick/loader/entries`, which also serves `boot_trial`. It keeps the names matching `^toweros-[0-9]{8}\.[0-9]+(\+[0-9]+(-[0-9]+)?)?\.conf$`, ordered as lib.sh's `entries_list` (date, then N numerically, newest first; counter-less before counted for one id; the suite cross-checks it). `none` = no versioned entry; `error` = the dir is missing (stick not mounted) or the listing failed or timed out |
| `loader_vars` | Which of the four efivars exist, in that fixed order. `?` = efivarfs not mounted. A pin may be bless's own: `LoaderEntryDefault` on the fallback when a twin refused a failed trial's rename (R178), until the stick is repaired and an install clears it, or that trial, picked in sd-boot's menu, passes and bless clears it |
| `cmdline_flags` | Every word of `/proc/cmdline` that starts with `toweros.`. `?` = unreadable |
| `early` | First line of `/run/toweros/early`, as one field. `?` = absent (toweros-early never finished) |
| `last_shutdown` | `/run/toweros/last-shutdown` (tower-state). `none` = absent (noimport, or tower-state did not run). `?` = any other content |
| `pstore_records` | `ls -A /sys/fs/pstore` count. `?` = pstore not mounted there (see *Mounted* below) or not readable |
| `watchdog` | `/sys/class/watchdog/watchdog0/{state,nowayout,timeout,identity}` (`CONFIG_WATCHDOG_SYSFS=y`); `identity` is the driver's `watchdog_info.identity` as one field (blanks → `_`): softdog's is `Software_Watchdog` (design R124: the armed device; a PCH TCO locked by its firmware, `iTCO_wdt`, may never reset, design §3.4). `daemon=1` when `/run/watchdog.pid` names a pid whose `/proc/<pid>/comm` is `watchdog`. `watchdog none` = no watchdog0 (softdog never registered). It never reads dmesg for watchdog lines (boot §7) |
| `stick_check` | The newest valid line (see *Newest* below; on a tie the later file wins) of `/var/log/toweros/stick-check` and `/run/toweros/stick-check`, minus its detail. A valid line is `<digits> ok\|fail <digits> …`. `none` = no valid line in either file |
| `vm_backup` | One line per source of `/var/log/toweros/vm-backup` and `/run/toweros/vm-backup` (R164), in the order the sources first appear (the files in that order): its newest valid line (see *Newest* below; on a tie the later line wins), as epoch, outcome and source, the source last. A valid line is `<digits> ok\|fail <source> bk-<8 digits>-<6 digits> …`: the source is every field from the third up to the first `bk-` stamp field after it, joined by single spaces. `none` (one line) = no valid line in either file. Only the result files are read: never a `zfs list` of the replicas, which are on hdd, whose disks spin down |

Test hooks (defaults in brackets): `TH_PROC` [/proc], `TH_BYID` [/dev/disk/by-id], `TH_ETC` [/etc], `TH_EFIVARS`
[/sys/firmware/efi/efivars], `TH_STICK` [/media/stick], `TH_SYS` [/sys], `TH_RUN` [/run], `TH_VARLOG` [/var/log];
`TH_INTERVAL`, `TH_SMART_EVERY`. Every command goes through `PATH`.

**Mounted.** `/sys/firmware/efi/efivars` and `/sys/fs/pstore` are sysfs mount points: with efivarfs or pstore not
mounted they are still there, as empty dirs, which would read as "no variables" (`boot_selected none`, `boot_trial
none`, `loader_vars none`: no trial, no pins) and "no records" for ever. So both are read only when the last mount on
that exact path in `$TH_PROC/mounts` has fstype `efivarfs` / `pstore`; otherwise (including no readable mount table)
the lines are `?`.

**Newest (R203).** The newest line of a result file (`stick_check`, and per source `vm_backup`) is the one with the
greatest epoch that is not later than the host's clock at that moment. A later one was written while the clock was
ahead: by its epoch alone it would hide every result after it, a `fail` too, until its date came. Only when every valid
line (of that source) is in the future does the greatest epoch win as it is: so a boot whose clock is years behind until
NTP sets it still reports its last results, not `none`, and the consumer sees an epoch later than `now`, as it always
could. A clock behind by less, with some lines already in its past, shows the newest of those until it is set.

**Bounds.** Efivarfs, sysfs, `/run` and `/proc` reads are memory-backed. The one read that can touch the USB stick
(the entries listing) runs under `timeout 10`. A stick stuck in D-state can still delay that read until the SCSI
error handler gives up, because a signal cannot interrupt it. The consumer then sees a stale report, not a wrong
fact.

## tower-stick-check result file

`/usr/local/sbin/tower-stick-check` (cron `0 4 1 * *`; design §3.14, R36) appends one line per run:

```
<epoch> ok <n-versions> <id>...                         all checks passed; the ids re-read
<epoch> fail <n-versions> <fault>...                    one token per fault
```

Fault tokens:
- `<id>`: that version dir failed `cold_verify`;
- `gen:<id>`: that generation dir (`gen/<id>/`) failed `cold_verify`;
- `lock`: the stick lock cannot be taken (its file cannot be opened, or flock fails), so the entries are read
  unlocked; named once, however many of the lock's call sites meet it;
- `bootx64`;
- `loader.conf`;
- `random-seed`;
- `entry:<file>`: a line differs from `entry_conf`, the options are wrong, or the version dir is missing;
- `dup:<id>`: more than one entry file for the id;
- `twin:<path>`: a twin (R178), two names maybe on one cluster chain, which no writer removes: a non-empty
  `loader/entries/*.conf.tmp` with the very bytes of an entry of its id, two entry files of one id with the same
  non-empty bytes (beside that id's `dup:<id>`), or a `gen/<id>.tmp` or `toweros/<id>.tmp` with the whole tree of the
  dir `<id>`; two that cannot be compared (a read failed) count too. `<path>`, relative to the stick
  (`loader/entries/<file>`, `gen/<id>.tmp`, `toweros/<id>.tmp`), is the name to empty: of the id bless marked (a
  failed trial, R178), the counter-less entry; the way out goes to stderr and the kernel log, a record per twin;
- `unread`: a name a dir of the stick lists that no lookup finds, or a file outside the version and generation dirs
  that no read gets whole, as a power cut can leave one on clusters the FAT has as free (R202). One token however many;
  each path goes to stderr and the kernel log, with the way out (`fsck.vfat -a` on the pulled stick);
- `no-versions`;
- `no-entries`.

The line goes to `/var/log/toweros/stick-check` when the last `/var/log` mount in `/proc/self/mounts` is
`nvme/sys/log` (zfs), the same test as pstore-archive. Otherwise it goes to
`/run/toweros/stick-check`. The script exits 0 on ok, 1 on fail, and logs a fail to kmsg. It takes the stick lock
shared (`flock -s`) only around the reads that bless and tower-update (exclusive) change: the entries, `loader.conf`
and `random-seed`, so they are never read mid-change. The cold re-read of the version dirs and BOOTX64 runs unlocked
(committed dirs never change in place), so the long re-read cannot stall a trial's bless into the backstop.
A dir whose re-read fails is re-checked under the lock; one that tower-update deleted meanwhile is not a fault. The
twin dirs and the unread names are found after the re-read, unlocked, and each is held to be still there under the lock.

tower-health's `stick_check` line drops the detail: a twin shows there as `fail`, and its token is in the result file.
bless starts a run when a twin refuses its rename (design §3.6). For a trial that passed, `stick_check … fail` shows
within minutes on that boot, while `boot_trial … pending` stays for the rest of it. For a trial that failed, bless
reboots into the fallback, which `LoaderEntryDefault` pins (`loader_vars`; R178 item 5 says when it does not) until the
stick is repaired and an install clears it, or the trial passes; that run's line lands only when it ends before the
shutdown.

bless starts a run too when the stick refuses the write of a trial that passed (R210). `stick_check` may then say `ok`,
as the run only reads. What tells is `boot_trial … pending`, or `?` with the stick gone. Of an unrenamed trial, whose
`boot_trial` is `none`, or `done` when sd-boot's rename was lost, it is `boot_entries`: the running id has no blessed
entry. While that write still hangs in its sync, `boot_trial` says `done`: the rename is in memory, not on the stick.

## tower-vm-backup result file

`/usr/local/sbin/tower-vm-backup SRC DST` (cron `30 1 * * *`, one call per `[module vm-backup] replica`, one after
another in one line; design §3.14, R147, R150) appends one line per run that reaches its snapshot step:

```
<epoch> ok <src> <bk-snapshot> full|incr:<base> written=<bytes> secs=<n>
<epoch> fail <src> <bk-snapshot> full|incr:<base> written=0 secs=<n> <detail>   snapshot | recv rc R (send rc S) | send rc S
```

`<src>` may hold blanks; `<bk-snapshot>` is `bk-<UTC yyyymmdd-HHMMSS>`. The file is chosen as for stick-check
(`/var/log/toweros/vm-backup` on the `nvme/sys/log` dataset, else `/run/toweros/vm-backup`). A refusal (another run
holds the lock, SRC is not a volume or a filesystem, DST's pool is not imported, no common `bk-` snapshot, an
unencrypted SRC that would lie in the clear under an encrypted dataset, no free stamp) exits 2 and writes no line: it
leaves one kmsg record (R164), and at the consumer a missing or stale line is what alarms.

## Goldens (`tests/fixtures/tower-health/expected/`)

Each golden is a full `once` report, with `now E` and the smart `<at_epoch>` normalised to `E`. The towerOS
epochs are fixed: built 1791028800 (2026-10-03T12:00:00Z), inputs 1790929800 (2026-10-02T08:30:00Z),
stick_check 1790827200 (2026-10-01T04:00:00Z), and the three replicas of the run whose snapshots are stamped
23:30 UTC on the 2nd: `vm_backup 1790983860 ok nvme/vms/vm1/disk0`, `1790984160 … vm3 …`, `1790984580 … win 11
…`, in every toweros golden. The consumer's contract test reads the `once-toweros*` files. The intended verdict for
each world is below; the key named is the consumer's rule that should FAIL. Judging `tower_image_age`,
`tower_stick` and `tower_backup` needs a `now` substituted for `E`.

| File | World | Intended FAIL key(s) |
|---|---|---|
| `once-nomanifest.report` | no `/etc/toweros-manifest` (`os unknown`): the suite's base world for the SMART, pool and stream cases; a made-up host's values (two 16T disks, three NVMe drives) | not judged by the contract test |
| `once-toweros-healthy.report` | blessed toweros-20261003.1, up 3 d, entries `.1` + `20260901.2`, clean, TCO active nowayout=1 daemon=1, stick ok | none (with `now` < inputs + 45 d) |
| `once-toweros-trial.report` | toweros-20261010.1 on try 1 (`+2-1` on the stick), up 300 s | none for the boot keys (pending, uptime ≤ 900); `tower_uptime` FAILs as for any reboot |
| `once-toweros-blessed.report` | the same boot after bless renamed the file, up 2 h: `boot_trial … done` | none |
| `once-toweros-fallback.report` | running toweros-20260901.2, newest blessed is toweros-20261003.1, no trial | `tower_boot` ("running X, newest blessed is Y") |
| `once-toweros-bad-entry.report` | `toweros-20261010.1+0-3.conf` present | `tower_boot` (marked bad) |
| `once-toweros-pins.report` | LoaderEntryDefault, LoaderConfigTimeout, LoaderEntryOneShot present | `tower_loader_pins` (OneShot alone would not) |
| `once-toweros-unclean.report` | `last_shutdown unclean` | `tower_unclean` |
| `once-toweros-pstore.report` | 2 pstore records | `tower_pstore` |
| `once-toweros-nowatchdog.report` | no watchdog0, no daemon | `tower_watchdog` |
| `once-toweros-early-failed.report` | `early modloop-corrupt` | `tower_early` |
| `once-toweros-stick-fail.report` | newest stick-check line (in /run) is `fail` | `tower_stick` |
| `once-toweros-stick-none.report` | no stick-check result, up 40 days | `tower_stick` (none with uptime > 35 d) |
| `once-toweros-nostick.report` | trial boot with the stick not mounted: `boot_entries error`, `boot_trial … ?` | `tower_boot` |
| `once-toweros-noefivars.report` | efivarfs not mounted (the empty sysfs dir): `boot_selected ?`, `boot_trial ?`, `loader_vars ?` | the consumer's choice for `?` (suggested: `tower_boot` and `tower_loader_pins` FAIL as unparsed) |
| `once-toweros-inputs-from.report` | built 2026-12-01 from inputs of 2026-10-02 | `tower_image_age` once `now` > inputs + 45 d, whatever the build date (R31) |
