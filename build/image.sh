#!/bin/sh
# build/image.sh: the image stage (design §2.5), in toweros-builder with
#   docker run --rm --network none --memory 2g --memory-swap 2g   (default capabilities; never --privileged)
# Environment: TOWEROS_ID, TOWEROS_GIT_REV, SOURCE_DATE_EPOCH (the build instant), TOWEROS_COMMIT_EPOCH (the commit's
# committer time: the base's mtimes are clamped to it), HOST_UID, HOST_GID, TOWEROS_BUILDER_TAG, TOWEROS_BUILDER_IMAGE,
# TOWEROS_INPUTS_FROM (optional), TOWEROS_SITE (default example: the site whose layer is generation 1, sites/<site>/,
# R171), TOWEROS_BUILDER_DRIFT (refuse; warn builds on a builder whose image-writing packages are not the lock's, §2.3).
# Mounts: /src (snapshot, ro), /inputs (ro), /out (rw = out/<id>/). Writes
# /out/toweros/<id>/ (the base: vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline SHA256SUMS
# exactly these seven files), /out/gen/<id>/ (generation 1, whose id is the build's: layer.cpio.zst layer.manifest
# base SHA256SUMS, as gen_build writes them on a host), /out/site/ (a copy of sites/<site>/: the stick's site source),
# /out/systemd-bootx64.efi and /out/stick.img (the base, generation 1's entry, site/: check.sh's class 12 reads it, and
# the build removes it once that stage passes, R197). S = staging root, K = kernel
# tree, T = modloop tree, G = generation 1's dir (layer-build's --out). The base is rootfs/, config/ and every
# module's packages and [fetch] files, enabled or not (so a layer never needs apk or the network), and no site:
# everything of the site (its modules' files, sections, cmdline) is the layer, built from S by the base's own
# layer-build; S stays the base.
# Every step logs "image: [n] …"; any failure aborts (set -e).
set -e
umask 022 # every file and dir the stage makes, depmod's included: one mode whatever the container's umask
SRC=${SRC:-/src}
IN=${TOWEROS_INPUTS:-/inputs}
OUT=${TOWEROS_OUTDIR:-/out}
# shellcheck source=build/common.sh
. "$SRC/build/common.sh"
trap 'rc=$?; own_outputs "$OUT"; [ $rc = 0 ] || echo "image: FAILED (rc $rc)" >&2' EXIT

ID=${TOWEROS_ID:?TOWEROS_ID is not set}
REV=${TOWEROS_GIT_REV:?TOWEROS_GIT_REV is not set}
SDE=${SOURCE_DATE_EPOCH:?SOURCE_DATE_EPOCH is not set}
export SOURCE_DATE_EPOCH
CEP=${TOWEROS_COMMIT_EPOCH:?TOWEROS_COMMIT_EPOCH is not set}
S=/tmp/S K=/tmp/K U=/tmp/U B=/tmp/B T=/tmp/T
SITE=${TOWEROS_SITE:-example}
V=$OUT/toweros/$ID
G=$OUT/gen/$ID
REPO=$IN/repo
CFG=$SRC/config
APK="--arch x86_64 --keys-dir /etc/apk/keys --no-cache"
step() { log "image: [$1] $2"; }
# pkginfo APK: its .PKGINFO, read once per apk: a read gunzips the whole apk (linux-lts ~1 s) and apk_of meets each
# fetched apk three times (step 1, the step 2 names, the manifest); apk_of runs in $(…), so the cache is a file
PI=/tmp/pkginfo
rm -rf "$PI" && mkdir "$PI" || die "cannot create $PI"
pkginfo() {
	[ -s "$PI/${1##*/}" ] || tar -xzOf "$1" .PKGINFO > "$PI/${1##*/}" || { rm -f "$PI/${1##*/}"; return 1; }
	cat "$PI/${1##*/}"
}
# apk_of NAME: the one fetched NAME-<ver>.apk in repo/main, checked by its .PKGINFO pkgname
apk_of() {
	set -- "$1" "$REPO/main/x86_64/$1"-[0-9]*.apk
	[ $# = 2 ] && [ -f "$2" ] || die "expected exactly one $1 apk in $REPO/main/x86_64"
	[ "$(pkginfo "$2" | sed -n 's/^pkgname = //p')" = "$1" ] || die "$2 is not $1"
	echo "$2"
}
is_id "$ID" || die "bad TOWEROS_ID '$ID'"
printf '%s\n' "$REV" | grep -qx '[0-9a-f]\{40\}' || die "bad TOWEROS_GIT_REV '$REV'"
case $CEP in '' | *[!0-9]*) die "bad TOWEROS_COMMIT_EPOCH '$CEP'" ;; esac
[ -f "$SRC/sites/$SITE/system.conf" ] || die "no sites/$SITE/system.conf in the snapshot"

