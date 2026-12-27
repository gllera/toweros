#!/bin/sh
# tests/switch.test.sh: rootfs/usr/lib/toweros/switch.sh (R177, design §3.12d: the live switch). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh switch
# The manifests are written here by hand; LIVE and STAGE are trees under $T. sw_classify's cases keep LIVE in
# $T/work/live; the cases of what lays a generation into the running root (layer_rec on: layer.sh's, which switch.sh
# sources) use the live root TW_ROOT=$T, so that $TW_ROOT/etc is the harness's TW_ETC. The commands they run are stubs;
# zstd cats (rt has none), so a base "rootfs.cpio.zst" here is a plain newc cpio.
# shellcheck shell=sh disable=SC2016,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
. "$TW_LIB"
. "$ROOT/rootfs/usr/lib/toweros/gen.sh"
. "$ROOT/rootfs/usr/lib/toweros/site.sh"
. "$ROOT/rootfs/usr/lib/toweros/switch.sh"

B1=toweros-20261001.1 # the running layer's base
B2=toweros-20261101.1 # another base
L=$T/work/live        # LIVE: the live root
S=$T/work/stage       # STAGE: the new layer, unpacked
RM=$T/work/run.man    # RUNMAN
NM=$T/work/new.man    # NEWMAN
OUT=$T/work/out ERR=$T/work/err
PL=$T/work/plan          # a plan, sw_classify's lines, written by hand
BZ=$T/work/base.zst      # the fixture base: names as busybox cpio -o stores find .'s (no ./), as image.sh's is
BZD=$T/work/base-dot.zst # the same tree, names with ./ (as GNU cpio stores them)
TW_ROOT=$T TW_SCRATCH=$T/scratch
export TW_ROOT TW_SCRATCH

# man FILE BASE CMDLINE [RECORD…]: a layer manifest's head, then the RECORDs, one a line
man() {
	_f=$1 _b=$2 _c=$3
	shift 3
	{
		printf '# towerOS layer manifest\nbase %s\nsite 0\nepoch 1\ncmdline %s\n' "$_b" "$_c"
		for _r; do printf '%s\n' "$_r"; done
	} > "$_f"
}
rman() { man "$RM" "$B1" quiet "$@"; } # RUNMAN on B1, cmdline quiet
nman() { man "$NM" "$B1" quiet "$@"; } # NEWMAN on B1, cmdline quiet
# world: LIVE and STAGE with the same site (no module), the base's state-mounts, no feature on; both manifests empty
world() {
	for _d in "$L" "$S"; do
		mkdir -p "$_d/usr/share/toweros" "$_d/etc/toweros/site"
		printf 'nvme/sys/qemu /etc/libvirt/qemu\nnvme/sys/log /var/log\n' > "$_d/usr/share/toweros/state-mounts"
		printf 'samba=0\ntailscale=0\nnfs=0\n' > "$_d/etc/toweros-features"
		printf '[host]\nname = t\n' > "$_d/etc/toweros/site/system.conf"
	done
	rman
	nman
}
cl() { sw_classify "$RM" "$NM" "$L" "$S" > "$OUT" 2> "$ERR"; } # the classification, its lines in OUT and ERR
lines() { printf '%s\n' "$@"; }                                   # the lines a plan or ERR holds
# refused RC WHY: rc 2 (RC), nothing on stdout, "switch: WHY" a line of stderr
refused() {
	check "rc 2 ($2)" eq "$1" 2
	check "nothing on stdout ($2)" not test -s "$OUT"
	check "the line: switch: $2" grep -qxF "switch: $2" "$ERR" || cat "$ERR"
}
# spv P [LIVE]: sw_verify's rc on a record of P that no path matches (no file's X is -), LIVE its ROOT: 0 when it
# skips P, a state path; 1 when it says P differs
spv() {
	man "$T/work/sp.man" "$B1" quiet "path f 0644 0:0 - $1"
	sw_verify "$T/work/sp.man" ${2+"$2"} > /dev/null 2>&1
	echo $?
}

# ================================================================ the plan
t classify-add-change
world
rman 'path f 0644 0:0 aaa etc/conf.d/x' 'path f 0644 0:0 mmm etc/mode' 'path f 0644 0:0 sss etc/same'
nman 'path f 0644 0:0 ccc etc/motd' 'path f 0644 0:0 bbb etc/conf.d/x' 'path f 0600 0:0 mmm etc/mode' \
	'path f 0644 0:0 sss etc/same'
cl
check 'rc 0' eq $? 0
check 'new, changed (content, then mode), in NEWMAN order; the same record is not written' eq "$(cat "$OUT")" \
	"$(lines 'write new f etc/motd' 'write changed f etc/conf.d/x' 'write changed f etc/mode')"
check 'nothing on stderr' not test -s "$ERR"

t classify-runlevels-last
world
nman 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo' 'path f 0644 0:0 zzz etc/zzz' 'service default foo'
cl
check 'rc 0' eq $? 0
check 'the runlevel link after every other write' eq "$(cat "$OUT")" \
	"$(lines 'write new f etc/zzz' 'write new l etc/runlevels/default/foo' 'start foo')"

t classify-stage-falls-back
world
rm "$S/usr/share/toweros/state-mounts"
nman 'path f 0644 0:0 ccc etc/motd'
cl
check 'rc 0: no state-mounts in the layer is the live one' eq $? 0
check 'no dataset line' eq "$(cat "$OUT")" 'write new f etc/motd'

t classify-no-last-newline
world
printf '# towerOS layer manifest\nbase %s\nsite 0\nepoch 1\ncmdline quiet\npath f 0644 0:0 ccc etc/motd' "$B1" > "$NM"
printf 'nvme/sys/qemu /etc/libvirt/qemu\nnvme/sys/log /var/log' > "$S/usr/share/toweros/state-mounts"
cl
check 'files without their last newline: rc 0' eq $? 0
check '...their last lines read' eq "$(cat "$OUT")" 'write new f etc/motd'

t classify-unreadable
world
rm "$RM"
cl
check 'no RUNMAN: rc 1' eq $? 1
check '...the line' grep -qxF "switch: cannot read $RM" "$ERR"
check '...nothing on stdout' not test -s "$OUT"
world
rm "$S/etc/toweros-features"
nman 'path f 0644 0:0 fff etc/toweros-features'
cl
check 'a file NEWMAN records but STAGE lacks: rc 1' eq $? 1
check '...the line' grep -qxF "switch: cannot read $S/etc/toweros-features" "$ERR"
world
rm "$L/etc/toweros/site/system.conf"
cl
check 'no live system.conf: rc 1' eq $? 1
world
printf '[host\n' > "$S/etc/toweros/site/system.conf"
cl
check 'a system.conf that does not parse: rc 1' eq $? 1
sw_classify "$RM" "$NM" "$L" > "$OUT" 2> "$ERR"
check 'usage: rc 1 (2 is a change that takes a reboot)' eq $? 1
check '...the line' grep -q '^switch: usage: sw_classify ' "$ERR"

t classify-read-error
world
# a regular, readable file whose read fails (EIO at offset 0): getline returns -1, not a short input
sw_classify /proc/self/mem "$NM" "$L" "$S" > "$OUT" 2> "$ERR"
check 'a read error: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot read /proc/self/mem' "$ERR"
check '...nothing on stdout' not test -s "$OUT"

# ================================================================ the refusals
t classify-removal-refused
world
rman 'path f 0644 0:0 aaa etc/gone'
cl
refused $? 'removes /etc/gone'

t classify-type-change-refused
world
rman 'path f 0644 0:0 aaa etc/x'
nman 'path l 0777 0:0 /etc/y etc/x'
cl
refused $? '/etc/x changes type (f → l)'

t classify-boot-only-refused
world
rman 'path f 0644 0:0 aaa etc/network/interfaces'
nman 'boot-only etc/network/interfaces' 'path f 0644 0:0 bbb etc/network/interfaces'
cl
refused $? '/etc/network/interfaces takes a reboot'
world
rman 'boot-only etc/inittab' 'path f 0644 0:0 aaa etc/inittab'
nman 'path f 0644 0:0 bbb etc/inittab'
cl
refused $? '/etc/inittab takes a reboot'
world
rman 'boot-only etc/inittab' 'path f 0644 0:0 aaa etc/inittab'
nman 'boot-only etc/inittab' 'path f 0644 0:0 aaa etc/inittab' 'path f 0644 0:0 ccc etc/motd'
cl
check 'a boot-only path that is not written: rc 0' eq $? 0
check '...the plan' eq "$(cat "$OUT")" 'write new f etc/motd'

t classify-cmdline-refused
world
man "$NM" "$B1" 'quiet intel_iommu=on'
cl
refused $? 'the kernel command line changes'

t classify-base-refused
world
man "$NM" "$B2" quiet
cl
refused $? "built on $B2, the running layer on $B1"

t classify-service-removed-refused
world
rman 'service default smartd'
cl
refused $? 'stops smartd'
world
printf 'samba=1\ntailscale=0\nnfs=0\n' > "$L/etc/toweros-features"
cl
refused $? 'stops samba'

t classify-stops-once
world
rman 'service boot foo' 'service default foo'
cl
refused $? 'stops foo'
check 'a service in two runlevels: stops once' eq "$(grep -c 'stops foo' "$ERR")" 1
world
rman 'service default samba'
printf 'samba=1\ntailscale=0\nnfs=0\n' > "$L/etc/toweros-features"
cl
refused $? 'stops samba'
check 'a service record and the hdd feature: stops once' eq "$(grep -c 'stops samba' "$ERR")" 1
world
rman 'service default foo' 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo'
nman 'service boot foo' 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/boot/foo'
cl
refused $? 'removes /etc/runlevels/default/foo'
check 'a service moved to another runlevel is no stop' not grep -q 'stops' "$ERR"
world
rman 'service boot foo' 'service default foo' 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/boot/foo' \
	'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo'
nman 'service boot foo' 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/boot/foo'
cl
refused $? 'removes /etc/runlevels/default/foo'
check 'a service dropped from one of two runlevels is no stop' not grep -q 'stops' "$ERR"

t classify-dataset-dropped-refused
world
printf 'nvme/sys/samba /var/lib/samba\n' >> "$L/usr/share/toweros/state-mounts"
cl
refused $? 'drops the state dataset nvme/sys/samba'

t classify-never-restart-refused
world
rman 'path f 0644 0:0 aaa etc/conf.d/libvirtd'
nman 'path f 0644 0:0 bbb etc/conf.d/libvirtd' 'restart virt libvirtd /etc/conf.d/libvirtd'
cl
refused $? 'libvirtd is never restarted live'

t classify-never-restart-mounts-refused
# a module's [service localmount] restart-on = /etc/fstab (its layer manifest's restart record): a restart of localmount
# stops and starts networking, which needs it, and sshd with it; so with the boot runlevel's other early services
for v in localmount root fsck bootmisc procfs; do
	world
	rman 'path f 0644 0:0 aaa etc/fstab'
	nman 'path f 0644 0:0 bbb etc/fstab' "restart mod $v /etc/fstab"
	cl
	refused $? "$v is never restarted live"
done

t classify-all-refusals-listed
world
rman 'path f 0644 0:0 aaa etc/gone'
man "$NM" "$B2" quiet
cl
rc=$?
check 'rc 2' eq "$rc" 2
check 'both lines, and only those' eq "$(cat "$ERR")" \
	"$(lines "switch: built on $B2, the running layer on $B1" 'switch: removes /etc/gone')"
check 'nothing on stdout' not test -s "$OUT"

t classify-never-every-name
# every name of _SW_NEVER, read from the list itself: a written restart or restart-full path of it is refused, a start
# of it too (the start does not hide the restart), and so is a written conf.d or init.d file of it
n=0
for v in $_SW_NEVER; do
	n=$((n + 1))
	for k in restart restart-full; do
		world
		rman 'path f 0644 0:0 aaa etc/x'
		nman 'path f 0644 0:0 bbb etc/x' "$k mod $v /etc/x"
		cl
		refused $? "$v is never restarted live"
		world
		rman 'path f 0644 0:0 aaa etc/x'
		nman 'path f 0644 0:0 bbb etc/x' "service default $v" "$k mod $v /etc/x"
		cl
		refused $? "$v is never restarted live"
	done
	for f in conf.d init.d; do
		world
		nman "path f 0644 0:0 bbb etc/$f/$v"
		cl
		refused $? "/etc/$f/$v takes a reboot"
	done
done
check 'the list holds 27 names' eq "$n" 27
# the header's paragraph names each of them: its prose and the list cannot drift apart
hdr=$(sed -n '/^# _SW_NEVER$/,/^#$/p' "$ROOT/rootfs/usr/lib/toweros/switch.sh" | tr -c 'a-z-\n' ' ')
for v in $_SW_NEVER; do
	check "the header names $v" sh -c 'printf " %s \n" "$1" | tr "\n" " " | grep -q " $2 "' _ "$hdr" "$v"
done
world
nman 'path f 0644 0:0 bbb etc/conf.d/libvirtd-x' 'path f 0644 0:0 bbb etc/init.d/sshd'
cl
check 'a conf.d or init.d file of another service: rc 0' eq $? 0

t classify-never-runlevel-names
# OpenRC's openrc-run.sh sources conf.d/SVC.RUNLEVEL instead of conf.d/SVC when it exists, and a multiplexed SVC.X reads
# conf.d/SVC: a file NAME.anything of a service never restarted live, in conf.d or init.d, is that service's too
for p in conf.d/watchdog.sysinit conf.d/libvirt-guests.shutdown conf.d/libvirtd.default init.d/networking.br0 \
	conf.d/sysctl.x.y; do
	world
	nman "path f 0644 0:0 bbb etc/$p"
	cl
	refused $? "/etc/$p takes a reboot"
done
world
nman 'path f 0644 0:0 bbb etc/conf.d/watchdog.' 'path f 0644 0:0 bbb etc/conf.d/watchdogs.sysinit' \
	'path f 0644 0:0 bbb etc/conf.d/sshd.boot' 'path f 0644 0:0 bbb etc/conf.d/.watchdog'
cl
check 'another name, or no suffix after the dot: rc 0' eq $? 0

t classify-libvirt-takes-reboot
# libvirtd, never restarted, reads etc/libvirt/ at its start
world
rman 'path f 0644 0:0 aaa etc/libvirt/qemu.conf'
nman 'path f 0644 0:0 bbb etc/libvirt/qemu.conf'
cl
refused $? '/etc/libvirt/qemu.conf takes a reboot'
world
nman 'path d 0755 0:0 - etc/libvirt/hooks' 'path f 0755 0:0 bbb etc/libvirt/hooks/qemu'
cl
refused $? '/etc/libvirt/hooks takes a reboot'
check '...each path' grep -qxF 'switch: /etc/libvirt/hooks/qemu takes a reboot' "$ERR"
world
nman 'path f 0644 0:0 bbb etc/libvirtx'
cl
check 'beside it: rc 0' eq $? 0

t classify-restart-full
world
rman 'path f 0644 0:0 c0 etc/conf.d/foo' 'path f 0644 0:0 i0 etc/init.d/foo' 'path f 0644 0:0 f0 etc/foo.conf' \
	'path f 0644 0:0 g0 etc/conf.d/bar'
nman 'path f 0644 0:0 c1 etc/conf.d/foo' 'path f 0644 0:0 i0 etc/init.d/foo' 'path f 0644 0:0 f1 etc/foo.conf' \
	'path f 0644 0:0 g1 etc/conf.d/bar' 'restart m foo /etc/foo.conf' 'restart-full m foo /etc/conf.d/foo' \
	'restart-full m foo /etc/init.d/foo' 'restart-full m bar /etc/conf.d/bar' 'restart m bar /etc/bar.conf'
cl
check 'rc 0' eq $? 0
check 'one line per service; restart-full wins over restart; in the order of their first written record' \
	eq "$(sed -n '/^write/!p' "$OUT")" "$(lines 'restart-full foo' 'restart-full bar')"
world
rman 'path f 0644 0:0 f0 etc/foo.conf'
nman 'path f 0644 0:0 f1 etc/foo.conf' 'restart m foo /etc/foo.conf' 'restart-full m foo /etc/conf.d/foo'
cl
check 'its restart-full path not written: restart' eq "$(sed -n '/^write/!p' "$OUT")" 'restart foo'
world
nman 'path f 0644 0:0 a1 etc/conf.d/sshd' 'restart-full m sshd /etc/conf.d/sshd'
cl
check 'a restart-full record of sshd: a reload' eq "$(sed -n '/^write/!p' "$OUT")" 'reload sshd'

t classify-start-restarts
# a service that starts (a new service record) and whose restart path is written: one line, the start, with what
# sw_effects does when it runs already
world
nman 'service default foo' 'path f 0644 0:0 c1 etc/conf.d/foo' 'restart-full m foo /etc/conf.d/foo' \
	'service default bar' 'path f 0644 0:0 b1 etc/bar.conf' 'restart m bar /etc/bar.conf' 'service default baz'
cl
check 'rc 0' eq $? 0
check 'start SVC restart-full, start SVC restart, start SVC; no restart line' \
	eq "$(sed -n '/^write/!p' "$OUT")" "$(lines 'start foo restart-full' 'start bar restart' 'start baz')"

t classify-sysctl-files
# every file the image's /etc/init.d/sysctl reads: one sysctl line each, a directory none
world
nman 'path f 0644 0:0 a1 lib/sysctl.d/10-a.conf' 'path f 0644 0:0 b1 usr/lib/sysctl.d/20-b.conf' \
	'path l 0777 0:0 /etc/x etc/sysctl.d/30-c.conf' 'path f 0644 0:0 d1 etc/sysctl.conf' \
	'path d 0755 0:0 - etc/sysctl.d/d.conf' 'path f 0644 0:0 e1 etc/sysctl.d/d.conf/x.conf' \
	'path f 0644 0:0 f1 etc/sysctl.d/README' 'path f 0644 0:0 g1 usr/local/lib/sysctl.d/x.conf'
cl
check 'rc 0' eq $? 0
check 'the lines' eq "$(sed -n '/^write/!p' "$OUT")" "$(lines 'sysctl lib/sysctl.d/10-a.conf' \
	'sysctl usr/lib/sysctl.d/20-b.conf' 'sysctl etc/sysctl.d/30-c.conf' 'sysctl etc/sysctl.conf')"

t classify-sysctl-drops
# sysctl -p cannot unset a key: a written sysctl file that stops setting a key its live copy sets takes a reboot
rm -rf "$L" "$S"
world
mkdir -p "$L/etc/sysctl.d" "$S/etc/sysctl.d"
printf '# hugepages\nvm.nr_hugepages = 8192\n  net.ipv4.ip_forward=1\n\n; a comment\n-kernel.x = 1\nkernel.y 2\n' \
	> "$L/etc/sysctl.d/99-site.conf"
printf '# vm.nr_hugepages = 8192\n kernel.x=3\n' > "$S/etc/sysctl.d/99-site.conf"
rman 'path f 0644 0:0 a0 etc/sysctl.d/99-site.conf'
nman 'path f 0644 0:0 a1 etc/sysctl.d/99-site.conf'
cl
refused $? '/etc/sysctl.d/99-site.conf drops vm.nr_hugepages: takes a reboot'
check 'each key it drops, in its order; a key it still sets (a leading -) is none' eq "$(cat "$ERR")" "$(lines \
	'switch: /etc/sysctl.d/99-site.conf drops vm.nr_hugepages: takes a reboot' \
	'switch: /etc/sysctl.d/99-site.conf drops net.ipv4.ip_forward: takes a reboot' \
	'switch: /etc/sysctl.d/99-site.conf drops kernel.y: takes a reboot')"
printf 'vm.nr_hugepages = 4096\nnet.ipv4.ip_forward = 0\nkernel.x = 1\nkernel.y = 2\nkernel.z = 9\n' \
	> "$S/etc/sysctl.d/99-site.conf"
cl
check 'every key kept, a value changed, one added: rc 0' eq $? 0
check '...the sysctl line' grep -qx 'sysctl etc/sysctl.d/99-site.conf' "$OUT"
# a new etc/sysctl.d/N.conf masks the vendor files of its name, whose keys the boot then no longer sets
rm -rf "$L" "$S"
world
mkdir -p "$L/usr/lib/sysctl.d" "$L/lib/sysctl.d" "$S/etc/sysctl.d"
printf 'kernel.panic = 120\nkernel.a = 1\n' > "$L/usr/lib/sysctl.d/00-alpine.conf"
printf 'kernel.b = 1\n' > "$L/lib/sysctl.d/00-alpine.conf"
printf 'kernel.panic = 10\n' > "$S/etc/sysctl.d/00-alpine.conf"
nman 'path f 0644 0:0 a1 etc/sysctl.d/00-alpine.conf'
cl
check 'a vendor file masked: rc 2' eq $? 2
check '...the keys it no longer sets, lib/ before usr/lib/ (the boot reads them so)' eq "$(cat "$ERR")" "$(lines \
	'switch: /etc/sysctl.d/00-alpine.conf drops kernel.b: takes a reboot' \
	'switch: /etc/sysctl.d/00-alpine.conf drops kernel.a: takes a reboot')"
# a file not written is not read: a live copy edited by hand is no drop
rm -rf "$L" "$S"
world
mkdir -p "$L/etc" "$S/etc"
printf 'kernel.a = 1\n' > "$L/etc/sysctl.conf"
: > "$S/etc/sysctl.conf"
rman 'path f 0644 0:0 a0 etc/sysctl.conf'
nman 'path f 0644 0:0 a0 etc/sysctl.conf'
cl
check 'a sysctl file not written: rc 0' eq $? 0
# a new file has no live copy: it drops nothing; one that is a link sets nothing
rm -rf "$L" "$S"
world
mkdir -p "$L/etc/sysctl.d" "$S/etc/sysctl.d"
printf 'kernel.a = 1\n' > "$L/etc/sysctl.d/50-l.conf"
ln -s /etc/sysctl.d/x "$S/etc/sysctl.d/50-l.conf"
printf 'kernel.n = 1\n' > "$S/etc/sysctl.d/60-n.conf"
rman 'path f 0644 0:0 a0 etc/sysctl.d/50-l.conf'
nman 'path l 0777 0:0 /etc/sysctl.d/x etc/sysctl.d/50-l.conf' 'path f 0644 0:0 n1 etc/sysctl.d/60-n.conf'
cl
check 'a link where a file was: its keys dropped' eq "$(cat "$ERR")" \
	"$(lines 'switch: /etc/sysctl.d/50-l.conf changes type (f → l)' \
	'switch: /etc/sysctl.d/50-l.conf drops kernel.a: takes a reboot')"
check '...a new file drops nothing' not grep -q '60-n' "$ERR"
# a new link sets what its target, inside the stage, sets: an absolute target read as STAGE/TARGET, a relative one
# beside the link (the live side reads through its link as the host does)
for v in /etc/sysctl.d/b.inc b.inc ../sysctl.d/./b.inc; do
	rm -rf "$L" "$S"
	world
	mkdir -p "$L/etc/sysctl.d" "$S/etc/sysctl.d"
	printf 'kernel.a = 1\n' > "$L/etc/sysctl.d/a.inc"
	ln -s a.inc "$L/etc/sysctl.d/50-l.conf"
	printf 'kernel.a = 2\n' > "$S/etc/sysctl.d/b.inc"
	ln -s "$v" "$S/etc/sysctl.d/50-l.conf"
	rman 'path l 0777 0:0 a.inc etc/sysctl.d/50-l.conf' 'path f 0644 0:0 a1 etc/sysctl.d/a.inc'
	nman "path l 0777 0:0 $v etc/sysctl.d/50-l.conf" 'path f 0644 0:0 b1 etc/sysctl.d/b.inc'
	cl
	check "a link to another link, its target $v setting the key: no drop" not grep -q 'drops' "$ERR"
