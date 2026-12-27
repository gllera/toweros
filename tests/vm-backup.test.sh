#!/bin/sh
# tests/vm-backup.test.sh: rootfs/usr/local/sbin/tower-vm-backup (design §3.14, R147, R150, R164), under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh vm-backup
# zfs is a stub over files in $T/zfs: ds.<name> (the dataset exists), type.<name>, snaps.<name> (one snapshot name
# per line, in the order they were made), head.<name> (the last snapshot received: the dataset's content is that one's,
# even once it is destroyed); list -t snapshot prints them as they were made with -s createtxg, else in no promised
# order (here by name); send prints one line, recv reads it and records the snapshot. As zfs does, snapshot and recv
# refuse a name the dataset has, send -i a base it has not, recv an incremental onto any content but its base's (DST's
# latest) and a full stream onto a dataset that exists; each case breaks one thing. Knobs in $T/stub: send.rc (send
# fails before its stream), send.big (send's stream goes on for 4 MiB, more than a pipe holds, as a real one: a recv
# that stops reading kills it with SIGPIPE), send.endrc (send's status after its whole stream), recv.rc (recv fails
# once it read the first line).
. "$(dirname "$0")/harness.sh"
SUT=$ROOT/rootfs/usr/local/sbin/tower-vm-backup
SRC=nvme/vms/vm1/disk0 DST=hdd/backups/vms/vm1/disk0
S=nvme_vms_vm1_disk0 D=hdd_backups_vms_vm1_disk0
NEW=bk-20261016-013000
ZFS_BODY='Z=$T/zfs
enc() { printf "%s" "$1" | tr / _; }
for a; do n=$a; done
case $1 in
get) case " $* " in
	*" written "*) echo 4096 ;;
	*) [ -f "$Z/ds.$(enc "$n")" ] || exit 1; cat "$Z/type.$(enc "$n")" 2> /dev/null || echo filesystem ;;
	esac ;;
list) [ -f "$Z/ds.$(enc "$n")" ] || exit 1
	case " $* " in
	*" -t snapshot "*) o=sort; case " $* " in *" -s createtxg "*) o=cat ;; esac
		$o "$Z/snaps.$(enc "$n")" 2> /dev/null | sed "s|^|$n@|" ;;
	*) echo "$n" ;;
	esac ;;
snapshot) rc=$(cat "$T/stub/snapshot.rc" 2> /dev/null || echo 0); [ "$rc" = 0 ] || exit "$rc"
	f=$Z/snaps.$(enc "${2%@*}"); ! grep -qxF "${2#*@}" "$f" 2> /dev/null || exit 1; echo "${2#*@}" >> "$f" ;;
destroy) f=$Z/snaps.$(enc "${2%@*}"); grep -vxF "${2#*@}" "$f" > "$f.n"; mv "$f.n" "$f" ;;
create) : > "$Z/ds.$(enc "$n")" ;;
send) rc=$(cat "$T/stub/send.rc" 2> /dev/null || echo 0); [ "$rc" = 0 ] || exit "$rc"; b=-
	[ "$3" != -i ] || { b=${4#@}; grep -qxF "$b" "$Z/snaps.$(enc "${n%@*}")" || exit 1; }
	echo "STREAM $b $n"
	[ ! -f "$T/stub/send.big" ] || exec dd if=/dev/zero bs=65536 count=64 2> /dev/null
	exit "$(cat "$T/stub/send.endrc" 2> /dev/null || echo 0)" ;;
recv) read -r _ b s; rc=$(cat "$T/stub/recv.rc" 2> /dev/null || echo 0)
	[ "$rc" = 0 ] && [ -n "$s" ] || exit 1
	d=$(enc "$n") s=${s#*@}; ! grep -qxF "$s" "$Z/snaps.$d" 2> /dev/null || exit 1
	if [ "$b" = - ]; then [ ! -f "$Z/ds.$d" ] || exit 1
	else grep -qxF "$b" "$Z/snaps.$d" && [ "$(cat "$Z/head.$d")" = "$b" ] || exit 1; fi
	: > "$Z/ds.$d"; echo "$s" >> "$Z/snaps.$d"; echo "$s" > "$Z/head.$d" ;;
*) exit 1 ;;
esac'

world() { # world [SRC-SNAP…]: SRC a volume with those snapshots, DST's grandparent present, DST absent, /var/log the dataset
	rm -rf "$T/zfs"
	mkdir -p "$T/zfs" "$TW_PROC/self"
	printf 'tmpfs / tmpfs rw 0 0\nnvme/sys/log %s zfs rw 0 0\n' "$TW_VARLOG" > "$TW_PROC/self/mounts"
	echo volume > "$T/zfs/type.$S"
	: > "$T/zfs/ds.$S"
	: > "$T/zfs/ds.hdd_backups_vms"
	for _s; do echo "$_s" >> "$T/zfs/snaps.$S"; done
	stub zfs "$ZFS_BODY"
}
dst() { # dst SNAP…: DST exists with those snapshots, its content the last bk- one's
	: > "$T/zfs/ds.$D"
	for _s; do echo "$_s" >> "$T/zfs/snaps.$D"; case $_s in bk-*) echo "$_s" > "$T/zfs/head.$D" ;; esac; done
}
run() { TW_BK_STAMP=${STAMP-20261016-013000} sh "$SUT" "$@" > "$T/out" 2> "$T/err"; rc=$?; }
nights() { # nights STAMP…: a run at each stamp, all of them ok
	for _s; do
		STAMP=$_s run $SRC $DST
		[ "$rc" = 0 ] || { echo "    $_s: rc $rc: $(tail -n 1 "$TW_VARLOG/toweros/vm-backup")"; return 1; }
	done
}
snaps() { cat "$T/zfs/snaps.$1" 2> /dev/null | tr '\n' ' '; }
res() { grep -q -- "$1" "$TW_VARLOG/toweros/vm-backup"; }
no_result() { [ ! -e "$TW_VARLOG/toweros/vm-backup" ] && [ ! -e "$TW_RUN/toweros/vm-backup" ]; }

