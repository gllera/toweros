#!/bin/sh
# tests/state.test.sh: tower-state (design §3.9) and pstore-archive (§3.10). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh state
. "$(dirname "$0")/harness.sh"

TS=$ROOT/rootfs/etc/init.d/tower-state
PA=$ROOT/rootfs/etc/init.d/pstore-archive

TW_SHARE=$T/share
export TW_SHARE
BOOT_ID=0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0
ID=toweros-20261003.1
M=$T/m # state mountpoints other than /var/log live under here

setup() {
	for s in einfo ewarn eerror ebegin eend install sync umount after before need use; do stub "$s"; done
	rm -rf "$TW_SHARE" "$M"
	mkdir -p "$TW_SHARE" "$TW_PROC/sys/kernel/random" "$TW_PROC/self" "$TW_SYS/fs/pstore"
	echo "$BOOT_ID" > "$TW_PROC/sys/kernel/random/boot_id"
	fx_efivar LoaderEntrySelected "$ID.conf"
	: > "$TW_PROC/self/mounts"
	printf '%s\n' "nvme/sys/qemu $M/etc/libvirt/qemu" "nvme/sys/libvirt $M/var/lib/libvirt" \
		"nvme/sys/log $TW_VARLOG" > "$TW_SHARE/state-mounts"
	printf '%s\n' "755 0 0 $M/var/lib/libvirt/qemu" "700 0 0 $M/var/lib/libvirt/secrets" \
		"755 0 0 $TW_VARLOG/toweros" "750 12 34 $TW_VARLOG/libvirt" > "$TW_SHARE/state-skel"
}
ts_start() ( . "$TS" > /dev/null; start )
ts_stop() ( . "$TS" > /dev/null; stop )
ts_depend() ( unset -f before; . "$TS" > /dev/null; depend )
pa_start() ( . "$PA" > /dev/null; start )
pa_depend() ( unset -f before; . "$PA" > /dev/null; depend )
last() { cat "$TW_RUN/toweros/last-shutdown"; }
boots_last() { tail -n 1 "$TW_VARLOG/toweros/boots"; }

# ================================================================ tower-state start
t ts-noimport
setup
fx_cmdline 'toweros.noimport'
ts_start
check 'rc 0' eq $? 0
check 'no mount' not called_like '^mount'
check 'no install' not called_like '^install'
check 'last-shutdown absent' not test -e "$TW_RUN/toweros/last-shutdown"
check 'no boots line' not test -e "$TW_VARLOG/toweros/boots"

t ts-noimport-runfile
setup
touch "$TW_RUN/toweros.noimport"
ts_start
check 'rc 0' eq $? 0
check 'no mount' not called_like '^mount'
check 'last-shutdown absent' not test -e "$TW_RUN/toweros/last-shutdown"

t ts-mounts
setup
ts_start
check 'rc 0' eq $? 0
check 'qemu mounted -t zfs' called "mount -t zfs nvme/sys/qemu $M/etc/libvirt/qemu"
check 'libvirt mounted -t zfs' called "mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt"
check 'log mounted -t zfs' called "mount -t zfs nvme/sys/log $TW_VARLOG"
check 'state-mounts order 1<2' before "mount -t zfs nvme/sys/qemu $M/etc/libvirt/qemu" "mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt"
check 'state-mounts order 2<3' before "mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt" "mount -t zfs nvme/sys/log $TW_VARLOG"
check 'exactly three mounts' eq "$(ncalls '^mount')" 3
check 'mountpoints created' test -d "$M/etc/libvirt/qemu" -a -d "$M/var/lib/libvirt"

t ts-mount-already
setup
echo "nvme/sys/qemu $M/etc/libvirt/qemu zfs rw,xattr,noacl 0 0" > "$TW_PROC/self/mounts"
ts_start
check 'rc 0' eq $? 0
check 'an already mounted dataset is not stacked' not called "mount -t zfs nvme/sys/qemu $M/etc/libvirt/qemu"
check 'the others are mounted' called "mount -t zfs nvme/sys/log $TW_VARLOG"

