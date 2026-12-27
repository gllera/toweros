#!/bin/sh
# tests/preflight.test.sh: rootfs/usr/libexec/toweros/preflight and the base's checks,
# rootfs/usr/share/toweros/preflight.d/ (R194, design §3.15): the runner's contract (C order, the lines it prints, a
# check that crashes, the exit codes, a check's environment) and the lines of R187.sh and ovmf.sh on a fixture host.
# Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh preflight
# Fixtures (tests/fixtures/preflight/): two guests' definitions as libvirt keeps them in /etc/libvirt/qemu/: g1 (a qcow2
# disk, an ISO, an nvram file, a 9p share, a serial log file, a vTPM) and g2 (a disk on a zvol). Names, UUIDs, MACs and
# paths are made up.
# shellcheck disable=SC2016,SC1091
. "$(dirname "$0")/harness.sh"

PF=$ROOT/rootfs/usr/libexec/toweros/preflight
FX=$ROOT/tests/fixtures/preflight
H=$T/work/host # PF_ROOT: the running host
B=$T/work/base # --root: the new base's root, holding this tree's checks
D=$B/usr/share/toweros/preflight.d
U1=0f2a6c1e-3b4d-4e5f-8a9b-1c2d3e4f5a6b # g1's uuid: its vTPM's state dir
OVMF1='# pkg ovmf-0.0.202602-r0 x86_64 {edk2} (BSD MIT) [installed]'
OVMF2='# pkg ovmf-0.0.202605-r0 x86_64 {edk2} (BSD MIT) [installed]'
ME="$(id -un) $(id -gn)" # the fixture tree's owner and group, as ls prints them
R187L="g1: its definition turns relabelling off (a dac or model-less <seclabel> with relabel='no' or type='none'): remove it, so that libvirt gives qemu its paths"

