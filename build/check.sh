#!/bin/sh
# build/check.sh [--src DIR] [--out DIR] [--inputs DIR] [--log FILE] <id>: the build-level verification of the plan's build-level checks
# (design §5.2), against the artifacts. In toweros-builder, `--network none`, default capabilities.
# Defaults: --src /src (the snapshot), --out /out (= out/<id>/), --inputs /inputs (optional: only for the zfs-lts
# .PKGINFO re-check), --log <out>/build.log. TOWEROS_GIT_REV, when set, must equal the manifest's rev.
# Every build is the release profile (§2.11, R162): the manifest's TOWEROS_PROFILE must be exactly release (a build
# from before profiles has none and fails, as an older build fails other checks) and the modloop and the cpio must be
# at R5's zstd level 19 (checks 2, 3).
# The root is the generic base (toweros/<id>/rootfs.cpio.zst) with generation 1's layer (gen/<id>/layer.cpio.zst, the
# site's, R171) unpacked over it, as an entry's initrds lay them; generation 1's id is the build's. The base's classes
# check what every site keeps; class 16 checks the layer, from the root's own copies (etc/toweros/layer.manifest,
# etc/toweros/site/, usr/share/toweros/modules/) with the snapshot's libraries (rootfs/usr/lib/toweros/).
# Every check runs; each miss prints "check: FAIL <n> …" ("check: FAIL layer: …", "check: FAIL module NAME: …",
# "check: FAIL site: …" for class 16) and the exit is 1 if any failed. Warnings (sizes) never fail.
# tests/check-neg.test.sh tampers with a copy of a real out/<id> for each class and expects a failure.
SRC=/src OUT=/out IN=/inputs LOGF=
while [ $# -gt 0 ]; do
	case $1 in
	--src) SRC=$2; shift 2 ;;
	--out) OUT=$2; shift 2 ;;
	--inputs) IN=$2; shift 2 ;;
	--log) LOGF=$2; shift 2 ;;
	-*) echo "usage: check.sh [--src DIR] [--out DIR] [--inputs DIR] [--log FILE] <id>" >&2; exit 1 ;;
	*) break ;;
	esac
done
# shellcheck source=build/common.sh
. "$SRC/build/common.sh"
# the site libraries (R171): has, class 1's layer_toweros_manifest, and class 16's layer_verify, layer_run_checks;
# lib.sh's entry_opts (class 11) and entry_conf (class 12)
TW_SYSCONF_AWK=$SRC/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
for f in lib site sections modules layer layer-checks; do
	[ -f "$SRC/rootfs/usr/lib/toweros/$f.sh" ] || die "no rootfs/usr/lib/toweros/$f.sh in the snapshot"
	# shellcheck disable=SC1090
	. "$SRC/rootfs/usr/lib/toweros/$f.sh"