t first-full
world
run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'the snapshot' called "zfs snapshot $SRC@$NEW"
check 'DST parent created' called "zfs create -p ${DST%/*}"
check 'a full raw stream' called "zfs send -w $SRC@$NEW"
check 'received read-only, no device' called "zfs recv -u -o readonly=on -o volmode=none $DST"
check 'DST has the snapshot' eq "$(snaps $D)" "$NEW "
check 'result ok … full' res "^[0-9]* ok $SRC $NEW full written=4096 secs=[0-9]*$"
check 'nothing logged' not [ -s "$TW_KMSG" ]
check 'nothing destroyed' not called_like '^zfs destroy'

t incremental-from-newest-common
world bk-20261014-013000 bk-20261015-013000 bk-20261015-120000
dst bk-20261014-013000 bk-20261015-013000
run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'incremental from the newest snapshot both have' called "zfs send -w -i @bk-20261015-013000 $SRC@$NEW"
check 'no create' not called_like '^zfs create'
check 'result incr' res " ok $SRC $NEW incr:bk-20261015-013000 "
check 'SRC keeps 3 (the newest)' eq "$(snaps $S)" "bk-20261015-013000 bk-20261015-120000 $NEW "
check 'oldest destroyed on SRC' called "zfs destroy $SRC@bk-20261014-013000"
check 'DST keeps all (30)' eq "$(snaps $D)" "bk-20261014-013000 bk-20261015-013000 $NEW "

t prune-knobs-and-foreign-snapshots
world manual bk-20261013-013000 bk-20261014-013000 bk-20261015-013000
dst bk-20261013-013000 bk-20261014-013000 bk-20261015-013000 pre-zvol
TW_BK_KEEP_SRC=1 TW_BK_KEEP_DST=2 run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'SRC keeps only the newest snapshot and the foreign one' eq "$(snaps $S)" "manual $NEW "
check 'DST keeps 2 and the foreign snapshot' eq "$(snaps $D)" "bk-20261015-013000 pre-zvol $NEW "
check 'no foreign snapshot destroyed' not called_like '^zfs destroy .*@\(manual\|pre-zvol\)$'

t clock-ahead-one-night # R203: the snapshots go by the order they were made in, whatever the clock had stamped on them
world
check 'three nights, one of 2031, three nights: each ok' nights 20261014-013000 20261015-013000 20261016-013000 \
	20310101-013000 20261017-013000 20261018-013000 20261019-013000
check 'the night after: incremental from the one stamped 2031' called "zfs send -w -i @bk-20310101-013000 $SRC@bk-20261017-013000"
check 'the next: from the newest made, not the greatest stamp' called "zfs send -w -i @bk-20261017-013000 $SRC@bk-20261018-013000"
check 'SRC keeps the 3 made last' eq "$(snaps $S)" 'bk-20261017-013000 bk-20261018-013000 bk-20261019-013000 '