# ---------------------------------------------------------------- 0 capabilities (R26), keys, the builder's lock
step 0 "capabilities, apk keys and the builder's lock"
caps_check || die "capabilities"
keys_check || die "the builder's apk keys do not match config/apk-keys.sha256"
# a builder that drifted from the lock: refused when a package that writes the image differs, unless
# TOWEROS_BUILDER_DRIFT=warn; the manifest's # builder line records the drift either way (LOCK_DRIFT)
lock_check || die "the builder's packages are not build/builder.lock's (the lines above)"

# ---------------------------------------------------------------- 1 inputs
step 1 "inputs"
(cd "$IN" && sha256sum -c inputs.list > /dev/null) || die "/inputs fails inputs.list"
FETCHED=$(cfg_list "$CFG/fetched")
for p in $FETCHED; do
	f=$(apk_of "$p")
	apk verify --keys-dir /etc/apk/keys "$f" > /dev/null || die "apk verify $f failed"
done
LINUX=$(apk_of linux-lts) ZFSK=$(apk_of zfs-lts) UCODE=$(apk_of intel-ucode) SDBOOT=$(apk_of systemd-boot)
ZSCR=$(apk_of zfs-scripts)
INPUTS_DATE=$(cat "$IN/inputs.date")

# ---------------------------------------------------------------- 2 staging install (offline)
step 2 "staging install"
# config/packages and every module's packages, upstream's and the site's own (site_packages), in one transaction
MPKGS=$(site_packages "$SRC/sites/$SITE") || die "the modules' packages do not resolve"
SET="$(package_set "$CFG") $MPKGS"
printf '%s\n' "$REPO/main" "$REPO/community" > /tmp/frozen.repos
rm -rf "$S"
# shellcheck disable=SC2086
if ! apk add --root "$S" --initdb $APK --repositories-file /tmp/frozen.repos $SET > /tmp/apk.log 2>&1; then
	tail -n 30 /tmp/apk.log >&2
	die "apk add into the staging root failed (a partial root is useless, pkg §5)"
fi
APK_OK=$(grep '^OK:' /tmp/apk.log | tail -n 1)
[ -n "$APK_OK" ] || die "apk add printed no OK: line"
log "image: $APK_OK"

# ---------------------------------------------------------------- 3 owner asserts (kern §5.4)
step 3 "owner asserts"
# chrony's ids are the root's own: apk gives them in install order, so a module's package can move them
CHRONY=$(awk -F: '$1 == "chrony" { print $3 }' "$S/etc/passwd"):$(awk -F: '$1 == "chrony" { print $3 }' "$S/etc/group")
[ "$(stat -c %u:%g "$S/var/lib/chrony")" = "$CHRONY" ] ||
	die "var/lib/chrony is not $CHRONY, chrony's in etc/passwd and etc/group: apk could not chown"
[ "$(stat -c %u:%g "$S/etc/shadow")" = 0:42 ] || die "etc/shadow is not 0:42: apk could not chown"
[ "$(stat -c %u:%g:%a "$S/usr/lib/qemu/qemu-bridge-helper")" = 0:36:4710 ] ||
	die "usr/lib/qemu/qemu-bridge-helper is not 0:36 4710"

