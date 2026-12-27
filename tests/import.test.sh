#!/bin/sh
# tests/import.test.sh: zfs-import (design §3.7) and zfs-import-hdd + import-hdd (§3.8). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh import
. "$(dirname "$0")/harness.sh"

ZI=$ROOT/rootfs/etc/init.d/zfs-import
ZH=$ROOT/rootfs/etc/init.d/zfs-import-hdd
IH=$ROOT/rootfs/usr/libexec/toweros/import-hdd

IMPORT_NVME='zpool import -N -d /dev/disk/by-id -o cachefile=none nvme'
IMPORT_HDD='zpool import -N -d /dev/disk/by-id -o cachefile=none hdd'

# per-case stubs: OpenRC helpers, zfs, logger, rc-service; zpool with separate list/import outcomes
# ($T/stub/zpool.list.rc: default 1 = not imported; $T/stub/zpool.import.rc: default 0). A failing import, zfs or
# rc-service prints $T/stub/zpool.import.err, zfs.err or rc-service.err on stderr, when there is one; rc-service keeps
# where its stderr goes in $T/stub/rc-service.fd2
setup() {
	for s in einfo ewarn eerror ebegin eend logger after before need use; do stub "$s"; done
	stub rc-service 'readlink "/proc/$$/fd/2" > "$T/stub/rc-service.fd2"
r=$(cat "$T/stub/rc-service.rc" 2>/dev/null || echo 0)
[ "$r" = 0 ] || [ ! -f "$T/stub/rc-service.err" ] || cat "$T/stub/rc-service.err" >&2
exit "$r"'
	stub zfs 'r=$(cat "$T/stub/zfs.rc" 2>/dev/null || echo 0)
[ "$r" = 0 ] || [ ! -f "$T/stub/zfs.err" ] || cat "$T/stub/zfs.err" >&2
exit "$r"'
	stub zpool 'case $1 in
list) exit "$(cat "$T/stub/zpool.list.rc" 2>/dev/null || echo 1)" ;;
import) n=$(cat "$T/stub/zpool.import.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$T/stub/zpool.import.n"
	ok=$(cat "$T/stub/zpool.import.ok_at" 2>/dev/null); [ -n "$ok" ] && [ "$n" -ge "$ok" ] && exit 0
	r=$(cat "$T/stub/zpool.import.rc" 2>/dev/null || echo 0)
	[ "$r" = 0 ] || [ ! -f "$T/stub/zpool.import.err" ] || cat "$T/stub/zpool.import.err" >&2
	exit "$r" ;;
esac'
}
# the stderr of a failing command (zpool's, say): its last two lines with text, as lib.sh's tw_try gives them
printf '%s\n' "cannot import 'X': no such pool available" '' 'the pool may be active on another system' > "$T/err.txt"
ERR="cannot import 'X': no such pool available | the pool may be active on another system"
zi_start() ( . "$ZI" > /dev/null; start )
zi_depend() ( unset -f before; . "$ZI" > /dev/null; depend )
zh_start() ( . "$ZH" > /dev/null; start )
zh_depend() ( unset -f before; . "$ZH" > /dev/null; depend )
ih() { sh "$IH"; }

# ================================================================ zfs-import
t zi-noimport-cmdline
setup
fx_cmdline 'quiet toweros.noimport'
zi_start
check 'rc 0' eq $? 0
check 'no zpool call' not called_like '^zpool'
check 'no zfs call' not called_like '^zfs'
check 'einfo says skipped' called_like '^einfo .*noimport'

t zi-noimport-runfile
setup
touch "$TW_RUN/toweros.noimport"
zi_start
check 'rc 0' eq $? 0
check 'no zpool call' not called_like '^zpool'
check 'no zfs call' not called_like '^zfs'

t zi-hold-is-not-noimport
setup
fx_cmdline 'toweros.hold'
zi_start
check 'hold still imports' called "$IMPORT_NVME"

t zi-import
setup
zi_start
check 'rc 0' eq $? 0
check 'probe argv' called 'zpool list -H -o name nvme'
check 'exact import argv' called "$IMPORT_NVME"
check 'zfs mount -a' called 'zfs mount -a'
check 'probe → import → mount' before 'zpool list -H -o name nvme' "$IMPORT_NVME"
check 'import before mount' before "$IMPORT_NVME" 'zfs mount -a'
check 'one import only' eq "$(ncalls '^zpool import')" 1
check 'never imports hdd here' not called_like 'hdd'