# world: a host whose guests already run as qemu: every path g1 and g2 name, and each dir above them, 0755, this
# user's (qemu is uid 36 and gid 34, no fixture's owner: PF_QEMU_UID and PF_QEMU_GID unset); the running root's manifest
# and the base's, with one ovmf; the base's root holding this tree's checks; qemu-img a stub that says each image has
# no backing file
world() {
	unset PF_QEMU_UID PF_QEMU_GID
	umask 022
	mkdir -p "$H/etc/libvirt/qemu/nvram" "$H/mnt/nvme/vms/g1" "$H/mnt/hdd/iso" "$H/mnt/hdd/share" \
		"$H/var/log/libvirt/qemu" "$H/var/lib/libvirt/swtpm/$U1/tpm2" "$H/dev/zvol/nvme/vms/g2" "$B/etc" \
		"$B/usr/share/toweros"
	cp "$FX/g1.xml" "$FX/g2.xml" "$H/etc/libvirt/qemu/"
	for f in etc/libvirt/qemu/nvram/g1_VARS.fd mnt/nvme/vms/g1/disk0.qcow2 mnt/hdd/iso/installer.iso \
		dev/zvol/nvme/vms/g2/disk0; do : > "$H/$f"; done
	printf 'TOWEROS_ID=toweros-20261001.1\nTOWEROS_BASE=toweros-20260930.1\n%s\n' "$OVMF1" > "$H/etc/toweros-manifest"
	printf 'TOWEROS_ID=toweros-20261101.1\n%s\n' "$OVMF1" > "$B/etc/toweros-manifest"
	cp -R "$ROOT/rootfs/usr/share/toweros/preflight.d" "$B/usr/share/toweros/"
	stub qemu-img 'for a; do :; done; printf "image: %s\nfile format: qcow2\n" "$a"'
}
# pf [ARGS…]: the runner against the host (PF_ROOT=$H), on the base (--root $B) unless ARGS are given: rc in $rc,
# stdout and stderr in $T/work/{out,err}
pf() {
	[ $# -gt 0 ] || set -- --root "$B"
	PF_ROOT=$H sh "$PF" "$@" > "$T/work/out" 2> "$T/work/err" < /dev/null
	rc=$?
}
out() { cat "$T/work/out"; }
err() { cat "$T/work/err"; }
# blocks DIR MODE [GUEST]: the FAIL line of GUEST's (g1's) that says DIR (under $H), owned by neither qemu nor kvm,
# blocks qemu, MODE as ls prints it
blocks() {
	echo "preflight: FAIL R187: ${3:-g1}: $H$1 blocks qemu ($2 $ME): chmod o+x $H$1 (or give it to qemu with u+x, or to" \
		'group kvm with g+x; an ACL is not read)'
}
# snap: each path under the host and the base: its name, mode, size and mtime, and each file's sha256
snap() {
	find "$H" "$B" | LC_ALL=C sort | while IFS= read -r p; do
		stat -c '%n %a %s %Y' "$p"
		[ ! -f "$p" ] || sha256sum "$p"
	done
}

# ================================================================ R187.sh: R187 item 2's rule
t pf-clean-host-silent
world
snap > "$T/work/before"
pf
check 'rc 0' eq "$rc" 0
check 'nothing on stdout' eq "$(out)" ''
check 'nothing on stderr' eq "$(err)" ''
check 'it writes nothing' eq "$(snap)" "$(cat "$T/work/before")"
check "a disk image's backing chain is asked of qemu-img" \
	called "qemu-img info -U --backing-chain $H/mnt/nvme/vms/g1/disk0.qcow2"

t pf-nvram-dir-blocks
# 2026-12-13's case: the nvram dir root's 0700, which QEMU run as root never minded
world
chmod 0700 "$H/etc/libvirt/qemu/nvram"
snap > "$T/work/before"
pf
check 'rc 2' eq "$rc" 2
check 'one FAIL line: the guest, the dir, its mode and owners, the fix' eq "$(out)" \
	"$(blocks /etc/libvirt/qemu/nvram drwx------)"
check 'nothing on stderr' eq "$(err)" ''
check 'it writes nothing' eq "$(snap)" "$(cat "$T/work/before")"

t pf-dir-said-once
# a dir above several of a guest's paths is said once for that guest, and each blocking dir above a path is said,
# a parent before its children
world
chmod 0750 "$H/mnt" "$H/mnt/hdd"
pf
check 'rc 2' eq "$rc" 2
check '/mnt and /mnt/hdd, once each' eq "$(out)" "$(blocks /mnt drwxr-x---; blocks /mnt/hdd drwxr-x---)"

t pf-guests-in-order
# each guest's lines, in its definition's name order; the guest is its <name>
world
chmod 0700 "$H/etc/libvirt/qemu/nvram" "$H/dev/zvol"
pf
check 'rc 2' eq "$rc" 2
check "g1's line, then g2's" eq "$(out)" \
	"$(blocks /etc/libvirt/qemu/nvram drwx------; blocks /dev/zvol drwx------ g2)"

t pf-sticky-dir
# t (the sticky bit and others' search bit, a /tmp's) lets qemu search; T (sticky, no search bit) blocks
world
chmod 1777 "$H/mnt/hdd/iso"
pf
check 't: rc 0' eq "$rc" 0
check '...nothing said' eq "$(out)" ''
chmod 1776 "$H/mnt/hdd/iso"
pf
check 'T: rc 2' eq "$rc" 2
check '...said' eq "$(out)" "$(blocks /mnt/hdd/iso drwxrwxrwT)"

t pf-share-dir-not-judged
# a 9p share's own dir is what libvirt never labels, how qemu may use it the owner's choice (R194): only the dirs above
# it are judged
world
chmod 0700 "$H/mnt/hdd/share"
pf
check 'rc 0' eq "$rc" 0
check 'nothing said' eq "$(out)" ''
chmod 0700 "$H/mnt/hdd"
pf
check 'the dir above it: rc 2' eq "$rc" 2
check '...said' eq "$(out)" "$(blocks /mnt/hdd drwx------)"

t pf-qemu-owner-dir
# a dir qemu owns lets it search by its owner's bit alone, others' bits aside (this user stands in for qemu)
world
PF_QEMU_UID=$(id -u)
export PF_QEMU_UID
chmod 0700 "$H/etc/libvirt/qemu/nvram"
pf
check 'u+x: rc 0' eq "$rc" 0
check '...nothing said' eq "$(out)" ''
chmod 0601 "$H/etc/libvirt/qemu/nvram"
pf
check 'no u+x, o+x: rc 2' eq "$rc" 2
check '...said: its owner bit' eq "$(out)" \
	"preflight: FAIL R187: g1: $H/etc/libvirt/qemu/nvram blocks qemu, its owner (drw------x $ME): chmod u+x $H/etc/libvirt/qemu/nvram"
chmod 0755 "$H/etc/libvirt/qemu/nvram" # its owner's again, so that the next case's cleanup removes it

t pf-kvm-group-dir
# a dir of group kvm, not qemu's, lets qemu search by its group's bit alone (this user's group stands in for kvm)
world
PF_QEMU_GID=$(id -g)
export PF_QEMU_GID
chmod 0750 "$H/etc/libvirt/qemu/nvram"
pf
check 'g+x: rc 0' eq "$rc" 0
check '...nothing said' eq "$(out)" ''
chmod 0701 "$H/etc/libvirt/qemu/nvram"
pf
check 'no g+x, o+x: rc 2' eq "$rc" 2
check '...said: its group bit' eq "$(out)" \
	"preflight: FAIL R187: g1: $H/etc/libvirt/qemu/nvram blocks qemu, in its group (drwx-----x $ME): chmod g+x $H/etc/libvirt/qemu/nvram"
chmod 0755 "$H/etc/libvirt/qemu/nvram" # its owner's again, so that the next case's cleanup removes it

t pf-file-not-made-yet
# a file the guest's first start makes (a serial log): the dirs above it are checked all the same
world
chmod 0700 "$H/var/log/libvirt/qemu"
pf
check 'rc 2' eq "$rc" 2
check "the log's dir" eq "$(out)" "$(blocks /var/log/libvirt/qemu drwx------)"

t pf-vtpm-dir
# a vTPM's state dir, /var/lib/libvirt/swtpm/<uuid>/tpm2 (libvirt makes it 0711, but one copied in keeps its modes)
world
chmod 0700 "$H/var/lib/libvirt/swtpm/$U1"
pf
check 'rc 2' eq "$rc" 2
check "the vTPM's dir" eq "$(out)" "$(blocks "/var/lib/libvirt/swtpm/$U1" drwx------)"

t pf-backing-chain
# a qcow2's backing files are opened by qemu too (qemu-img info -U --backing-chain, absolute names): the dirs above
# them are checked; a relative name is left out
world
stub qemu-img 'for a; do :; done; printf "image: %s\nfile format: qcow2\n" "$a"
case $a in */disk0.qcow2) printf "\nimage: /mnt/nvme/base/debian.qcow2\nfile format: qcow2\n\nimage: rel.qcow2\n" ;; esac'
mkdir -m 0700 "$H/mnt/nvme/base"
: > "$H/mnt/nvme/base/debian.qcow2"
pf
check 'rc 2' eq "$rc" 2
check "the backing file's dir" eq "$(out)" "$(blocks /mnt/nvme/base drwx------)"