# ---------------------------------------------------------------- 4 kernel side (payload by named members only)
step 4 "kernel side"
rm -rf "$K" "$U" "$B"
mkdir -p "$K" "$U" "$B"
tar -xzf "$LINUX" -C "$K" boot lib
tar -xzf "$ZFSK" -C "$K" lib
[ "$(ls "$K/lib/modules" | wc -l)" = 1 ] || die "K/lib/modules must hold exactly one kernel: $(ls "$K/lib/modules")"
KVER=$(ls "$K/lib/modules")
for l in vmlinuz build source; do
	if [ -L "$K/lib/modules/$KVER/$l" ]; then rm -f "$K/lib/modules/$KVER/$l"; fi
done
[ -f "$K/boot/vmlinuz-lts" ] || die "no boot/vmlinuz-lts in $LINUX"
tar -xzf "$UCODE" -C "$U" boot
[ -f "$U/boot/intel-ucode.img" ] || die "no boot/intel-ucode.img in $UCODE"
tar -xzf "$SDBOOT" -C "$B" usr
EFI=$B/usr/lib/systemd/boot/efi/systemd-bootx64.efi
[ -f "$EFI" ] || die "no systemd-bootx64.efi in $SDBOOT"
tar -xzf "$ZSCR" -C "$S" usr/share/zfs/compatibility.d
[ -f "$S/usr/share/zfs/compatibility.d/openzfs-2.3" ] || die "no compatibility.d/openzfs-2.3 in $ZSCR"
log "image: kernel $KVER"

# ---------------------------------------------------------------- 5 version agreement (pkg §3)
step 5 "version agreement"
LVER=$(pkginfo "$LINUX" | sed -n 's/^pkgver = //p')
[ -n "$LVER" ] || die "no pkgver in $LINUX"
pkginfo "$ZFSK" | grep -qx "depend = linux-lts=$LVER" || die "zfs-lts does not depend on linux-lts=$LVER"
ZKO=$K/lib/modules/$KVER/extra/zfs.ko.gz
[ -f "$ZKO" ] || die "no extra/zfs.ko.gz"
case "$(modinfo -F vermagic "$ZKO")" in "$KVER "*) ;; *) die "zfs.ko vermagic does not start with $KVER" ;; esac
ZMOD=$(modinfo -F version "$ZKO" | cut -d- -f1)
ZPKG=$(awk '$0 == "P:zfs" { f = 1; next } f && /^V:/ { print substr($0, 3); exit } /^$/ { f = 0 }' "$S/lib/apk/db/installed")
[ -n "$ZMOD" ] && [ "$ZMOD" = "${ZPKG%-r*}" ] || die "zfs module $ZMOD does not match the zfs userland $ZPKG"
log "image: linux-lts $LVER, zfs module $ZMOD = userland $ZPKG"
depmod -b "$K" "$KVER"

