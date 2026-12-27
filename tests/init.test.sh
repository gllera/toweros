#!/bin/sh
# tests/init.test.sh: rootfs/usr/local/sbin/tower-init, a fresh machine's pools and datasets (R170). The disks are
# block-special nodes under $TW_DEV (mknod: root in a container) with /dev/disk/by-id links and a $TW_SYS/class/block
# tree (partitions, holders); zpool, zfs and blkid are stubs: `zpool list` and `zpool import` print
# $T/stub/zpool.{list,import} (list NAME: its line, else 1), `zpool create -n` exits $T/stub/zpool.n.rc (its stderr
# zpool.n.err), a real one adds its pool to zpool.list or fails when $T/stub/zpool.fail.<pool> exists, `zfs list DS`
# knows the lines of $T/stub/zfs.list and `zfs list … name,refer POOL` prints them (snapshots with -t all alone), each
# with 98304 bytes or its own $T/stub/zfs.refer.<DS with / as _>; the commands that make something read their stdin
# whole, as any may; zfs create of DS fails when $T/stub/zfs.fail.<DS with / as _> exists, blkid -p finds a signature on
# DEV when $T/stub/sig.<its kernel name> exists.
# $T/stub/bad.<kernel name> holds the offset of a byte of DEV that does not read: blkid -p then exits 2, as util-linux's
# does (its code for "nothing found" too), and dd's output ends before it.
# The image's $TW_SHARE/state-mounts (world: the base's three state datasets and samba's [dataset]) names the
# datasets under nvme/sys that tower-init makes; nvme/sys/nfs comes from nfs=1 in toweros-features.
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh init
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

INIT=$ROOT/rootfs/usr/local/sbin/tower-init
TW_SHARE=$T/share
export TW_SHARE
mknod "$T/mknod-probe" b 7 0 2> /dev/null || { echo "$SUITE: SKIP: cannot mknod here (run it in a container, as root)"; finish; }
rm -f "$T/mknod-probe"
ID=$TW_DEV/disk/by-id

# blk NAME [PARENT]: a block device $TW_DEV/NAME of 20 MiB and its sysfs entry (a partition of PARENT when given)
blk() {
	mknod "$TW_DEV/$1" b 8 0
	if [ -n "${2:-}" ]; then
		mkdir -p "$TW_SYS/devices/blk/$2/$1/holders"
		: > "$TW_SYS/devices/blk/$2/$1/partition"
		ln -s "../../devices/blk/$2/$1" "$TW_SYS/class/block/$1"
	else
		mkdir -p "$TW_SYS/devices/blk/$1/holders"
		ln -s "../../devices/blk/$1" "$TW_SYS/class/block/$1"
	fi
	echo 40960 > "$TW_SYS/class/block/$1/size" # in 512-byte sectors
}
byid() { ln -s "../../$2" "$ID/$1"; } # byid LINK NAME
world() {
	mkdir -p "$ID" "$TW_SYS/class/block" "$TW_STICK"
	blk sda
	blk sda1 sda
	blk sda2 sda
	for d in nvme0n1 nvme1n1 nvme2n1 sdb sdc sdd; do blk "$d"; done
	blk sdd1 sdd
	byid nvme-A nvme0n1
	byid nvme-B nvme1n1
	byid nvme-C nvme2n1
	byid ata-X sdb
	byid ata-Y sdc
	byid usb-STICK-part2 sda2
	byid ata-Z-part1 sdd1
	printf 'tmpfs / tmpfs rw 0 0\n%s %s vfat ro 0 0\n' "$TW_DEV/sda1" "$TW_STICK" > "$TW_PROC/mounts"
	printf 'Filename Type Size Used Priority\n' > "$TW_PROC/swaps"
	fx_manifest toweros-20261204.1
	printf 'samba=1\nnfs=1\n' > "$TW_ETC/toweros-features"
	mkdir -p "$TW_SHARE"
	printf '%s\n' 'nvme/sys/qemu /etc/libvirt/qemu' 'nvme/sys/libvirt /var/lib/libvirt' 'nvme/sys/log /var/log' \
		'nvme/sys/samba /var/lib/samba' > "$TW_SHARE/state-mounts"
	stub zpool 'case "$1 $2" in
"list -H") for a; do p=$a; done; case $p in name) cat "$T/stub/zpool.list" 2> /dev/null ;; *) grep -x "$p" "$T/stub/zpool.list" ;; esac ;;
"import -d") cat "'"$T"'/stub/zpool.import" 2> /dev/null; exit 1 ;;
"create -n") [ -f "'"$T"'/stub/zpool.n.rc" ] && { cat "$T/stub/zpool.n.err" 2> /dev/null || echo "invalid vdev specification"; } >&2 && { exit "$(cat "'"$T"'/stub/zpool.n.rc")"; }; exit 0 ;;
"create -o") for a; do case $a in nvme | hdd) p=$a ;; esac; done
	cat > /dev/null; [ ! -e "$T/stub/zpool.fail.$p" ] || exit 1; echo "$p" >> "$T/stub/zpool.list" ;;