done
# a target that leaves the stage (a .. above its root), or reaches it through a link (which may point anywhere), sets
# nothing, though the file there would set the key: fail-closed
for v in ../../../b.inc /lnk/b.inc; do
	rm -rf "$L" "$S"
	world
	mkdir -p "$L/etc/sysctl.d" "$S/etc/sysctl.d"
	printf 'kernel.a = 1\n' > "$L/etc/sysctl.d/a.inc"
	ln -s a.inc "$L/etc/sysctl.d/50-l.conf"
	printf 'kernel.a = 2\n' > "$S/../b.inc"
	printf 'kernel.a = 2\n' > "$S/etc/sysctl.d/b.inc"
	ln -s "$S/etc/sysctl.d" "$S/lnk"
	ln -s "$v" "$S/etc/sysctl.d/50-l.conf"
	rman 'path l 0777 0:0 a.inc etc/sysctl.d/50-l.conf' 'path f 0644 0:0 a1 etc/sysctl.d/a.inc'
	nman "path l 0777 0:0 $v etc/sysctl.d/50-l.conf" 'path f 0644 0:0 b1 etc/sysctl.d/b.inc'
	cl
	refused $? '/etc/sysctl.d/50-l.conf drops kernel.a: takes a reboot'
	rm -f "$S/../b.inc"
done
# a target the layer holds no path record of is the base's, read from the live root (as a file's is: a switch is on
# the running base, so the live copy is what the next boot reads): absolute or relative, it sets its keys there
for v in /usr/lib/sysctl.d/x.conf ../../usr/lib/sysctl.d/x.conf; do
	rm -rf "$L" "$S"
	world
	mkdir -p "$L/etc/sysctl.d" "$L/usr/lib/sysctl.d" "$S/etc/sysctl.d"
	printf 'kernel.a = 1\n' > "$L/etc/sysctl.d/a.inc"
	ln -s a.inc "$L/etc/sysctl.d/50-l.conf"
	printf 'kernel.a = 2\n' > "$L/usr/lib/sysctl.d/x.conf"
	ln -s "$v" "$S/etc/sysctl.d/50-l.conf"
	rman 'path l 0777 0:0 a.inc etc/sysctl.d/50-l.conf'
	nman "path l 0777 0:0 $v etc/sysctl.d/50-l.conf"
	cl
	check "a link to the base's $v, which sets the key: rc 0" eq $? 0
	check '...no line' not test -s "$ERR"
done
# ...but not past the live root: a target the layer has a path record of is the stage's, even when the stage lacks
# it; one neither root holds, or one reached through a link of the live root, sets nothing (fail-closed)
for v in rec missing /lnk/x.conf; do
	rm -rf "$L" "$S"
	world
	mkdir -p "$L/etc/sysctl.d" "$L/usr/lib/sysctl.d" "$S/etc/sysctl.d"
	printf 'kernel.a = 1\n' > "$L/etc/sysctl.d/a.inc"
	ln -s a.inc "$L/etc/sysctl.d/50-l.conf"
	printf 'kernel.a = 2\n' > "$L/usr/lib/sysctl.d/x.conf"
	ln -s usr/lib/sysctl.d "$L/lnk"
	t=/usr/lib/sysctl.d/x.conf rec=''
	case $v in
	rec) rec='path f 0644 0:0 b1 usr/lib/sysctl.d/x.conf' ;;
	missing) t=/usr/lib/sysctl.d/y.conf ;;
	*) t=$v ;;
	esac
	ln -s "$t" "$S/etc/sysctl.d/50-l.conf"
	rman 'path l 0777 0:0 a.inc etc/sysctl.d/50-l.conf'
	nman "path l 0777 0:0 $t etc/sysctl.d/50-l.conf" ${rec:+"$rec"}
	cl
	refused $? '/etc/sysctl.d/50-l.conf drops kernel.a: takes a reboot'
done
rm -rf "$L" "$S"
world
mkdir -p "$L/etc/sysctl.d" "$S/etc/sysctl.d"
ln -s /proc/self/mem "$L/etc/sysctl.d/50-l.conf"
printf 'kernel.n = 1\n' > "$S/etc/sysctl.d/50-l.conf"
rman 'path f 0644 0:0 a0 etc/sysctl.d/50-l.conf'
nman 'path f 0644 0:0 a1 etc/sysctl.d/50-l.conf'
cl
check 'a live copy that cannot be read: rc 1' eq $? 1
check '...the line' grep -qxF "switch: cannot read $L/etc/sysctl.d/50-l.conf" "$ERR"

t classify-mountpoint-slash
# a [dataset] mount given with a trailing slash is the same mountpoint
world
printf 'nvme/sys/qemu /etc/libvirt/qemu/\nnvme/sys/log /var/log//\n' > "$L/usr/share/toweros/state-mounts"
nman 'path f 0644 0:0 ccc etc/motd'
cl
check 'rc 0: no dataset dropped' eq $? 0
check '...none made' eq "$(cat "$OUT")" 'write new f etc/motd'
world
printf 'nvme/sys/samba /var/lib/samba/\n' >> "$S/usr/share/toweros/state-mounts"
cl
check 'a new one: its mountpoint without the slash' grep -qx 'dataset nvme/sys/samba /var/lib/samba' "$OUT"
world
printf 'nvme/sys/root /\n' >> "$S/usr/share/toweros/state-mounts"
printf 'nvme/sys/root /\n' >> "$L/usr/share/toweros/state-mounts"
cl
check '/ stays /' eq $? 0

# ================================================================ the effects
t classify-effects
world
rman 'path f 0644 0:0 c0 etc/conf.d/beszel-agent' 'path f 0644 0:0 y0 etc/conf.d/syslog' \
	'path f 0644 0:0 h0 etc/hostname' 'path f 0644 0:0 s0 etc/ssh/sshd_config' \
	'restart beszel beszel-agent /etc/conf.d/beszel-agent' 'restart syslog-remote syslog /etc/conf.d/syslog'
nman 'path f 0644 0:0 c1 etc/conf.d/beszel-agent' 'path f 0644 0:0 y0 etc/conf.d/syslog' \
	'path f 0644 0:0 h1 etc/hostname' 'path f 0644 0:0 d1 etc/smartd.conf' 'path f 0644 0:0 s1 etc/ssh/sshd_config' \
	'path f 0644 0:0 q1 etc/sysctl.d/90-x.conf' 'path l 0777 0:0 /etc/init.d/smartd etc/runlevels/default/smartd' \
	'service default smartd' 'restart beszel beszel-agent /etc/conf.d/beszel-agent' \
	'restart syslog-remote syslog /etc/conf.d/syslog' 'restart smartd smartd /etc/smartd.conf'
printf 'nvme/sys/samba /var/lib/samba\n' >> "$S/usr/share/toweros/state-mounts"
printf 'samba=1\ntailscale=0\nnfs=0\n' > "$S/etc/toweros-features"
cl
check 'rc 0' eq $? 0
check 'hostname' grep -qx 'hostname' "$OUT"
check 'sysctl etc/sysctl.d/90-x.conf' grep -qx 'sysctl etc/sysctl.d/90-x.conf' "$OUT"
check 'reload sshd: sshd_config changed' grep -qx 'reload sshd' "$OUT"
check 'restart beszel-agent: its restart path changed' grep -qx 'restart beszel-agent' "$OUT"
check 'no restart syslog: its path did not change' not grep -q 'syslog' "$OUT"
check 'start smartd, restarted when it runs already: its restart path is written' grep -qx 'start smartd restart' "$OUT"
check 'no restart line of smartd: it starts' not grep -qx 'restart smartd' "$OUT"
check 'dataset nvme/sys/samba /var/lib/samba' grep -qx 'dataset nvme/sys/samba /var/lib/samba' "$OUT"
check 'start-hdd samba: samba=0 became samba=1' grep -qx 'start-hdd samba' "$OUT"
check 'the whole plan, in its order' eq "$(cat "$OUT")" "$(lines \
	'write changed f etc/conf.d/beszel-agent' 'write changed f etc/hostname' 'write new f etc/smartd.conf' \
	'write changed f etc/ssh/sshd_config' 'write new f etc/sysctl.d/90-x.conf' \
	'write new l etc/runlevels/default/smartd' 'hostname' 'sysctl etc/sysctl.d/90-x.conf' \
	'dataset nvme/sys/samba /var/lib/samba' 'start smartd restart' 'start-hdd samba' 'reload sshd' \
	'restart beszel-agent')"
world
rman 'path f 0644 0:0 s0 etc/ssh/sshd_config' 'path f 0644 0:0 r0 etc/sysctl.conf'
nman 'path f 0644 0:0 s0 etc/ssh/sshd_config' 'path f 0644 0:0 a1 etc/conf.d/sshd' \
	'path f 0644 0:0 r1 etc/sysctl.conf' 'restart x sshd /etc/conf.d/sshd' 'restart y sshd /etc/ssh/sshd_config'
cl
check 'a restart record of sshd is a reload, once; sysctl.conf' eq "$(cat "$OUT")" "$(lines \
	'write new f etc/conf.d/sshd' 'write changed f etc/sysctl.conf' 'sysctl etc/sysctl.conf' 'reload sshd')"

t classify-restart-same-service
world
rman 'service default beszel-agent' 'path f 0644 0:0 c0 etc/conf.d/beszel-agent'
nman 'service default beszel-agent' 'path f 0644 0:0 c1 etc/conf.d/beszel-agent' \
	'restart beszel beszel-agent /etc/conf.d/beszel-agent' 'service shutdown savecache' 'service boot foo' \
	'service default foo'
cl
check 'rc 0' eq $? 0
check 'a service both run: restarted, not started; shutdown: no start; foo in two runlevels: once' eq \
	"$(cat "$OUT")" "$(lines 'write changed f etc/conf.d/beszel-agent' 'start foo' 'restart beszel-agent')"

t classify-start-hdd-restart
# samba turned on with its smb.conf changed: one line, its start, which restarts it (a reload: sw_effects) when it runs
# already
world
printf 'samba=1\ntailscale=0\nnfs=0\n' > "$S/etc/toweros-features"
rman 'path f 0644 0:0 s0 etc/samba/smb.conf'
nman 'path f 0644 0:0 s1 etc/samba/smb.conf' 'restart samba samba /etc/samba/smb.conf'
cl
check 'rc 0' eq $? 0
check 'start-hdd samba restart, and no restart line' eq "$(cat "$OUT")" \
	"$(lines 'write changed f etc/samba/smb.conf' 'start-hdd samba restart')"

t classify-start-and-start-hdd
# samba turned on and given a runlevel by the same switch (a new service record): one start, start-hdd's (it waits for
# the hdd pool), never both: the second would find it started and restart it for nothing
world
printf 'samba=1\ntailscale=0\nnfs=0\n' > "$S/etc/toweros-features"
nman 'path l 0777 0:0 /etc/init.d/samba etc/runlevels/default/samba' 'service default samba' \
	'path f 0644 0:0 s1 etc/samba/smb.conf' 'restart samba samba /etc/samba/smb.conf' 'service default foo'
cl
check 'rc 0' eq $? 0
check 'start-hdd samba alone, with its kind; foo starts' eq "$(sed -n '/^write/!p' "$OUT")" \
	"$(lines 'start foo' 'start-hdd samba restart')"

t classify-module-and-file
world
printf '[host]\nname = t\n[module samba]\n' > "$S/etc/toweros/site/system.conf"
nman 'path f 0644 0:0 x1 etc/conf.d/x' 'path f 0644 0:0 m1 etc/motd' \
	'path f 0644 0:0 m1 etc/toweros/site/rootfs/etc/motd'
cl
check 'rc 0' eq $? 0
check 'module samba, then the writes, then the site file' eq "$(cat "$OUT")" "$(lines 'module samba' \
	'write new f etc/conf.d/x' 'write new f etc/motd' 'write new f etc/toweros/site/rootfs/etc/motd' 'file etc/motd')"

# ================================================================ laying a generation into the running root
# the fixtures: the live root is $T (TW_ROOT); STAGE is $S
sha() { sha256sum < "$1" | cut -d' ' -f1; }
# put ROOT P MODE OWNER TEXT: ROOT/P (its parents made) holds TEXT and a newline, with MODE and OWNER
put() {
	mkdir -p "$(dirname "$1/$2")" && printf '%s\n' "$5" > "$1/$2" && chown "$4" "$1/$2" && chmod "$3" "$1/$2"
}
# live: an empty live root (fresh empties $T/etc; usr/ and var/ go here) with the base's state-mounts, nothing
# mounted, an old layer.manifest; an empty STAGE; both manifests empty; no scratch left over
live() {
	rm -rf "${T:?}/usr" "${T:?}/var" "${T:?}/etc" "$S" "$TW_SCRATCH"
	mkdir -p "$T/usr/share/toweros" "$T/etc/toweros" "$S/etc/toweros" "$TW_PROC/self"
	printf 'nvme/sys/qemu /etc/libvirt/qemu\nnvme/sys/log /var/log\n' > "$T/usr/share/toweros/state-mounts"
	: > "$TW_PROC/self/mounts"
	printf 'old\n' > "$T/etc/toweros/layer.manifest"
	rman
	nman
	# -dc as dd, not cat: busybox cat's sendfile probes its input's end with one more call, which fails (SIGPIPE) on a
	# pipe whose reader is gone (cpio, done once past its trailer); dd's last call is a read
	stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
}
# stage_man [RECORD…]: NEWMAN on B1 with the RECORDs, and STAGE's etc/toweros/layer.manifest its copy (layer-build's)
stage_man() { nman "$@" && cp "$NM" "$S/etc/toweros/layer.manifest"; }
# mkbase DIR: DIR's tree as the fixture bases, BZ (busybox cpio -o: no ./) and BZD (./ names, cpio_dot)
mkbase() {
	(cd "$1" && find . | LC_ALL=C sort | PATH=$REALPATH cpio -o -H newc 2> /dev/null) > "$BZ"
	cpio_dot "$1" "$BZD"
}
# cpio_dot DIR OUT: DIR's files, dirs and links as a newc cpio whose names start with ./, header by header (busybox
# cpio -o strips the ./ that GNU cpio keeps); fixture names hold no blank
cpio_dot() (
	out=$2
	cd "$1" || exit 1
	n=0
	{
		for p in $(find . | LC_ALL=C sort); do
			n=$((n + 1))
			# shellcheck disable=SC2046
			set -- $(stat -c '%f %u %g %s' "$p")
			s=0
			[ -L "$p" ] || [ ! -f "$p" ] || s=$4
			[ ! -L "$p" ] || { l=$(readlink "$p") && s=${#l}; }
			_newc_hdr "$p" "$((0x$1))" "$2" "$3" "$s" "$n"
			if [ -L "$p" ]; then
				printf '%s' "$l" && _newc_pad "$s"
			elif [ -f "$p" ]; then
				cat "$p" && _newc_pad "$s"
			fi
		done
		_newc_hdr 'TRAILER!!!' 0 0 0 0 0
	} > "$out"
)
notmp() { [ -z "$(find "$T" -name '*.tower-switch.tmp')" ]; } # no tmp of a write left anywhere
# the shadows: as a layer lays it (root locked, image.sh's), and as the live root has it after toweros-early's
# chpasswd -e (root's hash and change date; a crypt hash holds / . $, and & is sed's own)
SH_LAYER='root:*::0:::::
smb:!:20000:0:99999:7:::'
SH_LIVE='root:$6$s.l/t&h$/a.sh:20431:0:::::
smb:!:20000:0:99999:7:::'

t rec-file-dir-link
R=$T/work/r
put "$R" etc/f 0640 7:8 x
mkdir -p "$R/etc/d" && chown 0:9 "$R/etc/d" && chmod 2750 "$R/etc/d"
ln -s /etc/f "$R/etc/l" && chown -h 3:4 "$R/etc/l"
ln -s /nowhere "$R/etc/dangling"
mkfifo "$R/etc/p" && chmod 0600 "$R/etc/p"
put "$R" 'etc/with space' 0644 0:0 y
check 'a file: TYPE MODE UID:GID SHA256' eq "$(layer_rec "$R" etc/f)" "f 0640 7:8 $(sha "$R/etc/f")"
check 'a dir: 4 octal digits, -' eq "$(layer_rec "$R" etc/d)" 'd 2750 0:9 -'
check 'a link: its own owner and its target, not followed' eq "$(layer_rec "$R" etc/l)" 'l 0777 3:4 /etc/f'
check 'a dangling link' eq "$(layer_rec "$R" etc/dangling)" 'l 0777 0:0 /nowhere'
check 'a fifo: o' eq "$(layer_rec "$R" etc/p)" 'o 0600 0:0 -'
check 'a name with a blank; ROOT with a trailing /' eq "$(layer_rec "$R/" 'etc/with space')" \
	"f 0644 0:0 $(sha "$R/etc/with space")"
layer_rec "$R" > "$OUT" 2> "$ERR"
check 'usage: rc 2' eq $? 2

t rec-absent
layer_rec "$T/work" etc/none > "$OUT"
check 'rc 0' eq $? 0
check '"-" alone' eq "$(cat "$OUT")" -
ln -s /nowhere "$T/work/l"
check 'a dangling link exists' eq "$(layer_rec "$T/work" l)" 'l 0777 0:0 /nowhere'

t rec-shadow-masked
R=$T/work/r
for d in a b c; do mkdir -p "$R/$d/etc"; done
printf '%s\n' "$SH_LAYER" > "$R/a/etc/shadow"
printf '%s\n' "$SH_LIVE" > "$R/b/etc/shadow"
printf 'root:*::0:::::\nsmb:!:20001:0:99999:7:::\n' > "$R/c/etc/shadow"
cp "$R/b/etc/shadow" "$R/b/etc/shadow-"
for f in "$R"/*/etc/shadow*; do chown 0:42 "$f" && chmod 0640 "$f"; done
check 'root fields 2 and 3 differ only: the same line' \
	eq "$(layer_rec "$R/b" etc/shadow)" "$(layer_rec "$R/a" etc/shadow)"
check '...the record a layer manifest holds of the locked file' eq "$(layer_rec "$R/a" etc/shadow)" \
	"f 0640 0:42 $(sha "$R/a/etc/shadow")"
check 'another field differs: another line' \
	not test "$(layer_rec "$R/c" etc/shadow)" = "$(layer_rec "$R/a" etc/shadow)"
check 'only etc/shadow is masked' eq "$(layer_rec "$R/b" etc/shadow-)" "f 0640 0:42 $(sha "$R/b/etc/shadow-")"

t verify-ok
live
put "$T" etc/conf.d/x 0644 0:0 x
mkdir -p "$T/etc/nd" "$T/etc/runlevels/default" && chmod 0750 "$T/etc/nd"
ln -s /etc/init.d/foo "$T/etc/runlevels/default/foo"
put "$T" 'etc/with space' 0600 0:0 s
nman "path f 0644 0:0 $(sha "$T/etc/conf.d/x") etc/conf.d/x" 'path d 0750 0:0 - etc/nd' \
	'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo' "path f 0600 0:0 $(sha "$T/etc/with space") etc/with space"
sw_verify "$NM" > "$OUT" 2> "$ERR"
check 'rc 0: ROOT defaults to TW_ROOT' eq $? 0
check 'nothing printed' not test -s "$OUT"
check 'nothing on stderr' not test -s "$ERR"
sw_verify "$NM" "$T/" > "$OUT"
check 'ROOT given: rc 0' eq $? 0

t verify-differs
live
put "$T" etc/a 0644 0:0 a
put "$T" etc/b 0600 0:0 b
ln -s /etc/x "$T/etc/l"
nman "path f 0644 0:0 $(sha "$T/etc/a") etc/a" "path f 0644 0:0 $(sha "$T/etc/b") etc/b" \
	"path f 0644 0:0 $(sha "$T/etc/a") etc/gone" 'path l 0777 0:0 /etc/y etc/l'
echo edited >> "$T/etc/a"
sw_verify "$NM" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'a line each: content, mode, absent, link target' eq "$(cat "$OUT")" "$(lines \
	'switch: /etc/a differs from the layer manifest' 'switch: /etc/b differs from the layer manifest' \
	'switch: /etc/gone differs from the layer manifest' 'switch: /etc/l differs from the layer manifest')"
sw_verify "$T/work/none" > "$OUT" 2> "$ERR"
check 'no manifest: rc 2' eq $? 2
check '...the line' grep -qxF "switch: cannot read $T/work/none" "$ERR"

t verify-skips-state
live
printf 'nvme/sys/log /var/log\nnvme/sys/samba /var/lib/samba\n' > "$T/usr/share/toweros/state-mounts"
printf 'tmpfs / tmpfs rw 0 0\nnvme/sys/samba %s/var/lib/samba zfs rw,xattr,noacl 0 0\n' "$T" > "$TW_PROC/self/mounts"
mkdir -p "$T/var/lib/samba"
nman 'path d 0700 0:0 - var/lib/samba' 'path f 0644 0:0 abc var/lib/samba/smb.conf' \
	'path f 0644 0:0 abc var/lib/sambax/y' 'path f 0644 0:0 abc var/log/x'
sw_verify "$NM" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'the mounted dataset s paths skipped; beside it and an unmounted one s compared' eq "$(cat "$OUT")" "$(lines \
	'switch: /var/lib/sambax/y differs from the layer manifest' 'switch: /var/log/x differs from the layer manifest')"
check 'a state path: the mountpoint' eq "$(spv var/lib/samba)" 0
check '...a path under it' eq "$(spv 'var/lib/samba/a b/c')" 0
check '...LIVE given' eq "$(spv var/lib/samba/x "$T/")" 0
check '...beside it: no' eq "$(spv var/lib/sambax)" 1
check '...a dataset not mounted: no' eq "$(spv var/log/x)" 1
printf 'nvme/sys/other %s/var/lib/samba zfs rw 0 0\n' "$T" >> "$TW_PROC/self/mounts"
check '...another dataset mounted over it: no' eq "$(spv var/lib/samba/x)" 1

t state-path-literal
live
# a mountpoint with a glob character is taken as it is written: /e* is not /etc (which the glob would find)
printf 'nvme/sys/g /e*\nnvme/sys/b /var/[ab]\n' > "$T/usr/share/toweros/state-mounts"
printf 'nvme/sys/g %s/e* zfs rw 0 0\nnvme/sys/b %s/var/[ab] zfs rw 0 0\n' "$T" "$T" > "$TW_PROC/self/mounts"
mkdir -p "$T/var/a"
check 'the mountpoint /e*, literally' eq "$(spv 'e*/x')" 0
check '...not /etc, which it would glob to' eq "$(spv etc/x)" 1
check 'the mountpoint /var/[ab], literally' eq "$(spv 'var/[ab]/x')" 0
check '...not /var/a' eq "$(spv var/a/x)" 1
put "$S" etc/x 0644 0:0 x
stage_man "path f 0644 0:0 $(sha "$S/etc/x") etc/x"
lines 'write new f etc/x' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'sw_apply writes /etc/x: rc 0' eq $? 0
check '...written' cmp -s "$S/etc/x" "$T/etc/x"

# state-mounts-fail-closed: without the state mounts nothing can be told from a dataset's: every reader refuses, and
# sw_apply writes nothing (rc 2: refused, so that tower-config drops the switch instead of rebooting)
t state-mounts-fail-closed
for how in 'no state-mounts' 'state-mounts a directory' 'state-mounts a read error' 'no mounts' 'mounts a read error'
do
	live
	put "$T" etc/x 0644 0:0 x
	rman "path f 0644 0:0 $(sha "$T/etc/x") etc/x"
	put "$S" etc/x 0644 0:0 y
	stage_man "path f 0644 0:0 $(sha "$S/etc/x") etc/x"
	lines 'write changed f etc/x' > "$PL"
	sm=$T/usr/share/toweros/state-mounts
	case $how in
	'no state-mounts') rm "$sm" ;;
	'state-mounts a directory') rm "$sm" && mkdir "$sm" ;;
	'state-mounts a read error') rm "$sm" && ln -s /proc/self/mem "$sm" ;;
	'no mounts') rm "$TW_PROC/self/mounts" ;;
	'mounts a read error') rm "$TW_PROC/self/mounts" && ln -s /proc/self/mem "$TW_PROC/self/mounts" ;;
	esac
	sw_verify "$RM" > "$OUT" 2> "$ERR"
	check "$how: sw_verify rc 2" eq $? 2
	check '...the line' eq "$(cat "$ERR")" 'switch: cannot read the state mounts'
	sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
	check "$how: sw_hand_edits rc 2 (could not check)" eq $? 2
	check '...the line' eq "$(cat "$ERR")" 'switch: cannot read the state mounts'
	check '...nothing on stdout' not test -s "$OUT"
	sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
	check "$how: sw_apply rc 2" eq $? 2
	check '...the line' eq "$(cat "$ERR")" 'switch: cannot read the state mounts'
	check '...nothing written' eq "$(cat "$T/etc/x")" x
	check '...layer.manifest unchanged' eq "$(cat "$T/etc/toweros/layer.manifest")" old
	check '...no tmp left' notmp
	sw_writable "$PL" "$T" > "$OUT" 2> "$ERR"
	check "$how: sw_writable rc 2 (could not check)" eq $? 2
	check '...the line' eq "$(cat "$ERR")" 'switch: cannot read the state mounts'