# ---------------------------------------------------------------- 6 overlay
step 6 "overlay"
# overlay DIR: copy over S, owners 0:0, files 0644/0755 by the git exec bit, dirs the overlay creates 0755
# (a dir that already exists in S, e.g. Alpine's 0700 /root, keeps its mode until config/perms)
overlay() {
	[ -d "$1" ] || die "no overlay dir $1"
	(cd "$1" && find . -mindepth 1 -type d) | while read -r d; do
		[ -d "$S/$d" ] || echo "$d"
	done > /tmp/newdirs
	cp -R "$1/." "$S/"
	(cd "$1" && find . -mindepth 1 ! -type d) | while read -r f; do
		chown -h 0:0 "$S/$f"
		[ -L "$S/$f" ] && continue
		if [ -x "$1/$f" ]; then chmod 0755 "$S/$f"; else chmod 0644 "$S/$f"; fi
	done
	while read -r d; do
		chown 0:0 "$S/$d"
		chmod 0755 "$S/$d"
	done < /tmp/newdirs
}
overlay "$SRC/rootfs"
# the upstream modules (R171): layer-build's TW_SHARE/modules, and check.sh's and the runtime's copy
rm -rf /tmp/mods
mkdir -p /tmp/mods/usr/share/toweros
cp -R "$SRC/modules" /tmp/mods/usr/share/toweros/modules
overlay /tmp/mods
rm -rf /tmp/mods
cfg_list "$CFG/perms" | while read -r mode path; do
	p=$S/${path#/}
	[ -e "$p" ] || die "config/perms names $path, which is not in the root"
	chmod "$mode" "$p"
done
# the VMs' firmware is the ovmf package's (R148): its two files must be there, and nothing vendored may be
for f in OVMF_CODE.fd OVMF_VARS.fd; do
	[ -s "$S/usr/share/OVMF/$f" ] || die "the ovmf package left no usr/share/OVMF/$f"
done
[ ! -e "$S/usr/share/qemu/ovmf-x64" ] || die "vendored firmware under usr/share/qemu/ovmf-x64 (R148: none)"

# ---------------------------------------------------------------- 6a the modules' fetched files
step 6a "the modules' fetched files"
# the site libraries from the base's own copy (also state_files' at step 8)
TW_SYSCONF_AWK=$S/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
for f in site sections modules layer; do
	# shellcheck disable=SC1090
	. "$S/usr/lib/toweros/$f.sh"
done
# every [fetch] of every module, upstream's and the site's own, enabled or not, from the fetch's cache (R171)
[ -d "$IN/upstream/fetch" ] || die "no upstream/fetch/ in the inputs (the fetch writes it, R171)"
mod_fetch_all "$S" "$S/usr/share/toweros/modules
$SRC/sites/$SITE/modules" "$IN/upstream/fetch" || die "laying the modules' fetched files failed"
log "image: $(site_fetches "$SRC/sites/$SITE" | wc -l) fetched files"

# ---------------------------------------------------------------- 7 edits
step 7 "edits"
sed -i 's/^root::/root:*:/' "$S/etc/shadow"
grep -q '^root:\*::' "$S/etc/shadow" || die "root is not locked as root:*:: in etc/shadow (R13)"
rm -rf "$S/etc/libvirt/qemu/networks"
# QEMU and swtpm run as qemu:kvm (etc/libvirt/qemu.conf, R187), the qemu package's user 36 and group 34. swtpm_setup,
# run as them, makes a new vTPM's certificates with swtpm_localca, which refuses a statedir it cannot write
[ "$(awk -F: '$1 == "qemu" { print $3 ":" $4 }' "$S/etc/passwd")" = 36:34 ] && grep -q '^kvm:x:34:' "$S/etc/group" ||
	die "the qemu user is not 36 in group kvm (34), which etc/libvirt/qemu.conf names"
chown 36:34 "$S/var/lib/swtpm-localca"
chmod 0750 "$S/var/lib/swtpm-localca"
# every zone stays (the site's [host] timezone picks one: the layer writes etc/localtime, R171)
echo 'rc_cgroup_mode="unified"' >> "$S/etc/rc.conf"
rm -f "$S/init"
ln -s /sbin/init "$S/init"
for rl in sysinit boot default shutdown; do
	mkdir -p "$S/etc/runlevels/$rl"
	[ -z "$(ls -A "$S/etc/runlevels/$rl")" ] || die "etc/runlevels/$rl is not empty before config/runlevels"
done
# config/runlevels: "<runlevel> <service>" (§3.15); a module's services are its layer's
runlevels | while read -r rl svc; do
	[ -d "$S/etc/runlevels/$rl" ] || die "config/runlevels: unknown runlevel $rl"
	[ -x "$S/etc/init.d/$svc" ] || die "config/runlevels: no executable etc/init.d/$svc"
	ln -s "/etc/init.d/$svc" "$S/etc/runlevels/$rl/$svc"
done

# ---------------------------------------------------------------- 8 generated files
step 8 "generated files"
mkdir -p "$S/usr/share/toweros"
cfg_list "$CFG/bootstrap-modules" > "$S/usr/share/toweros/bootstrap-modules"
# the base's runlevel lists, which a host's layer build checks a site against (layer_checks' base_runlevels, R174)
cp "$CFG/runlevels" "$CFG/order.expect" "$S/usr/share/toweros/"
chmod 0644 "$S/usr/share/toweros/runlevels" "$S/usr/share/toweros/order.expect"
# the base's state datasets; a module adds its own in the layer (samba's), and state_files re-lists the skel there
{
	echo "nvme/sys/qemu /etc/libvirt/qemu"
	echo "nvme/sys/libvirt /var/lib/libvirt"
	echo "nvme/sys/log /var/log"
} > "$S/usr/share/toweros/state-mounts"
chmod 0644 "$S/usr/share/toweros/bootstrap-modules" "$S/usr/share/toweros/state-mounts"
mkdir -p "$S/var/log/toweros"
chmod 0755 "$S/var/log/toweros"
# state_files is the layer's own (layer.sh), from the base's copy of the libraries (sourced at step 6a)
state_files "$S" || die "state_files failed"

# ---------------------------------------------------------------- 9 modloop (R5)
step 9 "modloop"
rm -rf "$T" "$V"
mkdir -p "$T/lib/modules" "$V"
cp -a "$K/lib/modules/$KVER" "$T/lib/modules/"
# gunzip in 8 parallel workers (the same fixed count as step 14's zstd, so memory never grows with the build box's
# cores); each file is gunzipped in place whichever worker takes it, so the bytes are the serial run's
find "$T" -name '*.ko.gz' -print0 | xargs -0 -r -n 64 -P 8 gunzip || die "gunzip of the modules failed"
depmod -b "$T" "$KVER"
# reproducible (2026-10-13, R191, 2026-12-13): every mtime (depmod's indexes, gunzip's, the dirs) and squashfs's own
# timestamps are the kernel's and zfs's own build time, the later `builddate` of the linux-lts and zfs-lts packages
# (their .PKGINFO: common.sh's builddate_epoch, which refuses a package without one), so the same kernel and zfs give
# the same modloop bytes whatever the build or fetch instant (without this, three builds of identical inputs had three
# different hashes; inputs.date is each fetch's own instant, and the mtime of the APKINDEX member moves with each
# rebuild of Alpine's index, the kernel unchanged). mksquashfs takes its timestamps from SOURCE_DATE_EPOCH (and refuses
# -mkfs-time beside it), so it gets this epoch, not the build's.
IN_EPOCH=$(builddate_epoch pkginfo "$LINUX" "$ZFSK") || die "no epoch for the modloop"
find "$T" -exec touch -h -d "@$IN_EPOCH" {} +
SOURCE_DATE_EPOCH=$IN_EPOCH mksquashfs "$T/lib/modules" "$V/modloop.squashfs" -comp zstd -Xcompression-level 19 -b 1M -noappend -no-progress -quiet -all-root
rm -rf "$T"
MODLOOP_SHA=$(sha "$V/modloop.squashfs")
log "image: modloop $(wc -c < "$V/modloop.squashfs") B $MODLOOP_SHA"

# ---------------------------------------------------------------- 10 cpio modules (R7)
step 10 "bootstrap modules"
NAMES=$(cfg_list "$CFG/bootstrap-modules")
# common.sh's mod_closure: the union of `modprobe -D` per name, relative paths; any name that fails stops the build
# shellcheck disable=SC2086 # the names, one word each
mod_closure "$K" "$KVER" $NAMES > /tmp/mods.want || die "the bootstrap closure does not resolve in the kernel tree"
[ -s /tmp/mods.want ] || die "empty bootstrap closure"
[ ! -e "$S/lib/modules" ] || [ -z "$(ls -A "$S/lib/modules")" ] || die "the staging root already has lib/modules content"
mkdir -p "$S/lib/modules/$KVER"
while read -r m; do
	mkdir -p "$S/lib/modules/$KVER/${m%/*}"
	cp "$K/lib/modules/$KVER/$m" "$S/lib/modules/$KVER/$m"
done < /tmp/mods.want
for f in modules.order modules.builtin modules.builtin.modinfo; do cp "$K/lib/modules/$KVER/$f" "$S/lib/modules/$KVER/$f"; done
depmod -b "$S" "$KVER"
# shellcheck disable=SC2086 # the names, one word each
mod_closure "$S" "$KVER" $NAMES > /tmp/mods.got || die "the bootstrap closure does not resolve in the cpio's own modules"
cmp -s /tmp/mods.want /tmp/mods.got || { diff /tmp/mods.want /tmp/mods.got >&2; die "the cpio's own depmod resolves another set"; }
(cd "$S/lib/modules/$KVER" && find . -name '*.ko*' | sed 's|^\./||' | LC_ALL=C sort) > /tmp/mods.files
cmp -s /tmp/mods.want /tmp/mods.files || die "the cpio carries module files outside the closure"
MODS_N=$(wc -l < /tmp/mods.want)
MODS_B=$(cd "$S/lib/modules/$KVER" && xargs cat < /tmp/mods.want | wc -c)
log "image: bootstrap closure $MODS_N files, $MODS_B B"

# ---------------------------------------------------------------- 11 base manifest (§2.6)
step 11 "base manifest"
idx_line() { printf '# index %s %s %s\n' "$1" "$(tar -xzOf "$REPO/$1/x86_64/APKINDEX.tar.gz" DESCRIPTION)" "$(sha "$REPO/$1/x86_64/APKINDEX.tar.gz")"; }
# the set has no alpine-release package: the release is the main index's DESCRIPTION (v3.24.2-74-g… → 3.24.2)
ALPINE_REL=$(tar -xzOf "$REPO/main/x86_64/APKINDEX.tar.gz" DESCRIPTION | sed -n 's/^v\([0-9][0-9.]*\)-.*/\1/p')
[ -n "$ALPINE_REL" ] || die "cannot read the Alpine release from the main index DESCRIPTION"
TOOLS=$(apk list -I 2> /dev/null | sha256sum | cut -d' ' -f1)
# manifest: the base's etc/toweros-manifest. The base enables no module, so its features are empty and it has no
# # upstream or # layer line: the generation's manifest, which its layer carries over this one, has the layer's
# (layer-build, step 12). TOWEROS_EPOCH is the build instant in seconds, the layer's --epoch here and on a host that
# builds a layer of this base.
manifest() {
	{
		echo "TOWEROS_ID=$ID"
		echo "TOWEROS_BUILD_DATE=$(date -u -d "@$SDE" +%Y-%m-%dT%H:%M:%SZ)"
		echo "TOWEROS_EPOCH=$SDE"
		echo "TOWEROS_INPUTS_DATE=$INPUTS_DATE"
		echo "TOWEROS_GIT_REV=$REV"
		echo "TOWEROS_KVER=$KVER"
		echo "TOWEROS_ALPINE=$ALPINE_REL"
		echo "TOWEROS_FEATURES="
		echo "TOWEROS_PROFILE=release" # the only profile (§2.11, R162); release_ok (lib.sh) reads it
		echo "TOWEROS_MODLOOP_SHA256=$MODLOOP_SHA"
		idx_line main
		idx_line community
		[ -z "${TOWEROS_INPUTS_FROM:-}" ] || echo "# inputs-from $TOWEROS_INPUTS_FROM"
		apk --root "$S" --no-cache list --installed 2> /dev/null | sed 's/^/# pkg /'
		for p in $FETCHED; do
			f=$(apk_of "$p")
			echo "# input $(basename "$f" .apk) $(sha "$f")"
		done
		echo "# efi systemd-bootx64.efi $(sha "$EFI")"
		echo "# builder ${TOWEROS_BUILDER_TAG:-?} image=${TOWEROS_BUILDER_IMAGE:-?} tools=$TOOLS drift=$LOCK_DRIFT"
	} > "$S/etc/toweros-manifest"
	chmod 0644 "$S/etc/toweros-manifest"
	NPKG=$(grep -c '^# pkg ' "$S/etc/toweros-manifest")
	[ "$NPKG" = "$(grep -c '^P:' "$S/lib/apk/db/installed")" ] || die "the manifest's # pkg lines ($NPKG) are not the installed set"
	grep -q '^TOWEROS_INPUTS_DATE=[0-9]\{4\}-' "$S/etc/toweros-manifest" || die "bad inputs.date"
}
manifest

# ---------------------------------------------------------------- 12 generation 1: the site's layer (R171)
step 12 "layer: sites/$SITE"
# the base's own layer-build, libraries, schema and modules, as a host's gen_build runs them (R174, design §3.12a): generation 1's
# id is the build's, and gen/<id>/ holds what gen_build writes. layer-build copies S, which stays the base: the layer
# goes over it only at boot, and in check.sh's root (class 16 holds the unpack to the layer manifest)
rm -rf "$OUT/gen" "$OUT/site"
TW_LIBDIR=$S/usr/lib/toweros TW_SHARE=$S/usr/share/toweros sh "$S/usr/libexec/toweros/layer-build" --base-root "$S" \
	--site "$SRC/sites/$SITE" --out "$G" --epoch "$SDE" --id "$ID" || die "layer-build of sites/$SITE failed"
[ -s "$G/layer.cpio.zst" ] && [ -s "$G/layer.manifest" ] || die "layer-build left no layer.cpio.zst or layer.manifest"
# the base it was built on (exactly the id and a newline: gen_base reads it with read -r), and the three's sums
printf '%s\n' "$ID" > "$G/base"
(cd "$G" && sha256sum base layer.cpio.zst layer.manifest > SHA256SUMS)
LAYER_SHA=$(sha "$G/layer.cpio.zst")
log "image: layer $(wc -c < "$G/layer.cpio.zst") B $LAYER_SHA, $(grep -c '^path ' "$G/layer.manifest") paths"
# the site source beside it: the stick's site/, which a host edits and builds its next generation from
cp -R "$SRC/sites/$SITE" "$OUT/site"

# ---------------------------------------------------------------- 13 strip (an assertion on the base, R2)
step 13 "no man/doc"
[ -z "$(find "$S" \( -path '*/man/*' -o -path '*/share/doc/*' \) -print | head -n 1)" ] || die "man/doc files in the root"

# ---------------------------------------------------------------- 14 base cpio (owners kept, no fabricated nodes)
step 14 "rootfs cpio"
# reproducible (R191): every mtime after the commit's time is that time, names in byte order (dev/'s nodes first),
# inodes renumbered, the file system's device number zeroed and each node's own kept (root_cpio): one commit built
# twice from the same inputs gives the same root
root_cpio "$S" "$CEP" /tmp/rootfs.cpio || die "packing the rootfs cpio failed"
CPIO_BYTES=$(wc -c < /tmp/rootfs.cpio)
zstd -q -19 -T8 /tmp/rootfs.cpio -o "$V/rootfs.cpio.zst"
rm -f /tmp/rootfs.cpio

# ---------------------------------------------------------------- 15 version dir (R6)
step 15 "version dir"
cp "$K/boot/vmlinuz-lts" "$V/vmlinuz"
cp "$U/boot/intel-ucode.img" "$V/intel-ucode.img"
# the base's manifest (step 11's): S never had a layer over it
cp "$S/etc/toweros-manifest" "$V/manifest"
[ "$(grep -c . "$CFG/cmdline")" = 1 ] || die "config/cmdline must be one line"
# config/cmdline alone: an entry's options are the site's [kernel] cmdline words (its layer manifest's cmdline
# record), then these (mkstick, gen_install; R171), so no word is there twice
printf '%s\n' "$(cat "$CFG/cmdline")" > "$V/cmdline"
(cd "$V" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
cp "$EFI" "$OUT/systemd-bootx64.efi"

# ---------------------------------------------------------------- 16 stick
# for check.sh's class 12 alone, with no seed: the build removes it once the check passes (R197)
step 16 "stick"
sh "$SRC/build/mkstick.sh" -o "$OUT/stick.img" --efi "$OUT/systemd-bootx64.efi" --site "$OUT/site" --gen "$G" "$V"

# ---------------------------------------------------------------- 17 sizes (R3)
step 17 "sizes"
log "size apk_installed ${APK_OK#OK: }"
log "size staging_du_k $(du -sk "$S" | cut -f1)"
log "size cpio_uncompressed $CPIO_BYTES"
for f in vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline; do
	log "size $f $(wc -c < "$V/$f")"
done
log "size version_dir $(du -sb "$V" | cut -f1)"
log "size layer.cpio.zst $(wc -c < "$G/layer.cpio.zst")"
log "image: done $ID"
# 18: own_outputs /out runs in the EXIT trap
