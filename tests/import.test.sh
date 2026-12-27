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
# where its stderr goes in $T/stub/rc-service.fd2. $T/stub/zpool.import.rc.POOL and .err.POOL are one pool's own;
# `zfs list … POOL` prints POOL's lines of $T/stub/zfs.list (no file: rc 1), by mountpoint only when asked to, and
# `zfs mount DS` fails when DS is a line of $T/stub/zfs.nomount; it reads its stdin whole, as a command may. An import of
# POOL does not end while $T/stub/zpool.hang.POOL is there, nor does any `zfs list`, as in the kernel (30 s at most:
# this suite must end)
setup() {
	for s in einfo ewarn eerror ebegin eend logger after before need use; do stub "$s"; done
	stub rc-service 'readlink "/proc/$$/fd/2" > "$T/stub/rc-service.fd2"
r=$(cat "$T/stub/rc-service.rc" 2>/dev/null || echo 0)
[ "$r" = 0 ] || [ ! -f "$T/stub/rc-service.err" ] || cat "$T/stub/rc-service.err" >&2
exit "$r"'
	stub zfs 'case "$1 $2" in
"list "*)
	for p; do :; done
	h=0
	while ls "$T"/stub/zpool.hang.* > /dev/null 2>&1 && [ "$h" -lt 300 ]; do PATH=$REALPATH sleep 0.1; h=$((h + 1)); done
	[ -f "$T/stub/zfs.list" ] || exit 1
	awk -F "\t" -v p="$p" "\$1 == p || index(\$1, p \"/\") == 1" "$T/stub/zfs.list" |
		case "$*" in *"-s mountpoint "*) sort -t "$(printf "\t")" -k 5 ;; *) cat ;; esac
	exit
	;;
"mount "[!-]*) cat > /dev/null; grep -qx "$2" "$T/stub/zfs.nomount" 2> /dev/null || exit 0; echo "cannot mount $2" >&2; exit 1 ;;
esac
for p; do :; done
r=$(cat "$T/stub/zfs.rc.$p" 2> /dev/null || cat "$T/stub/zfs.rc" 2>/dev/null || echo 0)
[ "$r" = 0 ] || [ ! -f "$T/stub/zfs.err" ] || cat "$T/stub/zfs.err" >&2
exit "$r"'
	stub zpool 'case $1 in
list) for p; do :; done
	exit "$(cat "$T/stub/zpool.list.rc.$p" 2> /dev/null || cat "$T/stub/zpool.list.rc" 2> /dev/null || echo 1)" ;;
