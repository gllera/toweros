#!/bin/sh
# tests/layer.test.sh: the layer builder (R171), rootfs/usr/lib/toweros/layer.sh and rootfs/usr/libexec/toweros/
# layer-build. layer_need_packages against a fake lib/apk/db/installed; features_csv and layer_toweros_manifest against
# fixture files; state_files, the diff, the cpio, verify and the CLI against a fake base root (busybox, chroot-able;
# tests/layerlib.sh). The checks the CLI runs on every layer (layer-checks.sh) are tests/layer-checks.test.sh's.
# Runs as root in the builder image (zstd, BusyBox cpio):
# docker run --rm --network none -v "$PWD":/w:ro toweros-builder:test sh /w/tests/run.sh layer
# Env: TW_LAYER_LIB the file under test (default the repo's).
# shellcheck shell=sh disable=SC2016,SC2034,SC2154,SC1090,SC1091,SC2015
. "$(dirname "$0")/harness.sh"
require "run it in the builder image" zstd cpio
require_root "the layer builder chowns to 0:0 and chroots"

TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
. "$ROOT/rootfs/usr/lib/toweros/site.sh"
. "$ROOT/rootfs/usr/lib/toweros/sections.sh"
. "$ROOT/rootfs/usr/lib/toweros/modules.sh"
. "${TW_LAYER_LIB:-$ROOT/rootfs/usr/lib/toweros/layer.sh}"
. "$(dirname "$0")/layerlib.sh"

R=$T/root
# db NAME…: R's lib/apk/db/installed lists NAME… (each at version 1-r0)
db() { mkdir -p "$R/lib/apk/db"; for _p; do printf 'P:%s\nV:1-r0\nA:x86_64\n\n' "$_p"; done > "$R/lib/apk/db/installed"; }

# ------------------------------------------------------------------------ the packages a module needs
t need-packages
rm -rf "$R"; db busybox musl zlib
layer_need_packages "$R" alpha zlib busybox > "$T/out" 2> "$T/err"
check "every package listed: rc 0" [ $? -eq 0 ]
check "every package listed: no output" test ! -s "$T/out" -a ! -s "$T/err"
layer_need_packages "$R" alpha > "$T/out" 2> "$T/err"
check "no package: rc 0" [ $? -eq 0 ]
layer_need_packages "$R" alpha zlib a-pkg b-pkg > "$T/out" 2> "$T/err"
check "two missing: rc 2" [ $? -eq 2 ]
check "two missing: one line naming the module and both, in order" eq "$(cat "$T/err")" \
	'layer: module alpha needs a-pkg b-pkg: build a base with them'
check "two missing: nothing on stdout" [ ! -s "$T/out" ]
layer_need_packages "$R" alpha zli > /dev/null 2> "$T/err"
check "a name is matched whole (zli is not zlib)" [ $? -eq 2 ]
rm -f "$R/lib/apk/db/installed"
layer_need_packages "$R" alpha zlib > /dev/null 2> "$T/err"
check "a root with no apk db: rc 2, every package missing" eq "$?:$(cat "$T/err")" \
	'2:layer: module alpha needs zlib: build a base with them'

# ------------------------------------------------------------------------------------------- features_csv
t features_csv
# FILE: the layer's etc/toweros-features (sections.sh renders it from the enabled modules)
printf 'samba=0\nnfs=1\n' > "$T/features"
check "features_csv lists the switched-on names" eq "$(features_csv "$T/features")" nfs
printf 'samba=1\ntailscale=0\nnfs=1\n' > "$T/features"
check "features_csv joins with commas in file order" eq "$(features_csv "$T/features")" samba,nfs
printf '# c\n\n  samba=1  \nnfs=1 # on\nx=10\n' > "$T/features"
check "features_csv drops comments, blanks and padding; =10 is not =1" eq "$(features_csv "$T/features")" samba,nfs
printf 'samba=0\n' > "$T/features"
check "features_csv: none switched on: an empty line" eq "$(features_csv "$T/features"; echo "rc $?")" "
rc 0"
features_csv "$T/nosuch" > "$T/out" 2> /dev/null
check "features_csv: an unreadable file: rc 1, nothing on stdout" eq "$?:$(cat "$T/out")" 1:

# ------------------------------------------------------------------------------------------- layer_toweros_manifest
# gen_want SITEDIGEST [FEATURES [UPSTREAM-LINE]]: BASEMAN as generation toweros-20261209.1's
gen_want() {
	printf '%s\n' "$BASEMAN" | awk -v s="$1" -v f="${2-}" -v u="${3-}" '
		NR == 1 { print "TOWEROS_ID=toweros-20261209.1"; print "TOWEROS_BASE=toweros-20261205.1"; next }
		/^TOWEROS_FEATURES=/ { print "TOWEROS_FEATURES=" f; next }
		/^# builder / { if (u != "") print u; print "# layer site=" s }
		{ print }'
}
t toweros-manifest
printf '%s\n' "$BASEMAN" > "$T/bm"
printf 'samba=1\ntailscale=0\nnfs=1\n' > "$T/feat"
printf '# towerOS layer manifest\nbase toweros-20261205.1\nsite %s\nepoch 1\ncmdline \n' "$(hex64 2)" > "$T/lm"
layer_toweros_manifest "$T/bm" toweros-20261209.1 "$T/feat" "$T/lm" > "$T/out" 2> "$T/err"
check 'layer_toweros_manifest: rc 0, no stderr' eq "$?:$(cat "$T/err")" 0:
check "the base's lines, with the id, the base, the features and the site digest" \
	eq "$(cat "$T/out")" "$(gen_want "$(hex64 2)" samba,nfs)"
printf 'fetch beszel-agent 0.21.2 /usr/local/bin/beszel-agent %s %s\n' "$(hex64 3)" "$(hex64 4)" >> "$T/lm"
layer_toweros_manifest "$T/bm" toweros-20261209.1 "$T/feat" "$T/lm" > "$T/out"
check "a beszel-agent fetch record: the # upstream line before the # layer one" eq "$(cat "$T/out")" \
	"$(gen_want "$(hex64 2)" samba,nfs "# upstream beszel-agent 0.21.2 binary=$(hex64 4) tarball=$(hex64 3)")"
# a root that already carries a layer (a build's root before its base and layer were split): replaced, not doubled
printf '%s\n' "$BASEMAN" | awk -v u="# upstream beszel-agent 0.1.0 binary=$(hex64 5) tarball=$(hex64 6)" \
	-v l="# layer site=$(hex64 7) layer=$(hex64 8)" '
	NR == 1 { print; print "TOWEROS_BASE=toweros-20261101.1"; next }
	/^TOWEROS_FEATURES=/ { print "TOWEROS_FEATURES=nfs"; next }
	/^# builder / { print u; print l }
	{ print }' > "$T/bm2"
printf 'samba=0\nnfs=0\n' > "$T/feat"
layer_toweros_manifest "$T/bm2" toweros-20261209.1 "$T/feat" "$T/lm" > "$T/out"
check "a base's TOWEROS_BASE, features, # upstream and # layer lines are replaced, not doubled" eq "$(cat "$T/out")" \
	"$(gen_want "$(hex64 2)" "" "# upstream beszel-agent 0.21.2 binary=$(hex64 4) tarball=$(hex64 3)")"
printf 'TOWEROS_ID=toweros-20261205.1\n# pkg busybox\n' > "$T/bm3"
layer_toweros_manifest "$T/bm3" toweros-20261209.1 "$T/feat" "$T/lm" > "$T/out"
check "no TOWEROS_FEATURES in the base: the layer's right after TOWEROS_BASE; no # builder: the layer's lines last" \
	eq "$(cat "$T/out")" "TOWEROS_ID=toweros-20261209.1
