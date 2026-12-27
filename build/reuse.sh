#!/bin/sh
# build/reuse.sh SRCDIR WORKDIR ID: the automatic-reuse check of build.sh (design §2.4, R104, R191), on the build host,
# for the build ID. Would a fetch change anything, and if so, what can it reuse? The candidate is the newest earlier
# build's inputs (this checkout's cache/inputs/<id>/ with an inputs.list, <id> sorting below ID by lib.sh's id_cmp:
# inputs another clone left under a later id are never a candidate). It must pass its inputs.list first (with repo/ and
# inputs.date): one that does not is left for the operator to look at, and the fetch reuses nothing of it. Then it is
# compared with what a fetch would start from now:
#   1. its inputs.key = inputs_key SRCDIR (config/packages, the site's packages and [fetch]es (TOWEROS_SITE, R171;
#      their names, versions and URLs, no pin: the upstream step checks those, R191), fetched, the apk keys,
#      tools/towerdev/fetch.py, the Dockerfile), and
#   2. its two frozen APKINDEX.tar.gz (sha256 from its inputs.list) = dl-cdn's current main and community indexes
#      (apk caches them byte for byte, so the downloaded file's sha256 is what a fetch would freeze).
# All equal: its id is written to WORKDIR/reuse.id; build.sh then builds exactly as `--inputs-from <id>` (repo/,
# inputs.date and inputs.key hard-linked, so TOWEROS_INPUTS_DATE keeps the snapshot time, R31). A difference (or
# dl-cdn unreachable): its id is written to WORKDIR/reuse.from instead, and build.sh fetches with its repo/ and
# inputs.list hard-linked in, the fetch keeping each apk that list names whose checksum and size the new index still
# gives and whose bytes still have the list's sha256 (R191), and every [fetch] downloaded.
# No candidate, or one that fails its list: both files empty, and build.sh fetches every file. One "build: inputs:"
# line says which and why. Exit 0 unless WORKDIR is unusable.
# Environment: TOWEROS_CACHE (cache/inputs) (as build.sh).
SRCDIR=$1 WD=$2 NEW=${3:-}
# shellcheck source=rootfs/usr/lib/toweros/lib.sh
. "$SRCDIR/rootfs/usr/lib/toweros/lib.sh" # id_cmp
# shellcheck source=build/common.sh
. "$SRCDIR/build/common.sh"
[ -d "$WD" ] || die "reuse.sh: no work dir '$WD'"
is_id "$NEW" || die "reuse.sh: '$NEW' is not a build id"
CACHE=${TOWEROS_CACHE:?}
{ : > "$WD/reuse.id" && : > "$WD/reuse.from"; } || die "cannot write $WD/reuse.id and reuse.from"

from=
fetch_because() {
	if [ -n "$from" ]; then
		log "build: inputs: fetching (reusing $from's unchanged apks): $*"
	else
		log "build: inputs: fetching: $*"
	fi
	exit 0
}
ids() { grep -x "$ID_BRE" | sort_ids; }

# ---------------------------------------------------------------- the candidate: the newest earlier local inputs
# a dir whose fetch finished (inputs.list is written last), of an id below the new one
cand=$(for d in "$CACHE"/toweros-*; do
	[ -s "$d/inputs.list" ] && [ "$(id_cmp "${d##*/}" "$NEW")" = '<' ] && echo "${d##*/}"
done | ids | tail -n 1)
[ -n "$cand" ] || fetch_because "no earlier build's inputs on this box"

# ---------------------------------------------------------------- the candidate itself, verified
# (a copy that fails is left for the operator to look at, and nothing of it is reused)
d=$CACHE/$cand
if ! (cd "$d" && sha256sum -c inputs.list > /dev/null 2>&1) || [ ! -d "$d/repo" ] || [ ! -s "$d/inputs.date" ]; then
	fetch_because "$cand fails its inputs.list (or has no repo/ or inputs.date)"
fi
from=$cand
echo "$cand" > "$WD/reuse.from"
okey=$(cat "$d/inputs.key" 2> /dev/null)
olist=$(grep '  repo/[a-z]*/x86_64/APKINDEX\.tar\.gz$' "$d/inputs.list")

# ---------------------------------------------------------------- 1. the config that resolves the closure
[ -n "$okey" ] || fetch_because "$cand has no inputs.key (made before automatic reuse)"
key=$(inputs_key "$SRCDIR")
if [ "$okey" != "$key" ]; then
	changed=$(printf '%s\n%s\n' "$okey" "$key" | sort | uniq -u | sed 's/^[^ ]*  //' | sort -u | paste -sd' ' -)
	fetch_because "config inputs changed since $cand: $changed"
fi

# ---------------------------------------------------------------- 2. dl-cdn's current indexes
for r in main community; do
	f=$WD/APKINDEX.$r.tar.gz
	curl -fsS --retry 2 --max-time 120 -o "$f" "$ALPINE_URL/$r/x86_64/APKINDEX.tar.gz" ||
		fetch_because "cannot download dl-cdn's $r index"
	new=$(sha "$f")
	desc=$(tar -xzOf "$f" DESCRIPTION 2> /dev/null)
	old=$(printf '%s\n' "$olist" | sed -n "s|^\([0-9a-f]\{64\}\)  repo/$r/x86_64/APKINDEX\.tar\.gz\$|\1|p")
	[ "$new" = "$old" ] || fetch_because "dl-cdn's $r index changed since $cand (now ${desc:-?} $new)"
	log "build: inputs: $r index unchanged since $cand (${desc:-?} $new)"
	rm -f "$f"
done

: > "$WD/reuse.from"
echo "$cand" > "$WD/reuse.id"
log "build: inputs: reusing $cand (local): same config inputs and dl-cdn indexes; inputs.date stays $(cat "$d/inputs.date")"
exit 0