done
ID=$1
is_id "$ID" || die "usage: check.sh … <id>"
CFG=$SRC/config
V=$OUT/toweros/$ID
G=$OUT/gen/$ID
LOGF=${LOGF:-$OUT/build.log}
W=$(mktemp -d "${TMPDIR:-/tmp}/check.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$W"' EXIT
R=$W/root
nfail=0
fail() { echo "check: FAIL $*"; nfail=$((nfail + 1)); }
warn() { echo "check: WARN $*"; }
# policy N FUNC ARGS…: one of layer-checks.sh's base_* functions (the base's policy, which layer_checks runs on every
# layer build too, a host's included: one copy of each rule, R174), each line it prints a "FAIL N" line
policy() {
	_pc=$1
	shift
	"$@" > "$W/policy" 2>&1
	while IFS= read -r _pl; do fail "$_pc $_pl"; done < "$W/policy"
}
m() { sed -n "s/^$1=//p" "$V/manifest" | head -n 1; } # m KEY: the version's manifest's KEY= value
log "check: $ID"

# ---------------------------------------------------------------- 11 (first: everything else reads these files)
[ -d "$V" ] || die "no version dir $V"
set -- $(cd "$V" && ls | LC_ALL=C sort)
want="SHA256SUMS cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz"
have=$(printf '%s\n' "$@" | tr '\n' ' ')
[ "$have" = "$want " ] || fail "11 version dir holds [$have], not exactly [$want]"
[ "$(awk '{ print $2 }' "$V/SHA256SUMS" | LC_ALL=C sort | tr '\n' ' ')" = "${want#SHA256SUMS } " ] ||
	fail "11 SHA256SUMS does not list exactly the six artifacts"
(cd "$V" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || fail "11 SHA256SUMS does not verify"
# generation 1 beside the base, as gen_build writes one on a host: its layer, the layer's manifest, the base it was
# built on (the id and a newline: gen_base reads it with read -r) and the three's sums
gwant="SHA256SUMS base layer.cpio.zst layer.manifest"
gens=$(ls "$OUT/gen" 2> /dev/null | tr '\n' ' ')
[ "$gens" = "$ID " ] || fail "11 gen/ holds [$gens], not exactly $ID/"
if [ -d "$G" ]; then
	have=$(cd "$G" && ls | LC_ALL=C sort | tr '\n' ' ')
	[ "$have" = "$gwant " ] || fail "11 gen/$ID holds [$have], not exactly [$gwant]"
	[ "$(awk '{ print $2 }' "$G/SHA256SUMS" 2> /dev/null | LC_ALL=C sort | tr '\n' ' ')" = "${gwant#SHA256SUMS } " ] ||
		fail "11 gen/$ID/SHA256SUMS does not list exactly ${gwant#SHA256SUMS }"
	(cd "$G" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || fail "11 gen/$ID/SHA256SUMS does not verify"
	printf '%s\n' "$ID" | cmp -s - "$G/base" ||
		fail "11 gen/$ID/base does not hold $ID: generation 1 is built on its own base"
else
	fail "11 no gen/$ID/: generation 1 is not beside its base"
fi

# ---------------------------------------------------------------- unpack the base, generation 1's layer, the modloop
mkdir -p "$R" "$W/modloop"
(zstd -dc "$V/rootfs.cpio.zst" > "$W/rootfs.cpio") || fail "3 rootfs.cpio.zst does not decompress"
CPIO_BYTES=$(wc -c < "$W/rootfs.cpio")
(cd "$R" && cpio -idm < "$W/rootfs.cpio" 2> /dev/null) || fail "3 rootfs cpio does not unpack"
rm -f "$W/rootfs.cpio"
# the base's own manifest (class 1) and device nodes (class 3), before the layer's files go over them
cp "$R/etc/toweros-manifest" "$W/base.manifest" 2> /dev/null || : > "$W/base.manifest"
(cd "$R" && find . \( -type c -o -type b \) | LC_ALL=C sort | while IFS= read -r n; do
	stat -c '%n %A %u:%g %t:%T' "$n"; done) | sed 's|^\./||' > "$W/base.nodes"
# the layer over it (-u: its files replace the base's), as the kernel unpacks the entry's initrds in order
if [ -f "$G/layer.cpio.zst" ]; then
	if zstd -dc "$G/layer.cpio.zst" > "$W/layer.cpio" 2> /dev/null; then
		LAYER_BYTES=$(wc -c < "$W/layer.cpio")
		(cd "$R" && cpio -idmu < "$W/layer.cpio" 2> /dev/null) ||
			fail "layer: gen/$ID/layer.cpio.zst does not unpack over the base"
	else
		fail "layer: gen/$ID/layer.cpio.zst does not decompress"
	fi
	rm -f "$W/layer.cpio"
fi
# the layer's manifest in the root (R171): its cmdline, service and fetch records are read below; gen/<id>/'s is the
# same file (mkstick and gen_install read the entry's words from it)
LM=$R/etc/toweros/layer.manifest
[ -f "$LM" ] || fail "1 no /etc/toweros/layer.manifest: the root has no site layer (R171)"
cmp -s "$G/layer.manifest" "$LM" 2> /dev/null ||
	fail "11 gen/$ID/layer.manifest is not the layer's /etc/toweros/layer.manifest"
# 11 the cmdline: config/cmdline alone. An entry's options are the site's [kernel] cmdline words (the layer
# manifest's cmdline record), then it (mkstick, gen_install), so a site's word in it would be there twice
printf '%s\n' "$(cat "$CFG/cmdline")" | cmp -s - "$V/cmdline" ||
	fail "11 cmdline is not config/cmdline (a site's words are its layer's)"
# lib.sh's entry_opts: gen_install's, mkstick's and tower-stick-check's options, each one line, no word opt_refused
# refuses (root=, a softdog override (R124), console=); when it refuses, the plain assembly for class 12 and 15
if ! opts=$(entry_opts "$V" "$G"); then
	fail "11 the entry's options: $opts"
	opts="$(sed -n 's/^cmdline //p' "$LM" 2> /dev/null | head -n 1) $(head -n 1 "$V/cmdline" 2> /dev/null)"
fi
printf '%s\n' "$opts" > "$W/options"
# 11 site/: the stick's site source, which a host edits and builds its next generation from, is the one generation 1
# was built from (layer-build's copy in the root)
if [ -d "$OUT/site" ]; then
	diff -r "$OUT/site" "$R/etc/toweros/site" > /dev/null 2>&1 ||
		fail "11 site/ is not generation 1's site source (/etc/toweros/site)"
else
	fail "11 no site/"
fi
unsquashfs -n -d "$W/modloop/t" "$V/modloop.squashfs" > /dev/null 2>&1 || fail "2 modloop.squashfs does not unpack"
sqs=$(unsquashfs -s "$V/modloop.squashfs" 2> /dev/null)
printf '%s\n' "$sqs" | grep -qx 'Compression zstd' && printf '%s\n' "$sqs" | grep -qx 'Block size 1048576' ||
	fail "2 modloop.squashfs is not zstd with 1M blocks"

# ---------------------------------------------------------------- R5's compression levels (§2.11)
# squashfs records a non-default level in its compressor options; zstd -19 is the only level here with an 8 MiB
# window (-3: 2 MiB), which the frame header records
printf '%s\n' "$sqs" | grep -qx '[[:space:]]*compression-level 19' ||
	fail "2 modloop.squashfs is not zstd level 19 (R5; $(printf '%s\n' "$sqs" | grep -m 1 'compression-level' | tr -d '\t' || echo 'no level'))"
win=$(zstd -lv "$V/rootfs.cpio.zst" 2> /dev/null | sed -n 's/.*Window Size:.*(\([0-9]*\) B).*/\1/p' | head -n 1)
[ "${win:-0}" -ge 8388608 ] 2> /dev/null ||
	fail "3 rootfs.cpio.zst is not zstd -19 (R5; window ${win:-?} B < 8 MiB)"

# ---------------------------------------------------------------- 1 manifests
# M, toweros/<id>/manifest, is the base's: the base cpio's /etc/toweros-manifest, which names no site (§2.6)
M=$V/manifest
cmp -s "$M" "$W/base.manifest" || fail "1 toweros/$ID/manifest differs from the base cpio's /etc/toweros-manifest"
[ "$(m TOWEROS_ID)" = "$ID" ] || fail "1 TOWEROS_ID is '$(m TOWEROS_ID)'"
rev=$(m TOWEROS_GIT_REV)
printf '%s\n' "$rev" | grep -qx '[0-9a-f]\{40\}' || fail "1 TOWEROS_GIT_REV '$rev' is not 40 hex"
[ -z "${TOWEROS_GIT_REV:-}" ] || [ "$rev" = "$TOWEROS_GIT_REV" ] || fail "1 TOWEROS_GIT_REV $rev is not the tag's commit $TOWEROS_GIT_REV"
[ "$(m TOWEROS_PROFILE)" = release ] || fail "1 TOWEROS_PROFILE is '$(m TOWEROS_PROFILE)', not release (R162)"
bd=$(m TOWEROS_BUILD_DATE) idt=$(m TOWEROS_INPUTS_DATE)
for d in "$bd" "$idt"; do
	printf '%s\n' "$d" | grep -Eqx '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' || fail "1 date '$d' is not ISO 8601 UTC"
done
# the build instant (SOURCE_DATE_EPOCH) is taken before the fetch stage's `apk update`, so a fresh fetch is minutes
# after it; an --inputs-from snapshot is older. One hour of slack, never more.
ie=$(date -u -d "$idt" +%s 2> /dev/null) be=$(date -u -d "$bd" +%s 2> /dev/null)
[ -n "$ie" ] && [ -n "$be" ] && [ "$ie" -le $((be + 3600)) ] || fail "1 inputs date $idt is more than 1 h after the build date $bd"
# a host builds a layer of this base with --epoch TOWEROS_EPOCH (gen_build), and gets the build's bytes only if it is
# the instant the build used (image.sh: SOURCE_DATE_EPOCH, the build date's)
[ -n "$be" ] && [ "$(m TOWEROS_EPOCH)" = "$be" ] ||
	fail "1 TOWEROS_EPOCH '$(m TOWEROS_EPOCH)' is not the build date $bd in seconds"
[ "$(m TOWEROS_MODLOOP_SHA256)" = "$(sha "$V/modloop.squashfs")" ] || fail "1 TOWEROS_MODLOOP_SHA256 is not the modloop's sha256"
KVER=$(m TOWEROS_KVER)
[ -n "$KVER" ] || fail "1 no TOWEROS_KVER"
[ -n "$(m TOWEROS_ALPINE)" ] || fail "1 no TOWEROS_ALPINE"
grep -qx 'TOWEROS_FEATURES=' "$M" || fail "1 the base's TOWEROS_FEATURES is not empty (it enables no module)"
grep -q '^TOWEROS_BASE=' "$M" && fail "1 the base's manifest has a TOWEROS_BASE line (a generation's)"
grep -Eq '^# (upstream|layer) ' "$M" && fail "1 the base's manifest has a # upstream or # layer line (a generation's)"
npkg=$(grep -c '^# pkg ' "$M")
ninst=$(grep -c '^P:' "$R/lib/apk/db/installed" 2> /dev/null)
[ "$npkg" -gt 0 ] && [ "$npkg" = "$ninst" ] || fail "1 $npkg # pkg lines, $ninst installed packages"
[ "$(grep -c '^# input ' "$M")" = 5 ] || fail "1 not five # input lines"
for p in $(cfg_list "$CFG/fetched"); do
	grep -q "^# input $p-[0-9][^ ]* [0-9a-f]\{64\}\$" "$M" || fail "1 no # input line for $p"
done
grep -q '^# efi systemd-bootx64.efi [0-9a-f]\{64\}$' "$M" || fail "1 no # efi line"
grep -q '^# builder toweros-builder:[0-9a-f]\{12\} image=sha256:[0-9a-f]\{64\} tools=[0-9a-f]\{64\} drift=[^ ][^ ]*$' "$M" ||
	fail "1 no complete # builder line"
grep -q '^# index main ' "$M" && grep -q '^# index community ' "$M" || fail "1 no # index lines"
# GM, the root's /etc/toweros-manifest, is generation 1's, which layer-build --id writes into the layer: M's lines,
# TOWEROS_ID the generation's (the build's id) with TOWEROS_BASE after it, the layer's features, # upstream (the
# beszel agent's pin, when the site enables it) and # layer lines, and nothing else (layer_toweros_manifest)
GM=$R/etc/toweros-manifest
gid=$(sed -n 's/^TOWEROS_ID=//p' "$GM" 2> /dev/null | head -n 1)
[ "$gid" = "$ID" ] || fail "1 /etc/toweros-manifest's TOWEROS_ID is '$gid', not generation 1's id $ID"
if [ ! -f "$R/etc/toweros-features" ]; then
	fail "1 no /etc/toweros-features (the layer renders it, R171)"
elif layer_toweros_manifest "$M" "$ID" "$R/etc/toweros-features" "$LM" > "$W/genman" 2> /dev/null; then
	cmp -s "$W/genman" "$GM" || fail "1 /etc/toweros-manifest is not toweros/$ID/manifest with the layer's lines:" \
		"$(diff "$W/genman" "$GM" 2> /dev/null | grep '^[-+][^-+]' | head -n 4 | tr '\n' ' ')"
else
	fail "1 layer_toweros_manifest cannot make generation 1's manifest from toweros/$ID/manifest and the layer's"
fi
# the comparison above holds for a layer manifest without its site record too (an empty # layer site= on both sides)
site=$(sed -n 's/^site //p' "$LM" 2> /dev/null | head -n 1)
printf '%s\n' "$site" | grep -qx '[0-9a-f]\{64\}' && [ "$(grep -c '^# layer ' "$GM" 2> /dev/null)" = 1 ] &&
	grep -qx "# layer site=$site" "$GM" ||
	fail "1 /etc/toweros-manifest has no # layer line with the layer manifest's site digest"
for f in "$M" "$GM"; do
	[ "$f" = "$M" ] && n=toweros/$ID/manifest || n=/etc/toweros-manifest
	grep -v '^#' "$f" 2> /dev/null | grep -vq '^TOWEROS_[A-Z0-9_]*=[^ "'"'"']*$' &&
		fail "1 $n: a header line is not KEY=value without quotes or spaces"
done

# ---------------------------------------------------------------- 2 zfs-lts ↔ linux-lts ↔ zfs, from the modloop
mods=$W/modloop/t
[ "$(ls "$mods" 2> /dev/null)" = "$KVER" ] || fail "2 the modloop root holds [$(ls "$mods" 2> /dev/null | tr '\n' ' ')], not $KVER/"
zko=$mods/$KVER/extra/zfs.ko
if [ -f "$zko" ]; then
	case "$(modinfo -F vermagic "$zko")" in "$KVER "*) ;; *) fail "2 zfs.ko vermagic is not $KVER" ;; esac
	zmod=$(modinfo -F version "$zko" | cut -d- -f1)
	zpkg=$(awk '$0 == "P:zfs" { f = 1; next } f && /^V:/ { print substr($0, 3); exit } /^$/ { f = 0 }' "$R/lib/apk/db/installed")
	[ -n "$zmod" ] && [ "$zmod" = "${zpkg%-r*}" ] || fail "2 zfs module $zmod vs userland $zpkg"
else
	fail "2 no extra/zfs.ko in the modloop"
fi
lv=$(sed -n 's/^# input linux-lts-\([^ ]*\) .*/\1/p' "$M")
zv=$(sed -n 's/^# input zfs-lts-\([^ ]*\) .*/\1/p' "$M")
[ -n "$lv" ] && [ "$lv" = "$zv" ] || fail "2 zfs-lts $zv is not built for linux-lts $lv"
if [ -d "$IN/repo/main/x86_64" ]; then
	set -- "$IN/repo/main/x86_64"/zfs-lts-[0-9]*.apk
	tar -xzOf "$1" .PKGINFO 2> /dev/null | grep -qx "depend = linux-lts=$lv" || fail "2 zfs-lts .PKGINFO does not depend on linux-lts=$lv"
fi

# ---------------------------------------------------------------- 3 cpio contents
# /init, the absent paths and no man/doc: base_paths, the base's policy (a site's rootfs/ could change them)
policy 3 base_paths "$R"
# the files a site cannot remove (the layer deletes nothing, layer_diff), and the bootstrap modules against the
# modloop, which no host build has (the layer may not touch lib/modules/: layer-build refuses it)
for p in usr/share/zfs/compatibility.d/openzfs-2.3 sbin/blkid sbin/wipefs; do [ -f "$R/$p" ] || fail "3 /$p is missing"; done
# chronyd is built with NTS (R182): chrony.conf's servers are NTS ones, which a chronyd without it never uses, so the
# host would get no time and say nothing (Alpine's `chrony` is such a build, -NTS; config/packages takes chrony-nts).
# Asked in the root, as rc-depend is (class 9)
cv=$(env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$R" /usr/sbin/chronyd -v 2>&1 | head -n 1)
printf '%s\n' "$cv" | grep -q '[( ]+NTS[ )]' || fail "3 chronyd is not built with NTS (R182): ${cv:-no output}"
# the base's device nodes, exactly these (apk's --initdb makes them, kern §0; a host's layer build chroots into the base
# and uses its dev/null), each with its own number, which root_cpio keeps (R191): type, mode, owner, major:minor (hex)
printf '%s\n' 'dev/console crw------- 0:0 5:1' 'dev/null crw-rw-rw- 0:0 1:3' 'dev/random crw-rw-rw- 0:0 1:8' \
	'dev/urandom crw-rw-rw- 0:0 1:9' 'dev/zero crw-rw-rw- 0:0 1:5' > "$W/nodes.want"
cmp -s "$W/nodes.want" "$W/base.nodes" ||
	fail "3 the base's device nodes are not console 5:1, null 1:3, random 1:8, urandom 1:9, zero 1:5: $(diff "$W/nodes.want" "$W/base.nodes" | grep '^[-+][^-+]' | tr '\n' ' ')"
# every module's [fetch] file is the base's (image.sh step 6a, mod_fetch_all), upstream's and the site's own, enabled
# or not: mod_pins_check, which layer_checks (e) runs too (class 16, and a host's layer build). The upstream modules
# are the snapshot's; the site's own are the root's copy of the site source (etc/toweros/site/modules/, which class 16
# holds to the layer manifest): check.sh is not told the site.
PINMODS="$SRC/modules
$R/etc/toweros/site/modules"
mod_pins_check "$R" "$PINMODS" > "$W/pins" 2> "$W/pins.err"
case $? in
0) log "check: $(mod_pins "$PINMODS" | wc -l) module pins in the base" ;;
1) while IFS= read -r pin_l; do fail "3 $pin_l"; done < "$W/pins" ;;
*) fail "3 the modules' pins: $(sed 's/^layer: //' "$W/pins.err" | tr '\n' ' ')" ;;
esac
# bootstrap modules: the cpio's files = the closure of config/bootstrap-modules, per its own depmod and per the
# modloop's (compared without the .gz suffix), and every name resolves
NAMES=$(cfg_list "$CFG/bootstrap-modules")
mkdir -p "$W/mroot/lib/modules"
ln -s "$mods/$KVER" "$W/mroot/lib/modules/$KVER"
closure() { # closure ROOT: relative module paths without .ko/.ko.gz; a name that does not resolve → stderr
	for n in $NAMES; do
		if ! modprobe -d "$1" -S "$KVER" -D "$n" > "$W/dep" 2>&1; then
			echo "$n does not resolve in ${1##*/}" >&2
			continue
		fi
		awk '$1 == "insmod" { print $2 }' "$W/dep" | while read -r f; do
			[ -f "$f" ] || echo "$n needs missing $f" >&2
			echo "$f"
		done
	done | sed -e "s|^$1/lib/modules/$KVER/||" -e 's/\.gz$//' -e 's/\.ko$//' | LC_ALL=C sort -u
}
closure "$R" > "$W/c.cpio" 2> "$W/c.err"
[ ! -s "$W/c.err" ] || fail "3 cpio modules: $(tr '\n' ' ' < "$W/c.err")"
closure "$W/mroot" > "$W/c.modloop" 2> "$W/c.err"
[ ! -s "$W/c.err" ] || fail "3 modloop modules: $(tr '\n' ' ' < "$W/c.err")"
(cd "$R/lib/modules/$KVER" 2> /dev/null && find . -name '*.ko*' | sed -e 's|^\./||' -e 's/\.gz$//' -e 's/\.ko$//' | LC_ALL=C sort) > "$W/c.files"
[ -s "$W/c.files" ] || fail "3 no bootstrap modules in the cpio"
cmp -s "$W/c.files" "$W/c.cpio" || fail "3 the cpio's module files are not its own closure: $(diff "$W/c.cpio" "$W/c.files" | grep '^[-+][^-+]' | tr '\n' ' ')"
cmp -s "$W/c.files" "$W/c.modloop" || fail "3 the cpio's module files are not the modloop's closure: $(diff "$W/c.modloop" "$W/c.files" | grep '^[-+][^-+]' | tr '\n' ' ')"
log "check: bootstrap modules $(wc -l < "$W/c.files") files"