done

t state-path-trailing-slash
# a state-mounts line whose mountpoint has trailing slashes names the mount without them
live
printf 'nvme/sys/samba /var/lib/samba/\nnvme/sys/qemu /etc/libvirt/qemu//\n' > "$T/usr/share/toweros/state-mounts"
printf 'nvme/sys/samba %s/var/lib/samba zfs rw 0 0\nnvme/sys/qemu %s/etc/libvirt/qemu zfs rw 0 0\n' "$T" "$T" \
	> "$TW_PROC/self/mounts"
check 'a state path' eq "$(spv var/lib/samba/x)" 0
check '...the other' eq "$(spv etc/libvirt/qemu/y.xml)" 0
check '...beside it: none' eq "$(spv var/lib/sambax)" 1
mkdir -p "$T/var/lib/samba"
put "$S" var/lib/samba/smb.conf 0644 0:0 new
stage_man "path f 0644 0:0 $(sha "$S/var/lib/samba/smb.conf") var/lib/samba/smb.conf"
lines 'write new f var/lib/samba/smb.conf' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'sw_apply keeps it: rc 0' eq $? 0
check '...said' eq "$(cat "$OUT")" "switch: /var/lib/samba/smb.conf is the state dataset's: kept"
check '...not written' not test -e "$T/var/lib/samba/smb.conf"
sw_verify "$NM" > "$OUT" 2> "$ERR"
check 'sw_verify skips it: rc 0' eq $? 0

t writable-ok
# every write sw_apply can make: parents real directories of the live root (or made first, a d line), no type that
# mv -T or mkdir refuses
live
mkdir -p "$T/etc/conf.d" "$T/work/adir" "$T/etc/runlevels/default"
put "$T" etc/conf.d/x 0644 0:0 x
ln -s "$T/work/adir" "$T/etc/lnk"
mkfifo "$T/etc/fifo"
mkdir -p "$T/etc/cd"
printf 'tmpfs / tmpfs rw 0 0\nproc /proc proc rw 0 0\n' > "$TW_PROC/self/mounts"
lines 'module m' 'write changed f etc/conf.d/x' 'write new d etc/nd' 'write new d etc/nd/sub' \
	'write new f etc/nd/sub/with space' 'write changed l etc/lnk' 'write new f etc/fifo' 'write changed d etc/cd' \
	'write new l etc/runlevels/default/foo' 'start foo' > "$PL"
sw_writable "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'nothing on stdout' not test -s "$OUT"
check 'nothing on stderr' not test -s "$ERR"
sw_writable "$PL" > "$OUT" 2> "$ERR"
check 'usage: rc 2' eq $? 2
sw_writable "$T/work/none" "$T" > "$OUT" 2> "$ERR"
check 'no plan: rc 2' eq $? 2
check '...the line' grep -qxF "switch: cannot read $T/work/none" "$ERR"

t writable-refused
# every write sw_apply could not make, each said, before anything is written
live
mkdir -p "$T/work/elsewhere" "$T/etc/d" "$T/mnt/hdd" "$T/mnt/a b" "$T/var/lib/samba"
ln -s "$T/work/elsewhere" "$T/etc/samba"
put "$T" etc/a 0644 0:0 'a file'
put "$T" etc/f 0644 0:0 'a file'
ln -s "$T/work/elsewhere" "$T/etc/dl"
printf 'nvme/sys/samba /var/lib/samba\n' >> "$T/usr/share/toweros/state-mounts"
printf 'tmpfs / tmpfs rw 0 0\nhdd %s/mnt/hdd zfs rw 0 0\nx %s/mnt/a\\040b ext4 rw 0 0\nnvme/sys/samba %s/var/lib/samba zfs rw 0 0\n' \
	"$T" "$T" "$T" > "$TW_PROC/self/mounts"
lines 'write changed f etc/samba/smb.conf' 'write new f etc/gone/x' 'write new f etc/a/x' 'write new f etc/d' \
	'write changed d etc/f' 'write changed d etc/dl' 'write new f mnt/hdd/x' 'write changed d mnt/hdd' \
	'write new f mnt/a b/y' 'write new f var/lib/samba/smb.conf' 'write new f etc/ok' > "$PL"
sw_writable "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'nothing on stdout' not test -s "$OUT"
check 'a line each, in the plan s order; a state path is the dataset s (sw_apply keeps it)' eq "$(cat "$ERR")" "$(lines \
	'switch: cannot write /etc/samba/smb.conf: /etc/samba is a link' \
	'switch: cannot write /etc/gone/x: /etc/gone is missing' \
	'switch: cannot write /etc/a/x: /etc/a is no directory' \
	'switch: cannot write /etc/d: it is a directory' \
	'switch: cannot write /etc/f: it is no directory' \
	'switch: cannot write /etc/dl: it is a link' \
	'switch: cannot write /mnt/hdd/x: /mnt/hdd is another mount' \
	'switch: cannot write /mnt/hdd: /mnt/hdd is another mount' \
	'switch: cannot write /mnt/a b/y: /mnt/a b is another mount')"
check 'nothing written' not test -e "$T/etc/ok"

t hand-edit-changed
live
put "$T" etc/conf.d/x 0644 0:0 x
put "$T" etc/conf.d/y 0644 0:0 y
put "$T" etc/conf.d/z 0600 0:0 z
rman "path f 0644 0:0 $(sha "$T/etc/conf.d/x") etc/conf.d/x" "path f 0644 0:0 $(sha "$T/etc/conf.d/y") etc/conf.d/y" \
	"path f 0644 0:0 $(sha "$T/etc/conf.d/z") etc/conf.d/z"
echo edited >> "$T/etc/conf.d/x"
lines 'write changed f etc/conf.d/x' 'write changed f etc/conf.d/y' 'write changed f etc/conf.d/z' 'restart x' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'each edited path (content, mode), not the one as RUNMAN has it' eq "$(cat "$OUT")" \
	"$(lines /etc/conf.d/x /etc/conf.d/z)"
check 'nothing on stderr' not test -s "$ERR"
check 'no new path: the base is not unpacked' not called_like '^zstd'

t hand-edit-new-base
live
put "$T/work/b" etc/x 0644 0:0 base
put "$T/work/b" etc/y 0644 0:0 same
mkdir -p "$T/work/b/etc/d" && chmod 0750 "$T/work/b/etc/d"
mkbase "$T/work/b"
put "$T" etc/x 0644 0:0 live
put "$T" etc/y 0644 0:0 same
mkdir -p "$T/etc/d" && chmod 0755 "$T/etc/d"
lines 'write new f etc/x' 'write new f etc/y' 'write new d etc/d' > "$PL"
for z in "$BZ" "$BZD"; do
	sw_hand_edits "$PL" "$RM" "$z" "$T" > "$OUT" 2> "$ERR"
	check "rc 1 (${z##*/})" eq $? 1
	check "...the paths whose base copy differs: bytes, mode (${z##*/})" eq "$(cat "$OUT")" "$(lines /etc/x /etc/d)"
done
check 'the scratch is removed' eq "$(ls -A "$TW_SCRATCH")" ''

t hand-edit-new-absent
live
put "$T/work/b" etc/ab 0644 0:0 b
mkbase "$T/work/b"
put "$T" etc/handmade 0644 0:0 x
passthru cpio
lines 'write new f etc/handmade' 'write new f etc/fresh' 'write new d etc/freshdir' 'write new f etc/a?' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'the path the base lacks and LIVE has; not those both lack' eq "$(cat "$OUT")" /etc/handmade
check 'a glob character is escaped in the name' grep -qF 'etc/a\? ./etc/a\?' "$T/calls"
sw_hand_edits "$PL" "$RM" "$T/work/missing.zst" "$T" > "$OUT" 2> "$ERR"
check 'the base cannot be unpacked: rc 2' eq $? 2
check '...the line' grep -qxF "switch: cannot unpack $T/work/missing.zst" "$ERR"
check '...nothing on stdout' not test -s "$OUT"
rm -rf "$TW_SCRATCH" && : > "$TW_SCRATCH"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'no scratch dir (gen.sh s _gen_scratch): rc 2' eq $? 2
check '...the line' grep -qxF "switch: cannot make a scratch dir under $TW_SCRATCH" "$ERR"
check '...nothing on stdout' not test -s "$OUT"
rm -f "$TW_SCRATCH"

t hand-edit-none
live
put "$T/work/b" etc/x 0644 0:0 x
mkdir -p "$T/work/b/etc/d" && chmod 0750 "$T/work/b/etc/d"
ln -s /etc/x "$T/work/b/etc/l"
mkbase "$T/work/b"
put "$T" etc/x 0644 0:0 x
mkdir -p "$T/etc/d" && chmod 0750 "$T/etc/d"
ln -s /etc/x "$T/etc/l"
put "$T" etc/c 0644 0:0 c
printf 'nvme/sys/samba /var/lib/samba\n' >> "$T/usr/share/toweros/state-mounts"
printf 'nvme/sys/samba %s/var/lib/samba zfs rw 0 0\n' "$T" > "$TW_PROC/self/mounts"
put "$T" var/lib/samba/smb.conf 0644 0:0 'the dataset s own'
rman "path f 0644 0:0 $(sha "$T/etc/c") etc/c" 'path f 0644 0:0 abc var/lib/samba/smb.conf'
lines 'module m' 'write changed f etc/c' 'write new f etc/x' 'write new d etc/d' 'write new l etc/l' \
	'write new f etc/absent' 'write changed f var/lib/samba/smb.conf' 'write new f var/lib/samba/new' 'start foo' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZD" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'nothing printed: as RUNMAN has it, as the base has it, absent from both, state paths skipped' not test -s "$OUT"
check 'nothing on stderr' not test -s "$ERR"

t hand-edit-dhcp-resolv
# with DHCP (the live host.conf's HOST_IP4="dhcp") etc/resolv.conf is the DHCP client's: neither held to the layer's
# nor verified
live
put "$T" etc/resolv.conf 0644 0:0 'nameserver 192.0.2.53'
rman 'path f 0644 0:0 abc etc/resolv.conf'
lines 'write changed f etc/resolv.conf' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'a static address: an edit' eq $? 1
check '...named' eq "$(cat "$OUT")" /etc/resolv.conf
sw_verify "$RM" > "$OUT" 2> "$ERR"
check '...sw_verify says so' eq "$(cat "$OUT")" 'switch: /etc/resolv.conf differs from the layer manifest'
put "$T" etc/toweros/host.conf 0644 0:0 'HOST_IP4="dhcp"'
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'DHCP: no edit' eq $? 0
check '...nothing printed' not test -s "$OUT"
sw_verify "$RM" > "$OUT" 2> "$ERR"
check '...sw_verify skips it' eq $? 0

t hand-edit-shadow-root-hash
live
printf '%s\n' "$SH_LAYER" > "$T/work/shadow"
rman "path f 0640 0:42 $(sha "$T/work/shadow") etc/shadow"
put "$T" etc/shadow 0640 0:42 "$SH_LIVE"
lines 'write changed f etc/shadow' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'only root s hash and date differ from the layer s: rc 0' eq $? 0
check '...nothing printed' not test -s "$OUT"
put "$T/work/b" etc/shadow 0640 0:42 'root:*::0:::::'
mkbase "$T/work/b"
put "$T" etc/shadow 0640 0:42 'root:$6$x$y:20431:0:::::'
lines 'write new f etc/shadow' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'a new etc/shadow, the base s but for root s hash: rc 0' eq $? 0
put "$T" etc/shadow 0640 0:42 "$SH_LIVE
eve:x:20431:0:::::"
lines 'write changed f etc/shadow' > "$PL"
sw_hand_edits "$PL" "$RM" "$BZ" "$T" > "$OUT" 2> "$ERR"
check 'another line added: rc 1' eq $? 1
check '...the path' eq "$(cat "$OUT")" /etc/shadow

t apply-writes
live
put "$S" etc/new 0600 5:6 new
put "$S" etc/conf.d/x 0640 0:0 x1
mkdir -p "$S/etc/cd" && chmod 0700 "$S/etc/cd"
ln -s /etc/b "$S/etc/lnk"
mkdir -p "$S/etc/nd" && chown 0:7 "$S/etc/nd" && chmod 2750 "$S/etc/nd"
put "$S" 'etc/nd/with space' 0644 0:0 s
mkdir -p "$S/etc/runlevels/default" && ln -s /etc/init.d/foo "$S/etc/runlevels/default/foo"
ln -s -- -dash "$S/etc/dash"
put "$T" etc/conf.d/x 0644 0:0 x0
mkdir -p "$T/etc/cd" "$T/etc/runlevels/default" "$T/work/adir"
ln -s "$T/work/adir" "$T/etc/lnk"
stage_man "path f 0600 5:6 $(sha "$S/etc/new") etc/new" "path f 0640 0:0 $(sha "$S/etc/conf.d/x") etc/conf.d/x" \
	'path d 0700 0:0 - etc/cd' 'path l 0777 0:0 /etc/b etc/lnk' 'path d 2750 0:7 - etc/nd' \
	"path f 0644 0:0 $(sha "$S/etc/nd/with space") etc/nd/with space" \
	'path l 0777 0:0 -dash etc/dash' 'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo'
lines 'module m' 'write new f etc/new' 'write changed f etc/conf.d/x' 'write changed d etc/cd' \
	'write changed l etc/lnk' 'write new d etc/nd' 'write new f etc/nd/with space' 'write new l etc/dash' \
	'write new l etc/runlevels/default/foo' 'start foo' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'nothing on stderr' not test -s "$ERR" || cat "$ERR"
for p in etc/new etc/conf.d/x etc/cd etc/lnk etc/nd 'etc/nd/with space' etc/dash etc/runlevels/default/foo; do
	check "/$p: STAGE's type, mode and owner" eq "$(stat -c '%F %a %u:%g' "$T/$p")" "$(stat -c '%F %a %u:%g' "$S/$p")"
done
check 'the new file s bytes' cmp -s "$S/etc/new" "$T/etc/new"
check 'the changed file s bytes' cmp -s "$S/etc/conf.d/x" "$T/etc/conf.d/x"
check 'the new link s target' eq "$(readlink "$T/etc/runlevels/default/foo")" /etc/init.d/foo
check 'a target that starts with -' eq "$(readlink "$T/etc/dash")" -dash
check 'a link to a directory is replaced, not moved into' eq "$(readlink "$T/etc/lnk")" /etc/b
check '...the directory untouched' eq "$(ls -A "$T/work/adir")" ''
check 'no tmp left' notmp
check 'layer.manifest is STAGE s' cmp -s "$S/etc/toweros/layer.manifest" "$T/etc/toweros/layer.manifest"
check 'logged' logged 'toweros-switch: '
sw_apply "$PL" "$S" "$NM" > "$OUT" 2> "$ERR"
check 'usage: rc 2' eq $? 2

t apply-order
live
put "$S" etc/conf.d/x 0644 0:0 x
mkdir -p "$S/etc/runlevels/default" "$T/etc/runlevels/default" && ln -s /etc/init.d/foo "$S/etc/runlevels/default/foo"
stage_man "path f 0644 0:0 $(sha "$S/etc/conf.d/x") etc/conf.d/x" \
	'path l 0777 0:0 /etc/init.d/foo etc/runlevels/default/foo'
mkdir -p "$T/etc/conf.d"
lines 'write new f etc/conf.d/x' 'write new l etc/runlevels/default/foo' > "$PL"
passthru mv
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the config, then the runlevel link, then layer.manifest, each renamed into place' in_order \
	'^mv -fT .*/etc/conf\.d/\.tower-switch\.tmp .*/etc/conf\.d/x$' \
	'^mv -fT .*/etc/runlevels/default/\.tower-switch\.tmp .*/etc/runlevels/default/foo$' \
	'^mv -fT .*/etc/toweros/layer\.manifest\.tower-switch\.tmp .*/etc/toweros/layer\.manifest$'

t apply-state-path-kept
live
printf 'nvme/sys/samba /var/lib/samba\n' >> "$T/usr/share/toweros/state-mounts"
printf 'nvme/sys/samba %s/var/lib/samba zfs rw 0 0\n' "$T" > "$TW_PROC/self/mounts"
mkdir -p "$T/var/lib/samba"
put "$S" var/lib/samba/smb.conf 0644 0:0 new
put "$S" etc/x 0644 0:0 x
stage_man "path f 0644 0:0 $(sha "$S/var/lib/samba/smb.conf") var/lib/samba/smb.conf" \
	"path f 0644 0:0 $(sha "$S/etc/x") etc/x"
lines 'write new f var/lib/samba/smb.conf' 'write new f etc/x' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the line, once' eq "$(cat "$OUT")" "switch: /var/lib/samba/smb.conf is the state dataset's: kept"
check 'not written' not test -e "$T/var/lib/samba/smb.conf"
check 'the next path written' cmp -s "$S/etc/x" "$T/etc/x"
check 'layer.manifest written' cmp -s "$S/etc/toweros/layer.manifest" "$T/etc/toweros/layer.manifest"

t apply-shadow-keeps-root-hash
live
put "$S" etc/shadow 0640 0:42 "$SH_LAYER"
put "$T" etc/shadow 0640 0:42 'root:$6$s.l/t&h$/a.sh:20431:0:::::'
stage_man "path f 0640 0:42 $(sha "$S/etc/shadow") etc/shadow"
lines 'write changed f etc/shadow' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'root keeps its live fields 2 and 3; the rest is STAGE s' eq "$(cat "$T/etc/shadow")" "$SH_LIVE"
check '0640 0:42' eq "$(stat -c '%a %u:%g' "$T/etc/shadow")" '640 0:42'
check 'no tmp left' notmp
# the layer's root line is not root:*:: (the first samba account added live: a new etc/shadow): held exactly to
# NEWMAN's record of STAGE's file all the same
for k in new changed; do
	live
	put "$S" etc/shadow 0640 0:42 'root:!:19000:0:::::
smb:!:20000:0:99999:7:::'
	[ "$k" = new ] || put "$T" etc/shadow 0640 0:42 'root:$6$x$y:20431:0:::::'
	[ "$k" = changed ] || put "$T" etc/shadow 0640 0:42 'root:$6$x$y:20431:0:::::
eve:!:1:0:::::'
	stage_man "path f 0640 0:42 $(sha "$S/etc/shadow") etc/shadow"
	lines "write $k f etc/shadow" > "$PL"
	sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
	check "write $k, the layer s root not locked: rc 0" eq $? 0
	check '...nothing on stderr' not test -s "$ERR"
	check '...root keeps its live fields 2 and 3; the rest is STAGE s' eq "$(cat "$T/etc/shadow")" \
		"$(lines 'root:$6$x$y:20431:0:::::' 'smb:!:20000:0:99999:7:::')"
	check '...layer.manifest is STAGE s' cmp -s "$S/etc/toweros/layer.manifest" "$T/etc/toweros/layer.manifest"
done
live
put "$S" etc/shadow 0640 0:42 "$SH_LAYER"
put "$T" etc/shadow 0640 0:42 "$SH_LIVE"
put "$T/work" other 0640 0:42 "$SH_LAYER
eve:!:1:0:::::"
stage_man "path f 0640 0:42 $(sha "$T/work/other") etc/shadow"
lines 'write changed f etc/shadow' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'a shadow that does not hold to NEWMAN s record: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot write /etc/shadow' "$ERR"
check '...layer.manifest unchanged' eq "$(cat "$T/etc/toweros/layer.manifest")" old

t apply-fails-stops
live
put "$T" etc/a 0644 0:0 'a file'
put "$S" etc/first 0644 0:0 first
put "$S" etc/a/x 0644 0:0 x
put "$S" etc/later 0644 0:0 later
stage_man "path f 0644 0:0 $(sha "$S/etc/first") etc/first" "path f 0644 0:0 $(sha "$S/etc/a/x") etc/a/x" \
	"path f 0644 0:0 $(sha "$S/etc/later") etc/later"
lines 'write new f etc/first' 'write new f etc/a/x' 'write new f etc/later' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'a target whose parent is a file: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot write /etc/a/x' "$ERR"
check '...the path before it written' cmp -s "$S/etc/first" "$T/etc/first"
check '...the later path untouched' not test -e "$T/etc/later"
check '...layer.manifest unchanged' eq "$(cat "$T/etc/toweros/layer.manifest")" old
check '...no tmp left' notmp
live
put "$S" etc/x 0644 0:0 x
stage_man "path f 0600 0:0 $(sha "$S/etc/x") etc/x"
lines 'write new f etc/x' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'a write that does not hold to NEWMAN s record: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot write /etc/x' "$ERR"
check '...layer.manifest unchanged' eq "$(cat "$T/etc/toweros/layer.manifest")" old
# the tmp is copied, then mv -T refuses the directory LIVE has there: the tmp goes
live
put "$S" etc/first 0644 0:0 first
put "$S" etc/d 0644 0:0 d
put "$S" etc/later 0644 0:0 later
mkdir -p "$T/etc/d"
stage_man "path f 0644 0:0 $(sha "$S/etc/first") etc/first" "path f 0644 0:0 $(sha "$S/etc/d") etc/d" \
	"path f 0644 0:0 $(sha "$S/etc/later") etc/later"