TOWEROS_BASE=toweros-20261205.1
TOWEROS_FEATURES=
# pkg busybox
# upstream beszel-agent 0.21.2 binary=$(hex64 4) tarball=$(hex64 3)
# layer site=$(hex64 2)"
printf 'TOWEROS_BUILD_DATE=x\n# pkg busybox\n' > "$T/bm3"
layer_toweros_manifest "$T/bm3" toweros-20261209.1 "$T/feat" "$T/lm" > "$T/out" 2> /dev/null
check 'a base manifest with no TOWEROS_ID: rc 1, nothing on stdout' eq "$?:$(cat "$T/out")" 1:
layer_toweros_manifest "$T/bm" toweros-20261209.1 "$T/nosuch" "$T/lm" > "$T/out" 2> /dev/null
check 'an unreadable features file: rc 1, nothing on stdout' eq "$?:$(cat "$T/out")" 1:
layer_toweros_manifest "$T/bm" toweros-20261209.1 "$T/feat" "$T/nosuch" > "$T/out" 2> /dev/null
check 'an unreadable layer manifest: rc 1, nothing on stdout' eq "$?:$(cat "$T/out")" 1:

# ------------------------------------------------------------------------------------------- state_files
t state_files
SF=$T/sf
rm -rf "$SF"; mkdir -p "$SF/usr/share/toweros" "$SF/var/log"
printf 'nvme/sys/log /var/log\nnvme/sys/qemu /etc/libvirt/qemu\n' > "$SF/usr/share/toweros/state-mounts"
mkdir -p "$SF/var/log/sub"; chmod 0750 "$SF/var/log/sub"
state_files "$SF"
check 'state_files: rc 0' [ $? -eq 0 ]
check 'state_files: the skel' eq "$(cat "$SF/usr/share/toweros/state-skel")" "$(stat -c '%a %u %g' "$SF/var/log") /var/log
750 0 0 /var/log/sub
755 0 0 /etc/libvirt/qemu"
check 'state_files: 0644 0:0' eq "$(stat -c '%a %u:%g' "$SF/usr/share/toweros/state-skel")" '644 0:0'
printf 'x /../../out\n' > "$SF/usr/share/toweros/state-mounts"
state_files "$SF" 2> "$T/err"
check 'state_files: a mountpoint outside the root: rc 2' [ $? -eq 2 ]
printf 'x rel/path\n' > "$SF/usr/share/toweros/state-mounts"
state_files "$SF" 2> "$T/err"
check 'state_files: a relative mountpoint: rc 2' [ $? -eq 2 ]

# ------------------------------------------------------------------------------------------- the CLI
unpack() { # unpack DEST: the base with the layer over it
	rm -rf "$1"; mkdir -p "$1"; cp -a "$B/." "$1/"
	zstd -dc "$OUTD/layer.cpio.zst" | (cd "$1" && cpio -idmu 2> /dev/null)
}

t build
mkbase; mksite
lb > "$T/o" 2> "$T/e"
check 'layer-build: rc 0' [ $? -eq 0 ]
check 'no stderr' test ! -s "$T/e"
zstd -dc "$OUTD/layer.cpio.zst" | cpio -it 2> /dev/null > "$T/names"
check 'the cpio lists etc/a b.conf' grep -qx 'etc/a b.conf' "$T/names"
check 'the cpio lists etc/hostname' grep -qx 'etc/hostname' "$T/names"
check 'the cpio lists the in-layer manifest' grep -qx 'etc/toweros/layer.manifest' "$T/names"
check 'the cpio lists the site copy' grep -qx 'etc/toweros/site/system.conf' "$T/names"
check 'no unchanged base path' not grep -qx -e 'etc/passwd' -e 'bin/busybox' -e 'etc/motd' -e 'lib' "$T/names"
zstd -dc "$OUTD/layer.cpio.zst" | cpio -itv 2> /dev/null > "$T/long"
check 'every mtime is the epoch' eq "$(grep -vc '2023-11-14 22:13:20' "$T/long")" 0
mkdir -p "$T/ext"
zstd -dc "$OUTD/layer.cpio.zst" | (cd "$T/ext" && cpio -idm etc/toweros/layer.manifest 2> /dev/null)
check 'the in-layer manifest is the manifest' cmp -s "$T/ext/etc/toweros/layer.manifest" "$OUTD/layer.manifest"
check 'manifest header' eq "$(sed -n 1,4p "$OUTD/layer.manifest" | sed 's/^site .*/site X/')" '# towerOS layer manifest
base toweros-20261205.1
site X
epoch 1700000000'
check 'manifest cmdline line' grep -qx 'cmdline ' "$OUTD/layer.manifest"
check 'a space in a path survives the manifest' grep -q '^path f 0644 0:0 [0-9a-f]\{64\} etc/a b.conf$' "$OUTD/layer.manifest"
check 'the manifest has no record for itself' not grep -q '^path .* etc/toweros/layer.manifest$' "$OUTD/layer.manifest"
check 'boot-only: interfaces' grep -qx 'boot-only etc/network/interfaces' "$OUTD/layer.manifest"
check 'boot-only: host.conf' grep -qx 'boot-only etc/toweros/host.conf' "$OUTD/layer.manifest"
check 'boot-only: not a plain file' not grep -qx 'boot-only etc/hostname' "$OUTD/layer.manifest"
check 'the site hash is a sha256' grep -q '^site [0-9a-f]\{64\}$' "$OUTD/layer.manifest"
check 'no .tmp left' test ! -e "$OUTD/.tmp"
check 'no scratch left' test -z "$(ls -A "$SCR")"
check 'the base is untouched (no hostname)' test ! -e "$B/etc/hostname"
unpack "$T/up"
layer_verify "$T/up" "$OUTD/layer.manifest" 2> "$T/e"
check 'layer_verify passes on base + layer' [ $? -eq 0 ]
echo x >> "$T/up/etc/hostname"
layer_verify "$T/up" "$OUTD/layer.manifest" 2> "$T/e"
check 'layer_verify fails after a byte changes: rc 1' [ $? -eq 1 ]
check 'layer_verify names the path' eq "$(cat "$T/e")" 'layer: /etc/hostname differs from the layer manifest'
rm -f "$T/up/etc/a b.conf"
layer_verify "$T/up" "$OUTD/layer.manifest" 2> "$T/e"
check 'layer_verify: a missing path differs too' grep -qx 'layer: /etc/a b.conf differs from the layer manifest' "$T/e"
layer_verify "$T/up" "$T/none" 2> "$T/e"
check 'layer_verify: a manifest it cannot read: rc 1' [ $? -eq 1 ]
check '...the line' eq "$(cat "$T/e")" "layer: cannot read $T/none"