*) exit 9 ;;
esac'
	stub zfs 'case $1 in
create) cat > /dev/null; for a; do ds=$a; done; [ -e "'"$T"'/stub/zfs.fail.$(echo "$ds" | tr / _)" ] && exit 1; exit 0 ;;
list) for a; do ds=$a; done
	case "$*" in *name,refer*) ;; *) grep -qx "$ds" "$T/stub/zfs.list"; exit ;; esac
	while IFS= read -r l; do
		case "$l $*" in *@*" -t all "*) ;; *@*) continue ;; esac
		case $l in "$ds" | "$ds"[/@]*) printf "%s\t%s\n" "$l" "$(cat "$T/stub/zfs.refer.$(echo "$l" | tr / _)" 2> /dev/null || echo 98304)" ;; esac
	done < "$T/stub/zfs.list"
	;;
esac'
	stub blkid '[ "$1" = -p ] || exit 4; n=$(readlink -f "$2"); n=${n##*/}; [ ! -e "'"$T"'/stub/bad.$n" ] || exit 2
[ -e "'"$T"'/stub/sig.$n" ] && { echo "$2: PTTYPE=gpt"; exit 0; }; exit 2'
	stub wipefs # so that a call is logged: tower-init never makes one
	# dd if=DEV bs=1M [skip=] count= to stdout: zeros up to DEV's size or its bad byte. As the real one, the read that
	# meets the bad byte gives the bytes before it, and only the next one fails: none, exit 0, when count= ends there
	stub dd 's=0 c=; for a; do case $a in if=*) n=$(readlink -f "${a#if=}") ;; skip=*) s=${a#skip=} ;; count=*) c=${a#count=} ;;
bs=1M) ;; *) exit 9 ;; esac; done
M=1048576 n=${n##*/} rc=0; from=$((s * M)) to=$(((s + c) * M)) size=$(($(cat "$TW_SYS/class/block/$n/size") * 512))
[ "$to" -le "$size" ] || to=$size
b=$(cat "$T/stub/bad.$n" 2> /dev/null)
if [ -n "$b" ] && [ "$b" -ge "$from" ] && [ "$b" -lt "$to" ]; then to=$b; [ $(((b - from) / M)) = $((c - 1)) ] || rc=1; fi
head -c $((to - from)) /dev/zero; exit "$rc"'
}
NV="raidz1 $ID/nvme-A $ID/nvme-B $ID/nvme-C"
HD="mirror $ID/ata-X $ID/ata-Y"
run_init() { TI_UID=${UID_:-0} sh "$INIT" "$@" > "$T/work/out" 2> "$T/work/err"; rc=$?; }
said() { grep -qF -- "$1" "$T/work/out"; }
err_has() { grep -qF -- "$1" "$T/work/err"; }
wrote_nothing() { ! grep -qE '^(zpool create -o|zfs create)' "$T/calls"; }
# touched POOL: a command but `zpool list` and `zfs list` named POOL, a dataset of it or its mountpoint
touched() { grep -E '^(zpool|zfs|wipefs) ' "$T/calls" | grep -vE '^(zpool|zfs) list ' | grep -qE "(^|[ /=])$1(/|\$| )"; }
# there POOL…: imported pools; on_disk 'NAME STATE'…: pools `zpool import` offers
there() { printf '%s\n' "$@" >> "$T/stub/zpool.list"; }
on_disk() { for a; do printf '   pool: %s\n     id: 123\n  state: %s\n' "${a% *}" "${a#* }"; done >> "$T/stub/zpool.import"; }
# refused MSG: exit 2, MSG on stderr, no pool or dataset made
refused() {
	[ "$rc" = 2 ] && err_has "$1" && wrote_nothing && return 0
	echo "    rc $rc; err: $(cat "$T/work/err")"
	return 1
}

