#!/bin/sh
# tests/early.test.sh: toweros-early (design §3.0, §3.2, §5.1; R7–R14, R25). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh early
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

EARLY=$ROOT/rootfs/usr/libexec/toweros/early
INITD=$ROOT/rootfs/etc/init.d/toweros-early
E=$TW_STICK/loader/entries
KVER=6.18.54-0-lts
N=toweros-20261003.2  # newest (the booted version unless stated)
P=toweros-20260901.1  # previous blessed
Q=toweros-20260801.1  # older blessed
PU=438CE9C2-1D2B-4C1E-9A3F-0123456789AB
HASH='$6$saltsalt$abcdefghijklmnopqrstuvwxyzABCDEFGHIJ0123456789./abcdefghijklmnopqrstuvwxyzABCDEFGHIJ0123'
mode() { stat -c %a "$1"; }
VFAT="mount -t vfat -o ro,nodev,nosuid,noexec,uid=0,gid=0,fmask=0177,dmask=0077 /dev/sdb1 $TW_STICK"

# world ID: the common fixture: the stick of ID (modloop + manifest hash + seed), kver, stubs.
world() {
	id=$1
	stub uname 'echo '"$KVER"
	stub chpasswd 'cat > "$T/chpasswd.in"'
	passthru sha256sum
	echo /dev/sdb1 > "$T/stub/blkid.out"
	fx_efivar LoaderDevicePartUUID "$PU"
	mkdir -p "$TW_STICK/toweros/$id" "$TW_STICK/seed" "$TW_MODLOOP/$KVER" "$TW_MODULES/$KVER/kernel" "$TW_ETC/ssh" \
		"$TW_SHARE"
	echo "modloop of $id" > "$TW_STICK/toweros/$id/modloop.squashfs"
	fx_manifest "$id" "TOWEROS_MODLOOP_SHA256=$(PATH=$REALPATH sha256sum < "$TW_STICK/toweros/$id/modloop.squashfs" | cut -d' ' -f1)"
	: > "$TW_MODLOOP/$KVER/modules.dep" # what the (stubbed) loop mount would show
	echo cpio-copy > "$TW_MODULES/$KVER/kernel/x.ko.gz"
	printf '%s\n' vfio-pci vfio_iommu_type1 xhci-pci xhci-pci-renesas ehci-pci uhci-hcd ohci-pci usb-storage uas sd_mod \
		vfat nls_cp437 nls_utf8 squashfs loop efi_pstore usbhid hid-generic efivarfs softdog > "$TW_SHARE/bootstrap-modules"
	for k in rsa ecdsa ed25519; do
		printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\n%s\n-----END OPENSSH PRIVATE KEY-----\n' "$k" \
			> "$TW_STICK/seed/ssh_host_${k}_key"
		echo "ssh-$k AAAA $k" > "$TW_STICK/seed/ssh_host_${k}_key.pub"
	done
	printf '%s\n' "$HASH" > "$TW_STICK/seed/root.hash"
	# efivarfs already mounted by OpenRC's sysfs (the usual case)
	echo "efivarfs $TW_EFIVARS efivarfs rw,nosuid,nodev,noexec,relatime 0 0" > "$TW_PROC/mounts"
	: > "$TW_DEV/tty1"
}
trial_world() { # ID FILE: a trial of FILE (renamed by sd-boot), with P blessed
	world "$1"
	fx_entry "$2"
	fx_entry "$P.conf"
	fx_efivar LoaderBootCountPath "\\loader\\entries\\$2"
	fx_efivar LoaderEntrySelected "$1.conf"
	fx_efivar_list LoaderEntries "$1.conf" "$P.conf"
}
blessed_world() { # ID OTHER…: a blessed default boot of ID; the other blessed entries; ID first in the menu
	world "$1"
	_b=$1
	shift
	for _x; do fx_entry "$_x.conf"; done
	fx_efivar LoaderEntrySelected "$_b.conf"
	_l=
	for _x; do _l="$_l $_x.conf"; done
	# shellcheck disable=SC2086
	fx_efivar_list LoaderEntries $_l
}
# run_early: early, then its spawns' calls logged: it waits for neither the backstop nor the sysrq guard, so on a loaded
# box their setsid stub may log after early ended, and after a case emptied the calls or looked at them. 5 s at most,
# real time, until no process of early's (a child not yet exec'ed) or of that stub is left
run_early() {
	sh "$EARLY" > "$T/out" 2>&1
	rc=$?
	_n=0
	while [ "$_n" -lt 50 ] && spawning; do
		"$SLEEP_BIN" 0.1
		_n=$((_n + 1))
	done
}
spawning() { cat /proc/[0-9]*/cmdline 2> /dev/null | tr '\000' '\n' | grep -qx "$EARLY\|$T/bin/setsid"; }
early_is() { eq "$(cat "$TW_RUN/toweros/early" 2> /dev/null)" "$1"; }
hard_rebooted() { called 'reboot -n -f' && called_like '^setsid sh -c .*sysrq'; }
no_reboot() { not called_like '^reboot'; }
stopped() { [ -e "$TW_RUN/toweros.noimport" ] && [ -e "$TW_RUN/toweros.hold" ]; }
# early_watch: reboot, setsid and touch stubs that also log "early-set: <call>" when $TW_RUN/toweros/early is
# non-empty at call time, and "hold-set: <call>" when $TW_RUN/toweros.hold exists. §3.0/R12: early is written
# BEFORE any shell, stop or reboot (else the backstop's guard fires at 300 s during a shell or a stop). The stop
# path creates its flags with touch (§3.2), so the touch stub sees the moment they appear.
early_watch() {
	_w='[ -s "$TW_RUN/toweros/early" ] && echo "early-set: $(basename "$0") $*" >> "$T/calls"
[ -e "$TW_RUN/toweros.hold" ] && echo "hold-set: $(basename "$0") $*" >> "$T/calls"'
	stub reboot "$_w
exit 0"
	stub setsid "$_w
exit 0"
	stub touch "$_w"'
PATH="$REALPATH" exec touch "$@"'
}

TW_SHARE=$T/share
export TW_SHARE

# ================================================================ init.d script
t initd
check 'init.d script exists and is executable' test -x "$INITD"
check 'openrc-run shebang' eq "$(head -n 1 "$INITD")" '#!/sbin/openrc-run'
deps=$(
	after() { echo "after $*"; }
	before() { echo "before $*"; }
	need() { echo "need $*"; }
	use() { echo "use $*"; }
	. "$INITD"
	depend
)
check 'depend: after devfs sysfs watchdog' eq "$(echo "$deps" | grep '^after')" 'after devfs sysfs watchdog'
check 'depend: before udev cgroups' eq "$(echo "$deps" | grep '^before')" 'before udev cgroups'
check 'depend: no need (watchdog failure must not stop early)' not eval 'echo "$deps" | grep -q "^need"'
check 'start runs the libexec program' grep -q '/usr/libexec/toweros/early' "$INITD"
check 'programs executable' test -x "$EARLY"

# ================================================================ healthy trial
t healthy-trial
trial_world "$N" "$N+2-1.conf"
run_early
check 'rc 0' eq "$rc" 0
check 'early = ok' early_is ok
check 'backstop spawned' called 'setsid /usr/libexec/toweros/backstop'
check 'backstop spawned first (step 0)' eq "$(head -n 1 "$T/calls")" 'setsid /usr/libexec/toweros/backstop'
check 'backstop.trial' test -e "$TW_RUN/toweros/backstop.trial"
check 'trial file = countpath file' eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"
check 'a counted trial is not marked unrenamed' test ! -e "$TW_RUN/toweros/trial.unrenamed"
check 'trial recorded before the stick wait' before_like '^setsid /usr' '^blkid'
check 'not disarmed (P is blessed)' test ! -e "$TW_RUN/toweros/backstop.disarm"
check 'first modprobe = vfio-pci' eq "$(grep '^modprobe' "$T/calls" | head -n 1)" 'modprobe vfio-pci'
check 'second modprobe = vfio_iommu_type1' eq "$(grep '^modprobe' "$T/calls" | sed -n 2p)" 'modprobe vfio_iommu_type1'
check 'the rest in one modprobe -a, file order, without the vfio pair' \
	eq "$(grep '^modprobe' "$T/calls" | sed -n 3p)" \
	"modprobe -a xhci-pci xhci-pci-renesas ehci-pci uhci-hcd ohci-pci usb-storage uas sd_mod vfat nls_cp437 nls_utf8 \
squashfs loop efi_pstore usbhid hid-generic efivarfs softdog"
check 'three modprobes in all' eq "$(ncalls '^modprobe')" 3
check 'modules before the stick wait' before_like '^modprobe -a' '^blkid'
check 'stick looked up by the lower-cased PARTUUID' \
	called "blkid -c /dev/null -t PARTUUID=$(echo "$PU" | tr 'A-Z' 'a-z') -o device"