t ts-mount-trailing-slash
# a mountpoint given with trailing slashes is the mount's own, without them (/ stays): one already there is not
# stacked, and stop unmounts it by that name. A module's mount is refused at build unless canonical (modules.sh's
# _mod_load); this trim stays, a second guard for a state-mounts line laid another way
setup
printf '%s\n' "nvme/sys/qemu $M/etc/libvirt/qemu/" "nvme/sys/libvirt $M/var/lib/libvirt//" \
	"nvme/sys/log $TW_VARLOG" > "$TW_SHARE/state-mounts"
echo "nvme/sys/qemu $M/etc/libvirt/qemu zfs rw,xattr,noacl 0 0" > "$TW_PROC/self/mounts"
ts_start
check 'rc 0' eq $? 0
check 'mounted already: not stacked' not called_like "^mount -t zfs nvme/sys/qemu "
check 'the other mounted, without the slashes' called "mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt"
: > "$T/calls"
ts_stop
check 'stop: unmounted without the slashes' called "umount $M/var/lib/libvirt"
check '...the other too' called "umount $M/etc/libvirt/qemu"

t ts-mount-fails
setup
stub mount '[ "$3" = nvme/sys/libvirt ] && exit 1; exit 0'
ts_start
check 'rc 1' eq $? 1
check 'eerror' called_like '^eerror'
check 'the first one was mounted' called "mount -t zfs nvme/sys/qemu $M/etc/libvirt/qemu"
check 'nothing after the failure' not called "mount -t zfs nvme/sys/log $TW_VARLOG"
check 'no skeleton' not called_like '^install'
check 'last-shutdown absent' not test -e "$TW_RUN/toweros/last-shutdown"
check 'rollback: the earlier mount is unmounted' called "umount $M/etc/libvirt/qemu"
check 'rollback after the failed mount' before "mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt" "umount $M/etc/libvirt/qemu"
check 'the failed mount is not unmounted' not called "umount $M/var/lib/libvirt"
check 'exactly one umount' eq "$(ncalls '^umount')" 1

t ts-mount-fails-stderr
# the failure's line ends with what mount said on stderr, its last two lines (lib.sh's tw_try)
setup
stub mount '[ "$3" = nvme/sys/libvirt ] || exit 0; echo "filesystem '"'"'nvme/sys/libvirt'"'"' cannot be mounted," >&2
echo "unable to open the dataset: no such dataset" >&2; exit 1'
ts_start
check 'rc 1' eq $? 1
check 'eerror with the stderr' called "eerror tower-state: mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt failed; rolling back this boot's state mounts: filesystem 'nvme/sys/libvirt' cannot be mounted, | unable to open the dataset: no such dataset"
check 'logged with it' logged "toweros-tower-state: mount -t zfs nvme/sys/libvirt $M/var/lib/libvirt failed; state stays on the RAM root: filesystem 'nvme/sys/libvirt' cannot be mounted, | unable to open the dataset: no such dataset\$"

t ts-mount-fails-last
setup
stub mount '[ "$3" = nvme/sys/log ] && exit 1; exit 0'
ts_start
check 'rc 1' eq $? 1
check 'rollback in reverse order 2<1' before "umount $M/var/lib/libvirt" "umount $M/etc/libvirt/qemu"
check 'rollback umounts the two made' eq "$(ncalls '^umount')" 2
check 'never unmounts the failed one' not called "umount $TW_VARLOG"

t ts-mount-fails-preexisting
setup
echo "nvme/sys/qemu $M/etc/libvirt/qemu zfs rw,xattr,noacl 0 0" > "$TW_PROC/self/mounts"
stub mount '[ "$3" = nvme/sys/log ] && exit 1; exit 0'
ts_start
check 'rc 1' eq $? 1
check 'rollback of the mount this run made' called "umount $M/var/lib/libvirt"
check 'a mount this run did not make is left alone' not called "umount $M/etc/libvirt/qemu"

t ts-mount-fails-rollback-busy
setup
stub mount '[ "$3" = nvme/sys/log ] && exit 1; exit 0'
stub umount "[ \"\$1\" = '$M/var/lib/libvirt' ] && exit 1; exit 0"
ts_start
check 'rc 1' eq $? 1
check 'a failed rollback umount is logged' called_like "^eerror .*umount.*$M/var/lib/libvirt"
check 'the rest still rolled back' called "umount $M/etc/libvirt/qemu"

