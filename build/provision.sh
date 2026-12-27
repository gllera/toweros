#!/bin/sh
# build/provision.sh [--local] [--no-seed | --seed DIR] -o OUT.img <id>[=ENTRY]...
# Makes a real stick image on the provisioning host, from this checkout's own builds (build.sh; design §2.8, R29, R175,
# R188). The seed (the host keys + root.hash, in the seed directory) never leaves the provisioning host: it goes into
# the image here, with no network, the image is written mode 0600, and the operator flashes it on that host and deletes
# it:
#   sudo dd if=OUT.img of=/dev/sdX bs=4M conv=fsync && rm OUT.img
# Checks, all before anything is written: (1) every version dir out/<id>/toweros/<id>/ (exactly the seven files, a
# pre-R175 build's NOT-MIRRORED marker skipped, never refused, and never copied by mkstick) passes `sha256sum -c`; (2)
# each id's tag in the git dir is the commit its manifest's TOWEROS_GIT_REV names (ids are unique per clone only: out/
# and the tags must be of one clone); (3) the efi is out/<first id>/systemd-bootx64.efi and equals the first manifest's
# `# efi` line; (4) a generation dir per id, or none (below); (5) the seed dir holds exactly SEED_FILES, each a
# non-empty regular file; (6) room where OUT goes; (7) the seed dir, OUT and TOWEROS_OUT hold no whitespace and no `:`
# (Docker's -v mounts them).
# Then: (8) mkstick.sh, lib.sh and build/Dockerfile come from the first id's commit (`git archive`); (9) the builder,
# toweros-builder:<sha256(that Dockerfile)[:12]> (the build's own tag: tw build and tw test name the same image), is
# built from it when this box lacks it, in this host's arch (its FROM is a multi-arch index): the only step with
# network, and it has no seed; (10) mkstick.sh runs in the builder with --network none, as the invoking user, every
# input and the seed mounted read-only, SEED_FILES in its environment (it copies exactly those), a fresh random
# partition GUID (no two sticks share LoaderDevicePartUUID), and verifies the stick by content. It writes the image and
# its stage and read-back copies (which hold the seed) into a mode-700 work dir next to OUT, its TMPDIR: never Docker's
# overlay in /var/lib/docker, so the seed only touches the disk OUT is on, which the operator picks (R28); (11) the
# image is moved to OUT, mode 0600, and the work dir removed (on any exit). Needs, where OUT goes, max(1 GiB, 3 × (the
# version dirs + the seed)): image + stage + read-back.
# --local is accepted and changes nothing (R175: there is one mode). There is no --append (R175): an entry's options are
# its build's, exactly, and a harness passes a word of its own outside the entries.
#   Dead stick:      provision.sh --seed SEED -o OUT.img <newest blessed id> [<the one before>]
# A build that made a generation (out/<id>/gen/<id>/) puts it on the stick with the first id's out/<id>/site; each id's
# entry (or its =ENTRY) becomes its generation's entry, each gen dir's SHA256SUMS is checked first. Ids must all have a
# gen dir or none.
#   First stick:     sh build/seed.sh ~/toweros-seed; sh build/provision.sh --seed ~/toweros-seed -o stick.img <id>
# --seed DIR names the seed dir (else TOWEROS_SEED); --no-seed makes a stick without one. One of the three is
# required (there is no default seed).
# Exit: 0 written; 2 refused, nothing written (usage included); 1 failed after writing (the work dir removed, no OUT);
# 130/143/129 on INT/TERM/HUP (the same: a closed terminal leaves no work dir, which holds the seed).
# Environment: TOWEROS_SEED (the seed dir; no default), TOWEROS_OUT (this checkout's out/), TOWEROS_GIT_DIR (the git
# dir the tags and scripts come from; default this clone's), TOWEROS_PROVISION_MIN_FREE (1073741824).
unset CDPATH
SEED=${TOWEROS_SEED:-}
MIN_FREE=${TOWEROS_PROVISION_MIN_FREE:-1073741824}
# a seed's files (build/seed.sh makes them): the seed dir holds these alone, and mkstick copies exactly these
SEED_FILES="ssh_host_rsa_key ssh_host_rsa_key.pub ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub root.hash"
NL='
'
TAB=$(printf '\t')

