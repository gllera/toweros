#!/bin/sh
# Tests for rootfs/usr/local/bin/tower-health (spec: docs/tower-health-report.md).
# POSIX sh. The suite and the script under test must pass under each shell:
#   bash --posix tests/tower-health.test.sh     script runs under 'bash --posix' (an sh that is bash)
#   dash tests/tower-health.test.sh             script runs under 'sh' (dash on a monitoring host)
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh tower-health   (busybox ash + tools)
# TH_SHELL overrides the shell the script runs under.
#
# towerOS facts (design §3.14): the toweros-* cases build a world under $T/tos (tos, trial) and compare with
# the hand-written goldens expected/once-toweros-*.report, which a monitoring host's contract test reads too.
# Stubs (written to a temp dir that is first on PATH) replace smartctl, zpool, zfs, dmesg and hostname;
# per-test scenario files under $T say what they print. timeout, date and sleep are the real ones except
# where a test puts bin-hang (fake time-outs) or bin-clock (fake clock) in front.
# Fixtures (tests/fixtures/tower-health/): a made-up host (its models, serials, ids, sizes, counters, memory and uptime
# invented) in each probe's own output shape (smartctl 7.5, OpenZFS 2.3), with towerOS's kernel and smartctl banners.
# The base world is smartctl/{ata-awake,ata-standby,nvme}.out, zpool/{status-healthy,list-nvme}.out, zfs/nvme.out,
# proc/, dmesg/clean.out and by-id.list (two 16T disks for the hdd mirror, three NVMe drives: two for the nvme mirror,
# one hdd's cache); everything else is derived from those by changing only the lines under test.

here=$(cd "$(dirname "$0")" && pwd) || exit 1
SUT=$(cd "$here/.." && pwd)/rootfs/usr/local/bin/tower-health
FIX=$here/fixtures/tower-health
if [ -z "${TH_SHELL:-}" ]; then
	if [ -n "${BASH_VERSION:-}" ]; then TH_SHELL='bash --posix'; else TH_SHELL=sh; fi