t clock-behind-one-night
world
export TW_BK_KEEP_SRC=2 TW_BK_KEEP_DST=2
check 'two nights, one of 2020: each ok' nights 20261015-013000 20261016-013000 20200101-013000
check 'prune kept the one just sent on SRC' eq "$(snaps $S)" 'bk-20261016-013000 bk-20200101-013000 '
check '... and on DST' eq "$(snaps $D)" 'bk-20261016-013000 bk-20200101-013000 '
check 'the next night: ok' nights 20261017-013000
check '... incremental from the one stamped 2020' called "zfs send -w -i @bk-20200101-013000 $SRC@bk-20261017-013000"
unset TW_BK_KEEP_SRC TW_BK_KEEP_DST

t stamp-given-before # the clock was ahead, or went back: DST still has a snapshot of this stamp, which SRC has pruned
world bk-20261014-013000 bk-20261015-013000
dst $NEW bk-20261014-013000 bk-20261015-013000
printf '%s\n' 20261016-013000 20261016-013001 > "$T/stub/stamps"
stub date 'case $1 in -u) head -n 1 "$T/stub/stamps"; sed -i 1d "$T/stub/stamps" ;; *) PATH=$REALPATH exec date "$@" ;; esac'
STAMP='' run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'the next free stamp' called "zfs send -w -i @bk-20261015-013000 $SRC@bk-20261016-013001"
check 'no second snapshot of that name' not called "zfs snapshot $SRC@$NEW"

t stamp-never-free
world bk-20261015-013000
dst $NEW bk-20261015-013000
run $SRC $DST
check 'exit 2' eq "$rc" 2
check 'says why' grep -q "$NEW exists already on $SRC or $DST" "$T/err"
check 'nothing written' not called_like '^zfs \(snapshot\|send\|recv\|create\|destroy\)'
check 'no result line' no_result
check 'logged' logged "toweros-vm-backup: $SRC → $DST refused: $NEW exists already on $SRC or $DST"

t keep-0-means-1
world bk-20261015-013000
TW_BK_KEEP_SRC=0 run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'the new snapshot is always kept' eq "$(snaps $S)" "$NEW "

t no-common-base
world bk-20261015-013000
dst bk-20261010-013000
run $SRC $DST
check 'exit 2' eq "$rc" 2
check 'says why' grep -q 'no bk- snapshot in common' "$T/err"
check 'nothing written' not called_like '^zfs \(snapshot\|send\|recv\|create\|destroy\)'
check 'no result line' no_result
check 'one kmsg line (R164)' logged "toweros-vm-backup: $SRC → $DST refused: $DST exists with no bk- snapshot in common"
check 'only one' eq "$(wc -l < "$TW_KMSG")" 1

t filesystem-source # a VM whose disk is an image file on a filesystem: the same stream; its replica never mounts by itself
world bk-20261015-013000
echo filesystem > "$T/zfs/type.$S"
dst bk-20261015-013000
run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'incremental, raw' called "zfs send -w -i @bk-20261015-013000 $SRC@$NEW"
check 'received read-only, mounted only by hand' called "zfs recv -u -o readonly=on -o canmount=noauto $DST"
check 'no volume property' not called_like 'volmode'
check 'result ok' res "^[0-9]* ok $SRC $NEW incr:bk-20261015-013000 written=4096 secs=[0-9]*$"

t no-such-source
world
rm "$T/zfs/ds.$S" "$T/zfs/type.$S"
run $SRC $DST
check 'exit 2' eq "$rc" 2
check 'says why' grep -q 'is not a volume or a filesystem' "$T/err"
check 'no snapshot' not called_like '^zfs snapshot'
check 'no result line' no_result
check 'logged' logged "toweros-vm-backup: $SRC → $DST refused: $SRC is not a volume or a filesystem"

t lock-held
world
echo 1 > "$T/stub/flock.rc"
run $SRC $DST
check 'exit 2' eq "$rc" 2
check 'flock -n on fd 9' called 'flock -n 9'
check 'no snapshot' not called_like '^zfs snapshot'
check 'no result line' no_result
check 'logged: a night of this source is skipped' logged "refused: another run holds $TW_RUN/toweros/vm-backup.lock"

t pool-not-imported
world
echo 1 > "$T/stub/zpool.rc"
run $SRC $DST
check 'exit 2' eq "$rc" 2
check 'asked for the pool' called 'zpool list -H -o name hdd'
check 'no snapshot' not called_like '^zfs snapshot'
check 'no result line' no_result
check 'logged' logged "toweros-vm-backup: $SRC → $DST refused: pool hdd is not imported"