refuse() {
	echo "provision: ERROR: $*" >&2
	exit 2
}
die() {
	echo "provision: ERROR: $*" >&2
	exit 1
}
usage() { refuse "usage: provision.sh [--local] [--no-seed | --seed DIR] -o OUT.img <id>[=ENTRY]..."; }
# mountable WHAT PATH: PATH goes into a `docker run -v`, which splits at `:`
mountable() {
	case $2 in *[" $TAB:"]* | *"$NL"*) refuse "$1 $2 holds whitespace or ':', which a Docker mount cannot take: use another path" ;; esac
}
seed_file() { for _k in $SEED_FILES; do [ "$1" = "$_k" ] && return 0; done; return 1; }

out='' seed=1 seedset=''
while [ $# -gt 0 ]; do
	case $1 in
	-o) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
	--no-seed) seed=0 seedset=1; shift ;;
	--seed) [ $# -ge 2 ] || usage; SEED=$2 seed=1 seedset=1; shift 2 ;;
	--local) shift ;;
	-*) usage ;;
	*) break ;;
	esac
done
[ -n "$out" ] && [ $# -ge 1 ] || usage
if [ -z "$seedset" ] && [ -z "$SEED" ]; then
	refuse "no seed named: pass --seed DIR (build/seed.sh DIR makes one), set TOWEROS_SEED, or pass --no-seed"
fi
ids='' specs='' pairs=''
for s; do
	id=${s%%=*}
	printf '%s\n' "$id" | grep -qx 'toweros-[0-9]\{8\}\.[0-9]\{1,\}' || refuse "'$id' is not a build id"
	case $s in *=*) e=${s#*=} ;; *) e='' ;; esac
	case $e in *[!A-Za-z0-9.+-]*) refuse "bad entry name '$e'" ;; esac
	ids="$ids $id"
	pairs="$pairs $id=$e"
	specs="$specs /versions/$id${e:+=$e}"
done
# shellcheck disable=SC2086 # the ids: one word each
set -- $ids
first=$1

# where the versions, the efi, the tags and the scripts come from: this checkout's out/ and git dir
TOP=$(cd "$(dirname "$0")/.." && pwd) || refuse "cannot cd to the checkout"
OUTD=${TOWEROS_OUT:-$TOP/out}
[ -d "$OUTD" ] || refuse "no out dir $OUTD (TOWEROS_OUT)"
OUTD=$(cd "$OUTD" && pwd) || refuse "cannot cd to $OUTD"
mountable "the out dir" "$OUTD"
GITDIR=${TOWEROS_GIT_DIR:-$(git -C "$TOP" rev-parse --absolute-git-dir 2> /dev/null)} || refuse "$TOP is not a git checkout"
command -v docker > /dev/null 2>&1 || refuse "no docker on PATH: mkstick runs in the builder image"
vdir() { echo "$OUTD/$1/toweros/$1"; }