t ts-no-state-mounts-file
setup
rm -f "$TW_SHARE/state-mounts"
ts_start
check 'missing state-mounts → rc 1' eq $? 1
check 'eerror' called_like '^eerror'

t ts-skeleton
setup
mkdir -p "$M/var/lib/libvirt/qemu" "$TW_VARLOG/libvirt"
ts_start
check 'rc 0' eq $? 0
check 'missing dir created with mode and owner' called "install -d -m 700 -o 0 -g 0 $M/var/lib/libvirt/secrets"
check 'missing /var/log/toweros created' called "install -d -m 755 -o 0 -g 0 $TW_VARLOG/toweros"
check 'existing dir untouched' not called_like "^install .* $M/var/lib/libvirt/qemu\$"
check 'existing dir with other owner untouched' not called_like "^install .* $TW_VARLOG/libvirt\$"
check 'only the two missing ones' eq "$(ncalls '^install')" 2
check 'skeleton after the mounts' before "mount -t zfs nvme/sys/log $TW_VARLOG" "install -d -m 700 -o 0 -g 0 $M/var/lib/libvirt/secrets"
check 'never chmod' not called_like '^chmod'

t ts-marker-clean
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000000 oldboot" > "$TW_VARLOG/toweros/boots"
echo "1700000500 oldboot" > "$TW_VARLOG/toweros/clean-shutdown"
ts_start
check 'rc 0' eq $? 0
check 'clean' eq "$(last)" clean
check 'marker consumed' not test -e "$TW_VARLOG/toweros/clean-shutdown"
check 'the consumption is synced (a crash inside the next ZFS commit would read clean again)' called "sync -f $TW_VARLOG"
check 'boots line appended' eq "$(wc -l < "$TW_VARLOG/toweros/boots" | tr -d ' ')" 2
check 'boots line = <epoch> <boot_id> <booted_id> clean' sh -c 'echo "$1" | grep -Eq "^[0-9]{10,} $2 $3 clean\$"' x "$(boots_last)" "$BOOT_ID" "$ID"

# the previous boot's records: toweros-early moved them from their efivars into /run/toweros/last-reboot, boots'
# fields (R190); tower-state appends them to the boots line, and reads no efivar
lastreboot() { mkdir -p "$TW_RUN/toweros"; echo "$1" > "$TW_RUN/toweros/last-reboot"; }
t ts-marker-hard-reboot-reason
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000000 oldboot" > "$TW_VARLOG/toweros/boots"
lastreboot hard-reboot=backstop__trial_not_blessed
fx_efivar_guid TowerOSHardReboot stale "$TW_GUID_TW" # early's to read: not tower-state's
ts_start
check 'rc 0' eq $? 0
check 'unclean (no marker)' eq "$(last)" unclean
check 'boots line carries the reason' sh -c 'echo "$1" | grep -Eq "^[0-9]{10,} $2 $3 unclean hard-reboot=backstop__trial_not_blessed\$"' x "$(boots_last)" "$BOOT_ID" "$ID"
check 'no efivar touched' not called_like '^chattr'
check '...the one there left' test -e "$TW_EFIVARS/TowerOSHardReboot-$TW_GUID_TW"
check 'logged' logged 'toweros-tower-state: last shutdown: unclean (hard-reboot=backstop__trial_not_blessed)'

t ts-marker-bless-verdict
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000000 oldboot" > "$TW_VARLOG/toweros/boots"
lastreboot 'hard-reboot=bless__marked_bad__watchdog_not_held bless=marked-bad_L2_L9__x'
ts_start
check 'boots line carries both fields' sh -c 'echo "$1" | grep -Eq "^[0-9]{10,} $2 $3 unclean hard-reboot=bless__marked_bad__watchdog_not_held bless=marked-bad_L2_L9__x\$"' x "$(boots_last)" "$BOOT_ID" "$ID"