# ================================================================ the dry run, then the writes
t dry-run
world
run_init --dry-run --nvme "$NV" --hdd "$HD"
check 'exit 0' eq "$rc" 0
check 'says the checks passed' said 'checks passed; --yes would run:'
check 'plans the nvme pool' said "zpool create -o ashift=12 -o cachefile=none -O mountpoint=/mnt/nvme -O compression=off nvme $NV"
check 'plans the hdd pool' said "zpool create -o ashift=12 -o cachefile=none -O mountpoint=/mnt/hdd -O compression=off hdd $HD"
check 'plans nvme/sys/samba (in state-mounts) and nvme/sys/nfs (nfs=1)' sh -c 'grep -q "zfs create nvme/sys/samba" "$1" && grep -q "zfs create nvme/sys/nfs" "$1"' _ "$T/work/out"
check 'zpool create -n checked both specs' eq "$(grep -c '^zpool create -n ' "$T/calls")" 2
check 'nothing made' wrote_nothing
check 'blkid -p probed each of the five devices' eq "$(grep -c '^blkid -p ' "$T/calls")" 5

t yes
world
run_init --yes --nvme "$NV" --hdd "$HD"
check 'exit 0' eq "$rc" 0
check 'the commands, in order' in_order "^zpool create -o ashift=12 -o cachefile=none -O mountpoint=/mnt/nvme -O compression=off nvme $NV\$" \
	'^zfs create -o canmount=off nvme/vms$' '^zfs create -o mountpoint=legacy nvme/sys$' '^zfs create nvme/sys/qemu$' \
	'^zfs create nvme/sys/libvirt$' '^zfs create nvme/sys/log$' '^zfs create nvme/sys/samba$' '^zfs create nvme/sys/nfs$' \
	"^zpool create -o ashift=12 -o cachefile=none -O mountpoint=/mnt/hdd -O compression=off hdd $HD\$" \
	'^zfs create -o acltype=posix -o xattr=sa -o dnodesize=auto -o atime=off -o compression=lz4 -o recordsize=1M hdd/backups$' \
	'^zfs create hdd/backups/toweros$'
check 'each pool made once' eq "$(grep -c '^zpool create -o' "$T/calls")" 2
check 'logged what it made' logged 'toweros-init: made nvme .* and hdd .*; state datasets: qemu libvirt log samba nfs'
check 'says reboot' said 'done: reboot'

t features-off
world
printf 'samba=0\nnfs=0\n' > "$TW_ETC/toweros-features"
printf '%s\n' 'nvme/sys/qemu /etc/libvirt/qemu' 'nvme/sys/libvirt /var/lib/libvirt' 'nvme/sys/log /var/log' \
	> "$TW_SHARE/state-mounts"