check 'vfat mount options' called "$VFAT"
check 'mount point exists' test -d "$TW_STICK"
check 'no efivarfs mount (already mounted)' not called_like '^mount -t efivarfs'
for k in rsa ecdsa ed25519; do
	check "seed $k private installed" cmp -s "$TW_STICK/seed/ssh_host_${k}_key" "$TW_ETC/ssh/ssh_host_${k}_key"
	check "seed $k private 0600" eq "$(mode "$TW_ETC/ssh/ssh_host_${k}_key")" 600
	check "seed $k pub 0644" eq "$(mode "$TW_ETC/ssh/ssh_host_${k}_key.pub")" 644
done
check 'chpasswd -e' called 'chpasswd -e'
check 'chpasswd stdin = root:<hash>' eq "$(cat "$T/chpasswd.in")" "root:$HASH"
check 'the hash is never logged' not grep -qF 'saltsalt' "$TW_KMSG" "$T/out"
check 'modloop hashed before the loop mount' before_like '^sha256sum' '^mount -t squashfs'
check 'squashfs loop mount' called "mount -t squashfs -o ro,loop $TW_STICK/toweros/$N/modloop.squashfs $TW_MODLOOP"
check '/lib/modules/KVER is a symlink' test -L "$TW_MODULES/$KVER"
check 'into the modloop' eq "$(readlink "$TW_MODULES/$KVER")" "$TW_MODLOOP/$KVER"
check 'the cpio copy is gone' test ! -e "$TW_MODULES/$KVER/kernel/x.ko.gz"
check 'no reboot' no_reboot
check 'no stop' test ! -e "$TW_RUN/toweros.noimport"
check 'no OneShot' no_oneshot

# ================================================================ efi_pstore (R206)
# Alpine's module defaults to pstore_disable=Y. Up to linux 6.18.68 its parameter is writable and the write registers
# the backend (a load-time pstore_disable=0 registers it twice there, and the second, failed pstore_register frees the
# live backend's buffer: "pstore: backend (efi_pstore) writing error (-2)", no record of a panic). From 6.18.69 it is
# read-only, root's write refused too, and read at the load alone.
# fx_pstore KERNEL: modprobe and rmmod as that kernel's efi_pstore: `rw`, a parameter to write (a plain file cannot
# register anything on a write: the load names the backend); `ro`, one no write opens, not root's either
# (/proc/sys/kernel/ostype, the kernel's own 0444 file: a plain 0444 file is root's to write), the backend registered by
# a load with pstore_disable=0. $T/work/{rmmod,reload}-fails: that command fails; no-backend: no load registers one, and
# the backend's name stays what the case wrote
fx_pstore() {
	PSD=$TW_SYS/module/efi_pstore/parameters/pstore_disable PSB=$TW_SYS/module/pstore/parameters/backend
	mkdir -p "${PSB%/*}"
	echo '(null)' > "$PSB"
	stub modprobe 'P="'"$PSD"'" B="'"$PSB"'" K='"$1"'
case " $* " in
*" efi_pstore pstore_disable=0 "*)
	[ ! -e "$T/work/reload-fails" ] || { echo "modprobe: ERROR: could not insert" >&2; exit 1; }
	mkdir -p "${P%/*}"; echo N > "$P"; [ -e "$T/work/no-backend" ] || echo efi_pstore > "$B" ;;
*" efi_pstore "*)
	mkdir -p "${P%/*}"
	if [ $K = ro ]; then ln -s /proc/sys/kernel/ostype "$P"; exit 0; fi
	echo Y > "$P"; [ -e "$T/work/no-backend" ] || echo efi_pstore > "$B" ;;
esac'
	stub rmmod '[ ! -e "$T/work/rmmod-fails" ] || { echo "rmmod: ERROR: Module efi_pstore is in use" >&2; exit 1; }
rm -rf "'"$TW_SYS"'/module/efi_pstore"; [ -e "$T/work/no-backend" ] || echo "(null)" > "'"$PSB"'"'
}
PSTORE_ON='toweros-early: efi_pstore enabled' # tw boot-test wants this line of every boot (its PSTORE_ON)
PSTORE_OFF='toweros-early: efi_pstore: .*panics leave no record'

t efi-pstore-writable
trial_world "$N" "$N+2-1.conf"
fx_pstore rw
run_early
check 'ok' early_is ok
check 'pstore_disable written N after the module loaded' eq "$(cat "$PSD" 2> /dev/null)" N
check 'logged' logged "$PSTORE_ON"
check 'not loaded again: no rmmod, no pstore_disable at a load' not called_like '^rmmod\|pstore_disable='

t efi-pstore-read-only
trial_world "$N" "$N+2-1.conf"
fx_pstore ro
run_early
check 'ok' early_is ok
check 'unloaded, then loaded with the parameter, after the bootstrap modules' \
	in_order '^modprobe -a ' '^rmmod efi_pstore$' '^modprobe efi_pstore pstore_disable=0$' '^blkid'
check 'the backend is registered' eq "$(cat "$PSB")" efi_pstore
check 'logged' logged "$PSTORE_ON"
check '... and no failure' not logged "$PSTORE_OFF"
check 'the refused write prints nothing on the console' not grep -q "can't create" "$T/out"

t efi-pstore-unload-fails
trial_world "$N" "$N+2-1.conf"
fx_pstore ro
: > "$T/work/rmmod-fails"
run_early
check 'never fatal: rc 0, ok' sh -c '[ "$1" = 0 ] && [ "$(cat "$2")" = ok ]' _ "$rc" "$TW_RUN/toweros/early"
check 'logged, with what rmmod said' logged "$PSTORE_OFF (rmmod: ERROR: Module efi_pstore is in use)"
check 'not said enabled' not logged "$PSTORE_ON"
check 'no load of a module that is still there' not called_like 'pstore_disable='

t efi-pstore-reload-fails
trial_world "$N" "$N+2-1.conf"
fx_pstore ro
: > "$T/work/reload-fails"
run_early
check 'never fatal: rc 0, ok' sh -c '[ "$1" = 0 ] && [ "$(cat "$2")" = ok ]' _ "$rc" "$TW_RUN/toweros/early"
check 'logged, with what modprobe said' logged "$PSTORE_OFF (modprobe: ERROR: could not insert)"
check 'not said enabled' not logged "$PSTORE_ON"

t efi-pstore-no-backend
# the module loads with the parameter and registers nothing (firmware whose variables take no write): N is no proof
trial_world "$N" "$N+2-1.conf"
fx_pstore ro
: > "$T/work/no-backend"
run_early
check 'ok' early_is ok
check 'fixture: the parameter reads N' eq "$(cat "$PSD")" N
check 'logged as off' logged "$PSTORE_OFF"
check 'not said enabled' not logged "$PSTORE_ON"

# firmware with ACPI ERST: the kernel's own erst backend is there before any module, pstore takes one alone, and it keeps
# the panics
for kern in rw ro; do
	t "efi-pstore-other-backend-$kern"
	trial_world "$N" "$N+2-1.conf"
	fx_pstore "$kern"
	: > "$T/work/no-backend"
	echo erst > "$PSB"
	run_early
	check "[$kern] ok" early_is ok
	check "[$kern] logged: whose the records are" \
		logged 'toweros-early: efi_pstore not used: pstore has the erst backend: panics are recorded there'
	check "[$kern] not said that panics leave no record" not logged "$PSTORE_OFF"
	check "[$kern] not said enabled" not logged "$PSTORE_ON"
done

t efi-pstore-missing
trial_world "$N" "$N+2-1.conf"
run_early
check 'no efi_pstore parameter (module missing): still ok, logged' sh -c "[ '$rc' = 0 ] && grep -q 'efi_pstore: no pstore_disable parameter' '$TW_KMSG'"

# ================================================================ healthy blessed
t healthy-blessed
blessed_world "$N" "$N" "$P"
run_early
check 'rc 0' eq "$rc" 0
check 'early = ok' early_is ok
check 'backstop spawned' called 'setsid /usr/libexec/toweros/backstop'
check 'no backstop.trial' test ! -e "$TW_RUN/toweros/backstop.trial"
check 'no trial file' test ! -e "$TW_RUN/toweros/trial"
check 'no disarm' test ! -e "$TW_RUN/toweros/backstop.disarm"
check 'no reboot' no_reboot

