#!/bin/sh
# build/bump-lock.sh: build/builder.lock bumped to the versions Alpine serves now (design §2.3, R191), in this checkout,
# for the maintainer to review and commit. The Dockerfile is built without the lock (`--build-arg
# TOWEROS_LOCK=/dev/null --no-cache`: the tools at their newest, tagged toweros-builder:bump); its `apk list -I`,
# through common.sh's lock_lines, is the new lock, whose sha256 goes into the Dockerfile's RUN line; that new
# Dockerfile is built (toweros-builder:<its sha256[:12]>, the tag a build uses) and must install exactly the new lock
# (lock_check, with no drift at all). One line per package that changed, then the new tag.
# Writes build/builder.lock and build/Dockerfile, both at once and only once the new builder is proven; until then
# the new pair is a scratch copy of build/ under $TMPDIR, removed on every exit. Docker keeps the two images.
# Exit: 0 bumped, or nothing to bump (the lock is what Alpine serves; nothing written); 2 refused, nothing written
# (usage, no docker, a Dockerfile without exactly one lock sha256 line); 1 failed, nothing written (a docker build or
# run, or the new builder not the new lock).
# Environment: DOCKER_BUILDKIT (docker's; 0, the legacy builder, takes no attestation flags), TMPDIR (/tmp).
umask 022

refuse() {
	echo "bump-lock: $*" >&2
	exit 2
}
fail() {
	echo "bump-lock: ERROR: $*" >&2
	exit 1
}

[ $# -eq 0 ] || refuse "usage: build/bump-lock.sh"
B=$(cd "$(dirname "$0")" && pwd) || refuse "cannot find build/"
command -v docker > /dev/null 2>&1 || refuse "no docker on PATH"
SUMLINE="^RUN echo '[0-9a-f]\{64\}  /etc/toweros-builder.lock' | sha256sum -c - "
[ "$(grep -c "$SUMLINE" "$B/Dockerfile" 2> /dev/null)" = 1 ] ||
	refuse "$B/Dockerfile has no single \"RUN echo '<sha256>  /etc/toweros-builder.lock' | sha256sum -c -\" line"

W=$(mktemp -d "${TMPDIR:-/tmp}/bump-lock.XXXXXX") || fail "no scratch dir under ${TMPDIR:-/tmp}"
trap 'rm -rf "$W"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# the attestations (provenance, SBOM) carry their build time: one image id per build of one recipe; BuildKit's alone
AF=
if [ "${DOCKER_BUILDKIT:-}" != 0 ] && docker buildx version > /dev/null 2>&1; then
	AF="--provenance=false --sbom=false"
fi

echo "bump-lock: building the tools at their newest (toweros-builder:bump)"
# shellcheck disable=SC2086 # AF: the two flags, or none
docker build -q --no-cache $AF --build-arg TOWEROS_LOCK=/dev/null -t toweros-builder:bump "$B" > /dev/null ||
	fail "docker build of toweros-builder:bump failed"
docker run --rm --network none -v "$B:/b:ro" toweros-builder:bump sh -c '. /b/common.sh && apk list -I | lock_lines' \
	> "$W/new.lock" || fail "toweros-builder:bump's package list failed"
[ -s "$W/new.lock" ] || fail "toweros-builder:bump lists no package"
if cmp -s "$W/new.lock" "$B/builder.lock"; then
	echo "bump-lock: build/builder.lock is what Alpine serves now: nothing to bump"
	exit 0
fi

# the new pair, in a copy of build/ (the build context)
if ! { mkdir "$W/ctx" && cp -R "$B/." "$W/ctx/"; }; then fail "cannot copy $B"; fi
cat "$W/new.lock" > "$W/ctx/builder.lock" || fail "cannot write the new lock"
SUM=$(sha256sum < "$W/new.lock" | cut -d' ' -f1)
sed "s#^RUN echo '[0-9a-f]\{64\}  /etc/toweros-builder.lock'#RUN echo '$SUM  /etc/toweros-builder.lock'#" "$B/Dockerfile" \
	> "$W/ctx/Dockerfile" || fail "cannot write the new Dockerfile"
grep -q "^RUN echo '$SUM  /etc/toweros-builder.lock' | sha256sum -c - " "$W/ctx/Dockerfile" ||
	fail "the new Dockerfile does not carry the new lock's sha256"
TAG=toweros-builder:$(sha256sum < "$W/ctx/Dockerfile" | cut -c1-12)

echo "bump-lock: building $TAG from the new lock"
# shellcheck disable=SC2086 # AF: the two flags, or none
docker build -q $AF -t "$TAG" "$W/ctx" > /dev/null || fail "docker build of $TAG failed"
docker run --rm --network none -v "$W/ctx:/b:ro" "$TAG" \
	sh -c '. /b/common.sh && lock_check /b/builder.lock && [ "$LOCK_DRIFT" = none ]' ||
	fail "$TAG does not install exactly the new lock (the lines above): nothing written"

# what changed, one line a package
{
	sed 's/^\([^=]*\)=\(.*\)/O \1 \2/' "$B/builder.lock"
	sed 's/^\([^=]*\)=\(.*\)/N \1 \2/' "$W/new.lock"
} | awk '$1 == "O" { o[$2] = $3; n[$2] = 1 } $1 == "N" { w[$2] = $3; n[$2] = 1 }
	END {
		for (p in n) {
			a = (p in o) ? o[p] : "-"
			b = (p in w) ? w[p] : "-"
			if (a != b) print "  " p ": " a " -> " b
		}
	}' | LC_ALL=C sort
if ! { cat "$W/ctx/builder.lock" > "$B/builder.lock" && cat "$W/ctx/Dockerfile" > "$B/Dockerfile"; }; then
	fail "cannot write $B/builder.lock and $B/Dockerfile: restore them from git"
fi
echo "bump-lock: build/builder.lock and build/Dockerfile written; the builder is $TAG: review and commit both"