run_init --yes --nvme "$NV"
check 'exit 0' eq "$rc" 0
check "the base's three state datasets only" eq "$(grep -c '^zfs create nvme/sys/' "$T/calls")" 3
check 'no samba dataset without its state-mounts line' not called_like 'nvme/sys/samba'
check 'no nfs dataset with nfs=0' not called_like 'nvme/sys/nfs'
check 'no hdd without --hdd' not called_like 'hdd'

t module-dataset
# a module's [dataset] is a line of the image's state-mounts: made with the base's, so that tower-state mounts it at
# the next boot (a missing one would roll back every state mount)
world
printf '%s\n' '# a comment' '' 'nvme/sys/demo /var/lib/demo' >> "$TW_SHARE/state-mounts"
run_init --dry-run --nvme "$NV"
check 'dry run: exit 0' eq "$rc" 0
check "dry run: plans the module's dataset" said '  zfs create nvme/sys/demo'
check 'dry run: nothing made' wrote_nothing
run_init --yes --nvme "$NV"
check 'exit 0' eq "$rc" 0
check "the state datasets in state-mounts' order, then nfs" in_order '^zfs create -o mountpoint=legacy nvme/sys$' \
	'^zfs create nvme/sys/qemu$' '^zfs create nvme/sys/libvirt$' '^zfs create nvme/sys/log$' \
	'^zfs create nvme/sys/samba$' '^zfs create nvme/sys/demo$' '^zfs create nvme/sys/nfs$'
check 'each made once' eq "$(grep -c '^zfs create nvme/sys/' "$T/calls")" 6
check 'logged with them' logged 'state datasets: qemu libvirt log samba demo nfs'

t state-mounts-twice
world
echo 'nvme/sys/samba /var/lib/samba' >> "$TW_SHARE/state-mounts"
run_init --yes --nvme "$NV"
check 'a dataset listed twice: exit 0' eq "$rc" 0
check '... made once' eq "$(grep -c '^zfs create nvme/sys/samba$' "$T/calls")" 1

t nvme-only-dry
world
run_init --dry-run --nvme "$ID/nvme-A"
check 'a single-device nvme: exit 0' eq "$rc" 0
check 'says what no hdd means' said 'no --hdd: no tower-update source'

# ================================================================ refusals: exit 2, nothing made
t usage
world
run_init
check 'no arguments' refused 'usage: tower-init'
run_init --yes --dry-run --nvme "$NV"
check '--yes with --dry-run' refused 'usage: tower-init'
run_init --nvme "$NV"
check 'neither --dry-run nor --yes' refused 'check with --dry-run, then run again with --yes'
run_init --yes --nvme
check '--nvme without a value' refused 'usage: tower-init'

t not-root
world
UID_=1000 run_init --yes --nvme "$NV"
check 'not root' refused 'run as root'

t not-toweros
world
rm -f "$TW_ETC/toweros-manifest"
run_init --yes --nvme "$NV"
check 'no toweros-manifest' refused 'this is not a towerOS boot'

t pool-imported
world
there nvme hdd
printf '%s\n' nvme nvme/sys/log hdd hdd/backups/toweros > "$T/stub/zfs.list"
run_init --yes --nvme "$NV"
check 'nvme imported' refused 'pool nvme is imported: it exists, and tower-init never makes a pool again'
check 'a whole pool: no word of destroying it' not err_has destroy
run_init --yes --hdd "$HD"
check 'hdd imported' refused 'pool hdd is imported: it exists, and tower-init never makes a pool again'
check '...whole too' not err_has destroy
run_init --yes --nvme "$NV" --hdd "$HD"
check 'both' refused 'pool nvme is imported'

t pool-imported-of-both
world
there hdd
run_init --yes --nvme "$NV" --hdd "$HD"
check 'hdd there, both asked for' refused 'pool hdd is imported'
check '...says how to make nvme alone' err_has 'leave --hdd out to make the other pool alone'

