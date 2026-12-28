#!/bin/sh
# tests/vm-backup.test.sh: rootfs/usr/local/sbin/tower-vm-backup (design §3.14, R147, R150, R164), under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh vm-backup
# zfs is a stub over files in $T/zfs: ds.<name> (the dataset exists; holds its name), type.<name>, ro.<name>
# (readonly=on, for those under it too), cm.<name> (canmount), snaps.<name> (one snapshot name per line, in the order
# they were made), head.<name> (the last snapshot received: the dataset's content is that one's, even once it is
# destroyed); list -t snapshot prints them as they were made with -s createtxg, else in no promised order (here by
# name); send prints one line, recv reads it and records the snapshot. As zfs does, snapshot and recv refuse a name the
# dataset has, send -i a base it has not, recv an incremental onto any content but its base's (DST's latest) and a full
# stream onto a dataset that exists; each case breaks one thing. enc.<name> holds the encryption root of an encrypted
# dataset, key.<root> says that its key is loaded. As measured on ZFS 2.4.5: without -o encryption=off, which a raw
# stream and an incremental refuse, what is created under an encrypted dataset takes its key, which must be loaded, and
# a plain stream too, but only one of a pool without the embedded_data feature. Knobs in $T/stub: noembed (the source
# pool is such a one), fail.at (the Nth get or list of the run fails), send.rc (send fails before its stream), send.big
# (send's stream goes on for 4 MiB, more than a pipe holds, as a real one: a recv that stops reading kills it with
# SIGPIPE), send.endrc (send's status after its whole stream), recv.rc (recv fails once it read the first line).
. "$(dirname "$0")/harness.sh"
SUT=$ROOT/rootfs/usr/local/sbin/tower-vm-backup
SRC=nvme/vms/vm1/disk0 DST=hdd/backups/vms/vm1/disk0
S=nvme_vms_vm1_disk0 D=hdd_backups_vms_vm1_disk0
NEW=bk-20261016-013000
ZFS_BODY='Z=$T/zfs
enc() { printf "%s" "$1" | tr / _; }
root() { cat "$Z/enc.$(enc "$1")" 2> /dev/null || echo -; }
loaded() { [ -f "$Z/key.$(enc "$(root "$1")")" ]; }
for a; do n=$a; done
case $1 in get | list) echo >> "$T/stub/reads"
	[ "$(grep -c "" "$T/stub/reads")" != "$(cat "$T/stub/fail.at" 2> /dev/null)" ] || exit 1 ;; esac