lines 'write new f etc/first' 'write new f etc/d' 'write new f etc/later' > "$PL"
passthru cp
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'LIVE has a directory there: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot write /etc/d' "$ERR"
check '...the tmp was made' called "cp -p $S/etc/d $T/etc/.tower-switch.tmp"
check '...and is gone' notmp
check '...the directory left' test -d "$T/etc/d"
check '...the later path untouched' not test -e "$T/etc/later"
check '...layer.manifest unchanged' eq "$(cat "$T/etc/toweros/layer.manifest")" old
# etc/shadow: the tmp is copied, then root's live fields cannot be read
live
put "$S" etc/shadow 0640 0:42 "$SH_LAYER"
ln -s /proc/self/mem "$T/etc/shadow"
stage_man "path f 0640 0:42 $(sha "$S/etc/shadow") etc/shadow"
lines 'write changed f etc/shadow' > "$PL"
passthru cp
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'the live shadow cannot be read: rc 1' eq $? 1
check '...the line' grep -qxF 'switch: cannot write /etc/shadow' "$ERR"
check '...the tmp was made' called "cp -p $S/etc/shadow $T/etc/.tower-switch.tmp"
check '...and is gone' notmp
check '...the live shadow untouched' eq "$(readlink "$T/etc/shadow")" /proc/self/mem
# a name of NAME_MAX, 255 bytes (sw_writable passes it): its tmp's name is no longer than it
live
n=$(printf '%0255d' 0)
put "$S" "etc/$n" 0644 0:0 long
mkdir "$S/etc/l" "$T/etc/l"
ln -s /etc/x "$S/etc/l/$n"
stage_man "path f 0644 0:0 $(sha "$S/etc/$n") etc/$n" "path d 0755 0:0 - etc/l" "path l 0777 0:0 /etc/x etc/l/$n"
lines "write new f etc/$n" "write new l etc/l/$n" > "$PL"
sw_writable "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a 255-byte name: sw_writable passes' eq $? 0
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check '...and it is written: rc 0' eq $? 0
check '...the file' eq "$(cat "$T/etc/$n")" long
check '...the link' eq "$(readlink "$T/etc/l/$n")" /etc/x
check '...no tmp left' notmp
live
put "$S" etc/x 0644 0:0 x
nman "path f 0644 0:0 $(sha "$S/etc/x") etc/x"
lines 'write new f etc/x' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'STAGE has no layer.manifest: rc 2' eq $? 2
check '...nothing written' not test -e "$T/etc/x"

t apply-skel
live
mkdir -p "$T/var/lib/samba" "$T/var/log" && chmod 0750 "$T/var/lib/samba"
put "$S" usr/share/toweros/state-skel 0644 0:0 '755 0 0 /var/lib/samba
700 5 6 /var/lib/samba/private
755 0 0 /var/log'
stage_man "path f 0644 0:0 $(sha "$S/usr/share/toweros/state-skel") usr/share/toweros/state-skel"
lines 'write changed f usr/share/toweros/state-skel' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the missing skel dir, with its mode and owner' eq "$(stat -c '%a %u:%g' "$T/var/lib/samba/private")" '700 5:6'
check 'an existing one is left as it is' eq "$(stat -c %a "$T/var/lib/samba")" 750
# a skel dir it cannot make is said and is no failure (tower-state ewarns): the next one is still made
live
mkdir -p "$T/var/lib"
put "$T" var/lib/f 0644 0:0 'a file'
put "$S" usr/share/toweros/state-skel 0644 0:0 '755 0 0 /var/lib/f/sub
700 5 6 /var/lib/later'
stage_man "path f 0644 0:0 $(sha "$S/usr/share/toweros/state-skel") usr/share/toweros/state-skel"
lines 'write changed f usr/share/toweros/state-skel' > "$PL"
sw_apply "$PL" "$S" "$NM" "$T" > "$OUT" 2> "$ERR"
check 'a skel dir under a file: rc 0' eq $? 0
check '...the line' grep -qxF 'switch: cannot make /var/lib/f/sub' "$ERR"
check '...logged' logged 'toweros-switch: cannot make /var/lib/f/sub'
check '...the next skel dir made' eq "$(stat -c '%a %u:%g' "$T/var/lib/later")" '700 5:6'
check '...the writes and layer.manifest in place' cmp -s "$S/etc/toweros/layer.manifest" \
	"$T/etc/toweros/layer.manifest"

# fx_effects: sw_effects' commands as stubs. zfs list ... NAME: NAME is a line of $T/stub/zfs.ds (nvme/sys: the pools
# exist; hdd: imported), and for hdd the lines of $T/stub/zfs.hdd (zfs list -H -r -o canmount,mountpoint,mounted,
# keystatus hdd: its one dataset mounted); zfs create: logged. The services as OpenRC keeps them: started SVC… puts each
# in $TW_RUN/openrc/started/ (sshd is). rc-service SVC status: 0 when SVC is started, else 3; start: started; restart:
# each DEP of a line "SVC DEP" of $T/stub/needs stopped (OpenRC stops what needs SVC; these it does not start again);
# any verb but status fails (rc 1, and a failed start or restart leaves SVC stopped) when "SVC VERB" is a line of
# $T/stub/fail. Each call keeps its umask in $T/work/umask. hostname, sysctl and sshd: logged (sshd exits
# $T/stub/sshd.rc, default 0); sshd is the live root's usr/sbin/sshd too (sbin), the binary the init script runs.
started() { for _v; do mkdir -p "$TW_RUN/openrc/started" && : > "$TW_RUN/openrc/started/$_v"; done; }
# sbin P NAME ['BODY']: the stub NAME (BODY, as stub's) as the live root's P too, a link to it
sbin() {
	stub "$2" ${3+"$3"}
	mkdir -p "$(dirname "$T/$1")" && ln -sfn "$T/bin/$2" "$T/$1"
}
fx_effects() {
	stub hostname
	stub sysctl
	sbin usr/sbin/sshd sshd
	printf 'nvme/sys\nhdd\n' > "$T/stub/zfs.ds"
	printf 'on\t/mnt/hdd\tyes\t-\n' > "$T/stub/zfs.hdd"
	stub zfs 'case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" || exit 1; [ "$a" != hdd ] || cat "$T/stub/zfs.hdd" ;;
create) exit 0 ;;
*) exit 1 ;;
esac'
	rm -rf "$TW_RUN/openrc"
	started sshd
	: > "$T/stub/fail"
	: > "$T/stub/needs"
	stub rc-service 'umask > "$T/work/umask"
o=$TW_RUN/openrc
[ "$2" != status ] || { [ -e "$o/started/$1" ] || exit 3; exit 0; }
[ "$2" != restart ] || while read -r s d; do [ "$s" != "$1" ] || rm -f "$o/started/$d"; done < "$T/stub/needs"
if grep -qxF -- "$1 $2" "$T/stub/fail"; then
	case $2 in start | restart) rm -f "$o/started/$1" ;; esac
	exit 1
fi
case $2 in start | restart) mkdir -p "$o/started" && : > "$o/started/$1" ;; esac'
}

t effects-order-and-lines
live
fx_effects
put "$T" usr/share/toweros/state-skel 0644 0:0 '755 0 0 /var/lib/samba
700 5 6 /var/lib/samba/private
755 0 0 /var/log'
put "$T" etc/sysctl.d/90-x.conf 0644 0:0 'kernel.x = 1'
lines 'module samba' 'write new f etc/hostname' 'file etc/motd' 'hostname' 'sysctl etc/sysctl.d/90-x.conf' \
	'dataset nvme/sys/samba /var/lib/samba' 'start smartd' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the commands, in plan order' in_order "^hostname -F $T/etc/hostname\$" \
	"^sysctl -q -p $T/etc/sysctl.d/90-x.conf\$" '^zfs create nvme/sys/samba$' \
	"^mount -t zfs nvme/sys/samba $T/var/lib/samba\$" '^rc-service smartd start$' '^rc-service sshd reload$'
check 'a line each, on stdout' eq "$(cat "$OUT")" "$(lines 'switch: hostname: ok' \
	'switch: sysctl: ok' 'switch: dataset nvme/sys/samba /var/lib/samba: ok' \
	'switch: start smartd: ok' 'switch: reload sshd: ok')"
check 'the skel dir under the new mountpoint' eq "$(stat -c '%a %u:%g' "$T/var/lib/samba/private")" '700 5:6'
check '...not one outside it' not test -e "$T/var/log"
check 'logged' logged 'toweros-switch: start smartd: ok'
sw_effects "$PL" > "$OUT" 2> "$ERR"
check 'usage: rc 2' eq $? 2

t effects-restart-reload
live
fx_effects
mkdir -p "$T/etc/init.d"
printf '#!/sbin/openrc-run\nextra_started_commands="reload"\n' > "$T/etc/init.d/a"
printf '#!/sbin/openrc-run\n\textra_commands="checkconfig reload"\n' > "$T/etc/init.d/b"
printf '#!/sbin/openrc-run\nextra_commands="checkconfig"\n# reload is not offered\n' > "$T/etc/init.d/c"
printf '#!/sbin/openrc-run\nextra_started_commands="reload"\n' > "$T/etc/init.d/d"
rm "$TW_RUN/openrc/started/sshd"
started a b c
lines 'restart a' 'restart b' 'restart c' 'restart d' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'reload offered: a reload' called 'rc-service a reload'
check '...in extra_commands too' called 'rc-service b reload'
check 'none offered: a restart' called 'rc-service c restart'
check 'a stopped service: no restart' not called_like '^rc-service d re'
check '...no start' not called_like '^rc-service d start'
check 'sshd stopped: no reload' not called_like '^rc-service sshd reload'
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: reload a: ok' 'switch: reload b: ok' 'switch: restart c: ok' \
	'switch: d is stopped: it reads the change when it starts' \
	'switch: sshd is stopped: it reads the change when it starts')"

t effects-sysctl-boot-order
# every sysctl line is one action: the image's /etc/init.d/sysctl on the live files, once, in its order and with its
# skips (a vendor file of a name etc/sysctl.d/ or run/sysctl.d/ has; an etc/sysctl.d/ file of a name run/sysctl.d/ has)
live
fx_effects
for f in lib/sysctl.d/10-a.conf lib/sysctl.d/30-m.conf usr/lib/sysctl.d/00-alpine.conf usr/lib/sysctl.d/20-b.conf \
	usr/lib/sysctl.d/30-m.conf usr/lib/sysctl.d/40-r.conf etc/sysctl.d/30-m.conf etc/sysctl.d/90-toweros.conf \
	etc/sysctl.conf run/sysctl.d/40-r.conf run/sysctl.d/90-toweros.conf run/sysctl.d/99-r.conf; do
	put "$T" "$f" 0644 0:0 'kernel.x = 1'
done
mkdir -p "$T/etc/sysctl.d/d.conf" "$T/lib/sysctl.d/e.conf"
put "$T" etc/sysctl.d/README 0644 0:0 x
lines 'sysctl etc/sysctl.d/30-m.conf' 'sysctl etc/sysctl.conf' 'sysctl usr/lib/sysctl.d/20-b.conf' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'one line' eq "$(cat "$OUT")" 'switch: sysctl: ok'
check 'each file once, in the order of the boot' eq "$(grep '^sysctl' "$T/calls")" "$(lines \
	"sysctl -q -p $T/lib/sysctl.d/10-a.conf" "sysctl -q -p $T/usr/lib/sysctl.d/00-alpine.conf" \
	"sysctl -q -p $T/usr/lib/sysctl.d/20-b.conf" "sysctl -q -p $T/etc/sysctl.d/30-m.conf" \
	"sysctl -q -p $T/etc/sysctl.conf" "sysctl -q -p $T/run/sysctl.d/40-r.conf" \
	"sysctl -q -p $T/run/sysctl.d/90-toweros.conf" "sysctl -q -p $T/run/sysctl.d/99-r.conf")"
stub sysctl 'case $3 in *-alpine.conf) exit 4 ;; esac'
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a vendor file that fails: no failure (the init only warns)' eq "$(cat "$OUT")" 'switch: sysctl: ok'
check '...the rest still applied' called "sysctl -q -p $T/run/sysctl.d/99-r.conf"
stub sysctl 'case $3 in */etc/sysctl.d/30-m.conf) exit 2 ;; */etc/sysctl.conf) exit 3 ;; esac'
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'others that fail: rc 1' eq $? 1
check '...FAILED, with the sum of their rcs (the init'"'"'s eend)' eq "$(cat "$OUT")" 'switch: sysctl: FAILED (rc 5)'
check '...the rest still applied' called "sysctl -q -p $T/run/sysctl.d/99-r.conf"

t effects-start-restarts
# a start with a kind restarts its service when it runs already; a restart-full is a restart, never a reload
live
fx_effects
mkdir -p "$T/etc/init.d"
for v in a b c d e f; do printf '#!/sbin/openrc-run\nextra_started_commands="reload"\n' > "$T/etc/init.d/$v"; done
started a b d e
lines 'start a restart' 'start b restart-full' 'start c restart' 'start-hdd d restart' 'restart-full e' \
	'restart-full f' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the commands' eq "$(grep -v ' status$' "$T/calls" | grep '^rc-service')" "$(lines 'rc-service a reload' \
	'rc-service b restart' 'rc-service c start' 'rc-service d reload' 'rc-service e restart')"
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: reload a: ok' 'switch: restart b: ok' 'switch: start c: ok' \
	'switch: reload d: ok' 'switch: restart e: ok' 'switch: f is stopped: it reads the change when it starts')"

t effects-hdd-absent
live
fx_effects
echo 1 > "$T/stub/zpool.rc"
lines 'start-hdd samba' 'start-hdd nfs' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'hdd is asked for' called 'zpool list -H -o name hdd'
check 'no start' not called_like '^rc-service'
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: samba starts with the hdd pool' \
	'switch: nfs starts with the hdd pool')"
rm "$T/stub/zpool.rc"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'hdd imported: started' called 'rc-service samba start'
check '...the line' grep -qxF 'switch: start-hdd samba: ok' "$OUT"

t effects-hdd-as-import-hdd
# import-hdd starts samba and nfs only once hdd is imported and its zfs mount -R succeeded, and never under noimport:
# a start-hdd starts its service only then. zfs mount -R mounts each dataset whose canmount is on and whose mountpoint
# is neither none nor legacy, and skips one whose key is not loaded
live
fx_effects
lines 'start-hdd samba' 'start-hdd nfs' > "$PL"
# hdd's lines: canmount, mountpoint, mounted, keystatus
for v in 'on	/mnt/hdd/media	no	-' 'on	/mnt/hdd	no	available'; do
	printf 'on\t/mnt/hdd\tyes\t-\n%s\n' "$v" > "$T/stub/zfs.hdd"
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "a dataset not mounted ($v): rc 0" eq $? 0
	check '...its datasets asked for' called 'zfs list -H -r -o canmount,mountpoint,mounted,keystatus hdd'
	check '...no start' not called_like '^rc-service'
	check '...the lines' eq "$(cat "$OUT")" "$(lines 'switch: samba starts with the hdd pool' \
		'switch: nfs starts with the hdd pool')"
done
printf 'on\t/mnt/hdd\tyes\t-\nnoauto\t/mnt/hdd/a\tno\t-\non\tlegacy\tno\t-\non\tnone\tno\t-\n-\t-\t-\t-\n%s\n' \
	'on	/mnt/hdd/vault	no	unavailable' > "$T/stub/zfs.hdd"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'what zfs mount -R leaves unmounted (noauto, legacy, none, a volume, a key not loaded): started' \
	eq "$(grep '^rc-service' "$T/calls" | grep -v ' status$')" "$(lines 'rc-service samba start' 'rc-service nfs start')"
stub zfs 'case $1 in list) exit 1 ;; esac'
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'its datasets not listed: no start' not called_like '^rc-service'
fx_effects
touch "$TW_RUN/toweros.noimport"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'noimport: no start' not called_like '^rc-service'
check '...the lines: import-hdd starts nothing under noimport, so the operator does' eq "$(cat "$OUT")" \
	"$(lines 'switch: samba is not started (hdd is not imported and mounted): rc-service samba start once hdd is imported and mounted' \
		'switch: nfs is not started (hdd is not imported and mounted): rc-service nfs start once hdd is imported and mounted')"

t effects-hdd-import-ran
# import-hdd runs once, at boot (zfs-import-hdd in OpenRC's started/): once it ran, nothing starts an hdd service the
# switch leaves alone, and the line says what the operator does; before it ran, import-hdd starts it (the line above)
live
fx_effects
lines 'start-hdd samba' 'start-hdd nfs' > "$PL"
started zfs-import-hdd
for v in absent unmounted; do
	case $v in
	absent) echo 1 > "$T/stub/zpool.rc" ;;
	*) rm -f "$T/stub/zpool.rc" && printf 'on\t/mnt/hdd\tyes\t-\non\t/mnt/hdd/media\tno\t-\n' > "$T/stub/zfs.hdd" ;;
	esac
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "hdd $v: rc 0" eq $? 0
	check '...no start' not called_like '^rc-service [a-z]* start'
	check '...the lines' eq "$(cat "$OUT")" \
		"$(lines 'switch: samba is not started (hdd is not imported and mounted): rc-service samba start once hdd is imported and mounted' \
			'switch: nfs is not started (hdd is not imported and mounted): rc-service nfs start once hdd is imported and mounted')"
done
rm -f "$TW_RUN/openrc/started/zfs-import-hdd"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'import-hdd still to run: it starts them' eq "$(cat "$OUT")" "$(lines 'switch: samba starts with the hdd pool' \
	'switch: nfs starts with the hdd pool')"

t effects-failure-continues
live
fx_effects
printf 'smartd start\n' > "$T/stub/fail"
lines 'start smartd' 'start foo' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 1' eq $? 1
check 'FAILED (rc 1), then the later actions' eq "$(cat "$OUT")" "$(lines 'switch: start smartd: FAILED (rc 1)' \
	'switch: start foo: ok' 'switch: reload sshd: ok')"
check '...run' called 'rc-service foo start'

t effects-sshd-failed
# sshd refusing the change (its reload, and its restart, run sshd -t first and keep the running one): FAILED, the rest
# runs, rc 4: the switch is not kept (the next boot's sshd would refuse it too); a dataset's failure wins, rc 3
live
fx_effects
printf 'sshd reload\n' > "$T/stub/fail"
lines 'start foo' 'reload sshd' 'restart bar' > "$PL"
started bar
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 4' eq $? 4
check 'FAILED, and the later actions run' eq "$(cat "$OUT")" "$(lines 'switch: start foo: ok' \
	'switch: reload sshd: FAILED (rc 1)' 'switch: restart bar: ok')"
live
fx_effects
started sshd
printf 'sshd start\n' > "$T/stub/fail"
lines 'start sshd' > "$PL"
rm -f "$TW_RUN/openrc/started/sshd"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a start of sshd that fails: rc 4' eq $? 4
live
fx_effects
printf 'sshd start\n' > "$T/stub/fail"
printf 'bar sshd\n' > "$T/stub/needs"
started bar
lines 'restart bar' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'sshd stopped by a restart, its start again failed: rc 4' eq $? 4
check '...the line' grep -qxF 'switch: start sshd (stopped by a restart): FAILED (rc 1)' "$OUT"
live
fx_effects
printf 'foo start\n' > "$T/stub/fail"
lines 'start foo' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'another service failed, sshd reloaded: rc 1 as before' eq $? 1
live
fx_effects
printf 'sshd reload\n' > "$T/stub/fail"
stub zfs 'case $1 in list) for a; do :; done; [ "$a" = nvme/sys ] ;; *) exit 5 ;; esac'
lines 'dataset nvme/sys/foo /var/lib/foo' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a dataset failed too: rc 3' eq $? 3

t effects-sshd-reload-stops
# the reload succeeds, but sshd does not run after it (it re-executes itself on the HUP and exits when it cannot bind
# what the new config names, which sshd -t does not test): FAILED, rc 4, as a failed reload; looked at 4 times, in naps
# of 0.5 s, the last look deciding (2 s after the reload: nothing starts an sshd that exited)
for n in 1 3 4; do
	live
	fx_effects
	# sshd's status: started until the reload, then for n - 1 more of its status calls, then crashed (OpenRC's rc 32)
	stub rc-service "o=\$TW_RUN/openrc