fi
unset SSH_ORIGINAL_COMMAND TH_INTERVAL TH_SMART_EVERY
T=$(mktemp -d "${TMPDIR:-/tmp}/tower-health-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT TERM
export SUT TH_SHELL TT="$T"

HDD1=ata-Example_HDD_16TB_EXAMPLEHDD01     # awake 16T (hdd1)
HDD2=ata-Example_HDD_16TB_EXAMPLEHDD02     # sleeping 16T (hdd2)
NV1=nvme-Example_NVMe_SSD_2TB_EXAMPLENVME01
NV2=nvme-Example_NVMe_SSD_2TB_EXAMPLENVME02
NV3=nvme-Example_NVMe_SSD_2TB_EXAMPLENVME03

# ---------------------------------------------------------------- harness
pass=0 fail=0 tname=
t() { tname=$1; }
bad() { fail=$((fail + 1)); printf 'FAIL [%s] %s\n' "$tname" "$*"; }
check() { # check DESCRIPTION COMMAND...: passes when COMMAND succeeds
	d=$1; shift
	if "$@"; then pass=$((pass + 1)); else bad "$d"; sed 's/^/    | /' "$T/out"; fi
}
not() { ! "$@"; }
line() { grep -qxF -- "$1" "$T/out"; }  # the report has exactly this line
count() { grep -c -- "$1" "$T/out"; }   # lines matching a BRE
smart_is() { # smart_is ID 'STATE [k=v ...]': disk ID's smart line, minus its epoch
	got=$(awk -v id="$1" '$1 == "smart" && $2 == id { s = $5; for (i = 6; i <= NF; i++) s = s " " $i; print s }' "$T/out")
	if [ "$got" = "$2" ]; then pass=$((pass + 1)); else bad "smart $1: want [$2] got [$got]"; fi
}
norm() { sed -e 's/^now [0-9][0-9]*$/now E/' -e 's/^\(smart [^ ]* [^ ]* \)[0-9][0-9]* /\1E /' "$T/out"; }
golden() { norm > "$T/out.norm" && cmp -s "$T/out.norm" "$FIX/expected/once-nomanifest.report" ||
	{ diff "$FIX/expected/once-nomanifest.report" "$T/out.norm" | sed 's/^/    diff| /'; return 1; }; }

# sut [VAR=value ...] th|ths [mode]: run the script (th: as a file, ths: as 'sh -s' on stdin, the way the
# live check runs it); stdout -> $T/out, stderr -> $T/err, exit status -> $rc
sut() { env "$@" > "$T/out" 2> "$T/err"; rc=$?; }

# stream_run LINES 'SH SNIPPET': run the snippet (which execs the script) into head -n LINES -> $T/out;
# $src = the script's exit status, or 'hung' if it is still running 20 s after head is done
stream_run() {
	rm -f "$T/stream.rc" "$T/stream.pid"
	( (sh -c "echo \$\$ > '$T/stream.pid'; $2" 2> "$T/err"; echo $? > "$T/stream.rc") | head -n "$1" > "$T/out") &
	i=0
	while [ ! -s "$T/stream.rc" ] && [ $i -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
	if [ -s "$T/stream.rc" ]; then src=$(cat "$T/stream.rc"); else src=hung; kill "$(cat "$T/stream.pid")"; fi
	wait
}

# ---------------------------------------------------------------- stubs and scenario
mkdir -p "$T/bin" "$T/bin-hang" "$T/bin-clock" "$T/by-id" "$T/dev" "$T/empty" "$T/tmpdir" "$T/cwd" "$T/etc-nomanifest"
# a host /etc without the towerOS manifest is not empty: only the manifest may turn the towerOS lines on
printf 'NAME="Alpine Linux"\nID=alpine\n' > "$T/etc-nomanifest/os-release"
cat > "$T/bin/smartctl" << 'EOF'
#!/bin/sh
# prints $TT/smart/<by-id name>.out, exits .rc; logs "<epoch> <args>" per call
echo "$(date +%s) $*" >> "$TT/smartctl.calls"
for a in "$@"; do dev=$a; done
f=$TT/smart/${dev##*/}
# <id>.once/.oncerc: answer this way once, then go back to <id>.out (a transient failure)
if [ -f "$f.once" ]; then cat "$f.once"; rm -f "$f.once"; exit "$(cat "$f.oncerc")"; fi
[ -f "$f.out" ] || { echo "Smartctl open device: $dev failed: No such device"; exit 2; }
cat "$f.out"
exit "$(cat "$f.rc")"
EOF
cat > "$T/bin/zpool" << 'EOF'
#!/bin/sh
# 'zpool status|list ...' prints $TT/zpool/<status|list>.out (+ .err on stderr), exits .rc (default 0)
echo "$*" >> "$TT/zpool.calls"
f=$TT/zpool/$1
cat "$f.out" 2> /dev/null
cat "$f.err" >&2 2> /dev/null
exit "$(cat "$f.rc" 2> /dev/null || echo 0)"
EOF
cat > "$T/bin/zfs" << 'EOF'
#!/bin/sh
# 'zfs get ... <pool>' prints $TT/zfs/<pool>.out, exits .rc (default 0); unknown pool -> rc 1
echo "$*" >> "$TT/zfs.calls"
for a in "$@"; do p=$a; done
f=$TT/zfs/$p
[ -f "$f.out" ] || { echo "cannot open '$p': dataset does not exist" >&2; exit 1; }
cat "$f.out"
exit "$(cat "$f.rc" 2> /dev/null || echo 0)"
EOF
cat > "$T/bin/dmesg" << 'EOF'
#!/bin/sh
cat "$TT/dmesg.out"; exit "$(cat "$TT/dmesg.rc")"
EOF
printf '#!/bin/sh\necho toweros\n' > "$T/bin/hostname"
printf '#!/bin/sh\nexec $TH_SHELL "$SUT" "$@"\n' > "$T/bin/th"
printf '#!/bin/sh\nexec $TH_SHELL -s "$@" < "$SUT"\n' > "$T/bin/ths"
cat > "$T/bin-hang/timeout" << 'EOF'
#!/bin/sh
# fake timeout: a "<command> <basename of last arg> <rc>" line in $TT/hang makes that call time out with <rc>
# (124 = coreutils timeout, 143 = busybox timeout) after the command printed its output — smartctl
# flushes every line, so a probe that hangs late leaves a health line behind; anything else runs untimed
shift
for a in "$@"; do last=${a##*/}; done
while read -r c l r; do
	if [ "$c" = "$1" ] && [ "$l" = "$last" ]; then "$@"; exit "$r"; fi
done < "$TT/hang"
exec "$@"
EOF
printf '#!/bin/sh\ncat "$TT/clock"\n' > "$T/bin-clock/date"
printf '#!/bin/sh\necho "$1" >> "$TT/sleep.calls"\necho $(($(cat "$TT/clock") + $1)) > "$TT/clock"\n' > "$T/bin-clock/sleep"
chmod +x "$T"/bin/* "$T"/bin-hang/* "$T"/bin-clock/*

while read -r name target; do # /dev/disk/by-id as on the host: <name> -> ../dev/<target>
	case $name in '' | '#'*) continue ;; esac
	: > "$T/dev/$target"
	ln -s "../dev/$target" "$T/by-id/$name"
done < "$FIX/by-id.list"

smart() { cp "$FIX/smartctl/$2.out" "$T/smart/$1.out" && echo "${3:-0}" > "$T/smart/$1.rc"; } # smart ID FIXTURE [RC]
reset() { # a live host state: nvme healthy, hdd1 awake, hdd2 asleep
	rm -rf "$T/smart" "$T/zpool" "$T/zfs" "$T"/*.calls
	mkdir -p "$T/smart" "$T/zpool" "$T/zfs"
	: > "$T/hang"; : > "$T/smartctl.calls"
	smart "$HDD1" ata-awake; smart "$HDD2" ata-standby 2
	smart "$NV1" nvme; smart "$NV2" nvme; smart "$NV3" nvme
	cp "$FIX/zpool/status-healthy.out" "$T/zpool/status.out"
	cp "$FIX/zpool/list-nvme.out" "$T/zpool/list.out"
	cp "$FIX/zfs/nvme.out" "$T/zfs/nvme.out"
	cp "$FIX/dmesg/clean.out" "$T/dmesg.out"; echo 0 > "$T/dmesg.rc"
}
export PATH="$T/bin:$PATH" TH_PROC="$FIX/proc" TH_BYID="$T/by-id" TH_ETC="$T/etc-nomanifest" TMPDIR="$T/tmpdir"
# the towerOS roots never point at the host's own /sys, /run, /var/log or stick (tsut sets a world per case)
export TH_EFIVARS="$T/empty/efivars" TH_STICK="$T/empty/stick" TH_SYS="$T/empty/sys" TH_RUN="$T/empty/run" TH_VARLOG="$T/empty/varlog"
cd "$T/cwd" || exit 1
L=$(wc -l < "$FIX/expected/once-nomanifest.report") # lines per report block in the default scenario

# ---------------------------------------------------------------- once: the live state
t once-golden
reset; t0=$(date +%s); sut th; t1=$(date +%s)
check 'exit 0' [ "$rc" = 0 ]
check 'stderr empty' not [ -s "$T/err" ]
check 'report = expected/once-nomanifest.report (epochs aside)' golden
check 'now and every at_epoch are the clock at run time' [ -z "$(awk -v a="$t0" -v b="$t1" '
	($1 == "now" && ($2 < a || $2 > b)) || ($1 == "smart" && ($4 < a || $4 > b))' "$T/out")" ]
check 'single spaces, no tabs, no trailing blanks' not grep -qE "  | \$|$(printf '\t')" "$T/out"
check '5 smartctl calls (2 ata + 3 nvme)' [ "$(wc -l < "$T/smartctl.calls")" -eq 5 ]
check 'every smartctl call is -n standby -H -A -l selftest <by-id path>' \
	[ "$(grep -c " -n standby -H -A -l selftest $T/by-id/" "$T/smartctl.calls")" -eq 5 ]
check 'zpool calls' [ "$(cat "$T/zpool.calls")" = "status -x
list -Hp -o name,health,checkpoint" ]
check 'zfs call' [ "$(cat "$T/zfs.calls")" = 'get -Hp -o property,value used,available nvme' ]

t enumerate
check 'no partitions' not grep -q -- '-part[0-9]' "$T/out"
check 'no usb-/wwn-' not grep -qE '^smart (usb|wwn)-' "$T/out"
check 'no nvme-eui./nvme-nvme.' not grep -qE '^smart nvme-(eui|nvme)\.' "$T/out"
check 'namespace alias _1 de-duplicated' not grep -q '^smart [^ ]*_1 ' "$T/out"
check '2 ata smart lines' [ "$(count '^smart [^ ]* ata ')" -eq 2 ]
check '3 nvme smart lines' [ "$(count '^smart [^ ]* nvme ')" -eq 3 ]
reset; sut TH_BYID="$T/empty" th
check 'no disks: no smart lines' [ "$(count '^smart ')" -eq 0 ]
check 'no disks: report still ends' [ "$(tail -n 1 "$T/out")" = end ]

# ---------------------------------------------------------------- modes
t modes
reset; sut th once
check 'once: same report' golden
check 'once: exit 0' [ "$rc" = 0 ]
reset; sut ths
check "'sh -s' on stdin: same report" golden
reset; sut SSH_ORIGINAL_COMMAND=once th bogus
check 'SSH_ORIGINAL_COMMAND wins over $1' golden
sut th bogus
check 'unknown mode: exit 2' [ "$rc" = 2 ]
check 'unknown mode: 3 lines' [ "$(cat "$T/out")" = "tower-health 1
error unknown-mode
end" ]
sut "SSH_ORIGINAL_COMMAND=stream; touch $T/pwned1" th
check 'injected command: exit 2' [ "$rc" = 2 ]
sut "SSH_ORIGINAL_COMMAND=\$(touch $T/pwned2)" th stream
check 'command substitution in it: exit 2' [ "$rc" = 2 ]
check 'SSH_ORIGINAL_COMMAND never evaluated (1)' [ ! -e "$T/pwned1" ]
check 'SSH_ORIGINAL_COMMAND never evaluated (2)' [ ! -e "$T/pwned2" ]
reset; sut TH_SHELL="$TH_SHELL -u" th
check 'clean under sh -u (no unset variables)' golden
check 'clean under sh -u: stderr empty' not [ -s "$T/err" ]

# ---------------------------------------------------------------- SMART states
t smart-errors
reset; printf '%s\n' "smartctl $HDD1 124" "smartctl $NV2 143" > "$T/hang"
sut PATH="$T/bin-hang:$PATH" th
smart_is "$HDD1" 'error rc=124'                     # coreutils timeout, even with a health line printed
smart_is "$NV2" 'error rc=143'                      # busybox timeout (TERM)
check 'timeouts: rest of the report intact' [ "$(count '^smart [^ ]* [^ ]* [0-9]* ok ')" -eq 2 ]
check 'timeouts: report ends' [ "$(tail -n 1 "$T/out")" = end ]
check 'timeouts: exit 0' [ "$rc" = 0 ]
reset; smart "$HDD1" ata-open-failed 2; smart "$HDD2" ata-sleep 2; smart "$NV1" garbage 0; smart "$NV2" nvme 1
sut th
smart_is "$HDD1" 'error rc=2'                       # exit 2 without STANDBY: open failure
smart_is "$HDD2" 'standby'                          # SLEEP is refused by -n standby too
smart_is "$NV1" 'error rc=0'                        # answered, but nothing parsable
smart_is "$NV2" 'error rc=1'                        # bit 0: command line did not parse
reset; rm "$T/smart/$NV3.out"; sut th
smart_is "$NV3" 'error rc=2'                        # device vanished between by-id and smartctl

t smart-ata
for v in 'ata-selftest-ok ok' 'ata-selftest-running running' 'ata-selftest-fail fail' \
	'ata-selftest-aborted fail' 'ata-selftest-unsupported unknown'; do
	set -- $v; reset; smart "$HDD1" "$1"; sut th
	smart_is "$HDD1" "ok health=PASSED temp=35 realloc=0 pending=0 offline_unc=0 selftest=$2"
done
reset; smart "$HDD1" ata-temps; sut th            # 194 and 190 differ
smart_is "$HDD1" 'ok health=PASSED temp=46 realloc=0 pending=0 offline_unc=0 selftest=none'
reset; smart "$HDD1" ata-failing 136; sut th      # 136 = bit 3 (DISK FAILING) + bit 7 (self-test errors)
smart_is "$HDD1" 'ok health=FAILED! temp=47 realloc=8 pending=? offline_unc=0 selftest=fail'

t smart-nvme
for v in 'nvme-selftest-ok ok' 'nvme-selftest-running running' 'nvme-selftest-fail fail'; do
	set -- $v; reset; smart "$NV1" "$1"; sut th
	smart_is "$NV1" "ok health=PASSED temp=40 media_err=0 crit_warn=0x00 spare=100 spare_thresh=5 used_pct=5 selftest=$2"
done
reset; smart "$NV1" nvme-warn 8; sut th
smart_is "$NV1" 'ok health=FAILED! temp=71 media_err=1234 crit_warn=0x04 spare=3 spare_thresh=10 used_pct=101 selftest=none'

# ---------------------------------------------------------------- pools
t zpool
reset; : > "$T/zpool/status.out"; echo 'no pools available' > "$T/zpool/status.err"
echo 'no pools available' > "$T/zpool/list.out"
sut th
check 'nopools' line 'zpool_x nopools'
check 'nopools: no pool lines' [ "$(count '^pool')" -eq 0 ]
reset; cp "$FIX/zpool/status-degraded.out" "$T/zpool/status.out"; cp "$FIX/zpool/list-two.out" "$T/zpool/list.out"
cp "$FIX/zfs/hdd.out" "$T/zfs/hdd.out"; sut th
check 'unhealthy lists both pools' line 'zpool_x unhealthy hdd nvme'
check 'pool without checkpoint' line 'pool hdd DEGRADED 4000000000000 11500000000000 -'
check 'pool with checkpoint (bytes)' line 'pool nvme ONLINE 1200000000000 650000000000 21474836480'
reset; echo 'The ZFS modules are not loaded.' > "$T/zpool/status.err"; echo 1 > "$T/zpool/status.rc"
echo 1 > "$T/zpool/list.rc"; sut th
check 'zpool status fails: zpool_x error' line 'zpool_x error'
check 'zpool list fails: zpool_list_error' line 'zpool_list_error rc=1'
check 'zpool list fails: no pool lines' [ "$(count '^pool ')" -eq 0 ]
check 'zpool list fails: report ends' [ "$(tail -n 1 "$T/out")" = end ]
reset; cp "$FIX/zpool/list-two.out" "$T/zpool/list.out"; sut th   # no zfs/hdd.out: zfs get fails
check 'zfs get fails: zfs_get_error' line 'zfs_get_error hdd rc=1'
# spec: one pool line per imported pool. Dropped, a monitoring host would read the pool as "not imported" and
# its cap/checkpoint keys as OK (a false RECOVERED); with '?' it fails both cap keys and still judges
# health and checkpoint.
check 'zfs get fails: pool line kept, used/avail ?' line 'pool hdd DEGRADED ? ? -'
check 'zfs get fails: other pools unaffected' line 'pool nvme ONLINE 1200000000000 650000000000 21474836480'
reset; cp "$FIX/zpool/list-two.out" "$T/zpool/list.out"; cp "$FIX/zfs/hdd.out" "$T/zfs/hdd.out"
echo 'zfs nvme 124' > "$T/hang"; sut PATH="$T/bin-hang:$PATH" th   # prints both values, then times out
check 'zfs get times out: zfs_get_error' line 'zfs_get_error nvme rc=124'
check 'zfs get times out: pool line kept with its held checkpoint, used/avail ?' line 'pool nvme ONLINE ? ? 21474836480'
check 'zfs get times out: other pools unaffected' line 'pool hdd DEGRADED 4000000000000 11500000000000 -'
reset; printf '%s\n' 'zpool -x 124' 'zpool name,health,checkpoint 143' > "$T/hang"
sut PATH="$T/bin-hang:$PATH" th
check 'zpool status times out: zpool_x error' line 'zpool_x error'
check 'zpool list times out: zpool_list_error' line 'zpool_list_error rc=143'

# ---------------------------------------------------------------- host facts
t host
reset; cp "$FIX/dmesg/mce.out" "$T/dmesg.out"; sut th
check 'mce count (-iE mce:|machine check)' line 'mce_lines 4'
reset; echo 1 > "$T/dmesg.rc"; sut th
check 'dmesg fails: mce_lines error' line 'mce_lines error'
reset; printf '%s\n' 'dmesg dmesg 124' > "$T/hang"; sut PATH="$T/bin-hang:$PATH" th
check 'dmesg times out: mce_lines error' line 'mce_lines error'
reset; sut TH_ETC="$FIX/etc-toweros" th
check 'os toweros' line 'os toweros toweros-2026.11.0'
mkdir -p "$T/etc-noid"
echo 'BUILD_DATE=2026-11-01' > "$T/etc-noid/toweros-manifest"; sut TH_ETC="$T/etc-noid" th
check 'manifest without TOWEROS_ID' line 'os toweros ?'
sut TH_ETC="$T/empty" th
check 'os unknown' line 'os unknown'
sut TH_PROC="$T/empty" th
for k in boot_id uptime_s mem_total_kb mem_avail_kb oom_kill; do check "no /proc: $k ?" line "$k ?"; done
check 'no /proc: report ends' [ "$(tail -n 1 "$T/out")" = end ]
check 'no /proc: exit 0' [ "$rc" = 0 ]

# ---------------------------------------------------------------- stream
t stream-realtime
reset; stream_run $((2 * L)) 'exec env TH_INTERVAL=1 th stream'
check 'exits once its reader is gone' [ "$src" != hung ]
check 'ended by SIGPIPE (141)' [ "$src" = 141 ]
check '2 block starts' [ "$(count '^tower-health 1$')" -eq 2 ]
check '2 block ends' [ "$(count '^end$')" -eq 2 ]
check 'SMART read once (TH_SMART_EVERY 1800)' [ "$(wc -l < "$T/smartctl.calls")" -eq 5 ]
check 'block 2 re-emits the cached smart lines unchanged' [ "$(grep '^smart ' "$T/out" | sort | uniq -c | awk '$1 == 2' | wc -l)" -eq 5 ]
check 'now advances' [ "$(awk '$1 == "now" { if (p != "" && $2 <= p) b = 1; p = $2 } END { print b + 0 }' "$T/out")" = 0 ]

t stream-sigpipe-ignored
reset; stream_run "$L" "trap '' PIPE; exec env TH_INTERVAL=1 th stream"
check 'exits on a failed write (SIGPIPE ignored, as sshd may leave it)' [ "$src" = 1 ]

t stream-forced-command
reset; stream_run $((2 * L)) 'exec env SSH_ORIGINAL_COMMAND=stream TH_INTERVAL=1 ths once'
check "SSH_ORIGINAL_COMMAND=stream under 'sh -s': 2 blocks" [ "$(count '^end$')" -eq 2 ]
check 'and exits' [ "$src" != hung ]

t stream-smart-due   # fake clock: date reads $T/clock, sleep advances it
reset; echo 1000 > "$T/clock"; : > "$T/sleep.calls"
stream_run $((6 * L)) "exec env PATH='$T/bin-clock':\$PATH TH_INTERVAL=5 TH_SMART_EVERY=8 th stream"
check 'exits' [ "$src" != hung ]
check 'one block per TH_INTERVAL' [ "$(awk '$1 == "now" { printf "%s ", $2 }' "$T/out")" = '1000 1005 1010 1015 1020 1025 ' ]
check 'sleeps fill the interval' [ "$(sort -u "$T/sleep.calls")" = 5 ]
check 'at_epoch changes only when TH_SMART_EVERY has elapsed' \
	[ "$(awk -v id="$NV1" '$1 == "smart" && $2 == id { printf "%s ", $4 }' "$T/out")" = '1000 1000 1010 1010 1020 1020 ' ]
check 'smartctl runs only when due: 5 disks x 3 reads in 6 blocks' [ "$(awk '$1 <= 1025' "$T/smartctl.calls" | wc -l)" -eq 15 ]
check 'smartctl runs only when due: at 1000, 1010, 1020' \
	[ "$(awk '$1 <= 1025 { print $1 }' "$T/smartctl.calls" | uniq | tr '\n' ' ')" = '1000 1010 1020 ' ]
check 'cached blocks are identical to their read' [ "$(grep '^smart ' "$T/out" | sort | uniq -c | awk '$1 != 2' | wc -l)" -eq 0 ]

t stream-smart-error-retry   # a disk that errors is re-read next block, not cached for TH_SMART_EVERY
reset; echo 1000 > "$T/clock"; : > "$T/sleep.calls"
cp "$FIX/smartctl/ata-open-failed.out" "$T/smart/$NV1.once"; echo 2 > "$T/smart/$NV1.oncerc"
stream_run $((3 * L)) "exec env PATH='$T/bin-clock':\$PATH TH_INTERVAL=5 TH_SMART_EVERY=1800 th stream"
check 'exits' [ "$src" != hung ]
check 'block 1: the transient failure is reported' \
	[ "$(awk -v id="$NV1" '$1 == "smart" && $2 == id { print $5; exit }' "$T/out")" = error ]
check 'block 2: re-read at once, the disk is ok again' \
	[ "$(awk -v id="$NV1" '$1 == "smart" && $2 == id { printf "%s:%s ", $4, $5 }' "$T/out")" = '1000:error 1005:ok 1005:ok ' ]
check 'block 3: cached again (no error left): smartctl ran at 1000 and 1005 only' \
	[ "$(awk '$1 <= 1010 { print $1 }' "$T/smartctl.calls" | uniq | tr '\n' ' ')" = '1000 1005 ' ]

t stream-smart-error-persistent   # a disk that keeps failing is retried once, then back to TH_SMART_EVERY
reset; echo 1000 > "$T/clock"; : > "$T/sleep.calls"; smart "$NV1" ata-open-failed 2
stream_run $((4 * L)) "exec env PATH='$T/bin-clock':\$PATH TH_INTERVAL=5 TH_SMART_EVERY=1800 th stream"
check 'exits' [ "$src" != hung ]
check 'smartctl ran at 1000 and the retry at 1005 only, not every block' \
	[ "$(awk '$1 <= 1015 { print $1 }' "$T/smartctl.calls" | uniq | tr '\n' ' ')" = '1000 1005 ' ]

# ---------------------------------------------------------------- towerOS facts (design §3.14)
# A towerOS world under $W: manifest, efivars (sd-boot's byte layout: 4 attribute bytes + UTF-16LE + NUL),
# the stick's loader/entries, /run, /sys (watchdog class, pstore), /var/log, /proc (+ cmdline, the watchdog
# daemon's comm). tos builds the healthy blessed boot; each case edits only what it is about. The goldens
# expected/once-toweros-*.report are also read by a monitoring host's contract test (design §3.14, R32).
W=$T/tos
GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
# toweros_built 1791028800 = 2026-10-03T12:00:00Z, toweros_inputs 1790929800 = 2026-10-02T08:30:00Z (date -u -d)
CMDLINE='isolcpus=2-7 intel_iommu=on iommu=pt cpufreq.default_governor=performance panic=10 watchdog_thresh=30 pstore.kmsg_bytes=4096'
u16() { # UTF-16LE of ASCII $1 as printf octal escapes (no terminator)
	_s=$1 _o=
	while [ -n "$_s" ]; do
		_c=${_s%"${_s#?}"}
		_s=${_s#?}
		_o="$_o$(printf '\\%03o' "'$_c")\\000"
	done
	printf '%s' "$_o"
}
efivar() { # efivar NAME VALUE...: each VALUE NUL-terminated (one value = a string, several = LoaderEntries)
	_n=$1; shift
	_f='\006\000\000\000'
	for _v; do _f="$_f$(u16 "$_v")\\000\\000"; done
	# shellcheck disable=SC2059
	printf "$_f" > "$W/efivars/$_n-$GUID"
}
manifest() { # manifest ID [BUILD_DATE [INPUTS_DATE]]
	{
		echo "TOWEROS_ID=$1"
		echo 'TOWEROS_GIT_REV=0123456789abcdef0123456789abcdef01234567'
		echo "TOWEROS_BUILD_DATE=${2-2026-10-03T12:00:00Z}"
		echo "TOWEROS_INPUTS_DATE=${3-2026-10-02T08:30:00Z}"
		echo 'TOWEROS_KVER=6.18.54-0-lts'
		echo '# pkg busybox-1.37.0-r30 x86_64 {busybox} (GPL-2.0-only) [installed]'
	} > "$W/etc/toweros-manifest"
}
entry() { for _e; do printf 'title towerOS x\n' > "$W/stick/loader/entries/$_e"; done; }
tos() { # the healthy blessed boot of toweros-20261003.1, up 3 days
	rm -rf "$W"
	mkdir -p "$W/efivars" "$W/stick/loader/entries" "$W/sys/class/watchdog/watchdog0" "$W/sys/fs/pstore" \
		"$W/run/toweros" "$W/varlog/toweros" "$W/etc" "$W/proc"
	cp -R "$FIX/proc/." "$W/proc/"
	echo '259200.12 1000.00' > "$W/proc/uptime"
	echo "$CMDLINE" > "$W/proc/cmdline"
	mkdir -p "$W/proc/4242"; echo watchdog > "$W/proc/4242/comm"; echo 4242 > "$W/run/watchdog.pid"
	manifest toweros-20261003.1
	efivar LoaderEntrySelected toweros-20261003.1.conf
	efivar LoaderEntries toweros-20261003.1.conf toweros-20260901.2.conf auto-reboot-to-firmware-setup
	efivar LoaderDevicePartUUID 438CE9C2-1C4E-4A0B-9C6B-0D3F1A2B3C4D
	efivar LoaderEntryLastBooted toweros-20261003.1.conf # not one of the four loader_vars
	entry toweros-20261003.1.conf toweros-20260901.2.conf toweros-20260801.1.conf.tmp
	echo ok > "$W/run/toweros/early"
	echo clean > "$W/run/toweros/last-shutdown"
	echo active > "$W/sys/class/watchdog/watchdog0/state"
	echo 1 > "$W/sys/class/watchdog/watchdog0/nowayout"
	echo 360 > "$W/sys/class/watchdog/watchdog0/timeout"
	echo "Software Watchdog" > "$W/sys/class/watchdog/watchdog0/identity"
	printf '%s\n' '1788235200 ok 2 toweros-20260901.2 toweros-20260801.1' \
		'1790827200 ok 2 toweros-20261003.1 toweros-20260901.2' > "$W/varlog/toweros/stick-check"
	# two nights of the three replicas (R147, R150): the runs whose snapshots are stamped 23:30 UTC (the bk-
	# stamps are UTC); the epoch is the end
	printf '%s\n' \
		'1790897460 ok nvme/vms/vm1/disk0 bk-20261001-233000 incr:bk-20260930-233000 written=2147483648 secs=60' \
		'1790897760 ok nvme/vms/vm3/disk0 bk-20261001-233100 incr:bk-20260930-233100 written=8589934592 secs=300' \
		'1790898180 ok nvme/vms/win 11/disk0 bk-20261001-233600 incr:bk-20260930-233600 written=1073741824 secs=420' \
		'1790983860 ok nvme/vms/vm1/disk0 bk-20261002-233000 incr:bk-20261001-233000 written=2147483648 secs=60' \
		'1790984160 ok nvme/vms/vm3/disk0 bk-20261002-233100 incr:bk-20261001-233100 written=8589934592 secs=300' \
		'1790984580 ok nvme/vms/win 11/disk0 bk-20261002-233600 incr:bk-20261001-233600 written=1073741824 secs=420' \
		> "$W/varlog/toweros/vm-backup"
	# efivarfs and pstore are mounted (an unmounted one is an empty sysfs dir: mountedness comes from here)
	printf '%s\n' 'sysfs /sys sysfs rw,nosuid,nodev,noexec,relatime 0 0' \
		"efivarfs $W/efivars efivarfs rw,nosuid,nodev,noexec,relatime 0 0" \
		"pstore $W/sys/fs/pstore pstore rw,nosuid,nodev,noexec,relatime 0 0" > "$W/proc/mounts"
}
unmount() { # unmount FSTYPE: drop FSTYPE's lines from the world's mount table
	grep -v "^[^ ]* [^ ]* $1 " "$W/proc/mounts" > "$T/mounts"; cat "$T/mounts" > "$W/proc/mounts"
}
trial() { # booting toweros-20261010.1 on its first try (+3 → +2-1), up 5 min
	manifest toweros-20261010.1
	efivar LoaderEntrySelected toweros-20261010.1.conf
	efivar LoaderEntries toweros-20261010.1.conf toweros-20261003.1.conf toweros-20260901.2.conf
	efivar LoaderBootCountPath '\loader\entries\toweros-20261010.1+2-1.conf'
	entry toweros-20261010.1+2-1.conf
	echo toweros-20261010.1+2-1.conf > "$W/run/toweros/trial"
	echo '300.50 20.00' > "$W/proc/uptime"
}
tsut() { # tsut [VAR=value ...]: the script against the towerOS world
	sut TH_ETC="$W/etc" TH_PROC="$W/proc" TH_EFIVARS="$W/efivars" TH_STICK="$W/stick" TH_SYS="$W/sys" \
		TH_RUN="$W/run" TH_VARLOG="$W/varlog" "$@" th
}
tgolden() { # tgolden NAME: the report = expected/once-toweros-NAME.report (epochs aside)
	norm > "$T/out.norm" && cmp -s "$T/out.norm" "$FIX/expected/once-toweros-$1.report" ||
		{ diff "$FIX/expected/once-toweros-$1.report" "$T/out.norm" | sed 's/^/    diff| /'; return 1; }
}
value() { awk -v k="$1" '$1 == k { sub(/^[^ ]* /, ""); print; exit }' "$T/out"; } # the rest of key's line

t toweros-healthy
reset; tos; tsut
check 'exit 0' [ "$rc" = 0 ]
check 'stderr empty' not [ -s "$T/err" ]
check 'healthy blessed boot: golden' tgolden healthy
check 'towerOS lines after the pool lines, before the smart lines' [ "$(awk '
	$1 == "pool" { p = NR } $1 == "toweros_built" { b = NR } $1 == "vm_backup" { s = NR } $1 == "smart" && !m { m = NR }
	END { print (p < b && b < s && s < m) }' "$T/out")" = 1 ]
check 'single spaces, no tabs, no trailing blanks' not grep -qE "  | \$|$(printf '\t')" "$T/out"

t toweros-trial
reset; tos; trial; tsut
check 'trial in progress (pending): golden' tgolden trial
t toweros-blessed-this-boot # bless renamed the file; LoaderBootCountPath still names the +2-1 file
reset; tos; trial; mv "$W/stick/loader/entries/toweros-20261010.1+2-1.conf" "$W/stick/loader/entries/toweros-20261010.1.conf"
echo '7200.00 100.00' > "$W/proc/uptime"; tsut
check 'blessed during this boot (done): golden' tgolden blessed
t toweros-fallback # running the older blessed version with no trial: the silent fallback
reset; tos; manifest toweros-20260901.2; efivar LoaderEntrySelected toweros-20260901.2.conf; tsut
check 'silent fallback: golden' tgolden fallback
t toweros-bad-entry
reset; tos; entry toweros-20261010.1+0-3.conf; tsut
check '+0 entry present: golden' tgolden bad-entry
t toweros-pins
reset; tos; efivar LoaderEntryDefault toweros-20261003.1.conf; efivar LoaderConfigTimeout 4294967295
efivar LoaderEntryOneShot toweros-20260901.2.conf; tsut
check 'pins: golden' tgolden pins
efivar LoaderEntryPreferred toweros-20261003.1.conf; tsut
check 'all four, in the fixed order' line 'loader_vars LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout LoaderEntryOneShot'
t toweros-cmdline
reset; tos; echo "toweros.holdx $CMDLINE xtoweros.holdx" > "$W/proc/cmdline"; tsut
check 'only words that start with toweros.' line 'cmdline_flags toweros.holdx'
rm "$W/proc/cmdline"; tsut
check 'cmdline unreadable: ?' line 'cmdline_flags ?'
t toweros-unclean
reset; tos; echo unclean > "$W/run/toweros/last-shutdown"; tsut
check 'unclean: golden' tgolden unclean
rm "$W/run/toweros/last-shutdown"; tsut
check 'no marker (noimport, or tower-state never ran): none' line 'last_shutdown none'
echo 'what?' > "$W/run/toweros/last-shutdown"; tsut
check 'anything but clean|unclean|unknown: ?' line 'last_shutdown ?'
echo unknown > "$W/run/toweros/last-shutdown"; tsut
check 'unknown' line 'last_shutdown unknown'
t toweros-pstore
reset; tos; : > "$W/sys/fs/pstore/dmesg-efi_pstore-179100000001"; : > "$W/sys/fs/pstore/dmesg-efi_pstore-179100000002"; tsut
check 'pstore records: golden' tgolden pstore
rm -rf "$W/sys/fs/pstore"; tsut
check 'pstore dir missing: ?' line 'pstore_records ?'
reset; tos; unmount pstore; tsut
check 'pstore not mounted (the empty sysfs dir is still there): ?' line 'pstore_records ?'
reset; tos; echo "tmpfs $W/sys/fs/pstore tmpfs rw 0 0" >> "$W/proc/mounts"; tsut
check 'pstore hidden by a later mount on the same path: ?' line 'pstore_records ?'
reset; tos; rm "$W/proc/mounts"; tsut
check 'no mount table: pstore ?' line 'pstore_records ?'
t toweros-watchdog
reset; tos; rm -rf "$W/sys/class/watchdog/watchdog0" "$W/run/watchdog.pid"; tsut
check 'watchdog missing: golden' tgolden nowatchdog
reset; tos; echo sleep > "$W/proc/4242/comm"; tsut
check 'pid alive but not the watchdog: daemon=0' line 'watchdog watchdog0 active nowayout=1 timeout=360 daemon=0 identity=Software_Watchdog'
rm "$W/run/watchdog.pid"; echo inactive > "$W/sys/class/watchdog/watchdog0/state"
echo 0 > "$W/sys/class/watchdog/watchdog0/nowayout"; tsut
check 'no pidfile, inactive, nowayout 0' line 'watchdog watchdog0 inactive nowayout=0 timeout=360 daemon=0 identity=Software_Watchdog'
rm "$W/sys/class/watchdog/watchdog0/state" "$W/sys/class/watchdog/watchdog0/timeout" "$W/sys/class/watchdog/watchdog0/identity"; tsut
check 'unreadable attributes: ?' line 'watchdog watchdog0 ? nowayout=0 timeout=? daemon=0 identity=?'
reset; tos; echo iTCO_wdt > "$W/sys/class/watchdog/watchdog0/identity"; tsut
check 'another driver: its identity as one field (a monitoring host FAILs it, R124)' line 'watchdog watchdog0 active nowayout=1 timeout=360 daemon=1 identity=iTCO_wdt'
t toweros-early
reset; tos; echo 'modloop-corrupt' > "$W/run/toweros/early"; tsut
check 'early failed: golden' tgolden early-failed
echo 'stick not found after 60 s' > "$W/run/toweros/early"; tsut
check 'a reason with blanks is one field' line 'early stick_not_found_after_60_s'
rm "$W/run/toweros/early"; tsut
check 'no early file: ?' line 'early ?'
t toweros-stick-check
reset; tos; echo '1790827260 fail 2 toweros-20260901.2 bootx64' > "$W/run/toweros/stick-check"; tsut
check 'stick-check fail (newest of /var/log and /run): golden' tgolden stick-fail
reset; tos; rm "$W/varlog/toweros/stick-check"; echo '3456000.00 10.00' > "$W/proc/uptime"; tsut
check 'stick-check none, up 40 days: golden' tgolden stick-none
reset; tos; printf '%s\n' '1790827300 ok 3 a b c' 'garbage' '17908 maybe 2' '' > "$W/run/toweros/stick-check"; tsut
check 'newest valid line wins; garbage ignored' line 'stick_check 1790827300 ok 3'
reset; tos; rm "$W/varlog/toweros/stick-check"; printf 'garbage\n' > "$W/run/toweros/stick-check"; tsut
check 'only garbage: none' line 'stick_check none'
# R203: a line dated in the future was written by a clock that was ahead: it hides none of the lines after it
reset; tos; printf '%s\n' '4102444800 ok 2 a b' '1790827300 fail 2 bootx64' > "$W/run/toweros/stick-check"; tsut
check 'a fail after an ok dated in the future: the fail' line 'stick_check 1790827300 fail 2'
reset; tos; echo '4102444800 ok 2 a b' > "$W/varlog/toweros/stick-check"; tsut
check 'only a line dated in the future: that one' line 'stick_check 4102444800 ok 2'
echo 1577836800 > "$T/clock"; reset; tos; echo '1790827260 fail 2 bootx64' > "$W/run/toweros/stick-check"
tsut PATH="$T/bin-clock:$PATH"
check 'the clock itself years behind (a boot before NTP), every line in its future: the newest, not none' \
	line 'stick_check 1790827260 fail 2'
t toweros-vm-backup # R164: per source, its newest result line of /var/log and /run; the source last, blanks kept
reset; tos; tsut
check 'three sources, in order of first appearance, newest line each' [ "$(grep '^vm_backup ' "$T/out")" = "$(printf '%s\n' \
	'vm_backup 1790983860 ok nvme/vms/vm1/disk0' 'vm_backup 1790984160 ok nvme/vms/vm3/disk0' \
	'vm_backup 1790984580 ok nvme/vms/win 11/disk0')" ]
check 'never a zfs listing: the only zfs calls are the pools'"'"' used/avail (the replicas are on hdd, which sleeps)' \
	not grep -qv '^get -Hp -o property,value used,available ' "$T/zfs.calls"
echo '1790990000 fail nvme/vms/vm3/disk0 bk-20261003-010000 incr:bk-20261002-233100 written=0 secs=12 send rc 1' \
	> "$W/run/toweros/vm-backup"; tsut
check 'a newer fail in /run wins' line 'vm_backup 1790990000 fail nvme/vms/vm3/disk0'
check 'and keeps its place' [ "$(grep '^vm_backup ' "$T/out" | sed -n 2p)" = 'vm_backup 1790990000 fail nvme/vms/vm3/disk0' ]
check 'the other sources unchanged' line 'vm_backup 1790984580 ok nvme/vms/win 11/disk0'
echo '1790984160 fail nvme/vms/vm3/disk0 bk-20261002-233100 full written=0 secs=0 snapshot' > "$W/run/toweros/vm-backup"; tsut
check 'same epoch: the later file wins' line 'vm_backup 1790984160 fail nvme/vms/vm3/disk0'
echo '1790897760 fail nvme/vms/vm3/disk0 bk-20261001-233100 full written=0 secs=0 snapshot' > "$W/run/toweros/vm-backup"; tsut
check 'an older line does not' line 'vm_backup 1790984160 ok nvme/vms/vm3/disk0'
echo '1790990000 ok nvme/vms/new vm/disk0 bk-20261003-010000 full written=4096 secs=1' > "$W/run/toweros/vm-backup"; tsut
check 'a new source comes last' [ "$(grep '^vm_backup ' "$T/out" | tail -n 1)" = 'vm_backup 1790990000 ok nvme/vms/new vm/disk0' ]
reset; tos; printf '%s\n' 'garbage' '' '17909x ok nvme/vms/vm1/disk0 bk-20261002-233000 full' \
	'1790990000 maybe nvme/vms/vm1/disk0 bk-20261002-233000 full' '1790990000 ok bk-20261002-233000 full written=0 secs=0' \
	'1790990000 ok nvme/vms/vm1/disk0 full written=0 secs=0' '1790990000 ok nvme/vms/vm1/disk0 bk-2026100-233000 full' \
	'1790990000 refused nvme/vms/vm1/disk0 - - not a volume' > "$W/varlog/toweros/vm-backup"; tsut
check 'no valid line (no bk- field, no source, a bad epoch or outcome): none' line 'vm_backup none'
check 'none is one line' [ "$(count '^vm_backup ')" = 1 ]
reset; tos; rm "$W/varlog/toweros/vm-backup"; tsut
check 'no result file: none' line 'vm_backup none'
t toweros-vm-backup-clock # R203: a line dated in the future counts only for a source that has no other
reset; tos; printf '%s\n' '4102444800 ok nvme/vms/vm1/disk0 bk-21000101-000000 incr:bk-20261002-233000 written=0 secs=0' \
	'1790990000 fail nvme/vms/vm1/disk0 bk-20261003-010000 incr:bk-21000101-000000 written=0 secs=0 recv rc 1 (send rc 141)' \
	'4102444800 fail nvme/vms/win 11/disk0 bk-21000101-000000 full written=0 secs=0 snapshot' \
	'4102444800 ok nvme/vms/new vm/disk0 bk-21000101-000000 full written=4096 secs=1' >> "$W/varlog/toweros/vm-backup"; tsut
check 'per source, the newest line that is not in the future; its only line when that is' [ "$(grep '^vm_backup ' "$T/out")" = \
	"$(printf '%s\n' 'vm_backup 1790990000 fail nvme/vms/vm1/disk0' 'vm_backup 1790984160 ok nvme/vms/vm3/disk0' \
	'vm_backup 1790984580 ok nvme/vms/win 11/disk0' 'vm_backup 4102444800 ok nvme/vms/new vm/disk0')" ]
reset; tos; echo 1577836800 > "$T/clock"; tsut PATH="$T/bin-clock:$PATH"
check 'the clock itself years behind (a boot before NTP): each newest line, as with a right clock' \
	[ "$(grep '^vm_backup ' "$T/out")" = "$(grep '^vm_backup ' "$FIX/expected/once-toweros-healthy.report")" ]
printf '#!/bin/sh\nexit 1\n' > "$T/bin/date"; chmod +x "$T/bin/date"; tsut; rm "$T/bin/date"
check 'no clock at all: the same' [ "$(grep '^vm_backup ' "$T/out")" = "$(grep '^vm_backup ' "$FIX/expected/once-toweros-healthy.report")" ]
t toweros-nostick # stick not mounted during a trial
reset; tos; trial; rm -rf "$W/stick/loader"; tsut
check 'stick not mounted: golden' tgolden nostick
reset; tos; rm -f "$W/stick/loader/entries/"*; tsut
check 'no versioned entry: none' line 'boot_entries none'
reset; tos; trial; echo 'ls entries 124' > "$T/hang"; tsut PATH="$T/bin-hang:$PATH"
check 'a hanging stick read times out: error' line 'boot_entries error'
check 'and the trial state is unknown' line 'boot_trial toweros-20261010.1+2-1.conf ?'
check 'and the report ends' [ "$(tail -n 1 "$T/out")" = end ]
t toweros-entries-order
reset; tos; rm -f "$W/stick/loader/entries/"*
entry toweros-20261003.9.conf toweros-20261003.10+3.conf toweros-20261003.10.conf toweros-20261003.2+0-3.conf \
	toweros-20251231.99.conf toweros-00000000.0.conf Toweros-20261003.11.conf toweros-20261003.12.conf.tmp \
	toweros-20261003.13+x.conf other.conf
tsut
check 'newest first, numeric N, counter-less first for one id' line 'boot_entries toweros-20261003.10.conf toweros-20261003.10+3.conf toweros-20261003.9.conf toweros-20261003.2+0-3.conf toweros-20251231.99.conf toweros-00000000.0.conf'
lib=$(cd "$here/.." && pwd)/rootfs/usr/lib/toweros/lib.sh
want=$(TW_STICK="$W/stick" sh -c '. "$1"; entries_list' sh "$lib" | tr '\n' ' ')
check "same list and order as lib.sh's entries_list" [ "boot_entries ${want% }" = "$(grep '^boot_entries ' "$T/out")" ]
t toweros-inputs-from # rebuilt later from older inputs (--inputs-from): two different dates
reset; tos; manifest toweros-20261003.1 2026-12-01T06:15:42Z 2026-10-02T08:30:00Z; tsut
check 'toweros_inputs older than toweros_built: golden' tgolden inputs-from
manifest toweros-20261003.1 '"2024-02-29T23:59:59Z"' "'2000-03-01T00:00:00Z'"; tsut
check 'quoted dates; leap day' line 'toweros_built 1709251199'
check 'quoted dates; 2000-03-01' line 'toweros_inputs 951868800'
manifest toweros-20261003.1 2026-10-03 ''; tsut
check 'date without time: ?' line 'toweros_built ?'
check 'empty date: ?' line 'toweros_inputs ?'
manifest toweros-20261003.1; grep -v '_DATE=' "$W/etc/toweros-manifest" > "$T/m"; cat "$T/m" > "$W/etc/toweros-manifest"; tsut
check 'no date keys: ?' line 'toweros_built ?'
check 'no date keys: inputs ?' line 'toweros_inputs ?'
t toweros-efivars
# the real "efivarfs not mounted" state: /sys/firmware/efi/efivars is an empty sysfs dir, not a missing one
reset; tos; rm -f "$W/efivars/"*; unmount efivarfs; tsut
check 'efivarfs not mounted (empty dir): golden (? without cutting the report)' tgolden noefivars
check 'efivarfs not mounted: exit 0' [ "$rc" = 0 ]
reset; tos; trial; unmount efivarfs; tsut
check 'a trial with efivarfs unmounted: boot_trial ?, not none' line 'boot_trial ?'
check 'efivarfs unmounted: boot_selected ?' line 'boot_selected ?'
check 'efivarfs unmounted: loader_vars ?, not none' line 'loader_vars ?'
reset; tos; tsut TH_EFIVARS="$T/no-efivars"
check 'efivars dir missing: ?' line 'boot_selected ?'
check 'efivars dir missing: loader_vars ?' line 'loader_vars ?'
reset; tos; unmount efivarfs
echo "efivarfs /elsewhere efivarfs rw 0 0" >> "$W/proc/mounts"; tsut
check 'efivarfs mounted elsewhere: ?' line 'boot_trial ?'
reset; tos; rm "$W/proc/mounts"; tsut
check 'no mount table: boot_selected ?' line 'boot_selected ?'
check 'no mount table: loader_vars ?' line 'loader_vars ?'
reset; tos; rm "$W/efivars/LoaderEntrySelected-$GUID"; mkdir "$W/efivars/LoaderEntrySelected-$GUID"; tsut
check 'one unreadable variable: ?' line 'boot_selected ?'
check 'the others still read' line 'boot_trial none'
reset; tos; rm "$W/efivars/LoaderEntrySelected-$GUID"; tsut
check 'no LoaderEntrySelected (not started by sd-boot): none' line 'boot_selected none'
reset; tos; trial; rm "$W/efivars/LoaderBootCountPath-$GUID"; mkdir "$W/efivars/LoaderBootCountPath-$GUID"; tsut
check 'unreadable LoaderBootCountPath: ?' line 'boot_trial ?'
t toweros-other
reset; tos; tsut TH_SHELL="$TH_SHELL -u"
check 'clean under sh -u' tgolden healthy
check 'clean under sh -u: stderr empty' not [ -s "$T/err" ]
reset; tos; sut TH_ETC="$T/etc-nomanifest" TH_PROC="$W/proc" TH_EFIVARS="$W/efivars" TH_STICK="$W/stick" TH_SYS="$W/sys" \
	TH_RUN="$W/run" TH_VARLOG="$W/varlog" th
check 'no manifest: no towerOS lines, even with every source present' [ "$(grep -cE '^(toweros_|boot_selected|boot_trial|boot_entries|loader_vars|cmdline_flags|early|last_shutdown|pstore_records|watchdog|stick_check|vm_backup)' "$T/out")" = 0 ]
T_TOS=$(grep -cE '^(toweros_|boot_selected|boot_trial|boot_entries|loader_vars|cmdline_flags|early|last_shutdown|pstore_records|watchdog|stick_check|vm_backup)' "$FIX/expected/once-toweros-healthy.report")
check 'the healthy golden has the 15 towerOS lines (13 keys, vm_backup once per source)' [ "$T_TOS" = 15 ]
t toweros-stream
reset; tos; L2=$(wc -l < "$FIX/expected/once-toweros-healthy.report")
stream_run $((2 * L2)) "exec env TH_ETC='$W/etc' TH_PROC='$W/proc' TH_EFIVARS='$W/efivars' TH_STICK='$W/stick' TH_SYS='$W/sys' TH_RUN='$W/run' TH_VARLOG='$W/varlog' TH_INTERVAL=1 th stream"
check 'stream: exits' [ "$src" != hung ]
check 'stream: 2 blocks' [ "$(count '^end$')" = 2 ]
check 'stream: the towerOS lines in every block' [ "$(count '^stick_check 1790827200 ok 2$')" = 2 ]
check 'stream: the vm_backup lines in every block' [ "$(count '^vm_backup ')" = 6 ]
t toweros-read-only
reset; tos; trial
snap() { (cd "$W" && find . | LC_ALL=C sort | while read -r f; do if [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum < "$f")"; else printf '%s\n' "$f"; fi; done); }
snap > "$T/snap.before"; tsut; snap > "$T/snap.after"
check 'the towerOS world is unchanged (no file written, removed or touched)' cmp -s "$T/snap.before" "$T/snap.after"

# ---------------------------------------------------------------- read-only
t read-only
check 'wrote nothing in its cwd' [ -z "$(ls -A "$T/cwd")" ]
check 'wrote nothing in TMPDIR' [ -z "$(ls -A "$T/tmpdir")" ]

printf '%s: %d passed, %d failed (script under: %s)\n' "${0##*/}" "$pass" "$fail" "$TH_SHELL"
[ "$fail" -eq 0 ]
