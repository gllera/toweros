# tests/layerlib.sh: what a suite needs to run layer-build (rootfs/usr/libexec/toweros/layer-build) on a fake base,
# sourced after harness.sh by tests/layer.test.sh and tests/layer-checks.test.sh. The caller has required root (the
# build chowns to 0:0 and chroots) and the builder image's zstd and BusyBox cpio.
#   hex64 C               64 times C (a made-up sha256)
#   BASEMAN               a base's etc/toweros-manifest as image.sh's step 11 writes it (made-up values)
#   B SITE OUTD SCR SH_   the base root, the site, layer-build's OUT and scratch, its TW_SHARE (the schema, no modules)
#   mkbase                B: a chroot-able busybox root with what the base's policy reads (fx_base_files)
#   mksite [LINES]        SITE: [host], a nic, a bridge and [user root] LINES (none given: a key), and a rootfs/ file
#   lb [ARG…]             layer-build of B and SITE into OUTD, at EPOCH as generation GENID
#   noout                 OUTD holds no layer, no manifest and no .tmp
#   site_file REL         the site's rootfs/REL from stdin
#   refused_with LINE     layer-build refuses (rc 2) with "check: FAIL layer: LINE…", OUTD untouched
# shellcheck shell=sh disable=SC2034,SC2154,SC2015,SC2119,SC2120

# hex64 C: 64 times C (a made-up sha256)
hex64() { printf '%064d\n' 0 | tr 0 "$1"; }
# BASEMAN: a base's etc/toweros-manifest as image.sh's step 11 writes it (made-up values)
BASEMAN="TOWEROS_ID=toweros-20261205.1
TOWEROS_BUILD_DATE=2023-11-14T22:13:20Z
TOWEROS_EPOCH=1700000000
TOWEROS_INPUTS_DATE=2023-11-14T21:58:01Z
TOWEROS_GIT_REV=0123456789abcdef0123456789abcdef01234567
TOWEROS_KVER=6.18.54-0-lts
TOWEROS_ALPINE=3.24.2
TOWEROS_FEATURES=
TOWEROS_PROFILE=release
TOWEROS_MODLOOP_SHA256=$(hex64 a)
# index main v3.24.2-1-g0123456789 $(hex64 b)
# index community v3.24.2-1-g0123456789 $(hex64 c)
# pkg busybox-1.37.0-r30 x86_64 {busybox} (GPL-2.0-only) [installed]
# pkg musl-1.2.5-r10 x86_64 {musl} (MIT) [installed]
# input linux-lts-6.18.54-r0 $(hex64 d)
# efi systemd-bootx64.efi $(hex64 e)
# builder toweros-builder:0123456789ab image=sha256:$(hex64 f) tools=$(hex64 1)"
LB=$ROOT/rootfs/usr/libexec/toweros/layer-build
EPOCH=1700000000
GENID=toweros-20261209.1
SH_=$T/share
mkdir -p "$SH_/modules"
cp "$ROOT/rootfs/usr/share/toweros/system.schema" "$SH_/"
TW_SETSID_REAL=$(PATH=$REALPATH command -v setsid) || TW_SETSID_REAL=setsid
B=$T/base
SITE=$T/site
OUTD=$T/out
SCR=$T/scr
mkbase() {
	rm -rf "$B" "$T/ext"
	fx_busybox_root "$B" || return 1
	mkdir -p "$B/etc/crontabs" "$B/etc/ssh" "$B/usr/share/zoneinfo" "$B/usr/share/toweros" "$B/root"
	printf 'root:x:0:0:root:/root:/bin/sh\n' > "$B/etc/passwd"
	printf 'root:x:0:\n' > "$B/etc/group"
	echo '# cron' > "$B/etc/crontabs/root"; chmod 0600 "$B/etc/crontabs/root"
	echo UTC > "$B/usr/share/zoneinfo/UTC"
	echo 'welcome' > "$B/etc/motd"
	printf '%s\n' "$BASEMAN" > "$B/etc/toweros-manifest"
	: > "$B/usr/share/toweros/state-mounts"
	# what the base's policy reads (layer-checks.sh's base_*): the shadow and sshd_config are the real base's
	fx_base_files "$B"
}
mksite() { # mksite [EXTRA lines of [user root]; none given: a key (a keyless root is the preflight's NOTE)]
	rm -rf "$SITE" "$OUTD" "$SCR"
	mkdir -p "$SITE/rootfs/etc" "$SCR"
	printf '[host]\nname = tower\nip4 = 198.51.100.10/24\ngw4 = 198.51.100.1\n[nic lan0]\nmac = 02:00:00:00:00:01\n[bridge br0]\nports = lan0\n[user root]\n%s\n' \
		"${1-key = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAdopterKeyAdopterKeyAdopterKeyAdopterKeyAdo me@adopter}" > "$SITE/system.conf"
	echo 'site file' > "$SITE/rootfs/etc/a b.conf"
}
lb() {
	TW_LIBDIR=$ROOT/rootfs/usr/lib/toweros TW_SHARE=$SH_ TW_SCRATCH=$SCR TW_SETSID=$TW_SETSID_REAL \
		sh "$LB" --base-root "$B" --site "$SITE" --out "$OUTD" --epoch "$EPOCH" --id "$GENID" "$@"
}
noout() { [ ! -e "$OUTD/layer.cpio.zst" ] && [ ! -e "$OUTD/layer.manifest" ] && [ ! -e "$OUTD/.tmp" ]; }

site_file() { mkdir -p "$SITE/rootfs/${1%/*}" && cat > "$SITE/rootfs/$1"; }
refused_with() {
	lb > "$T/o" 2> "$T/e"
	_rc=$?
	[ "$_rc" -eq 2 ] && grep -qF "check: FAIL layer: $1" "$T/o" && noout ||
		{ echo "    rc=$_rc, wanted [$1]"; sed 's/^/    /' "$T/o" "$T/e" | head -n 8; return 1; }
}