t zi-already-imported
setup
echo 0 > "$T/stub/zpool.list.rc"
zi_start
check 'rc 0' eq $? 0
check 'no import' not called_like '^zpool import'
check 'zfs mount -a' called 'zfs mount -a'

t zi-import-fails
setup
echo 1 > "$T/stub/zpool.import.rc"
cp "$T/err.txt" "$T/stub/zpool.import.err"
zi_start
check 'rc 1' eq $? 1
check 'eerror' called_like '^eerror'
check '...with zpool'"'"'s stderr' called_like "^eerror zpool import of nvme failed (7 tries over 30 s): $ERR\$"
check 'logged with it' logged "toweros-zfs-import: zpool import of nvme failed (7 tries over 30 s): $ERR\$"
check 'each retry with it' logged "toweros-zfs-import: zpool import of nvme failed (try 1): $ERR: retry in 5 s\$"
check 'no zfs mount -a' not called_like '^zfs'
# a by-id race right after udev-settle is transient: the import is retried every 5 s for 30 s before it fails
check 'the import was tried 7 times (0, 5, …, 30 s)' eq "$(ncalls '^zpool import')" 7
check '5 s between tries' eq "$(grep '^sleep' "$T/calls" | sort -u)" 'sleep 5'
check 'the retries are logged' logged 'toweros-zfs-import: .*retry'

t zi-import-retries-then-succeeds
setup
echo 1 > "$T/stub/zpool.import.rc"
echo 3 > "$T/stub/zpool.import.ok_at"
zi_start
check 'rc 0' eq $? 0
check 'three tries' eq "$(ncalls '^zpool import')" 3
check 'two sleeps' eq "$(ncalls '^sleep 5')" 2
check 'zfs mount -a after the import' before "$IMPORT_NVME" 'zfs mount -a'
check 'the success after retries is logged' logged 'toweros-zfs-import: .*imported .*after 3'

t zi-mount-fails
setup
echo 1 > "$T/stub/zfs.rc"
cp "$T/err.txt" "$T/stub/zfs.err"
zi_start
check 'mount failure returned' test $? -ne 0
check 'logged with zfs'"'"'s stderr' logged "toweros-zfs-import: zfs mount -a failed (rc 1): $ERR\$"

t zi-depend
setup
zi_depend
check 'after udev-settle' called 'after udev-settle'
check 'before tower-state' called 'before tower-state'
check 'no need' not called_like '^need'
check 'no stop(): no export at shutdown' not sh -c '. "$1" >/dev/null; command -v stop' x "$ZI"

# ================================================================ zfs-import-hdd (init script)
t zh-start
setup
# the setsid stub logs its argv, then blocks for 2 real seconds before leaving a marker: start() must return
# while it still runs (a missing `&` makes zh_start wait for it), and the argv is read only once it is logged
stub setsid 'PATH=$REALPATH sleep 2; echo done > "$T/zh.done"'
rm -f "$T/zh.done"
zh_start
check 'rc 0' eq $? 0
check 'start() returned while the program still runs' not test -e "$T/zh.done"
wait_for "$T/calls"
check 'program backgrounded through setsid' called 'setsid /usr/libexec/toweros/import-hdd'
wait_for "$T/zh.done" 5 # let the background stub finish before the next case resets $T
check 'nothing imported inline' not called_like '^zpool'

t zh-depend
setup
zh_depend
check 'after libvirtd' called 'after libvirtd'
check 'no need' not called_like '^need'

# ================================================================ import-hdd (program)
t ih-noimport
setup
fx_cmdline 'toweros.noimport'
echo samba=1 > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check 'no zpool call' not called_like '^zpool'
check 'no zfs call' not called_like '^zfs'
check 'no samba' not called_like '^rc-service'

t ih-noimport-runfile
setup
touch "$TW_RUN/toweros.noimport"
ih
check 'no zpool call' not called_like '^zpool'