# ================================================================ the previous boot's records (R190)
# tw_hard_reboot's reason, bless's verdict, a maintenance boot's clean stop: NV efivars under the towerOS GUID that the
# previous boot wrote, read and deleted here at every boot, into /run/toweros/last-reboot as boots' fields (tower-state
# appends them) and kmsg
HRV=$TW_EFIVARS/TowerOSHardReboot-$TW_GUID_TW
BVV=$TW_EFIVARS/TowerOSBlessVerdict-$TW_GUID_TW
CSV=$TW_EFIVARS/TowerOSCleanStop-$TW_GUID_TW
records() {
	fx_efivar_guid TowerOSHardReboot backstop__trial_not_blessed "$TW_GUID_TW"
	fx_efivar_guid TowerOSBlessVerdict marked-bad_L2__x "$TW_GUID_TW"
	fx_efivar_guid TowerOSCleanStop 0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0 "$TW_GUID_TW"
}
LR='hard-reboot=backstop__trial_not_blessed bless=marked-bad_L2__x maintenance-stop=0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0'
t last-reboot
blessed_world "$N" "$N" "$P"
records
run_early
check 'ok' early_is ok
check 'last-reboot: the three as boots fields' eq "$(cat "$TW_RUN/toweros/last-reboot")" "$LR"
check 'each efivar deleted' not test -e "$HRV" -o -e "$BVV" -o -e "$CSV"
check '...chattr -i first' in_order "^chattr -i $HRV\$" "^chattr -i $BVV\$" "^chattr -i $CSV\$"
check 'before the trial and the stick' before_like "^chattr -i $CSV\$" '^blkid'
check 'logged' logged "toweros-early: the previous boot: $LR\$"

for f in 'cmdline toweros.hold' 'cmdline toweros.noimport'; do
	t "last-reboot-${f#* }"
	blessed_world "$N" "$N" "$P"
	records
	fx_cmdline "${f#* }"
	run_early
	check 'read under it too' eq "$(cat "$TW_RUN/toweros/last-reboot")" "$LR"
	check '...and deleted' not test -e "$HRV" -o -e "$BVV" -o -e "$CSV"
done

t last-reboot-some
blessed_world "$N" "$N" "$P"
fx_efivar_guid TowerOSBlessVerdict 'not a token' "$TW_GUID_TW"
run_early
check 'one record' eq "$(cat "$TW_RUN/toweros/last-reboot")" bless=not_a_token

t last-reboot-none
blessed_world "$N" "$N" "$P"
early_watch
run_early
check 'no record: no file' not test -e "$TW_RUN/toweros/last-reboot"
check '...no efivar touched' not called_like '^chattr'

t last-reboot-then-failure
# a failure of this boot later records its own reason: last-reboot keeps the previous boot's
blessed_world "$N" "$N" "$P"
records
rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc"
run_early
check 'hard reboot' hard_rebooted
check "the previous boot's reason in last-reboot" eq "$(cat "$TW_RUN/toweros/last-reboot")" "$LR"
check "this boot's own in the efivar" holds "$HRV" early_failure__stick__with_no_stick_or_no_efivars__retrying

t last-reboot-delete-fails
# a record that does not delete would be read again at every boot, and said of each: a maintenance boot's clean stop
# would make every later unclean shutdown clean. Only a record deleted is the previous boot's; one that stays is said
# in kmsg, not attributed
blessed_world "$N" "$N" "$P"
records
stub rm 'case "$*" in *TowerOSCleanStop*) exit 1 ;; esac; PATH="$REALPATH" exec rm "$@"'
run_early
check 'ok all the same' early_is ok
check 'the two deleted are recorded, not the one that stays' eq "$(cat "$TW_RUN/toweros/last-reboot")" \
	'hard-reboot=backstop__trial_not_blessed bless=marked-bad_L2__x'
check '...which is still there' test -e "$CSV"
check 'said, with its value' logged 'toweros-early: could not delete TowerOSCleanStop (0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0): not recorded, maybe an older boot.s; the next boot reads it again'
check 'logged the two' logged 'toweros-early: the previous boot: hard-reboot=backstop__trial_not_blessed bless=marked-bad_L2__x$'

for rec in TowerOSHardReboot:hard-reboot TowerOSBlessVerdict:bless TowerOSCleanStop:maintenance-stop; do
	t "last-reboot-delete-fails-${rec#*:}"
	blessed_world "$N" "$N" "$P"
	records
	stub rm "case \"\$*\" in *${rec%%:*}*) exit 1 ;; esac; PATH=\"\$REALPATH\" exec rm \"\$@\""
	run_early
	check "no ${rec#*:}= field" not grep -q "\(^\| \)${rec#*:}=" "$TW_RUN/toweros/last-reboot"
	check '...the other two' eq "$(wc -w < "$TW_RUN/toweros/last-reboot")" 2
	check '...said' logged "toweros-early: could not delete ${rec%%:*} (.*): not recorded"
done

t last-reboot-unreadable
# a record there that reads empty: deleted, and said
blessed_world "$N" "$N" "$P"
: > "$HRV"
run_early
check 'ok' early_is ok
check 'no record' not test -e "$TW_RUN/toweros/last-reboot"
check 'deleted' not test -e "$HRV"
check 'said' logged 'toweros-early: TowerOSHardReboot present, unreadable: deleted'

t last-reboot-unreadable-delete-fails
blessed_world "$N" "$N" "$P"
mkdir -p "$HRV" # a directory where the variable goes: it reads empty and does not delete
run_early
check 'ok all the same' early_is ok
check 'said' logged 'toweros-early: could not delete TowerOSHardReboot (present, unreadable): not recorded'
check 'no record from it' not test -e "$TW_RUN/toweros/last-reboot"

t last-reboot-rerun
blessed_world "$N" "$N" "$P"
records
run_early
records
: > "$T/calls"
run_early
check 'a rerun reads nothing' not called_like '^chattr'
check '...the records left for the next boot' test -e "$HRV"

# ================================================================ hold / noimport
for f in 'cmdline toweros.hold' 'cmdline toweros.noimport' 'file toweros.hold' 'file toweros.noimport'; do
	t "trial+${f% *}-${f#* }"
	trial_world "$N" "$N+2-1.conf"
	case $f in cmdline*) fx_cmdline "BOOT_IMAGE=x ${f#* }" ;; *) : > "$TW_RUN/${f#* }" ;; esac
	run_early
	check 'rc 0' eq "$rc" 0
	check 'no backstop at all' not called_like 'backstop'
	check 'no backstop.trial' test ! -e "$TW_RUN/toweros/backstop.trial"
	check 'trial file still written' eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"
	check 'early = ok' early_is ok
done

# ================================================================ disarm
t trial-no-other-blessed
world "$N"
fx_entry "$N+2-1.conf"
fx_efivar LoaderBootCountPath "\\loader\\entries\\$N+2-1.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf"
run_early
check 'rc 0' eq "$rc" 0
check 'disarmed' test -e "$TW_RUN/toweros/backstop.disarm"
check 'still a trial' test -e "$TW_RUN/toweros/backstop.trial"

# ================================================================ the stick
# blkid_armed_stub RC: blkid exits RC with no output, and logs `trial-armed` to the calls when backstop.trial and
# the trial file already exist at its call (step 2 must run before the stick wait)
blkid_armed_stub() {
	stub blkid '[ -e "$TW_RUN/toweros/backstop.trial" ] && [ -s "$TW_RUN/toweros/trial" ] && echo trial-armed >> "$T/calls"
exit '"$1"
}

t stick-missing-trial
trial_world "$N" "$N+2-1.conf"
blkid_armed_stub 2
early_watch
run_early
check 'rc 1' eq "$rc" 1
check '60 lookups' eq "$(ncalls '^blkid')" 60
check '59 sleeps of 1 s between them' eq "$(ncalls '^sleep 1$')" 59
check 'early = stick' early_is stick
check 'hard reboot (burns a try)' hard_rebooted
check 'no OneShot' no_oneshot
check 'no stop' test ! -e "$TW_RUN/toweros.noimport"
check 'logged' logged 'toweros-early: .*stick'
check 'the console and the log say that the stick must be on USB' \
	sh -c 'grep -q "must be on USB" "$1" && grep -q "must be on USB" "$2"' _ "$T/out" "$TW_KMSG"
check 'early written before the reboot' called 'early-set: reboot -n -f'
check 'early written before the sysrq guard' called_like '^early-set: setsid sh -c .*sysrq'
check 'trial armed at every stick lookup, the first included' eq "$(ncalls '^trial-armed$')" 60
check 'backstop.trial' test -e "$TW_RUN/toweros/backstop.trial"
check 'trial file = countpath file' eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"

t stick-missing-blessed
blessed_world "$N" "$N" "$P"
rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc"
run_early
check 'early = stick' early_is stick
check 'hard reboot (no stick to read: it just retries)' hard_rebooted
check 'no OneShot' no_oneshot
check 'no vfat mount' not called_like '^mount -t vfat'