t usage
world
run; check 'no args: 2' eq "$rc" 2
run $SRC; check 'one arg: 2' eq "$rc" 2
run vm1 $DST; check 'a pool-less name: 2' eq "$rc" 2
check 'nothing done' not called_like '^zfs'
check 'usage logs nothing' not [ -s "$TW_KMSG" ]

t send-fails
world bk-20261015-013000
dst bk-20261015-013000
echo 1 > "$T/stub/send.rc"
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'the new snapshot is undone' called "zfs destroy $SRC@$NEW"
check 'SRC as before' eq "$(snaps $S)" "bk-20261015-013000 "
check 'DST as before' eq "$(snaps $D)" "bk-20261015-013000 "
# no stream at all: recv fails too (as zfs recv on empty input), and is named first, with the send's rc
check 'result fail' res " fail $SRC $NEW incr:bk-20261015-013000 written=0 secs=[0-9]* recv rc 1 (send rc 1)$"
check 'logged' logged "toweros-vm-backup: $SRC → $DST failed: recv rc 1 (send rc 1)"

t recv-fails
world
echo 1 > "$T/stub/recv.rc"
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'the new snapshot is undone' called "zfs destroy $SRC@$NEW"
check 'result fail recv' res " fail $SRC $NEW full written=0 secs=[0-9]* recv rc 1 (send rc 0)$"

t recv-dies-early # DST diverged or full: recv stops at once and the send dies of SIGPIPE; the record names recv
world bk-20261015-013000
dst bk-20261015-013000
: > "$T/stub/send.big"; echo 1 > "$T/stub/recv.rc"
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'the new snapshot is undone' called "zfs destroy $SRC@$NEW"
check 'DST as before' eq "$(snaps $D)" "bk-20261015-013000 "
check 'result fail recv, the send'"'"'s rc after it' \
	res " fail $SRC $NEW incr:bk-20261015-013000 written=0 secs=[0-9]* recv rc 1 (send rc [1-9][0-9]*)$"
check 'logged as recv' logged "toweros-vm-backup: $SRC → $DST failed: recv rc 1 (send rc [1-9][0-9]*)"

t send-fails-after-dst-received # DST has the new snapshot: SRC keeps it, the next run's common base
world bk-20261015-013000
dst bk-20261015-013000
echo 1 > "$T/stub/send.endrc"
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'result fail send' res " fail $SRC $NEW incr:bk-20261015-013000 written=0 secs=[0-9]* send rc 1$"
check 'DST received the new snapshot' eq "$(snaps $D)" "bk-20261015-013000 $NEW "
check 'SRC keeps it' eq "$(snaps $S)" "bk-20261015-013000 $NEW "
check 'not destroyed' not called "zfs destroy $SRC@$NEW"
rm "$T/stub/send.endrc"
TW_BK_STAMP=20261017-013000 sh "$SUT" $SRC $DST > "$T/out" 2> "$T/err"; rc=$?
check 'the next run: exit 0' eq "$rc" 0
check 'the next run: incremental from it' called "zfs send -w -i @$NEW $SRC@bk-20261017-013000"

t snapshot-fails
world
echo 1 > "$T/stub/snapshot.rc"
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'no stream' not called_like '^zfs send'
check 'result fail snapshot' res " fail $SRC $NEW full written=0 secs=[0-9]* snapshot$"

t source-with-a-blank # R150's 'nvme/vms/win 11/disk0': one argument, one field run in the line tower-health parses
world
mv "$T/zfs/type.$S" "$T/zfs/type.nvme_vms_win 11_disk0"; mv "$T/zfs/ds.$S" "$T/zfs/ds.nvme_vms_win 11_disk0"
run 'nvme/vms/win 11/disk0' 'hdd/backups/vms/win 11/disk0'
check 'exit 0' eq "$rc" 0
check 'a full raw stream' called "zfs send -w nvme/vms/win 11/disk0@$NEW"
check 'result: the source, then the bk- field' res "^[0-9]* ok nvme/vms/win 11/disk0 $NEW full written=4096 secs=[0-9]*$"

t tmpfs-varlog
world
printf 'tmpfs / tmpfs rw 0 0\ntmpfs %s tmpfs rw 0 0\n' "$TW_VARLOG" > "$TW_PROC/self/mounts"
run $SRC $DST
check 'exit 0' eq "$rc" 0
check 'result in /run/toweros' grep -q " ok $SRC $NEW full " "$TW_RUN/toweros/vm-backup"
check 'nothing under /var/log' not [ -e "$TW_VARLOG/toweros/vm-backup" ]

finish