t ts-marker-maintenance-stop
# a maintenance boot (noimport) wrote no marker on the state, which it never mounted: its clean stop is
# TowerOSCleanStop, which early moved into last-reboot. Clean
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000000 oldboot $ID unclean" > "$TW_VARLOG/toweros/boots"
lastreboot "maintenance-stop=$BOOT_ID"
ts_start
check 'clean' eq "$(last)" clean
check 'boots line says it' sh -c 'echo "$1" | grep -Eq "^[0-9]{10,} $2 $3 clean maintenance-stop=$2\$"' x "$(boots_last)" "$BOOT_ID" "$ID"
check 'not logged as unclean' not logged 'last shutdown: unclean'
echo "1700000500 oldboot" > "$TW_VARLOG/toweros/clean-shutdown" # the boot before the maintenance one stopped clean
: > "$T/calls"
ts_start
check 'with the marker there too: clean' eq "$(last)" clean
check '...the marker consumed' not test -e "$TW_VARLOG/toweros/clean-shutdown"
check '...synced' called "sync -f $TW_VARLOG"

t ts-marker-clean-no-reason
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000500 oldboot" > "$TW_VARLOG/toweros/clean-shutdown"
ts_start
check 'boots line has no reason field' sh -c 'echo "$1" | grep -Eq " clean\$"' x "$(boots_last)"
check 'no last-reboot file' [ ! -e "$TW_RUN/toweros/last-reboot" ]

t ts-marker-clean-first-boot
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000500 oldboot" > "$TW_VARLOG/toweros/clean-shutdown"
ts_start
check 'marker wins over an empty history' eq "$(last)" clean

t ts-marker-unclean
setup
mkdir -p "$TW_VARLOG/toweros"
echo "1700000000 oldboot $ID clean" > "$TW_VARLOG/toweros/boots"
ts_start
check 'unclean' eq "$(last)" unclean
check 'boots line ends unclean' sh -c 'echo "$1" | grep -Eq "^[0-9]+ $2 $3 unclean\$"' x "$(boots_last)" "$BOOT_ID" "$ID"

t ts-marker-unknown
setup
ts_start
check 'unknown' eq "$(last)" unknown
check 'boots created with one line' eq "$(wc -l < "$TW_VARLOG/toweros/boots" | tr -d ' ')" 1
check 'boots line ends unknown' sh -c 'echo "$1" | grep -Eq "^[0-9]+ $2 $3 unknown\$"' x "$(boots_last)" "$BOOT_ID" "$ID"

t ts-marker-empty-boots
setup
mkdir -p "$TW_VARLOG/toweros"
: > "$TW_VARLOG/toweros/boots"
ts_start
check 'empty history → unknown' eq "$(last)" unknown

t ts-booted-id-fallback
setup
rm -f "$(efivar_path LoaderEntrySelected)"
fx_manifest toweros-20261002.7
ts_start
check 'booted_id from the manifest' sh -c 'echo "$1" | grep -Eq " toweros-20261002\.7 unknown\$"' x "$(boots_last)"

t ts-booted-id-none
setup
rm -f "$(efivar_path LoaderEntrySelected)"
ts_start
check 'rc 0 without any id' eq $? 0
check 'booted_id ? when unknown' sh -c 'echo "$1" | grep -Eq " \? unknown\$"' x "$(boots_last)"

# ================================================================ tower-state stop
t ts-stop
setup
mkdir -p "$TW_VARLOG/toweros"
ts_stop
check 'rc 0' eq $? 0
check 'marker = <epoch> <boot_id>' sh -c 'grep -Eqx "[0-9]{10,} $2" "$1"' x "$TW_VARLOG/toweros/clean-shutdown" "$BOOT_ID"
check 'sync -f /var/log' called "sync -f $TW_VARLOG"
check 'sync before the first umount' before_like '^sync -f' '^umount'
check 'never a bare sync' eq "$(ncalls '^sync')" "$(ncalls '^sync -f')"
check 'umount in reverse order 3<2' before "umount $TW_VARLOG" "umount $M/var/lib/libvirt"
check 'umount in reverse order 2<1' before "umount $M/var/lib/libvirt" "umount $M/etc/libvirt/qemu"
check 'three umounts' eq "$(ncalls '^umount')" 3

t ts-stop-marker-before-umount
setup
stub umount '[ -s "$TW_VARLOG/toweros/clean-shutdown" ] || echo "umount-before-marker" >> "$T/calls"'
ts_stop
check 'the marker exists when umount runs' not called 'umount-before-marker'