t pf-absent-path-warns
# a zvol of an encrypted dataset not unlocked: neither it nor its parent exists, so nothing can be checked: a WARN,
# never a FAIL (an update does not wait for a passphrase)
world
rm -r "$H/dev/zvol/nvme/vms/g2"
pf
check 'rc 0' eq "$rc" 0
check 'one WARN line' eq "$(out)" \
	"preflight: WARN R187: g2: $H/dev/zvol/nvme/vms/g2/disk0 is absent (a locked dataset?): not checked"

t pf-relabel-off-fails
# a definition that turns DAC relabelling off gets none of libvirt's chowns: refused, on its disk's seclabel or its own,
# a dac one or one that names no model
world
sed -i "s|<source file='/mnt/nvme/vms/g1/disk0.qcow2'/>|<source file='/mnt/nvme/vms/g1/disk0.qcow2'><seclabel model='dac' relabel='no'/></source>|" \
	"$H/etc/libvirt/qemu/g1.xml"
pf
check "relabel='no': rc 2" eq "$rc" 2
check '...said' eq "$(out)" "preflight: FAIL R187: $R187L"
cp "$FX/g1.xml" "$H/etc/libvirt/qemu/"
sed -i "s|<on_crash>destroy</on_crash>|&<seclabel type='none' model='dac'/>|" "$H/etc/libvirt/qemu/g1.xml"
pf
check "type='none', dac: rc 2" eq "$rc" 2
check '...said' eq "$(out)" "preflight: FAIL R187: $R187L"
cp "$FX/g1.xml" "$H/etc/libvirt/qemu/"
sed -i "s|<on_crash>destroy</on_crash>|&<seclabel type='none'/>|" "$H/etc/libvirt/qemu/g1.xml"
pf
check "type='none', no model: rc 2" eq "$rc" 2
check '...said' eq "$(out)" "preflight: FAIL R187: $R187L"

t pf-seclabel-model-none-ignored
# a label of another model than dac (the no-op none driver's, an old dumpxml's; selinux's) is not judged, whatever its
# attributes: DAC's labels are model dac's
world
sed -i "s|<on_crash>destroy</on_crash>|&<seclabel type='none' model='none'/>|" "$H/etc/libvirt/qemu/g1.xml"
sed -i "s|<source file='/mnt/nvme/vms/g1/disk0.qcow2'/>|<source file='/mnt/nvme/vms/g1/disk0.qcow2'><seclabel model='none' relabel='no'/><seclabel model='selinux' relabel='no'/></source>|" \
	"$H/etc/libvirt/qemu/g1.xml"
pf
check 'rc 0' eq "$rc" 0
check 'nothing said' eq "$(out)" ''

