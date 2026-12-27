#!/bin/sh
# build/mkstick.sh -o OUT.img --efi FILE [-s SIZE] [--seed DIR] [--part-uuid UUID] [--site DIR]
#                  [--gen GENDIR[=ENTRY]]... VERSIONDIR[=ENTRY]...
# Writes a towerOS stick image with no loop device and no privileges (design §2.8): GPT with one ESP named TOWEROS
# (fixed label-id, fixed or given partition GUID), FAT32 label TOWEROS, EFI/BOOT/BOOTX64.EFI = --efi,
# loader/loader.conf (`timeout 3`, `reboot-on-error yes`, no default, R23), loader/toweros-bootx64.sha256, one
# entry per VERSIONDIR (loader/entries/<ENTRY>.conf from lib.sh's entry_conf; ENTRY defaults to the dir's
# basename; `<id>+3` makes a trial entry, `toweros-00000000.0` a relabel), the version dirs under
# toweros/<E_ID of ENTRY>/ (the files SHA256SUMS lists plus SHA256SUMS; a pre-R175 build's NOT-MIRRORED marker is never copied), and the optional
# seed/: --seed DIR copies exactly the files SEED_FILES names (the caller's list, in the environment: provision.sh's),
# each a regular file of DIR, and nothing else of DIR. --site DIR copies DIR to site/ (a link in it is refused). Each
# --gen GENDIR[=ENTRY] puts the files of GENDIR's SHA256SUMS (plus SHA256SUMS) in gen/<GENDIR's name>/, which must be
# the id of ENTRY (default: the name); its `base` file must name one of the VERSIONDIRs; its entry is entry_conf ID OPTS
# BASE, OPTS = lib.sh's entry_opts (the layer.manifest's `cmdline` words, then the base's cmdline file; a VERSIONDIR's
# own entry, its cmdline file alone: each one line, no word opt_refused refuses), exactly: nothing is added to them.
# With any --gen the VERSIONDIRs get no entries of their own. Then it reads everything back with mtools and checks it by
# content; any miss removes OUT and exits 1. A usage error (--seed without SEED_FILES included) exits 2 with nothing
# written.
# No bootctl, no loader/random-seed. With SOURCE_DATE_EPOCH set, two runs give identical bytes.
# POSIX sh; needs sfdisk, mkfs.vfat (dosfstools), mtools, coreutils (touch -d, truncate).
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
# shellcheck source=../rootfs/usr/lib/toweros/lib.sh
. "${TW_LIB:-$HERE/../rootfs/usr/lib/toweros/lib.sh}" || exit 1

LABEL_ID=6B3A2D51-0000-4000-8000-000000000001
FIXED_PART_UUID=6B3A2D51-0000-4000-8000-000000000002
OFF=1048576 # partition start: sector 2048

usage() {
	echo "usage: mkstick.sh -o OUT.img --efi FILE [-s SIZE] [--seed DIR] [--part-uuid UUID] [--site DIR] [--gen GENDIR[=ENTRY]]... VERSIONDIR[=ENTRY]..." >&2
	exit 2
}
die() {
	echo "mkstick: ERROR: $*" >&2
	exit 1
}

out= efi= size=2G seed= part_uuid=$FIXED_PART_UUID site= gens=
while [ $# -gt 0 ]; do
	case $1 in
	-o) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
	--efi) [ $# -ge 2 ] || usage; efi=$2; shift 2 ;;
	-s) [ $# -ge 2 ] || usage; size=$2; shift 2 ;;
	--seed) [ $# -ge 2 ] || usage; seed=$2; shift 2 ;;
	--part-uuid) [ $# -ge 2 ] || usage; part_uuid=$2; shift 2 ;;
	--site) [ $# -ge 2 ] || usage; site=$2; shift 2 ;;
	--gen) [ $# -ge 2 ] || usage; gens="$gens
$2"; shift 2 ;;
	--) shift; break ;;
	-*) usage ;;
	*) break ;;
	esac