t pool-importable
world
on_disk 'hdd ONLINE'
run_init --yes --nvme "$NV" --hdd "$HD"
check 'an importable hdd' refused 'a pool named hdd is on this machine'"'"'s disks: import it'
check '...says how to make nvme alone' err_has 'leave --hdd out to make the other pool alone'
check 'the scan is by id' called_like "^zpool import -d $TW_DEV/disk/by-id\$"
on_disk 'nvme UNAVAIL'
run_init --yes --nvme "$NV"
check 'an nvme some of whose disks are gone' refused 'a pool named nvme is on this machine'"'"'s disks: import it'

t cut-short # a run that ended after `zpool create nvme`: the way out, whole
world
there nvme
printf '%s\n' nvme nvme/vms nvme/sys nvme/sys/qemu > "$T/stub/zfs.list"
run_init --yes --nvme "$NV" --hdd "$HD"
check 'nvme without its state datasets' refused 'pool nvme is imported'
check '...the way out' err_has 'it lacks nvme/sys/log, as after a tower-init cut short: while nothing is on it, zpool destroy nvme, wipefs -a its disks, then run tower-init again'
there hdd
echo hdd >> "$T/stub/zfs.list"
run_init --yes --hdd "$HD"
check 'hdd without its dataset' err_has 'it lacks hdd/backups/toweros, as after a tower-init cut short: while nothing is on it, zpool destroy hdd,'
echo hdd/backups >> "$T/stub/zfs.list"
run_init --yes --hdd "$HD"
check '...with hdd/backups made' err_has 'zpool destroy hdd,'
: > "$T/stub/zfs.list"
run_init --yes --nvme "$NV"
check 'a pool that cannot be asked (suspended)' refused 'pool nvme is imported'
check '...no word of destroying it' not err_has destroy

t cut-short-in-use # a pool that something is on, or that was made otherwise: never a word of destroying it
world
# in_use POOL VDEVS: refused, with the missing datasets as the one way out
in_use() {
	run_init --yes "--$1" "$2"
	refused "pool $1 is imported" && err_has ': make its missing datasets by hand (the head of' && ! err_has destroy && ! err_has wipefs
}
there nvme hdd
for ds in nvme/vms/a nvme/vms@a nvme/sys/mine 'nvme/vms/a b' nvme/sysx nvme/vm; do
	printf '%s\n' nvme nvme/vms nvme/sys nvme/sys/qemu "$ds" > "$T/stub/zfs.list"
	check "an nvme with $ds" in_use nvme "$NV"
done
printf '%s\n' hdd hdd/backups > "$T/stub/zfs.list"
echo 60000000 > "$T/stub/zfs.refer.hdd"
check 'an hdd with files in it' in_use hdd "$HD"
rm "$T/stub/zfs.refer.hdd"
echo 1048576 > "$T/stub/zfs.refer.hdd_backups"
check '...in hdd/backups' in_use hdd "$HD"
echo 1048575 > "$T/stub/zfs.refer.hdd_backups"
run_init --yes --hdd "$HD"
check 'less than 1 MiB is an empty one, whatever its vdevs' err_has 'zpool destroy hdd,'
stub zfs 'for a; do ds=$a; done; [ "$ds" = hdd ] && case "$*" in *name,refer*) exit 1 ;; esac; [ "$ds" = hdd ]'
check 'its datasets cannot be listed' in_use hdd "$HD"

# ================================================================ one pool of the two: the other is never touched
# nvme's disks died and were replaced, hdd is as it was
for st in imported ONLINE DEGRADED UNAVAIL; do
	t "nvme-alone[hdd-$st]"
	world
	case $st in imported) there hdd ;; *) on_disk "hdd $st" ;; esac
	run_init --dry-run --nvme "$NV"
	check 'the dry run passes' eq "$rc" 0
	check 'says hdd stays' said 'the pool hdd is there, and stays as it is'
	check "not 'no --hdd'" not said 'no --hdd'
	run_init --yes --nvme "$NV"
	check 'exit 0' eq "$rc" 0
	check 'nvme and its state datasets made' in_order '^zpool create -o .* nvme raidz1 ' \
		'^zfs create -o mountpoint=legacy nvme/sys$' '^zfs create nvme/sys/log$' '^zfs create nvme/sys/nfs$'
	check 'hdd not touched' not touched hdd
	check 'one pool made' eq "$(grep -c '^zpool create -o' "$T/calls")" 1