t stick-ambiguous
trial_world "$N" "$N+2-1.conf"
printf '/dev/sdb1\n/dev/sdc1\n' > "$T/stub/blkid.out"
early_watch
run_early
check 'rc 1' eq "$rc" 1
check 'early = stick-ambiguous' early_is stick-ambiguous
check 'at once (one lookup)' eq "$(ncalls '^blkid')" 1
check 'stop: noimport + hold' stopped
check 'no reboot, even on a trial' no_reboot
check 'console names the reason' grep -q 'remove one' "$T/out"
check 'stop flags created with touch' called_like '^touch .*toweros.noimport'
check 'early written before the stop flags' called_like '^early-set: touch .*toweros.noimport'
check 'no mount' not called_like '^mount -t vfat'
check 'the console sends nobody to a login that no password opens' not grep -q 'log in on the console' "$T/out"
check '...and says why and what works' grep -q 'nobody can log in.*Ctrl-Alt-Del.*toweros.shell' "$T/out"

t rerun-after-stop
# OpenRC starts a failed sysinit service again at each later runlevel (boot, default): measured in a booted image,
# early ran three times and the reruns (stick already mounted) overwrote modloop-missing with stick-mount.
# One run per boot: a second run only reports the first one's result, with no side effect.
trial_world "$N" "$N+2-1.conf"
printf '/dev/sdb1\n/dev/sdc1\n' > "$T/stub/blkid.out"
run_early
: > "$T/calls"
printf '/dev/sdb1\n' > "$T/stub/blkid.out"
early_watch
run_early
check 'the rerun: rc 1' eq "$rc" 1
check 'the rerun keeps the first reason' early_is stick-ambiguous
check 'the rerun looks at nothing: no blkid, mount, modprobe' not called_like '^\(blkid\|mount\|modprobe\)'
check 'the rerun spawns no backstop and no shell (no setsid)' not called_like '^setsid'
check 'the rerun reboots nothing' no_reboot
check 'the rerun says it already ran' grep -q 'already ran this boot: stick-ambiguous' "$T/out"

t rerun-after-ok
blessed_world "$N" "$N" "$P"
run_early
check 'first run ok' early_is ok
: > "$T/calls"
run_early
check 'the rerun after ok: rc 0' eq "$rc" 0
check 'the rerun after ok: nothing done' not called_like '^\(blkid\|mount\|modprobe\|setsid\|reboot\)'

t stick-no-partuuid
blessed_world "$N" "$N" "$P"
rm -f "$(efivar_path LoaderDevicePartUUID)"
run_early
check 'LABEL=TOWEROS lookup without LoaderDevicePartUUID' called 'blkid -c /dev/null -t LABEL=TOWEROS -o device'
check 'ok' early_is ok

t stick-mount-fails
blessed_world "$N" "$N" "$P"
stub mount 'case "$*" in "-t vfat"*) exit 32;; esac; exit 0'
run_early
check 'early = stick-mount' early_is stick-mount
check 'no stick mounted → hard reboot' hard_rebooted
check 'no OneShot (no stick to read)' no_oneshot

# ================================================================ blessed default failures
t modloop-by-gen-base # a generation's modloop is its base's: toweros/<gen/ID/base>/, not toweros/ID/
G=toweros-20261209.2
GB=toweros-20261207.1
blessed_world "$G" "$G" "$P"
mkdir -p "$TW_STICK/toweros/$GB" "$TW_STICK/gen/$G"
mv "$TW_STICK/toweros/$G/modloop.squashfs" "$TW_STICK/toweros/$GB/modloop.squashfs"
rmdir "$TW_STICK/toweros/$G"
echo "$GB" > "$TW_STICK/gen/$G/base"
run_early
check 'rc 0' eq "$rc" 0
check 'early = ok' early_is ok
check "the base's modloop is mounted" called "mount -t squashfs -o ro,loop $TW_STICK/toweros/$GB/modloop.squashfs $TW_MODLOOP"

t modloop-missing-by-gen-base # the generation's own toweros/ID/ is no fallback: its base lacks the modloop
blessed_world "$G" "$G" "$P"
mkdir -p "$TW_STICK/gen/$G"
echo "$GB" > "$TW_STICK/gen/$G/base"
run_early
check 'rc 1' eq "$rc" 1
check 'early = modloop-missing' early_is modloop-missing

t modloop-missing-blessed
blessed_world "$N" "$N" "$P" "$Q"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
early_watch
run_early
check 'early written before the reboot' called 'early-set: reboot -n -f'
check 'rc 1' eq "$rc" 1
check 'early = modloop-missing' early_is modloop-missing
check 'OneShot bytes = <second newest>.conf' oneshot_is "$P.conf"
check 'hard reboot' hard_rebooted
check 'OneShot before the reboot' before_like '^setsid sh -c' '^reboot'
check 'no stop' test ! -e "$TW_RUN/toweros.noimport"

t counted-trial-modloop-missing
# branch 3 with the stick mounted: a counted trial burns its try, with no OneShot (the trial comes back counted down)
trial_world "$N" "$N+2-1.conf"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'rc 1' eq "$rc" 1
check 'early = modloop-missing' early_is modloop-missing
check 'stick was mounted' called "$VFAT"
check 'hard reboot (burns a try)' hard_rebooted
check 'no OneShot' no_oneshot
check 'no stop' not stopped
check 'trial file = countpath file (still counted)' eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"

t modloop-missing-one-blessed
blessed_world "$N" "$N"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'hard reboot' hard_rebooted
check 'no OneShot' no_oneshot

t modloop-corrupt
blessed_world "$N" "$N" "$P"
echo rot >> "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-corrupt' early_is modloop-corrupt
check 'never mounted' not called_like '^mount -t squashfs'
check 'failure path: OneShot P' oneshot_is "$P.conf"
check 'failure path: hard reboot' hard_rebooted
check 'cpio copy kept' test -e "$TW_MODULES/$KVER/kernel/x.ko.gz"

t modloop-kver
blessed_world "$N" "$N" "$P"
rm -rf "${TW_MODLOOP:?}/$KVER"
mkdir -p "$TW_MODLOOP/6.18.99-0-lts"; : > "$TW_MODLOOP/6.18.99-0-lts/modules.dep"
run_early
check 'early = modloop-kver' early_is modloop-kver
check 'mounted, then refused' called_like '^mount -t squashfs'
check 'failure path: OneShot P + hard reboot' oneshot_is "$P.conf"
check 'hard reboot' hard_rebooted
check 'cpio copy kept' test -e "$TW_MODULES/$KVER/kernel/x.ko.gz"
check '/lib/modules/KVER not a symlink' test ! -L "$TW_MODULES/$KVER"

t modloop-mount-fails
blessed_world "$N" "$N" "$P"
stub mount 'case "$*" in "-t squashfs"*) exit 255;; esac; exit 0'
run_early
check 'early = modloop-mount' early_is modloop-mount
check 'OneShot P' oneshot_is "$P.conf"

t modloop-by-booted-id
# Selected names P (a menu pick of the previous version); its own dir is used, not the manifest's id (R8)
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$P.conf" "$N.conf" # (first = P: as if sd-boot listed it first)
run_early
check 'ok' early_is ok
check "P's modloop mounted" called "mount -t squashfs -o ro,loop $TW_STICK/toweros/$P/modloop.squashfs $TW_MODLOOP"

# ================================================================ fallback / menu-pick stops (R10)
t selected-not-first-no-stick
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc"
run_early
check 'rc 1' eq "$rc" 1
check 'early = stick' early_is stick
check 'stop: no reboot' no_reboot
check 'stop: noimport + hold' stopped
check 'the console says that the stick must be on USB' grep -q 'must be on USB' "$T/out"
check '...and sends nobody to a login' not grep -q 'log in on the console' "$T/out"
check 'no OneShot' no_oneshot

t selected-not-first-modloop-missing
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
rm -f "$TW_STICK/toweros/$P/modloop.squashfs"
early_watch
run_early
check 'early written before the stop flags' called_like '^early-set: touch .*toweros.noimport'
check 'early = modloop-missing' early_is modloop-missing
check 'stop: no reboot' no_reboot
check 'stop: noimport + hold' stopped
check 'no OneShot (no ping-pong)' no_oneshot
check "the seed's password is there: log in on the console" grep -q 'log in on the console' "$T/out"

t no-loaderentries-fallback-stops
blessed_world "$P" "$N" "$P"
rm -f "$(efivar_path LoaderEntries)"
rm -f "$TW_STICK/toweros/$P/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'stick rule: Selected ≠ newest blessed → stop' stopped
check 'no reboot' no_reboot