# ---------------------------------------------------------------- 4 inittab (§3.5, R37): the base's policy
policy 4 base_inittab "$R"

# ---------------------------------------------------------------- 5 sshd_config (§3.15): the base's policy
# what every site keeps; ListenAddress, AllowUsers, PermitRootLogin and the keys are the layer's (class 16, R171)
policy 5 base_sshd "$R"

# ---------------------------------------------------------------- 6 programs: the base's policy
# (a module's programs and daemons are its own checks, class 16)
policy 6 base_programs "$R"

# ---------------------------------------------------------------- 8 owners and modes: the base's policy
policy 8 base_owners "$R"

# ---------------------------------------------------------------- 9 runlevels and start order (R22): the base's policy
# config/runlevels' links, and the layer's: one per service record of its manifest (a module's [service], R171);
# config/order.expect's order by the root's rc-depend; the root's copies of the two lists (layer_checks reads a
# host's base's)
sed -n 's/^service \([^ ]*\) \([^ ]*\)$/\1 \2/p' "$LM" > "$W/services" 2> /dev/null
policy 9 base_runlevels "$R" "$CFG" "$W/services"

# ---------------------------------------------------------------- 10 modprobe.d, sysctl, interfaces, LVM (§3.15)
# the ids vfio-pci binds, the drivers a site keeps off its host, the udev names, the address and host.conf are the
# site's: the layer renders them and class 16 checks them (R171). What every site keeps is the base's policy.
policy 10 base_kernel "$R"
policy 10 base_lvm "$R"
# the fixed power button's driver (R152): what /etc/modules loads must be in the modloop
[ -n "$(find "$mods/$KVER/kernel/drivers/acpi" -name 'tiny-power-button.ko*' 2> /dev/null)" ] ||
	fail "10 no tiny-power-button.ko in the modloop: the power button does nothing (R152)"