import) n=$(cat "$T/stub/zpool.import.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$T/stub/zpool.import.n"
	ok=$(cat "$T/stub/zpool.import.ok_at" 2>/dev/null); [ -n "$ok" ] && [ "$n" -ge "$ok" ] && exit 0
	for p; do :; done
	h=0
	while [ -e "$T/stub/zpool.hang.$p" ] && [ "$h" -lt 300 ]; do PATH=$REALPATH sleep 0.1; h=$((h + 1)); done
	r=$(cat "$T/stub/zpool.import.rc.$p" 2> /dev/null || cat "$T/stub/zpool.import.rc" 2>/dev/null || echo 0)
	[ "$r" = 0 ] || [ ! -f "$T/stub/zpool.import.err.$p" ] || { cat "$T/stub/zpool.import.err.$p" >&2; exit "$r"; }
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
# as in a boot, with nvme imported by zfs-import, unless the case says otherwise
ih() {
	[ -e "$T/stub/zpool.list.rc.nvme" ] || echo 0 > "$T/stub/zpool.list.rc.nvme"
	sh "$IH"
}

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
check 'zfs mount -R nvme' called 'zfs mount -R nvme'
check 'probe → import → mount' before 'zpool list -H -o name nvme' "$IMPORT_NVME"
check 'import before mount' before "$IMPORT_NVME" 'zfs mount -R nvme'
check 'one import only' eq "$(ncalls '^zpool import')" 1
check 'never imports hdd here' not called_like 'hdd'

t zi-already-imported
setup
echo 0 > "$T/stub/zpool.list.rc"
zi_start
check 'rc 0' eq $? 0
check 'no import' not called_like '^zpool import'
check 'zfs mount -R nvme' called 'zfs mount -R nvme'
check "started again by hand: no other pool's datasets" eq "$(ncalls '^zfs mount')" 1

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
check 'no zfs mount' not called_like '^zfs'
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
check 'zfs mount -R nvme after the import' before "$IMPORT_NVME" 'zfs mount -R nvme'
check 'the success after retries is logged' logged 'toweros-zfs-import: .*imported .*after 3'

t zi-mount-fails
setup
echo 1 > "$T/stub/zfs.rc"
cp "$T/err.txt" "$T/stub/zfs.err"
zi_start
check 'mount failure returned' test $? -ne 0
check 'logged with zfs'"'"'s stderr' logged "toweros-zfs-import: zfs mount -R nvme failed (rc 1): $ERR\$"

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
check "hdd's datasets mounted after the import" before "$IMPORT_HDD" 'zfs mount -R hdd'
check '...and no other pool'"'"'s' not called 'zfs mount -a'
check 'samba=0 → no samba' not called_like '^rc-service'

t ih-already-imported
setup
echo 0 > "$T/stub/zpool.list.rc"
ih
check 'no import' not called_like '^zpool import'
check 'zfs mount -R hdd' called 'zfs mount -R hdd'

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
check '...with zfs'"'"'s stderr' logged "toweros-zfs-import-hdd: zfs mount -R hdd failed (not fatal): $ERR\$"
check 'samba not started' not called_like '^rc-service'

t ih-nvme # what zfs-import could not mount yet: a dataset whose key a service of the site has loaded since
setup
echo samba=1 > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check "nvme's datasets mounted too, after hdd's, before the servers" in_order '^zfs mount -R hdd$' '^zfs mount -R nvme$' '^rc-service samba start$'
check 'nvme never imported here' not called "$IMPORT_NVME"

t ih-nvme-mount-fails # hdd's mount alone decides about the servers
setup
printf 'samba=1\nnfs=1\n' > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zfs.rc.nvme"
cp "$T/err.txt" "$T/stub/zfs.err"
ih
check 'rc 0' eq $? 0
check 'said, with its stderr' logged "toweros-zfs-import-hdd: zfs mount -R nvme failed (not fatal): $ERR\$"
check 'hdd is mounted' logged 'toweros-zfs-import-hdd: hdd imported and mounted$'
check 'samba and nfs started' in_order '^rc-service samba start$' '^rc-service nfs start$'

t ih-nvme-not-there # nvme is dead: zfs-import has said so
setup
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zpool.list.rc.nvme"
ih
check 'rc 0' eq $? 0
check 'not mounted' not called_like '^zfs .*nvme'
check 'no line for it' not logged 'nvme'
check 'samba started' called 'rc-service samba start'

t ih-hdd-mount-fails-nvme
setup
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zfs.rc.hdd"
ih
check 'rc 0' eq $? 0
check 'nvme mounted all the same' called 'zfs mount -R nvme'
check 'samba not started' not called 'rc-service samba start'

t ih-samba
setup
printf 'tailscale=0\nsamba=1\n' > "$TW_ETC/toweros-features"
ih
check 'rc 0' eq $? 0
check 'rc-service samba start' called 'rc-service samba start'
check 'samba after the mount' before 'zfs mount -R hdd' 'rc-service samba start'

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
check 'nfs after the mount' before 'zfs mount -R hdd' 'rc-service nfs start'
check 'samba first, then nfs' before 'rc-service samba start' 'rc-service nfs start'
check 'no zfs list first: nothing hangs' not called_like '^zfs list'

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

# ================================================================ import-hdd: the site's other pools (R209)
IMPORT='zpool import -N -d /dev/disk/by-id -o cachefile=none'
# imports NAME…: /etc/toweros/import-pools as sections.sh writes it, the pools whose section says import = yes; a second
# of import-hdd's wait for them is 0.05 s here
imports() {
	mkdir -p "$TW_ETC/toweros"
	printf '%s\n' "$@" > "$TW_ETC/toweros/import-pools"
	stub sleep 'PATH=$REALPATH sleep 0.05'
}
# declared NAME…: /etc/toweros/pools, every pool the site declares: a line "NAME<tab>vdevs or -"
declared() { mkdir -p "$TW_ETC/toweros"; for p; do printf '%s\tmirror /dev/disk/by-id/ata-%s-A tank\n' "$p" "$p"; done > "$TW_ETC/toweros/pools"; }
# ds NAME CANMOUNT MOUNTED KEYSTATUS MOUNTPOINT: a line of `zfs list`
ds() { printf '%s\t%s\t%s\t%s\t%s\n' "$@" >> "$T/stub/zfs.list"; }

t ih-other-not-asked # a declared pool whose section does not say import = yes: the boot knows nothing of it
setup
declared nvme hdd tank
echo samba=1 > "$TW_ETC/toweros-features"
ih
check 'hdd alone imported' eq "$(grep '^zpool import' "$T/calls")" "$IMPORT_HDD"
check 'tank not even asked for' not called_like tank
check 'nothing waited for' not called_like '^sleep'
check 'samba started' called 'rc-service samba start'

t ih-other-pools
setup
declared nvme hdd tank old media.2
imports tank media.2
printf 'samba=1\nnfs=1\n' > "$TW_ETC/toweros-features"
ds 'tank/a b' on no available '/mnt/tank/a b'
ds tank on no - /mnt/tank
ds tank/c on no - /mnt/tank/c
ih
check 'rc 0' eq $? 0
check 'each its own command, hdd first' in_order "^$IMPORT hdd\$" '^zfs mount -R hdd$' "^$IMPORT tank\$" "^$IMPORT media.2\$"
check 'three imports: no pool but those asked for' eq "$(ncalls '^zpool import')" 3
check 'never forced' not called_like '^zpool import.* -f'
check 'its datasets mounted, one by one' called 'zfs mount tank'
check '...a name with a blank too' called 'zfs mount tank/a b'
check '...parents first, whatever the order they were made in' in_order '^zfs mount tank$' '^zfs mount tank/a b$' '^zfs mount tank/c$'
check '...after its import' before "$IMPORT tank" 'zfs mount tank'
check "none of it by hdd's own mount" not called 'zfs mount -a'
check 'samba and nfs after the last pool' in_order "^$IMPORT media.2\$" '^rc-service samba start$' '^rc-service nfs start$'
check 'logged' logged 'toweros-zfs-import-hdd: tank imported$'
check 'not waited for once they are done' [ "$(ncalls '^sleep 1$')" -lt 120 ]
check '...nor said to be late' not logged 'has not ended'

t ih-other-already-imported
setup
echo 0 > "$T/stub/zpool.list.rc"
imports tank
ds tank on no - /mnt/tank
ds tank/m on yes - /mnt/tank/m
ih
check 'no import' not called_like '^zpool import'
check 'mounted' called 'zfs mount tank'
check 'not one that is mounted' not called 'zfs mount tank/m'

t ih-other-fails # one pool's failure stops neither the next nor the servers
setup
imports tank media
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zpool.import.rc.tank"
cp "$T/err.txt" "$T/stub/zpool.import.err.tank"
ds media on no - /mnt/media
ih
check 'rc 0 (never fatal)' eq $? 0
check 'logged with its stderr' logged "toweros-zfs-import-hdd: zpool import of tank failed; tank stays unavailable (not fatal): $ERR\$"
check 'nothing of tank asked or mounted' not called_like '^zfs .*tank'
check 'the next pool imported' called "$IMPORT media"
check 'samba started' called 'rc-service samba start'

t ih-other-foreign # last used by another system: never forced, and the log says what to do
setup
imports tank
echo 1 > "$T/stub/zpool.import.rc.tank"
printf '%s\n' "cannot import 'tank': pool was previously in use from another system." \
	'Last accessed by nas (hostid=deadbeef) at Mon Dec  7 10:00:00 2026' \
	"The pool can be imported, use 'zpool import -f' to import the pool." > "$T/stub/zpool.import.err.tank"
ih
check 'one try, not forced' eq "$(grep '^zpool import' "$T/calls" | sed 1d)" "$IMPORT tank"
check 'the way out' logged 'if no other system uses it, once by hand: zpool import -f -N tank, then reboot)$'

t ih-other-without-hdd # hdd missing: no servers, as ever, and the other pools all the same
setup
imports tank
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zpool.import.rc.hdd"
ds tank on no - /mnt/tank
ih
check 'rc 0' eq $? 0
check 'tank imported' called "$IMPORT tank"
check 'tank mounted' called 'zfs mount tank'
check 'no servers' not called_like '^rc-service'

t ih-other-hdd-mount-fails
setup
imports tank
echo samba=1 > "$TW_ETC/toweros-features"
echo 1 > "$T/stub/zfs.rc"
ih
check 'tank imported' called "$IMPORT tank"
check 'no servers' not called_like '^rc-service'

t ih-other-noimport
setup
fx_cmdline 'toweros.noimport'
imports tank
ih
check 'no zpool call' not called_like '^zpool'

t ih-other-mounts # what `zfs mount -a` would mount, but nothing that hides the running system
setup
imports tank
n=0
for m in / /mnt /mnt/nvme /mnt/nvme/vms /mnt/hdd /mnt/hdd/backups /mnt/user /mnt/user/x /etc /etc/ssh /usr /usr/local \
	/var/lib/libvirt /root /root/.ssh /run /tmp /media/stick /lib/firmware /lib64 /bin /sbin /dev /proc /sys /.modloop \
	/init /mnt/../etc /mnt/tank/../../etc //etc /mnt/./hdd /etc/ /mnt/; do
	n=$((n + 1))
	ds "tank/bad$n" on no - "$m"
done
for m in /mnt/tank /mnt/tank/etc /mnt/hdd2 /mnt/nvme-old /tank /srv/media /home/x /opt/x /etcetera /mnt/tank/..x /mnt/t/; do
	n=$((n + 1))
	ds "tank/good$n" on no - "$m"
done
ds tank/off off no - /mnt/tank/off
ds tank/noauto noauto no - /mnt/tank/noauto
ds tank/legacy on no - legacy
ds tank/none on no - none
ds tank/locked on no unavailable /mnt/tank/locked
ds tank/z on no - /mnt/tank/z
printf '%s\n' tank/z > "$T/stub/zfs.nomount"
ih
check 'none that hides a part of the system, or of nvme or hdd' not called_like '^zfs mount tank/bad'
check 'each said' eq "$(grep -c 'toweros-zfs-import-hdd: tank/bad.* is not mounted' "$TW_KMSG")" 33
check '...with its mountpoint' logged 'toweros-zfs-import-hdd: tank/bad9 is not mounted: its mountpoint /etc would hide'
check 'the others mounted' eq "$(ncalls '^zfs mount tank/good')" 11
check 'not what mount -a leaves out' not called_like '^zfs mount tank/\(off\|noauto\|legacy\|none\|locked\)'
check 'a mount that fails is said' logged 'toweros-zfs-import-hdd: zfs mount of tank/z failed (not fatal): cannot mount tank/z$'

t ih-other-hangs # an import whose disk does not answer cannot be killed, and every zfs command waits for it, nfs's own too
setup
imports tank
printf 'samba=1\nnfs=1\n' > "$TW_ETC/toweros-features"
ds tank on no - /mnt/tank
: > "$T/stub/zpool.hang.tank"
stub sleep
ih &
ih_pid=$!
n=0
while ! called 'rc-service samba start' && [ "$n" -lt 100 ]; do "$SLEEP_BIN" 0.1; n=$((n + 1)); done
check 'samba started, tank still being imported' called 'rc-service samba start'
check '...after 120 s' eq "$(ncalls '^sleep 1$')" 120
check 'said why' logged 'toweros-zfs-import-hdd: the import of the other pools has not ended after 120 s: samba starts now, nfs once zfs answers$'
"$SLEEP_BIN" 0.5
check 'nfs not started: stuck in its start, it would hold up a shutdown' not called 'rc-service nfs start'
check 'tank not imported yet' not logged 'tank imported'
rm "$T/stub/zpool.hang.tank"
wait "$ih_pid"
check 'rc 0' eq $? 0
check 'the disk answers: nfs started' called 'rc-service nfs start'
n=0
while ! called 'zfs mount tank' && [ "$n" -lt 50 ]; do "$SLEEP_BIN" 0.1; n=$((n + 1)); done
check '...tank imported and mounted all the same' called 'zfs mount tank'
"$SLEEP_BIN" 0.3 # the import's last lines, before the next case resets $T

t ih-other-no-list
setup
imports tank media
ds media on no - /mnt/media
stub zfs 'case "$*" in *list*tank) exit 1 ;; esac; exit 0'
ih
check 'zfs list failing is said' logged 'toweros-zfs-import-hdd: zfs list of tank failed; none of it is mounted'
check 'the next pool' called "$IMPORT media"

finish