t no-loaderentries-newest
blessed_world "$N" "$N" "$P"
rm -f "$(efivar_path LoaderEntries)"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'stick rule: Selected = newest blessed → OneShot P' oneshot_is "$P.conf"
check 'hard reboot' hard_rebooted
check 'no stop' test ! -e "$TW_RUN/toweros.noimport"

# ================================================================ module failures
t module-failure-trial
trial_world "$N" "$N+2-1.conf"
stub modprobe '[ "$1" = -a ] && exit 1; exit 0'
run_early
check 'rc 1' eq "$rc" 1
check 'early = modules' early_is modules
check 'trial → hard reboot' hard_rebooted
check 'no OneShot' no_oneshot
check 'no stick wait' not called_like '^blkid'

t vfio-failure-trial
trial_world "$N" "$N+2-1.conf"
stub modprobe '[ "$1" = vfio-pci ] && exit 1; exit 0'
run_early
check 'early = vfio' early_is vfio
check 'no vfio_iommu_type1 after a vfio-pci failure' not called 'modprobe vfio_iommu_type1'
check 'trial → hard reboot' hard_rebooted

t module-failure-blessed
blessed_world "$N" "$N" "$P"
stub modprobe '[ "$1" = -a ] && exit 1; exit 0'
run_early
check 'early = modules' early_is modules
check 'no stick mounted → hard reboot' hard_rebooted
check 'no OneShot (decided without the stick)' no_oneshot

# ================================================================ toweros.shell
t shell
blessed_world "$N" "$N" "$P"
fx_cmdline 'BOOT_IMAGE=x toweros.shell'
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
early_watch
run_early
check 'rc 1' eq "$rc" 1
check 'early = modloop-missing' early_is modloop-missing
check 'root shell on the console' called 'setsid -c sh -l'
check 'early written before the shell' called 'early-set: setsid -c sh -l'
check 'no reboot' no_reboot
check 'no OneShot' no_oneshot
check 'no stop flags' test ! -e "$TW_RUN/toweros.noimport"
check 'no hold on a blessed boot (the backstop has no trial to fire on)' test ! -e "$TW_RUN/toweros.hold"

# ruling: a shell on a trial holds the backstop, or it hard-reboots under the operator at start + 720 and burns a try
for tk in counted unrenamed; do
	t "shell-$tk-trial"
	if [ "$tk" = counted ]; then
		trial_world "$N" "$N+2-1.conf"
	else
		world "$N"
		fx_entry "$N+3.conf"
		fx_entry "$P.conf"
		fx_efivar LoaderEntrySelected "$N.conf"
		fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
	fi
	fx_cmdline 'BOOT_IMAGE=x toweros.shell'
	rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
	early_watch
	run_early
	check 'rc 1' eq "$rc" 1
	check 'early = modloop-missing' early_is modloop-missing
	check 'backstop.trial was armed' test -e "$TW_RUN/toweros/backstop.trial"
	check 'root shell on the console' called 'setsid -c sh -l'
	check 'hold created' test -e "$TW_RUN/toweros.hold"
	check 'hold created before the shell' called 'hold-set: setsid -c sh -l'
	check 'early written before the shell' called 'early-set: setsid -c sh -l'
	check 'no noimport (a shell is not a stop)' test ! -e "$TW_RUN/toweros.noimport"
	check 'no reboot' no_reboot
	check 'console says the backstop is held' grep -q 'toweros.hold.*backstop will not reboot' "$T/out"
	check 'logged' logged 'toweros.shell.*hold'
done

t shell-trial-under-hold
# no backstop runs under a cmdline hold: nothing to write
trial_world "$N" "$N+2-1.conf"
fx_cmdline 'BOOT_IMAGE=x toweros.shell toweros.hold'
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'shell' called 'setsid -c sh -l'
check 'no hold file needed' test ! -e "$TW_RUN/toweros.hold"

t shell-run-file-ignored
blessed_world "$N" "$N" "$P"
: > "$TW_RUN/toweros.shell"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'a /run/toweros.shell file gives no shell' not called 'setsid -c sh -l'
check 'normal failure path' hard_rebooted

# ================================================================ unrenamed trial (E29)
t unrenamed-trial
world "$N"
fx_entry "$N+3.conf"
fx_entry "$P.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
run_early
check 'rc 0' eq "$rc" 0
check 'backstop.trial' test -e "$TW_RUN/toweros/backstop.trial"
check 'trial file = the counter file' eq "$(cat "$TW_RUN/toweros/trial")" "$N+3.conf"
check 'marked unrenamed for bless and the backstop (R128)' test -e "$TW_RUN/toweros/trial.unrenamed"
check 'logged' logged 'unrenamed'
check 'not disarmed' test ! -e "$TW_RUN/toweros/backstop.disarm"
check 'ok' early_is ok

t unrenamed-trial-failure
world "$N"
fx_entry "$N+3.conf"
fx_entry "$P.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'OneShot newest blessed' oneshot_is "$P.conf"
check 'hard reboot' hard_rebooted

t unrenamed-trial-failure-no-other
world "$N"
fx_entry "$N+3.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'disarmed' test -e "$TW_RUN/toweros/backstop.disarm"
check 'stop' stopped
check 'no reboot' no_reboot

t unrenamed-trial-hold
world "$N"
fx_entry "$N+3.conf"
fx_entry "$P.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
fx_cmdline 'toweros.hold'
run_early
check 'trial file' eq "$(cat "$TW_RUN/toweros/trial")" "$N+3.conf"
check 'no backstop.trial under hold' test ! -e "$TW_RUN/toweros/backstop.trial"

# ================================================================ early failures in a row before the stick (R184)
EF=$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW
fails_are() { holds "$EF" "$1"; } # TowerOSEarlyFails holds VALUE (COUNT.ID)
mark() { fx_efivar_guid TowerOSNewTrial "$1" "$TW_GUID_TW"; } # gen_install's mark of the trial it wrote
# next_boot: a reboot: /run is fresh, NV efivars stay, sd-boot consumed the OneShot; the calls and the log start empty
next_boot() {
	rm -rf "$TW_RUN/toweros" "$TW_RUN/toweros.noimport" "$TW_RUN/toweros.hold"
	rm -f "$(efivar_path LoaderEntryOneShot)"
	: > "$T/calls"
	: > "$TW_KMSG"
}
unrenamed_world() { # an unrenamed trial of N (sd-boot could not rename N+3.conf), P blessed; sd-boot's auto entry last
	world "$N"
	fx_entry "$N+3.conf"
	fx_entry "$P.conf"
	fx_efivar LoaderEntrySelected "$N.conf"
	fx_efivar_list LoaderEntries "$N.conf" "$P.conf" auto-reboot-to-firmware-setup
}
vfio_fails() { stub modprobe '[ "$1" = vfio-pci ] && exit 1; exit 0'; }

# the trial gen_install marked, unrenamed, fails before the stick mount: early cannot know it for a trial yet (step 7
# needs the stick), and sd-boot counts nothing on it, so a plain retry would boot it forever. Two retries, then the
# next entry of LoaderEntries once.
for why in vfio stick; do
	t "unrenamed-trial-$why-three"
	unrenamed_world
	mark "$N"
	case $why in
	vfio) vfio_fails ;;
	stick) rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc" ;;
	esac
	for i in 1 2; do
		run_early
		check "failure $i: early = $why" early_is "$why"
		check "failure $i: hard reboot (retry)" hard_rebooted
		check "failure $i: no OneShot" no_oneshot
		check "failure $i: counted for N" fails_are "$i.$N"
		check "failure $i: no stop" not stopped
		next_boot
	done
	run_early
	check 'failure 3: rc 1' eq "$rc" 1
	check "failure 3: early = $why" early_is "$why"
	check 'failure 3: OneShot the next entry of LoaderEntries' oneshot_is "$P.conf"
	check 'failure 3: hard reboot' hard_rebooted
	check 'failure 3: counted' fails_are "3.$N"
	check 'failure 3: no stop' not stopped
	check 'failure 3: logged' logged "toweros-early: .*3 in a row.*OneShot $P"
	check 'no stick mounted' not called_like '^mount -t vfat'
	check 'the mark kept (bless deletes it)' test -e "$TW_EFIVARS/TowerOSNewTrial-$TW_GUID_TW"
done

# any boot but the marked trial keeps the retry of before: a blessed boot, an unrenamed trial no install marked (its
# mark lost), and a mark of another id
for k in blessed unmarked other-mark; do
	t "early-fails-unchanged-$k"
	case $k in
	blessed) blessed_world "$N" "$N" "$P" ;;
	unmarked) unrenamed_world ;;
	other-mark) blessed_world "$N" "$N" "$P"; mark "$Q" ;;
	esac
	vfio_fails
	for i in 1 2 3 4; do
		run_early
		check "failure $i: hard reboot (retry)" hard_rebooted
		check "failure $i: no OneShot" no_oneshot
		check "failure $i: nothing counted" test ! -e "$EF"
		check "failure $i: no stop" not stopped
		check "failure $i: no efivar written but the reason" eq "$(ncalls '^chattr')" "$(ncalls '^chattr .*TowerOSHardReboot')"
		next_boot
	done