t records
# a path record's one formatter (layer_rec, layer_verify's listing) and one parser (layer_recs)
RR=$T/rr
rm -rf "$RR"; mkdir -p "$RR/etc/d"
printf 'root:$6$salt$hash:19000:0:::::\nsmb:!:19000:0:99999:7:::\n' > "$RR/etc/shadow"
chown 0:42 "$RR/etc/shadow" && chmod 0640 "$RR/etc/shadow"
echo x > "$RR/etc/f" && chmod 0600 "$RR/etc/f"
ln -s f "$RR/etc/l"
LOCKED=$(printf 'root:*::0:::::\nsmb:!:19000:0:99999:7:::\n' | sha256sum)
for p in etc etc/d etc/f etc/l etc/shadow; do echo "path $(layer_rec "$RR" "$p") $p"; done > "$T/rm"
check 'layer_rec: etc/shadow, root locked as every layer holds it' grep -qx "path f 0640 0:42 ${LOCKED%% *} etc/shadow" "$T/rm"
check '...a link: its target' grep -qx 'path l 0777 0:0 f etc/l' "$T/rm"
layer_verify "$RR" "$T/rm" 2> "$T/e"
check 'layer_verify holds a root to its layer_rec records, etc/shadow alike: rc 0' [ $? -eq 0 ]
printf '%s\n' '# towerOS layer manifest' 'base x' 'path f 0644 0:0 abc etc/a  b.conf' 'boot-only etc/x' 'path f 0644' \
	'path d 0755 0:0 - etc' > "$T/m"
check 'layer_recs: "TYPE MODE UID:GID X<TAB>PATH" each, in order (PATH the rest of the line), a short one skipped' \
	eq "$(layer_recs "$T/m")" "$(printf 'f 0644 0:0 abc\tetc/a  b.conf\nd 0755 0:0 -\tetc')"
check '...P: its fields alone' eq "$(layer_recs "$T/m" 'etc/a  b.conf')" 'f 0644 0:0 abc'
check '...P it has no record of: nothing' eq "$(layer_recs "$T/m" etc/x)" ''
layer_recs "$T/none" > "$T/o"
check '...a MANIFEST it cannot read: rc 1' [ $? -eq 1 ]
layer_recs /proc/self/mem > "$T/o"
check '...a read error: rc 1, never a short list' [ $? -eq 1 ]

t determinism
mkbase; mksite
lb > /dev/null 2>&1
cp "$OUTD/layer.cpio.zst" "$T/c1"; cp "$OUTD/layer.manifest" "$T/m1"
"$SLEEP_BIN" 1.1
touch "$SITE/rootfs/etc/a b.conf" "$SITE/system.conf"
rm -rf "$OUTD"
lb > /dev/null 2>&1
check 'two runs: identical cpio.zst' cmp -s "$T/c1" "$OUTD/layer.cpio.zst"
check 'two runs: identical manifest' cmp -s "$T/m1" "$OUTD/layer.manifest"

t boot-only
# layer-build's one pattern, whose paths a live switch refuses to write ("takes a reboot"): what only the boot reads.
# A site file at each such path, and at neighbours that stay live; etc/localtime is the [host] timezone's (the base
# has none, so every layer carries it). The live ones: the sysctl files (the switch's sysctl effect applies every
# file the sysctl service reads), udev's hwdb.d (only udevadm hwdb --update reads it, which nothing runs) and the
# dirs neither kmod nor udevd reads, and usr/lib/firmware/ (the image's /lib is a directory of its own, and no entry
# may set a firmware_class.path, lib.sh's opt_refused: nothing reads it); lib/firmware/ is the kernel's loader's, read when a driver probes. The
# programs the boot machinery's init scripts run (early, bless, backstop, import-hdd: nothing else runs them),
# etc/rc.conf and etc/rc.conf.d/ (OpenRC sources both: the cgroups service reads its cgroup keys at boot alone) and
# etc/zfs/vdev_id.conf (udev's vdev_id helper, as a device is added: udev's rules' class) are boot-only; another
# program of usr/libexec/toweros/ is not. The boot machinery's services' init scripts and conf.d files are, each
# under NAME.anything too (OpenRC reads a conf.d/NAME.RUNLEVEL in place of conf.d/NAME; init.d/NAME.X is NAME
# multiplexed); another name is not (watchdog's own conf.d variants are base_timers' refusals, base-policy)
BO_ON='etc/modules etc/modules-load.d/site.conf lib/modules-load.d/site.conf usr/lib/modules-load.d/site.conf
lib/modprobe.d/site.conf usr/lib/modprobe.d/site.conf usr/local/lib/modprobe.d/site.conf
etc/udev/udev.conf etc/udev/hwdb.bin usr/lib/udev/rules.d/99-site.rules usr/local/lib/udev/rules.d/99-site.rules
usr/lib/udev/hwdb.bin etc/timezone etc/fstab usr/share/toweros/bootstrap-modules
lib/firmware/site.fw usr/libexec/toweros/early usr/libexec/toweros/import-hdd etc/rc.conf etc/zfs/vdev_id.conf
etc/rc.conf.d/site.conf etc/conf.d/networking etc/conf.d/networking.default etc/conf.d/zfs-import-hdd.sysinit
etc/conf.d/toweros-early.x etc/init.d/tower-state.x etc/conf.d/tower-state'
BO_OFF='etc/sysctl.d/99-site.conf lib/sysctl.d/site.conf usr/lib/sysctl.d/site.conf etc/udev/hwdb.d/site.hwdb
usr/lib/udev/hwdb.d/site.hwdb lib/udev/rules.d/99-site.rules usr/local/etc/modprobe.d/site.conf
usr/lib/firmware/site.fw usr/lib/udev/site-helper etc/modules.bak usr/share/toweros/site.list
usr/libexec/toweros/site-tool usr/libexec/toweros/early.bak etc/rc.conf.bak etc/zfs/zed.d/site.rc
etc/conf.d/networkingx etc/init.d/watchdogs etc/conf.d/site etc/rc.conf.dx'
mkbase; mksite
for p in $BO_ON $BO_OFF; do mkdir -p "$SITE/rootfs/${p%/*}" && echo '# site' > "$SITE/rootfs/$p"; done
# bless and backstop: the base's own, a line added (base_timers reads their constants from the layer's root)
for p in usr/libexec/toweros/bless usr/libexec/toweros/backstop; do
	mkdir -p "$SITE/rootfs/${p%/*}" && { cat "$B/$p" && echo '# site'; } > "$SITE/rootfs/$p"
done
{ cat "$B/etc/modules"; echo nct6775; } > "$SITE/rootfs/etc/modules"
for p in lib/modprobe.d/site.conf usr/lib/modprobe.d/site.conf usr/local/lib/modprobe.d/site.conf \
	usr/local/etc/modprobe.d/site.conf; do
	echo 'options nct6775 force_id=0xd420' > "$SITE/rootfs/$p"
done
for p in lib/sysctl.d/site.conf usr/lib/sysctl.d/site.conf etc/sysctl.d/99-site.conf; do
	echo 'vm.swappiness = 10' > "$SITE/rootfs/$p"
done
lb > "$T/o" 2> "$T/e"
check 'boot-only: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
for p in $BO_ON etc/localtime etc/network/interfaces etc/udev/rules.d/70-toweros-net.rules etc/toweros/host.conf \
	usr/libexec/toweros/bless usr/libexec/toweros/backstop; do
	check "boot-only: $p" grep -qx "boot-only $p" "$OUTD/layer.manifest"
done
for p in $BO_OFF etc/hostname; do
	check "live, no boot-only record: $p" not grep -qx "boot-only $p" "$OUTD/layer.manifest"
done
# nothing at run time reads etc/toweros/pools (tower-init takes each layout as its own arguments)
check 'live, no boot-only record: etc/toweros/pools' not grep -qx 'boot-only etc/toweros/pools' "$OUTD/layer.manifest"
check '... though the layer carries it' grep -q ' etc/toweros/pools$' "$OUTD/layer.manifest"
check 'a dir the pattern names files under is no boot-only path itself' \
	not grep -qx -e 'boot-only etc/modules-load.d' -e 'boot-only usr/lib/udev/rules.d' "$OUTD/layer.manifest"