case $out in /*) ;; *) out=$PWD/$out ;; esac
outdir=$(dirname "$out")
[ -d "$outdir" ] || [ ! -e "$outdir" ] || refuse "$outdir is not a directory"
[ ! -d "$outdir" ] || outdir=$(cd "$outdir" && pwd) || refuse "cannot cd to $outdir"
out=$outdir/$(basename "$out")
mountable "-o" "$out"
[ ! -e "$out" ] && [ ! -L "$out" ] || refuse "$out exists: flash or delete it first"

# 1. every version, as built (a pre-R175 build's NOT-MIRRORED marker aside; mkstick never copies it)
for id in $ids; do
	v=$(vdir "$id")
	have=$(cd "$v" 2> /dev/null && ls | LC_ALL=C sort | tr '\n' ' ')
	have=$(printf '%s' "$have" | sed 's/^NOT-MIRRORED //')
	[ "$have" = "SHA256SUMS cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz " ] ||
		refuse "$v is not a complete built version dir"
	(cd "$v" && sha256sum -c SHA256SUMS > /dev/null) || refuse "$v fails its SHA256SUMS"
done

# 2. each id's tag is the commit its build was made from: an id is unique per clone only
for id in $ids; do
	rev=$(sed -n 's/^TOWEROS_GIT_REV=\([0-9a-f]\{40\}\)$/\1/p' "$(vdir "$id")/manifest")
	[ -n "$rev" ] || refuse "$(vdir "$id")/manifest names no TOWEROS_GIT_REV"
	tag=$(git --git-dir="$GITDIR" rev-parse -q --verify "refs/tags/$id^{commit}" 2> /dev/null) ||
		refuse "no tag $id in $GITDIR: provision from the clone that built it (TOWEROS_GIT_DIR)"
	[ "$tag" = "$rev" ] || refuse "$id is commit $tag in $GITDIR, but $OUTD/$id was built from $rev: ids are" \
		"unique per clone only, and these are two clones' (TOWEROS_OUT, TOWEROS_GIT_DIR)"
	[ "$id" != "$first" ] || firstrev=$tag
done

# 3. the efi of the first id, by its manifest's # efi line (checked here and again inside the container)
efi_sha=$(sed -n 's/^# efi systemd-bootx64\.efi \([0-9a-f]\{64\}\)$/\1/p' "$(vdir "$first")/manifest")
[ -n "$efi_sha" ] || refuse "$(vdir "$first")/manifest has no # efi line"
efi=$OUTD/$first/systemd-bootx64.efi
[ -f "$efi" ] || refuse "no $efi: out/$first is not a whole build"
[ "$(sha256sum < "$efi" | cut -d' ' -f1)" = "$efi_sha" ] || refuse "$efi is not $(vdir "$first")/manifest's efi ($efi_sha)"
for id in $ids; do
	e=$(sed -n 's/^# efi systemd-bootx64\.efi //p' "$(vdir "$id")/manifest")
	[ "$e" = "$efi_sha" ] || echo "provision: note: $id was built with another systemd-boot; the stick carries $first's"
done

# 4. the generations the build made (out/<id>/gen/<id>/), each with its own entry, and the first id's site.
# Every id has one or none: a mix is refused (make the stick from builds of one layout).
genargs='' withgen='' nogen=''
for id in $ids; do
	if [ -d "$OUTD/$id/gen/$id" ]; then withgen="$withgen $id"; else nogen="$nogen $id"; fi
done
[ -z "$withgen" ] || [ -z "$nogen" ] ||
	refuse "make the stick from builds of one layout: out/ has a generation for$withgen but none for$nogen"
if [ -n "$withgen" ]; then
	[ -d "$OUTD/$first/site" ] || refuse "$OUTD/$first/site does not exist"
	genargs="--site /site"
	for p in $pairs; do
		id=${p%%=*} e=${p#*=}
		g=$OUTD/$id/gen/$id
		(cd "$g" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || refuse "$g fails its SHA256SUMS"
		genargs="$genargs --gen /gens/$id${e:+=$e}"
	done
fi

# 5. the seed: SEED_FILES, and nothing else (mkstick copies exactly those; anything else here is someone's mistake)
seedarg=''
if [ "$seed" = 1 ]; then
	[ -d "$SEED" ] || refuse "no seed dir $SEED (build/seed.sh DIR makes one; or pass --no-seed)"
	SEED=$(cd "$SEED" && pwd) || refuse "cannot cd to the seed dir $SEED"
	mountable "the seed dir" "$SEED"
	extra=$(ls -A "$SEED" | while IFS= read -r f; do seed_file "$f" || printf ' %s' "$f"; done)
	[ -z "$extra" ] || refuse "the seed dir $SEED holds$extra besides the seed: only $SEED_FILES go on a stick; move the rest out"
	for f in $SEED_FILES; do
		[ -f "$SEED/$f" ] && [ ! -L "$SEED/$f" ] && [ -s "$SEED/$f" ] && [ -r "$SEED/$f" ] ||
			refuse "the seed lacks $f, or it is no non-empty file of its own (build/seed.sh DIR makes a seed)"
	done
	seedarg="--seed /seed"
fi

# 6. room for the image, mkstick's stage and its read-back, each about the versions + the seed
vdirs='' seedd=''
for id in $ids; do vdirs="$vdirs $(vdir "$id")"; done
[ "$seed" != 1 ] || seedd=$SEED
# shellcheck disable=SC2086 # the version dirs: no whitespace (mountable)
need=$(du -sbc $vdirs ${seedd:+"$seedd"} 2> /dev/null | tail -n 1 | cut -f1)
need=$((${need:-0} * 3))
[ "$need" -ge "$MIN_FREE" ] || need=$MIN_FREE
d=$outdir
while [ ! -d "$d" ]; do d=$(dirname "$d"); done
avail=$(df -B1 --output=avail "$d" | tail -n 1 | tr -d ' ')
[ "${avail:-0}" -ge "$need" ] || refuse "$outdir has $avail bytes free, provisioning needs $need (image + mkstick's stage + read-back)"

# ---------------------------------------------------------------- the writes
# shellcheck disable=SC2174 # OUT's own dir is the one made mode 700
if [ ! -d "$outdir" ]; then mkdir -p -m 700 "$outdir" || die "cannot create $outdir"; fi
# the work dir: next to OUT, on its disk, mode 700 (mktemp -d); the container's TMPDIR, removed on any exit
work=$(mktemp -d "$outdir/.provision-work.XXXXXX") || die "mktemp in $outdir failed"
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# 8. the build's own scripts and Dockerfile, from the commit step 2 checked
mkdir "$work/p" || die "mkdir $work/p failed"
git --git-dir="$GITDIR" archive --format=tar -o "$work/p.tar" "$firstrev" build rootfs/usr/lib/toweros/lib.sh ||
	die "git archive $first from $GITDIR failed"
tar -x -C "$work/p" -f "$work/p.tar" || die "unpacking the scripts failed"
rm -f "$work/p.tar"

# 9. the builder, from that Dockerfile: the one networked step, with no seed in it
[ -f "$work/p/build/Dockerfile" ] || die "$first's tree has no build/Dockerfile"
builder=toweros-builder:$(sha256sum < "$work/p/build/Dockerfile" | cut -c1-12)
if ! docker image inspect "$builder" > /dev/null 2>&1; then
	echo "provision: building $builder from $first's build/Dockerfile (with network, without the seed)"
	docker build -q -t "$builder" "$work/p/build" > /dev/null || die "docker build of $builder failed"
fi

# 10. mkstick in the builder: no network, the invoking user, every input read-only, fresh partition GUID
set -- --rm --network none --user "$(id -u):$(id -g)" -v "$work:/w" -v "$work/p:/p:ro" -v "$efi:/efi:ro"
for id in $ids; do set -- "$@" -v "$(vdir "$id"):/versions/$id:ro"; done
[ "$seed" != 1 ] || set -- "$@" -v "$SEED:/seed:ro"
if [ -n "$withgen" ]; then
	set -- "$@" -v "$OUTD/$first/site:/site:ro"
	for id in $ids; do set -- "$@" -v "$OUTD/$id/gen/$id:/gens/$id:ro"; done
fi
docker run "$@" -e TMPDIR=/w -e "EFI_SHA=$efi_sha" -e "SPECS=$specs" -e "SEEDARG=$seedarg" -e "GENARGS=$genargs" \
	-e "SEED_FILES=$SEED_FILES" "$builder" sh -c '
	umask 077
	cp /efi "$TMPDIR/efi" || exit 1
	[ "$(sha256sum < "$TMPDIR/efi" | cut -d" " -f1)" = "$EFI_SHA" ] || { echo "provision: the efi is not the manifest efi" >&2; exit 1; }
	exec sh /p/build/mkstick.sh -o /w/stick.img --efi "$TMPDIR/efi" --part-uuid "$(cat /proc/sys/kernel/random/uuid)" \
		$SEEDARG $GENARGS $SPECS
' || die "mkstick failed"

# 11. the image into place, mode 0600
[ -f "$work/stick.img" ] || die "mkstick wrote no image"
[ ! -e "$out" ] && [ ! -L "$out" ] || die "$out appeared meanwhile: the new image is not moved over it"
chmod 600 "$work/stick.img" && mv "$work/stick.img" "$out" || die "cannot move the image to $out"
[ "$(stat -c %a "$out")" = 600 ] || die "$out is not mode 0600"
echo "provision: $out ready (mode 0600$([ "$seed" = 1 ] && echo ', holds the seed: private host keys')):"
echo "  sudo dd if=$out of=/dev/sdX bs=4M conv=fsync && rm $out"