done

t early-fails-cleared-by-ok
# an ok boot of any entry but an unrenamed trial ends the count: here the fallback's
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
fx_efivar_guid TowerOSEarlyFails "3.$N" "$TW_GUID_TW"
stub chattr '[ -s "$TW_RUN/toweros/early" ] && echo "early-set: chattr $*" >> "$T/calls"; exit 0'
run_early
check 'ok' early_is ok
check 'the count cleared' test ! -e "$EF"
check 'with chattr -i first' called "chattr -i $EF"
check 'cleared before ok is written (the backstop guards a hung write)' not called "early-set: chattr -i $EF"

t early-fails-cleared-by-ok-counted
# so does a counted trial's: sd-boot counts its tries
trial_world "$N" "$N+2-1.conf"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
run_early
check 'ok' early_is ok
check 'the count cleared' test ! -e "$EF"

t early-fails-kept-by-an-unrenamed-ok
# an unrenamed trial's ok does not end its count (R201; it did until then): nothing else counts a boot of it, and one
# that panics after the ok, before bless's verdict, would boot again for ever. That boot counts as one more
unrenamed_world
mark "$N"
vfio_fails
run_early
next_boot
run_early
check 'two failures counted' fails_are "2.$N"
next_boot
stub modprobe 'exit 0'
run_early
check 'the third boot runs: ok' early_is ok
check 'no reboot' no_reboot
check 'no OneShot' no_oneshot
check 'counted, and the count kept' fails_are "3.$N"
next_boot
vfio_fails
run_early
check 'a failure before the stick after it: at the bound' oneshot_is "$P.conf"
check '...hard reboot' hard_rebooted

# ================================================================ an unrenamed trial's boots (R201)
# sd-boot counts nothing on it, and bless's countdown and the backstop come minutes after early's ok: a trial that panics
# or is reset in between booted itself for ever
t unrenamed-boots-counted
unrenamed_world # no mark of gen_install's: any unrenamed trial counts, by its id
for i in 1 2 3; do
	run_early
	check "boot $i: ok" early_is ok
	check "boot $i: counted" fails_are "$i.$N"
	check "boot $i: no reboot" no_reboot
	check "boot $i: no OneShot" no_oneshot
	check "boot $i: said" logged "toweros-early: unrenamed trial $N: boot $i of 3 without a verdict"
	next_boot # a panic, a reset or an operator's reboot before bless's verdict
done
early_watch
run_early
check 'boot 4: rc 1' eq "$rc" 1
check 'boot 4: OneShot the newest other blessed entry' oneshot_is "$P.conf"
check 'boot 4: hard reboot' hard_rebooted
check 'boot 4: said' logged "toweros-early: hard reboot: unrenamed trial $N: 3 boots in a row without a verdict: OneShot $P"
check 'boot 4: on the console too' grep -q "3 boots in a row without a verdict" "$T/out"
check 'boot 4: early written before the reboot' called 'early-set: reboot -n -f'
check 'boot 4: early = unrenamed-trial' early_is unrenamed-trial
check 'boot 4: no stop' not stopped
check 'boot 4: no modloop mounted' not called_like '^mount -t squashfs'
check "boot 4: the count starts again: a fallback that does not come up leaves the trial its tries" test ! -e "$EF"
next_boot
run_early
check 'boot 5, of the trial again (its fallback did not come up): ok' early_is ok
check '...counted from 1' fails_are "1.$N"

t unrenamed-boot-counted-once
# a boot counts once: one that fails after its count (step 9b) is no early failure before the stick
unrenamed_world
mark "$N"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'OneShot P (R128)' oneshot_is "$P.conf"
check 'counted once' fails_are "1.$N"
next_boot
run_early
run_early
check 'a rerun in the same boot counts nothing' fails_are "2.$N"

t unrenamed-boot-counted-after-the-marker
# the count's write comes once the trial is marked (a hang there is the backstop's unrenamed fire, which counts nothing)
# and before ok (its early guard still runs)
unrenamed_world
fx_efivar_guid TowerOSEarlyFails "1.$N" "$TW_GUID_TW"
stub chattr '[ -e "$TW_RUN/toweros/trial.unrenamed" ] && [ ! -e "$TW_RUN/toweros/early" ] && echo "marked: $*" >> "$T/calls"; exit 0'
run_early
check 'counted' fails_are "2.$N"
check 'the marker first, ok after' called "marked: -i $EF"

t unrenamed-boots-another-id
# a count of another id starts again at 1
unrenamed_world
fx_efivar_guid TowerOSEarlyFails "3.$Q" "$TW_GUID_TW"
run_early
check 'ok' early_is ok
check 'counted from 1' fails_are "1.$N"

for bk in no-other oneshot-unwritten hold; do
	t "unrenamed-boots-bound-$bk"
	# at the bound the trial boots on when there is nothing to fall back to, when the OneShot cannot be written (a
	# reboot would come straight back here) and under a hold (the operator's: no judge acts)
	unrenamed_world
	fx_efivar_guid TowerOSEarlyFails "3.$N" "$TW_GUID_TW"
	case $bk in
	no-other) rm "$E/$P.conf"; why='no other blessed entry' ;;
	oneshot-unwritten) mkdir "$(efivar_path LoaderEntryOneShot)"; why="LoaderEntryOneShot=$P.conf could not be written" ;;
	hold) fx_cmdline 'toweros.hold'; why='hold is set' ;;
	esac
	run_early
	check 'ok' early_is ok
	check 'no reboot' no_reboot
	[ "$bk" = oneshot-unwritten ] || check 'no OneShot' no_oneshot
	check 'the count stays at its bound' fails_are "3.$N"
	check 'said' logged "toweros-early: unrenamed trial $N: 3 boots in a row without a verdict, .*$why.*: it boots again"
	[ "$bk" != oneshot-unwritten ] || rmdir "$(efivar_path LoaderEntryOneShot)"
done

# a cut counting rename leaves two counted names: sd-boot boots the first in its order (more tries left, then fewer done),
# its rename onto the other is refused at every boot, and it sets no LoaderBootCountPath
for l in "$N+3.conf $N+2-1.conf" "$N+2-1.conf $N+1-2.conf" "$N+1-2.conf $N+0-3.conf" "$N+10.conf $N+9-1.conf" \
	"$N+2-1.conf $N+2-2.conf"; do
	t "two-counted-names[$l]"
	unrenamed_world
	rm -f "$E/$N+3.conf"
	for f in $l; do fx_entry "$f"; done
	run_early
	check 'ok' early_is ok
	check 'the trial file: the one sd-boot booted' eq "$(cat "$TW_RUN/toweros/trial" 2> /dev/null)" "${l%% *}"
	check 'marked unrenamed for bless and the backstop' test -e "$TW_RUN/toweros/trial.unrenamed"
	check 'the deadline armed' test -e "$TW_RUN/toweros/backstop.trial"
	check 'counted' fails_are "1.$N"
	for i in 2 3 4; do next_boot; run_early; done
	check 'the fourth boot in a row: OneShot P' oneshot_is "$P.conf"
	check '...hard reboot' hard_rebooted
done

# sd-boot reports a rename (LoaderBootCountPath) that never reached the stick, which still holds the old name: its count
# is worth nothing, so the trial is an unrenamed one
lost_world() { # FILE…: the entry files of N on the stick, sd-boot saying N+2-1.conf; P blessed
	trial_world "$N" "$N+2-1.conf"
	rm "$E/$N+2-1.conf"
	for _f; do fx_entry "$_f"; done
}
t lost-rename
lost_world "$N+3.conf"
run_early
check 'ok' early_is ok
check 'the trial file: the name on the stick' eq "$(cat "$TW_RUN/toweros/trial")" "$N+3.conf"
check 'marked unrenamed for bless and the backstop' test -e "$TW_RUN/toweros/trial.unrenamed"
check 'the deadline armed' test -e "$TW_RUN/toweros/backstop.trial"
check 'counted' fails_are "1.$N"
check 'said' logged "toweros-early: unrenamed trial: $N+3.conf has a counter but sd-boot's rename to $N+2-1.conf never reached the stick"
for i in 2 3 4; do next_boot; run_early; done
check 'the fourth boot in a row: OneShot P' oneshot_is "$P.conf"
check '...hard reboot' hard_rebooted