# but a modprobe.d dir's own path is (kmod reads a file there as a config file: the base's policy refuses one, so a
# layer can only make the dir)
for p in lib/modprobe.d usr/lib/modprobe.d usr/local/lib/modprobe.d; do
	check "boot-only: $p, the path itself" grep -qx "boot-only $p" "$OUTD/layer.manifest"
done

# xman: the layer's etc/toweros-manifest, unpacked into $T/ext
xman() { rm -rf "$T/ext"; mkdir -p "$T/ext"; zstd -dc "$OUTD/layer.cpio.zst" | (cd "$T/ext" && cpio -idm etc/toweros-manifest 2> /dev/null); }
XM=$T/ext/etc/toweros-manifest

t manifest-in-layer
# the running system's /etc/toweros-manifest is the generation's: a path of the layer, over the base's
mkbase; mksite
lb > "$T/o" 2> "$T/e"
check 'manifest-in-layer: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/e"
xman
SD=$(sed -n 's/^site //p' "$OUTD/layer.manifest")
check "the base's lines as generation $GENID's: its id, the base, the layer's features and site digest" \
	eq "$(cat "$XM")" "$(gen_want "$SD")"
check 'TOWEROS_ID is the generation, the first line' eq "$(sed -n 1p "$XM")" "TOWEROS_ID=$GENID"
check "TOWEROS_BASE is the base's id, right after" eq "$(sed -n 2p "$XM")" 'TOWEROS_BASE=toweros-20261205.1'
check "the base's TOWEROS_INPUTS_DATE, unchanged" grep -qx 'TOWEROS_INPUTS_DATE=2023-11-14T21:58:01Z' "$XM"
check "the base's # pkg lines, unchanged" eq "$(grep '^# pkg ' "$XM")" "$(grep '^# pkg ' "$B/etc/toweros-manifest")"
check "the base's TOWEROS_EPOCH, unchanged" grep -qx "TOWEROS_EPOCH=$EPOCH" "$XM"
check 'one # layer line, the site digest alone (the layer cannot hold its own sha256)' \
	eq "$(grep '^# layer ' "$XM")" "# layer site=$SD"
check 'a path record of the layer manifest, 0644 0:0' \
	grep -qx "path f 0644 0:0 $(sha256sum < "$XM" | cut -d' ' -f1) etc/toweros-manifest" "$OUTD/layer.manifest"
check "the base's own manifest is untouched" eq "$(cat "$B/etc/toweros-manifest")" "$BASEMAN"
unpack "$T/up"
check 'base + layer: the root says the generation' eq "$(sed -n 's/^TOWEROS_ID=//p' "$T/up/etc/toweros-manifest")" "$GENID"

t manifest-features
# TOWEROS_FEATURES is the layer's etc/toweros-features (the enabled modules), not the base's
mkbase; mksite
mkdir -p "$SH_/modules/samba" "$B/usr/share/toweros/modules/samba"
printf '[module]\n' > "$SH_/modules/samba/module.conf"
cp "$SH_/modules/samba/module.conf" "$B/usr/share/toweros/modules/samba/module.conf"
printf '[module samba]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'manifest-features: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
xman
check 'samba enabled: TOWEROS_FEATURES=samba' grep -qx 'TOWEROS_FEATURES=samba' "$XM"
check 'one TOWEROS_FEATURES line' eq "$(grep -c '^TOWEROS_FEATURES=' "$XM")" 1
rm -rf "$SH_/modules/samba"

t manifest-upstream
# the beszel agent's pin when the site enables the module that fetches it: the layer's fetch record, as image.sh
# wrote it into the combined root's manifest before
upfx() {
	mkbase; mksite
	mkdir -p "$SH_/modules/agent" "$B/usr/share/toweros/modules/agent" "$B/usr/local/bin"
	printf 'the agent\n' > "$B/usr/local/bin/beszel-agent"
	chmod 0755 "$B/usr/local/bin/beszel-agent"
	XS=$(sha256sum < "$B/usr/local/bin/beszel-agent" | cut -d' ' -f1)
	printf '[module]\n[fetch beszel-agent]\nurl = https://example.invalid/agent.tar.gz\nsha256 = %s\nextract = beszel-agent\nextract-sha256 = %s\nto = /usr/local/bin/beszel-agent\nmode = 0755\nversion = 0.21.2\n' \
		"$(hex64 3)" "$XS" > "$SH_/modules/agent/module.conf"
	cp "$SH_/modules/agent/module.conf" "$B/usr/share/toweros/modules/agent/module.conf"
}
upfx
lb > "$T/o" 2> "$T/e"
check 'the module not enabled: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
xman
check 'the module not enabled: no # upstream line' not grep -q '^# upstream ' "$XM"
upfx
printf '[module agent]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'the module enabled: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
xman
check 'the module enabled: the # upstream line, before # layer and # builder' eq "$(cat "$XM")" \
	"$(gen_want "$(sed -n 's/^site //p' "$OUTD/layer.manifest")" "" "# upstream beszel-agent 0.21.2 binary=$XS tarball=$(hex64 3)")"
rm -rf "$SH_/modules/agent"

t perms
mkbase; mksite
echo '0600 etc/a b.conf' > "$SITE/perms"
lb > /dev/null 2> "$T/e"
check 'perms: rc 0' [ $? -eq 0 ]
check 'perms: the path record shows 0600' grep -q '^path f 0600 0:0 [0-9a-f]\{64\} etc/a b.conf$' "$OUTD/layer.manifest"

t site-modes
# the stick's FAT keeps no modes, so a site's own files take theirs from perms alone: every file 0644, then perms
mkbase; mksite
mkdir -p "$SITE/rootfs/usr/local/sbin"
printf '#!/bin/sh\n' > "$SITE/rootfs/usr/local/sbin/site-report"
chmod 0755 "$SITE/rootfs/usr/local/sbin/site-report"
lb > "$T/o" 2> "$T/e"
check 'site-modes: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check 'a rootfs/ file at 0755 with no perms line: 0644' \
	grep -q '^path f 0644 0:0 [0-9a-f]\{64\} usr/local/sbin/site-report$' "$OUTD/layer.manifest"
check 'its copy in etc/toweros/site/: 0644' \
	grep -q '^path f 0644 0:0 [0-9a-f]\{64\} etc/toweros/site/rootfs/usr/local/sbin/site-report$' "$OUTD/layer.manifest"
echo '0750 /usr/local/sbin/site-report' > "$SITE/perms"
rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check 'with a perms line: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check "with a perms line: perms' mode" \
	grep -q '^path f 0750 0:0 [0-9a-f]\{64\} usr/local/sbin/site-report$' "$OUTD/layer.manifest"
check 'with a perms line: the copy in etc/toweros/site/ stays 0644' \
	grep -q '^path f 0644 0:0 [0-9a-f]\{64\} etc/toweros/site/rootfs/usr/local/sbin/site-report$' "$OUTD/layer.manifest"