t ih-import
setup
printf 'samba=0\ntailscale=0\n' > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check 'probe argv' called 'zpool list -H -o name hdd'
check 'exact import argv for hdd' called "$IMPORT_HDD"
check 'never "import nvme hdd"' not called_like 'import.*nvme'
check 'one import only' eq "$(ncalls '^zpool import')" 1
check 'zfs mount -a after the import' before "$IMPORT_HDD" 'zfs mount -a'
check 'samba=0 → no samba' not called_like '^rc-service'

t ih-already-imported
setup
echo 0 > "$T/stub/zpool.list.rc"
ih
check 'no import' not called_like '^zpool import'
check 'zfs mount -a' called 'zfs mount -a'

t ih-import-fails
setup
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zpool.import.rc"
cp "$T/err.txt" "$T/stub/zpool.import.err"
ih
check 'rc 0 (never fatal)' eq $? 0
check 'logged to syslog' called_like '^logger -t zfs-import-hdd '
check 'logged to kmsg' logged 'toweros-zfs-import-hdd: '
check '...with zpool'"'"'s stderr' logged "toweros-zfs-import-hdd: zpool import of hdd failed; hdd stays unavailable (not fatal): $ERR\$"
check '...in syslog too' called "logger -t zfs-import-hdd zpool import of hdd failed; hdd stays unavailable (not fatal): $ERR"
check 'no zfs mount -a' not called_like '^zfs'
check 'samba not started' not called_like '^rc-service'

t ih-mount-fails
setup
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zfs.rc"
cp "$T/err.txt" "$T/stub/zfs.err"
ih
check 'rc 0 (never fatal)' eq $? 0
check 'logged to syslog' called_like '^logger -t zfs-import-hdd '
check 'logged to kmsg' logged 'toweros-zfs-import-hdd: '
check '...with zfs'"'"'s stderr' logged "toweros-zfs-import-hdd: zfs mount -a after the hdd import failed (not fatal): $ERR\$"
check 'samba not started' not called_like '^rc-service'

t ih-samba
setup
printf 'tailscale=0\nsamba=1\n' > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check 'rc-service samba start' called 'rc-service samba start'
check 'samba after the mount' before 'zfs mount -a' 'rc-service samba start'

t ih-samba-fails
setup
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/rc-service.rc"
printf ' * Starting samba ...\n * ERROR: samba failed to start\n' > "$T/stub/rc-service.err"
ih
check 'rc 0 (never fatal)' eq $? 0
check 'samba failure logged' called_like '^logger -t zfs-import-hdd .*samba'
# a server rc-service starts keeps the stderr it is given for life: never tw_try's file, which is deleted
check '...without its stderr' logged 'toweros-zfs-import-hdd: rc-service samba start failed$'
check "...which is not tw_try's file" not grep -q 'stderr\.' "$T/stub/rc-service.fd2"

t ih-nfs
setup
printf 'samba=1\nnfs=1\ntailscale=0\n' > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check 'rc-service nfs start' called 'rc-service nfs start'
check 'nfs after the mount' before 'zfs mount -a' 'rc-service nfs start'
check 'samba first, then nfs' before 'rc-service samba start' 'rc-service nfs start'

t ih-nfs-off
setup
printf 'samba=1\nnfs=0\n' > "$TW_ETC/toweros-features"
ih
check 'nfs=0: no nfs start' not called 'rc-service nfs start'
check 'samba still started' called 'rc-service samba start'

t ih-nfs-fails
setup
echo nfs=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/rc-service.rc"
ih
check 'rc 0 (never fatal)' eq $? 0
check 'nfs failure logged' called_like '^logger -t zfs-import-hdd .*nfs'

t ih-nfs-not-without-hdd
setup
echo nfs=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zpool.import.rc"
ih
check 'nfs not started when hdd fails' not called_like '^rc-service'

t ih-no-features-file
setup
ih
check 'rc 0' eq $? 0
check 'imported' called "$IMPORT_HDD"
check 'no samba' not called_like '^rc-service'

t ih-samba-near-miss
setup
printf 'samba=10\n#samba=1\nxsamba=1\n' > "$TW_ETC/toweros-features"
ih
check 'only an exact samba=1 line counts' not called_like '^rc-service'

finish