t lost-rename-failure
# an early failure of it falls back at once, as any unrenamed trial's: the try its reboot would burn is never written
lost_world "$N+3.conf"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'OneShot P' oneshot_is "$P.conf"
check 'hard reboot' hard_rebooted

for l in '' "$N.conf" "$N+3.conf $N+1-2.conf" "$N.conf $N+3.conf"; do
	t "counted-file-missing[${l:-none}]"
	# no entry of the id, a counter-less one, or several (a twin, a cut rename's names): not a lost rename, left as ever to
	# bless's R18 and the backstop
	# shellcheck disable=SC2086
	lost_world $l
	run_early
	check 'ok' early_is ok
	check "the trial file: sd-boot's" eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"
	check 'not unrenamed' test ! -e "$TW_RUN/toweros/trial.unrenamed"
	check 'nothing counted' test ! -e "$EF"
done

t counted-file-there-and-old-name
# a cut rename's two names, the counted one there: sd-boot counted this boot
trial_world "$N" "$N+2-1.conf"
fx_entry "$N+3.conf"
run_early
check 'the trial file: the counted one' eq "$(cat "$TW_RUN/toweros/trial")" "$N+2-1.conf"
check 'not unrenamed' test ! -e "$TW_RUN/toweros/trial.unrenamed"

t early-fails-none-on-ok
# an ok boot with no count writes nothing
blessed_world "$N" "$N" "$P"
early_watch
run_early
check 'ok' early_is ok
check 'no efivar touched' not called_like '^chattr'
check 'no count made' test ! -e "$EF"

t early-fails-other-entry
# a count of another entry (a fallback, a version since removed), or one that does not read, starts again at 1
for v in "2.$Q" "x.$N" "03.$N" "$N" "2.$N.x"; do
	unrenamed_world
	mark "$N"
	fx_efivar_guid TowerOSEarlyFails "$v" "$TW_GUID_TW"
	vfio_fails
	run_early
	check "[$v]: counted from 1 for N" fails_are "1.$N"
	check "[$v]: retry, no OneShot" no_oneshot
	check "[$v]: hard reboot" hard_rebooted
	next_boot
done

# a counted trial whose rename never reaches the stick (sd-boot says N+2-1.conf at every boot) and that fails before the
# stick is read, where step 7 would see it: its failures count too, by sd-boot's own id for it (no mark needed), so that
# the third in a row boots the next entry of LoaderEntries once (R201). One sd-boot does count down is out of tries by
# then, and sd-boot would boot that entry next itself
for why in vfio stick; do
	t "counted-trial-$why-three"
	trial_world "$N" "$N+2-1.conf"
	fx_efivar_list LoaderEntries "$N.conf" "$P.conf" auto-reboot-to-firmware-setup
	case $why in
	vfio) vfio_fails ;;
	stick) rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc" ;;
	esac
	for i in 1 2 3; do
		run_early
		check "failure $i: early = $why" early_is "$why"
		check "failure $i: hard reboot (burns a try)" hard_rebooted
		check "failure $i: no stop" not stopped
		check "failure $i: counted for N" fails_are "$i.$N"
		if [ "$i" -lt 3 ]; then
			check "failure $i: no OneShot" no_oneshot
		else
			check 'failure 3: OneShot the next entry of LoaderEntries' oneshot_is "$P.conf"
			check 'failure 3: logged' logged "toweros-early: .*trial $N+2-1.conf.*3 in a row.*OneShot $P"
		fi
		next_boot
	done
done

for bk in no-next oneshot-unwritten; do
	t "counted-trial-early-fails-$bk"
	# nothing to boot once, or no way to say so: the reboot all the same, never a stop: sd-boot may well be counting it
	trial_world "$N" "$N+2-1.conf"
	fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
	vfio_fails
	if [ "$bk" = no-next ]; then
		fx_efivar_list LoaderEntries "$N.conf" auto-reboot-to-firmware-setup
	else
		fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
		mkdir "$(efivar_path LoaderEntryOneShot)"
	fi
	run_early
	check 'hard reboot' hard_rebooted
	check 'no stop' not stopped
	check 'counted' fails_are "3.$N"
	[ "$bk" = oneshot-unwritten ] || check 'no OneShot' no_oneshot
	[ "$bk" != oneshot-unwritten ] || rmdir "$(efivar_path LoaderEntryOneShot)"
done

t counted-trial-late-fails-uncounted
# once the stick is read, a trial still counted has its file there: sd-boot counts it down, and nothing else does
trial_world "$N" "$N+2-1.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
run_early
check 'early = modloop-missing' early_is modloop-missing
check 'hard reboot (burns a try)' hard_rebooted
check 'no OneShot' no_oneshot
check 'the count untouched' fails_are "2.$N"

t selected-not-first-uncounted
# a fallback or a menu pick that fails stops (R10) and counts nothing, marked or not
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$P"
fx_efivar_guid TowerOSEarlyFails "2.$P" "$TW_GUID_TW"
vfio_fails
run_early
check 'stop' stopped
check 'the count untouched' fails_are "2.$P"

t early-fails-no-next-entry
# no older towerOS entry after N to boot once (sd-boot's firmware-setup entry is none, nor a second file of N, nor a
# newer, bad, one, nor anything without LoaderEntries): the third failure stops, with the reason on the console
for l in "$N.conf auto-reboot-to-firmware-setup" "$N.conf $N.conf auto-reboot-to-firmware-setup" \
	"$N.conf toweros-20261004.1.conf" -; do
	world "$N"
	fx_entry "$N+3.conf"
	fx_efivar LoaderEntrySelected "$N.conf"
	mark "$N"
	rm -f "$(efivar_path LoaderEntries)"
	# shellcheck disable=SC2086
	[ "$l" = - ] || fx_efivar_list LoaderEntries $l
	vfio_fails
	run_early
	next_boot
	run_early
	next_boot
	early_watch
	run_early
	check "[$l] failure 3: rc 1" eq "$rc" 1
	check "[$l] failure 3: stop" stopped
	check "[$l] failure 3: no reboot" no_reboot
	check "[$l] failure 3: no OneShot" no_oneshot
	check "[$l] failure 3: the console says why" grep -q "STOP: vfio on $N, 3 early failures in a row before the stick" "$T/out"
	check "[$l] early written before the stop flags" called_like '^early-set: touch .*toweros.noimport'
	next_boot
	run_early
	check "[$l] failure 4: stop again" stopped
	check "[$l] the count stays 3" fails_are "3.$N"
	check "[$l] not written again" not called "chattr -i $EF"
	rm -f "$EF"
	next_boot
done

t early-fails-oneshot-unwritten
# at the bound, a OneShot that cannot be written would reboot into the same trial, its count at the bound, and every
# later boot would retry that write: early stops instead, as when no entry is there to name
unrenamed_world
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
vfio_fails
rm -f "$(efivar_path LoaderEntryOneShot)"
mkdir "$(efivar_path LoaderEntryOneShot)" # efivar_set's write fails
early_watch
run_early
check 'rc 1' eq "$rc" 1
check 'stop' stopped
check 'no reboot' no_reboot
check 'counted' fails_are "3.$N"
check 'the console says why' grep -q \
	"STOP: vfio on $N, 3 early failures in a row before the stick was read, and LoaderEntryOneShot=$P.conf could not be written" "$T/out"
check 'early written before the stop flags' called_like '^early-set: touch .*toweros.noimport'
rmdir "$(efivar_path LoaderEntryOneShot)"
next_boot

# the count's efivar I/O runs after /run/toweros/early is written, where the backstop's early guard has ended: a sysrq
# guard is armed first, as tw_hard_reboot's, and a stop (its noimport) stands it down
# guard_stub: setsid logs, and keeps the guard's argv (one per line) in $T/work/guard.args; guard_run: runs that guard's
# script as setsid would, with the sleep stub, and prints what it wrote to the sysrq trigger
guard_stub() { stub setsid 'case "$*" in *sysrq*toweros.noimport*) printf "%s\n" "$@" > "$T/work/guard.args" ;; esac; exit 0'; }
guard_run() {
	rm -f "$TW_PROC/sysrq-trigger"
	{ read -r _sh; read -r _c; read -r _s; read -r _n; read -r _t; read -r _tr; read -r _f; } < "$T/work/guard.args"
	"$_sh" "$_c" "$_s" "$_n" "$_t" "$_tr" "$_f"
	cat "$TW_PROC/sysrq-trigger" 2> /dev/null
}
t early-fails-sysrq-guard
unrenamed_world
mark "$N"
fx_efivar_guid TowerOSEarlyFails "1.$N" "$TW_GUID_TW"
vfio_fails
guard_stub
run_early
check 'guard armed' test -s "$T/work/guard.args"
check '...before the count is written' before_like '^setsid sh -c .*sysrq.*toweros.noimport' "^chattr -i $EF\$"
check '...for TW_SYSRQ_GUARD_S' eq "$(sed -n 5p "$T/work/guard.args")" 30
check 'hard reboot' hard_rebooted
check 'the guard fires on a boot that did not stop' eq "$(guard_run)" b
check '...after its sleep' called 'sleep 30'
next_boot
fx_efivar_list LoaderEntries "$N.conf" auto-reboot-to-firmware-setup
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
rm -f "$T/work/guard.args"
run_early
check 'the stop: guard armed' test -s "$T/work/guard.args"
check 'stopped' stopped
check '...and the guard stands down' eq "$(guard_run)" ''