done

t hdd-alone # a host set up without hdd
world
there nvme
printf '%s\n' nvme nvme/sys/log > "$T/stub/zfs.list"
run_init --dry-run --hdd "$HD"
check 'the dry run passes' eq "$rc" 0
check 'plans hdd' said "  zpool create -o ashift=12 -o cachefile=none -O mountpoint=/mnt/hdd -O compression=off hdd $HD"
check 'plans nothing of nvme' not said nvme
check 'nothing made' wrote_nothing
run_init --yes --hdd "$HD"
check 'exit 0' eq "$rc" 0
check 'hdd and its datasets made' in_order "^zpool create -o .* hdd $HD\$" '^zfs create .* hdd/backups$' '^zfs create hdd/backups/toweros$'
check 'nvme not touched, no state dataset made' not touched nvme
check 'logged' logged 'toweros-init: made hdd (mirror .*)$'
check 'says it is there now' said 'done: hdd is mounted, and every boot imports it'

t hdd-alone-no-nvme
world
run_init --yes --hdd "$HD"
check 'no nvme at all' refused 'no pool nvme is imported'
on_disk 'nvme ONLINE'
run_init --yes --hdd "$HD"
check 'nvme not imported' refused 'no pool nvme is imported'

t near-names # a pool whose name only holds one of the two is neither
world
there nvme xhdd hdd2
on_disk 'hdd.old ONLINE'
printf '%s\n' nvme nvme/sys/log > "$T/stub/zfs.list"
run_init --dry-run --hdd "$HD"
check 'hdd2 is not hdd' eq "$rc" 0

t bad-word
world
run_init --yes --nvme "raidz1 nvme0n1"
check 'a bare name, not a path' refused "'nvme0n1' is neither a vdev word nor a $TW_DEV/ path"

t not-block
world
: > "$TW_DEV/plain"
run_init --yes --nvme "$TW_DEV/plain"
check 'a regular file' refused 'is not a block device'

t twice
world
byid nvme-A-again nvme0n1
run_init --yes --nvme "mirror $ID/nvme-A $ID/nvme-A-again"
check 'one disk by two names' refused 'is named twice'
run_init --yes --nvme "$ID/nvme-A" --hdd "$ID/nvme-A-again"
check 'one disk in both pools' refused 'is named twice'

t stick
world
run_init --yes --nvme "$ID/usb-STICK-part2"
check "a partition of the stick's disk" refused "is on the boot stick's disk"
run_init --yes --nvme "$TW_DEV/sda"
check "the stick's disk itself" refused "is on the boot stick's disk"

t mounted
world
printf '%s /mnt/x ext4 rw 0 0\n' "$TW_DEV/sdd1" >> "$TW_PROC/mounts"
run_init --yes --nvme "$TW_DEV/sdd"
check 'a disk with a mounted partition' refused 'its disk sdd is mounted or swapped on'

t swapped
world
printf '%s partition 1024 0 -2\n' "$TW_DEV/sdb" >> "$TW_PROC/swaps"
run_init --yes --nvme "$ID/ata-X"
check 'a swap disk' refused 'its disk sdb is mounted or swapped on'

t held
world
mkdir -p "$TW_SYS/devices/blk/sdc/holders/dm-0"
run_init --yes --nvme "$ID/ata-Y"
check 'a disk under dm' refused 'is held (md or dm on it)'