if [ \"\$1 \$2\" = 'sshd status' ]; then
	[ -e '$T/work/reloaded' ] || exit 0
	k=\$((\$(cat '$T/work/nst' 2> /dev/null || echo 0) + 1)); echo \$k > '$T/work/nst'
	[ \$k -lt $n ] || exit 32
	exit 0
fi
[ \"\$1 \$2\" != 'sshd reload' ] || : > '$T/work/reloaded'
exit 0"
	lines 'reload sshd' 'start foo' > "$PL"
	rm -f "$T/work/nst" "$T/work/reloaded"
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "stopped at its check $n: rc 4" eq $? 4
	check '...FAILED, and the later actions run' eq "$(cat "$OUT")" "$(lines \
		'switch: reload sshd: FAILED (sshd does not run after it: rc 32)' 'switch: start foo: ok')"
	check '...looked at four times all the same' eq "$(grep -c '^sleep 0\.5$' "$T/calls")" 4
	check '...after the reload' in_order '^rc-service sshd reload$' '^sleep 0\.5$' '^rc-service sshd status$'
done
# sshd's status crashed at one look but the last (a restart's pidfile gap: /run/sshd.pid is gone for a few ms while
# sshd re-executes itself, and OpenRC says crashed, rc 32; a slow restart on a loaded host): no verdict, ok
for n in 1 2 3; do
	live
	fx_effects
	stub rc-service "if [ \"\$1 \$2\" = 'sshd status' ]; then
	[ -e '$T/work/reloaded' ] || exit 0
	k=\$((\$(cat '$T/work/nst' 2> /dev/null || echo 0) + 1)); echo \$k > '$T/work/nst'
	[ \$k -ne $n ] || exit 32
	exit 0
fi
[ \"\$1 \$2\" != 'sshd reload' ] || : > '$T/work/reloaded'
exit 0"
	lines 'reload sshd' > "$PL"
	rm -f "$T/work/nst" "$T/work/reloaded"
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "crashed at look $n only: rc 0" eq $? 0
	check '...ok' eq "$(cat "$OUT")" 'switch: reload sshd: ok'
	check '...looked at four times' eq "$(grep -c '^sleep 0\.5$' "$T/calls")" 4
done
live
fx_effects
lines 'reload sshd' > "$PL"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'running through it: rc 0' eq $? 0
check '...ok' eq "$(cat "$OUT")" 'switch: reload sshd: ok'
check '...looked at four times, 2 s' eq "$(grep -c '^sleep 0\.5$' "$T/calls")" 4
printf 'sshd reload\n' > "$T/stub/fail"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a reload that fails: not looked at after it' not called 'sleep 0.5'

t effects-sshd-stopped
# sshd stopped: no reload, but the test its start runs first, the image's init script's checkconfig (start_pre), here
# without its host key generation: a config it refuses fails as a reload does, rc 4, the rest run; one it takes is read
# when sshd starts. With no conf.d of sshd: LIVE's usr/sbin/sshd -t, -f the live root's sshd_config (another root than
# /: sshd reads /etc/ssh/sshd_config by default)
live
fx_effects
stub ssh-keygen
rm "$TW_RUN/openrc/started/sshd"
lines 'start foo' 'reload sshd' 'start bar' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check "the live root's sshd -t on its sshd_config" called "sshd -t -f $T/etc/ssh/sshd_config"
check 'no reload' not called 'rc-service sshd reload'
check 'no start' not called 'rc-service sshd start'
check 'no key made' not called_like '^ssh-keygen'
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: start foo: ok' \
	'switch: sshd is stopped: it reads the change when it starts' 'switch: start bar: ok')"
echo 255 > "$T/stub/sshd.rc"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a config sshd -t refuses: rc 4' eq $? 4
check '...FAILED, and the later actions run' eq "$(cat "$OUT")" "$(lines 'switch: start foo: ok' \
	'switch: sshd -t (sshd is stopped): FAILED (rc 255)' 'switch: start bar: ok')"
check '...logged' logged 'toweros-switch: sshd -t (sshd is stopped): FAILED (rc 255)'
check '...still no start' not called 'rc-service sshd start'

t effects-sshd-stopped-keygen
# sshd stopped: its start's host key generation, mirrored without the write. With key_types_to_generate, rsa_bit_size
# or ecdsa_bit_size set, the init runs ssh-keygen -t TYPE for each listed type (dsa ecdsa ed25519 rsa when none is)
# whose key file is missing, which may fail (the image's refuses dsa): a missing one fails the test (rc 4, no sshd -t).
# With none set, ssh-keygen -A makes what is missing (not mirrored); sshd_disable_keygen yes skips it all
live
fx_effects
stub ssh-keygen
rm "$TW_RUN/openrc/started/sshd"
lines 'reload sshd' > "$PL"
mkdir -p "$T/etc/ssh"
for k in ecdsa ed25519 rsa; do echo k > "$T/etc/ssh/ssh_host_${k}_key"; done
for v in 'rsa_bit_size=4096' 'ecdsa_bit_size=384' 'key_types_to_generate="ed25519 dsa"' 'SSHD_DISABLE_KEYGEN=no rsa_bit_size=4096'; do
	put "$T" etc/conf.d/sshd 0644 0:0 "$v"
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "$v, no dsa key: rc 4" eq $? 4
	check '...said' eq "$(cat "$ERR")" \
		"switch: sshd's start would make its dsa host key (key_types_to_generate, rsa_bit_size or ecdsa_bit_size set): $T/etc/ssh/ssh_host_dsa_key is missing"
	check '...FAILED' eq "$(cat "$OUT")" 'switch: sshd -t (sshd is stopped): FAILED (rc 1)'
	check '...no sshd -t' not called_like '^sshd'
	check '...no key made' not called_like '^ssh-keygen'
done
for v in '' 'key_types_to_generate="ed25519 rsa"' 'rsa_bit_size=4096 sshd_disable_keygen=yes' \
	'rsa_bit_size=4096 SSHD_DISABLE_KEYGEN=TRUE'; do
	put "$T" etc/conf.d/sshd 0644 0:0 "$v"
	: > "$T/calls"
	sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
	check "${v:-none set}: rc 0" eq $? 0
	check '...sshd -t' called "sshd -t -f $T/etc/ssh/sshd_config"
	check '...no key made' not called_like '^ssh-keygen'
done
put "$T" etc/conf.d/sshd 0644 0:0 'key_types_to_generate=ed25519'
rm "$T/etc/ssh/ssh_host_ed25519_key"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a listed type ssh-keygen makes, its key missing: rc 4 too (the start would write it)' eq $? 4
check '...said' grep -q 'its ed25519 host key .*ssh_host_ed25519_key is missing' "$ERR"
rm -r "$T/etc/ssh" "$T/etc/conf.d/sshd"
# the caller's environment unread: the names the config sets are unset first
: > "$T/calls"
rsa_bit_size=4096 key_types_to_generate=dsa sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check "the caller's rsa_bit_size, key_types_to_generate unread: rc 0" eq $? 0

t effects-sshd-stopped-as-the-init
# the test reads what the init script reads at sshd's next start, as openrc-run.sh sources it: etc/rc.conf, then
# etc/rc.conf.d/*.conf, then etc/conf.d/sshd.RUNLEVEL (the runlevel whose etc/runlevels/ holds sshd: the boot starts it
# there) or else etc/conf.d/sshd; never the caller's environment (OpenRC's own is filtered). Then the init's choices:
# command_args (else SSHD_OPTS), -o PidFile= for a pidfile other than /run/sshd.pid (SSHD_PIDFILE), -f for a cfgfile
# other than /etc/ssh/sshd_config (cfgfile, else SSHD_CONFIG, else SSHD_CONFDIR/sshd_config), the binary SSHD_BINARY,
# else sshd.krb5 or sshd.pam when present and the config asks for Kerberos or GSSAPI, or for PAM (update_command)
# sshdt: the effect with sshd stopped, rc in $rc
sshdt() { lines 'reload sshd' > "$PL" && sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"; rc=$?; }
live
fx_effects
rm "$TW_RUN/openrc/started/sshd"
put "$T" etc/conf.d/sshd 0644 0:0 'command_args="-o LogLevel=QUIET"
cfgfile=/etc/ssh/alt_config'
SSHD_OPTS=-6 SSHD_BINARY=/nowhere command_args=-x cfgfile=/x sshdt
check 'conf.d/sshd: rc 0' eq "$rc" 0
check '...its command_args and its cfgfile, given by -f (the caller'"'"'s environment unread)' \
	called "sshd -t -o LogLevel=QUIET -f $T/etc/ssh/alt_config"
put "$T" etc/conf.d/sshd 0644 0:0 'SSHD_OPTS="-4"
SSHD_CONFDIR=/etc/ssh2
SSHD_PIDFILE=/run/s.pid'
: > "$T/calls"
sshdt
check 'SSHD_OPTS, SSHD_CONFDIR and SSHD_PIDFILE' called "sshd -t -4 -o PidFile=/run/s.pid -f $T/etc/ssh2/sshd_config"
put "$T" etc/conf.d/sshd 0644 0:0 'SSHD_CONFIG=/etc/ssh/c'
put "$T" etc/rc.conf 0644 0:0 'SSHD_OPTS="-q"'
: > "$T/calls"
sshdt
check 'etc/rc.conf, overlaid by conf.d/sshd: SSHD_CONFIG' called "sshd -t -q -f $T/etc/ssh/c"
put "$T" etc/rc.conf.d/50-x.conf 0644 0:0 'SSHD_OPTS="-e"'
: > "$T/calls"
sshdt
check 'etc/rc.conf.d/*.conf after etc/rc.conf' called "sshd -t -e -f $T/etc/ssh/c"
rm -rf "$T/etc/rc.conf" "$T/etc/rc.conf.d"
put "$T" etc/conf.d/sshd.boot 0644 0:0 'command_args="-o X=boot"'
put "$T" etc/conf.d/sshd.default 0644 0:0 'command_args="-o X=default"'
: > "$T/calls"
sshdt
check 'in no runlevel: conf.d/sshd.default, the running host s, instead of conf.d/sshd' \
	called "sshd -t -o X=default -f $T/etc/ssh/sshd_config"
mkdir -p "$T/etc/runlevels/boot"
ln -s /etc/init.d/sshd "$T/etc/runlevels/boot/sshd"
: > "$T/calls"
sshdt
check 'in boot: conf.d/sshd.boot' called "sshd -t -o X=boot -f $T/etc/ssh/sshd_config"
rm "$T/etc/conf.d/sshd.boot"
: > "$T/calls"
sshdt
check '...none: conf.d/sshd' called "sshd -t -f $T/etc/ssh/c"
rm -f "$T/etc/conf.d/sshd"*
sbin usr/local/sbin/sshd2 sshd2
put "$T" etc/conf.d/sshd 0644 0:0 'SSHD_BINARY=/usr/local/sbin/sshd2'
: > "$T/calls"
sshdt
check 'SSHD_BINARY' called "sshd2 -t -f $T/etc/ssh/sshd_config"
check '...not sshd' not called_like '^sshd '
rm "$T/etc/conf.d/sshd"
sbin usr/sbin/sshd.pam sshd.pam '[ "$1 $2 $3" != "-f '"$T"'/etc/ssh/sshd_config -G" ] || echo "usepam yes"'
: > "$T/calls"
sshdt
check 'sshd.pam there, the config asks for PAM: sshd.pam' called "sshd.pam -t -f $T/etc/ssh/sshd_config"
sbin usr/sbin/sshd.pam sshd.pam
: > "$T/calls"
sshdt
check '...it does not: sshd' called "sshd -t -f $T/etc/ssh/sshd_config"
sbin usr/sbin/sshd.pam sshd.pam '[ "$1 $2 $3" != "-f '"$T"'/etc/ssh/sshd_config -G" ] || echo "usepam yes"'
sbin usr/sbin/sshd.krb5 sshd.krb5 '[ "$1 $2 $3" != "-f '"$T"'/etc/ssh/sshd_config -G" ] || echo "gssapiauthentication yes"'
: > "$T/calls"
sshdt
check 'sshd.krb5 there, the config asks for GSSAPI: sshd.krb5, before sshd.pam' \
	called "sshd.krb5 -t -f $T/etc/ssh/sshd_config"
sbin usr/sbin/sshd.krb5 sshd.krb5 '[ "$1 $2 $3" != "-f '"$T"'/etc/ssh/sshd_config -G" ] || echo "kerberosauthentication yes"'
: > "$T/calls"
sshdt
check '...or for Kerberos' called "sshd.krb5 -t -f $T/etc/ssh/sshd_config"
sbin usr/sbin/sshd.krb5 sshd.krb5
: > "$T/calls"
sshdt
check '...nor for Kerberos: sshd.pam, as the config asks for PAM' called "sshd.pam -t -f $T/etc/ssh/sshd_config"
rm "$T/usr/sbin/sshd.pam" "$T/usr/sbin/sshd.krb5"
put "$T" etc/conf.d/sshd 0644 0:0 'command_args="-o X=y'
: > "$T/calls"
sshdt
check 'a conf.d/sshd that does not parse: rc 4' eq "$rc" 4
check '...no sshd -t' not called_like '^sshd '
check '...FAILED' grep -q '^switch: sshd -t (sshd is stopped): FAILED (rc [1-9][0-9]*)$' "$OUT"
# a config whose last command fails (openrc-run.sh's sourcex exits 1 then: sshd does not start)
put "$T" etc/conf.d/sshd 0644 0:0 '[ -n "" ] && x=1'
: > "$T/calls"
sshdt
check 'a conf.d/sshd whose last command fails: rc 4' eq "$rc" 4
check '...no sshd -t' not called_like '^sshd '
check '...FAILED (rc 1)' eq "$(cat "$OUT")" 'switch: sshd -t (sshd is stopped): FAILED (rc 1)'
# OpenRC's shell helpers first, as openrc-run.sh sources them before the config: LIVE's functions.sh (yesno; here a
# made-up one that also says when it was read), then rc-functions.sh; a config that uses one passes as under the init
put "$T" usr/libexec/rc/sh/functions.sh 0644 0:0 'yesno() { case $1 in [Yy][Ee][Ss]) return 0 ;; esac; return 1; }
echo functions.sh "$RC_LIBEXECDIR" >> "$T/calls"'
put "$T" usr/libexec/rc/sh/rc-functions.sh 0644 0:0 'echo rc-functions.sh >> "$T/calls"'
put "$T" etc/rc.conf 0644 0:0 'echo rc.conf >> "$T/calls"'
put "$T" etc/conf.d/sshd 0644 0:0 'yesno yes && command_args="-o X=yes"'
: > "$T/calls"
sshdt
check 'a conf.d/sshd that calls yesno: rc 0' eq "$rc" 0
check '...its command_args' called "sshd -t -o X=yes -f $T/etc/ssh/sshd_config"
check '...functions.sh, rc-functions.sh, then the config, RC_LIBEXECDIR set' \
	in_order '^functions\.sh /usr/libexec/rc$' '^rc-functions\.sh$' '^rc\.conf$' '^sshd -t'
rm "$T/etc/rc.conf"
# the test's own names: a config may set l, r, f (plain names) without moving what is tested, as under the init (its
# own are _-prefixed)
put "$T" etc/conf.d/sshd 0644 0:0 'l=/elsewhere r=boot f=/x'
: > "$T/calls"
sshdt
check 'a conf.d/sshd that sets l, r and f: rc 0' eq "$rc" 0
check '...the same LIVE' called "sshd -t -f $T/etc/ssh/sshd_config"
rm -r "$T/usr/libexec/rc" "$T/etc/conf.d/sshd"

t effects-umask
# the services the effects start run with umask 022, as at boot (OpenRC passes the caller's on)
live
fx_effects
lines 'start foo' > "$PL"
(umask 077 && sw_effects "$PL" "$T" > "$OUT" 2> "$ERR")
check 'rc 0' eq $? 0
check 'umask 022' eq "$(cat "$T/work/umask")" 0022

t effects-stopped-by-restart
# a service started before the effects and stopped after them (OpenRC stops what needs a restarted service, and does
# not start it again when that one fails to start) is started again, said; one OpenRC is still starting is waited for
live
fx_effects
: > "$T/calls"
started a b c d
printf 'a b\na c\n' > "$T/stub/needs"
lines 'restart a' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: restart a: ok' 'switch: start b (stopped by a restart): ok' \
	'switch: start c (stopped by a restart): ok')"
check '...after a wait for OpenRC s own starts' in_order '^rc-service a restart$' '^sleep 1$' '^rc-service b start$'
check 'd untouched' not called_like '^rc-service d start'
fx_effects
: > "$T/calls"
started a b
printf 'a b\n' > "$T/stub/needs"
printf 'a restart\na start\nb start\n' > "$T/stub/fail"
lines 'restart a' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a start that fails: rc 1' eq $? 1
check '...FAILED' eq "$(cat "$OUT")" "$(lines 'switch: restart a: FAILED (rc 1)' \
	'switch: start a (stopped by a restart): FAILED (rc 1)' 'switch: start b (stopped by a restart): FAILED (rc 1)')"
# OpenRC starts b again by itself, in the background: b is starting for three naps, then started
fx_effects
: > "$T/calls"
started a b
printf 'a b\n' > "$T/stub/needs"
stub rc-service 'o=$TW_RUN/openrc
[ "$2" != status ] || { [ -e "$o/started/$1" ] || exit 3; exit 0; }
[ "$2" != restart ] || { rm -f "$o/started/b"; mkdir -p "$o/starting" && : > "$o/starting/b"; }
exit 0'
stub sleep 'n=$(($(cat "$T/work/naps" 2> /dev/null || echo 0) + 1)); echo "$n" > "$T/work/naps"
[ "$n" -ne 4 ] || mv "$TW_RUN/openrc/starting/b" "$TW_RUN/openrc/started/b"'
lines 'restart a' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'starting: rc 0' eq $? 0
check '...waited for, not started again' eq "$(cat "$OUT")" 'switch: restart a: ok'
check '...the naps' eq "$(grep '^sleep' "$T/calls" | tr '\n' ' ')" 'sleep 1 sleep 0.1 sleep 0.1 sleep 0.1 '
# a start of its own fails while OpenRC's own start of it won meanwhile: no failure
fx_effects
: > "$T/calls"
started a b
printf 'a b\n' > "$T/stub/needs"
stub rc-service 'o=$TW_RUN/openrc
[ "$2" != status ] || { [ -e "$o/started/$1" ] || exit 3; exit 0; }
[ "$2" != restart ] || rm -f "$o/started/b"
[ "$2" != start ] || { : > "$o/started/$1"; exit 1; }
exit 0'
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'started meanwhile: rc 0' eq $? 0
check '...ok' eq "$(cat "$OUT")" "$(lines 'switch: restart a: ok' 'switch: start b (stopped by a restart): ok')"
# no restart, no wait
stub sleep
fx_effects
: > "$T/calls"
started a
lines 'start foo' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'no restart: no wait for OpenRC (the naps of 0.5 s are the look at sshd after its reload)' \
	not called_like '^sleep \(1\|0\.1\)$'
# a restart that reloads (a restart line, a start's KIND on a running service) stops no dependent: no wait
fx_effects
: > "$T/calls"
mkdir -p "$T/etc/init.d"
printf '#!/sbin/openrc-run\nextra_started_commands="reload"\n' > "$T/etc/init.d/a"
printf '#!/sbin/openrc-run\nextra_commands="reload"\n' > "$T/etc/init.d/b"
started a b
lines 'restart a' 'start b restart' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'reloads: rc 0' eq $? 0
check '...the lines' eq "$(cat "$OUT")" "$(lines 'switch: reload a: ok' 'switch: reload b: ok')"
check '...no wait' not called_like '^sleep'

t effects-dataset-failed-skips-starts
# a state dataset not made: the starts after it are skipped (the plan names no module, so all of them; the switch is
# not kept, and the host reboots), the rest still runs; rc 3
live
fx_effects
started bar
stub zfs 'case $1 in list) for a; do :; done; [ "$a" = nvme/sys ] ;; *) exit 5 ;; esac'
lines 'start early' 'dataset nvme/sys/foo /var/lib/foo' 'start foo' 'start-hdd samba' 'start baz restart' \
	'restart bar' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 3' eq $? 3
check 'the lines' eq "$(cat "$OUT")" "$(lines 'switch: start early: ok' \
	'switch: dataset nvme/sys/foo /var/lib/foo: FAILED (rc 5)' \
	'switch: start foo: skipped (a state dataset was not made)' \
	'switch: start-hdd samba: skipped (a state dataset was not made)' \
	'switch: start baz: skipped (a state dataset was not made)' 'switch: restart bar: ok')"
for v in foo samba baz; do check "no start of $v" not called_like "^rc-service $v start"; done
printf 'bar restart\n' > "$T/stub/fail"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'another failure too: rc 3' eq $? 3

t effects-rearm
# with DIR and SECS the pending switch's deadline is re-armed before each action: uptime + SECS + 1, so that a slow
# effect is not cut (each rc-service here takes 100 s)
live
fx_effects
mkdir -p "$T/work/sw"
echo 1 > "$T/work/sw/deadline"
stub rc-service '[ "$2" != status ] || exit 0
cat "$T/work/sw/deadline" >> "$T/work/dls"
u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + 100)); echo "$u.00 $u.00" > "$TW_PROC/uptime"'
lines 'write new f etc/x' 'start a' 'start b' 'reload sshd' > "$PL"
sw_effects "$PL" "$T" "$T/work/sw" 420 > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'each action s deadline: its uptime + 420 + 1' eq "$(tr '\n' ' ' < "$T/work/dls")" '481 581 681 '
check '...the last one stays' eq "$(cat "$T/work/sw/deadline")" 681
check '...at too' grep -qx '[0-2][0-9]:[0-5][0-9]:[0-5][0-9]' "$T/work/sw/at"
check '...no tmp left' eq "$(find "$T/work/sw" -mindepth 1 | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' ')" 'at deadline '
rm -rf "$T/work/sw"
: > "$T/work/dls"
sw_effects "$PL" "$T" "$T/work/sw" 420 > "$OUT" 2> "$ERR"
check 'a re-arm that fails: the effects go on' eq $? 0
check '...said' grep -qx "switch: cannot re-arm the timer of the switch in $T/work/sw" "$ERR"
check '...each action ran' eq "$(grep -c '^switch: .*: ok$' "$OUT")" 3

t effects-rearm-stopped-by-restart
# the starts after a restart, of what it stopped, are actions too: each re-armed first (OpenRC's 1 s wait between:
# 161)
live
fx_effects
mkdir -p "$T/work/sw"
echo 1 > "$T/work/sw/deadline"
started a b c
stub rc-service 'o=$TW_RUN/openrc
[ "$2" != status ] || { [ -e "$o/started/$1" ] || exit 3; exit 0; }
echo "$1 $2 $(cat "$T/work/sw/deadline")" >> "$T/work/dls"
[ "$2" != restart ] || rm -f "$o/started/b" "$o/started/c"
[ "$2" != start ] || : > "$o/started/$1"
u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + 100)); echo "$u.00 $u.00" > "$TW_PROC/uptime"'
lines 'restart a' > "$PL"
sw_effects "$PL" "$T" "$T/work/sw" 420 > "$OUT" 2> "$ERR"
check 'a restart that stops two: rc 0' eq $? 0
check '...each start re-armed first: its uptime + 420 + 1' eq "$(tr '\n' ' ' < "$T/work/dls")" \
	'a restart 481 b start 582 c start 682 '
check '...the lines' eq "$(cat "$OUT")" "$(lines 'switch: restart a: ok' 'switch: start b (stopped by a restart): ok' \
	'switch: start c (stopped by a restart): ok')"

t effects-dataset-existing
live
fx_effects
printf 'nvme/sys\nnvme/sys/samba\n' > "$T/stub/zfs.ds"
lines 'dataset nvme/sys/samba /var/lib/samba' > "$PL"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'no create' not called_like '^zfs create'
check 'the mount' called "mount -t zfs nvme/sys/samba $T/var/lib/samba"
check 'the line' eq "$(cat "$OUT")" 'switch: dataset nvme/sys/samba /var/lib/samba: ok'
printf 'nvme/sys/samba %s/var/lib/samba zfs rw 0 0\n' "$T" > "$TW_PROC/self/mounts"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'mounted there already: no mount' not called_like '^mount'
: > "$TW_PROC/self/mounts"
touch "$TW_RUN/toweros.noimport"
printf 'nvme/sys\n' > "$T/stub/zfs.ds"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'noimport: created' called 'zfs create nvme/sys/samba'
check '...not mounted' not called_like '^mount'
check '...the line says so' eq "$(cat "$OUT")" \
	'switch: dataset nvme/sys/samba /var/lib/samba: ok (noimport: not mounted)'
rm "$TW_RUN/toweros.noimport"
: > "$T/stub/zfs.ds"
: > "$T/calls"
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'no pools: rc 0' eq $? 0
check '...the line' eq "$(cat "$OUT")" 'switch: no pools: nvme/sys/samba is made by tower-init'
check '...no create' not called_like '^zfs create'
check '...no mount' not called_like '^mount'
printf 'nvme/sys\n' > "$T/stub/zfs.ds"
stub zfs 'case $1 in list) for a; do :; done; [ "$a" = nvme/sys ] ;; *) exit 5 ;; esac'
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a failed create: rc 3' eq $? 3
check '...its rc' eq "$(cat "$OUT")" 'switch: dataset nvme/sys/samba /var/lib/samba: FAILED (rc 5)'
fx_effects
printf 'nvme/sys\nnvme/sys/samba\n' > "$T/stub/zfs.ds"
printf 'nvme/sys/samba %s/var/lib/samba zfs rw 0 0\n' "$T" > "$TW_PROC/self/mounts"
mkdir -p "$T/var/lib/samba"
put "$T" var/lib/samba/f 0644 0:0 'a file'
put "$T" usr/share/toweros/state-skel 0644 0:0 '700 0 0 /var/lib/samba/f/sub'
sw_effects "$PL" "$T" > "$OUT" 2> "$ERR"
check 'a skel dir it cannot make: rc 3' eq $? 3
check '...said' grep -qxF 'switch: cannot make /var/lib/samba/f/sub' "$ERR"
check '...the action FAILED' eq "$(cat "$OUT")" 'switch: dataset nvme/sys/samba /var/lib/samba: FAILED (rc 1)'

