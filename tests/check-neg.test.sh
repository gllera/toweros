#!/bin/sh
# tests/check-neg.test.sh: build/check.sh fails on each class of bad build (design §5.2). Runs in toweros-builder
# (BT check-neg) against a REAL build: TOWEROS_CHECK_OUT=<out/<id> dir>, else the newest $ROOT/out/toweros-*.
# The untampered copy must pass first; then each case tampers with its own copy (hard links for what it leaves
# alone, fresh files for what it changes) and expects check.sh to fail with that class's message and a non-zero exit.
# The build removes its stick.img once its check passes (R197): the copies get one the tree's mkstick.sh makes of the
# build's files, as image.sh's step 16 makes it (a build from before R197 kept its own, which they get instead).
# Without a real build the suite says SKIP and passes (CI's run.sh -r makes that a failure).
. "$(dirname "$0")/harness.sh"
. "$TW_LIB" # id_cmp, for the newest build

# the builder's tools; the plain runtime image has none of them
require 'run it in toweros-builder: BT check-neg' zstd cpio unsquashfs sfdisk mcopy

CK=$ROOT/build/check.sh
SRCDIR=${TOWEROS_CHECK_SRC:-$ROOT}
REAL=${TOWEROS_CHECK_OUT:-}
if [ -z "$REAL" ]; then
	# the newest id by id_cmp, not the last in glob order (which puts .9 after .13; 2026-10-13)
	for d in "$ROOT"/out/toweros-*; do
		[ -d "$d/toweros/${d##*/}" ] || continue # none: a build that did not pass its check
		if [ -z "$REAL" ] || [ "$(id_cmp "${d##*/}" "${REAL##*/}")" = '>' ]; then REAL=$d; fi
	done
fi
if [ -z "$REAL" ] || [ ! -d "$REAL/toweros" ]; then
	echo "check-neg: SKIP: no real build (set TOWEROS_CHECK_OUT=…/out/<id>)"
	finish
fi
ID=${REAL##*/}
INPUTS=${TOWEROS_CHECK_INPUTS:-$ROOT/cache/inputs/$ID}
echo "check-neg: against $REAL"

# STICK: the stick class 12 reads, the build's own or one made here (mkstick.sh's output in $T/mkstick.out)
STICK=$REAL/stick.img
if [ ! -f "$STICK" ]; then
	STICK=$T/build-stick.img
	env -i PATH="$REALPATH" HOME=/root sh "$SRCDIR/build/mkstick.sh" -o "$STICK" --efi "$REAL/systemd-bootx64.efi" \
		--site "$REAL/site" --gen "$REAL/gen/$ID" "$REAL/toweros/$ID" > "$T/mkstick.out" 2>&1 ||
		{ echo "check-neg: mkstick.sh made no stick of $REAL:"; cat "$T/mkstick.out"; }
fi
# copy DST: a cheap copy of the real build and its stick (hard links; the stick is copied for real when a case edits it)
copy() {
	rm -rf "$1"
	cp -al "$REAL" "$1" 2> /dev/null || { rm -rf "$1" && cp -a "$REAL" "$1"; }
	[ -e "$1/stick.img" ] || [ ! -f "$STICK" ] || ln "$STICK" "$1/stick.img" 2> /dev/null ||
		cp --sparse=always "$STICK" "$1/stick.img"
}
ck() { # ck OUTDIR [LOG]: run check.sh with the real tools and a clean environment (no harness stubs, no TW_*); its
	# exit status in $T/rc
	env -i PATH="$REALPATH" HOME=/root sh "$CK" --src "$SRCDIR" --out "$1" --inputs "$INPUTS" ${2:+--log "$2"} "$ID" > "$T/out" 2>&1
	echo $? > "$T/rc"
}
says() { grep -q -- "$1" "$T/out"; }
# fails_with DESC ERE: check.sh printed a line matching ERE and exited non-zero (a FAIL line alone proves no gate)
fails_with() {
	check "$1" says "$2" || grep 'FAIL' "$T/out" | head -n 5
	check "$1: check.sh exits non-zero" [ "$(cat "$T/rc")" != 0 ]
}
V() { printf '%s/toweros/%s\n' "$1" "$ID"; }
resum() { (cd "$(V "$1")" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS); }
unpack() { rm -rf "$T/r" && mkdir -p "$T/r" && zstd -dc "$(V "$1")/rootfs.cpio.zst" | (cd "$T/r" && cpio -idm 2> /dev/null); }
repack() {
	(cd "$T/r" && find . | LC_ALL=C sort | cpio -o -H newc 2> /dev/null) | zstd -q -3 > "$T/new.zst"
	rm -f "$(V "$1")/rootfs.cpio.zst"
	mv "$T/new.zst" "$(V "$1")/rootfs.cpio.zst"
	resum "$1"
	rm -rf "$T/r"
}
realstick() { rm -f "$1/stick.img" && cp --sparse=always "$STICK" "$1/stick.img"; }
# generation 1, gen/<id>/ beside the base: G DIR its path; gresum DIR re-seals it after an edit; lunpack/lrepack DIR the
# layer cpio, as unpack/repack the base's (the repack is not the layer's own bytes: a case expects its own FAIL line)
G() { printf '%s/gen/%s\n' "$1" "$ID"; }
gresum() { (cd "$(G "$1")" && sha256sum base layer.cpio.zst layer.manifest > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS); }
lunpack() { rm -rf "$T/r" && mkdir -p "$T/r" && zstd -dc "$(G "$1")/layer.cpio.zst" | (cd "$T/r" && cpio -idm 2> /dev/null); }
lrepack() {
	(cd "$T/r" && find . -mindepth 1 | LC_ALL=C sort | cpio -o -H newc 2> /dev/null) | zstd -q -3 > "$T/new.zst"
	rm -f "$(G "$1")/layer.cpio.zst"
	mv "$T/new.zst" "$(G "$1")/layer.cpio.zst"
	gresum "$1"
	rm -rf "$T/r"
}
C=$T/work/c

t baseline
copy "$C"
ck "$C"
check "the real build passes check.sh (else every case below proves nothing)" says 'all checks passed'
says 'all checks passed' || grep 'FAIL' "$T/out"
check "...with exit status 0" [ "$(cat "$T/rc")" = 0 ]

t hostid
copy "$C"
unpack "$C"
echo 00000000 > "$T/r/etc/hostid"
repack "$C"
ck "$C"
fails_with "a repacked cpio with /etc/hostid fails" 'FAIL 3 /etc/hostid'
# the base's policy (layer-checks.sh's base_*) is one copy, which class 16's layer_checks runs too, as a host's layer
# build does (R174)
check "...and class 16" says 'FAIL layer: /etc/hostid is present'

t lvm-filter
# without the base's lvm.conf the host's LVM activates the volume groups in its guests' zvols (R207)
copy "$C"
unpack "$C"
check "fixture: the base carries etc/lvm/lvm.conf" [ -f "$T/r/etc/lvm/lvm.conf" ]
rm -f "$T/r/etc/lvm/lvm.conf"
repack "$C"
ck "$C"
fails_with "a base without lvm.conf fails" 'FAIL 10 /etc/lvm/lvm.conf: LVM would activate'
check "...and class 16" says 'FAIL layer: /etc/lvm/lvm.conf: LVM would activate'

t dev-nodes
# BusyBox's --ignore-devno zeroes a device node's own number with the file system's (pkg §5): the base's must survive.
# No mknod makes a char 0:0 here (overlayfs refuses one, its whiteout), so the repack puts dev/null right behind "." and
# dev (112 and 116 bytes: its header at 228, its name at 338) and writes its rdev major and minor (fields 9 and 10, at
# 228 + 6 + 8 * 9 = 306) as 0
copy "$C"
unpack "$C"
check "fixture: the base carries dev/null, a character device" [ -c "$T/r/dev/null" ]
(cd "$T/r" && { printf '.\ndev\ndev/null\n'; find . -mindepth 1 | sed 's|^\./||' | grep -vx -e dev -e dev/null |
	LC_ALL=C sort; } | cpio -o -H newc 2> /dev/null) > "$T/z.cpio"
check "fixture: dev/null's name is at byte 338" [ "$(dd if="$T/z.cpio" bs=1 skip=338 count=8 2> /dev/null)" = dev/null ]
check "fixture: ...and its rdev 1:3 at 306" [ "$(dd if="$T/z.cpio" bs=1 skip=306 count=16 2> /dev/null)" = 0000000100000003 ]
printf 0000000000000000 | dd of="$T/z.cpio" bs=1 seek=306 conv=notrunc 2> /dev/null
zstd -q -3 < "$T/z.cpio" > "$T/new.zst" && rm -f "$(V "$C")/rootfs.cpio.zst" "$T/z.cpio" &&
	mv "$T/new.zst" "$(V "$C")/rootfs.cpio.zst" && resum "$C"
rm -rf "$T/r"
ck "$C"
fails_with "a base whose dev/null is 0:0 fails" "FAIL 3 the base's device nodes are not console 5:1, null 1:3"
# (where check.sh's own unpack cannot make the 0:0 node either, the node is missing from what it reads)
check "...naming the node it should be" says "-dev/null crw-rw-rw- 0:0 1:3"
copy "$C"
unpack "$C"
rm -f "$T/r/dev/zero"
repack "$C"
ck "$C"
fails_with "a base without dev/zero fails" "FAIL 3 the base's device nodes are not"
check "...naming it" says "-dev/zero crw-rw-rw- 0:0 1:5"

t host-conf
# /etc/toweros/host.conf is the layer's rendering of the site's system.conf (R135, R171): a layer whose copy differs
# from the layer manifest, or from what the site's system.conf renders, fails class 16, the layer
copy "$C"
lunpack "$C"
check "fixture: the layer carries etc/toweros/host.conf" [ -f "$T/r/etc/toweros/host.conf" ]
printf 'HOST_IP4=10.0.0.1/8\n' > "$T/r/etc/toweros/host.conf"
lrepack "$C"
ck "$C"
fails_with "a host.conf that is not the site's rendering fails" 'check: FAIL layer'
check "...naming the file" says 'FAIL layer: /etc/toweros/host.conf'

t host-conf-missing
copy "$C"
lunpack "$C"
rm -f "$T/r/etc/toweros/host.conf"
lrepack "$C"
ck "$C"
fails_with "no host.conf fails" 'check: FAIL layer'
check "...naming the file" says 'FAIL layer: /etc/toweros/host.conf'

t missing-module
copy "$C"
unpack "$C"
m=$(find "$T/r/lib/modules" -name 'usb-storage.ko*' | head -n 1)
check "fixture: the cpio carries usb-storage" [ -n "$m" ]
rm -f "$m"
repack "$C"
ck "$C"
fails_with "a missing bootstrap module fails" 'FAIL 3 .*modules'

t wipefs-missing
# the operator clears a disk with wipefs before tower-init, which never wipes (R189): a base without it fails class 3
copy "$C"
unpack "$C"
check "fixture: the base carries sbin/wipefs" [ -f "$T/r/sbin/wipefs" ]
rm -f "$T/r/sbin/wipefs"
repack "$C"
ck "$C"
fails_with "a base without /sbin/wipefs fails" 'FAIL 3 /sbin/wipefs is missing'

t chronyd-nts
# chrony.conf's servers are NTS ones (R182): a chronyd built without NTS, as Alpine's plain chrony is, uses none of
# them. The stand-in prints that build's version line, as Alpine 3.24's chrony 4.8-r7 does
copy "$C"
unpack "$C"
check "fixture: the base carries usr/sbin/chronyd" [ -f "$T/r/usr/sbin/chronyd" ]
rm -f "$T/r/usr/sbin/chronyd"
printf '#!/bin/sh\necho "%s"\n' \
	'chronyd (chrony) version 4.8 (+CMDMON +REFCLOCK +RTC +PRIVDROP +SCFILTER +SIGND -NTS -SECHASH +IPV6 -DEBUG)' \
	> "$T/r/usr/sbin/chronyd"
chmod 755 "$T/r/usr/sbin/chronyd"
repack "$C"
ck "$C"
fails_with "a chronyd without NTS fails" 'FAIL 3 chronyd is not built with NTS'
check "...quoting its version line" says '+SIGND -NTS -SECHASH'

t inittab-wait
copy "$C"
unpack "$C"
echo '::wait:/sbin/openrc default' >> "$T/r/etc/inittab"
repack "$C"
ck "$C"
fails_with "an inittab with ::wait: fails" 'FAIL 4 inittab has a ::wait:'
check "...and class 16" says 'FAIL layer: inittab has a ::wait:'

t sysctl-panic
# seen in a booted image: Alpine's /usr/lib/sysctl.d/00-alpine.conf (kernel.panic = 120) overrode the cmdline's panic=10
copy "$C"
unpack "$C"
grep -v '^kernel\.panic' "$T/r/etc/sysctl.d/90-toweros.conf" > "$T/s" && cat "$T/s" > "$T/r/etc/sysctl.d/90-toweros.conf"
repack "$C"
ck "$C"
fails_with "a build whose effective kernel.panic is not 10 fails" 'FAIL 10 sysctl kernel.panic'
check "...and class 16" says 'FAIL layer: sysctl kernel.panic'
copy "$C"
unpack "$C"
echo 'kernel.watchdog_thresh=10' > "$T/r/etc/sysctl.d/95-x.conf"
repack "$C"
ck "$C"
fails_with "a sysctl file contradicting watchdog_thresh=30 fails" 'FAIL 10 sysctl kernel.watchdog_thresh'

t production-timers
# the production values the image ships, each set once and never again (R175: no knob shortens one)
copy "$C"
unpack "$C"
sed 's/-T 360/-T 20/' "$T/r/etc/conf.d/watchdog" > "$T/s" && cat "$T/s" > "$T/r/etc/conf.d/watchdog"
repack "$C"
ck "$C"
fails_with "a watchdog -T 20 fails" 'FAIL 15 production timers: conf.d/watchdog gives'
check "...and class 16" says 'FAIL layer: production timers: conf.d/watchdog gives'
copy "$C"
unpack "$C"
printf '%s\n' '[ -e /run/x ] && BACKSTOP_S=60' >> "$T/r/usr/libexec/toweros/backstop"
sed '/^POLL_S=10$/a POLL_S=1' "$T/r/usr/libexec/toweros/bless" > "$T/s" && cat "$T/s" > "$T/r/usr/libexec/toweros/bless"
repack "$C"
ck "$C"
fails_with "a second BACKSTOP_S=60, even guarded, fails" 'FAIL 15 production timers: .*assigns BACKSTOP_S again'
fails_with "a second POLL_S=1 fails" 'FAIL 15 production timers: .*assigns POLL_S again'
copy "$C"
unpack "$C"
sed 's/^options softdog nowayout=1 soft_panic=1$/options softdog nowayout=1/' "$T/r/etc/modprobe.d/toweros.conf" > "$T/s" &&
	cat "$T/s" > "$T/r/etc/modprobe.d/toweros.conf"
repack "$C"
ck "$C"
fails_with "softdog without soft_panic=1 fails (R124)" 'FAIL 15 production timers: .*softdog options'
copy "$C"
unpack "$C"
sed 's/^BACKSTOP_S=720$/BACKSTOP_S=240/' "$T/r/usr/libexec/toweros/backstop" > "$T/s" && cat "$T/s" > "$T/r/usr/libexec/toweros/backstop"
repack "$C"
ck "$C"
fails_with "a backstop deadline other than 720 fails" 'FAIL 15 production timers: .*BACKSTOP_S=720'

t programs-owners-runlevels
copy "$C"
unpack "$C"
chmod 0644 "$T/r/usr/local/sbin/tower-config"
chown 0:0 "$T/r/var/lib/swtpm-localca"
rm -f "$T/r/etc/runlevels/default/crond"
# the merged root's /etc/shadow is the layer's when the layer ships one (a samba account does: check.sh unpacks the layer
# over the base), else the base's; a tamper of the base's copy alone is replaced and never seen
if zstd -dc "$(G "$C")/layer.cpio.zst" | cpio -it 2> /dev/null | grep -qx 'etc/shadow'; then
	repack "$C"
	lunpack "$C"
	chown 0:0 "$T/r/etc/shadow"
	lrepack "$C"
else
	chown 0:0 "$T/r/etc/shadow"
	repack "$C"
fi
ck "$C"
fails_with "a tower-config without its exec bit fails" 'FAIL 6 /usr/local/sbin/tower-config is missing or not executable'
check "...and class 16" says 'FAIL layer: /usr/local/sbin/tower-config is missing or not executable'
fails_with "a shadow at 0:0 fails" 'FAIL 8 /etc/shadow is not 0:42'
check "...and class 16" says 'FAIL layer: /etc/shadow is not 0:42'
fails_with "swtpm's CA dir at 0:0 fails (image.sh gives it to qemu:kvm)" 'FAIL 8 /var/lib/swtpm-localca is not 36:34 750'
check "...and class 16" says 'FAIL layer: /var/lib/swtpm-localca is not 36:34 750'
fails_with "a missing runlevel link fails" 'FAIL 9 etc/runlevels differs from config/runlevels'
check "...and class 16" says 'FAIL layer: etc/runlevels differs from config/runlevels'
check "rc-depend's run/openrc/ is cleaned from the unpacked root (no stray line about it)" not says 'run/openrc'

t power-button
# R152: from 6.18.57 button binds no fixed power button; tiny_power_button is what powers the host off on a press
copy "$C"
unpack "$C"
grep -v '^tiny_power_button$' "$T/r/etc/modules" > "$T/s" && cat "$T/s" > "$T/r/etc/modules"
repack "$C"
ck "$C"
fails_with "an /etc/modules without tiny_power_button fails" 'FAIL 10 /etc/modules lacks'
check "...and class 16" says 'FAIL layer: /etc/modules lacks'
copy "$C"
unpack "$C"
sed 's/^options tiny_power_button power_signal=12$/options tiny_power_button power_signal=30/' \
	"$T/r/etc/modprobe.d/toweros.conf" > "$T/s" && cat "$T/s" > "$T/r/etc/modprobe.d/toweros.conf"
repack "$C"
ck "$C"
fails_with "power_signal=30 (SIGPWR: busybox init halts) fails" 'FAIL 10 modprobe.d/toweros.conf lacks'
copy "$C"
rm -rf "$T/mt" && unsquashfs -n -d "$T/mt" "$REAL/toweros/$ID/modloop.squashfs" > /dev/null 2>&1
m=$(find "$T/mt" -name 'tiny-power-button.ko*' | head -n 1)
check "fixture: the modloop carries tiny-power-button" [ -n "$m" ]
rm -f "$m"
rm -f "$(V "$C")/modloop.squashfs"
# level 3, not 19 (~1 s, not ~13): check.sh runs every check, so its extra FAIL 2 (level) leaves this one standing
mksquashfs "$T/mt" "$(V "$C")/modloop.squashfs" -comp zstd -Xcompression-level 3 -b 1M -noappend -no-progress -quiet -all-root
rm -rf "$T/mt"
resum "$C"
ck "$C"
fails_with "a modloop without tiny-power-button.ko fails" 'FAIL 10 no tiny-power-button.ko in the modloop'

t beszel
# the agent is the beszel module's [fetch]: the base carries every module's, enabled or not, so a replaced binary
# fails class 3 on any site, and class 16 too: the layer checks run the same mod_pins_check (a host build runs them)
copy "$C"
unpack "$C"
BESZEL_VERSION=$(awk -f "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$ROOT/modules/beszel/module.conf" |
	awk -F '\t' '$1 == "fetch" && $2 == "beszel-agent" && $3 == "version" { print $4 }')
check "fixture: modules/beszel/module.conf has the version" [ -n "$BESZEL_VERSION" ]
check "fixture: the base carries the agent" [ -f "$T/r/usr/local/bin/beszel-agent" ]
rm -f "$T/r/usr/local/bin/beszel-agent"
printf '#!/bin/sh\necho "beszel-agent %s"\n' "$BESZEL_VERSION" > "$T/r/usr/local/bin/beszel-agent"
chmod 0755 "$T/r/usr/local/bin/beszel-agent"
repack "$C"
ck "$C"
fails_with "a replaced beszel-agent fails class 3 (even with the right --version)" \
	'check: FAIL 3 module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is not the pinned [0-9a-f]\{64\}$'
check "...and class 16, whether the site enables beszel or not" \
	says 'check: FAIL layer: module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is not the pinned [0-9a-f]\{64\}$'

t fetch-mode-owner
# a pin with its bytes but another mode and owner fails class 3: image.sh lays it with the module's mode, 0:0
copy "$C"
unpack "$C"
chmod 0700 "$T/r/usr/local/bin/beszel-agent"
chown 1:1 "$T/r/usr/local/bin/beszel-agent"
repack "$C"
ck "$C"
fails_with "the agent at 1:1 0700 fails" \
	'check: FAIL 3 module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is 1:1:700, not 0:0:755$'

t fetch-missing
copy "$C"
unpack "$C"
rm -f "$T/r/usr/local/bin/beszel-agent"
repack "$C"
ck "$C"
fails_with "no agent in the base fails" 'check: FAIL 3 module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is missing$'

t second-entry
copy "$C"
realstick "$C"
printf 'title x\nlinux /toweros/%s/vmlinuz\n' "$ID" > "$T/extra.conf"
MTOOLS_SKIP_CHECK=1 mcopy -i "$C/stick.img@@1048576" "$T/extra.conf" "::/loader/entries/toweros-20000101.1.conf"
ck "$C"
fails_with "a second entry in stick.img fails" 'FAIL 12 entries are'

t loader-conf
copy "$C"
realstick "$C"
printf 'timeout 3\n' > "$T/loader.conf"
MTOOLS_SKIP_CHECK=1 mcopy -o -i "$C/stick.img@@1048576" "$T/loader.conf" ::/loader/loader.conf
ck "$C"
fails_with "loader.conf without reboot-on-error fails" 'FAIL 12 loader.conf'

t caps-log
copy "$C"
cp "$REAL/build.log" "$T/build.log"
echo 'caps CapEff=00000000a82425fb loop=0' >> "$T/build.log"
ck "$C" "$T/build.log"
fails_with "a build.log caps line with bit 21 set fails" 'FAIL 13 build.log records a privileged stage'

t modloop-sha
copy "$C"
cp "$REAL/toweros/$ID/modloop.squashfs" "$T/m.sq"
printf 'x' >> "$T/m.sq"
rm -f "$(V "$C")/modloop.squashfs"
mv "$T/m.sq" "$(V "$C")/modloop.squashfs"
resum "$C"
ck "$C"
fails_with "a modloop whose sha differs from the manifest fails" 'FAIL 1 TOWEROS_MODLOOP_SHA256'

t modloop-comp
copy "$C"
rm -rf "$T/mt" && unsquashfs -n -d "$T/mt" "$REAL/toweros/$ID/modloop.squashfs" > /dev/null 2>&1
rm -f "$(V "$C")/modloop.squashfs"
# lz4, not xz: any compressor but zstd fails class 2, and lz4 takes ~1 s, xz ~13
mksquashfs "$T/mt" "$(V "$C")/modloop.squashfs" -comp lz4 -b 1M -noappend -no-progress -quiet -all-root
rm -rf "$T/mt"
resum "$C"
ck "$C"
fails_with "a modloop that is not zstd with 1M blocks fails" 'FAIL 2 modloop.squashfs is not zstd'

# ---------------------------------------------------------------- the release profile (§2.11, R162)
# remodloop DIR LEVEL: the real modloop re-made at zstd LEVEL (1M blocks), resummed (the manifest's sha is stale)
remodloop() {
	rm -rf "$T/mt" && unsquashfs -n -d "$T/mt" "$REAL/toweros/$ID/modloop.squashfs" > /dev/null 2>&1
	rm -f "$(V "$1")/modloop.squashfs"
	mksquashfs "$T/mt" "$(V "$1")/modloop.squashfs" -comp zstd -Xcompression-level "$2" -b 1M -noappend -no-progress -quiet -all-root
	rm -rf "$T/mt"
	resum "$1"
}
t release-fast-modloop
copy "$C"
remodloop "$C" 3
ck "$C"
fails_with "a modloop at zstd level 3 fails" 'FAIL 2 modloop.squashfs is not zstd level 19'

t release-fast-rootfs
copy "$C"
unpack "$C"
repack "$C"
ck "$C"
fails_with "a rootfs.cpio.zst at zstd -3 fails" 'FAIL 3 rootfs.cpio.zst is not zstd -19'

# a dev build of an older commit (build.sh --dev before R162) says TOWEROS_PROFILE=dev: check.sh requires release
t profile-not-release
copy "$C"
sed 's/^TOWEROS_PROFILE=.*/TOWEROS_PROFILE=dev/' "$REAL/toweros/$ID/manifest" > "$T/m"
rm -f "$(V "$C")/manifest"
mv "$T/m" "$(V "$C")/manifest"
resum "$C"
ck "$C"
fails_with "a manifest whose TOWEROS_PROFILE is not release fails" "FAIL 1 TOWEROS_PROFILE is 'dev', not release"

# R175: a build is exactly the seven files; the marker of a pre-R175 (unmirrored) build is no part of a new one
t marker-in-new-build
copy "$C"
: > "$(V "$C")/NOT-MIRRORED"
ck "$C"
fails_with "a version dir with a NOT-MIRRORED marker fails class 11" "FAIL 11 version dir holds \\[NOT-MIRRORED "

# ---------------------------------------------------------------- generation 1 (gen/<id>/ beside the base)
t gen-missing
copy "$C"
rm -rf "$(G "$C")"
ck "$C"
fails_with "a build without gen/<id>/ fails class 11" "FAIL 11 no gen/$ID/"

t gen-sums
copy "$C"
cp "$REAL/gen/$ID/layer.cpio.zst" "$T/l.zst"
printf 'X' | dd of="$T/l.zst" bs=1 seek=100 conv=notrunc 2> /dev/null
cmp -s "$T/l.zst" "$REAL/gen/$ID/layer.cpio.zst" && printf 'Y' | dd of="$T/l.zst" bs=1 seek=100 conv=notrunc 2> /dev/null
check "fixture: one byte of the layer changed" [ "$(cmp -l "$T/l.zst" "$REAL/gen/$ID/layer.cpio.zst" | wc -l)" = 1 ]
rm -f "$(G "$C")/layer.cpio.zst"
mv "$T/l.zst" "$(G "$C")/layer.cpio.zst"
ck "$C"
fails_with "a layer.cpio.zst its SHA256SUMS does not hold fails class 11" "FAIL 11 gen/$ID/SHA256SUMS does not verify"

t gen-base-wrong
copy "$C"
rm -f "$(G "$C")/base"
printf '%s\n' toweros-20000101.1 > "$(G "$C")/base"
gresum "$C"
ck "$C"
fails_with "a gen/<id>/base naming another id fails class 11" "FAIL 11 gen/$ID/base does not hold $ID"

t version-cmdline-site-words
# a site's [kernel] cmdline words are its layer manifest's: an entry's options are those words, then the base's
# cmdline, so a base's cmdline that carries a site's word would repeat it
copy "$C"
printf 'intel_iommu=on %s\n' "$(cat "$REAL/toweros/$ID/cmdline")" > "$T/cl"
rm -f "$(V "$C")/cmdline"
mv "$T/cl" "$(V "$C")/cmdline"
resum "$C"
ck "$C"
fails_with "a version dir cmdline with a site's word fails class 11" 'FAIL 11 cmdline is not config/cmdline'

t layer-manifest-id
# generation 1's id is the build's (image.sh's layer-build --id): the running system's /etc/toweros-manifest says it
copy "$C"
lunpack "$C"
check "fixture: the layer's manifest says $ID" grep -qx "TOWEROS_ID=$ID" "$T/r/etc/toweros-manifest"
sed 's/^TOWEROS_ID=.*/TOWEROS_ID=toweros-20000101.1/' "$T/r/etc/toweros-manifest" > "$T/s" && cat "$T/s" > "$T/r/etc/toweros-manifest"
lrepack "$C"
ck "$C"
fails_with "a layer whose TOWEROS_ID is not the gen id fails class 1" \
	"FAIL 1 /etc/toweros-manifest's TOWEROS_ID is 'toweros-20000101.1', not generation 1's id $ID"

t layer-site-digest
# a layer manifest without its site record gives an empty # layer site= on both sides of class 1's comparison
copy "$C"
lunpack "$C"
check "fixture: the layer's manifest has a # layer site= digest" \
	grep -qx '# layer site=[0-9a-f]\{64\}' "$T/r/etc/toweros-manifest"
sed 's/^# layer site=.*/# layer site=/' "$T/r/etc/toweros-manifest" > "$T/s" && cat "$T/s" > "$T/r/etc/toweros-manifest"
grep -v '^site ' "$T/r/etc/toweros/layer.manifest" > "$T/s" && cat "$T/s" > "$T/r/etc/toweros/layer.manifest"
rm -f "$(G "$C")/layer.manifest"
cp "$T/r/etc/toweros/layer.manifest" "$(G "$C")/layer.manifest"
lrepack "$C"
ck "$C"
fails_with "an empty # layer site= digest fails class 1" \
	"FAIL 1 /etc/toweros-manifest has no # layer line with the layer manifest's site digest"

t builder-drift
# the # builder line records the builder's drift from build/builder.lock (drift=, R191): one without it fails class 1.
# The base cpio's copy of the manifest loses it too, so the two still agree
copy "$C"
unpack "$C"
check "fixture: the base's # builder line ends in drift=" grep -q '^# builder .* drift=[^ ][^ ]*$' "$T/r/etc/toweros-manifest"
sed 's/ drift=[^ ]*$//' "$T/r/etc/toweros-manifest" > "$T/s" && cat "$T/s" > "$T/r/etc/toweros-manifest"
repack "$C"
rm -f "$(V "$C")/manifest"
sed 's/ drift=[^ ]*$//' "$REAL/toweros/$ID/manifest" > "$(V "$C")/manifest"
resum "$C"
ck "$C"
fails_with "a # builder line without drift= fails class 1" 'FAIL 1 no complete # builder line'
check "...the two manifests still agree" not says "FAIL 1 toweros/$ID/manifest differs"

t base-epoch
# TOWEROS_EPOCH is the build instant (image.sh's SOURCE_DATE_EPOCH): a host building a layer of the base passes it
copy "$C"
sed 's/^TOWEROS_EPOCH=.*/TOWEROS_EPOCH=1/' "$REAL/toweros/$ID/manifest" > "$T/m"
rm -f "$(V "$C")/manifest"
mv "$T/m" "$(V "$C")/manifest"
resum "$C"
ck "$C"
fails_with "a TOWEROS_EPOCH that is not the build date in seconds fails class 1" \
	"FAIL 1 TOWEROS_EPOCH '1' is not the build date"

t untouched
check "the real build was never modified" sh -c "cd '$REAL/toweros/$ID' && sha256sum -c SHA256SUMS > /dev/null"
check "...nor its generation" sh -c "cd '$REAL/gen/$ID' && sha256sum -c SHA256SUMS > /dev/null"

finish