t ts-stop-no-toweros-dir
setup
ts_stop
check 'creates /var/log/toweros for the marker' test -s "$TW_VARLOG/toweros/clean-shutdown"

t ts-stop-busy
setup
stub umount '[ "$1" = "$TW_VARLOG" ] && exit 1; exit 0'
ts_stop
check 'rc 0 with a busy umount' eq $? 0
check 'busy umount logged' called_like '^ewarn .*'"$TW_VARLOG"
check 'the rest still unmounted' called "umount $M/etc/libvirt/qemu"

t ts-stop-noimport
setup
fx_cmdline 'toweros.noimport'
RC_RUNLEVEL=shutdown ts_stop
check 'rc 0' eq $? 0
check 'no marker on the RAM root' not test -e "$TW_VARLOG/toweros/clean-shutdown"
check 'no umount' not called_like '^umount'
# a maintenance boot's clean stop: an NV efivar under the towerOS GUID, its boot_id, which the next boot's early reads
check 'TowerOSCleanStop = the boot_id' holds "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW" "$BOOT_ID"
check '...not under the loader GUID' not test -e "$(efivar_path TowerOSCleanStop)"
fx_efivar_guid TowerOSCleanStop stale "$TW_GUID_TW"
: > "$T/calls"
RC_RUNLEVEL=shutdown ts_stop
check 'over a stale one: chattr -i first' called "chattr -i $TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW"
check '...rewritten' holds "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW" "$BOOT_ID"
rm -f "$TW_PROC/sys/kernel/random/boot_id"
RC_RUNLEVEL=shutdown ts_stop
check 'no boot_id: unknown' holds "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW" unknown
rm -f "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW"
mkdir "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW" # a directory where the variable goes: the write fails
RC_RUNLEVEL=shutdown ts_stop
check 'a write that fails: rc 0' eq $? 0
check '...said' called_like '^ewarn tower-state: could not record the clean stop'

t ts-stop-noimport-not-shutdown
# an operator's stop or restart mid-boot is no clean stop of the boot: OpenRC's runlevel says which (busybox init's
# ::shutdown runs `openrc shutdown` for a reboot and a poweroff alike)
setup
fx_cmdline 'toweros.noimport'
for rl in default boot ''; do
	RC_RUNLEVEL=$rl ts_stop
	check "runlevel '$rl': rc 0" eq $? 0
	check '...no TowerOSCleanStop' not test -e "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW"
done
check '...said' called_like '^einfo tower-state: stopped outside a shutdown'
RC_RUNLEVEL=reboot ts_stop
check "runlevel 'reboot': recorded" holds "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW" "$BOOT_ID"

t ts-stop-no-efivar
setup
ts_stop
check 'a boot with its state writes no TowerOSCleanStop' not test -e "$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW"

t ts-depend
setup
ts_depend
check 'after zfs-import' called 'after zfs-import'
for s in syslog klogd pstore-archive virtlogd libvirtd; do
	check "before $s" grep -Eq "^before (.* )?$s( |\$)" "$T/calls"
done
check 'no need' not called_like '^need'