# ================================================================ the pending switch: the next boot, confirm, the timer
SWD=$TW_RUN/toweros/switch # the state dir
LID=toweros-20261005.1     # the live generation, blessed, booted
SID=toweros-20261208.1     # the switch's generation
OID=toweros-20261002.1     # an older blessed one
TID=toweros-20261006.1     # a trial above LID
XID=toweros-20261209.1     # another switch's generation
NONCE=5e1f4a52-0c4e-4b8e-9d2a-1f3c5b7d9e0a # the switch's nonce (tower-config's, made up)
XNONCE=c3d2e1f0-a9b8-4c7d-8e6f-5a4b3c2d1e0f # another switch's
TW_SW_INSTALL=inst         # sw_confirm's writer: the stub inst, not gen_install
export TW_SW_INSTALL
NOTAPPLIED="switch: the switch to $SID did not apply: it is not kept; the host reboots into $LID at 12:34:56 (reboot \
now to return sooner)"
UNFINISHED="switch: the switch to $SID is still applying, or was cut short (tower-config status): it cannot be kept yet"
NOTKEPT="switch: not kept: the host reboots into $LID at 12:34:56 unless tower-config confirm succeeds first"
# pend: a switch to SID pending and applied, as tower-config switch leaves it, its nonce NONCE: the reboot boots LID,
# due at uptime 80 (now 60, the harness's), 12:34:56 local time; inst the default stub
pend() {
	mkdir -p "$SWD/gen" "$SWD/stage"
	echo "$SID" > "$SWD/id"
	echo "$NONCE" > "$SWD/nonce"
	echo "$LID" > "$SWD/live"
	echo "$LID" > "$SWD/from"
	echo "$TW_STICK/toweros/$B1" > "$SWD/base"
	echo 80 > "$SWD/deadline"
	echo 12:34:56 > "$SWD/at"
	echo 'write changed f etc/motd' > "$SWD/plan"
	: > "$SWD/applied"
	stub inst
	stub sync
	# the timer reads its own pid and start time here: the real one
	[ -e "$TW_PROC/self" ] || ln -s /proc/self "$TW_PROC/self"
}
confirm() { sw_confirm "$@" > "$OUT" 2> "$ERR"; rc=$?; } # confirm [ID]: rc in $rc, the lines in OUT and ERR
# bounded PID [SECS]: waits for PID, a timer run in the background, for SECS (default 5) of real time at most, its rc
# in $rc; one that still runs then (never due: its stubbed sleeps move the uptime on forever) is killed and fails the
# case, rc 137, so that a regression fails the suite at once instead of hanging it. A stubbed timer's run takes well
# under 1 s (0.4 s with 40 suites at once)
bounded() {
	_n=0
	while alive "$1" && [ "$_n" -lt "$((${2:-5} * 20))" ]; do
		"$SLEEP_BIN" 0.05
		_n=$((_n + 1))
	done
	if alive "$1"; then
		kill -KILL "$1" 2> /dev/null
		bad "the timer still ran after ${2:-5} s (real time): killed"
	fi
	wait "$1"
	rc=$?
}
# timer [NONCE [SECS]]: sw_timer on SWD with NONCE (default the switch's), bounded (SECS), rc in $rc. Run in the
# background, with the caller's stdin (fd 7 its copy: a background job's stdin is else /dev/null)
timer() {
	exec 7<&0
	sw_timer "$SWD" "${1-$NONCE}" <&7 7<&- &
	exec 7<&-
	bounded $! "${2:-5}"
}
nokept() { [ -z "$(find "$TW_RUN/toweros" -name 'switch.kept.*')" ]; } # no renamed state dir left
# mount_after_guard: mount's stub, whose remount ro logs its line only once the sysrq guard's setsid has logged its own
# (3 s of real time at most, within the timer's bound): tw_hard_reboot spawns the guard with &, first, so its line may
# come after the remount's under load; a guard spawned after the remount still logs after it, and fails the order
# checked
mount_after_guard() {
	cat > "$T/bin/mount" << EOF
#!/bin/sh
case "\$*" in
'-o remount,ro '*)
	n=0
	while ! grep -q '^setsid sh -c .*sysrq' '$T/calls' && [ \$n -lt 30 ]; do '$SLEEP_BIN' 0.1; n=\$((n + 1)); done
	;;
esac
echo "mount \$*" >> '$T/calls'
EOF
	chmod +x "$T/bin/mount"
	hash -r
}
ended() { cat "$SWD/timer-ended" 2> /dev/null; }                      # the timer's line of why it ended
# the reboot stub keeps the uptime its first call ran at in $T/work/up, and the kmsg as it was then in
# $T/work/kmsg.at-reboot
stub_reboot() {
	stub reboot '[ -e "$T/work/up" ] || cut -d" " -f1 "$TW_PROC/uptime" > "$T/work/up"
[ -e "$T/work/kmsg.at-reboot" ] || cp "$TW_KMSG" "$T/work/kmsg.at-reboot" 2> /dev/null
[ ! -e "$TW_RUN/toweros/switch/rebooting" ] || : > "$T/work/rebooting"
exit "$(cat "$T/stub/reboot.rc" 2> /dev/null || echo 0)"'
}
# stub_sleep 'BODY': an uptime-advancing sleep (the uptime moved on, never a wait: as the harness's default sleep,
# bless's sleep_hook and backstop's stub), then BODY with $n the call's number
stub_sleep() {
	stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + ${1%%.*})); echo "$u.00 $u.00" > "$TW_PROC/uptime"
n=$(($(cat "$T/work/nsleep" 2> /dev/null || echo 0) + 1)); echo "$n" > "$T/work/nsleep"
'"$1"
}
# the timer's sleeps before the reboot's, whole seconds (its wait for the sync naps 0.1 s, as many as it takes)
naps() { grep -x 'sleep [0-9]*' "$T/calls" | sed '/^sleep 420$/,$d' | tr '\n' ' '; }
# probe LOCK FILE: a stub's line that writes to FILE whether LOCK (a shell word, inserted as it is) is held: another
# open of it cannot take it
probe() { echo "if PATH=\$REALPATH flock -n $1 true; then echo free; else echo held; fi > '$2'"; }
# hold NAME [SECS]: a stub's lines, a file handshake: $T/work/NAME.at written, then a wait (real time, up to SECS,
# default 10) for $T/work/NAME.go, which release NAME writes once the test has done its part
hold() {
	echo "echo x > '$T/work/$1.at'"
	echo "i=0; while [ ! -e '$T/work/$1.go' ] && [ \$i -lt $((${2:-10} * 20)) ]; do '$SLEEP_BIN' 0.05; i=\$((i + 1)); done"
}
release() { echo x > "$T/work/$1.go"; }
# await_flock PID: waits (real time, up to 5 s) until a timer's "flock 8" is logged (it opened the lock), or PID ended
await_flock() {
	_n=0
	while ! grep -qx 'flock 8' "$T/calls" && alive "$1" && [ "$_n" -lt 100 ]; do
		"$SLEEP_BIN" 0.05
		_n=$((_n + 1))
	done
}

t next-boot-blessed
fx_entry "$LID.conf"
fx_entry "$OID.conf"
fx_entry memtest.conf 'title memtest'
check 'the newest blessed one' eq "$(sw_next_boot)" "$LID"
t next-boot-untried-trial
fx_entry "$LID.conf"
fx_entry "$TID+3.conf"
check 'a +3 above the blessed one' eq "$(sw_next_boot)" "$TID"
fx_entry "$TID+2-1.conf"
rm "$TW_STICK/loader/entries/$TID+3.conf"
check 'a trial with tries left' eq "$(sw_next_boot)" "$TID"
t next-boot-skips-bad
fx_entry "$LID.conf"
fx_entry "$TID+0-3.conf"
fx_entry "$SID+0-1.conf"
check 'the bad ones above are skipped' eq "$(sw_next_boot)" "$LID"
t next-boot-none
fx_entry "$TID+0-3.conf"
out=$(sw_next_boot)
check 'rc 1: no entry sd-boot boots' eq $? 1
check '...nothing printed' eq "$out" ''
t next-boot-default
# LoaderEntryDefault before the newest rule, as sd-boot takes it (boot §1.2): bless's pin of the fallback, with a trial
# above it that has tries left
fx_entry "$LID.conf"
fx_entry "$OID.conf"
fx_entry "$TID+2-1.conf"
fx_efivar LoaderEntryDefault "$LID.conf"
check 'the entry it names' eq "$(sw_next_boot)" "$LID"
fx_efivar LoaderEntryDefault "$OID.conf"
check '...an older one too' eq "$(sw_next_boot)" "$OID"
t next-boot-default-bad
# sd-boot's Default takes a bad entry too, and any name of the id (its ids drop the counter)
fx_entry "$LID.conf"
fx_entry "$TID+0-3.conf"
fx_efivar LoaderEntryDefault "$TID.conf"
check 'a +0 entry it names' eq "$(sw_next_boot)" "$TID"
t next-boot-default-none
# a Default that names no entry on the stick: the newest rule
fx_entry "$LID.conf"
fx_entry "$TID+2-1.conf"
fx_efivar LoaderEntryDefault "$OID.conf"
check 'no such entry: the newest rule' eq "$(sw_next_boot)" "$TID"
fx_efivar LoaderEntryDefault "$LID+3.conf"
check '...nor a counted name (no id of sd-boot has one)' eq "$(sw_next_boot)" "$TID"
t next-boot-preferred
# LoaderEntryPreferred before Default, but never a bad entry (sd-boot's check_assessment)
fx_entry "$LID.conf"
fx_entry "$OID.conf"
fx_entry "$TID+0-3.conf"
fx_efivar LoaderEntryDefault "$LID.conf"
fx_efivar LoaderEntryPreferred "$OID.conf"
check 'Preferred before Default' eq "$(sw_next_boot)" "$OID"
fx_efivar LoaderEntryPreferred "$TID.conf"
check '...a bad one passed over: Default' eq "$(sw_next_boot)" "$LID"
t next-boot-oneshot
# LoaderEntryOneShot first of all, a bad entry too
fx_entry "$LID.conf"
fx_entry "$OID.conf"
fx_entry "$TID+0-3.conf"
fx_efivar LoaderEntryDefault "$LID.conf"
fx_efivar LoaderEntryPreferred "$LID.conf"
fx_efivar LoaderEntryOneShot "$OID.conf"
check 'OneShot before Preferred and Default' eq "$(sw_next_boot)" "$OID"
fx_efivar LoaderEntryOneShot "$TID.conf"
check '...a bad one too' eq "$(sw_next_boot)" "$TID"

t pending
check 'none' not sw_pending
pend
check 'the dir' sw_pending

t timer-alive
# lib.sh's tw_switch_timer: DIR/timer names a running process by its pid and its start time (field 22 of its stat), so
# that a pid the kernel gave again since names no timer
pend
check 'no timer file: none' not tw_switch_timer
live_timer
check 'this shell, its pid and start time: it runs' tw_switch_timer
check '...DIR given' tw_switch_timer "$SWD"
echo "$$ $(($(startof $$) + 1))" > "$SWD/timer"
check 'another start time (the pid given again): none' not tw_switch_timer
echo "$$" > "$SWD/timer"
check 'a pid alone: none' not tw_switch_timer
echo "2147483646 1" > "$SWD/timer"
check 'no such process: none' not tw_switch_timer
echo "x $(startof $$)" > "$SWD/timer"
check 'no number: none' not tw_switch_timer
# a zombie: a child of a process that never waits (the subshell execs a sleep), ended
(
	sh -c 'exit 0' &
	echo $! > "$T/work/zpid"
	exec "$SLEEP_BIN" 5
) &
spid=$!
wait_for "$T/work/zpid"
z=$(cat "$T/work/zpid")
_n=0
while [ "$(cut -d' ' -f3 "/proc/$z/stat" 2> /dev/null)" != Z ] && [ "$_n" -lt 50 ]; do
	"$SLEEP_BIN" 0.1
	_n=$((_n + 1))
done
procpid "$z"
echo "$z $(startof "$z")" > "$SWD/timer"
check 'a zombie: none' not tw_switch_timer
kill "$spid" 2> /dev/null
wait "$spid" 2> /dev/null

t confirm-none
stub inst
confirm
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" 'switch: no switch is pending'
check 'logged' logged 'toweros-switch: no switch is pending'
check 'no write' not called_like '^inst'
t confirm-failed-apply
pend
: > "$SWD/failed"
live_timer
confirm
check 'rc 2' eq "$rc" 2
check 'the line, its timer alive: the reboot it comes to' eq "$(cat "$ERR")" "$NOTAPPLIED"
check 'no write' not called_like '^inst'
check '...read under the lock' called 'flock -n 8'
check 'still pending' test -e "$SWD/failed"
rm "$SWD/timer"
confirm
check 'no timer: rc 2' eq "$rc" 2
check '...no reboot promised' eq "$(cat "$ERR")" \
	"switch: the switch to $SID did not apply: it is not kept; no timer: reboot to end it"
t confirm-not-applied
# a switch still applying, or cut short (a dropped session) before its applied: never kept
pend
rm "$SWD/applied"
confirm
check 'rc 2' eq "$rc" 2
check 'the line: no reboot advised, a moment later it may be kept' eq "$(cat "$ERR")" "$UNFINISHED"
check 'no write' not called_like '^inst'
check '...read under the lock' called 'flock -n 8'
check 'still pending' test -d "$SWD"
# a confirm stalled (a Ctrl-Z) between its first read of DIR/id and its lock, while another session kept this switch
# and a newer one was made, failed or still applying: the refusal names what it read under the lock, never the newer
# switch's state as this one's
for v in failed applying; do
	t "confirm-stalled-before-lock[$v]"
	pend
	stub cat "for a; do :; done
PATH=\$REALPATH cat \"\$@\"; r=\$?
if [ \"\$a\" = '$SWD/id' ] && [ ! -e '$T/work/swapped' ]; then
	: > '$T/work/swapped'
	echo '$XID' > '$SWD/id'
	case $v in failed) : > '$SWD/failed' ;; *) rm '$SWD/applied' ;; esac
fi
exit \$r"
	live_timer
	confirm
	check 'rc 2' eq "$rc" 2
	check 'the line: the newer switch, by its id' eq "$(cat "$ERR")" "switch: the pending switch is $XID, not $SID"
	check 'no write' not called_like '^inst'
	check 'the newer switch left pending' eq "$(cat "$SWD/id")" "$XID"
done
t confirm-id
# sw_confirm ID keeps ID alone: a confirm that names another switch (the one its prompt showed) keeps nothing
pend
confirm "$XID"
check 'rc 2' eq "$rc" 2
check 'the line names both' eq "$(cat "$ERR")" "switch: the pending switch is $SID, not $XID"
check 'no write' not called_like '^inst'
check '...nor a lock' not called_like '^flock'
check 'still pending' eq "$(cat "$SWD/id")" "$SID"
confirm "$SID"
check 'its own id: kept' eq "$rc" 0
check '...the write' called "inst --replace --switch $TW_STICK/toweros/$B1 $SWD/gen $SID"
check '...the dir gone' not test -e "$SWD"
# DIR/id read again under the lock: a confirm stalled before it (a Ctrl-Z) finds, once it holds the lock, a newer switch
# made after another confirm kept its own: refused, nothing written, the newer one left pending (its timer, its dir),
# though the stick holds the stalled confirm's entry
for a in "$SID" ''; do
	t "confirm-id-changed-under-lock[${a:-no id}]"
	pend
	fx_entry "$SID+3.conf"
	stub flock "echo '$XID' > '$SWD/id'"
	confirm $a
	check 'rc 2' eq "$rc" 2
	check 'the line' eq "$(cat "$ERR")" "switch: the pending switch is $XID, not $SID"
	check 'no write' not called_like '^inst'
	check 'the newer switch left pending' eq "$(cat "$SWD/id")" "$XID"
	check '...whole: none renamed' nokept
	check 'not logged kept' not logged 'kept'
done
t confirm-nonce
# sw_confirm ID NONCE keeps that very switch: DIR/nonce read again under the lock, another (a switch of the same id
# made since, a pruned trial's id minted again) or none refuses, nothing written; its own keeps it
for v in "$XNONCE" none; do
	pend
	case $v in none) rm "$SWD/nonce" ;; *) echo "$v" > "$SWD/nonce" ;; esac
	confirm "$SID" "$NONCE"
	check "rc 2 ($v)" eq "$rc" 2
	check '...the line' eq "$(cat "$ERR")" "switch: the pending switch is $SID, another switch of that id (made since by another session)"
	check '...under the lock' called 'flock -n 8'
	check '...no write' not called_like '^inst'
	check '...still pending' test -d "$SWD"
done
pend
stub flock "echo '$XNONCE' > '$SWD/nonce'"
confirm "$SID" "$NONCE"
check 'changed under the lock: rc 2' eq "$rc" 2
check '...no write' not called_like '^inst'
pend
stub flock
confirm "$SID" "$NONCE"
check 'its own: kept' eq "$rc" 0
check '...the write' called "inst --replace --switch $TW_STICK/toweros/$B1 $SWD/gen $SID"
t confirm-dir-gone-under-lock
# a confirm that opened DIR/lock just before another confirm's rename takes it once that one is done: DIR gone, it says
# none is pending (rc 2), never "kept as the next boot's trial, but DIR stays" (rc 1)
pend
stub flock "PATH=\$REALPATH mv '$SWD' '$SWD.gone' && echo x > '$TW_STICK/loader/entries/$SID+3.conf'"
confirm "$SID"
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" 'switch: no switch is pending'
check 'no write' not called_like '^inst'
check 'none pending' not test -e "$SWD"
t confirm-ok
pend
confirm
check 'rc 0' eq "$rc" 0
check 'the write, with the switch'"'"'s base, layer and id' called \
	"inst --replace --switch $TW_STICK/toweros/$B1 $SWD/gen $SID"
check 'under the lock' in_order '^flock -n 8$' '^inst '
check 'the dir gone' not test -e "$SWD"
check '...whole: none left renamed' nokept
check 'nothing on stderr' not test -s "$ERR"
check 'logged' logged "toweros-switch: kept $SID"
t confirm-holds-the-lock
# the real flock: the write, the rename of the dir and its removal all run while the confirm holds DIR/lock
passthru flock
pend
stub inst "$(probe "'$SWD/lock'" "$T/work/at-write")"
stub mv "case \$1 in '$SWD') $(probe "'$SWD/lock'" "$T/work/at-mv") ;; esac
PATH=\$REALPATH exec mv \"\$@\""
stub rm "for a; do :; done
case \$a in '$SWD'.kept.*) $(probe '"$a/lock"' "$T/work/at-rm") ;; esac
PATH=\$REALPATH exec rm \"\$@\""
confirm
check 'rc 0' eq "$rc" 0
check 'the lock held during the write' eq "$(cat "$T/work/at-write")" held
check '...the rename' eq "$(cat "$T/work/at-mv")" held
check '...and the removal' eq "$(cat "$T/work/at-rm")" held
check 'the dir renamed whole, then removed' in_order "^mv $SWD $SWD\\.kept\\." "^rm -rf $SWD\\.kept\\."
check 'the dir gone' not test -e "$SWD"
check '...none left renamed' nokept
t confirm-install-refused-keeps-pending
pend
live_timer
fx_entry "$XID+3.conf" # another generation's trial: only the switch's own entry is a kept switch
echo 2 > "$T/stub/inst.rc"
confirm
# the reboot's id read again (sw_next_boot): the stick's one entry, that trial
notkept_x="switch: not kept: the host reboots into $XID at 12:34:56 unless tower-config confirm succeeds first"
check 'rc 2: gen_install'"'"'s' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" "$notkept_x"
check 'still pending' eq "$(cat "$SWD/id")" "$SID"
echo 1 > "$T/stub/inst.rc"
confirm
check 'a write that failed: rc 1' eq "$rc" 1
check '...the line' eq "$(cat "$ERR")" "$notkept_x"
check '...still pending' test -d "$SWD"
rm "$SWD/timer"
confirm
check 'no timer: rc 1' eq "$rc" 1
check '...no reboot promised' eq "$(cat "$ERR")" \
	'switch: not kept: no timer: reboot to end it (tower-config confirm still keeps it)'
rm "$T/stub/inst.rc"
confirm
check 'a later confirm keeps it' eq "$rc" 0
check '...the dir gone' not test -e "$SWD"
t confirm-stop-signals-ignored
# TSTP, TTIN and TTOU ignored from before the lock: a stopped confirm (a Ctrl-Z, or a background job's tty access) would
# hold DIR/lock, and the timer's reboot with it, for as long as it stays stopped. Ignored signals are inherited: the
# flock and the writer show them in their SigIgn masks (TSTP, TTIN, TTOU: 0x380000)
pend
sigign='sed -n "s/^SigIgn:[[:space:]]*//p" /proc/$$/status'
stub flock "$sigign > '$T/work/flock.sigign'"
stub inst "$sigign > '$T/work/inst.sigign'"
confirm
check 'rc 0' eq "$rc" 0
check 'the lock taken with TSTP, TTIN and TTOU ignored' \
	eq "$(($(printf '0x%s' "$(cat "$T/work/flock.sigign")") & 0x380000))" $((0x380000))
check '...the write too' eq "$(($(printf '0x%s' "$(cat "$T/work/inst.sigign")") & 0x380000))" $((0x380000))
t confirm-from-read-again
# a write that fails after its prune (gen_install --replace prunes the untried trial the reboot would have booted): the
# line names the entry sd-boot boots now (sw_next_boot), and DIR/from too (status's and the timer's lines)
pend
live_timer
fx_entry "$LID.conf"
fx_entry "$TID+3.conf"
echo "$TID" > "$SWD/from"
stub inst "PATH=\$REALPATH mv '$TW_STICK/loader/entries/$TID+3.conf' '$T/work/pruned.conf'; exit 1"
confirm
check 'rc 1' eq "$rc" 1
check 'the line names the next boot as it is now' eq "$(cat "$ERR")" "$NOTKEPT"
check '...DIR/from too' eq "$(cat "$SWD/from")" "$LID"
check 'still pending' test -d "$SWD"
t confirm-signal-after-write
# a HUP, an INT and a TERM at the end of the write, to the confirm and to the writer's sh (the writer's parent, the
# confirm's child), not to the writer: neither ends, the writer's rc passes on, and the confirm still takes the dir
# away, so that a kept switch is never left pending for the timer
pend
stub inst 'c=$(cut -d" " -f4 /proc/$PPID/stat)
for s in HUP INT TERM; do kill -s $s $PPID $c; done
exit 0'
confirm
check 'rc 0' eq "$rc" 0
check 'the dir gone' not test -e "$SWD"
check 'logged' logged "toweros-switch: kept $SID"
# SIGWRITER: the stub sigwriter's body, sw_confirm's writer as gen_install is: it traps HUP, INT, QUIT and TERM (exit
# 129, 130, 131, 143), keeps its SigIgn mask in $T/work/writer.sigign, writes the switch's entry ($SIGAT after, the
# default; before: none), then takes $SIG, sent to itself, before it can say so
SIGWRITER='trap "exit 129" HUP
trap "exit 130" INT
trap "exit 131" QUIT
trap "exit 143" TERM
sed -n "s/^SigIgn:[[:space:]]*//p" /proc/$$/status > "$T/work/writer.sigign"
[ "${SIGAT:-after}" = before ] || : > "$TW_STICK/loader/entries/'"$SID"'+3.conf"
kill -s "$SIG" $$
[ "${SIGAT:-after}" != before ] || : > "$TW_STICK/loader/entries/'"$SID"'+3.conf"
echo "gen: wrote '"$SID"'+3.conf"'
export SIG SIGAT
# wsigign N: signal number N is ignored in the writer's SigIgn mask
wsigign() { sigign writer "$1"; }
for sig in INT QUIT TERM; do
	t "confirm-writer-signalled[$sig]"
	# the writer cut short after its entry is written (a writer that does not ignore the signal there, as gen_install
	# does): the stick holds the trial, so the switch is kept, as on its rc 0
	pend
	stub sigwriter "$SIGWRITER"
	SIG=$sig SIGAT=after TW_SW_INSTALL=sigwriter
	confirm
	TW_SW_INSTALL=inst
	check 'rc 0' eq "$rc" 0
	check 'the writer was cut short: its last line never said' not grep -q 'gen: wrote' "$OUT"
	check '...its rc logged' logged "toweros-switch: the write ended rc 1[2-4][0-9], but $SID+3.conf is on the stick"
	check 'the dir gone' not test -e "$SWD"
	check '...whole: none left renamed' nokept
	check 'nothing on stderr' not test -s "$ERR"
	check 'logged' logged "toweros-switch: kept $SID"
	t "confirm-writer-signalled-before-entry[$sig]"
	# ...before its entry: not kept, the writer's rc, the switch pending
	pend
	live_timer
	stub sigwriter "$SIGWRITER"
	SIG=$sig SIGAT=before TW_SW_INSTALL=sigwriter
	confirm
	TW_SW_INSTALL=inst
	check 'its rc' eq "$rc" "$(case $sig in INT) echo 130 ;; QUIT) echo 131 ;; *) echo 143 ;; esac)"
	check '...not kept, said' eq "$(cat "$ERR")" "$NOTKEPT"
	check 'still pending' test -d "$SWD"