t early-fails-guard-every-failure
# every early_fail but the shell arms that guard after its step 1, before any of its own efivar or stick reads: a
# blessed boot's newest_blessed, its OneShot. A stop stands it down
blessed_world "$N" "$N" "$P" "$Q"
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
guard_stub
fx_efivar LoaderEntryOneShot "$Q.conf" # a stale one: its write starts with chattr -i, so the order shows
run_early
check 'guard armed' test -s "$T/work/guard.args"
check 'OneShot P' oneshot_is "$P.conf"
check '...the guard before it' before_like '^setsid sh -c .*sysrq.*toweros.noimport' "^chattr -i $(efivar_path LoaderEntryOneShot)\$"
check "...and tw_hard_reboot's after it" eq "$(ncalls '^setsid sh -c .*sysrq')" 2
check 'hard reboot' hard_rebooted
check 'the guard fires on a boot that did not stop' eq "$(guard_run)" b
next_boot
blessed_world "$P" "$N" "$P"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
rm -f "$T/work/guard.args" "$TW_STICK/toweros/$P/modloop.squashfs"
run_early
check 'a stop: guard armed' test -s "$T/work/guard.args"
check 'stopped' stopped
check '...and the guard stands down' eq "$(guard_run)" ''

t early-fails-no-guard-shell
# the shell is the operator's: no guard under it
blessed_world "$N" "$N" "$P"
fx_cmdline 'BOOT_IMAGE=x toweros.shell'
rm -f "$TW_STICK/toweros/$N/modloop.squashfs"
guard_stub
run_early
check 'shell' called 'setsid -c sh -l'
check 'no guard' not called_like '^setsid sh -c .*sysrq'

t counterless-and-counter
# <id>.conf exists next to <id>+3.conf: not an unrenamed trial
world "$N"
fx_entry "$N+3.conf"
fx_entry "$N.conf"
fx_entry "$P.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
run_early
check 'no trial' test ! -e "$TW_RUN/toweros/trial"
check 'no backstop.trial' test ! -e "$TW_RUN/toweros/backstop.trial"
fx_entry "$N+2-1.conf"
next_boot
run_early
check 'two counted names beside it: still none' test ! -e "$TW_RUN/toweros/trial"

# ================================================================ pins (R14)
t pin-on-trial
trial_world "$N" "$N+2-1.conf"
fx_efivar LoaderEntryDefault "$N.conf"
fx_efivar LoaderEntryPreferred "$N+2-1.conf"
run_early
check 'Default deleted' test ! -e "$(efivar_path LoaderEntryDefault)"
check 'with chattr -i first' called "chattr -i $(efivar_path LoaderEntryDefault)"
check 'Preferred deleted' test ! -e "$(efivar_path LoaderEntryPreferred)"
check 'logged' logged 'LoaderEntryDefault'
check 'ok' early_is ok

t pin-on-trial-stick-missing
# a counted trial that fails before the stick mount must still drop a pin on itself, or sd-boot's Default lookup
# (check_assessment=false, E29) boots it forever at +0-N
trial_world "$N" "$N+0-3.conf"
fx_efivar LoaderEntryDefault "$N.conf"
fx_efivar LoaderEntryPreferred "$N+0-3.conf"
rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc"
run_early
check 'early = stick' early_is stick
check 'Default deleted' test ! -e "$(efivar_path LoaderEntryDefault)"
check 'Preferred deleted' test ! -e "$(efivar_path LoaderEntryPreferred)"
check 'with chattr -i first' called "chattr -i $(efivar_path LoaderEntryDefault)"
check 'deleted before the stick wait' before_like '^chattr -i' '^blkid'
check 'logged' logged 'LoaderEntryDefault'
check 'hard reboot' hard_rebooted

t pin-on-trial-modules-fail
trial_world "$N" "$N+2-1.conf"
fx_efivar LoaderEntryDefault "$N.conf"
stub modprobe '[ "$1" = -a ] && exit 1; exit 0'
run_early
check 'early = modules' early_is modules
check 'Default deleted' test ! -e "$(efivar_path LoaderEntryDefault)"
check 'hard reboot' hard_rebooted

t pin-elsewhere-on-trial-stick-missing
# a pin on another (blessed) version is not this trial's: without the stick it cannot be judged, so it is kept
trial_world "$N" "$N+2-1.conf"
fx_efivar LoaderEntryDefault "$P.conf"
rm -f "$T/stub/blkid.out"; echo 2 > "$T/stub/blkid.rc"
run_early
check 'early = stick' early_is stick
check 'Default kept' test -e "$(efivar_path LoaderEntryDefault)"
check 'no chattr' not called_like '^chattr'

t pin-on-blessed
blessed_world "$N" "$N" "$P"
fx_efivar LoaderEntryDefault "$P.conf"
fx_efivar LoaderEntryPreferred "$N.conf"
run_early
check 'Default kept' test -e "$(efivar_path LoaderEntryDefault)"
check 'Preferred kept' test -e "$(efivar_path LoaderEntryPreferred)"
check 'no chattr' not called_like '^chattr'

t pin-on-missing-entry
blessed_world "$N" "$N" "$P"
fx_efivar LoaderEntryDefault "$Q.conf"
fx_efivar LoaderEntryPreferred 'auto-reboot-to-firmware-setup'
run_early
check 'Default naming no entry deleted' test ! -e "$(efivar_path LoaderEntryDefault)"
check 'Preferred naming a non-versioned entry deleted' test ! -e "$(efivar_path LoaderEntryPreferred)"

# ================================================================ seed (R13)
t partial-seed
blessed_world "$N" "$N" "$P"
rm -f "$TW_STICK/seed/root.hash"
echo 'not a key' > "$TW_STICK/seed/ssh_host_ed25519_key"
run_early
check 'rc 0 (never fatal)' eq "$rc" 0
check 'ok' early_is ok
check 'no chpasswd' not called_like '^chpasswd'
check 'rsa installed' test -f "$TW_ETC/ssh/ssh_host_rsa_key"
check 'ecdsa installed' test -f "$TW_ETC/ssh/ssh_host_ecdsa_key"
check 'bad ed25519 skipped' test ! -e "$TW_ETC/ssh/ssh_host_ed25519_key"
check 'and its pub too' test ! -e "$TW_ETC/ssh/ssh_host_ed25519_key.pub"
check 'logged root.hash' logged 'root.hash'
check 'logged ed25519' logged 'ssh_host_ed25519_key'

t bad-hash
blessed_world "$N" "$N" "$P"
printf 'root:x:0:0\n' > "$TW_STICK/seed/root.hash"
run_early
check 'invalid hash → no chpasswd' not called_like '^chpasswd'
check 'ok' early_is ok
check 'the bad content is not logged' not grep -q 'root:x' "$TW_KMSG"

t hash-with-second-line
blessed_world "$N" "$N" "$P"
printf '%s\nevil:$1$x$y\n' "$HASH" > "$TW_STICK/seed/root.hash"
run_early
check 'a multi-line root.hash is refused' not called_like '^chpasswd'

t no-seed
blessed_world "$N" "$N" "$P"
rm -rf "${TW_STICK:?}/seed"
run_early
check 'ok' early_is ok
check 'no keys' test ! -e "$TW_ETC/ssh/ssh_host_rsa_key"
check 'logged' logged 'seed'

# ================================================================ efivarfs
t efivarfs-not-mounted
blessed_world "$N" "$N" "$P"
: > "$TW_PROC/mounts"
run_early
check 'modprobe efivarfs' called 'modprobe efivarfs'
check 'mounted with the flags' called "mount -t efivarfs -o nodev,noexec,nosuid efivarfs $TW_EFIVARS"
check 'efivarfs before vfio' before 'modprobe efivarfs' 'modprobe vfio-pci'
check 'ok' early_is ok

t efivarfs-fails
blessed_world "$N" "$N" "$P"
: > "$TW_PROC/mounts"
stub mount 'case "$*" in "-t efivarfs"*) exit 32;; esac; exit 0'
run_early
check 'early = efivarfs' early_is efivarfs
check 'no efivars → hard reboot' hard_rebooted

finish