t no-by-id # no link in /dev/disk/by-id: zfs-import and import-hdd would never find the pool
world
blk vda
blk vdb
byid virtio-SERIAL vdb
run_init --dry-run --nvme "$TW_DEV/vda"
check 'refused' refused "$TW_DEV/vda ($TW_DEV/vda) has no link in $TW_DEV/disk/by-id"
check '...with what gives it one' err_has 'a VM'"'"'s disk gets one from a serial'
run_init --yes --nvme "mirror $ID/nvme-A $TW_DEV/vda"
check 'one device of two' refused "$TW_DEV/vda ($TW_DEV/vda) has no link"
run_init --yes --nvme "$NV" --hdd "$TW_DEV/vda"
check 'of hdd' refused "--hdd: $TW_DEV/vda"
run_init --dry-run --nvme "$TW_DEV/vdb"
check 'a kernel name whose device has a link' eq "$rc" 0
run_init --dry-run --nvme "$TW_DEV/sdd1"
check 'a partition with a link of its own' eq "$rc" 0
run_init --dry-run --nvme "$TW_DEV/sdd"
check 'its disk, which has none' refused "$TW_DEV/sdd ($TW_DEV/sdd) has no link"
rm "$ID/ata-Z-part1"
byid ata-Z sdd
run_init --dry-run --nvme "$TW_DEV/sdd1"
check "a partition whose disk alone has one" refused "$TW_DEV/sdd1 ($TW_DEV/sdd1) has no link"

t not-blank
world
: > "$T/stub/sig.nvme1n1"
run_init --yes --nvme "$NV"
check 'a disk with a signature' refused 'is not blank'
check 'never wiped' not called_like '^wipefs \|labelclear\|^zpool create -f\|^dd .*of='

t blkid-error
world
stub blkid 'exit 4'
run_init --yes --nvme "$ID/nvme-A"
check 'blkid failing is not blank' refused 'is not blank'

t unreadable # a failing disk with data: blkid -p exits 2, as for a blank one, when it cannot read where a signature is
world
: > "$T/stub/sig.nvme1n1"
echo 65536 > "$T/stub/bad.nvme1n1" # btrfs's superblock
run_init --yes --nvme "$NV"
check 'an unreadable sector at 64 KiB' refused "$ID/nvme-B ($TW_DEV/nvme1n1) does not read whole"
run_init --dry-run --nvme "$NV"
check 'the dry run too' refused "$ID/nvme-B ($TW_DEV/nvme1n1) does not read whole"
echo $((20 * 1048576 - 512)) > "$T/stub/bad.nvme1n1"
run_init --yes --nvme "$NV"
check 'its last sector (a backup GPT)' refused "($TW_DEV/nvme1n1) does not read whole"
echo $((20 * 1048576 - 8 * 1048576)) > "$T/stub/bad.nvme1n1"
run_init --yes --nvme "$NV"
check '8 MiB before its end' refused "($TW_DEV/nvme1n1) does not read whole"
echo $((8 * 1048576 - 512)) > "$T/stub/bad.nvme1n1"
run_init --yes --nvme "$NV"
check 'the end of its first 8 MiB' refused "($TW_DEV/nvme1n1) does not read whole"
echo 0 > "$T/stub/bad.nvme1n1"
run_init --yes --nvme "$NV"
check 'a device that does not open, or gives nothing' refused "($TW_DEV/nvme1n1) does not read whole"
rm "$T/stub/bad.nvme1n1" "$T/stub/sig.nvme1n1"
for s in '' 0; do
	echo "$s" > "$TW_SYS/class/block/nvme1n1/size"
	run_init --yes --nvme "$NV"
	check "a size of [$s]" refused "($TW_DEV/nvme1n1) does not read whole"
done

t small-device # smaller than the areas read, its size no whole number of MiB
world
for s in 1 2047 8191 16383 18431 18433; do
	echo "$s" > "$TW_SYS/class/block/nvme0n1/size"
	run_init --dry-run --nvme "$ID/nvme-A"
	check "$s sectors that read: blank" eq "$rc" 0