t site-modes-fat
# one site source with every file 0600 and every dir 0700 (the stick as toweros-early mounts it: fmask=0177,
# dmask=0077), at 0644/0755 and at 0755/0755 (a git checkout's two modes): the same layer, byte for byte
fatsite() { # fatsite FILEMODE DIRMODE
	mkbase; mksite
	mkdir -p "$SITE/rootfs/usr/local/sbin" "$SITE/modules/svc/files/etc/init.d"
	printf '#!/bin/sh\n' > "$SITE/rootfs/usr/local/sbin/site-report"
	echo '0700 /usr/local/sbin/site-report' > "$SITE/perms"
	printf '[module]\n[service svc]\nrunlevel = default\n' > "$SITE/modules/svc/module.conf"
	printf '#!/bin/sh\n' > "$SITE/modules/svc/files/etc/init.d/svc"
	echo c > "$SITE/modules/svc/files/etc/svc.conf"
	echo '0755 etc/init.d/svc' > "$SITE/modules/svc/perms"
	printf 'checks() { :; }\n' > "$SITE/checks.sh"
	printf '[module svc]\n' >> "$SITE/system.conf"
	find "$SITE" -type f -exec chmod "$1" {} +
	find "$SITE" -type d -exec chmod "$2" {} +
}
n=0
for fm in '0600 0700' '0644 0755' '0755 0755'; do
	n=$((n + 1))
	# shellcheck disable=SC2086 # the two modes
	fatsite $fm
	lb > "$T/o" 2> "$T/e"
	check "site files and dirs at $fm: rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
	cp "$OUTD/layer.cpio.zst" "$T/c$n"
	cp "$OUTD/layer.manifest" "$T/m$n"
done
check 'files 0600, dirs 0700 (the stick) and 0644/0755: the same cpio.zst' cmp -s "$T/c1" "$T/c2"
check 'files 0600, dirs 0700 (the stick) and 0755/0755: the same cpio.zst' cmp -s "$T/c1" "$T/c3"
check 'files 0600, dirs 0700 (the stick) and 0644/0755: the same layer manifest' cmp -s "$T/m1" "$T/m2"
check 'files 0600, dirs 0700 (the stick) and 0755/0755: the same layer manifest' cmp -s "$T/m1" "$T/m3"
check "the site's script: its perms line's 0700" grep -q '^path f 0700 0:0 [0-9a-f]\{64\} usr/local/sbin/site-report$' "$T/m1"
check "the site module's init script: its perms line's 0755" grep -q '^path f 0755 0:0 [0-9a-f]\{64\} etc/init.d/svc$' "$T/m1"
check "the site module's other file: 0644" grep -q '^path f 0644 0:0 [0-9a-f]\{64\} etc/svc.conf$' "$T/m1"
check 'every file of etc/toweros/site/ is 0644 0:0' eq "$(grep ' etc/toweros/site/' "$T/m1" | grep '^path f ' | grep -vc '^path f 0644 0:0 ')" 0
check "every dir the site's source makes is 0755 0:0" \
	eq "$(grep -E '^path d [^ ]+ [^ ]+ - (usr/local|etc/toweros/site)(/.*)?$' "$T/m1" | cut -d' ' -f3,4 | sort -u)" '0755 0:0'

t upstream-modes
# an upstream module (the base's, as git checked it out) keeps its files' exec bit
mkbase; mksite
mkdir -p "$SH_/modules/up/files/etc/init.d" "$B/usr/share/toweros/modules/up"
printf '[module]\n[service up]\nrunlevel = default\n' > "$SH_/modules/up/module.conf"
cp "$SH_/modules/up/module.conf" "$B/usr/share/toweros/modules/up/module.conf"
printf '#!/bin/sh\n' > "$SH_/modules/up/files/etc/init.d/up"
chmod 0755 "$SH_/modules/up/files/etc/init.d/up"
printf '[module up]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'upstream-modes: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check "an upstream module's file with the exec bit: 0755" grep -q '^path f 0755 0:0 [0-9a-f]\{64\} etc/init.d/up$' "$OUTD/layer.manifest"
rm -rf "$SH_/modules/up"

t site-modules
mkbase; mksite
printf '[module svc]\n[kernel]\ncmdline = quiet splash\n' >> "$SITE/system.conf"
mkdir -p "$SITE/modules/svc/files/etc/init.d"
printf '[module]\n[service svc]\nrunlevel = default\nrestart-on = /etc/svc.conf\n' > "$SITE/modules/svc/module.conf"
printf '#!/bin/sh\n' > "$SITE/modules/svc/files/etc/init.d/svc"; chmod 0755 "$SITE/modules/svc/files/etc/init.d/svc"
echo c > "$SITE/modules/svc/files/etc/svc.conf"
lb > /dev/null 2> "$T/e"
check "modules: a site module's init script without a perms line: rc 2 (its exec bit does not count)" [ $? -eq 2 ]
check 'modules: the service line' grep -qx 'layer: module svc: \[service svc\]: /etc/init.d/svc is not an executable file' "$T/e"
echo '0755 /etc/init.d/svc' > "$SITE/modules/svc/perms"
lb > /dev/null 2> "$T/e"
check 'modules: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/e"
check "modules: the init script has its perms line's mode" grep -q '^path f 0755 0:0 [0-9a-f]\{64\} etc/init.d/svc$' "$OUTD/layer.manifest"
check 'modules: the service record' grep -qx 'service default svc' "$OUTD/layer.manifest"
check 'modules: the restart record' grep -qx 'restart svc svc /etc/svc.conf' "$OUTD/layer.manifest"
check "modules: the module's own init script, a full restart (restart-full)" \
	grep -qx 'restart-full svc svc /etc/init.d/svc' "$OUTD/layer.manifest"
check 'modules: no other restart record' eq "$(grep -c '^restart' "$OUTD/layer.manifest")" 2
check 'modules: the runlevel link is a path record' grep -qx 'path l 0777 0:0 /etc/init.d/svc etc/runlevels/default/svc' "$OUTD/layer.manifest"
check 'modules: the cmdline line' grep -qx 'cmdline quiet splash' "$OUTD/layer.manifest"

t escape
mkbase; mksite
mkdir -p "$SITE/modules/esc" "$SITE/rootfs/etc/toweros"
printf '[module]\n' > "$SITE/modules/esc/module.conf"
printf 'rm -rf /etc/toweros\nln -s /etc /etc/toweros\n' > "$SITE/modules/esc/render.sh"
printf '[module esc]\n' >> "$SITE/system.conf"
echo x > "$SITE/rootfs/etc/toweros/x"
lb > "$T/o" 2> "$T/e"
check 'escape: rc 2' [ $? -eq 2 ]
check 'escape: the gate refused the file' grep -qx 'layer: /etc/toweros/x is outside the staged root' "$T/e"
check "escape: the container's /etc/x is absent" test ! -e /etc/x
check 'escape: OUT untouched' noout

t delete
mkbase; mksite
mkdir -p "$SITE/modules/del"
printf '[module]\n' > "$SITE/modules/del/module.conf"
echo 'rm -f /etc/motd' > "$SITE/modules/del/render.sh"
printf '[module del]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'delete: rc 2' [ $? -eq 2 ]
check 'delete: message' grep -qx 'layer: would delete /etc/motd' "$T/e"
check 'delete: OUT untouched' noout

t runtime
mkbase; mksite
mkdir -p "$SITE/rootfs/tmp"; echo x > "$SITE/rootfs/tmp/x"
lb > "$T/o" 2> "$T/e"
check 'runtime: rc 2' [ $? -eq 2 ]
check 'runtime: message' grep -qx 'layer: /tmp/x is runtime state' "$T/e"
check 'runtime: OUT untouched' noout

t runtime-module
mkbase; mksite
mkdir -p "$SITE/modules/rt"
printf '[module]\n' > "$SITE/modules/rt/module.conf"
echo 'mkdir -p /run/rt' > "$SITE/modules/rt/render.sh"
printf '[module rt]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'runtime-module: what render.sh writes under run/ stays refused: rc 2' [ $? -eq 2 ]
check 'runtime-module: message' grep -qx 'layer: /run/rt is runtime state' "$T/e"
check 'runtime-module: OUT untouched' noout