# ---------------------------------------------------------------- 15 production timers (R124, R175)
# the production values, each set once and never again, the conf.d files sourced against this build's own options
# (generation 1's entry's), and the armed watchdog. check-timers.sh runs layer-checks.sh's base_timers, the base's
# policy.
sh "$SRC/build/check-timers.sh" "$R" "$W/options" > "$W/timers" 2>&1 ||
	fail "15 production timers: $(tr '\n' ';' < "$W/timers")"

# ---------------------------------------------------------------- 12 stick.img
# image.sh's step 16, which nothing else reads: the build removes it once this stage passes (R197)
img=$OUT/stick.img
if [ -f "$img" ]; then
	sfdisk -d "$img" > "$W/sf" 2> /dev/null || fail "12 sfdisk cannot read stick.img"
	[ "$(grep -c '^/' "$W/sf")" = 1 ] || fail "12 stick.img has not exactly one partition"
	grep -q '^label: gpt$' "$W/sf" || fail "12 stick.img is not GPT"
	grep -q 'type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B' "$W/sf" || fail "12 the partition is not type uefi"
	grep -q 'name="TOWEROS"' "$W/sf" || fail "12 the partition is not named TOWEROS"
	start=$(sed -n 's/^\/[^:]*: *start= *\([0-9]*\),.*/\1/p' "$W/sf")
	I="$img@@$((${start:-2048} * 512))"
	export MTOOLS_SKIP_CHECK=1
	mkdir -p "$W/stick"
	mcopy -s -n -i "$I" ::/EFI ::/loader ::/toweros ::/gen ::/site "$W/stick/" 2> /dev/null ||
		fail "12 mcopy cannot read stick.img"
	efi=$(sed -n 's/^# efi systemd-bootx64.efi //p' "$M")
	[ -f "$W/stick/EFI/BOOT/BOOTX64.EFI" ] && [ "$(sha "$W/stick/EFI/BOOT/BOOTX64.EFI")" = "$efi" ] ||
		fail "12 BOOTX64.EFI is not the manifest's # efi"
	[ "$(cat "$W/stick/loader/toweros-bootx64.sha256" 2> /dev/null)" = "$efi" ] || fail "12 loader/toweros-bootx64.sha256 is not the efi's sha"
	[ "$(cat "$W/stick/loader/loader.conf" 2> /dev/null)" = "$(printf 'timeout 3\nreboot-on-error yes')" ] ||
		fail "12 loader.conf is not timeout 3 + reboot-on-error yes"
	[ ! -e "$W/stick/loader/random-seed" ] || fail "12 loader/random-seed exists"
	# one entry, generation 1's (its id is the build's), on the base: the base's initrds, then the layer
	[ "$(ls "$W/stick/loader/entries" 2> /dev/null | tr '\n' ' ')" = "$ID.conf " ] ||
		fail "12 entries are [$(ls "$W/stick/loader/entries" 2> /dev/null | tr '\n' ' ')], not exactly $ID.conf"
	entry_conf "$ID" "$(cat "$W/options")" "$ID" > "$W/entry"
	cmp -s "$W/entry" "$W/stick/loader/entries/$ID.conf" || fail "12 the entry is not entry_conf's text"
	[ "$(ls "$W/stick/toweros" 2> /dev/null | tr '\n' ' ')" = "$ID " ] || fail "12 the stick's toweros/ is not exactly $ID/"
	for f in $want; do
		cmp -s "$V/$f" "$W/stick/toweros/$ID/$f" || fail "12 the stick's toweros/$ID/$f differs from the version dir"
	done
	[ "$(ls "$W/stick/toweros/$ID" 2> /dev/null | wc -l)" = 7 ] || fail "12 the stick's version dir has extra files"
	[ "$(ls "$W/stick/gen" 2> /dev/null | tr '\n' ' ')" = "$ID " ] || fail "12 the stick's gen/ is not exactly $ID/"
	for f in $gwant; do
		cmp -s "$G/$f" "$W/stick/gen/$ID/$f" || fail "12 the stick's gen/$ID/$f differs from gen/$ID/"
	done
	[ "$(ls "$W/stick/gen/$ID" 2> /dev/null | wc -l)" = 4 ] || fail "12 the stick's gen/$ID has extra files"
	diff -r "$OUT/site" "$W/stick/site" > /dev/null 2>&1 || fail "12 the stick's site/ is not site/"