done
echo 8191 > "$TW_SYS/class/block/nvme0n1/size"
echo $((8190 * 512)) > "$T/stub/bad.nvme0n1"
run_init --dry-run --nvme "$ID/nvme-A"
check 'its last sector unreadable' refused "($TW_DEV/nvme0n1) does not read whole"

t create-n-refuses
world
echo 1 > "$T/stub/zpool.n.rc"
run_init --yes --nvme "$NV"
check 'zpool create -n refusing' refused 'zpool create -n refuses --nvme'
check 'with its message' err_has 'invalid vdev specification'
check 'no word of -f, which it did not ask for' not err_has 'has no -f'
printf '%s\n' 'invalid vdev specification' "use '-f' to override the following errors:" \
	'mirror contains devices of different sizes' > "$T/stub/zpool.n.err"
run_init --yes --nvme "$NV"
check 'zpool asks for -f' refused 'mirror contains devices of different sizes'
check '...says tower-init has none' err_has 'tower-init has no -f'

t words-only
world
run_init --yes --nvme "$NV" --hdd 'mirror'
check '--hdd with no device' refused '--hdd: no device'

t state-mounts-missing
world
rm -f "$TW_SHARE/state-mounts"
run_init --yes --nvme "$NV"
check 'no state-mounts' refused "no $TW_SHARE/state-mounts"

t state-mounts-empty
world
printf '# none\n\n' > "$TW_SHARE/state-mounts"
run_init --yes --nvme "$NV"
check 'a state-mounts with no dataset' refused 'lists no state dataset'

t state-mounts-outside
world
echo 'hdd/x /var/lib/x' >> "$TW_SHARE/state-mounts"
run_init --dry-run --nvme "$NV"
check 'a dataset outside nvme/sys, even on a dry run' refused "state-mounts: 'hdd/x' is not a dataset under nvme/sys"
echo 'nvme/sys/a/b /var/lib/b' > "$TW_SHARE/state-mounts"
run_init --yes --nvme "$NV"
check 'a nested one' refused "state-mounts: 'nvme/sys/a/b' is not a dataset under nvme/sys"

t stick-unmounted
world
printf 'tmpfs / tmpfs rw 0 0\n' > "$TW_PROC/mounts"
run_init --yes --nvme "$NV"
check 'no mounted stick' refused 'the boot stick is not mounted'

# ================================================================ a failure after writing: exit 1, said, the rest not run
t zfs-create-fails
world
: > "$T/stub/zfs.fail.nvme_sys_log"
run_init --yes --nvme "$NV" --hdd "$HD"
check 'exit 1' eq "$rc" 1
check 'FAILED on stderr' err_has 'tower-init: FAILED: zfs create nvme/sys/log'
check 'the way out: the pool' grep -qx '  zpool destroy nvme' "$T/work/err"
check '...its disks' grep -qx "  wipefs -a $ID/nvme-A $ID/nvme-B $ID/nvme-C" "$T/work/err"
check '...then the same again' err_has 'then run the same command again'
check 'nothing after the failed command ran' not called_like '^zfs create nvme/sys/samba\|^zpool create -o .* hdd '
check 'logged' logged 'toweros-init: failed'

t nvme-alone-fails # what to destroy names this run's pool alone, never the hdd that was there
world
there hdd
: > "$T/stub/zfs.fail.nvme_sys"
run_init --yes --nvme "$NV"
check 'exit 1' eq "$rc" 1
check 'nvme' grep -qx '  zpool destroy nvme' "$T/work/err"
check 'hdd is not named' not err_has hdd

t hdd-fails-after-nvme # nvme is whole: hdd alone again
world
: > "$T/stub/zpool.fail.hdd"
run_init --yes --nvme "$NV" --hdd "$HD"
check 'exit 1' eq "$rc" 1
check 'no pool hdd: nothing to destroy' not err_has destroy
check 'its disks alone' grep -qx "  wipefs -a $ID/ata-X $ID/ata-Y" "$T/work/err"
check 'then hdd alone' err_has 'then run tower-init again with --hdd alone (nvme is whole)'

finish