t need-packages-present
# a module's packages come with the base: layer-build checks the base's apk db and never runs apk
mkbase; mksite
mkdir -p "$B/lib/apk/db" "$SITE/modules/alpha"
printf 'P:busybox\nV:1.37.0-r1\n\nP:zlib\nV:1.3.1-r2\n\n' > "$B/lib/apk/db/installed"
printf '[module]\n[packages]\nadd = zlib\n' > "$SITE/modules/alpha/module.conf"
printf '[module alpha]\n' >> "$SITE/system.conf"
stub apk 'echo "apk must not run" >&2; exit 9'
lb > "$T/o" 2> "$T/e"
check 'need-packages-present: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$T/e"
check 'need-packages-present: apk is never called' [ "$(ncalls '^apk ')" -eq 0 ]
check 'need-packages-present: the layer adds no package record' not grep -q '^package ' "$OUTD/layer.manifest"

t need-packages-missing
mkbase; mksite
mkdir -p "$B/lib/apk/db" "$SITE/modules/alpha"
printf 'P:busybox\nV:1.37.0-r1\n\nP:zlib\nV:1.3.1-r2\n\n' > "$B/lib/apk/db/installed"
printf '[module]\n[packages]\nadd = zlib alpha-pkg\n' > "$SITE/modules/alpha/module.conf"
printf '[module alpha]\n' >> "$SITE/system.conf"
stub apk 'echo "apk must not run" >&2; exit 9'
lb > "$T/o" 2> "$T/e"
check 'need-packages-missing: rc 2' [ $? -eq 2 ]
check 'need-packages-missing: the one line' eq "$(cat "$T/e")" 'layer: module alpha needs alpha-pkg: build a base with them'
check 'need-packages-missing: OUT untouched' noout
check 'need-packages-missing: apk is never called' [ "$(ncalls '^apk ')" -eq 0 ]
check 'need-packages-missing: no scratch left' test -z "$(ls -A "$SCR")"

t need-packages-glob
# a package word is a name, never a glob of the working directory's files: `sam*` is refused alike from a directory
# where it matches a file named as an installed package and from one where it matches nothing
mkbase; mksite
mkdir -p "$B/lib/apk/db" "$SITE/modules/alpha" "$T/cwd-match" "$T/cwd-none"
printf 'P:busybox\nV:1.37.0-r1\n\nP:samba-server\nV:4.23.8-r0\n\n' > "$B/lib/apk/db/installed"
: > "$T/cwd-match/samba-server"
printf '[module]\n[packages]\nadd = sam*\n' > "$SITE/modules/alpha/module.conf"
printf '[module alpha]\n' >> "$SITE/system.conf"
for d in cwd-match cwd-none; do
	(cd "$T/$d" && lb) > "$T/o" 2> "$T/e"
	check "need-packages-glob: from $d: rc 2" [ $? -eq 2 ]
	check "need-packages-glob: from $d: the word as written" \
		eq "$(cat "$T/e")" 'layer: module alpha needs sam*: build a base with them'
	check "need-packages-glob: from $d: OUT untouched" noout
done

t pin-replaced
# every module's [fetch] file is the base's, enabled or not: a site's rootfs/ laying a file at one fails the layer
# checks (mod_pins_check, as check.sh class 3), so a layer built on the host refuses it too
pinfx() {
	mkbase; mksite
	mkdir -p "$SH_/modules/pinned" "$B/usr/share/toweros/modules/pinned" "$B/usr/local/bin"
	printf 'the agent\n' > "$B/usr/local/bin/agent"
	chmod 0755 "$B/usr/local/bin/agent"
	PS=$(sha256sum < "$B/usr/local/bin/agent" | cut -d' ' -f1)
	printf '[module]\n[fetch agent]\nurl = https://example.invalid/agent\nsha256 = %s\nto = /usr/local/bin/agent\nmode = 0755\n' \
		"$PS" > "$SH_/modules/pinned/module.conf"
	cp "$SH_/modules/pinned/module.conf" "$B/usr/share/toweros/modules/pinned/module.conf"
}
pinsite() { mkdir -p "$SITE/rootfs/usr/local/bin" && printf 'a newer agent\n' > "$SITE/rootfs/usr/local/bin/agent"; }
pinfx
lb > "$T/o" 2> "$T/e"
check 'pin-replaced: the base pin left alone: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
pinfx; pinsite
lb > "$T/o" 2> "$T/e"
check 'pin-replaced: a site file at the pin of a module it does not enable: rc 2' [ $? -eq 2 ]
check "pin-replaced: the pin's line" grep -qxF "check: FAIL layer: module pinned: fetch agent: /usr/local/bin/agent is not the pinned $PS" "$T/o" "$T/e"
check 'pin-replaced: OUT untouched' noout
pinfx; pinsite
printf '[module pinned]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'pin-replaced: the same, the module enabled: rc 2' [ $? -eq 2 ]
check "pin-replaced: the pin's line, once" eq "$(cat "$T/o" "$T/e" | grep -c 'fetch agent: /usr/local/bin/agent is not the pinned')" 1
check 'pin-replaced: OUT untouched (enabled)' noout
rm -rf "$SH_/modules/pinned"

t hardlink
mkbase; mksite
echo one > "$B/etc/h1"; ln "$B/etc/h1" "$B/etc/h2"
echo two > "$SITE/rootfs/etc/h1"
lb > "$T/o" 2> "$T/e"
check 'hardlink: rc 2' [ $? -eq 2 ]
check 'hardlink: message' grep -qx 'layer: /etc/h1 is hardlinked in the base' "$T/e"
check 'hardlink: the pair is untouched' eq "$(cat "$B/etc/h1")" one
check 'hardlink: OUT untouched' noout

t link-blank
mkbase; mksite
mkdir -p "$SITE/modules/lnk"
printf '[module]\n' > "$SITE/modules/lnk/module.conf"
echo 'ln -s "a b" /etc/lnk' > "$SITE/modules/lnk/render.sh"
printf '[module lnk]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'link with a blank: rc 2' [ $? -eq 2 ]
check 'link with a blank: message' grep -qx 'layer: /etc/lnk: the link target holds a blank' "$T/e"

t invalid-conf
mkbase; mksite 'bogus = 1'
lb > "$T/o" 2> "$T/e"
check 'invalid system.conf: rc 2' [ $? -eq 2 ]
check 'invalid system.conf: the validator line' grep -q '^system.conf: \[user root\] bogus: unknown key' "$T/e"
check 'invalid system.conf: OUT untouched' noout
mkbase; mksite
printf '[module nosuch]\na = 1\nb = 2\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'unknown module: rc 2' [ $? -eq 2 ]
check 'unknown module: one line' eq "$(cat "$T/e")" 'layer: [module nosuch]: no such module'

t example-no-key
# a [user root] with no key is accepted: the layer builds it (root logs in on the console only). The NOTE that says so
# is the build's preflight's (site_validate's layer_notes, once a build: example.test.sh), never layer-build's
NOTE='layer: NOTE: [user root] has no key: root logs in on the console only'
mkbase; mksite ''
lb > "$T/o" 2> "$T/e"
check 'a keyless root: rc 0' [ $? -eq 0 ]
check 'a keyless root: no NOTE from layer-build (the preflight says it, once)' not grep -qF 'NOTE' "$T/e"
check 'a keyless root: no FAIL line' not grep -q 'FAIL' "$T/o"
zstd -dc "$OUTD/layer.cpio.zst" | cpio -it 2> /dev/null > "$T/names2"
check 'a keyless root: no authorized_keys in the layer' not grep -q 'authorized_keys' "$T/names2"
# the template itself: sites/example builds with rc 0, and no NOTE here either
mkbase
SITE_SAVE=$SITE
SITE=$ROOT/sites/example
OUTD=$OUTD.example
lb > "$T/o" 2> "$T/e"
check 'the template: rc 0' [ $? -eq 0 ]
check 'the template: no NOTE from layer-build' not grep -qF "$NOTE" "$T/e"
OUTD=${OUTD%.example}
SITE=$SITE_SAVE