done
t confirm-writer-hup-ignored
# a HUP to the writer (a dropped session's, to the whole group) does not cut it, before its entry or after: the writer
# runs in a new sh started with HUP ignored, which its own trap cannot undo; INT, QUIT and TERM stay its own, and
# TSTP, TTIN and TTOU ignored (sw_confirm's)
for at in before after; do
	pend
	stub sigwriter "$SIGWRITER"
	SIG=HUP SIGAT=$at TW_SW_INSTALL=sigwriter
	confirm
	TW_SW_INSTALL=inst
	check "$at its entry: rc 0" eq "$rc" 0
	check '...the writer went on to its last line' grep -qx "gen: wrote $SID+3.conf" "$OUT"
	check '...kept: the dir gone' not test -e "$SWD"
	check '...logged' logged "toweros-switch: kept $SID"
done
# (QUIT is not read from the mask: busybox ash ignores it for itself, and a script it starts sees it ignored yet can
# trap it; confirm-writer-signalled[QUIT] shows it cancels)
check 'the writer: HUP ignored' wsigign 1
for n in 2 15; do check "...signal $n not" not wsigign "$n"; done
for n in 20 21 22; do check "...signal $n ignored" wsigign "$n"; done
t confirm-rename-fails
# kept, but the dir cannot be renamed away: rc 1, said, and a reboot promised only while the timer runs
pend
live_timer
stub mv "case \$1 in '$SWD') exit 1 ;; esac
PATH=\$REALPATH exec mv \"\$@\""
confirm
check 'rc 1' eq "$rc" 1
check 'the line: what boots next is the kept trial' eq "$(cat "$ERR")" \
	"switch: kept as the next boot's trial, but $SWD stays: the host reboots into $SID at 12:34:56"
check "...and DIR/from says so (the timer's and status's lines)" eq "$(cat "$SWD/from")" "$SID"
check '...no tmp' not test -e "$SWD/from.tmp"
echo "$LID" > "$SWD/from"
rm "$SWD/timer"
confirm
check 'no timer: rc 1' eq "$rc" 1
check '...no reboot promised' eq "$(cat "$ERR")" \
	"switch: kept as the next boot's trial, but $SWD stays: no timer: reboot to end it"
check '...DIR/from all the same' eq "$(cat "$SWD/from")" "$SID"
t confirm-already-installed
# a confirm of a switch whose entry an earlier confirm wrote before it was cut short: gen_install refuses, already
# installed, and the stick holds the trial: kept
pend
fx_entry "$SID+3.conf"
stub inst "echo 'gen: already installed: $SID+3.conf' >&2; exit 2"
confirm
check 'rc 0' eq "$rc" 0
check "the writer's line alone" eq "$(cat "$ERR")" "gen: already installed: $SID+3.conf"
check 'the dir gone' not test -e "$SWD"
check '...whole: none left renamed' nokept
check 'logged' logged "toweros-switch: kept $SID"
t confirm-lock-unopenable
pend
mkdir "$SWD/lock"
confirm
check 'rc 2' eq "$rc" 2
check 'the last line' eq "$(tail -n 1 "$ERR")" "switch: cannot open $SWD/lock"
check 'no write' not called_like '^inst'
t confirm-timer-holds-lock
# at the deadline (uptime 80) the timer, alive, holds the lock for its reboot (DIR/rebooting, its own): too late
pend
fx_uptime 80
live_timer
: > "$SWD/rebooting"
echo 1 > "$T/stub/flock.rc"
confirm
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" "switch: too late: the host is rebooting into $LID"
check 'no write' not called_like '^inst'
check 'the dir kept' test -d "$SWD"
echo 9999 > "$SWD/deadline"
confirm
check 'its deadline re-armed since (an effect, the switch): too late all the same' \
	eq "$(cat "$ERR")" "switch: too late: the host is rebooting into $LID"
t arm-rebooting
# once the timer's reboot has begun (DIR/rebooting, the timer alive), sw_arm moves nothing: rc 2, nothing written
pend
live_timer
: > "$SWD/rebooting"
sw_arm "$SWD" 120
check 'rc 2' eq $? 2
check 'the deadline as it was' eq "$(cat "$SWD/deadline")" 80
check '...at too' eq "$(cat "$SWD/at")" 12:34:56
check '...no tmp' not test -e "$SWD/deadline.tmp"
rm "$SWD/timer"
sw_arm "$SWD" 120
check 'the mark, its timer gone (it gave up): armed' eq $? 0
check '...the deadline: uptime 60 + 120 + 1' eq "$(cat "$SWD/deadline")" 181
t arm-half-fails
# sw_arm writes at no later than the deadline the timer keeps, whichever write fails: a lengthening arm (the effects')
# writes the deadline first, so that a failure between the two leaves the old, earlier at with the new deadline
pend
mkdir "$SWD/at.tmp"
sw_arm "$SWD" 120 2> /dev/null
check 'at cannot be written: rc 1' eq $? 1
check '...the deadline written first: uptime 60 + 120 + 1' eq "$(cat "$SWD/deadline")" 181
check '...at as it was (earlier)' eq "$(cat "$SWD/at")" 12:34:56
rmdir "$SWD/at.tmp"
echo 80 > "$SWD/deadline"
mkdir "$SWD/deadline.tmp"
sw_arm "$SWD" 120 2> /dev/null
check 'the deadline cannot be written: rc 1' eq $? 1
check '...the deadline as it was' eq "$(cat "$SWD/deadline")" 80
check '...at not written either' eq "$(cat "$SWD/at")" 12:34:56
check '...no at.tmp' not test -e "$SWD/at.tmp"
rmdir "$SWD/deadline.tmp"
# a shortening arm (tower-config switch's last: from the effects' window + 300 s to the window) writes at first: a
# failure between the two leaves the new, earlier at with the old, later deadline, never the reverse
echo 900 > "$SWD/deadline"
mkdir "$SWD/at.tmp"
sw_arm "$SWD" 120 2> /dev/null
check 'shortening, at cannot be written: rc 1' eq $? 1
check '...the deadline as it was' eq "$(cat "$SWD/deadline")" 900
check '...at as it was' eq "$(cat "$SWD/at")" 12:34:56
rmdir "$SWD/at.tmp"
mkdir "$SWD/deadline.tmp"
sw_arm "$SWD" 120 2> /dev/null
check 'shortening, the deadline cannot be written: rc 1' eq $? 1
check '...at written first: the new time, earlier than the deadline kept' test "$(cat "$SWD/at")" != 12:34:56
check '...an at' grep -qx '[0-2][0-9]:[0-5][0-9]:[0-5][0-9]' "$SWD/at"
check '...the deadline as it was' eq "$(cat "$SWD/deadline")" 900
rmdir "$SWD/deadline.tmp"
# the order each way, both writes made
passthru mv
echo 900 > "$SWD/deadline"
: > "$T/calls"
sw_arm "$SWD" 120
check 'shortening: rc 0, the deadline 181' eq "$?:$(cat "$SWD/deadline")" 0:181
check '...at renamed first' in_order "^mv -f $SWD/at.tmp $SWD/at\$" "^mv -f $SWD/deadline.tmp $SWD/deadline\$"
: > "$T/calls"
sw_arm "$SWD" 300
check 'lengthening: rc 0, the deadline 361' eq "$?:$(cat "$SWD/deadline")" 0:361
check '...the deadline renamed first' in_order "^mv -f $SWD/deadline.tmp $SWD/deadline\$" "^mv -f $SWD/at.tmp $SWD/at\$"
echo x > "$SWD/deadline"
: > "$T/calls"
sw_arm "$SWD" 120
check 'a deadline that does not read: rc 0, the deadline first' \
	in_order "^mv -f $SWD/deadline.tmp $SWD/deadline\$" "^mv -f $SWD/at.tmp $SWD/at\$"
t effects-rearm-rebooting
# the timer's reboot begins amid the effects: the re-arms stop, said once, and the effects go on (the shutdown stops
# them)
live
fx_effects
pend
live_timer
stub rc-service '[ "$2" != status ] || exit 3
: > "$TW_RUN/toweros/switch/rebooting"'
lines 'start a' 'start b' 'start c' > "$PL"
sw_effects "$PL" "$T" "$SWD" 420 > "$OUT" 2> "$ERR"
check 'rc 0' eq $? 0
check 'the first re-arm made' eq "$(cat "$SWD/deadline")" 481
check 'said once' eq "$(cat "$ERR")" "switch: the timer's reboot has begun: the host is rebooting into $LID"
check 'each action ran' eq "$(grep -c '^switch: start .: ok$' "$OUT")" 3
HOLDS='switch: another session holds the switch (a confirm, or the timer'"'"'s reboot)'
t confirm-already-running
# before the deadline the timer holds no lock: another confirm does. The mark is looked for up to 1 s first (10 naps of
# 0.1 s: the timer takes the lock before it marks its reboot), then the line
pend
live_timer
echo 1 > "$T/stub/flock.rc"
confirm
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" "$HOLDS"
check 'no write' not called_like '^inst'
check '...after 1 s of naps' eq "$(grep -c '^sleep 0\.1$' "$T/calls")" 10
t confirm-mark-after-lock-taken
# the lock not taken, and the timer marks its reboot just after (it took the lock first): too late, rc 2, as soon as
# the mark is there (the third nap)
pend
live_timer
echo 1 > "$T/stub/flock.rc"
stub sleep "n=\$((\$(cat '$T/work/nsleep' 2> /dev/null || echo 0) + 1)); echo \$n > '$T/work/nsleep'
[ \$n -ne 3 ] || : > '$SWD/rebooting'"
confirm
check 'rc 2' eq "$rc" 2
check 'too late' eq "$(cat "$ERR")" "switch: too late: the host is rebooting into $LID"
check '...after three naps' eq "$(grep -c '^sleep 0\.1$' "$T/calls")" 3
check 'no write' not called_like '^inst'
t confirm-rebooting-under-lock
# the lock taken, but the timer's reboot has begun (it marks it without the lock when it cannot open or take it): too
# late, rc 2, nothing written
pend
live_timer
stub flock ": > '$SWD/rebooting'"
confirm
check 'rc 2' eq "$rc" 2
check 'too late' eq "$(cat "$ERR")" "switch: too late: the host is rebooting into $LID"
check 'no write' not called_like '^inst'
check 'the dir kept' test -d "$SWD"
rm "$SWD/timer"
confirm
check 'a mark whose timer is gone (it gave up): kept' eq "$rc" 0
t confirm-held-past-deadline
# past the deadline, a confirm holds the lock (the timer waits for it, its reboot not begun): never "too late"
pend
fx_uptime 80
live_timer
echo 1 > "$T/stub/flock.rc"
confirm
check 'no reboot begun: another session' eq "$(cat "$ERR")" "$HOLDS"
check 'rc 2' eq "$rc" 2
: > "$SWD/rebooting"
rm "$SWD/timer"
confirm
check 'a rebooting mark, its timer gone: the same' eq "$(cat "$ERR")" "$HOLDS"
t confirm-flock-cannot-run
pend
echo 127 > "$T/stub/flock.rc"
confirm
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(cat "$ERR")" "switch: cannot take $SWD/lock: flock cannot run (rc 127)"
check 'no write' not called_like '^inst'
check 'no wait for a mark' not called_like '^sleep'

t timer-reboots
pend
passthru flock
stub_reboot
mount_after_guard
# the sleeps after the reboot (S: 420, 35): whether DIR/timer is there at each ($T/work/timer.S), the lock held
# ($T/work/lock.S)
stub_sleep "case \$1 in 420 | 35)
	[ -e '$SWD/timer' ] && echo timer > '$T/work/timer.'\$1
	$(probe "'$SWD/lock'" "$T/work/lock.now")
	PATH=\$REALPATH mv '$T/work/lock.now' '$T/work/lock.'\$1
	;;
esac"
timer
check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
check '...at the deadline' eq "$(cat "$T/work/up")" 80.00
check 'naps of 5 s at most, the deadline read each pass' eq "$(naps)" 'sleep 5 sleep 5 sleep 5 sleep 5 '
check 'the lock taken once, at the deadline, then the reboot' in_order '^sleep 5$' '^sleep 5$' '^sleep 5$' '^sleep 5$' \
	'^flock 8$' '^reboot '
check '...never while sleeping' eq "$(ncalls '^flock')" 1
check 'logged' logged "toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID\$"
check '...one line, at KERN_CRIT: the console prints it (the default level 7, quiet s 3)' \
	eq "$(grep -c 'not confirmed' "$TW_KMSG"):$(grep 'not confirmed' "$TW_KMSG")" \
	"1:<2>toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID"
check '...before the reboot' grep -q 'not confirmed' "$T/work/kmsg.at-reboot"
check "a sync first, then the reboot without busybox's own (bounded: a sync that blocks cannot hold it)" \
	in_order '^flock 8$' '^sync $' '^reboot -n$'
check "no forced reboot (-f) first: init runs its shutdown (OpenRC's, the inittab's deadline first)" \
	eq "$(grep '^reboot' "$T/calls" | head -n 1)" 'reboot -n'
check 'the lock kept after the reboot (no confirm during the shutdown)' in_order '^reboot -n$' '^sleep 420$'
check '...held' eq "$(cat "$T/work/lock.420")" held
check 'still alive 420 s after it (past the shutdown s watchdog budget): a forced reboot (tw_hard_reboot, guarded)' \
	in_order '^reboot -n$' '^sleep 420$' '^setsid sh -c .*sysrq' "^mount -o remount,ro $TW_STICK\$" '^reboot -n -f$'
check '...once' eq "$(ncalls '^reboot -n -f$')" 1
check '...logged' logged "toweros-config: the reboot did not happen within 420 s: $SID: a forced reboot\$"
check '...its reason recorded for the next boot' eq "$(efivar_get TowerOSHardReboot "$TW_GUID_TW")" \
	"switch_${SID}__the_reboot_did_not_happen_within_420_s"
check 'the forced one returned: the sysrq guard s reset follows, said' logged \
	"toweros-config: the forced reboot did not happen: $SID: a reboot by sysrq follows within 30 s\$"
check '...waited for: the guard s time and 5 s more' in_order '^reboot -n -f$' '^sleep 35$'
check '...DIR/timer kept, the lock held meanwhile' eq "$(cat "$T/work/timer.35" "$T/work/lock.35")" "timer
held"
check 'still alive after that too: rc 1' eq "$rc" 1
check '...said' logged \
	"toweros-config: neither the forced reboot nor the sysrq one happened: $SID stays live until the next reboot"
check '...in DIR/timer-ended, one line' eq "$(ended)" \
	'the reboot did not happen within 420 s; neither the forced reboot nor the sysrq one happened'
check 'its reboot marked (DIR/rebooting) while it ran: a confirm then says too late' test -e "$T/work/rebooting"
check '...the mark taken away once it gave up' not test -e "$SWD/rebooting"
check '...DIR/timer taken away: no line promises a reboot' not test -e "$SWD/timer"
t timer-lib-alone
# the timer's sh sources lib.sh and switch-timer.sh alone (tower-config's outside): all it needs to revert
pend
stub_reboot
sh -c '. "$1" && . "${1%/*}/switch-timer.sh" && sw_timer "$2" "$3"' sh "$TW_LIB" "$SWD" "$NONCE" < /dev/null &
bounded $!
check 'its reboot, at the deadline' eq "$(ncalls '^reboot -n$'):$(cat "$T/work/up" 2> /dev/null)" 1:80.00
check '...its line' logged "toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID\$"
t timer-kmsg-unwritable
# the line is best-effort: a kmsg that cannot be written never stops the reboot
pend
stub_reboot
TW_KMSG=$T/no-such-dir/kmsg timer
check 'the reboot' eq "$(ncalls '^reboot -n$')" 1
check '...at the deadline' eq "$(cat "$T/work/up")" 80.00
t timer-sync-blocks
# a sync that blocks (on a suspended pool) runs apart, waited on for 60 s at most (600 naps of 0.1 s); then the reboot,
# which syncs not (busybox's reboot syncs before it signals init, unless -n). The sync holds no lock of the timer's
pend
stub_reboot
stub sync "ls -l /proc/\$\$/fd > '$T/work/sync.fds'
$(hold sync 120)"
# 600 stubbed naps, a few forks each: 1 s, over 15 s on a starved machine. The timer's bound is far past that, and the
# sync's past the timer's: it is let go once the timer ended, so the naps never race it
timer "$NONCE" 60
release sync
_n=0
while [ ! -e "$SWD/synced" ] && [ "$_n" -lt 100 ]; do "$SLEEP_BIN" 0.05; _n=$((_n + 1)); done
check 'the reboot, at the deadline' eq "$(cat "$T/work/up")" 80.00
check '...after 60 s of naps' eq "$(ncalls '^sleep 0\.1$')" 600
check '...without a sync of its own' called 'reboot -n'
check 'said' logged 'toweros-config: the sync did not end within 60 s: rebooting without it'
check 'the sync held no lock: not the switch'"'"'s' not grep -q "$SWD/lock" "$T/work/sync.fds"
check '...its fd 8 closed' not grep -q ' 8 -> ' "$T/work/sync.fds"
t timer-killed
# a TERM (kill PID) ends the timer before its deadline: it says so in DIR/timer-ended and takes DIR/timer away, so
# that no line promises its reboot
pend
stub_reboot
stub_sleep "[ \$n -ne 2 ] || kill -TERM \$PPID"
# the rm of DIR/timer comes last: it forks, and a fork that fails (the uid's processes at their limit) abandons the
# rest of the EXIT trap. What the line and the log hold when it runs: $T/work/at-rm
stub rm "case \" \$* \" in
*' timer '*) { cat '$SWD/timer-ended'; grep -c 'ended (rc 143)' '$TW_KMSG'; } > '$T/work/at-rm' ;;
esac
PATH=\$REALPATH exec rm \"\$@\""
timer
check 'rc 143' eq "$rc" 143
check 'no reboot' not called_like '^reboot'
check 'in DIR/timer-ended' eq "$(ended)" 'the timer ended (rc 143)'
check 'DIR/timer taken away' not test -e "$SWD/timer"
check 'logged' logged "toweros-config: the timer of switch $SID ended (rc 143): it stays live until the next reboot"
check '...the line and the log before the rm (no fork until then)' eq "$(cat "$T/work/at-rm")" "the timer ended (rc 143)
1"
t timer-no-start-time
# the timer cannot read its own start time ($TW_PROC/self/stat), so nothing could tell it from a pid given again: it
# does not announce itself (tower-config switch then drops the switch, nothing applied) and ends, said in timer-ended
pend
rm "$TW_PROC/self"
stub_reboot
timer
check 'rc 1' eq "$rc" 1
check 'not announced' not test -e "$SWD/timer"
check 'why' eq "$(ended)" "cannot read its own start time in $TW_PROC/self/stat"
check 'no reboot' not called_like '^reboot'
t timer-short-nap
pend
echo 63 > "$SWD/deadline"
stub_reboot
timer
check 'the time left, when under 5 s' eq "$(naps)" 'sleep 3 '
check '...then the reboot' eq "$(cat "$T/work/up")" 63.00
t timer-deadline-leading-zeros
# 080 is 80: no arithmetic error that would end the timer without its reboot
pend
echo 080 > "$SWD/deadline"
stub_reboot
timer
check 'the reboot at 80' eq "$(cat "$T/work/up" 2> /dev/null)" 80.00
check '...after its naps' eq "$(naps)" 'sleep 5 sleep 5 sleep 5 sleep 5 '
t timer-uptime-deadline
# the clock a day ahead (an NTP step): the deadline counts in uptime
pend
stub date 'n=$(($(PATH=$REALPATH date +%s) + 86400)); PATH=$REALPATH exec date -d "@$n" "$@"'
stub_reboot
timer
check 'not early: at the deadline in uptime' eq "$(cat "$T/work/up")" 80.00
check '...after its naps' eq "$(naps)" 'sleep 5 sleep 5 sleep 5 sleep 5 '
t timer-confirmed-no-reboot
pend
stub_reboot
stub_sleep "[ \$n -lt 2 ] || PATH=\$REALPATH rm -rf '$SWD'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
check 'no lock' not called_like '^flock'
check 'two naps' eq "$(naps)" 'sleep 5 sleep 5 '
t timer-rearm
# the prompt re-arms the deadline (now 70: 100) during the loop
pend
stub_reboot
stub_sleep "[ \$n -ne 2 ] || echo 100 > '$SWD/deadline'"
timer
check 'the reboot waits for the new deadline' eq "$(cat "$T/work/up")" 100.00
check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
t timer-rearm-under-lock
# re-armed (100) while the timer waited for the lock at 80: it lets the lock go and waits again
pend
stub_reboot
stub flock "n=\$((\$(cat '$T/work/nflock' 2> /dev/null || echo 0) + 1)); echo \$n > '$T/work/nflock'
[ \$n -ne 1 ] || echo 100 > '$SWD/deadline'"
timer
check 'the reboot at the new deadline' eq "$(cat "$T/work/up")" 100.00
check 'the lock taken twice' eq "$(ncalls '^flock 8$')" 2
check '...the wait between' eq "$(naps)" 'sleep 5 sleep 5 sleep 5 sleep 5 sleep 5 sleep 5 sleep 5 sleep 5 '
for v in '' x80 1234567890123456789; do
	t "timer-deadline-unreadable[$v]"
	# a deadline that does not read as a number (a rewrite caught midway, or beyond the arithmetic) keeps the last one
	pend
	stub_reboot
	stub_sleep "[ \$n -ne 1 ] || echo '$v' > '$SWD/deadline'"
	timer
	check 'the last deadline kept' eq "$(cat "$T/work/up")" 80.00
done
t timer-other-switch
# the dir holds another switch (a confirm kept this one, a new switch made the dir again): its own timer watches it
pend
stub_reboot
stub_sleep "[ \$n -ne 2 ] || echo $XID > '$SWD/id'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
check 'no lock' not called_like '^flock'
check 'two naps' eq "$(naps)" 'sleep 5 sleep 5 '
check "nothing written into the other switch's dir" not test -e "$SWD/timer-ended"
t timer-id-read-fails
# a read of DIR/id that fails (a cat that cannot run: the uid's processes at their limit, perhaps the change's own
# doing) is no other switch: the timer reads its id itself, with no fork, and still reboots at the deadline
pend
stub_reboot
stub cat "for a; do :; done
case \$a in
'$SWD/id')
	n=\$((\$(PATH=\$REALPATH cat '$T/work/ncat' 2> /dev/null || echo 0) + 1))
	echo \$n > '$T/work/ncat'
	[ \$n -lt 2 ] || exit 1
	;;
esac
PATH=\$REALPATH exec cat \"\$@\""
timer
check 'one reboot, at the deadline' eq "$(ncalls '^reboot -n$')" 1
check '...logged with its id' logged "toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID\$"
check 'no end said but the reboot that never came' eq "$(ended)" \
	'the reboot did not happen within 420 s; neither the forced reboot nor the sysrq one happened'
t timer-hup-ignored
# a HUP to the timer (its own session has no terminal: only a kill sends one) is ignored: it reboots at the deadline
pend
stub_reboot
stub_sleep "[ \$n -ne 1 ] || kill -HUP \$PPID"
timer
check 'one reboot, at the deadline' eq "$(cat "$T/work/up")" 80.00
check '...the graceful one' eq "$(ncalls '^reboot -n$')" 1
check 'no end said but the reboot that never came' eq "$(ended)" \
	'the reboot did not happen within 420 s; neither the forced reboot nor the sysrq one happened'