else
	fail "12 no stick.img"
fi

# ---------------------------------------------------------------- 13 built unprivileged (R26)
if [ -f "$LOGF" ]; then
	grep -o 'caps CapEff=[0-9a-fA-F]* loop=[0-9]*' "$LOGF" > "$W/caps" || true
	grep -q . "$W/caps" || fail "13 build.log has no caps line"
	while read -r _ c l; do
		h=${c#CapEff=}
		v=$((0x$h))
		[ $((v & 1)) = 1 ] && [ $(((v >> 18) & 1)) = 1 ] && [ $(((v >> 27) & 1)) = 1 ] && [ $(((v >> 21) & 1)) = 0 ] &&
			[ "$l" = loop=0 ] || echo "$c $l"
	done < "$W/caps" > "$W/caps.bad"
	[ ! -s "$W/caps.bad" ] || fail "13 build.log records a privileged stage: $(tr '\n' ' ' < "$W/caps.bad")"
else
	fail "13 no build.log at $LOGF"
fi
caps_check > /dev/null || fail "13 check.sh's own container is privileged"

# ---------------------------------------------------------------- 16 the site's layer (R171)
# every path of the layer manifest is in the root as it says (layer_verify); the root is what the site's system.conf
# renders (layer_checks); each enabled module's checks and the site's own pass: all from the root's own copies, as
# layer-build ran them. Each miss is a "check: FAIL layer|module NAME|site: …" line, each failed call one in nfail.
SD=$R/etc/toweros/site
# layer_checks' base_runlevels reads the base's lists here (a host's layer build: the base root's TW_SHARE)
# shellcheck disable=SC2034 # read by layer_checks
TW_SHARE=$R/usr/share/toweros
if [ -f "$LM" ] && [ -f "$SD/system.conf" ]; then
	# built on this base, with its epoch: what a host's gen_build of the base and site/ writes, byte for byte
	lb=$(sed -n 's/^base //p' "$LM") le=$(sed -n 's/^epoch //p' "$LM")
	[ "$lb" = "$ID" ] || fail "layer: the layer manifest's base is '$lb', not $ID"
	[ "$le" = "$(m TOWEROS_EPOCH)" ] || fail "layer: the layer manifest's epoch is '$le', not the base's TOWEROS_EPOCH"
	(layer_verify "$R" "$LM") > /dev/null 2> "$W/lv" < /dev/null
	rc=$?
	sed 's/^layer: //; s/^/check: FAIL layer: /' "$W/lv"
	if [ "$rc" != 0 ]; then
		[ -s "$W/lv" ] || echo "check: FAIL layer: layer_verify failed (rc $rc)"
		nfail=$((nfail + 1))
	fi
	if sc_parse "$SD/system.conf" > "$W/recs" 2> "$W/sc"; then
		MODS="$R/usr/share/toweros/modules
$SD/modules"
		mod_resolve "$W/recs" "$MODS" > "$W/mods" 2> "$W/mr" || {
			fail "layer: the site's modules do not resolve: $(tr '\n' ' ' < "$W/mr")"
			: > "$W/mods"
		}
		(layer_run_checks "$W/recs" "$R" "$W/mods" "$SD") < /dev/null
		nfail=$((nfail + $?))
	else
		fail "layer: /etc/toweros/site/system.conf does not parse: $(tr '\n' ' ' < "$W/sc")"
	fi
else
	fail "layer: no /etc/toweros/layer.manifest or /etc/toweros/site/system.conf in the root"
fi

# ---------------------------------------------------------------- 14 sizes (warnings, R3)
# each limit is the larger of the last one and a measured build plus 10 %, rounded up (0.05 GiB, 5 MB): the example
# site's base with every module's packages, 2026-12-08, 278,293,824 B uncompressed, 76,657,468 B compressed. The RAM
# root (the base and generation 1's layer) and the layer's own size are lib.sh's layer_sizes, which a host's
# gen_build warns with too; the base's compressed size and the version dir are the build's alone.
vd=$(du -sb "$V" | cut -f1)
cz=$(wc -c < "$V/rootfs.cpio.zst")
lz=$(wc -c < "$G/layer.cpio.zst" 2> /dev/null || echo 0)
log "check: size cpio_uncompressed $CPIO_BYTES layer_uncompressed ${LAYER_BYTES:-0} rootfs.cpio.zst $cz layer.cpio.zst $lz version_dir $vd"
layer_sizes "$CPIO_BYTES" "${LAYER_BYTES:-0}" "$lz" > "$W/sizes"
while IFS= read -r l; do warn "14 $l"; done < "$W/sizes"
[ "$cz" -le 110000000 ] || warn "14 rootfs.cpio.zst is $cz B > 110 MB"
[ "$vd" -le 300000000 ] || warn "14 the version dir is $vd B > 0.30 GB"

if [ "$nfail" -gt 0 ]; then
	echo "check: $ID: $nfail check(s) FAILED"
	exit 1
fi
log "check: $ID: all checks passed"