t cwd
# the layer's bytes do not depend on the caller's working directory. The two builds below compare a smoke case; what
# guards the fix is the refusal of a glob in a name (here and in modules.test.sh)
mkbase; mksite
mkdir -p "$SITE/modules/cw/files/etc/init.d"
printf '[module]\n[service cw]\nrunlevel = default\nrestart-on = /etc/cw.conf\n' > "$SITE/modules/cw/module.conf"
printf '#!/bin/sh\n' > "$SITE/modules/cw/files/etc/init.d/cw"
echo '0755 /etc/init.d/cw' > "$SITE/modules/cw/perms"
echo c > "$SITE/modules/cw/files/etc/cw.conf"
printf '[module cw]\n' >> "$SITE/system.conf"
mkdir -p "$T/cwd-empty" "$T/cwd-full"
touch "$T/cwd-full/cw" "$T/cwd-full/f" "$T/cwd-full/a" "$T/cwd-full/service"
(cd "$T/cwd-empty" && lb > /dev/null 2> "$T/e1"); rc1=$?
cp "$OUTD/layer.cpio.zst" "$T/cw1.cpio.zst"; cp "$OUTD/layer.manifest" "$T/cw1.manifest"
(cd "$T/cwd-full" && lb > /dev/null 2> "$T/e2"); rc2=$?
check "cwd: both builds rc 0" [ "$rc1$rc2" = 00 ] || sed "s/^/    /" "$T/e1" "$T/e2"
check 'cwd: the restart record is there' grep -qx 'restart cw cw /etc/cw.conf' "$OUTD/layer.manifest"
check 'cwd: smoke: same manifest from an empty and a full directory' cmp -s "$T/cw1.manifest" "$OUTD/layer.manifest"
check 'cwd: smoke: same cpio' cmp -s "$T/cw1.cpio.zst" "$OUTD/layer.cpio.zst"
mkdir -p "$SITE/modules/cw2"
printf '[module]\n[service a*]\n' > "$SITE/modules/cw2/module.conf"
printf '[module cw2]\n' >> "$SITE/system.conf"
(cd "$T/cwd-full" && lb > /dev/null 2> "$T/e")
check 'cwd: the guard: a glob in a service name is refused, rc 2' [ $? -eq 2 ]
check 'cwd: ... named bad' grep -q "bad name 'a\\*'" "$T/e"

t records-render
# a service's conf.d that its module's render.sh writes (from an option, say) is read at its start: the switch
# restarts it in full (restart-full), never a reload, as for one its files/ lays
mkbase; mksite
mkdir -p "$SITE/modules/rs"
printf '[module]\n[option level]\ndefault = 1\n[service rs]\nrestart-on = /etc/conf.d/rs\n' > "$SITE/modules/rs/module.conf"
printf 'mkdir -p "$LAYER/etc/conf.d" && echo "LEVEL=$OPT_level" > "$LAYER/etc/conf.d/rs"\n' > "$SITE/modules/rs/render.sh"
printf '[module rs]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'a render.sh-written conf.d: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... its restart-on' grep -qx 'restart rs rs /etc/conf.d/rs' "$OUTD/layer.manifest"
check '... and restart-full: its start reads it' grep -qx 'restart-full rs rs /etc/conf.d/rs' "$OUTD/layer.manifest"
check '... not its init script, which the layer does not carry' not grep -q 'restart-full rs rs /etc/init.d/rs' "$OUTD/layer.manifest"

t records-revert
# a generation that takes a service's conf.d back to the base's bytes: the layer no longer carries it, and the build
# still records restart-full for it (the layer's root holds it). The switch from a generation that carried other bytes
# does not reload or restart: it refuses, a removal (switch.sh: a path the running layer carries and the new one does
# not), which takes a reboot
mkbase; mksite
mkdir -p "$B/etc/conf.d"; echo 'LEVEL=1' > "$B/etc/conf.d/rs"
mkdir -p "$SITE/modules/rs"
printf '[module]\n[option level]\ndefault = 1\n[service rs]\nrestart-on = /etc/conf.d/rs\n' > "$SITE/modules/rs/module.conf"
printf 'mkdir -p "$LAYER/etc/conf.d" && echo "LEVEL=$OPT_level" > "$LAYER/etc/conf.d/rs"\n' > "$SITE/modules/rs/render.sh"
cp "$SITE/system.conf" "$T/sys.conf"
printf '[module rs]\nlevel = 2\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check "the running generation's layer (LEVEL=2): rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... carries etc/conf.d/rs' grep -q '^path f .* etc/conf.d/rs$' "$OUTD/layer.manifest"
check '... restart-full for it' grep -qx 'restart-full rs rs /etc/conf.d/rs' "$OUTD/layer.manifest"
cp "$OUTD/layer.manifest" "$T/run.man"
unpack "$T/live"
rm -rf "$OUTD" "$SCR" "$T/stage"; mkdir -p "$SCR" "$T/stage"
{ cat "$T/sys.conf"; printf '[module rs]\nlevel = 1\n'; } > "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check "the new generation's layer (LEVEL=1, the base's bytes): rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... carries no etc/conf.d/rs' not grep -q '^path .* etc/conf.d/rs$' "$OUTD/layer.manifest"
check '... and still records restart-full for it' grep -qx 'restart-full rs rs /etc/conf.d/rs' "$OUTD/layer.manifest"
zstd -dc "$OUTD/layer.cpio.zst" | (cd "$T/stage" && cpio -idmu 2> /dev/null)
(. "$TW_LIB" && . "$ROOT/rootfs/usr/lib/toweros/switch.sh" && sw_classify "$T/run.man" "$OUTD/layer.manifest" "$T/live" "$T/stage") \
	> "$T/o" 2> "$T/e"