t timer-id-gone
pend
stub_reboot
stub_sleep "[ \$n -ne 1 ] || rm -f '$SWD/id'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
t timer-id-late
# DIR/id empty at the first pass (written after the timer started): the timer is the first id's that reads
pend
: > "$SWD/id"
stub_reboot
stub_sleep "[ \$n -ne 2 ] || echo $SID > '$SWD/id'"
timer
check 'the reboot at the deadline' eq "$(cat "$T/work/up" 2> /dev/null)" 80.00
check '...logged with the id' logged "toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID\$"
t timer-id-late-then-other
# bound to the id that read first: another one after it is another switch's
pend
rm "$SWD/id"
stub_reboot
stub_sleep "[ \$n -ne 1 ] || echo $SID > '$SWD/id'; [ \$n -ne 3 ] || echo $XID > '$SWD/id'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
check 'three naps' eq "$(naps)" 'sleep 5 sleep 5 sleep 5 '
t timer-id-never
# no id ever reads: the deadline still holds
pend
rm "$SWD/id"
stub_reboot
timer
check 'the reboot at the deadline' eq "$(cat "$T/work/up" 2> /dev/null)" 80.00
check '...logged' logged "toweros-config: switch ? not confirmed by 12:34:56: rebooting into $LID\$"
t timer-id-late-under-lock
# no id until the timer waits for the lock at the deadline: still its switch, rebooted
pend
rm "$SWD/id"
stub_reboot
stub flock "echo $SID > '$SWD/id'"
timer
check 'the reboot at the deadline' eq "$(cat "$T/work/up" 2> /dev/null)" 80.00
check '...logged with the id' logged "toweros-config: switch $SID not confirmed by 12:34:56: rebooting into $LID\$"
for v in '83:sleep 3 ' '90:sleep 5 sleep 5 '; do
	t "timer-uptime-unreadable-rearm[${v%%:*}]"
	# the uptime unreadable after the first sleep (each sleep leaves it so), the deadline re-armed while the timer
	# waited for the lock at 80: the time is the sleeps' sum, each counted once, so the wait for the new deadline
	# is all of its naps (none counted twice: never sooner)
	pend
	stub_reboot
	stub sleep "echo x > '$TW_PROC/uptime'"
	stub flock "n=\$((\$(cat '$T/work/nflock' 2> /dev/null || echo 0) + 1)); echo \$n > '$T/work/nflock'
[ \$n -ne 1 ] || echo ${v%%:*} > '$SWD/deadline'"
	timer
	check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
	check '...after the naps to 80, then those to the new deadline' eq "$(naps)" "sleep 5 sleep 5 sleep 5 sleep 5 ${v#*:}"
	check 'the lock taken twice' eq "$(ncalls '^flock 8$')" 2
done
t confirm-kept-dir-busy
# the kept dir (DIR.kept.PID) cannot be removed at once (a timer's write landed in it while rm -rf ran): removed after
# a nap, nothing logged; one that cannot be removed at all is logged, and the switch kept all the same
pend
stub rm "case \$* in *'$SWD.kept.'*) [ -e '$T/work/rm1' ] || { : > '$T/work/rm1'; exit 1; } ;; esac
PATH=\$REALPATH exec rm \"\$@\""
confirm
check 'rc 0' eq "$rc" 0
check 'removed at the second try, after a nap' in_order "^rm -rf $SWD\\.kept\\." '^sleep 1$' "^rm -rf $SWD\\.kept\\."
check '...gone' nokept
check '...nothing logged' not logged 'cannot remove'
pend
stub rm "case \$* in *'$SWD.kept.'*) exit 1 ;; esac
PATH=\$REALPATH exec rm \"\$@\""
confirm
check 'never removed: rc 0 all the same (kept)' eq "$rc" 0
check '...logged' logged ": cannot remove $SWD\\.kept\\.[0-9]* (no switch is pending)$"
find "$TW_RUN/toweros" -name 'switch.kept.*' -exec env PATH="$REALPATH" rm -r {} +
t timer-other-switch-under-lock
pend
stub_reboot
stub flock "echo $XID > '$SWD/id'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
t timer-reboot-fails
# a graceful reboot that fails (reboot -n returns non-zero: init was not signalled) is forced at once, its reason
# recorded: no wait, as no shutdown runs
pend
passthru flock
stub_reboot
mount_after_guard
echo 1 > "$T/stub/reboot.rc"
stub_sleep "case \$1 in 35)
	[ -e '$SWD/timer' ] && echo timer > '$T/work/timer.35'
	$(probe "'$SWD/lock'" "$T/work/lock.35")
	;;
esac"
timer
check 'the forced reboot at once (tw_hard_reboot, guarded)' \
	in_order '^reboot -n$' '^setsid sh -c .*sysrq' "^mount -o remount,ro $TW_STICK\$" '^reboot -n -f$'
check '...no wait for a shutdown' not called_like '^sleep 420'
check '...logged with the rc' logged "toweros-config: the reboot failed (rc 1): $SID: a forced reboot\$"
check '...its reason recorded for the next boot' eq "$(efivar_get TowerOSHardReboot "$TW_GUID_TW")" \
	"switch_${SID}__the_reboot_failed__rc_1_"
check 'the forced one returned too: the sysrq follows, said' logged \
	"toweros-config: the forced reboot did not happen: $SID: a reboot by sysrq follows within 30 s\$"
check '...DIR/timer kept and the lock held until then' eq "$(cat "$T/work/timer.35" "$T/work/lock.35")" "timer
held"
check 'still alive after that: rc 1' eq "$rc" 1
check '...said in DIR/timer-ended' eq "$(ended)" \
	'the reboot failed (rc 1); neither the forced reboot nor the sysrq one happened'
check '...DIR/timer taken away: no line promises a reboot' not test -e "$SWD/timer"
t timer-lock-unopenable
# an unconfirmed switch still ends in the reboot
pend
mkdir "$SWD/lock"
stub_reboot
timer
check 'the reboot' eq "$(ncalls '^reboot -n$')" 1
check 'logged' logged "toweros-config: cannot open $SWD/lock: the reboot goes on without it"
t timer-flock-fails
pend
echo 1 > "$T/stub/flock.rc"
stub_reboot
timer
check 'the reboot' eq "$(ncalls '^reboot -n$')" 1
check 'logged' logged "toweros-config: cannot take $SWD/lock: the reboot goes on without it"
t timer-holds-no-caller-fd
# the caller's terminal (0 to 2) and its stick lock (fd 9, which tower-config switch holds while it arms the timer)
pend
stub reboot 'ls -l /proc/$PPID/fd > "$T/work/fds"'
: > "$T/work/l0"
timer 9> "$T/work/stick.lock" < "$T/work/l0" > "$T/work/l1" 2> "$T/work/l2"
check 'no fd 9 on the stick lock' not grep -q 'stick\.lock' "$T/work/fds"
check 'stdin, stdout and stderr /dev/null' eq "$(grep -c ' [012] -> /dev/null$' "$T/work/fds")" 3
t timer-announces
# once it holds no caller fd, before its first wait: its own pid and start time (the process that waits and reboots,
# not the shell that started it) into DIR/timer, through DIR/timer.tmp; tower-config switch waits for it
pend
stub reboot 'echo "$PPID $(sed "s/.*) //" "/proc/$PPID/stat" | cut -d" " -f20)" > "$T/work/rpid"
cat "$TW_RUN/toweros/switch/timer" > "$T/work/timer"'
stub mv 'case $2 in timer.tmp) ls -l "/proc/$PPID/fd" > "$T/work/fds"; pwd > "$T/work/pwd" ;; esac
PATH=$REALPATH exec mv "$@"'
: > "$T/work/l0"
timer 9> "$T/work/stick.lock" < "$T/work/l0" > "$T/work/l1" 2> "$T/work/l2"
check 'DIR/timer: the pid that reboots, and its start time' eq "$(cat "$T/work/timer")" "$(cat "$T/work/rpid")"
check '...not the caller'"'"'s shell' test "$(cut -d' ' -f1 "$T/work/timer")" != "$$"
check 'through timer.tmp, renamed, from within DIR' called 'mv -f timer.tmp timer'
check '...DIR' eq "$(cat "$T/work/pwd")" "$SWD"
check '...none left' not test -e "$SWD/timer.tmp"
check 'announced before the first wait' in_order '^mv -f timer.tmp timer$' '^sleep '
check '...holding no fd 9 then' not grep -q 'stick\.lock' "$T/work/fds"
check '...stdin, stdout and stderr /dev/null' eq "$(grep -c ' [012] -> /dev/null$' "$T/work/fds")" 3
t timer-no-dir-no-announce
# DIR gone before it starts (a dropped switch): nothing written, rc 0
pend
rm -rf "$SWD"
stub_reboot
timer
check 'rc 0' eq "$rc" 0
check 'no dir made' not test -e "$SWD"
check 'no reboot' not called_like '^reboot'
t timer-usage
pend
for a in '' "$SWD" "$SWD $NONCE x"; do
	# shellcheck disable=SC2086 # the words, split
	sw_timer $a > "$OUT" 2> "$ERR"
	check "rc 2 ($a)" eq $? 2
	check '...the usage' eq "$(cat "$ERR")" 'switch: usage: sw_timer DIR NONCE'
done
: > "$ERR"
timer '' 2> "$ERR"
check 'an empty nonce: rc 2' eq "$rc" 2
check '...the usage' eq "$(cat "$ERR")" 'switch: usage: sw_timer DIR NONCE'
check '...not announced' not test -e "$SWD/timer"
check 'no reboot' not called_like '^reboot'
t timer-other-nonce
# DIR/nonce not the one it was given (another switch's dir; none; one that does not read): no announcement, nothing
# written or logged, rc 0. The id is the same: a dropped switch leaves nothing that makes the next one's id another
for v in "$XNONCE" none dir; do
	pend
	stub_reboot
	case $v in
	none) rm "$SWD/nonce" ;;
	dir) rm "$SWD/nonce" && mkdir "$SWD/nonce" ;;
	*) echo "$v" > "$SWD/nonce" ;;
	esac
	: > "$TW_KMSG"
	timer
	check "rc 0 ($v)" eq "$rc" 0
	check '...not announced' not test -e "$SWD/timer"
	check '...nothing said' not test -e "$SWD/timer-ended"
	check '...nothing logged' not test -s "$TW_KMSG"
	check '...no reboot' not called_like '^reboot'
done
t timer-late-of-dropped-switch
# a timer that starts late, after its switch was dropped (it did not announce itself within 5 s) and a new switch made
# the dir again with the same id: the new switch's timer is announced, and the late one changes nothing
pend
echo "$XNONCE" > "$SWD/nonce"
live_timer
was=$(cat "$SWD/timer")
stub_reboot
timer
check 'rc 0' eq "$rc" 0
check "the new switch's timer still announced" eq "$(cat "$SWD/timer")" "$was"
check '...it runs' tw_switch_timer
check 'nothing said' not test -e "$SWD/timer-ended"
check 'no reboot' not called_like '^reboot'
t timer-announce-dir-replaced
# the dir dropped and made again between the nonce's check and the announcement: the announcement goes into the dir
# it checked (the timer's working dir then), never into the new one; and the late timer ends, saying nothing there.
# The new dir gets a timer.tmp too, as a write by path after the swap would leave it
pend
stub_reboot
stub mv "case \$* in *timer.tmp*)
	PATH=\$REALPATH mv '$SWD' '$SWD.old'
	PATH=\$REALPATH mkdir '$SWD'
	echo $SID > '$SWD/id'
	echo $XNONCE > '$SWD/nonce'
	echo 999 > '$SWD/deadline'
	PATH=\$REALPATH cp '$SWD.old/timer.tmp' '$SWD/timer.tmp'
	;; esac
PATH=\$REALPATH exec mv \"\$@\""
timer
check 'rc 0' eq "$rc" 0
check 'the new dir: no timer of its' not test -e "$SWD/timer"
check '...nothing said' not test -e "$SWD/timer-ended"
check 'the old dir got the announcement' test -s "$SWD.old/timer"
check 'no reboot' not called_like '^reboot'
t timer-end-dir-replaced
# the dir dropped and made again between the end's check of its nonce and its writes: timer-ended goes into the dir it
# checked (its working dir), never into the new one, and the new one keeps its timer. Two fifos order it, no real-time
# margin: an open of one waits for the other side's. The timer's own stat, which it reads after its start's check of
# DIR/nonce, gives nothing (the end: no start time to announce), but only once DIR/nonce is a fifo, so that the end's
# read of it waits while the dir is swapped. A timer that comes to neither fails the case: its helper is killed
pend
rm "$TW_PROC/self"
mkdir "$TW_PROC/self"
PATH=$REALPATH mkfifo "$TW_PROC/self/stat" "$T/work/nonce"
stub_reboot
(
	exec 5> "$TW_PROC/self/stat"
	PATH=$REALPATH mv -f "$T/work/nonce" "$SWD/nonce"
	exec 5>&-
	exec 5> "$SWD/nonce"
	PATH=$REALPATH mv "$SWD" "$SWD.old"
	mkdir "$SWD"
	echo "$XNONCE" > "$SWD/nonce"
	echo 1 2 > "$SWD/timer"
	echo "$NONCE" >&5
) &
helper=$!
timer
kill "$helper" 2> /dev/null
wait
check 'rc 1' eq "$rc" 1
check "why, in the dir it checked" eq "$(cat "$SWD.old/timer-ended")" "cannot read its own start time in $TW_PROC/self/stat"
check '...none in the new one' not test -e "$SWD/timer-ended"
check "...the new one's timer left" eq "$(cat "$SWD/timer")" '1 2'
check '...logged' logged "toweros-config: the timer cannot read its own start time in $TW_PROC/self/stat: it does not start\$"
t timer-nonce-unread
# DIR/nonce there but giving nothing (an open or a read that fails for want of an fd or memory; here a dir in its
# place, which opens and does not read) once the timer runs: no verdict, so it neither ends nor reboots, and goes on
# waiting; at the deadline under the lock the same, the lock let go and a look again after 1 s; it reboots once the
# nonce reads as its own again
pend
passthru flock
stub_reboot
stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/nonce' && mkdir '$SWD/nonce'; }
[ \$n -ne 6 ] || { rmdir '$SWD/nonce' && echo $NONCE > '$SWD/nonce'; }"
timer
check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
check 'naps: 5 s while it waits; at the deadline, unread: 1 s, twice' eq "$(naps)" \
	'sleep 5 sleep 5 sleep 5 sleep 5 sleep 1 sleep 1 '
check 'the lock taken at each look' eq "$(ncalls '^flock 8$')" 3
# timer-nonce-unread-bound-*: DIR/nonce there but never giving anything again: past the deadline, 30 looks in a row,
# 1 s apart, that cannot read it no longer stop the reboot (an unconfirmed switch never stays applied): the timer marks
# it and reboots as for its own switch, its line said, and logs that it could not read the nonce; the lock taken at
# each look as ever, or, when it does not open, the reboot without it. 29 such looks reboot nothing: the dir gone then,
# or holding another readable nonce, still ends it, rc 0
U5="sleep 5 sleep 5 sleep 5 sleep 5 "
U29=$(i=0; while [ $i -lt 29 ]; do printf 'sleep 1 '; i=$((i + 1)); done)
for v in lock nolock; do
	t "timer-nonce-unread-bound-$v"
	pend
	passthru flock
	[ "$v" = lock ] || mkdir "$SWD/lock"
	stub_reboot
	stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/nonce' && mkdir '$SWD/nonce'; }"
	: > "$TW_KMSG"
	timer "$NONCE" 30
	check "one reboot ($v)" eq "$(ncalls '^reboot -n$')" 1
	check '...after 29 naps of 1 s past the deadline (30 looks)' eq "$(naps)" "$U5$U29"
	check '...marked first' test -e "$T/work/rebooting"
	check '...its line' grep -q "switch $SID not confirmed by 12:34:56: rebooting into $LID" "$T/work/kmsg.at-reboot"
	check '...the unread nonce logged' grep -q "cannot read $SWD/nonce at the deadline for 30 looks" \
		"$T/work/kmsg.at-reboot"
	if [ "$v" = lock ]; then
		check '...the lock taken at each look' eq "$(ncalls '^flock 8$')" 30
	else
		check '...the lock not opened, said' grep -q "cannot open $SWD/lock: the reboot goes on without it" \
			"$T/work/kmsg.at-reboot"
	fi
done
for v in gone other; do
	t "timer-nonce-unread-bound-$v"
	pend
	passthru flock
	stub_reboot
	case $v in
	gone) end="PATH=\$REALPATH rm -r '$SWD'" ;;
	*) end="rmdir '$SWD/nonce' && echo $XNONCE > '$SWD/nonce'" ;;
	esac
	stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/nonce' && mkdir '$SWD/nonce'; }
[ \$n -ne 33 ] || { $end; }"
	: > "$TW_KMSG"
	timer "$NONCE" 30
	check "29 unread looks, then the dir $v: rc 0" eq "$rc" 0
	check '...no reboot' not called_like '^reboot'
	check '...29 naps of 1 s' eq "$(naps)" "$U5$U29"
	check '...nothing logged of the nonce' not grep -q "cannot read $SWD/nonce" "$TW_KMSG"
done
t timer-nonce-unread-bound-rearmed
# a re-arm amid the unread looks: the wait again, and the count starts over at the new deadline
pend
passthru flock
stub_reboot
stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/nonce' && mkdir '$SWD/nonce'; }
[ \$n -ne 24 ] || echo 200 > '$SWD/deadline'"
timer "$NONCE" 30
check 're-armed: one reboot' eq "$(ncalls '^reboot -n$')" 1
U20=$(i=0; while [ $i -lt 20 ]; do printf 'sleep 1 '; i=$((i + 1)); done)
check '...20 looks, the wait to 200, then 30 looks' eq "$(naps)" "$U5$U20$U5$U5$U5$U5$U5$U29"
t timer-id-unread
# DIR/id there but giving nothing once the timer has its id (a dir in its place): no verdict, as for the nonce: no end,
# no reboot, the wait on, and at the deadline a look again after 1 s; it reboots once the id reads as its own again
pend
passthru flock
stub_reboot
stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/id' && mkdir '$SWD/id'; }
[ \$n -ne 6 ] || { rmdir '$SWD/id' && echo $SID > '$SWD/id'; }"
timer
check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
check 'naps: 5 s while it waits; at the deadline, unread: 1 s, twice' eq "$(naps)" \
	'sleep 5 sleep 5 sleep 5 sleep 5 sleep 1 sleep 1 '
check 'its line names its id' grep -q "switch $SID not confirmed by 12:34:56: rebooting into $LID" "$T/work/kmsg.at-reboot"
t timer-id-unread-bound
# DIR/id never giving anything again: bounded as the nonce is, 30 looks in a row past the deadline, then the reboot as
# for its own switch, logged; the id it read first named in its line
pend
passthru flock
stub_reboot
stub_sleep "[ \$n -ne 1 ] || { rm '$SWD/id' && mkdir '$SWD/id'; }"
: > "$TW_KMSG"
timer "$NONCE" 30
check 'one reboot' eq "$(ncalls '^reboot -n$')" 1
check '...after 29 naps of 1 s past the deadline (30 looks)' eq "$(naps)" "$U5$U29"
check '...marked first' test -e "$T/work/rebooting"
check '...its line, the id it read' grep -q "switch $SID not confirmed by 12:34:56: rebooting into $LID" \
	"$T/work/kmsg.at-reboot"
check '...the unread id logged' grep -q "cannot read $SWD/id at the deadline for 30 looks in a row" "$T/work/kmsg.at-reboot"
t timer-nonce-changed
# the dir's nonce changes while it waits (dropped and made again by another switch): not its switch, rc 0, nothing
# written into the other switch's dir; at the deadline under the lock the same
pend
stub_reboot
stub_sleep "[ \$n -ne 2 ] || echo $XNONCE > '$SWD/nonce'"
timer
check 'rc 0' eq "$rc" 0
check 'no reboot' not called_like '^reboot'
check 'two naps' eq "$(naps)" 'sleep 5 sleep 5 '
check "nothing written into the other switch's dir" not test -e "$SWD/timer-ended"
check '...its announcement left' test -e "$SWD/timer"
pend
stub_reboot
stub flock "echo $XNONCE > '$SWD/nonce'"
: > "$T/calls"
timer
check 'under the lock: rc 0' eq "$rc" 0
check '...no reboot' not called_like '^reboot'
check '...nothing said' not test -e "$SWD/timer-ended"
t timer-term-after-reboot
# a TERM in the wait after reboot -n (the shutdown's own, as init's rc stops every process): the end of a reboot under
# way, said by nothing: rc 143, no timer-ended, no "ended (rc" log, DIR/timer and DIR/rebooting kept (the lines say
# the host is rebooting until it is gone)
pend
stub_reboot
stub_sleep "[ \"\$1\" != 420 ] || kill -TERM \$PPID"
timer
check 'rc 143' eq "$rc" 143
check 'the graceful reboot, once' eq "$(ncalls '^reboot -n$')" 1
check 'no forced one' not called 'reboot -n -f'
check 'nothing said in DIR/timer-ended' not test -e "$SWD/timer-ended"
check 'nothing logged of an end' not grep -q 'ended (rc' "$TW_KMSG"
check 'DIR/timer kept' test -e "$SWD/timer"
check 'DIR/rebooting kept' test -e "$SWD/rebooting"

# the timer against a confirm, both real, with the real flock; file handshakes order them, no real-time margin
t timer-waits-for-confirm
# the deadline reached while a confirm writes: the timer waits for its lock, then finds the dir gone
pend
echo 60 > "$SWD/deadline"
passthru flock
stub_reboot
stub inst "$(hold inst)
echo inst-done >> '$T/calls'"
sw_confirm > /dev/null 2>&1 &
cpid=$!
wait_for "$T/work/inst.at"
sw_timer "$SWD" "$NONCE" &
tpid=$!
await_flock "$tpid"
release inst
bounded "$tpid"
trc=$rc
wait "$cpid"
check 'the confirm kept it' eq $? 0
check 'the timer: rc 0' eq "$trc" 0
check '...no reboot' not called_like '^reboot'
check '...it opened the lock while the confirm wrote' in_order '^flock -n 8$' '^flock 8$' '^inst-done$'
t timer-after-failed-confirm
# the same, the confirm's write refused: the timer gets the lock once the confirm ends, and reboots
pend
echo 60 > "$SWD/deadline"
passthru flock
stub_reboot
stub inst "$(hold inst)
echo inst-done >> '$T/calls'
exit 2"
sw_confirm > /dev/null 2>&1 &
cpid=$!
wait_for "$T/work/inst.at"
sw_timer "$SWD" "$NONCE" &
tpid=$!
await_flock "$tpid"
release inst
bounded "$tpid"
trc=$rc
wait "$cpid"
check 'the confirm not kept' eq $? 2
check 'the timer: rc 1 (alive after its reboot)' eq "$trc" 1
check '...the reboot after the confirm ended' in_order '^flock 8$' '^inst-done$' '^reboot -n$'
t timer-opens-between-write-and-removal
# the timer opens the lock after the confirm's write and before the dir goes: it waits, then finds the dir gone. The
# dir's removal waits on a handshake, whichever way it goes: an rm of the dir itself first unlinks the lock, as rm -rf
# does, and a timer that opens it then makes a new one and takes it unopposed
pend
echo 60 > "$SWD/deadline"
passthru flock
stub_reboot
stub mv "case \$1 in '$SWD')
$(hold gone)
;; esac
PATH=\$REALPATH exec mv \"\$@\""
stub rm "for a; do :; done
case \$a in '$SWD')
PATH=\$REALPATH rm -f '$SWD/lock'
$(hold gone)
;; esac
PATH=\$REALPATH exec rm \"\$@\""
sw_confirm > /dev/null 2>&1 &
cpid=$!
wait_for "$T/work/gone.at"
sw_timer "$SWD" "$NONCE" &
tpid=$!
await_flock "$tpid"
release gone
bounded "$tpid"
trc=$rc
wait "$cpid"
check 'the confirm kept it' eq $? 0
check 'the timer: rc 0' eq "$trc" 0
check '...no reboot' not called_like '^reboot'
check '...it opened the lock between the write and the removal' in_order '^inst ' '^flock 8$'
check 'the dir gone' not test -e "$SWD"

finish