# ================================================================ ovmf.sh
t pf-ovmf-change-warns
world
printf 'TOWEROS_ID=toweros-20261101.1\n%s\n' "$OVMF2" > "$B/etc/toweros-manifest"
pf
check 'rc 0' eq "$rc" 0
check 'one WARN line, the two versions' eq "$(out)" \
	'preflight: WARN ovmf: ovmf 0.0.202602-r0 -> 0.0.202605-r0: a guest with a TPM may ask for its BitLocker recovery key'

t pf-ovmf-unknown-silent
# a manifest without an ovmf line, or none: nothing to compare
world
printf 'TOWEROS_ID=toweros-20261101.1\n' > "$B/etc/toweros-manifest"
pf
check 'the base without one: rc 0' eq "$rc" 0
check '...nothing said' eq "$(out)" ''
rm "$B/etc/toweros-manifest"
printf 'TOWEROS_ID=toweros-20261001.1\n%s\n' "$OVMF2" > "$H/etc/toweros-manifest"
pf
check 'no base manifest: rc 0' eq "$rc" 0
check '...nothing said' eq "$(out)" ''

# ================================================================ the runner
t pf-check-crash-is-fail
# a check that exits non-zero without a FAIL line is one; one with a FAIL line says only its own
world
printf 'echo "WARN R999: a line before it fails"\nexit 3\n' > "$D/R999.sh"
pf
check 'rc 2' eq "$rc" 2
check 'its WARN line, then the FAIL for it' eq "$(out)" \
	"$(printf '%s\n' 'preflight: WARN R999: a line before it fails' 'preflight: FAIL R999: the check failed (rc 3)')"
printf 'echo "FAIL R999: the host is not ready"\nexit 1\n' > "$D/R999.sh"
pf
check 'with a FAIL line: rc 2' eq "$rc" 2
check '...its line alone' eq "$(out)" 'preflight: FAIL R999: the host is not ready'

t pf-fail-line-rc-0
# a FAIL line refuses whatever the check's rc
world
printf 'echo "FAIL R999: x"\n' > "$D/R999.sh"
pf
check 'rc 2' eq "$rc" 2
check 'said' eq "$(out)" 'preflight: FAIL R999: x'

t pf-unexpected-line
# a check prints FAIL and WARN lines alone: any other line is a FAIL of that check (a blank line is nothing)
world
printf 'echo hello\necho\necho "WARN x: y"\n' > "$D/x.sh"
pf
check 'rc 2' eq "$rc" 2
check 'said, in place' eq "$(out)" \
	"$(printf '%s\n' 'preflight: FAIL x: an unexpected line: hello' 'preflight: WARN x: y')"

t pf-c-order
# the checks run in C order (uppercase first), whatever the locale; a file without .sh is no check
world
printf 'echo "WARN a: 2"\n' > "$D/a.sh"
printf 'echo "WARN Z: 1"\n' > "$D/Z.sh"
printf 'echo "FAIL README: not a check"\n' > "$D/README"
LC_ALL=en_US.UTF-8 pf
check 'rc 0' eq "$rc" 0
check 'Z before a' eq "$(out)" "$(printf '%s\n' 'preflight: WARN Z: 1' 'preflight: WARN a: 2')"

t pf-check-env
# a check's environment: PF_BASE the base's root (DIR, its trailing / dropped), PF_ROOT the host's prefix, LC_ALL=C;
# its stdin /dev/null
world
printf 'echo "WARN env: base=$PF_BASE root=$PF_ROOT lc=$LC_ALL"\nif read -r l; then echo "WARN env: read $l"; fi\n' \
	> "$D/env.sh"
echo secret | PF_ROOT=$H sh "$PF" --root "$B/" > "$T/work/out" 2> "$T/work/err"
check 'rc 0' eq "$?" 0
check 'its environment, and no stdin' eq "$(out)" "preflight: WARN env: base=$B root=$H lc=C"

t pf-no-checks
# a root with no preflight.d: nothing to run
world
rm -r "$D"
pf
check 'rc 0' eq "$rc" 0
check 'nothing said' eq "$(out)$(err)" ''

t pf-usage
world
for a in --nope '--root' "--root $B extra"; do
	# shellcheck disable=SC2086 # each a's words are the arguments
	pf $a
	check "[$a]: rc 2" eq "$rc" 2
	check '...the usage on stderr' eq "$(err)" 'preflight: usage: preflight [--root DIR]'
	check '...nothing on stdout' eq "$(out)" ''
done
pf --root "$T/work/nowhere"
check 'no such dir: rc 2' eq "$rc" 2
check '...said' eq "$(err)" "preflight: --root $T/work/nowhere is not a directory"

finish