case $1 in
get) [ "$5" = written ] || [ -f "$Z/ds.$(enc "$n")" ] || exit 1
	case $5 in
	written) echo 4096 ;;
	type) cat "$Z/type.$(enc "$n")" 2> /dev/null || echo filesystem ;;
	encryption) if [ "$(root "$n")" = - ]; then echo off; else echo aes-256-gcm; fi ;;
	keystatus) if [ "$(root "$n")" = - ]; then echo -; elif loaded "$n"; then echo available; else echo unavailable; fi ;;
	canmount) cat "$Z/cm.$(enc "$n")" 2> /dev/null || echo on ;;
	readonly) while [ ! -f "$Z/ro.$(enc "$n")" ]; do case $n in */*) n=${n%/*} ;; *) echo off; exit ;; esac; done; echo on ;;
	*) exit 1 ;;
	esac ;;
list) [ -f "$Z/ds.$(enc "$n")" ] || exit 1
	case " $* " in
	*" -t snapshot "*) o=sort; case " $* " in *" -s createtxg "*) o=cat ;; esac
		$o "$Z/snaps.$(enc "$n")" 2> /dev/null | sed "s|^|$n@|" ;;
	*" -r "*) for f in "$Z/ds.$(enc "$n")" "$Z/ds.$(enc "$n")"_*; do [ ! -f "$f" ] || cat "$f"; done ;;
	*) echo "$n" ;;
	esac ;;
snapshot) rc=$(cat "$T/stub/snapshot.rc" 2> /dev/null || echo 0); [ "$rc" = 0 ] || exit "$rc"
	f=$Z/snaps.$(enc "${2%@*}"); ! grep -qxF "${2#*@}" "$f" 2> /dev/null || exit 1; echo "${2#*@}" >> "$f" ;;
destroy) f=$Z/snaps.$(enc "${2%@*}"); grep -vxF "${2#*@}" "$f" > "$f.n"; mv "$f.n" "$f" ;;
create) u=${n%/*}; [ -f "$Z/ds.$(enc "$u")" ] && [ ! -f "$Z/ds.$(enc "$n")" ] || exit 1
	[ "$(root "$u")" = - ] || case " $* " in *" -o encryption=off "*) ;; *) loaded "$u" || exit 1
		root "$u" > "$Z/enc.$(enc "$n")" ;; esac
	case " $* " in *" -o canmount=off "*) echo off > "$Z/cm.$(enc "$n")" ;; esac
	case " $* " in *" -o readonly=on "*) : > "$Z/ro.$(enc "$n")" ;; esac
	echo "$n" > "$Z/ds.$(enc "$n")" ;;
send) rc=$(cat "$T/stub/send.rc" 2> /dev/null || echo 0); [ "$rc" = 0 ] || exit "$rc"; b=-
	[ "$3" != -i ] || { b=${4#@}; grep -qxF "$b" "$Z/snaps.$(enc "${n%@*}")" || exit 1; }
	if [ "$(root "${n%@*}")" = - ]; then echo "STREAM $b plain $n"; else echo "STREAM $b raw $n"; fi
	[ ! -f "$T/stub/send.big" ] || exec dd if=/dev/zero bs=65536 count=64 2> /dev/null
	exit "$(cat "$T/stub/send.endrc" 2> /dev/null || echo 0)" ;;
recv) read -r _ b k s; rc=$(cat "$T/stub/recv.rc" 2> /dev/null || echo 0)
	[ "$rc" = 0 ] && [ -n "$s" ] || exit 1
	d=$(enc "$n") s=${s#*@}; ! grep -qxF "$s" "$Z/snaps.$d" 2> /dev/null || exit 1
	e=; case " $* " in *" -o encryption=off "*) e=1 ;; esac
	if [ "$b" = - ]; then [ ! -f "$Z/ds.$d" ] && [ -f "$Z/ds.$(enc "${n%/*}")" ] || exit 1
		u=${n%/*}
		if [ "$k" = raw ]; then [ -z "$e" ] || exit 1; echo "$n" > "$Z/enc.$d"
		elif [ -z "$e" ] && [ "$(root "$u")" != - ]; then loaded "$u" && [ -f "$T/stub/noembed" ] || exit 1; root "$u" > "$Z/enc.$d"; fi
		: > "$Z/ro.$d"; case " $* " in *" -o canmount=noauto "*) echo noauto > "$Z/cm.$d" ;; esac
	else [ -z "$e" ] && grep -qxF "$b" "$Z/snaps.$d" && [ "$(cat "$Z/head.$d")" = "$b" ] || exit 1; fi
	echo "$n" > "$Z/ds.$d"; echo "$s" >> "$Z/snaps.$d"; echo "$s" > "$Z/head.$d" ;;
*) exit 1 ;;
esac'

world() { # world [SRC-SNAP…]: SRC a volume with those snapshots, DST's grandparent present, DST absent, /var/log the dataset
	rm -rf "$T/zfs"
	mkdir -p "$T/zfs" "$TW_PROC/self"
	printf 'tmpfs / tmpfs rw 0 0\nnvme/sys/log %s zfs rw 0 0\n' "$TW_VARLOG" > "$TW_PROC/self/mounts"
	echo volume > "$T/zfs/type.$S"
	echo "$SRC" > "$T/zfs/ds.$S"
	echo hdd > "$T/zfs/ds.hdd"
	echo hdd/backups > "$T/zfs/ds.hdd_backups"
	echo hdd/backups/vms > "$T/zfs/ds.hdd_backups_vms"
	for _s; do echo "$_s" >> "$T/zfs/snaps.$S"; done
	stub zfs "$ZFS_BODY"
}
dst() { # dst SNAP…: DST exists with those snapshots, its content the last bk- one's
	echo "$DST" > "$T/zfs/ds.$D"
	for _s; do echo "$_s" >> "$T/zfs/snaps.$D"; case $_s in bk-*) echo "$_s" > "$T/zfs/head.$D" ;; esac; done
}
src() { # src NAME volume|filesystem [ROOT]: one more dataset, a source or not; encrypted under ROOT's key when given
	_e=$(printf %s "$1" | tr / _)
	echo "$2" > "$T/zfs/type.$_e"
	echo "$1" > "$T/zfs/ds.$_e"
	[ -z "${3:-}" ] || echo "$3" > "$T/zfs/enc.$_e"
}
load() { : > "$T/zfs/key.$(printf %s "$1" | tr / _)"; } # load ROOT: its key
is_enc() { [ -f "$T/zfs/ds.$(printf %s "$1" | tr / _)" ] && [ -f "$T/zfs/enc.$(printf %s "$1" | tr / _)" ]; } # NAME: there, encrypted
in_clear() { # what holds data, not encrypted, under an encrypted dataset
	for _f in "$T/zfs"/snaps.*; do
		_n=${_f##*/snaps.}
		[ ! -f "$T/zfs/enc.$_n" ] && [ -s "$_f" ] && [ -f "$T/zfs/ds.$_n" ] || continue
		_n=$(cat "$T/zfs/ds.$_n") _u=$_n
		while [ "$_u" != "${_u%/*}" ]; do
			_u=${_u%/*}
			[ ! -f "$T/zfs/enc.$(printf %s "$_u" | tr / _)" ] || { echo "$_n under $_u"; break; }
		done
	done
}
is_clear() { [ -f "$T/zfs/ds.$(printf %s "$1" | tr / _)" ] && [ ! -f "$T/zfs/enc.$(printf %s "$1" | tr / _)" ]; }
absent() { [ ! -f "$T/zfs/ds.$(printf %s "$1" | tr / _)" ]; }
run() { rm -f "$T/stub/reads"; TW_BK_STAMP=${STAMP-20261016-013000} sh "$SUT" "$@" > "$T/out" 2> "$T/err"; rc=$?; }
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
check 'DST parent created' called "zfs create ${DST%/*}"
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
check 'the way out, nothing being under DST' grep -q 'zfs rename it aside for a full send (docs/operations\.md, "After a rollback")' "$T/err"
check 'nothing written' not called_like '^zfs \(snapshot\|send\|recv\|create\|destroy\)'
check 'no result line' no_result
check 'one kmsg line (R164)' logged "toweros-vm-backup: $SRC → $DST refused: $DST exists with no bk- snapshot in common"
check 'only one' eq "$(wc -l < "$TW_KMSG")" 1

# a filesystem and what is under it, each with its own replica: line NAME… runs them in that order, as a cron line does
line() { # line STAMP NAME…: each NAME's replica, nvme/vms/NAME -> hdd/backups/vms/NAME; "NAME:rc" of every one that failed
	_st=$1; shift
	for _d; do STAMP=$_st run "nvme/vms/$_d" "hdd/backups/vms/$_d"; [ "$rc" = 0 ] || printf '%s:%s ' "$_d" "$rc"; done
}
B=hdd/backups/vms/b
t under-a-filesystems-replica
world
src nvme/vms/b filesystem; src nvme/vms/b/data volume; src nvme/vms/b/enc volume nvme/vms/b/enc
src nvme/vms/b/deep/x volume; src nvme/vms/b/deep/more/y volume
check 'the first night: all five' eq "$(line 20261016-013000 b b/data b/enc b/deep/x b/deep/more/y)" ''
check 'a dataset missing between is made, never mounted' called "zfs create -o canmount=off $B/deep"
check '... one missing under it too' called "zfs create -o canmount=off $B/deep/more"
check 'no encryption asked for under a plain one' not called_like 'encryption=off'
check 'the second night: all five' eq "$(line 20261017-013000 b b/data b/enc b/deep/x b/deep/more/y)" ''
check '... incremental' called 'zfs send -w -i @bk-20261016-013000 nvme/vms/b@bk-20261017-013000'

# not_made DST RC TOP: SRC, not encrypted, to DST ends with RC, nothing of it is made, and the log names TOP and the cure
not_made() {
	: > "$TW_KMSG"
	_was=$(snaps "$S")
	run $SRC "$1"
	check "$1: exit $2" eq "$rc" "$2"
	check '... nothing of it is there' absent "$1"
	check '... no snapshot of it is left' eq "$(snaps "$S")" "$_was"
	check '... the log says the cure' logged "$SRC → $1 .*: $1 is under $3, which is encrypted: give $SRC a DST that is not"
}
t under-an-encrypted-filesystems-replica # its key not loaded: an encrypted disk brings its own, any other does not go
world
src nvme/vms/b filesystem nvme/vms/b; src nvme/vms/b/enc volume nvme/vms/b; src nvme/vms/b/dark/y volume nvme/vms/b
src nvme/vms/b/sub filesystem nvme/vms/b; src nvme/vms/b/data volume; src nvme/vms/b/sub/z volume
src nvme/vms/b/deep/x volume; src nvme/vms/b/dark/w volume
enc='b b/enc b/dark/y b/sub'
# shellcheck disable=SC2086 # words
check 'the first night: the encrypted ones' eq "$(line 20261016-013000 $enc)" ''
for d in $enc; do check "$d: encrypted" is_enc "hdd/backups/vms/$d"; done
check 'a dataset missing between holds no data: it needs no key' called "zfs create -o canmount=off -o encryption=off -o readonly=on $B/dark"
check 'the others do not go' eq "$(line 20261016-013000 b/data b/deep/x b/dark/w b/sub/z)" 'b/data:1 b/deep/x:2 b/dark/w:2 b/sub/z:1 '
# shellcheck disable=SC2086 # words
check 'the second night' eq "$(line 20261017-013000 $enc b/data b/deep/x b/dark/w b/sub/z)" 'b/data:1 b/deep/x:2 b/dark/w:2 b/sub/z:1 '
check 'none in the clear under an encrypted one' eq "$(in_clear)" ''
not_made $B/vm1 1 $B
check '... the record is as it was' res "fail $SRC $NEW full written=0 secs=[0-9]* recv rc 1 (send rc [0-9]*)\$"
check '... the log too, and that the cause may be another' \
	logged "$SRC → $B/vm1 failed: recv rc 1 (send rc [0-9]*): $B/vm1 is .* is not, unless the cause is another, .* (see "
not_made $B/deep/vm1 2 $B
check '... why' logged "refused: cannot create $B/deep: .* is not, unless the cause is another, "
snapped=$(grep -c "^zfs snapshot" "$T/calls")
not_made $B/dark/vm1 2 $B
check '... for this reason and no other' not logged 'unless the cause is another'
check '... the dataset above is not encrypted: refused before the snapshot' eq "$(grep -c "^zfs snapshot" "$T/calls")" "$snapped"
rm "$T/zfs/ro.hdd_backups_vms_b" # zfs set readonly=off, on the replica above
not_made $B/dark/vm1 2 $B
check 'a night of it that is there goes on' eq "$(src $B/dark/vm1 volume
	echo bk-20261015-013000 | tee "$T/zfs/snaps.$S" "$T/zfs/snaps.hdd_backups_vms_b_dark_vm1" > "$T/zfs/head.hdd_backups_vms_b_dark_vm1"
	run $SRC $B/dark/vm1; echo "$rc")" 0

t under-an-encrypted-dataset-of-ones-own # what goes there takes its key, or does not go
A=hdd/backups/vms/own
for is in '' 'snaps' 'snaps ro' 'snaps cm' 'ro cm' 'snaps ro cm'; do # a source itself, read-only, mounted by hand
	world
	src $A filesystem $A; src $A/plain filesystem
	for f in $is; do case $f in snaps) echo bk-20261015-013000 ;; cm) echo noauto ;; esac > "$T/zfs/$f.hdd_backups_vms_own"; done
	check "($is)" true
	not_made $A/vm1 1 $A
	not_made $A/deep/vm1 2 $A
	case $is in
	*ro*) not_made $A/plain/vm1 2 $A ;; # read-only, as the parents this script makes
	*)	: > "$TW_KMSG"
		run $SRC $A/plain/vm1
		check 'made unencrypted by hand: a replica goes there, as it is' eq "$rc:$(in_clear)" "0:$A/plain/vm1 under $A"
		STAMP=20261017-013000 run $SRC $A/plain/deep/vm1
		check '... with a dataset missing between' eq "$rc$(is_clear $A/plain/deep/vm1 && echo ' clear')" '0 clear'
		echo 1 > "$T/stub/recv.rc"
		STAMP=20261018-013000 run $SRC $A/plain/vm2
		rm "$T/stub/recv.rc"
		check '... a receive that fails there is not laid to the encryption' eq "$rc$(grep -c 'which is encrypted' "$TW_KMSG")" 10
		src nvme/vms/vm3 filesystem
		run nvme/vms/vm3 $A/plain/vm3
		STAMP=20261019-013000 run $SRC $A/plain/vm3/disk0
		check "... a filesystem's replica, then its disk's under it" eq "$rc$(is_clear $A/plain/vm3/disk0 && echo ' clear')" '0 clear'
		STAMP=20261020-013000 run $SRC $A/plain/vm3/deep/disk0
		check '... with a dataset missing between' eq "$rc$(is_clear $A/plain/vm3/deep/disk0 && echo ' clear')" '0 clear'
		rm "$T"/zfs/*.hdd_backups_vms_own_plain_* "$T/zfs/snaps.$S" ;;
	esac
	[ "$is" = 'snaps ro cm' ] || { # as this script leaves a replica: else no dataset is made there in the clear
		src nvme/vms/enc volume nvme/vms/enc
		run nvme/vms/enc $A/deep/enc
		check 'an encrypted source, its parent missing: exit 2, not made' eq "$rc$(absent $A/deep || echo ", made")" 2
	}
	load $A
	not_made $A/vm1 1 $A
	: > "$T/stub/noembed"
	run $SRC $A/vm1
	check 'a stream that can take the key takes it' eq "$rc$(in_clear)" 0
	check '... encrypted' is_enc $A/vm1
	STAMP=20261017-013000 run $SRC $A/deep/vm1
	check '... the same with a dataset missing between' eq "$rc$(in_clear)" 0
	check '... encrypted' is_enc $A/deep/vm1
	rm "$T/stub/noembed"
done
world
src $A filesystem $A; src nvme/vms/enc volume nvme/vms/enc
: > "$TW_KMSG"
run nvme/vms/enc $A/deep/enc
check 'an encrypted source, its parent not made: exit 2' eq "$rc" 2
check '... the cure' logged "refused: cannot create $A/deep: $A/deep/enc is under $A, which is encrypted: give nvme/vms/enc a DST that is not"
echo 1 > "$T/stub/recv.rc"; : > "$TW_KMSG"
run nvme/vms/enc $A/enc
rm "$T/stub/recv.rc"
check '... its stream brings its key: a receive that fails is not laid to that' not logged 'which is encrypted'

t one-encrypted-above-another # the cure names the uppermost, or the next DST would be under that one
world
src hdd/backups/vms filesystem hdd/backups/vms; src nvme/vms/b filesystem nvme/vms/b
check 'the encrypted one is received raw' eq "$(line 20261016-013000 b)" ''
not_made $B/vm1 1 hdd/backups/vms

t a-read-of-zfs-fails # each one in turn: never a replica in the clear under an encrypted dataset
for d in $B/vm1 $B/dark/vm1 $B/deep/vm1; do
	i=0 bad=
	while i=$((i + 1)); do
		world
		src nvme/vms/b filesystem nvme/vms/b; src nvme/vms/b/dark/y volume nvme/vms/b
		[ -z "$(line 20261015-013000 b b/dark/y)" ] || bad="$bad setup"
		echo "$i" > "$T/stub/fail.at"
		run $SRC "$d"
		rm "$T/stub/fail.at"
		[ "$rc" != 0 ] && [ -z "$(in_clear)" ] && absent "$d" || bad="$bad $i:$rc"
		[ "$(grep -c '' "$T/stub/reads")" -ge "$i" ] && [ "$i" -lt 60 ] || break
	done
	check "$d: none of $((i - 1)) reads" eq "$bad" ''
	check '... there were some' [ "$i" -gt 5 ]
done

t made-for-the-replicas-under-it # the filesystem's replica came after: its DST is a plain dataset, and no stream fits
world
src nvme/vms/b filesystem; src nvme/vms/b/data volume
check 'refused, the first night' eq "$(line 20261016-013000 b/data b)" 'b:2 '
check 'the way out' grep -q 'zfs rename it aside, run this command by hand, then zfs rename each dataset under the old one back under the new' "$T/err"
check '... in the log too' logged 'toweros-vm-backup: nvme/vms/b → hdd/backups/vms/b refused: .* back under the new (docs/operations\.md, '
check 'the one under it runs on' eq "$(line 20261017-013000 b/data b)" 'b:2 '
check '... both nights' eq "$(snaps hdd_backups_vms_b_data)" 'bk-20261016-013000 bk-20261017-013000 '
check 'nothing destroyed or forced' not called_like '^zfs \(destroy\|recv .*-F\|rename\|rollback\)'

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

t source-rolled-back # zfs rollback -r, or an older night restored: DST has nights that SRC lost
world bk-20261013-013000
dst bk-20261013-013000 bk-20261014-013000 bk-20261015-013000
run $SRC $DST
check 'exit 1' eq "$rc" 1
check 'the result line as ever' res " fail $SRC $NEW incr:bk-20261013-013000 written=0 secs=[0-9]* recv rc 1 (send rc [0-9]*)$"
check 'the log names the cause' logged "$SRC → $DST failed: recv rc 1 (send rc [0-9]*): $DST has nights after bk-20261013-013000, the newest $SRC has"
check '... and the way out' logged 'zfs rename it aside for a full send (docs/operations\.md, "After a rollback") (see '
check 'one record' eq "$(wc -l < "$TW_KMSG")" 1
check 'DST as before' eq "$(snaps $D)" 'bk-20261013-013000 bk-20261014-013000 bk-20261015-013000 '
check 'nothing forced' not called_like '^zfs \(recv .*-F\|rename\|rollback\)'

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
check 'logged as recv, no cause made up' logged "toweros-vm-backup: $SRC → $DST failed: recv rc 1 (send rc [1-9][0-9]*) (see "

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