done
[ -n "$out" ] && [ -n "$efi" ] && [ $# -ge 1 ] || usage
[ -f "$efi" ] || die "no efi file $efi"
if [ -n "$seed" ]; then
	[ -n "${SEED_FILES:-}" ] || { echo "mkstick: --seed needs SEED_FILES, the seed's file names (provision.sh's)" >&2; exit 2; }
	for f in $SEED_FILES; do
		case $f in */* | . | ..) echo "mkstick: SEED_FILES names '$f', no file name" >&2; exit 2 ;; esac
	done
	[ -d "$seed" ] || die "no seed dir $seed"
	for f in $SEED_FILES; do [ -f "$seed/$f" ] || die "the seed $seed lacks $f"; done
fi
if [ -n "$site" ]; then
	site=${site%/}
	[ ! -L "$site" ] || die "--site $site is a link"
	[ -d "$site" ] || die "no site dir $site"
	[ -z "$(find "$site" -type l)" ] || die "$site holds a link: $(find "$site" -type l | head -n 1)"
fi
printf '%s\n' "$part_uuid" | grep -qx '[0-9A-Fa-f]\{8\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{4\}-[0-9A-Fa-f]\{12\}' ||
	die "bad --part-uuid '$part_uuid'"
part_uuid=$(printf '%s' "$part_uuid" | tr 'a-f' 'A-F')
command -v sfdisk > /dev/null && command -v mkfs.vfat > /dev/null && command -v mcopy > /dev/null ||
	die "needs sfdisk, mkfs.vfat and mtools"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mkstick.XXXXXX") || die "mktemp failed"
ok=0
cleanup() {
	rm -rf "$tmp"
	[ "$ok" = 1 ] || rm -f "$out"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# site_lost: the first of site/'s names that the image lacks, " site/F: …" (mtools cannot write every name, con say, and
# writes some as another); nothing when it has them all, or no site/ at all (then it was full before it got there)
site_lost() {
	[ -n "$site" ] || return 0
	mkdir -p "$tmp/names" && mcopy -s -n -i "$out@@$OFF" ::/site "$tmp/names/" > /dev/null 2>&1
	[ -d "$tmp/names/site" ] || return 0
	(cd "$S" && find site) | LC_ALL=C sort | while IFS= read -r f; do
		[ -e "$tmp/names/$f" ] ||
			{ echo " $f: not in the image by that name: rename it, or, if the image is full, give a larger -s"; break; }
	done
}
# the image is only ever ours: an old OUT is replaced, and removed on any failure
rm -f "$out"

# ---------------------------------------------------------------- stage the tree
S=$tmp/stage
mkdir -p "$S/EFI/BOOT" "$S/loader/entries" "$S/toweros" || die "mkdir failed"
cp "$efi" "$S/EFI/BOOT/BOOTX64.EFI" || die "cannot copy $efi"
loader_conf > "$S/loader/loader.conf"
sha256sum < "$efi" | cut -d' ' -f1 > "$S/loader/toweros-bootx64.sha256"
dirs= entries=
for spec; do
	case $spec in
	*=*) src=${spec%%=*} entry=${spec#*=} ;;
	*) src=$spec entry= ;;
	esac
	src=${src%/}
	[ -n "$entry" ] || entry=${src##*/}
	entry_parse "$entry.conf" || die "'$entry' is not a versioned entry name (toweros-YYYYMMDD.N[+L[-D]])"
	dir=$E_ID
	case " $dirs " in *" $dir "*) die "two version dirs would land at toweros/$dir" ;; esac
	dirs="$dirs $dir"
	[ -n "$gens" ] || entries="$entries $entry"
	[ -s "$src/SHA256SUMS" ] || die "$src has no SHA256SUMS"
	[ -s "$src/cmdline" ] || die "$src has no cmdline"
	mkdir "$S/toweros/$dir" || die "mkdir failed"
	for f in $(awk '{ sub(/^\*/, "", $2); print $2 }' "$src/SHA256SUMS") SHA256SUMS; do
		case $f in */* | NOT-MIRRORED) die "$src/SHA256SUMS names '$f'" ;; esac
		cp "$src/$f" "$S/toweros/$dir/$f" || die "cannot copy $src/$f"
	done
	[ -z "$gens" ] || continue
	opts=$(entry_opts "$src") || die "$opts"
	entry_conf "$dir" "$opts" > "$S/loader/entries/$entry.conf"
done
tops="$S/EFI $S/loader $S/toweros"
gids=
oldifs=$IFS
IFS='
'
for spec in $gens; do
	IFS=$oldifs
	case $spec in
	*=*) src=${spec%%=*} entry=${spec#*=} ;;
	*) src=$spec entry= ;;
	esac
	src=${src%/}
	[ -n "$entry" ] || entry=${src##*/}
	entry_parse "$entry.conf" || die "'$entry' is not a versioned entry name (toweros-YYYYMMDD.N[+L[-D]])"
	gid=$E_ID
	[ "${src##*/}" = "$gid" ] || die "generation dir $src is not named $gid (the id of entry $entry)"
	case " $gids " in *" $gid "*) die "two generations would land at gen/$gid" ;; esac
	gids="$gids $gid" entries="$entries $entry"
	[ -s "$src/SHA256SUMS" ] || die "$src has no SHA256SUMS"
	read -r base < "$src/base" 2> /dev/null && [ -n "$base" ] || die "$src has no base"
	case " $dirs " in *" $base "*) ;; *) die "generation $gid names base $base, which is none of the version dirs:$dirs" ;; esac
	for f in layer.cpio.zst layer.manifest base; do
		awk '{ sub(/^\*/, "", $2); print $2 }' "$src/SHA256SUMS" | grep -qx "$f" || die "$src/SHA256SUMS does not list $f"
	done
	mkdir -p "$S/gen/$gid" || die "mkdir failed"
	for f in $(awk '{ sub(/^\*/, "", $2); print $2 }' "$src/SHA256SUMS") SHA256SUMS; do
		case $f in */* | NOT-MIRRORED) die "$src/SHA256SUMS names '$f'" ;; esac
		cp "$src/$f" "$S/gen/$gid/$f" || die "cannot copy $src/$f"
	done
	[ -r "$S/gen/$gid/layer.manifest" ] || die "cannot read $src/layer.manifest"
	# the layer's cmdline record (none: a site with no [kernel] cmdline), then the base's: entry_opts, gen_install's
	opts=$(entry_opts "$S/toweros/$base" "$S/gen/$gid") || die "$opts"
	entry_conf "$gid" "$opts" "$base" > "$S/loader/entries/$entry.conf"
done
IFS=$oldifs
[ -z "$gids" ] || tops="$tops $S/gen"
if [ -n "$site" ]; then
	mkdir "$S/site" && cp -R "$site/." "$S/site/" || die "cannot copy $site"
	tops="$tops $S/site"
fi
if [ -n "$seed" ]; then
	mkdir "$S/seed" || die "mkdir failed"
	for f in $SEED_FILES; do cp "$seed/$f" "$S/seed/$f" || die "cannot copy the seed's $f"; done
	tops="$tops $S/seed"
fi
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
	find "$S" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + || die "touch failed"
	export SOURCE_DATE_EPOCH
fi

# ---------------------------------------------------------------- image
truncate -s "$size" "$out" || die "cannot create $out"
printf 'label: gpt\nlabel-id: %s\nstart=2048, type=uefi, name="TOWEROS", uuid=%s\n' "$LABEL_ID" "$part_uuid" |
	sfdisk -q --no-reread --no-tell-kernel "$out" > /dev/null || die "sfdisk failed"
sec=$(sfdisk -d "$out" 2> /dev/null | sed -n 's/.*size= *\([0-9]*\),.*/\1/p')
[ -n "$sec" ] || die "cannot read the partition size back"
# the block count is mandatory: without it mkfs.vfat runs over the backup GPT (boot §2)
mkfs.vfat -F 32 -n TOWEROS --invariant --offset 2048 "$out" $((sec / 2)) > /dev/null || die "mkfs.vfat failed"
export MTOOLS_SKIP_CHECK=1
# shellcheck disable=SC2086
mcopy -s -m -i "$out@@$OFF" $tops ::/ ||
	{ l=$(site_lost); die "mcopy failed:${l:- is $size too small for it all? Give a larger -s}"; }