# ================================================================ pstore-archive
pa_setup() {
	setup
	passthru cp
	passthru cmp
	passthru rm
	printf 'Panic#1 Part1\nOops\n' > "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
	printf 'Panic#1 Part2\nCall Trace\n' > "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"
	mkdir -p "$TW_VARLOG"
}
mounts_zfs() { echo "nvme/sys/log $TW_VARLOG zfs rw,noatime,xattr,noacl,casesensitive 0 0" >> "$TW_PROC/self/mounts"; }
archive_dir() { set +f; for d in "$TW_VARLOG"/pstore/*; do [ -d "$d" ] && echo "$d"; done; }

t pa-dataset
pa_setup
echo "tmpfs /run tmpfs rw 0 0" >> "$TW_PROC/self/mounts"
mounts_zfs
pa_start
check 'rc 0' eq $? 0
D=$(archive_dir)
check 'one archive dir' eq "$(echo "$D" | grep -c .)" 1
check 'dir = <UTC stamp>-<boot_id 8 chars>' sh -c 'echo "${1##*/}" | grep -Eqx "[0-9]{8}T[0-9]{6}Z-0f1e2d3c"' x "$D"
printf 'Panic#1 Part1\nOops\n' > "$T/work/r1"
printf 'Panic#1 Part2\nCall Trace\n' > "$T/work/r2"
check 'record 1 copy intact' cmp -s "$D/dmesg-efi_pstore-1" "$T/work/r1"
check 'record 2 copy intact' cmp -s "$D/dmesg-efi_pstore-2" "$T/work/r2"
check 'cp -p' called_like "^cp -p .*dmesg-efi_pstore-1"
check 'sync -f on the archive dir' called "sync -f $D"
check 'record 1 removed from pstore' not test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'record 2 removed from pstore' not test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"
check 'sync before the first rm' before_like '^sync -f' "^rm .*$TW_SYS/fs/pstore"
check 'cmp before its rm' before_like "^cmp .*pstore-1" "^rm .*$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'never a bare sync' eq "$(ncalls '^sync')" "$(ncalls '^sync -f')"

t pa-empty
pa_setup
rm -f "$TW_SYS/fs/pstore/"*
mounts_zfs
pa_start
check 'rc 0' eq $? 0
check 'no archive dir' not test -e "$TW_VARLOG/pstore"
check 'no cp' not called_like '^cp'

t pa-tmpfs
pa_setup
echo "tmpfs $TW_VARLOG tmpfs rw 0 0" >> "$TW_PROC/self/mounts"
pa_start
check 'rc 0' eq $? 0
check 'record 1 left in NVRAM' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'record 2 left in NVRAM' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"
check 'nothing removed' not called_like '^rm'
check 'logged left in NVRAM' logged 'left in NVRAM'

t pa-not-mounted
pa_setup
pa_start
check 'rc 0' eq $? 0
check 'records kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'logged left in NVRAM' logged 'left in NVRAM'

t pa-other-dataset
pa_setup
echo "nvme/sys/libvirt $TW_VARLOG zfs rw 0 0" >> "$TW_PROC/self/mounts"
pa_start
check 'another dataset on /var/log → records kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"

t pa-overmounted
pa_setup
mounts_zfs
echo "tmpfs $TW_VARLOG tmpfs rw 0 0" >> "$TW_PROC/self/mounts"
pa_start
check 'tmpfs over the dataset → records kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'nothing removed' not called_like '^rm'

t pa-noimport
pa_setup
mounts_zfs
fx_cmdline 'toweros.noimport'
pa_start
check 'rc 0' eq $? 0
check 'noimport → records kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'nothing removed' not called_like '^rm'

t pa-cmp-fails
pa_setup
mounts_zfs
stub cmp 'case "$*" in *pstore-2*) exit 1 ;; esac; PATH="$REALPATH" exec cmp "$@"'
pa_start
check 'rc 0' eq $? 0
check 'good record removed' not test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'record with a cmp failure kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"
check 'cmp failure logged' logged 'pstore-2'

t pa-cp-fails
pa_setup
mounts_zfs
stub cp 'case "$*" in *pstore-1*) exit 1 ;; esac; PATH="$REALPATH" exec cp "$@"'
pa_start
check 'rc 0' eq $? 0
check 'record whose copy failed kept' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'the other one archived and removed' not test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"

t pa-sync-fails
pa_setup
mounts_zfs
stub sync 'exit 1'
pa_start
check 'rc 0' eq $? 0
check 'nothing deleted from NVRAM: the copies are not known durable' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check '...both' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-2"
check 'logged' logged 'toweros-pstore-archive: .*sync.*left in NVRAM'

t pa-mkdir-fails
pa_setup
mounts_zfs
: > "$TW_VARLOG/pstore" # a file where the dir should go
pa_start
check 'rc 0' eq $? 0
check 'records kept when the archive dir cannot be made' test -e "$TW_SYS/fs/pstore/dmesg-efi_pstore-1"
check 'nothing removed' not called_like "^rm .*$TW_SYS"

t pa-depend
setup
pa_depend
check 'after tower-state' called 'after tower-state'
check 'no need' not called_like '^need'

finish