check 'the switch from the one to the other: refused, rc 2' [ $? -eq 2 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... a removal' grep -qx 'switch: removes /etc/conf.d/rs' "$T/e"
check '... and no plan: no reload, no restart' [ ! -s "$T/o" ]

t dataset-mount-canonical
# a site module's [dataset] mount as the mount table shows it (modules.sh): /srv//ds would never match
# /proc/self/mounts' /srv/ds, and bless would mark every trial of the generation bad
mkbase; mksite
mkdir -p "$SITE/modules/ds"
printf '[module]\n[dataset nvme/sys/ds]\nmount = /srv//ds\n' > "$SITE/modules/ds/module.conf"
printf '[module ds]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'a mount that is not canonical: rc 2' [ $? -eq 2 ]
check '... naming it' grep -qF "[dataset nvme/sys/ds] mount: '/srv//ds' is not canonical" "$T/e"
check '... OUT untouched' noout
# and the same through a link of the root: the kernel mounts /var/spool/mail/archive at /var/mail/archive (the
# base's var/spool/mail is ../mail), which the mount table shows. A mountpoint at or under a link is refused; one
# beside it passes. dsmod MOUNT: a site module with one dataset there
dsmod() {
	mkdir -p "$SITE/modules/ds"
	printf '[module]\n[dataset nvme/sys/ds]\nmount = %s\n' "$1" > "$SITE/modules/ds/module.conf"
	printf '[module ds]\n' >> "$SITE/system.conf"
}
lnbase() { mkbase && mkdir -p "$B/var/mail" "$B/var/spool" "$B/srv/real" && ln -s ../mail "$B/var/spool/mail" && ln -s /srv/real "$B/srv/ln"; }
lnbase; mksite; dsmod /var/spool/mail/archive
check 'a mountpoint under a link of the root' \
	refused_with "state-mounts: nvme/sys/ds mounts at /var/spool/mail/archive through the link /var/spool/mail: the mount table would show another path"
lnbase; mksite; dsmod /srv/ln
check 'a mountpoint that is a link of the root' \
	refused_with "state-mounts: nvme/sys/ds mounts at /srv/ln through the link /srv/ln: the mount table would show another path"
lnbase; mksite; dsmod /var/mail/archive
lb > "$T/o" 2> "$T/e"
check 'a mountpoint beside the links: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
# a site's own state-mounts whose last line has no newline: tower-state, bless and the switch read whole lines, so the
# dataset it names would never be mounted
mkbase; mksite; printf 'nvme/sys/log /var/log\nnvme/sys/ds /srv/ds' | site_file usr/share/toweros/state-mounts
check 'a state-mounts whose last line has no newline' \
	refused_with "state-mounts: no newline ends the last line, 'nvme/sys/ds /srv/ds': its dataset would not be mounted"
mkbase; mksite; printf 'nvme/sys/log /var/log\nnvme/sys/ds /srv/ds\n' | site_file usr/share/toweros/state-mounts
lb > "$T/o" 2> "$T/e"
check '... with it: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"

t site-link
mkbase; mksite
ln -s a "$SITE/rootfs/lnk"
lb > "$T/o" 2> "$T/e"
check 'a link in the site source: rc 2' [ $? -eq 2 ]
check 'a link in the site source: message' grep -q '^layer: .*a link in the site source' "$T/e"

t usage
mkbase; mksite
lb --bogus > "$T/o" 2> "$T/e"
check 'an unknown option: rc 2' [ $? -eq 2 ]
USAGE='layer: usage: layer-build --base-root DIR --site DIR --out DIR --epoch N --id GENID'
check 'the usage line' eq "$(cat "$T/e")" "$USAGE"
for o in --repos --cache; do
	lb "$o" "$T" > "$T/o" 2> "$T/e"
	check "$o is no option (the base carries every package and pin): rc 2" [ $? -eq 2 ]
done
TW_LIBDIR=$ROOT/rootfs/usr/lib/toweros TW_SHARE=$SH_ sh "$LB" --base-root "$B" --site "$SITE" --out "$OUTD" --id "$GENID" \
	> /dev/null 2>&1
check 'no --epoch: rc 2' [ $? -eq 2 ]

t id-required
mkbase; mksite
TW_LIBDIR=$ROOT/rootfs/usr/lib/toweros TW_SHARE=$SH_ TW_SCRATCH=$SCR sh "$LB" --base-root "$B" --site "$SITE" \
	--out "$OUTD" --epoch "$EPOCH" > "$T/o" 2> "$T/e"
check 'no --id: rc 2' [ $? -eq 2 ]
check 'no --id: the usage line' eq "$(cat "$T/e")" "$USAGE"
check 'no --id: OUT untouched' noout
g=$GENID
for GENID in toweros-2026120.1 toweros-20261209. toweros-20261209.1x 'toweros-20261209.1 x' 20261209.1; do
	lb > "$T/o" 2> "$T/e"
	check "--id '$GENID': rc 2" [ $? -eq 2 ]
	check "--id '$GENID': the line" eq "$(cat "$T/e")" "layer: --id: '$GENID' is not an id (toweros-YYYYMMDD.N)"
	check "--id '$GENID': OUT untouched" noout
done
GENID=$g

t diff-clean
mkbase
cp -a "$B" "$T/base2"
check 'layer_diff of identical trees: no output' eq "$(layer_diff "$B" "$T/base2")" ""
echo n > "$T/base2/new file"
chmod 0600 "$T/base2/etc/motd"
check 'layer_diff: a new file and a mode change' eq "$(layer_diff "$B" "$T/base2" | cut -d' ' -f1,2,3,5-)" "f 0600 0:0 etc/motd
f 0644 0:0 new file"
rm -rf "$T/base2"


t type-change
mkbase
mkdir "$B/etc/emptyd"
cp -a "$B" "$T/base2"
rm -rf "$T/base2/etc/emptyd"; echo f > "$T/base2/etc/emptyd"
out=$(layer_diff "$B" "$T/base2" 2> "$T/e"); rc=$?
check 'dir -> file: rc 2' [ $rc -eq 2 ]
check 'dir -> file: message' grep -qx 'layer: /etc/emptyd would change type (d → f): a directory cannot change type in a layer' "$T/e"
check 'dir -> file: nothing on stdout' [ -z "$out" ]
rm -rf "$T/base2/etc/emptyd"; ln -s motd "$T/base2/etc/emptyd"
layer_diff "$B" "$T/base2" > /dev/null 2> "$T/e"
check 'dir -> link: rc 2' [ $? -eq 2 ]
check 'dir -> link: message' grep -qx 'layer: /etc/emptyd would change type (d → l): a directory cannot change type in a layer' "$T/e"
rm -rf "$T/base2/etc/emptyd"; cp -a "$B/etc/emptyd" "$T/base2/etc/emptyd"
ln -s "$T/hostrun" "$B/etc/vr"
mkdir -p "$T/base2/etc/vr/sub"; echo hi > "$T/base2/etc/vr/sub/f"
layer_diff "$B" "$T/base2" > /dev/null 2> "$T/e"
check 'link -> dir: rc 2' [ $? -eq 2 ]
check 'link -> dir: message' grep -qx 'layer: /etc/vr would change type (l → d): a directory cannot change type in a layer' "$T/e"
rm -rf "$T/base2"

t type-change-build
mkbase; mksite
mkdir -p "$T/hostrun"
ln -s "$T/hostrun" "$B/etc/vr"
mkdir -p "$SITE/modules/vr"
printf '[module]\n' > "$SITE/modules/vr/module.conf"
echo 'rm -f /etc/vr; mkdir -p /etc/vr/sub; echo hi > /etc/vr/sub/f' > "$SITE/modules/vr/render.sh"
printf '[module vr]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'link -> dir through a module: rc 2' [ $? -eq 2 ]
check 'link -> dir through a module: message' grep -q '^layer: /etc/vr would change type (l → d)' "$T/e"
check 'link -> dir: nothing written outside' test ! -e "$T/hostrun/sub"
check 'link -> dir: OUT untouched' noout

t unsafe-names
mkbase
cp -a "$B" "$T/base2"
echo n > "$T/base2/etc/new\\z"
out=$(layer_diff "$B" "$T/base2" 2> "$T/e"); rc=$?
check 'a backslash in a name: rc 2' [ $rc -eq 2 ]
check 'a backslash in a name: the path, relative' grep -qx 'layer: /etc/new\\z: the name holds a tab, a newline or a backslash' "$T/e"
check 'a backslash in a name: nothing on stdout' [ -z "$out" ]
rm -f "$T/base2/etc/new\\z"
ln -s "a
b" "$T/base2/etc/nl"
layer_diff "$B" "$T/base2" > /dev/null 2> "$T/e"
check 'a link target with a newline: rc 2' [ $? -eq 2 ]
check 'a link target with a newline: message' grep -qx 'layer: /etc/nl: the link target holds a tab or a newline' "$T/e"
rm -rf "$T/base2"

finish