# ---------------------------------------------------------------- read-back verification (by content)
rb=$tmp/rb
mkdir "$rb" || die "mkdir failed"
mcopy -s -n -i "$out@@$OFF" ::/EFI ::/loader ::/toweros "$rb/" || die "read-back mcopy failed"
if [ -n "$seed" ]; then mcopy -s -n -i "$out@@$OFF" ::/seed "$rb/" || die "read-back of seed/ failed"; fi
if [ -n "$gids" ]; then mcopy -s -n -i "$out@@$OFF" ::/gen "$rb/" || die "read-back of gen/ failed"; fi
if [ -n "$site" ]; then mcopy -s -n -i "$out@@$OFF" ::/site "$rb/" || die "read-back of site/ failed"; fi
bad=
cmp -s "$rb/EFI/BOOT/BOOTX64.EFI" "$efi" || bad="$bad BOOTX64.EFI"
for f in loader.conf toweros-bootx64.sha256; do cmp -s "$rb/loader/$f" "$S/loader/$f" || bad="$bad loader/$f"; done
[ ! -e "$rb/loader/random-seed" ] || bad="$bad loader/random-seed"
[ "$(ls "$rb/loader/entries" | sort)" = "$(ls "$S/loader/entries" | sort)" ] || bad="$bad loader/entries(set)"
for e in $entries; do cmp -s "$rb/loader/entries/$e.conf" "$S/loader/entries/$e.conf" || bad="$bad $e.conf"; done
for d in $dirs; do
	[ "$(ls "$rb/toweros/$d" | sort)" = "$(ls "$S/toweros/$d" | sort)" ] || bad="$bad toweros/$d(set)"
	(cd "$rb/toweros/$d" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || bad="$bad toweros/$d"
done
for d in $gids; do
	[ "$(ls "$rb/gen/$d" | sort)" = "$(ls "$S/gen/$d" | sort)" ] || bad="$bad gen/$d(set)"
	(cd "$rb/gen/$d" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || bad="$bad gen/$d"
	cmp -s "$rb/gen/$d/base" "$S/gen/$d/base" || bad="$bad gen/$d/base"
done
[ -z "$gids" ] || [ "$(ls "$rb/gen" | sort)" = "$(ls "$S/gen" | sort)" ] || bad="$bad gen(set)"
if [ -n "$site" ]; then diff -r "$S/site" "$rb/site" > /dev/null 2>&1 || { l=$(site_lost); bad="$bad${l:- site/}"; }; fi
if [ -n "$seed" ]; then
	[ "$(ls -A "$rb/seed" | sort)" = "$(ls -A "$S/seed" | sort)" ] || bad="$bad seed(set)"
	for f in $SEED_FILES; do cmp -s "$S/seed/$f" "$rb/seed/$f" || bad="$bad seed/$f"; done
fi
[ -z "$bad" ] || die "read-back verification failed:$bad"
ok=1
echo "mkstick: $out ($size, partition $part_uuid):$entries${seed:+ + seed}${site:+ + site}; read-back OK"
