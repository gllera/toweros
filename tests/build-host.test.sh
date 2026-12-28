#!/bin/sh
# tests/build-host.test.sh: build.sh's host side (design §2.1–§2.2, §5.1), the launcher of tools/towerdev/build.py,
# and build/common.sh's caps_check and keys_check. Runs on the build host (`sh tests/build-host.test.sh`): a temp repo
# with a made-up fork's towerdev/local.py, TOWEROS_DRY_RUN=1 (build.sh stops after the snapshot, before any docker
# call); then the full path with docker stubbed (stages, the exit codes through the tee wrapper, the snapshot trap,
# --inputs-from, no deletion: R175, the build is local only), --site (R171), `tw fetch --upstream-only`
# (tools/towerdev/fetch.py: the upstream/fetch/<sha256> layout of the modules' [fetch]es), provision.sh and common.sh's
# config and site helpers and its bootstrap closure (mod_closure). Needs git and python3 >= 3.12 (tools/tw).
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

# TOWEROS_LOG, set, makes build.py skip its tee wrapper
unset TOWEROS_LOG

require "a host suite: sh tests/build-host.test.sh" git python3
PATH=$REALPATH python3 -c 'import sys; sys.exit(sys.version_info < (3, 12))' ||
	{ echo "$SUITE: SKIP: python3 here is older than 3.12 (tools/tw refuses it)"; finish; }
git_sandbox

SDE=1790000000 # 2026-09-21T14:13:20Z
D=20260921

capfx() { mkdir -p "$TW_PROC/self"; printf 'Name:\tsh\nCapInh:\t0000000000000000\nCapEff:\t%s\nCapBnd:\t%s\n' "$1" "$1" > "$TW_PROC/self/status"; }

# the network shape this release takes (layer_refusals): [nic lan0], the port of [bridge br0]
RELEASE_NET='[nic lan0]
mac = 02:00:00:00:00:01
[bridge br0]
ports = lan0
'
# twcopy DIR: DIR/tools/tw and the modules of DIR/tools/towerdev/ that build.sh and the fetch run (the image's tools/
# inputs)
twcopy() {
	mkdir -p "$1/tools/towerdev"
	cp "$ROOT/tools/tw" "$1/tools/"
	cp "$ROOT/tools/towerdev/__init__.py" "$ROOT/tools/towerdev/__main__.py" "$ROOT/tools/towerdev/build.py" \
		"$ROOT/tools/towerdev/extension.py" "$ROOT/tools/towerdev/fetch.py" "$ROOT/tools/towerdev/shell.py" "$1/tools/towerdev/"
	# a made-up fork's own module (never this checkout's: the suite reads the same in a fork and in the public copy):
	# its default site, and the hooks of the mirror mode R175 retired, which nothing reads any more
	cat > "$1/tools/towerdev/local.py" << 'LOCAL'
"""A made-up fork's towerdev/local.py (tests/build-host.test.sh)."""
DEFAULT_SITE = "hv1"
DEFAULT_BUILD_MODE = "mirror"
BUILD_ENV = {"TOWEROS_MIRROR_HOST": "user@mirror.invalid", "TOWEROS_MIRROR": "/srv/toweros-mirror"}


def preflight(build) -> None:
    from .build import Fail

    raise Fail("the retired preflight hook ran")
LOCAL
}
# mkrepo: $O = bare origin, $W = a clone holding build.sh + what its host side needs, pushed
mkrepo() {
	O=$T/work/origin.git W=$T/work/repo
	git init -q --bare "$O"
	git -C "$O" symbolic-ref HEAD refs/heads/main
	git init -q "$W"
	git -C "$W" checkout -q -b main
	mkdir -p "$W/build" "$W/config" "$W/rootfs/etc" "$W/rootfs/usr/lib/toweros" "$W/sites/plain"
	cp "$ROOT/build.sh" "$W/"
	cp "$ROOT/build/common.sh" "$ROOT/build/reuse.sh" "$W/build/"
	twcopy "$W"
	# the site (R171): the libraries that read it, the upstream modules (beszel's pin is its [fetch]) and sites/hv1, the
	# full fixture site (every section, every module), whose system.conf the preflight validates (the schema and
	# layer-checks.sh's layer_refusals, with lib.sh's opt_refused); sites/plain enables no module and has the shape
	# this release takes
	mkdir -p "$W/rootfs/usr/share/toweros"
	cp "$ROOT/rootfs/usr/lib/toweros/lib.sh" "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$ROOT/rootfs/usr/lib/toweros/site.sh" \
		"$ROOT/rootfs/usr/lib/toweros/sections.sh" "$ROOT/rootfs/usr/lib/toweros/modules.sh" \
		"$ROOT/rootfs/usr/lib/toweros/layer-checks.sh" "$W/rootfs/usr/lib/toweros/"
	cp "$ROOT/rootfs/usr/share/toweros/system.schema" "$W/rootfs/usr/share/toweros/"
	cp -R "$ROOT/modules" "$W/"
	mkdir -p "$W/sites/hv1"
	cp "$ROOT/tests/fixtures/sites/full/system.conf" "$W/sites/hv1/"
	printf '[host]\nname = plain\nip4 = 10.0.0.2/24\ngw4 = 10.0.0.1\n%s' "$RELEASE_NET" > "$W/sites/plain/system.conf"
	cp "$ROOT/.gitignore" "$W/"
	echo hello > "$W/rootfs/etc/motd"
	git -C "$W" add -A
	git -C "$W" commit -qm init
	git -C "$W" remote add origin "$O"
	git -C "$W" push -q origin main 2> /dev/null
	stub ssh 'echo ok'
}
# addsite NAME: sites/NAME/system.conf = stdin, committed and pushed
addsite() {
	mkdir -p "$W/sites/$1"
	cat > "$W/sites/$1/system.conf"
	git -C "$W" add -A
	git -C "$W" commit -qm "site $1"
	git -C "$W" push -q origin main 2> /dev/null
}
# build [ARGS]: dry run in $W; output in $T/out, status in $T/rc
build() {
	(cd "$W" && SOURCE_DATE_EPOCH=$SDE TOWEROS_DRY_RUN=1 TOWEROS_ARCH=x86_64 sh ./build.sh "$@") > "$T/out" 2>&1
	echo $? > "$T/rc"
}
rc() { cat "$T/rc"; }
out_has() { grep -q -- "$1" "$T/out"; }
built_id() { sed -n 's/^build: id //p' "$T/out" | tail -n 1; }
snapshot() { sed -n 's/^build: snapshot //p' "$T/out" | tail -n 1; }
remote_tags() { git -C "$W" ls-remote --tags --refs origin 'refs/tags/toweros-*' | sed 's|.*refs/tags/||' | sort; }
local_tags() { git -C "$W" tag -l 'toweros-*'; }
# ltag NAME: an annotated tag in the clone (an id another build made)
ltag() { git -C "$W" tag -a "$1" -m x; }

# ---------------------------------------------------------------- preflight refusals
t dirty-tracked
mkrepo
echo changed > "$W/rootfs/etc/motd"
build
check "a modified tracked file is refused" not [ "$(rc)" = 0 ]
check "message names the dirty tree" out_has 'dirty'
check "no tag pushed" [ -z "$(remote_tags)" ]

t dirty-untracked
mkrepo
echo x > "$W/rootfs/etc/new"
build
check "an untracked file is refused" not [ "$(rc)" = 0 ]
check "no tag pushed" [ -z "$(remote_tags)" ]

# README section 4 writes it into the checkout; it holds the host's private keys
t stick-image-in-the-checkout
mkrepo
echo x > "$W/stick.img"
build
check "a stick.img left in the checkout does not refuse the build" [ "$(rc)" = 0 ]
check "and git ignores it" [ -z "$(git -C "$W" status --porcelain)" ]

t dirty-staged
mkrepo
echo y > "$W/rootfs/etc/motd"
git -C "$W" add rootfs/etc/motd
build
check "a staged change is refused" not [ "$(rc)" = 0 ]

# R175: the build is local only. `--no-mirror` and the mirror mode of a fork's local.py (DEFAULT_BUILD_MODE, BUILD_ENV,
# preflight: the made-up one above sets all three) mean nothing: a plain build and a --local build are the same
t no-mirror-mode
mkrepo
build --no-mirror
check "--no-mirror is refused with rc 2" [ "$(rc)" = 2 ]
check "with the usage" out_has '^usage: build.sh'
check "which no longer names --no-mirror" not out_has 'no-mirror'
check "nothing tagged" [ -z "$(local_tags)" ]
build
check "a plain build ignores the fork's mirror mode, its env and its hook (rc 0)" [ "$(rc)" = 0 ]
check "no ssh" [ "$(ncalls '^ssh')" = 0 ]
check "no hook ran" not out_has 'retired preflight'
check "the tag is local" [ "$(local_tags)" = "toweros-$D.1" ]
check "and pushed nowhere" [ -z "$(remote_tags)" ]
build --local
check "--local is accepted and changes nothing" [ "$(rc)" = 0 ]
check "the next id is .2" [ "$(built_id)" = "toweros-$D.2" ]

# ---------------------------------------------------------------- --site (R171): which sites/<name>/ the layer is built from
t site-default
mkrepo
build
check "rc 0" [ "$(rc)" = 0 ]
check "the site is the fork's DEFAULT_SITE, hv1, by default" out_has '^build: site hv1$'

t site-flag
mkrepo
build --site plain
check "--site plain builds (dry run rc 0)" [ "$(rc)" = 0 ]
check "the log names the site" out_has '^build: site plain$'

t site-env
mkrepo
(cd "$W" && TOWEROS_SITE=plain SOURCE_DATE_EPOCH=$SDE TOWEROS_DRY_RUN=1 TOWEROS_ARCH=x86_64 sh ./build.sh) > "$T/out" 2>&1
echo $? > "$T/rc"
check "TOWEROS_SITE=plain is --site plain" [ "$(rc)" = 0 ]
check "the log names it" out_has '^build: site plain$'
(cd "$W" && TOWEROS_SITE=plain SOURCE_DATE_EPOCH=$SDE TOWEROS_DRY_RUN=1 TOWEROS_ARCH=x86_64 sh ./build.sh --site hv1) > "$T/out" 2>&1
check "--site wins over TOWEROS_SITE" out_has '^build: site hv1$'

t site-missing
mkrepo
build --site nosuch
check "a site with no sites/<name>/system.conf is refused" not [ "$(rc)" = 0 ]
check "the message names the file" out_has 'sites/nosuch/system.conf'
check "before any tag" [ -z "$(remote_tags)" ]
build --site ../hv1
check "a site name that is not a plain name is refused" not [ "$(rc)" = 0 ]
check "before any tag" [ -z "$(remote_tags)" ]
build --site
check "--site without a name is refused with the usage" out_has 'usage: build.sh'
check "the usage names --site" out_has '--site NAME'

# system.conf is judged at the preflight as layer-build judges it (the parser, the schema, the enabled modules'
# options, layer_refusals), with the same lines, before an id is taken, the inputs fetched or the base built
t site-invalid
mkrepo
addsite bad << EOF
[host]
name = bad
ip4 = 10.0.0.2/24
gw4 = 10.0.0.1
bogus = 1
${RELEASE_NET}[module beszel]
listen = 10.0.0.2:45876
key = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFullSiteHubKeyFullSiteHubKeyFullSiteHubKeyF
EOF
build --site bad
check "a key the schema lacks is refused" [ "$(rc)" = 1 ]
check "with the validator's line, as layer-build prints it" out_has '^system.conf: \[host\] bogus: unknown key$'
check "and a line naming the site's file" out_has '^build: ERROR: sites/bad/system.conf is refused'
check "before any tag (origin)" [ -z "$(remote_tags)" ]
check "before any tag (the clone)" [ -z "$(local_tags)" ]
check "no ssh" [ "$(ncalls '^ssh')" = 0 ]
addsite bad << EOF
[host]
name = bad
ip4 = 10.0.0.2/24
gw4 = 10.0.0.1
${RELEASE_NET}[module beszel]
listen = 10.0.0.2
key = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFullSiteHubKeyFullSiteHubKeyFullSiteHubKeyF
EOF
build --site bad
check "a module option of the wrong type is refused" [ "$(rc)" = 1 ]
check "with the validator's line" out_has "^system.conf: \\[module beszel\\] listen: '10.0.0.2' is not addrport\$"
check "before any tag" [ -z "$(remote_tags)$(local_tags)" ]
addsite bad << EOF
[host]
name = bad
ip4 = 10.0.0.2/24
gw4 = 10.0.0.1
${RELEASE_NET}[module nosuch]
EOF
build --site bad
check "a module there is none of is refused" [ "$(rc)" = 1 ]
check "with mod_resolve's one line" out_has '^layer: \[module nosuch\]: no such module$'
check "before any tag" [ -z "$(remote_tags)$(local_tags)" ]

t site-refusals
mkrepo
addsite dyn << EOF
[host]
name = dyn
ip4 = dhcp
$RELEASE_NET
EOF
build --site dyn
check "ip4 = dhcp is refused at the preflight" [ "$(rc)" = 1 ]
check "with layer_checks' line, byte for byte" out_has '^check: FAIL layer: ip4 = dhcp is not in this release: give a static address with its prefix$'
check "before any tag" [ -z "$(remote_tags)$(local_tags)" ]
build --local --site dyn
check "--local: refused too" [ "$(rc)" = 1 ]
check "--local: before its tag in the clone" [ -z "$(local_tags)" ]
addsite flat << EOF
[host]
name = flat
ip4 = 10.0.0.2/24
gw4 = 10.0.0.1
[nic eth0]
mac = 02:00:00:00:00:01
[user admin]
EOF
build --site flat
check "a site off the supported shape: refused" [ "$(rc)" = 1 ]
check "every refusal is printed, in layer_checks' order" \
	[ "$(sed -n 's/^check: FAIL layer: //p' "$T/out" | cut -c1-24 | tr '\n' '|')" = 'bless judges br0 and lan|[user admin]: users othe|' ]
check "before any tag" [ -z "$(remote_tags)$(local_tags)" ]
addsite two << EOF
[host]
name = two
ip4 = 10.0.0.2/24
gw4 = 10.0.0.1
${RELEASE_NET}[nic lan1]
mac = 02:00:00:00:00:02
[bridge br1]
ports = lan1
EOF
build --site two
check "two [bridge]s: refused" [ "$(rc)" = 1 ]
check "with the renderers' line, as layer-build stops on it" out_has '^sections: one \[bridge\] at most in this release$'
check "and no check line (layer-build stops before its checks)" not out_has '^check: FAIL'
check "before any tag" [ -z "$(remote_tags)$(local_tags)" ]
build --site plain
check "the supported site shape builds (dry run rc 0)" [ "$(rc)" = 0 ]
check "and says it validated" out_has '^build: sites/plain/system.conf validates$'

t not-x86
mkrepo
(cd "$W" && SOURCE_DATE_EPOCH=$SDE TOWEROS_DRY_RUN=1 TOWEROS_ARCH=aarch64 sh ./build.sh) > "$T/out" 2>&1
echo $? > "$T/rc"
check "a non-x86_64 build host is refused" not [ "$(rc)" = 0 ]
check "before any tag" [ -z "$(remote_tags)" ]

t bad-arg
mkrepo
build --frobnicate
check "an unknown option is refused" not [ "$(rc)" = 0 ]
build --dev
check "--dev is retired (R162): refused as an unknown option" [ "$(rc)" = 2 ]
check "with the usage" out_has 'usage: build.sh'
check "which no longer names it" not out_has '--dev'
check "before any tag" [ -z "$(remote_tags)" ]

# ---------------------------------------------------------------- id allocation
t first-and-second
mkrepo
build
check "a clean committed rev builds (dry run rc 0)" [ "$(rc)" = 0 ]
check "the first id of the day is .1" [ "$(built_id)" = "toweros-$D.1" ]
check "the tag is in the clone" [ "$(local_tags)" = "toweros-$D.1" ]
check "and on no remote" [ -z "$(remote_tags)" ]
check "the tag is annotated" [ "$(git -C "$W" cat-file -t "toweros-$D.1")" = tag ]
check "the tag names HEAD" [ "$(git -C "$W" rev-parse "toweros-$D.1^{commit}")" = "$(git -C "$W" rev-parse HEAD)" ]
check "the rev is recorded (40 hex)" out_has "^build: rev $(git -C "$W" rev-parse HEAD)\$"
check "dry run stops before docker" out_has 'dry run'
build
check "the second build of the day is .2" [ "$(built_id)" = "toweros-$D.2" ]
check "both tags in the clone" [ "$(local_tags | tr '\n' ' ')" = "toweros-$D.1 toweros-$D.2 " ]
check "none on a remote" [ -z "$(remote_tags)" ]
check "no ssh" [ "$(ncalls '^ssh')" = 0 ]

# ---------------------------------------------------------------- no origin, no push (R170, R175)
t local-no-origin
mkrepo
git -C "$W" remote remove origin
build --local
check "--local: a committed rev with no origin builds (dry run rc 0)" [ "$(rc)" = 0 ]
check "--local: the first id of the day is .1" [ "$(built_id)" = "toweros-$D.1" ]
check "--local: the tag is in the clone, annotated" [ "$(git -C "$W" cat-file -t "toweros-$D.1")" = tag ]
check "--local: no ssh at all (no fork preflight hook)" [ "$(ncalls '^ssh')" = 0 ]
build --local
check "--local: the second id of the day is .2, from the clone's tags" [ "$(built_id)" = "toweros-$D.2" ]

t local-unpushed
mkrepo
echo more > "$W/rootfs/etc/motd"
git -C "$W" commit -qam more
build --local
check "--local: an unpushed rev builds" [ "$(rc)" = 0 ]
check "--local: no tag pushed to the origin it has" [ -z "$(remote_tags)" ]
check "--local: the tag names HEAD" [ "$(git -C "$W" rev-parse "toweros-$D.1^{commit}")" = "$(git -C "$W" rev-parse HEAD)" ]

t local-dirty
mkrepo
echo dirty > "$W/rootfs/etc/motd"
build --local
check "--local still refuses a dirty tree" [ "$(rc)" = 1 ]
check "nothing tagged" [ -z "$(local_tags)" ]
check "--local: the message asks for a commit" out_has '^build: ERROR: dirty tree: commit first'
check "--local: and never for a push (it pushes nothing)" not out_has 'push'

t local-above-clone-tags
mkrepo
git -C "$W" remote remove origin
git -C "$W" tag -a "toweros-$D.7" -m x
build --local
check "--local: the next id is above the clone's newest tag of the day" [ "$(built_id)" = "toweros-$D.8" ]

t refs-parse
mkrepo
ltag "toweros-$D.1"
ltag "toweros-$D.9"
ltag "toweros-$D.10"
build
check "annotated .1 .9 .10 in the clone give .11 (numeric)" [ "$(built_id)" = "toweros-$D.11" ]

t utc-date
mkrepo
(cd "$W" && TZ=Pacific/Kiritimati SOURCE_DATE_EPOCH=$SDE TOWEROS_DRY_RUN=1 TOWEROS_ARCH=x86_64 sh ./build.sh) > "$T/out" 2>&1
check "the date comes from SOURCE_DATE_EPOCH in UTC (not local +14 h)" [ "$(built_id)" = "toweros-$D.1" ]
check "the build date is logged in ISO 8601 UTC" out_has '^build: date 2026-09-21T14:13:20Z$'

t clock-skew
mkrepo
ltag "toweros-20260922.1"
build
check "a newest tag dated after SOURCE_DATE_EPOCH is refused" not [ "$(rc)" = 0 ]
check "message names the order" out_has 'sorts'
check "no new tag" [ "$(local_tags)" = "toweros-20260922.1" ]
check "no tag for the refused id" [ -z "$(git -C "$W" tag -l "toweros-$D.*")" ]

t clock-behind
# the commit is dated after SOURCE_DATE_EPOCH (2026-09-21): the files the build writes would carry a time below the
# commit's, which the clamp leaves (image.sh step 14)
mkrepo
build
check "a build whose time is before the commit's: rc 0" [ "$(rc)" = 0 ]
check "it warns: this build will not reproduce" out_has "^build: WARNING: the build's time is before the commit's ([0-9]*): .*will not reproduce\$"
GIT_COMMITTER_DATE="@1780000000 +0000" git -C "$W" commit -q --allow-empty -m older
build
check "a commit dated before it: no warning" not out_has 'WARNING'

t foreign-tags
mkrepo
ltag "toweros-$D.3-test"
ltag "toweros-$D.x"
build
check "non-numeric suffixes are ignored" [ "$(built_id)" = "toweros-$D.1" ]

# ---------------------------------------------------------------- snapshot
t snapshot
mkrepo
echo 'rootfs/ignored.txt' >> "$W/.git/info/exclude"
echo secret > "$W/rootfs/ignored.txt"
build
S=$(snapshot)
check "rc 0" [ "$(rc)" = 0 ]
check "snapshot dir is under out/" [ "${S#out/.w.}" != "$S" ]
check "snapshot holds the tagged tree" [ -f "$W/$S/src/build.sh" ]
check "a git-ignored file under rootfs/ is absent" not [ -e "$W/$S/src/rootfs/ignored.txt" ]
check "it is the committed tree" [ "$(cat "$W/$S/src/rootfs/etc/motd")" = hello ]
check "no .git in the snapshot" not [ -e "$W/$S/src/.git" ]

# ---------------------------------------------------------------- full path (no dry run): docker stubbed
# mkfull: mkrepo, plus a Dockerfile; docker is a stub that fakes `tw fetch` / image.sh / check.sh on the mounted dirs.
FM=$T/work/otherbox # a box that holds inputs this one does not
TBSHA=$(echo tb | sha256sum | cut -d' ' -f1) OLDSHA=$(echo old | sha256sum | cut -d' ' -f1)
# mkidx REPO DESCRIPTION: dl-cdn's current index of REPO (a tar.gz with DESCRIPTION and APKINDEX members)
mkidx() {
	mkdir -p "$T/idx/m"
	printf '%s' "$2" > "$T/idx/m/DESCRIPTION"
	echo "P:$1-$2" > "$T/idx/m/APKINDEX"
	tar -czf "$T/idx/$1.tgz" -C "$T/idx/m" DESCRIPTION APKINDEX
}
mkfull() {
	mkrepo
	echo 'FROM scratch' > "$W/build/Dockerfile"
	git -C "$W" add -A
	git -C "$W" commit -qm full
	git -C "$W" push -q origin main 2> /dev/null
	rm -f "$T/docker.env" "$T/fetch.seen" "$T/drift.seen"
	mkidx main v3.24.2-74-gfb51f7a895b
	mkidx community v3.24.2-73-gcd8baf48ef5
	# dl-cdn: curl serves $T/idx/<repo>.tgz for .../v3.24/<repo>/x86_64/APKINDEX.tar.gz
	stub curl 'o= u=; while [ $# -gt 0 ]; do case $1 in -o) o=$2; shift 2 ;; --retry | --max-time) shift 2 ;; -*) shift ;; *) u=$1; shift ;; esac; done
[ -f "'"$T"'/stub/curl.rc" ] && exit "$(cat "'"$T"'/stub/curl.rc")"
r=${u%/x86_64/APKINDEX.tar.gz}; r=${r##*/}
cp "'"$T"'/idx/$r.tgz" "$o"'
	stub docker 'case $1 in build) exit 0 ;; image) echo sha256:feed; exit 0 ;; run) ;;
buildx) exit "$(cat "'"$T"'/stub/buildx.rc" 2> /dev/null || echo 0)" ;; *) exit 1 ;; esac
id= in= out= tw= sc= upo=0 prev= src= drift=
for a; do
	case $prev in
	-v) case $a in *:/inputs | *:/inputs:ro) in=${a%%:/inputs*} ;; *:/out | *:/out:ro) out=${a%%:/out*} ;; *:/out/toweros | *:/out/toweros:ro) tw=${a%%:/out/toweros*} ;; *:/src:ro) src=${a%:/src:ro} ;; esac ;;
	-e) case $a in TOWEROS_ID=*) id=${a#*=} ;; TOWEROS_INPUTS_FROM=* | TOWEROS_SITE=* | TOWEROS_COMMIT_EPOCH=*) echo "$a" >> "'"$T"'/docker.env" ;;
		TOWEROS_BUILDER_DRIFT=*) drift=${a#*=} ;; esac ;;
	esac
	case $prev in /src/tools/tw) sc=$a ;; esac
	case $a in /src/build/*.sh) sc=${a##*/} ;; --upstream-only) upo=1 ;; lock_check) sc=lock_check ;; esac
	prev=$a
done
# "SCRIPT DRIFT" per container given TOWEROS_BUILDER_DRIFT: the lock check of the builder, the image stage
[ -z "$drift" ] || echo "$sc $drift" >> "'"$T"'/drift.seen"
[ -f "'"$T"'/stub/$sc.rc" ] && exit "$(cat "'"$T"'/stub/$sc.rc")"
case $sc in
fetch)
	# what the container finds: "fetch ID upo=0|1 prev=yes|no", then "prev|up INODE PATH" per file of prev/ and upstream/
	p=no; [ -d "$in/prev" ] && p=yes
	echo "fetch $id upo=$upo prev=$p" >> "'"$T"'/fetch.seen"
	(cd "$in" && find prev upstream -type f 2> /dev/null | sort | while IFS= read -r f; do
		echo "${f%%/*} $(stat -c %i "$f") $f"; done | sed "s/^upstream /up /") >> "'"$T"'/fetch.seen"
	[ -f "'"$T"'/stub/fetch.once.rc" ] && { rc=$(cat "'"$T"'/stub/fetch.once.rc"); rm -f "'"$T"'/stub/fetch.once.rc"; exit "$rc"; }
	rm -rf "$in/prev" # fetch.py removes it once the pool is placed
	if [ "$upo" = 0 ]; then
		mkdir -p "$in/repo/main/x86_64" "$in/repo/community/x86_64"
		echo "apk $id" > "$in/repo/main/x86_64/busybox-1.apk"
		cp "'"$T"'/idx/main.tgz" "$in/repo/main/x86_64/APKINDEX.tar.gz"
		cp "'"$T"'/idx/community.tgz" "$in/repo/community/x86_64/APKINDEX.tar.gz"
		echo "2026-09-21T14:13:20Z $id" > "$in/inputs.date"
		(. "$src/build/common.sh" && inputs_key "$src") > "$in/inputs.key"
	fi
	mkdir -p "$in/upstream/fetch"
	[ -f "$in/upstream/fetch/'"$TBSHA"'" ] || echo tb > "$in/upstream/fetch/'"$TBSHA"'" # a kept pin is not rewritten
	(cd "$in" && find repo upstream inputs.date inputs.key -type f 2> /dev/null | sort | xargs sha256sum > inputs.list) ;;
image.sh)
	v=${tw:-$out/toweros}/$id
	mkdir -p "$v"
	echo k > "$v/vmlinuz"
	(cd "$v" && sha256sum vmlinuz > SHA256SUMS)
	# step 16: the stick class 12 reads (a dir, which the build cannot unlink, when a case asks for one)
	if [ -f "'"$T"'/stub/stick.dir" ]; then mkdir -p "$out/stick.img"; else echo img > "$out/stick.img"; fi ;;
esac
[ -f "'"$T"'/stub/$sc.late.rc" ] && exit "$(cat "'"$T"'/stub/$sc.late.rc")"
exit 0'
}
# buildf [ARGS]: a full (not dry) run in $W
buildf() {
	(cd "$W" && SOURCE_DATE_EPOCH=$SDE TOWEROS_ARCH=x86_64 sh ./build.sh "$@") > "$T/out" 2>&1
	echo $? > "$T/rc"
}
N1=toweros-$D.1
# lid ID [out|cache|both]: a local build left from earlier
lid() {
	case ${2:-both} in out | both) mkdir -p "$W/out/$1/toweros/$1"; echo v > "$W/out/$1/toweros/$1/vmlinuz" ;; esac
	case ${2:-both} in cache | both) mkdir -p "$W/cache/inputs/$1"; echo i > "$W/cache/inputs/$1/inputs.date" ;; esac
}
# finput DIR: a valid inputs dir (repo/, upstream/fetch/<sha256>, a pre-R171 upstream/beszel-<ver>/, inputs.date,
# inputs.list)
finput() {
	mkdir -p "$1/repo/main/x86_64" "$1/repo/community/x86_64" "$1/upstream/fetch" "$1/upstream/beszel-0.19.0"
	echo "old apk" > "$1/repo/main/x86_64/linux-lts-6.18.1-r0.apk"
	echo old > "$1/upstream/fetch/$OLDSHA"
	echo old > "$1/upstream/beszel-0.19.0/beszel-agent_linux_amd64.tar.gz"
	echo 2026-09-01T00:00:00Z > "$1/inputs.date"
	(cd "$1" && find repo upstream inputs.date -type f | sort | xargs sha256sum > inputs.list)
}
snapdirs() { ls -d "$W"/out/.w.* 2> /dev/null; }

t full-plain
mkfull
buildf
check "a build ends with rc 0 through the tee wrapper" [ "$(rc)" = 0 ]
check "the builder is built with no provenance and no SBOM attestation (one image id for one recipe)" \
	called_like '^docker build .*--provenance=false --sbom=false '
check "fetch ran before image" before_like 'docker run.* /src/tools/tw fetch ' 'docker run.*image\.sh'
check "the image stage got the commit's committer time (the base's mtimes are clamped to it)" \
	grep -qx "TOWEROS_COMMIT_EPOCH=$(git -C "$W" log -1 --format=%ct)" "$T/docker.env"
check "and the image stage alone" [ "$(ncalls 'docker run.* TOWEROS_COMMIT_EPOCH=')" = 1 ]
check "image ran before check" before_like 'docker run.*image\.sh' 'docker run.*check\.sh'
check "the builder's lock is checked in it, offline, with the checkout's build/" \
	called_like "^docker run --rm --network none .* -v $W/build:/src/build:ro toweros-builder:[0-9a-f]\{12\} sh -c . /src/build/common.sh && lock_check /src/build/builder.lock lock_check\$"
check "before the fetch" before_like 'docker run.* lock_check$' 'docker run.* /src/tools/tw fetch '
check "the lock check and the image stage get TOWEROS_BUILDER_DRIFT=refuse, the default" \
	[ "$(tr '\n' ' ' < "$T/drift.seen")" = "lock_check refuse image.sh refuse " ]
check "the version dir carries no NOT-MIRRORED marker (R175)" not [ -e "$W/out/$N1/toweros/$N1/NOT-MIRRORED" ]
check "the log is out/<id>/build.log and holds the end" grep -q "^build: done $N1\$" "$W/out/$N1/build.log"
check "the EXIT trap removed the snapshot" [ -z "$(snapdirs)" ]
check "no stray log in out/" [ -z "$(ls -a "$W/out" | grep '^\.build\.')" ]
check "the image stage's stick is not kept once the check passed (R197)" not [ -e "$W/out/$N1/stick.img" ]
check "nor named in the log" not grep -q 'out/[^ ]*/stick\.img' "$W/out/$N1/build.log"

t full-builder-drift
# a builder whose packages that write the image are not the lock's: refused before an id is tagged or anything fetched
mkfull
echo 1 > "$T/stub/lock_check.rc"
buildf
check "a refused builder: rc 1" [ "$(rc)" = 1 ]
check "the message says so, and what it spared" out_has "the builder's packages are not build/builder.lock's (the lines above): nothing was tagged or fetched"
check "no tag" [ -z "$(local_tags)" ]
check "no fetch, no image stage" not called_like 'docker run.* \(/src/tools/tw fetch\|image\.sh\)'
check "no out/<id>/ and no cache/inputs/<id>/" [ -z "$(find "$W/out" "$W/cache/inputs" -maxdepth 1 -name 'toweros-*' 2> /dev/null)" ]
rm -f "$T/stub/lock_check.rc" "$T/drift.seen"
: > "$T/calls"
(cd "$W" && TOWEROS_BUILDER_DRIFT=warn SOURCE_DATE_EPOCH=$SDE TOWEROS_ARCH=x86_64 sh ./build.sh) > "$T/out" 2>&1
echo $? > "$T/rc"
check "TOWEROS_BUILDER_DRIFT=warn: rc 0" [ "$(rc)" = 0 ]
check "the lock check and the image stage get it" [ "$(tr '\n' ' ' < "$T/drift.seen")" = "lock_check warn image.sh warn " ]
: > "$T/calls"
(cd "$W" && TOWEROS_BUILDER_DRIFT=maybe SOURCE_DATE_EPOCH=$SDE TOWEROS_ARCH=x86_64 sh ./build.sh) > "$T/out" 2>&1
echo $? > "$T/rc"
check "TOWEROS_BUILDER_DRIFT=maybe: rc 1" [ "$(rc)" = 1 ]
check "the message names the two values" out_has 'TOWEROS_BUILDER_DRIFT=maybe: it is refuse (the default) or warn'
check "before any docker call" [ "$(ncalls '^docker')" = 0 ]

t full-legacy-builder
# the attestation flags are BuildKit's: the legacy builder (no buildx plugin, or DOCKER_BUILDKIT=0) refuses them
mkfull
echo 1 > "$T/stub/buildx.rc"
buildf
check "no buildx plugin: rc 0" [ "$(rc)" = 0 ]
check "it asked docker buildx version" called_like '^docker buildx version'
check "the builder is built without the attestation flags" sh -c "grep '^docker build ' '$T/calls' | grep -qv -- '--provenance'"
check "...and none of them" not called_like '^docker build .*--sbom'
rm -f "$T/stub/buildx.rc"
: > "$T/calls"
(cd "$W" && DOCKER_BUILDKIT=0 SOURCE_DATE_EPOCH=$SDE TOWEROS_ARCH=x86_64 sh ./build.sh) > "$T/out" 2>&1
echo $? > "$T/rc"
check "DOCKER_BUILDKIT=0 (buildx there): rc 0" [ "$(rc)" = 0 ]
check "the builder is built without them too" not called_like '^docker build .*--provenance'

t full-site-refused
mkfull
addsite dyn << EOF
[host]
name = dyn
ip4 = dhcp
$RELEASE_NET
EOF
buildf --local --site dyn
check "a refused system.conf ends the full path at the preflight" [ "$(rc)" = 1 ]
check "no docker call: no builder image, no fetch, no base build" [ "$(ncalls '^docker')" = 0 ]
check "no out/<id>" [ -z "$(find "$W/out" -maxdepth 1 -name 'toweros-*' 2> /dev/null)" ]
check "no tag" [ -z "$(local_tags)" ]

t full-local
mkfull
lid toweros-20260901.1
lid toweros-20260902.1
lid toweros-20260903.1
lid toweros-20260904.1
buildf --local
check "--local ends with rc 0" [ "$(rc)" = 0 ]
check "--local: image and check ran" before_like 'docker run.*image\.sh' 'docker run.*check\.sh'
check "--local changes nothing: no NOT-MIRRORED marker" not [ -e "$W/out/$N1/toweros/$N1/NOT-MIRRORED" ]
check "no local build is deleted from out/" [ -d "$W/out/toweros-20260901.1" ]
check "nor from cache/inputs/" [ -d "$W/cache/inputs/toweros-20260901.1" ]
check "the log says how to make the seed" grep -qF 'sh build/seed.sh DIR' "$W/out/$N1/build.log"
check "and the stick, in full" grep -qF "sh build/provision.sh --seed DIR -o stick.img $N1" "$W/out/$N1/build.log"

t full-check-fails
mkfull
echo 1 > "$T/stub/check.sh.rc"
lid toweros-20260901.1
lid toweros-20260902.1
lid toweros-20260903.1
buildf
check "a failed check stage fails the build (rc 1)" [ "$(rc)" = 1 ]
check "the snapshot is removed on failure too" [ -z "$(snapdirs)" ]
check "nothing is deleted on a failed build" [ -d "$W/out/toweros-20260901.1" ]
# quarantined: provision.sh and tower-update want SHA256SUMS among exactly the seven files, so neither takes it, nor
# does it get the name they, and tw deploy, read
V1=$W/out/$N1/unchecked/$N1
check "the failed build has no out/<id>/toweros/<id>/" not [ -e "$W/out/$N1/toweros/$N1" ]
check "the failed build's version dir has no SHA256SUMS" not [ -e "$V1/SHA256SUMS" ]
check "its sums are SHA256SUMS.failed, unchanged" [ "$(cat "$V1/SHA256SUMS.failed" 2> /dev/null)" = "$(echo k | sha256sum | cut -d' ' -f1)  vmlinuz" ]
check "the rest of out/<id> is kept" [ "$(cat "$V1/vmlinuz" 2> /dev/null)" = k ]
check "and its log" grep -q "^build: ERROR: check stage failed" "$W/out/$N1/build.log"
check "and the image stage's stick, for a look" [ "$(cat "$W/out/$N1/stick.img" 2> /dev/null)" = img ]
check "the log says it is quarantined, and why" grep -q "^build: quarantined out/$N1/unchecked/$N1/: check stage failed" "$W/out/$N1/build.log"
check "the tag stays" [ "$(local_tags)" = "$N1" ]

t full-image-fails-late
mkfull
echo 1 > "$T/stub/image.sh.late.rc"
buildf
V1=$W/out/$N1/unchecked/$N1
check "an image stage that fails after its version dir fails the build (rc 1)" [ "$(rc)" = 1 ]
check "no check stage ran" [ "$(ncalls 'docker run.*check\.sh')" = 0 ]
check "the version dir is quarantined" sh -c "[ ! -e '$V1/SHA256SUMS' ] && [ -s '$V1/SHA256SUMS.failed' ]"
check "the log says why" grep -q "^build: quarantined out/$N1/unchecked/$N1/: image stage failed" "$W/out/$N1/build.log"
check "its stick is kept" [ -f "$W/out/$N1/stick.img" ]

t full-image-fails-early
mkfull
echo 1 > "$T/stub/image.sh.rc"
buildf
check "an image stage that fails before its version dir fails the build (rc 1)" [ "$(rc)" = 1 ]
check "nothing to quarantine: no SHA256SUMS.failed" [ -z "$(find "$W/out" -name SHA256SUMS.failed)" ]
check "and no quarantine line" not out_has '^build: quarantined'

t full-good-not-quarantined
mkfull
buildf
check "a good build keeps SHA256SUMS" [ -s "$W/out/$N1/toweros/$N1/SHA256SUMS" ]
check "the containers wrote and read it as unchecked/ (at /out/toweros), which is gone" \
	[ "$(ncalls "docker run.* -v $W/out/$N1/unchecked:/out/toweros\(:ro\)\{0,1\} ")$(ls -d "$W/out/$N1/unchecked" 2> /dev/null)" = 2 ]
check "and has no SHA256SUMS.failed" not [ -e "$W/out/$N1/toweros/$N1/SHA256SUMS.failed" ]
check "and no quarantine line" not out_has '^build: quarantined'

t full-stick-unremovable
mkfull
touch "$T/stub/stick.dir"
buildf
check "a stick the build cannot remove: still rc 0" [ "$(rc)" = 0 ]
check "the log says so" grep -q "^build: cannot remove out/$N1/stick.img (.*): remove it by hand, never flash it\$" "$W/out/$N1/build.log"

t full-fetch-retry
mkfull
echo 1 > "$T/stub/fetch.rc"
buildf
check "fetch failing twice fails the build" [ "$(rc)" = 1 ]
check "it was tried twice" [ "$(ncalls 'docker run.* /src/tools/tw fetch ')" = 2 ]

t inputs-from-not-local
mkfull
A=toweros-20260901.1
finput "$FM/inputs/$A"
buildf --inputs-from "$A"
check "inputs that are not in this box's cache refuse the build (inputs stay on the box that built them)" not [ "$(rc)" = 0 ]
check "the message says where they would be" out_has "cache/inputs/$A"
check "before any tag" [ -z "$(remote_tags)" ]
check "no docker stage ran" [ "$(ncalls '^docker run')" = 0 ]

t inputs-from-local
mkfull
A=toweros-20260901.1
finput "$W/cache/inputs/$A"
lid toweros-20260910.1
lid toweros-20260911.1
lid toweros-20260912.1
buildf --inputs-from "$A"
check "rc 0" [ "$(rc)" = 0 ]
check "repo/ is hard-linked from the source" [ "$(stat -c %i "$W/cache/inputs/$N1/repo/main/x86_64/linux-lts-6.18.1-r0.apk")" = "$(stat -c %i "$W/cache/inputs/$A/repo/main/x86_64/linux-lts-6.18.1-r0.apk")" ]
check "inputs.date is hard-linked from the source" [ "$(stat -c %i "$W/cache/inputs/$N1/inputs.date")" = "$(stat -c %i "$W/cache/inputs/$A/inputs.date")" ]
check "upstream/fetch/ is hard-linked from the source (R171)" [ "$(stat -c %i "$W/cache/inputs/$N1/upstream/fetch/$OLDSHA")" = "$(stat -c %i "$W/cache/inputs/$A/upstream/fetch/$OLDSHA")" ]
check "a pre-R171 upstream/beszel-<ver>/ is not copied" [ ! -e "$W/cache/inputs/$N1/upstream/beszel-0.19.0" ]
check "the stages got TOWEROS_SITE=hv1" grep -qx "TOWEROS_SITE=hv1" "$T/docker.env"
check "fetch ran once" [ "$(ncalls 'docker run.* /src/tools/tw fetch ')" = 1 ]
check "and with --upstream-only" called_like 'docker run.* /src/tools/tw fetch --upstream-only'
check "the image stage got TOWEROS_INPUTS_FROM (its manifest's # inputs-from line)" grep -qx "TOWEROS_INPUTS_FROM=$A" "$T/docker.env"
check "the log names the source" grep -q "build: start .* --inputs-from $A" "$W/out/$N1/build.log"
check "nothing is deleted: the --inputs-from source stays" [ -d "$W/cache/inputs/$A" ]
check "nor an older build (out/)" [ -d "$W/out/toweros-20260910.1" ]
check "nor an older build (cache/inputs/)" [ -d "$W/cache/inputs/toweros-20260910.1" ]

t inputs-from-bad-list
mkfull
A=toweros-20260901.1
finput "$W/cache/inputs/$A"
echo tampered >> "$W/cache/inputs/$A/repo/main/x86_64/linux-lts-6.18.1-r0.apk"
buildf --inputs-from "$A"
check "inputs that fail their inputs.list refuse the build" not [ "$(rc)" = 0 ]
check "the message names inputs.list" out_has 'inputs.list'
check "before any tag" [ -z "$(remote_tags)" ]
check "no docker stage ran" [ "$(ncalls '^docker run')" = 0 ]
check "the local copy is left for the operator" [ -e "$W/cache/inputs/$A" ]

t inputs-from-bad-id
mkfull
buildf --inputs-from latest
check "a non-id --inputs-from is refused" not [ "$(rc)" = 0 ]
check "before any tag" [ -z "$(remote_tags)" ]

# ---------------------------------------------------------------- automatic reuse (§2.4): nothing would change → --inputs-from
N2=toweros-$D.2 N3=toweros-$D.3
ino() { stat -c %i "$1"; }
fetched_full() { grep -c 'docker run.* /src/tools/tw fetch [^-]' "$T/calls"; }

t auto-first
mkfull
buildf
check "rc 0" [ "$(rc)" = 0 ]
check "with no earlier inputs a full fetch runs" [ "$(fetched_full)" = 1 ]
check "the log says why" grep -q '^build: inputs: fetching: no earlier build' "$W/out/$N1/build.log"
check "dl-cdn is not asked (nothing to compare with)" [ "$(ncalls '^curl')" = 0 ]
check "nothing is linked into the fetch" grep -qx "fetch $N1 upo=0 prev=no" "$T/fetch.seen"
check "the fetch recorded inputs.key" [ -s "$W/cache/inputs/$N1/inputs.key" ]
check "inputs.list covers inputs.key" grep -q '  inputs.key$' "$W/cache/inputs/$N1/inputs.list"
check "the image stage got no TOWEROS_INPUTS_FROM" not grep -q "TOWEROS_INPUTS_FROM=toweros" "$T/docker.env"

t auto-reuse
mkfull
buildf
: > "$T/calls"
buildf
check "rc 0" [ "$(rc)" = 0 ]
check "the second build is $N2" [ -d "$W/out/$N2/toweros/$N2" ]
check "no full fetch: same indexes, same config" [ "$(fetched_full)" = 0 ]
check "the upstream-only stage ran (as --inputs-from)" called_like 'docker run.* /src/tools/tw fetch --upstream-only'
check "both dl-cdn indexes were downloaded to compare [1/2]" [ "$(ncalls '^curl.*/v3.24/main/x86_64/APKINDEX.tar.gz')" = 1 ]
check "both dl-cdn indexes were downloaded to compare [2/2]" [ "$(ncalls '^curl.*/v3.24/community/x86_64/APKINDEX.tar.gz')" = 1 ]
check "repo/ is hard-linked from $N1" [ "$(ino "$W/cache/inputs/$N2/repo/main/x86_64/busybox-1.apk")" = "$(ino "$W/cache/inputs/$N1/repo/main/x86_64/busybox-1.apk")" ]
check "inputs.date is $N1's (hard link): the age is not reset (R31)" [ "$(ino "$W/cache/inputs/$N2/inputs.date")" = "$(ino "$W/cache/inputs/$N1/inputs.date")" ]
check "inputs.key is $N1's (hard link)" [ "$(ino "$W/cache/inputs/$N2/inputs.key")" = "$(ino "$W/cache/inputs/$N1/inputs.key")" ]
check "the image stage got TOWEROS_INPUTS_FROM=$N1 (manifest # inputs-from)" grep -qx "TOWEROS_INPUTS_FROM=$N1" "$T/docker.env"
check "the log names the reuse and its source" grep -q "^build: inputs: reusing $N1" "$W/out/$N2/build.log"
check "the log names each index's DESCRIPTION" grep -q "^build: inputs: main index unchanged since $N1 (v3.24.2-74-gfb51f7a895b " "$W/out/$N2/build.log"
check "the compared indexes are not left behind (the snapshot dir is gone)" [ -z "$(snapdirs)" ]
: > "$T/calls"
buildf
check "a third build reuses the newest ($N2, itself a reuse)" grep -q "^build: inputs: reusing $N2" "$W/out/$N3/build.log"
check "and still carries $N1's inputs.date" [ "$(ino "$W/cache/inputs/$N3/inputs.date")" = "$(ino "$W/cache/inputs/$N1/inputs.date")" ]

t auto-index-changed
mkfull
buildf
mkidx community v3.24.2-80-gaaaaaaaaaaa
: > "$T/calls"
buildf
check "a changed community index means a full fetch" [ "$(fetched_full)" = 1 ]
check "no upstream-only stage" [ "$(ncalls 'tw fetch --upstream-only')" = 0 ]
check "the log names the index and its new DESCRIPTION, and the inputs whose apks the fetch reuses (R191)" \
	grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): dl-cdn's community index changed since $N1 (now v3.24.2-80-gaaaaaaaaaaa" "$W/out/$N2/build.log"
check "the fetch found $N1's repo/ hard-linked as prev/ (its apks)" \
	grep -qx "prev $(ino "$W/cache/inputs/$N1/repo/main/x86_64/busybox-1.apk") prev/main/x86_64/busybox-1.apk" "$T/fetch.seen"
check "and its indexes (the fetch compares each apk's checksum in both)" \
	grep -qx "prev $(ino "$W/cache/inputs/$N1/repo/community/x86_64/APKINDEX.tar.gz") prev/community/x86_64/APKINDEX.tar.gz" "$T/fetch.seen"
check "and its inputs.list, hard-linked as prev/inputs.list (the fetch keeps only what it names, with its sha256)" \
	grep -qx "prev $(ino "$W/cache/inputs/$N1/inputs.list") prev/inputs.list" "$T/fetch.seen"
check "and nothing of its upstream/fetch/: the full fetch downloads every [fetch] (a few MB)" \
	not grep -q '^up ' "$T/fetch.seen"
check "$N1 still passes its inputs.list" sh -c "cd '$W/cache/inputs/$N1' && sha256sum -c inputs.list > /dev/null 2>&1"
check "the new inputs.date is not $N1's" not cmp -s "$W/cache/inputs/$N2/inputs.date" "$W/cache/inputs/$N1/inputs.date"
check "no TOWEROS_INPUTS_FROM" not grep -q "TOWEROS_INPUTS_FROM=toweros" "$T/docker.env"

# commit_push MSG: commit every change in $W and push it
commit_push() { git -C "$W" add -A && git -C "$W" commit -qm "$1" && git -C "$W" push -q origin main 2> /dev/null; }

t auto-config-changed
mkfull
buildf
printf 'busybox\nzfs\nhtop\n' > "$W/config/packages"
commit_push pkgs
: > "$T/calls"
buildf
check "a changed config/packages means a full fetch" [ "$(fetched_full)" = 1 ]
check "the log names the file" grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): config inputs changed since $N1: config/packages\$" "$W/out/$N2/build.log"
check "the fetch got $N1's apks" grep -qx "fetch $N2 upo=0 prev=yes" "$T/fetch.seen"
check "dl-cdn is not asked once the config differs" [ "$(ncalls '^curl')" = 0 ]

t auto-site-packages-changed
mkfull
buildf
sed 's/^add = nfs-utils$/add = nfs-utils htop/' "$W/modules/nfs/module.conf" > "$T/mc" && cat "$T/mc" > "$W/modules/nfs/module.conf"
commit_push sitepkgs
: > "$T/calls"
buildf
check "a module of the site that adds a package means a full fetch" [ "$(fetched_full)" = 1 ]
check "the log names the site line (R171)" grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): config inputs changed since $N1: site:hv1\$" "$W/out/$N2/build.log"

t auto-pin-changed
mkfull
buildf
# the pin's first digit changed, whatever it is (0 becomes f, anything else 0)
sed -e 's/^sha256 = 0/sha256 = f/' -e t -e 's/^sha256 = ./sha256 = 0/' "$W/modules/beszel/module.conf" > "$T/mc" &&
	cat "$T/mc" > "$W/modules/beszel/module.conf"
commit_push pin
: > "$T/calls"
buildf
check "a changed [fetch] pin alone reuses the inputs whole: the pins are no input of the key (R191)" \
	grep -q "^build: inputs: reusing $N1" "$W/out/$N2/build.log"
check "no full fetch" [ "$(fetched_full)" = 0 ]
check "the upstream-only fetch, which downloads a pin no kept file has" called_like 'docker run.* /src/tools/tw fetch --upstream-only'
check "with the kept files hard-linked" grep -qx "up $(ino "$W/cache/inputs/$N1/upstream/fetch/$TBSHA") upstream/fetch/$TBSHA" "$T/fetch.seen"

t auto-url-changed
mkfull
buildf
sed 's|^url = https://github.com/|url = https://github.example/|' "$W/modules/beszel/module.conf" > "$T/mc" &&
	cat "$T/mc" > "$W/modules/beszel/module.conf"
commit_push url
: > "$T/calls"
buildf
check "a changed [fetch] URL with the same pin means a full fetch (R191: one fresh fetch, never a stale file)" \
	grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): config inputs changed since $N1: site:hv1\$" "$W/out/$N2/build.log"
check "which reuses the apks" grep -qx "fetch $N2 upo=0 prev=yes" "$T/fetch.seen"
check "and no [fetch] file" not grep -q '^up ' "$T/fetch.seen"

t auto-other-site
mkfull
buildf
: > "$T/calls"
buildf --site plain
check "another site means a full fetch: its packages are other roots" [ "$(fetched_full)" = 1 ]
check "the log names both site lines" grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): config inputs changed since $N1: site:hv1 site:plain\$" "$W/out/$N2/build.log"
check "the stages got TOWEROS_SITE=plain" grep -qx "TOWEROS_SITE=plain" "$T/docker.env"

t auto-force
mkfull
buildf
: > "$T/calls"
buildf --fetch
check "rc 0" [ "$(rc)" = 0 ]
check "--fetch forces a full fetch" [ "$(fetched_full)" = 1 ]
check "without asking dl-cdn" [ "$(ncalls '^curl')" = 0 ]
check "the log says --fetch" grep -q '^build: inputs: fetching: --fetch' "$W/out/$N2/build.log"
check "--fetch links nothing: every file is downloaded" grep -qx "fetch $N2 upo=0 prev=no" "$T/fetch.seen"

t auto-force-and-from
mkfull
buildf --fetch --inputs-from toweros-20260901.1
check "--fetch with --inputs-from is refused" not [ "$(rc)" = 0 ]
check "before any tag" [ -z "$(remote_tags)" ]

t auto-no-key
mkfull
finput "$W/cache/inputs/toweros-20260901.1"
buildf
check "inputs without inputs.key (made before automatic reuse) mean a full fetch" [ "$(fetched_full)" = 1 ]
check "the log says so" grep -q "^build: inputs: fetching (reusing toweros-20260901.1's unchanged apks): toweros-20260901.1 has no inputs.key" "$W/out/$N1/build.log"
check "its apks are linked for the fetch all the same (they pass its inputs.list)" grep -qx "fetch $N1 upo=0 prev=yes" "$T/fetch.seen"

t auto-curl-fails
mkfull
buildf
echo 6 > "$T/stub/curl.rc"
buildf
check "dl-cdn unreachable: a full fetch (which reports the real error)" [ "$(fetched_full)" = 2 ]
check "the log says why" grep -q "^build: inputs: fetching (reusing $N1's unchanged apks): cannot download dl-cdn.s main index" "$W/out/$N2/build.log"

t auto-bad-local
mkfull
buildf
echo tampered >> "$W/cache/inputs/$N1/repo/main/x86_64/busybox-1.apk"
buildf
check "a candidate that fails its inputs.list is not reused (rc 0, not refused)" [ "$(rc)" = 0 ]
check "a full fetch ran instead" [ "$(fetched_full)" = 2 ]
check "the log names inputs.list" grep -q "^build: inputs: fetching: $N1 fails its inputs.list" "$W/out/$N2/build.log"
check "none of its apks is linked for the fetch" grep -qx "fetch $N2 upo=0 prev=no" "$T/fetch.seen"
check "nor any of its files" [ "$(grep -c '^\(prev\|up\) ' "$T/fetch.seen")" = 0 ]
check "the local candidate is left for the operator" [ -d "$W/cache/inputs/$N1" ]

t auto-reuse-retry
mkfull
buildf
mkidx community v3.24.2-80-gaaaaaaaaaaa
echo 1 > "$T/stub/fetch.once.rc"
buildf
check "rc 0: the retry passed" [ "$(rc)" = 0 ]
check "the first attempt had $N1's apks, the retry none (a reused file cannot fail it twice)" \
	[ "$(grep "^fetch $N2 " "$T/fetch.seen" | tr '\n' ' ')" = "fetch $N2 upo=0 prev=yes fetch $N2 upo=0 prev=no " ]
check "the log says so" grep -q '^build: fetch failed; retrying once in a fresh container, with nothing reused$' "$W/out/$N2/build.log"

t auto-incomplete-skipped
mkfull
buildf
# a newer build whose fetch died half-way: no inputs.list
mkdir -p "$W/cache/inputs/toweros-$D.7/repo"
buildf
check "a newer cache dir without inputs.list is not a candidate" grep -q "^build: inputs: reusing $N1" "$W/out/$N2/build.log"

t auto-above-skipped
mkfull
buildf
# whole inputs under an id above the next one (another clone's build, sharing this cache): never the candidate
cp -a "$W/cache/inputs/$N1" "$W/cache/inputs/toweros-$D.7"
buildf
check "rc 0" [ "$(rc)" = 0 ]
check "the build is $N2" [ -d "$W/out/$N2/toweros/$N2" ]
check "inputs above the new id are not a candidate" grep -q "^build: inputs: reusing $N1" "$W/out/$N2/build.log"
check "and are left alone" [ -s "$W/cache/inputs/toweros-$D.7/inputs.list" ]

# ---------------------------------------------------------------- id allocation: out/<id> or cache/inputs/<id> taken
for where in out cache/inputs; do
	t "allocate-taken-${where%%/*}"
	mkfull
	mkdir -p "$W/$where/$N1"
	echo keep > "$W/$where/$N1/mark"
	buildf
	check "$where/<the next id> already there: rc 1" [ "$(rc)" = 1 ]
	check "the message names it" out_has "build: ERROR: $where/$N1 already exists"
	check "no tag is made" [ -z "$(local_tags)" ]
	check "no container ran but the lock check of the builder" [ "$(ncalls '^docker run')" = "$(ncalls '^docker run.* lock_check$')" ]
	check "it is left as it was" [ "$(cat "$W/$where/$N1/mark")" = keep ]
done

# ---------------------------------------------------------------- tw fetch --upstream-only (the --inputs-from stage)
# Runs the real fetch (tools/tw fetch, tools/towerdev/fetch.py) on the host against a fake snapshot: the site
# libraries, two modules with a [fetch] each (bz: a release tarball with its checksums file; blob: a plain file, no
# checksums), sites/hv1 enabling both and sites/other enabling blob only; curl stubbed from $T/fx. Every [fetch] of
# every module, enabled or not, lands at upstream/fetch/<sha256> (R171; the base carries them all).
fetchfx() {
	FS=$T/work/fsrc FI=$T/work/finputs
	rm -rf "$T/fx" "$T/keys" "$FS" "$FI"
	mkdir -p "$FS/build" "$FS/config" "$FS/rootfs/usr/lib/toweros" "$FS/modules/bz" "$FS/modules/blob" \
		"$FS/sites/hv1" "$FS/sites/other" "$FI/repo/main/x86_64" "$FI/repo/community/x86_64" "$T/fx" "$T/keys"
	cp "$ROOT/build/common.sh" "$FS/build/"
	twcopy "$FS"
	cp "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$ROOT/rootfs/usr/lib/toweros/site.sh" \
		"$ROOT/rootfs/usr/lib/toweros/sections.sh" "$ROOT/rootfs/usr/lib/toweros/modules.sh" "$FS/rootfs/usr/lib/toweros/"
	printf 'busybox\n' > "$FS/config/packages"
	printf 'linux-lts\n' > "$FS/config/fetched"
	echo apk > "$FI/repo/main/x86_64/busybox-1.apk"
	echo 2026-09-01T00:00:00Z > "$FI/inputs.date"
	echo "new tarball" > "$T/fx/bz-agent_linux_amd64.tar.gz"
	(cd "$T/fx" && sha256sum bz-agent_linux_amd64.tar.gz > bz_1.0_checksums.txt &&
		echo "$(echo other | sha256sum | cut -d' ' -f1)  bz-hub.tar.gz" >> bz_1.0_checksums.txt)
	echo "a blob" > "$T/fx/blob.bin"
	BZ=$(sha256sum < "$T/fx/bz-agent_linux_amd64.tar.gz" | cut -d' ' -f1) BL=$(sha256sum < "$T/fx/blob.bin" | cut -d' ' -f1)
	printf '[module]\n[fetch bz-agent]\nurl = https://example.invalid/v1.0/bz-agent_linux_amd64.tar.gz\nchecksums = https://example.invalid/v1.0/bz_1.0_checksums.txt\nsha256 = %s\nto = /usr/local/bin/bz\nversion = 1.0\n' "$BZ" > "$FS/modules/bz/module.conf"
	printf '[module]\n[fetch blob]\nurl = https://example.invalid/blob.bin\nsha256 = %s\nto = /opt/blob\n' "$BL" > "$FS/modules/blob/module.conf"
	printf '[host]\nname = t\n[module bz]\n[module blob]\n' > "$FS/sites/hv1/system.conf"
	printf '[host]\nname = o\n[module blob]\n' > "$FS/sites/other/system.conf"
	capfx 00000000a80425fb
	echo k1 > "$T/keys/a.rsa.pub"
	(cd "$T/keys" && sha256sum -- *) > "$FS/config/apk-keys.sha256"
	stub curl 'o= u=; while [ $# -gt 0 ]; do case $1 in -o) o=$2; shift 2 ;; --retry) shift 2 ;; -*) shift ;; *) u=$1; shift ;; esac; done
cp "'"$T"'/fx/${u##*/}" "$o"'
}
# have_fetched: both pinned files at upstream/fetch/<sha256> (as an earlier fetch left them)
have_fetched() {
	mkdir -p "$FI/upstream/fetch"
	cp "$T/fx/bz-agent_linux_amd64.tar.gz" "$FI/upstream/fetch/$BZ"
	cp "$T/fx/blob.bin" "$FI/upstream/fetch/$BL"
}
fetchu() { # fetchu [SITE]
	SRC=$FS TOWEROS_INPUTS=$FI TW_APK_KEYS=$T/keys TOWEROS_SITE=${1:-hv1} \
		sh "$FS/tools/tw" fetch --upstream-only toweros-20261003.1 > "$T/out" 2>&1
	echo $? > "$T/rc"
}

t fetch-upstream-keep
fetchfx
have_fetched
ino=$(stat -c %i "$FI/upstream/fetch/$BZ")
fetchu
check "rc 0" [ "$(rc)" = 0 ] || cat "$T/out"
check "a kept file that has its sha256 is kept: no download" [ "$(ncalls '^curl')" = 0 ]
check "the very same file (hard link kept)" [ "$(stat -c %i "$FI/upstream/fetch/$BZ")" = "$ino" ]
check "repo/ is left alone" [ "$(cat "$FI/repo/main/x86_64/busybox-1.apk")" = apk ]
check "upstream/fetch/ holds exactly the two pins" \
	[ "$(ls "$FI/upstream/fetch" | LC_ALL=C sort | tr '\n' ' ')" = "$(printf '%s\n' "$BZ" "$BL" | LC_ALL=C sort | tr '\n' ' ')" ]
check "inputs.list covers repo, the two fetches and inputs.date" [ "$(wc -l < "$FI/inputs.list")" = 4 ]
check "inputs.list verifies" sh -c "cd '$FI' && sha256sum -c inputs.list > /dev/null"
check "the log names each kept fetch" grep -q "^fetch: upstream bz/bz-agent 1.0 $BZ (kept)" "$T/out"

t fetch-upstream-refetch
fetchfx
mkdir -p "$FI/upstream/fetch" "$FI/upstream/beszel-0.19.0"
echo old > "$FI/upstream/fetch/$(echo old | sha256sum | cut -d' ' -f1)"
echo old > "$FI/upstream/beszel-0.19.0/beszel-agent_linux_amd64.tar.gz"
fetchu
check "rc 0" [ "$(rc)" = 0 ] || cat "$T/out"
check "the tarball, its checksums file and the blob are downloaded" [ "$(ncalls '^curl')" = 3 ]
check "upstream/fetch/<sha256> holds the pinned tarball" cmp -s "$T/fx/bz-agent_linux_amd64.tar.gz" "$FI/upstream/fetch/$BZ"
check "and the blob" cmp -s "$T/fx/blob.bin" "$FI/upstream/fetch/$BL"
check "nothing else is kept there (no checksums file, no stale pin)" [ "$(ls "$FI/upstream/fetch" | wc -l)" = 2 ]
check "a pre-R171 upstream dir is dropped" not [ -e "$FI/upstream/beszel-0.19.0" ]
check "inputs.list names neither" not grep -qE 'beszel-0\.19\.0|checksums' "$FI/inputs.list"
check "upstream/ holds fetch/ alone (no scratch left)" [ "$(ls -A "$FI/upstream")" = fetch ]

t fetch-upstream-site
fetchfx
fetchu other
check "rc 0" [ "$(rc)" = 0 ] || cat "$T/out"
check "TOWEROS_SITE=other fetches every module's pin, the one it does not enable too" \
	[ "$(ls "$FI/upstream/fetch" | LC_ALL=C sort | tr '\n' ' ')" = "$(printf '%s\n' "$BZ" "$BL" | LC_ALL=C sort | tr '\n' ' ')" ]
check "the tarball, its checksums file and the blob are downloaded" [ "$(ncalls '^curl')" = 3 ]

t fetch-upstream-checksums
fetchfx
echo "new tarball, other bytes" > "$T/fx/bz-agent_linux_amd64.tar.gz"
fetchu
check "a download that fails the release's checksums file fails" not [ "$(rc)" = 0 ]
check "the message names the checksums file" out_has 'bz_1.0_checksums.txt'
check "nothing is left at its pin" [ ! -e "$FI/upstream/fetch/$BZ" ]
fetchfx
echo "$BZ  bz-agent_linux_arm64.tar.gz" > "$T/fx/bz_1.0_checksums.txt"
fetchu
check "a checksums file without a line for the download fails" not [ "$(rc)" = 0 ]
check "the message says so" out_has 'no line for bz-agent_linux_amd64.tar.gz'

t fetch-upstream-pin
fetchfx
echo "a release of other bytes" > "$T/fx/bz-agent_linux_amd64.tar.gz"
(cd "$T/fx" && sha256sum bz-agent_linux_amd64.tar.gz > bz_1.0_checksums.txt)
fetchu
check "a download that passes its checksums file but not the module's sha256 fails" not [ "$(rc)" = 0 ]
check "the message names the pin and the module" out_has 'modules/bz/module.conf'

t fetch-upstream-tampered
fetchfx
have_fetched
echo evil > "$FI/upstream/fetch/$BZ"
fetchu
check "a kept file whose content is not its sha256 fails" not [ "$(rc)" = 0 ]
check "the message names the pin" out_has 'pin'

t fetch-upstream-key
fetchfx
have_fetched
echo key > "$FI/inputs.key"
fetchu
check "rc 0" [ "$(rc)" = 0 ]
check "an inputs.key (hard-linked from the source) is kept" [ "$(cat "$FI/inputs.key")" = key ]
check "and listed in inputs.list" grep -q '  inputs.key$' "$FI/inputs.list"

t fetch-upstream-norepo
fetchfx
rm -rf "$FI/repo"
fetchu
check "--upstream-only without repo/ fails" not [ "$(rc)" = 0 ]

t fetch-upstream-nosite
fetchfx
fetchu nosuch
check "a site with no system.conf fails" not [ "$(rc)" = 0 ]
check "the message names it" out_has 'sites/nosuch/system.conf'

# ---------------------------------------------------------------- provision.sh (§2.8, R28, R175, R188): docker stubbed
PID=toweros-20261003.1
# the seed's files, as provision.sh names them (mkstick copies exactly these)
SEEDF="ssh_host_rsa_key ssh_host_rsa_key.pub ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub root.hash"
# provfx: a checkout ($PL, a clone of psrc whose tag $PID holds the scripts and build/Dockerfile) with out/$PID as
# build.sh leaves it (its manifest's TOWEROS_GIT_REV is the tag's commit, $PREV), a seed dir, and the output dir.
# $BTAG is the builder's tag: toweros-builder:<sha256(the tag's build/Dockerfile)[:12]>
provfx() {
	rm -f "$T"/docker.*
	PS=$T/work/pseed PO=$T/work/disk/toweros-tmp/stick.img PL=$T/work/plocal
	rm -rf "$T/work/psrc" "$PL" "$PS"
	mkdir -p "$T/work/psrc/build" "$T/work/psrc/rootfs/usr/lib/toweros" "$PS"
	echo 'echo mkstick' > "$T/work/psrc/build/mkstick.sh"
	echo 'FROM scratch' > "$T/work/psrc/build/Dockerfile"
	echo '# lib' > "$T/work/psrc/rootfs/usr/lib/toweros/lib.sh"
	git init -q "$T/work/psrc"
	git -C "$T/work/psrc" add -A
	git -C "$T/work/psrc" commit -qm p
	git -C "$T/work/psrc" tag -a "$PID" -m p
	PREV=$(git -C "$T/work/psrc" rev-parse HEAD)
	BTAG=toweros-builder:$(sha256sum < "$T/work/psrc/build/Dockerfile" | cut -c1-12)
	git clone -q "$T/work/psrc" "$PL"
	mkdir -p "$PL/build" "$PL/out/$PID"
	cp "$ROOT/build/provision.sh" "$PL/build/"
	head -c 1000 /dev/urandom > "$PL/out/$PID/systemd-bootx64.efi"
	mkvdir "$PID" "$PREV"
	for f in $SEEDF; do echo fake > "$PS/$f"; done
	chmod 700 "$PS"
	# docker: `image inspect` finds the builder unless $T/stub/inspect.rc says not; `build` records its args and its
	# context's listing; `run` records each arg on its own line, notes the TMPDIR mount's host dir (and its mode), sends
	# provision.sh the signal in $T/stub/run.signal, and writes the image where the container would, /w/stick.img
	stub docker 'case $1 in
image) exit "$(cat "'"$T"'/stub/inspect.rc" 2> /dev/null || echo 0)" ;;
build) printf "%s\n" "$@" > "'"$T"'/docker.build"; for c; do :; done; ls -A "$c" > "'"$T"'/docker.context"
	exit "$(cat "'"$T"'/stub/build.rc" 2> /dev/null || echo 0)" ;;
run) ;;
*) exit 1 ;;
esac
printf "%s\n" "$@" > "'"$T"'/docker.args"
prev= w= tmpd=
for a; do
	case $prev in
	-v) case $a in *:/w) w=${a%:/w} ;; esac; echo "$a" >> "'"$T"'/docker.mounts" ;;
	-e) case $a in TMPDIR=*) tmpd=${a#TMPDIR=} ;; esac ;;
	esac
	prev=$a
done
if [ -n "$tmpd" ]; then
	h=$(sed -n "s|^\(.*\):$tmpd\$|\1|p" "'"$T"'/docker.mounts")
	echo "$h" > "'"$T"'/docker.tmphost"
	[ -n "$h" ] && stat -c %a "$h" > "'"$T"'/docker.tmpmode"
fi
[ -f "'"$T"'/stub/run.signal" ] && kill -"$(cat "'"$T"'/stub/run.signal")" "$PPID"
[ -n "$w" ] && echo img > "$w/stick.img"
exit 0'
}
# mkvdir ID REV: out/ID/toweros/ID as the build writes it, built from REV, with out/$PID's efi in its manifest
mkvdir() {
	v=$PL/out/$1/toweros/$1
	mkdir -p "$v"
	for f in vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs cmdline; do head -c 100000 /dev/urandom > "$v/$f"; done
	printf 'TOWEROS_ID=%s\nTOWEROS_GIT_REV=%s\n# efi systemd-bootx64.efi %s\n' "$1" "$2" \
		"$(sha256sum < "$PL/out/$PID/systemd-bootx64.efi" | cut -d' ' -f1)" > "$v/manifest"
	(cd "$v" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
}
# prov [ARGS]: provision.sh from the checkout, the environment of a box with the seed named (a TOWEROS_MIRROR in it,
# as an old operator's shell has one, means nothing)
prov() {
	(unset TOWEROS_GIT_DIR TOWEROS_OUT; TOWEROS_MIRROR=/nonexistent TOWEROS_SEED=$PS TOWEROS_PROVISION_MIN_FREE=0 \
		sh "$PL/build/provision.sh" "$@") > "$T/out" 2>&1
	echo $? > "$T/rc"
}
provl() { prov "$@"; }
darg() { grep -qxF -- "$1" "$T/docker.args"; }
# dpair A B: the docker run argument after A is B
dpair() { [ "$(grep -xF -A1 -- "$1" "$T/docker.args" | sed -n 2p)" = "$2" ]; }
# refused WHY: rc 2, and nothing written: no image, not even its directory, and no docker call
refused() {
	check "$1: rc 2" [ "$(rc)" = 2 ]
	check "$1: nothing written (no image, no output dir)" not [ -e "$(dirname "$PO")" ]
	check "$1: no docker call" [ "$(ncalls '^docker')" = 0 ]
}

t provision-tmpdir
provfx
prov -o "$PO" "$PID"
check "rc 0" [ "$(rc)" = 0 ]
check "the stick image is written mode 0600" [ "$(stat -c %a "$PO")" = 600 ]
check "it is the image the container wrote into the work dir, moved" [ "$(cat "$PO")" = img ]
check "the container gets a TMPDIR (mkstick's stage + read-back hold the seed)" grep -q '^TMPDIR=/' "$T/docker.args"
TH=$(cat "$T/docker.tmphost" 2> /dev/null)
check "TMPDIR is a host dir mounted into the container (not Docker's overlay)" [ -n "$TH" ]
check "that dir is on the output's file system, next to the image (R28)" \
	[ "${TH#"$(dirname "$PO")"/}" != "$TH" ]
check "it is mode 700 while the seed is in it" [ "$(cat "$T/docker.tmpmode" 2> /dev/null)" = 700 ]
check "it is gone afterwards" not [ -e "$TH" ]
check "the seed is mounted read-only" darg "$PS:/seed:ro"
check "the version is out/<id>/toweros/<id>, mounted read-only as /versions/<id>" \
	darg "$PL/out/$PID/toweros/$PID:/versions/$PID:ro"
check "the efi is out/<id>/systemd-bootx64.efi, mounted read-only" darg "$PL/out/$PID/systemd-bootx64.efi:/efi:ro"
check "the tag's scripts are mounted read-only" darg "$TH/p:/p:ro"
check "no mirror is mounted" not grep -q ':/versions:ro$' "$T/docker.args"
check "mkstick is given the version" grep -q "SPECS= /versions/$PID\$" "$T/docker.args"
check "no apk is mounted" not grep -q 'sdboot' "$T/docker.args"
check "no APPEND reaches the container (R175: mkstick has no --append)" not grep -q '^APPEND=' "$T/docker.args"
check "the container has no network" dpair --network none
check "it runs as the invoking user" dpair --user "$(id -u):$(id -g)"
check "it is the builder, $BTAG" darg "$BTAG"
twcopy "$T/work/twc"
check "which is tw build's and tw test's tag for that Dockerfile" \
	[ "$(cd "$T/work/twc/tools" && PATH=$REALPATH python3 -c 'import sys; from towerdev.build import builder_image; print(builder_image(sys.argv[1]))' "$T/work/psrc/build/Dockerfile")" = "$BTAG" ]
check "the container installs nothing (no apk)" not grep -q 'apk' "$T/docker.args"
check "provision.sh pins no image of its own (the builder is the build's)" not grep -q '@sha256:' "$ROOT/build/provision.sh"
check "mkstick gets SEED_FILES, the seven files" darg "SEED_FILES=$SEEDF"
check "the builder was there: no docker build" [ "$(ncalls '^docker build')" = 0 ]
check "nothing else is left next to the image" [ "$(ls -A "$(dirname "$PO")")" = stick.img ]

t provision-builder
provfx
echo 1 > "$T/stub/inspect.rc"
prov -o "$PO" "$PID"
check "a box without the builder: rc 0" [ "$(rc)" = 0 ]
check "it is built, tagged $BTAG" called_like "^docker build -q -t $BTAG "
check "from the tag's build/ (its Dockerfile and scripts)" [ "$(sort "$T/docker.context" | tr '\n' ' ')" = "Dockerfile mkstick.sh " ]
check "before the run" before_like '^docker build ' '^docker run '
check "the build has no seed in it" not grep -q 'seed' "$T/docker.build"
check "the run uses it" darg "$BTAG"
rm -rf "$T/work/disk"
: > "$T/calls"
provfx
echo 1 > "$T/stub/inspect.rc"
echo 1 > "$T/stub/build.rc"
prov -o "$PO" "$PID"
check "a failed builder build: rc 1" [ "$(rc)" = 1 ]
check "the message names it" out_has "docker build of $BTAG failed"
check "no run" [ "$(ncalls '^docker run')" = 0 ]
check "no image, and no work dir left" [ -z "$(ls -A "$(dirname "$PO")")" ]

t provision-no-append
# R175: no --append (an entry's options are entry_opts exactly; a harness passes a word outside the entries): a usage
# error, nothing written, and a tag built before R175 provisions without it
provfx
prov --no-seed --append 'toweros.noimport' -o "$PO" "$PID"
refused "--append"
check "... with the usage line, which names no --append" sh -c "grep -q '^provision: ERROR: usage: provision.sh ' '$T/out' && ! grep -q -- '--append' '$T/out'"
for a in "-o" "--seed" "" "--bogus"; do
	prov --no-seed ${a:+"$a"}
	refused "usage '$a'"
done

t provision-no-efi
provfx
rm -f "$PL/out/$PID/systemd-bootx64.efi"
prov -o "$PO" "$PID"
refused "no out/<id>/systemd-bootx64.efi"
check "the message names the file" out_has "no $PL/out/$PID/systemd-bootx64.efi"

t provision-efi-mismatch
provfx
echo x >> "$PL/out/$PID/systemd-bootx64.efi"
prov -o "$PO" "$PID"
refused "an efi other than the manifest's line"

t provision-tmpdir-fail
provfx
stub docker 'case $1 in image) exit 0 ;; esac; for a; do case $a in *:/w) d=${a%:/w}; echo "$d" > "'"$T"'/docker.tmphost" ;; esac; done; exit 1'
prov -o "$PO" "$PID"
check "a failed mkstick fails provision: rc 1" [ "$(rc)" = 1 ]
TH=$(cat "$T/docker.tmphost" 2> /dev/null)
check "the scratch dir is removed on failure too [1/2]" [ -n "$TH" ]
check "the scratch dir is removed on failure too [2/2]" not [ -e "$TH" ]
check "no image is left" not [ -e "$PO" ]

t provision-signals
for s in INT:130 TERM:143 HUP:129; do
	provfx
	echo "${s%:*}" > "$T/stub/run.signal"
	prov -o "$PO" "$PID"
	check "$s during mkstick: rc ${s#*:}" [ "$(rc)" = "${s#*:}" ]
	TH=$(cat "$T/docker.tmphost" 2> /dev/null)
	check "$s: the work dir (it held the seed) is removed [1/2]" [ -n "$TH" ]
	check "$s: the work dir (it held the seed) is removed [2/2]" not [ -e "$TH" ]
	check "$s: no image" not [ -e "$PO" ]
done

t provision-free-space
provfx
# the output's file system must hold the image plus mkstick's stage and read-back (3 × the versions + seed)
stub df 'printf "Avail\n%s\n" 500000'
prov -o "$PO" "$PID"
refused "too little room for image + stage + read-back (~3 × 0.5 MB)"
check "the message names the need" grep -q 'needs' "$T/out"
stub df 'printf "Avail\n%s\n" 5000000'
prov -o "$PO" "$PID"
check "enough room passes" [ "$(rc)" = 0 ]

# ---------------------------------------------------------------- provision.sh: an id is a clone's (R188)
t provision-rev
provfx
# another clone made its own toweros-20261003.1: here the tag names another commit than out/'s build
echo other > "$PL/build/other"
git -C "$PL" add -A
git -C "$PL" commit -qm other
git -C "$PL" tag -f -a "$PID" -m other > /dev/null
prov --no-seed -o "$PO" "$PID"
refused "a tag that is not the manifest's TOWEROS_GIT_REV"
check "the message says ids are unique per clone" out_has 'unique per clone'
provfx
sed -i '/^TOWEROS_GIT_REV=/d' "$PL/out/$PID/toweros/$PID/manifest"
(cd "$PL/out/$PID/toweros/$PID" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
prov --no-seed -o "$PO" "$PID"
refused "a manifest without TOWEROS_GIT_REV"
check "the message says so" out_has 'names no TOWEROS_GIT_REV'
provfx
PID2=toweros-20261002.4
mkvdir "$PID2" "$(printf '%040d' 0)"
git -C "$PL" tag -a "$PID2" -m p "$PREV"
prov --no-seed -o "$PO" "$PID" "$PID2"
refused "a second id whose tag is not its build's"
check "the message names it" out_has "$PID2 is commit $PREV"

# ---------------------------------------------------------------- provision.sh: --local, the seed, an old build (R170, R175)
t provision-local
provfx
prov --local --seed "$PS" -o "$PO" "$PID"
check "--local is accepted and changes nothing: rc 0" [ "$(rc)" = 0 ]
check "--local: the stick image is written mode 0600" [ "$(stat -c %a "$PO")" = 600 ]
check "--local: the version is the same" darg "$PL/out/$PID/toweros/$PID:/versions/$PID:ro"
check "--local: --seed DIR is the seed" darg "$PS:/seed:ro"

t provision-relative
provfx
(cd "$T/work" && unset TOWEROS_GIT_DIR TOWEROS_OUT TOWEROS_SEED && TOWEROS_PROVISION_MIN_FREE=0 \
	sh "$PL/build/provision.sh" --seed pseed -o disk/toweros-tmp/stick.img "$PID") > "$T/out" 2>&1
echo $? > "$T/rc"
check "a relative --seed and -o: rc 0" [ "$(rc)" = 0 ]
check "the seed is mounted by its absolute path (a relative one would be a named volume)" darg "$PS:/seed:ro"
check "the image is where -o says" [ -s "$PO" ]

t provision-paths
provfx
mkdir "$T/work/my seed"
cp "$PS"/* "$T/work/my seed/"
prov --seed "$T/work/my seed" -o "$PO" "$PID"
refused "a seed dir with a space"
check "the message says why" out_has 'whitespace or'
prov --no-seed -o "$T/work/disk/a:b/stick.img" "$PID"
refused "an -o path with a ':'"
check "no output dir made" not [ -e "$T/work/disk/a:b" ]
mv "$PL/out" "$T/work/the out"
(unset TOWEROS_GIT_DIR; TOWEROS_OUT="$T/work/the out" TOWEROS_PROVISION_MIN_FREE=0 \
	sh "$PL/build/provision.sh" --no-seed -o "$PO" "$PID") > "$T/out" 2>&1
echo $? > "$T/rc"
refused "a TOWEROS_OUT with a space"

t provision-seed-exact
provfx
echo old > "$PS/ssh_host_ed25519_key.old"
prov -o "$PO" "$PID"
refused "a seed dir holding another file"
check "the message names it" out_has 'holds ssh_host_ed25519_key.old besides the seed'
rm "$PS/ssh_host_ed25519_key.old"
echo note > "$PS/.notes"
prov -o "$PO" "$PID"
refused "a seed dir holding a hidden file"
rm "$PS/.notes"
rm "$PS/root.hash"
ln -s "$PS/ssh_host_rsa_key" "$PS/root.hash"
prov -o "$PO" "$PID"
refused "a seed file that is a link"
rm "$PS/root.hash"
prov -o "$PO" "$PID"
refused "a seed lacking a file"
check "the message names it" out_has 'the seed lacks root.hash'
: > "$PS/root.hash"
prov -o "$PO" "$PID"
refused "an empty seed file"

t provision-old-build-marker
provfx
: > "$PL/out/$PID/toweros/$PID/NOT-MIRRORED"
prov --no-seed -o "$PO" "$PID"
check "a build made before R175 (NOT-MIRRORED in its version dir) provisions: rc 0" [ "$(rc)" = 0 ]
check "the version dir is mounted as it is" darg "$PL/out/$PID/toweros/$PID:/versions/$PID:ro"
check "mkstick is given the version" grep -q "SPECS= /versions/$PID\$" "$T/docker.args"
check "--no-seed: no seed mounted" not grep -q ':/seed:ro$' "$T/docker.args"
rm -f "$PO"
(unset TOWEROS_GIT_DIR TOWEROS_OUT; TOWEROS_MIRROR=$T/work/nomirror TOWEROS_SEED=$PS TOWEROS_PROVISION_MIN_FREE=0 \
	sh "$PL/build/provision.sh" -o "$PO" "$PID") > "$T/out" 2>&1
echo $? > "$T/rc"
check "TOWEROS_MIRROR set (to nothing real) changes nothing: rc 0" [ "$(rc)" = 0 ]
check "no mirror is mounted" not grep -q 'nomirror' "$T/docker.args"

t provision-standalone
# the dead stick: a tag's provision.sh on its own (git show <id>:build/provision.sh), another box's copy of out/ and
# a bare repo of the tags, named by the knobs
provfx
git clone -q --bare "$T/work/psrc" "$T/work/bare.git"
mkdir -p "$T/work/alone"
cp "$ROOT/build/provision.sh" "$T/work/alone/provision.sh"
echo 1 > "$T/stub/inspect.rc"
(cd "$T" && TOWEROS_OUT=$PL/out TOWEROS_GIT_DIR=$T/work/bare.git TOWEROS_SEED=$PS TOWEROS_PROVISION_MIN_FREE=0 \
	sh "$T/work/alone/provision.sh" -o "$PO" "$PID") > "$T/out" 2>&1
echo $? > "$T/rc"
check "a lone provision.sh with TOWEROS_OUT, TOWEROS_GIT_DIR and TOWEROS_SEED: rc 0" [ "$(rc)" = 0 ]
check "the versions come from TOWEROS_OUT" darg "$PL/out/$PID/toweros/$PID:/versions/$PID:ro"
check "the builder is built from the bare repo's tag" [ "$(sort "$T/docker.context" | tr '\n' ' ')" = "Dockerfile mkstick.sh " ]
check "the seed from TOWEROS_SEED" darg "$PS:/seed:ro"

t provision-local-gen
provfx
mkdir -p "$PL/out/$PID/site" "$PL/out/$PID/gen/$PID"
echo '[host]' > "$PL/out/$PID/site/system.conf"
g=$PL/out/$PID/gen/$PID
head -c 1000 /dev/urandom > "$g/layer.cpio.zst"
echo "cmdline x" > "$g/layer.manifest"
printf '%s\n' "$PID" > "$g/base"
(cd "$g" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
provl --no-seed -o "$PO" "$PID"
check "with a gen/: rc 0" [ "$(rc)" = 0 ]
check "with a gen/: the site is mounted read-only" darg "$PL/out/$PID/site:/site:ro"
check "with a gen/: the gen dir is mounted read-only" darg "$g:/gens/$PID:ro"
check "with a gen/: mkstick gets --site and --gen" grep -q "^GENARGS=--site /site --gen /gens/$PID\$" "$T/docker.args"
check "with a gen/: the version is still passed" grep -q "SPECS= /versions/$PID\$" "$T/docker.args"
rm -f "$PO"
provl --no-seed -o "$PO" "$PID=$PID+3"
check "with a gen/: =ENTRY names the generation's entry" grep -q "^GENARGS=--site /site --gen /gens/$PID=$PID+3\$" "$T/docker.args"
rm -f "$PO"
# a second id, built the same way (from the same commit, tagged in this clone): each gets its own --gen (the
# dead-stick fallback entry)
PID2=toweros-20261002.4
mkdir -p "$PL/out/$PID2/toweros" "$PL/out/$PID2/gen"
cp -a "$PL/out/$PID/toweros/$PID" "$PL/out/$PID2/toweros/$PID2"
cp -a "$g" "$PL/out/$PID2/gen/$PID2"
printf '%s\n' "$PID2" > "$PL/out/$PID2/gen/$PID2/base"
(cd "$PL/out/$PID2/gen/$PID2" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
cp "$PL/out/$PID/systemd-bootx64.efi" "$PL/out/$PID2/systemd-bootx64.efi"
git -C "$PL" tag -a "$PID2" -m p "$PREV"
provl --no-seed -o "$PO" "$PID" "$PID2=$PID2+3"
check "two ids with gen dirs: rc 0" [ "$(rc)" = 0 ]
check "two ids with gen dirs: one --gen each, the =ENTRY on its id" \
	grep -q "^GENARGS=--site /site --gen /gens/$PID --gen /gens/$PID2=$PID2+3\$" "$T/docker.args"
check "two ids with gen dirs: both gen dirs are mounted" darg "$PL/out/$PID2/gen/$PID2:/gens/$PID2:ro"
rm -rf "$PO" "$(dirname "$PO")"
rm -rf "$PL/out/$PID2/gen"
: > "$T/calls"
provl --no-seed -o "$PO" "$PID" "$PID2"
refused "a mix of ids with and without gen dirs"
check "a mix: the message says one layout" grep -q 'one layout' "$T/out"
rm -rf "$PL/out/$PID2"
echo 0 > "$g/layer.cpio.zst"
provl --no-seed -o "$PO" "$PID"
refused "with a gen/: a gen dir that fails its SHA256SUMS"

t provision-local-old
provfx
provl --no-seed -o "$PO" "$PID"
check "without gen/: rc 0" [ "$(rc)" = 0 ]
check "without gen/: mkstick is given today's arguments" grep -q '^GENARGS=$' "$T/docker.args"
check "without gen/: no site mount" not grep -q ':/site:ro$' "$T/docker.args"

t provision-local-extra-file
provfx
echo x > "$PL/out/$PID/toweros/$PID/stray"
provl --no-seed -o "$PO" "$PID"
refused "any other extra file"
check "the message says built" out_has 'not a complete built version dir'

t provision-local-no-tag
provfx
git -C "$PL" tag -d "$PID" > /dev/null
provl --no-seed -o "$PO" "$PID"
refused "an id with no tag in this clone"
check "the message names the tag" out_has "no tag $PID in "

t provision-seed-missing
provfx
(unset TOWEROS_GIT_DIR TOWEROS_OUT; TOWEROS_SEED=/nonexistent TOWEROS_PROVISION_MIN_FREE=0 sh "$PL/build/provision.sh" -o "$PO" "$PID") > "$T/out" 2>&1
echo $? > "$T/rc"
refused "a TOWEROS_SEED that is no dir"
check "the message names build/seed.sh" out_has 'build/seed.sh'

t provision-seed-list
# provision.sh's SEED_FILES is the one list (it hands it to mkstick.sh): exactly the files build/seed.sh writes (run
# here with ssh-keygen and openssl stubbed)
stub ssh-keygen 'case " $* " in *" -l "*) echo "256 SHA256:x toweros-seed (FAKE)"; exit 0 ;; esac
f=
while [ $# -gt 0 ]; do case $1 in -f) f=$2; shift 2 ;; *) shift ;; esac; done
echo "-----BEGIN OPENSSH PRIVATE KEY-----" > "$f" && echo "ssh-fake AAAA toweros-seed" > "$f.pub"'
stub openssl 'cat > /dev/null; echo "\$6\$salt\$hash"'
SL=$(sed -n 's/^SEED_FILES="\(.*\)"$/\1/p' "$ROOT/build/provision.sh")
check "provision.sh names seven seed files" eq "$(echo $SL | wc -w | tr -d ' ')" 7
printf 'pw\n' | sh "$ROOT/build/seed.sh" "$T/work/sl" > "$T/out" 2>&1
check "seed.sh ran (stubbed)" eq "$?" 0
check "seed.sh writes exactly provision.sh's SEED_FILES" \
	eq "$(ls -A "$T/work/sl" | LC_ALL=C sort | tr '\n' ' ')" "$(printf '%s\n' $SL | LC_ALL=C sort | tr '\n' ' ')"

t provision-seed-required
# no default seed: --seed DIR, TOWEROS_SEED or --no-seed, else rc 2 with nothing written
provfx
for mode in --local plain; do
	m=$mode
	[ "$m" = plain ] && m=
	(unset TOWEROS_SEED TOWEROS_GIT_DIR TOWEROS_OUT; TOWEROS_PROVISION_MIN_FREE=0 \
		sh "$PL/build/provision.sh" ${m:+"$m"} -o "$PO" "$PID") > "$T/out" 2>&1
	echo $? > "$T/rc"
	refused "$mode: no --seed, TOWEROS_SEED or --no-seed"
	check "$mode: the message names the three" out_has '--seed DIR.*TOWEROS_SEED.*--no-seed'
	(unset TOWEROS_GIT_DIR TOWEROS_OUT; TOWEROS_SEED='' TOWEROS_PROVISION_MIN_FREE=0 \
		sh "$PL/build/provision.sh" ${m:+"$m"} -o "$PO" "$PID") > "$T/out" 2>&1
	echo $? > "$T/rc"
	refused "$mode: an empty TOWEROS_SEED is none"
done
provl --no-seed -o "$PO" "$PID"
check "--no-seed: rc 0" [ "$(rc)" = 0 ]

# ---------------------------------------------------------------- caps_check, keys_check (build/common.sh)
caps() { (. "$ROOT/build/common.sh" && caps_check) > "$T/out" 2>&1; }

t caps-default
capfx 00000000a80425fb
check "Docker's default a80425fb passes" caps
check "it logs the caps line" out_has '^caps CapEff=00000000a80425fb loop=0$'

t caps-sysadmin
capfx 00000000a82425fb
check "bit 21 (SYS_ADMIN) set refuses" not caps
capfx 000001ffffffffff
check "--privileged (all caps) refuses" not caps

t caps-chroot
capfx 00000000a80025fb
check "bit 18 (SYS_CHROOT) clear refuses" not caps

t caps-chown-mknod
capfx 00000000a80425fa
check "bit 0 (CHOWN) clear refuses" not caps
capfx 00000000a00425fb
check "bit 27 (MKNOD) clear refuses" not caps

t caps-loop
capfx 00000000a80425fb
: > "$TW_DEV/loop0"
check "a /dev/loop0 refuses" not caps

keysfx() {
	mkdir -p "$T/keys"
	echo k1 > "$T/keys/a.rsa.pub"
	echo k2 > "$T/keys/b.rsa.pub"
	(cd "$T/keys" && sha256sum -- *) > "$T/keys.sha256"
}
keys() { (. "$ROOT/build/common.sh" && keys_check "$T/keys" "$T/keys.sha256") > "$T/out" 2>&1; }

t keys-ok
keysfx
check "matching keys pass" keys

t keys-changed
keysfx
echo evil > "$T/keys/b.rsa.pub"
check "a changed key file refuses" not keys

t keys-extra
keysfx
echo k3 > "$T/keys/c.rsa.pub"
check "an extra key file refuses" not keys

t keys-missing
keysfx
rm "$T/keys/a.rsa.pub"
check "a missing key file refuses" not keys

t keys-empty
keysfx
rm "$T/keys/"*
check "an empty keys dir refuses" not keys

t keys-pin
check "config/apk-keys.sha256 pins exactly 3 x86_64 keys" [ "$(grep -c '^[0-9a-f]\{64\}  alpine-devel@lists.alpinelinux.org-[0-9a-f]*\.rsa\.pub$' "$ROOT/config/apk-keys.sha256")" = 3 ]
check "the pin holds the key that signs v3.24 x86_64 (6165ee59)" grep -q -- '-6165ee59\.rsa\.pub$' "$ROOT/config/apk-keys.sha256"

# lock_check [LOCK [LIST [DB]]]: the builder's `apk list -I` (LIST, a file of its lines, for the tests), normalised by
# lock_lines, against build/builder.lock's `name=version` lines; DB, an apk db, says which write the image (lock_image)
lockfx() {
	printf '%s\n' 'busybox-1.37.0-r31 x86_64 {busybox} (GPL-2.0-only) [installed]' \
		'libncursesw-6.6_p20260516-r0 x86_64 {ncurses} (X11) [installed]' \
		'python3-pycache-pyc0-3.14.11-r0 x86_64 {python3} (PSF-2.0) [installed]' > "$T/apk.list"
	printf '%s\n' busybox=1.37.0-r31 libncursesw=6.6_p20260516-r0 python3-pycache-pyc0=3.14.11-r0 > "$T/lock"
	# busybox needs musl (by its so: name) and busybox-binsh needs busybox; zstd-libs comes through zstd; python3 is
	# none of theirs, and it needs a library of its own (libffi) and one of busybox's (musl); a conflict (!) is no need
	printf '%s\n' 'C:Q1a=' 'P:musl' 'V:1.2.6-r2' 'p:so:libc.musl-x86_64.so.1=1' '' \
		'P:busybox' 'V:1.37.0-r31' 'D:so:libc.musl-x86_64.so.1 !busybox-extras' 'p:/bin/sh cmd:busybox=1.37.0-r31' '' \
		'P:busybox-binsh' 'V:1.37.0-r31' 'D:busybox=1.37.0-r31' '' \
		'P:zstd' 'V:1.6.0-r1' 'D:so:libzstd.so.1' '' 'P:zstd-libs' 'V:1.6.0-r1' 'p:so:libzstd.so.1=1.6.0' '' \
		'P:busybox-extras' 'V:1.37.0-r31' '' \
		'P:libffi' 'V:3.5.2-r0' 'p:so:libffi.so.8=8.1.4' '' \
		'P:python3' 'V:3.14.11-r0' 'D:so:libffi.so.8>=8 so:libc.musl-x86_64.so.1' > "$T/apk.db"
}
lock() { (. "$ROOT/build/common.sh" && lock_check "$T/lock" "$T/apk.list" "$T/apk.db" && echo "drift=$LOCK_DRIFT") > "$T/out" 2>&1; }

t lock-lines
printf '%s\n' 'zstd-1.6.0-r1 x86_64 {zstd} (BSD-3-Clause OR GPL-2.0-or-later) [installed]' \
	'ca-certificates-bundle-20260909-r0 x86_64 {ca-certificates} (MPL-2.0 AND MIT) [installed]' \
	'skalibs-libs-2.15.0.0-r0 x86_64 {skalibs} (ISC) [installed]' 'WARNING: not a package line' > "$T/apk.list"
check "lock_lines: name=version per package line, in byte order, other lines dropped" \
	eq "$( (. "$ROOT/build/common.sh" && lock_lines < "$T/apk.list") | tr '\n' ' ')" \
	"ca-certificates-bundle=20260909-r0 skalibs-libs=2.15.0.0-r0 zstd=1.6.0-r1 "

t lock-image
lockfx
check "lock_image: LOCK_IMAGE's installed packages and their closure through D: and p:, in byte order" \
	eq "$( (. "$ROOT/build/common.sh" && lock_image "$T/apk.db") | tr '\n' ' ')" "busybox musl zstd zstd-libs "
check "lock_image: an unreadable db fails" not sh -c ". '$ROOT/build/common.sh' && lock_image '$T/nonexistent' > /dev/null"
check "LOCK_IMAGE: the tools that write the image's bytes, the stick's among them" \
	eq "$(. "$ROOT/build/common.sh" && echo "$LOCK_IMAGE")" "apk-tools busybox coreutils dosfstools kmod mtools musl sfdisk squashfs-tools zstd"

t lock-ok
lockfx
check "the installed set equal to the lock passes" lock
check "it logs the count" out_has "^lock 3 packages match $T/lock\$"
check "LOCK_DRIFT is none" out_has '^drift=none$'
printf '# a comment\n\n' >> "$T/lock"
check "comments and blanks in the lock are no package" lock

t lock-drift
lockfx
sed -i 's/^busybox-1.37.0-r31 /busybox-1.37.0-r32 /' "$T/apk.list"
echo 'xz-libs-5.8.5-r0 x86_64 {xz} (0BSD) [installed]' >> "$T/apk.list"
sed -i '/^libncursesw-/d' "$T/apk.list"
check "a builder whose busybox drifted refuses (it writes the image)" not lock
check "it says the lock is not the builder's, the knob first (a fork bumps no upstream file), then the bump" \
	out_has "^lock_check: refused: the builder's packages are not $T/lock's, and one that writes the image differs .*TOWEROS_BUILDER_DRIFT=warn.*until it merges upstream's new lock.*sh build/bump-lock.sh"
check "a version that differs: the locked and the installed, marked" out_has '^  busybox: locked 1.37.0-r31, installed 1.37.0-r32 (writes the image)$'
check "a package installed and not locked" out_has '^  xz-libs: not locked, installed 5.8.5-r0$'
check "a package locked and not installed" out_has '^  libncursesw: locked 6.6_p20260516-r0, not installed$'
check "the one that agrees is not named" not out_has 'python3-pycache-pyc0:'
(. "$ROOT/build/common.sh" && TOWEROS_BUILDER_DRIFT=warn lock_check "$T/lock" "$T/apk.list" "$T/apk.db" && echo "drift=$LOCK_DRIFT") > "$T/out" 2>&1
check "TOWEROS_BUILDER_DRIFT=warn: it passes" [ $? = 0 ]
check "...with a warning" out_has "^lock_check: WARNING: the builder's packages are not $T/lock's"
check "...that says the image's bytes may differ" out_has "^lock_check: WARNING: TOWEROS_BUILDER_DRIFT=warn, and a package that writes the image is not the lock's"
check "...and the drift recorded, each package, the image's marked" \
	out_has '^drift=!busybox:1.37.0-r31>1.37.0-r32,libncursesw:6.6_p20260516-r0>-,xz-libs:->5.8.5-r0$'

t lock-drift-tools
lockfx
sed -i 's/^python3-pycache-pyc0-3.14.11-r0 /python3-pycache-pyc0-3.14.12-r0 /' "$T/apk.list"
sed -i '/^libncursesw-/d' "$T/apk.list"
check "a drift of packages that write no image byte passes" lock
check "without the image's warning" not out_has 'TOWEROS_BUILDER_DRIFT=warn, and'
check "with a warning" out_has "^lock_check: WARNING: the builder's packages are not $T/lock's (the manifest's # builder line records it): upstream bumps the lock .*a fork merges it"
check "each named, unmarked" out_has '^  python3-pycache-pyc0: locked 3.14.11-r0, installed 3.14.12-r0$'
check "LOCK_DRIFT records them" out_has '^drift=libncursesw:6.6_p20260516-r0>-,python3-pycache-pyc0:3.14.11-r0>3.14.12-r0$'
echo 'zstd-libs-1.6.0-r1 x86_64 {zstd} (BSD-3-Clause OR GPL-2.0-or-later) [installed]' >> "$T/apk.list"
check "a library of an image tool that is not locked refuses" not lock
check "...marked" out_has '^  zstd-libs: not locked, installed 1.6.0-r1 (writes the image)$'
(. "$ROOT/build/common.sh" && lock_check "$T/lock" "$T/apk.list" "$T/nonexistent") > "$T/out" 2>&1
check "without a db, LOCK_IMAGE's names alone write the image: zstd-libs warns" [ $? = 0 ]
sed -i 's/^busybox-1.37.0-r31 /busybox-1.37.0-r32 /' "$T/apk.list"
check "...and busybox refuses" not sh -c ". '$ROOT/build/common.sh' && lock_check '$T/lock' '$T/apk.list' '$T/nonexistent' 2> /dev/null"

t lock-empty
lockfx
: > "$T/lock"
: > "$T/apk.list"
check "an empty lock refuses, even against an empty list" not lock

t lock-real
check "build/builder.lock: name=version lines alone, in byte order" \
	sh -c "grep -v '^[a-z0-9][a-z0-9_.+-]*=[^= ]*-r[0-9][0-9]*\$' '$ROOT/build/builder.lock' | grep -q . && exit 1; LC_ALL=C sort -c '$ROOT/build/builder.lock'"
check "it holds each package once" [ -z "$(cut -d= -f1 "$ROOT/build/builder.lock" | uniq -d)" ]
for p in squashfs-tools dosfstools mtools sfdisk zstd kmod coreutils curl python3 busybox apk-tools; do
	check "it locks $p (the build's and provision's tools)" grep -q "^$p=" "$ROOT/build/builder.lock"
done
check "build/Dockerfile holds the lock's sha256 (a new lock is a new Dockerfile, so a new builder tag)" \
	grep -q "^RUN echo '$(sha256sum < "$ROOT/build/builder.lock" | cut -d' ' -f1)  /etc/toweros-builder.lock' | sha256sum -c - " "$ROOT/build/Dockerfile"
# shellcheck disable=SC2016 # the Dockerfile's own words, not expanded
check "and installs the lock's versions, its comments dropped" \
	grep -qF 'python3 $(sed '"'s/#.*//'"' "$TOWEROS_LOCK") || ' "$ROOT/build/Dockerfile"
check "TOWEROS_LOCK is the lock unless bump-lock.sh says /dev/null" grep -qx 'ARG TOWEROS_LOCK=/etc/toweros-builder.lock' "$ROOT/build/Dockerfile"
check "the Dockerfile's own words of the lock install a lock with comments" \
	eq "$(printf '# the tools\nbusybox=1.37.0-r31 # trailing\n\nzstd=1.6.0-r1\n' > "$T/cl" && sed 's/#.*//' "$T/cl" | tr -s ' \n' ' ')" " busybox=1.37.0-r31 zstd=1.6.0-r1 "

# build/bump-lock.sh: a checkout's build/ (common.sh, bump-lock.sh, a two-line lock, a Dockerfile with its sha256);
# docker stubbed: `buildx version` exits $T/stub/buildx.rc; `build` records its arguments in $T/builds and its
# context's Dockerfile and builder.lock (the last), exits $T/stub/build.bump.rc or build.new.rc; `run` runs the sh -c
# script on this box, /b/ being the mounted dir, with an apk stub that lists $T/bump.apk (on :bump) or $T/new.apk
bumpfx() {
	rm -rf "$T/bl" "$T/builds" "$T/stub/"*.rc && mkdir -p "$T/bl/build" "$T/tmp"
	cp "$ROOT/build/common.sh" "$ROOT/build/bump-lock.sh" "$T/bl/build/"
	printf '%s\n' busybox=1.37.0-r31 zstd=1.6.0-r1 > "$T/bl/build/builder.lock"
	printf "FROM scratch\nARG TOWEROS_LOCK=/etc/toweros-builder.lock\nCOPY builder.lock /etc/toweros-builder.lock\nRUN echo '%s  /etc/toweros-builder.lock' | sha256sum -c - && apk add x\n" \
		"$(sha256sum < "$T/bl/build/builder.lock" | cut -d' ' -f1)" > "$T/bl/build/Dockerfile"
	cp "$T/bl/build/builder.lock" "$T/old.lock" && cp "$T/bl/build/Dockerfile" "$T/old.Dockerfile"
	printf '%s\n' 'busybox-1.37.0-r32 x86_64 {busybox} (GPL-2.0-only) [installed]' \
		'libffi-3.5.2-r0 x86_64 {libffi} (MIT) [installed]' \
		'zstd-1.6.0-r1 x86_64 {zstd} (BSD-3-Clause OR GPL-2.0-or-later) [installed]' > "$T/bump.apk"
	cp "$T/bump.apk" "$T/new.apk"
	stub apk 'cat "$APKLIST"'
	stub docker 'case $1 in
buildx) exit "$(cat "'"$T"'/stub/buildx.rc" 2> /dev/null || echo 0)" ;;
build) echo "$*" >> "'"$T"'/builds"; for c; do :; done
	cp "$c/Dockerfile" "'"$T"'/ctx.Dockerfile"; cp "$c/builder.lock" "'"$T"'/ctx.lock"
	case $* in *toweros-builder:bump*) r=bump ;; *) r=new ;; esac
	exit "$(cat "'"$T"'/stub/build.$r.rc" 2> /dev/null || echo 0)" ;;
run) prev= b= img= sc=
	for a; do
		case $prev in -v) case $a in *:/b:ro) b=${a%:/b:ro} ;; esac ;; -c) sc=$a ;; esac
		case $a in toweros-builder:*) img=$a ;; esac
		prev=$a
	done
	l='"$T"'/new.apk; [ "$img" = toweros-builder:bump ] && l='"$T"'/bump.apk
	APKLIST=$l sh -c "$(printf "%s" "$sc" | sed "s|/b/|$b/|g")" ;;
*) exit 1 ;;
esac'
}
bump() { (cd "$T/bl" && TMPDIR=$T/tmp sh build/bump-lock.sh "$@") > "$T/out" 2>&1; echo $? > "$T/rc"; }
NEWSUM=$(printf '%s\n' busybox=1.37.0-r32 libffi=3.5.2-r0 zstd=1.6.0-r1 | sha256sum | cut -d' ' -f1)

t bump-lock
bumpfx
bump
check "a bump: rc 0" [ "$(rc)" = 0 ]
check "the new lock is the newest builder's apk list -I, by lock_lines" \
	eq "$(tr '\n' ' ' < "$T/bl/build/builder.lock")" "busybox=1.37.0-r32 libffi=3.5.2-r0 zstd=1.6.0-r1 "
check "the Dockerfile carries its sha256" grep -q "^RUN echo '$NEWSUM  /etc/toweros-builder.lock' | sha256sum -c - " "$T/bl/build/Dockerfile"
check "and nothing else changed in it" [ "$(diff "$T/old.Dockerfile" "$T/bl/build/Dockerfile" | grep -c '^[<>]')" = 2 ]
check "the newest: built with no cache, TOWEROS_LOCK=/dev/null, tagged :bump, without attestations" \
	grep -qx -- "build -q --no-cache --provenance=false --sbom=false --build-arg TOWEROS_LOCK=/dev/null -t toweros-builder:bump $T/bl/build" "$T/builds"
NEWTAG=toweros-builder:$(sha256sum < "$T/bl/build/Dockerfile" | cut -c1-12)
check "the new Dockerfile is built under its own tag, the tag a build uses" grep -q -- "^build -q --provenance=false --sbom=false -t $NEWTAG " "$T/builds"
check "from the new pair" sh -c "cmp -s '$T/ctx.lock' '$T/bl/build/builder.lock' && cmp -s '$T/ctx.Dockerfile' '$T/bl/build/Dockerfile'"
check "it names each change" sh -c "grep -qx '  busybox: 1.37.0-r31 -> 1.37.0-r32' '$T/out' && grep -qx '  libffi: - -> 3.5.2-r0' '$T/out'"
check "...not the one that stayed" not out_has '  zstd:'
check "and the tag" out_has "the builder is $NEWTAG: review and commit both"
check "the scratch dir is gone" [ -z "$(ls "$T/tmp")" ]
bump
check "a second bump: nothing to bump, rc 0" [ "$(rc)" = 0 ]
check "it says so" out_has 'build/builder.lock is what Alpine serves now: nothing to bump'

t bump-lock-refused
bumpfx
bump extra
check "an argument: rc 2" [ "$(rc)" = 2 ]
check "the usage" out_has '^bump-lock: usage: build/bump-lock.sh$'
check "no docker call" [ "$(ncalls '^docker')" = 0 ]
sed -i 's/^RUN echo .[0-9a-f]*  /RUN echo '"'"'x  /' "$T/bl/build/Dockerfile"
bump
check "a Dockerfile without the lock's sha256 line: rc 2" [ "$(rc)" = 2 ]
check "nothing written" cmp -s "$T/old.lock" "$T/bl/build/builder.lock"

t bump-lock-failed
bumpfx
echo 1 > "$T/stub/build.bump.rc"
bump
check "the newest builder does not build: rc 1" [ "$(rc)" = 1 ]
check "nothing written" sh -c "cmp -s '$T/old.lock' '$T/bl/build/builder.lock' && cmp -s '$T/old.Dockerfile' '$T/bl/build/Dockerfile'"
bumpfx
sed -i 's/^busybox-1.37.0-r32 /busybox-1.37.0-r33 /' "$T/new.apk"
bump
check "the new builder is not the new lock (Alpine moved between the builds): rc 1" [ "$(rc)" = 1 ]
check "it names the package" out_has '^  busybox: locked 1.37.0-r32, installed 1.37.0-r33'
check "nothing written" sh -c "cmp -s '$T/old.lock' '$T/bl/build/builder.lock' && cmp -s '$T/old.Dockerfile' '$T/bl/build/Dockerfile'"
check "the scratch dir is gone" [ -z "$(ls "$T/tmp")" ]
bumpfx
echo 1 > "$T/stub/buildx.rc"
bump
check "no buildx: rc 0" [ "$(rc)" = 0 ]
check "no attestation flag" not grep -q -- '--provenance' "$T/builds"
bumpfx
(cd "$T/bl" && DOCKER_BUILDKIT=0 TMPDIR=$T/tmp sh build/bump-lock.sh) > "$T/out" 2>&1
check "DOCKER_BUILDKIT=0: no attestation flag either" not grep -q -- '--provenance' "$T/builds"

# ---------------------------------------------------------------- the bootstrap closure (image.sh step 10)
# mod_closure ROOT KVER NAME…, modprobe stubbed: `-D NAME` gives NAME's module, a dependency every name shares, a
# builtin and a warning; `bad` does not resolve
t mod-closure
stub modprobe 'r= k= n=
while [ $# -gt 0 ]; do case $1 in -d) r=$2; shift 2 ;; -S) k=$2; shift 2 ;; -D) n=$2; shift 2 ;; *) shift ;; esac; done
[ "$n" = bad ] && { echo "modprobe: FATAL: Module bad not found in directory $r/lib/modules/$k"; exit 1; }
echo "modprobe: WARNING: a warning" >&2
printf "insmod %s/lib/modules/%s/kernel/dep.ko.gz \ninsmod %s/lib/modules/%s/kernel/%s.ko.gz \nbuiltin crc32c\n" "$r" "$k" "$r" "$k" "$n"'
mc() { (. "$ROOT/build/common.sh" && mod_closure "$@") > "$T/mc.out" 2> "$T/mc.err"; }
check "mod_closure: rc 0" mc /r 6.18.1-0-lts zz aa
check "the union of each name's insmod paths, relative, in byte order, once each" \
	eq "$(tr '\n' ' ' < "$T/mc.out")" "kernel/aa.ko.gz kernel/dep.ko.gz kernel/zz.ko.gz "
check "one modprobe -D per name" eq "$(ncalls '^modprobe ')" 2
check "in ROOT, for KVER" called 'modprobe -d /r -S 6.18.1-0-lts -D zz'
check "a builtin and modprobe's warning are no paths" not grep -q -e crc32c -e WARNING "$T/mc.out"
: > "$T/calls"
check "a name that does not resolve: rc 1, though the names around it do" not mc /r 6.18.1-0-lts aa bad zz
# the loop once ran piped into sort, a subshell: its die ended the subshell alone, and the build went on with the rest
check "nothing on stdout: no partial closure" [ ! -s "$T/mc.out" ]
check "modprobe's own line on stderr" grep -q '^modprobe: FATAL: Module bad not found' "$T/mc.err"
check "and the name" grep -qx 'modprobe -D bad failed in /r' "$T/mc.err"
check "no name after it is asked" not called_like ' -D zz$'

# ---------------------------------------------------------------- config helpers
t cfg
printf '# comment\n\n  a  \nb # trailing\n!c\n' > "$T/cfg"
check "cfg_list drops comments, blanks and padding" [ "$( (. "$ROOT/build/common.sh" && cfg_list "$T/cfg") | tr '\n' ' ')" = "a b !c " ]
check "the helpers of config/features and config/site.conf are gone (R171)" \
	not sh -c ". '$ROOT/build/common.sh' && command -v feature || command -v site_val || command -v host_conf"
# runlevels: config/runlevels' lines (no feature word, R163; no site filter: a module's [service] runlevel, R171)
printf '# c\nsysinit devfs\ndefault \t samba \nshutdown mount-ro\n' > "$T/rl"
check "runlevels: config/runlevels' lines, blanks squeezed" [ "$( (SRC=$T/s; . "$ROOT/build/common.sh" && runlevels "$T/rl") | tr '\n' ',')" = "sysinit devfs,default samba,shutdown mount-ro," ]
printf 'default samba-x samba\n' > "$T/rl"
check "runlevels: a third word is no feature filter: it stays in the service, which image.sh refuses" [ "$( (SRC=$T/s; . "$ROOT/build/common.sh" && runlevels "$T/rl"))" = "default samba-x samba" ]
check "runlevels: config/runlevels by default" [ "$( (SRC=$ROOT; . "$ROOT/build/common.sh" && runlevels) | tr '\n' ,)" = "$( (SRC=$ROOT; . "$ROOT/build/common.sh" && runlevels "$ROOT/config/runlevels") | tr '\n' ,)" ]
check "runlevels: the default names services" [ "$( (SRC=$ROOT; . "$ROOT/build/common.sh" && runlevels) | wc -l)" -gt 20 ]
printf 'default crond\ndefault beszel-agent\n' > "$T/rl"
check "runlevels: beszel-agent is no longer filtered (its module's [service], R171)" [ "$( (SRC=$T/s; . "$ROOT/build/common.sh" && runlevels "$T/rl") | tr '\n' ',')" = "default crond,default beszel-agent," ]

# package_set CFGDIR: config/packages alone; site_packages SITEDIR [SRCDIR]: every module's [packages], upstream's and
# the site's own, enabled or not (the base carries them all); site_fetches the same for [fetch] pins
# kfx: $T/ks, a source tree with the site libraries, two modules and two sites
kfx() {
	rm -rf "$T/ks"
	mkdir -p "$T/ks/config" "$T/ks/build" "$T/ks/rootfs/usr/lib/toweros" "$T/ks/modules/m1" "$T/ks/modules/m2" \
		"$T/ks/sites/s1" "$T/ks/sites/s2/modules/own"
	cp "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$ROOT/rootfs/usr/lib/toweros/site.sh" \
		"$ROOT/rootfs/usr/lib/toweros/sections.sh" "$ROOT/rootfs/usr/lib/toweros/modules.sh" "$T/ks/rootfs/usr/lib/toweros/"
	printf 'busybox\nzfs # the pools\n!python3-pycache-pyc0\n' > "$T/ks/config/packages"
	printf '[module]\n[packages]\nadd = zz-pkg aa-pkg\n[fetch f1]\nurl = https://example.invalid/f1\nsha256 = %064d\nto = /opt/f1\nversion = 1\n' 1 > "$T/ks/modules/m1/module.conf"
	printf '[module]\n[packages]\nadd = mm-pkg\nadd = aa-pkg\n' > "$T/ks/modules/m2/module.conf"
	printf '[module]\n[packages]\nadd = own-pkg\n' > "$T/ks/sites/s2/modules/own/module.conf"
	printf '[host]\nname = a\n[module m1]\n[module m2]\n' > "$T/ks/sites/s1/system.conf"
	printf '[host]\nname = b\n[module own]\n' > "$T/ks/sites/s2/system.conf"
	mkdir -p "$T/ks/tools/towerdev"
	for f in config/fetched config/apk-keys.sha256 tools/towerdev/fetch.py build/Dockerfile config/cmdline \
		config/runlevels build/image.sh; do echo "$f" > "$T/ks/$f"; done
}
kfx
check "package_set: config/packages' roots on one line, nothing of a site" \
	[ "$( (. "$ROOT/build/common.sh" && package_set "$T/ks/config"))" = 'busybox zfs !python3-pycache-pyc0 ' ]
check "site_packages: every upstream module's add words, sorted, once each, on one line" \
	[ "$( (. "$ROOT/build/common.sh" && site_packages "$T/ks/sites/s1" "$T/ks"))" = 'aa-pkg mm-pkg zz-pkg' ]
check "site_packages: the site's own modules', and upstream's that it does not enable" \
	[ "$( (. "$ROOT/build/common.sh" && site_packages "$T/ks/sites/s2" "$T/ks"))" = 'aa-pkg mm-pkg own-pkg zz-pkg' ]
# shellcheck disable=SC2034 # SRC is read by the sourced common.sh
check "site_packages: the libraries and modules of SRC by default" \
	[ "$( (SRC=$T/ks; . "$ROOT/build/common.sh" && site_packages "$T/ks/sites/s2"))" = 'aa-pkg mm-pkg own-pkg zz-pkg' ]
mkdir -p "$T/ks/sites/bad/modules/broken"
printf '[bogus]\n' > "$T/ks/sites/bad/modules/broken/module.conf"
check "site_packages: a module.conf that does not load fails" not sh -c ". '$ROOT/build/common.sh' && site_packages '$T/ks/sites/bad' '$T/ks' > /dev/null 2>&1"
check "site_fetches: likewise" not sh -c ". '$ROOT/build/common.sh' && site_fetches '$T/ks/sites/bad' '$T/ks' > /dev/null 2>&1"
rm -rf "$T/ks/sites/bad/modules/broken" && mkdir -p "$T/ks/sites/bad/modules/m1"
printf '[module]\n' > "$T/ks/sites/bad/modules/m1/module.conf"
check "site_packages: a site module named like an upstream one fails" not sh -c ". '$ROOT/build/common.sh' && site_packages '$T/ks/sites/bad' '$T/ks' > /dev/null 2>&1"
check "site_fetches: one line per [fetch] of every module: module, name, version, sha256, url, checksums" \
	[ "$( (. "$ROOT/build/common.sh" && site_fetches "$T/ks/sites/s1" "$T/ks") | tr '\t' '|')" = "m1|f1|1|$(printf '%064d' 1)|https://example.invalid/f1|-" ]
printf '[module]\n[fetch f0]\nurl = https://example.invalid/f0\nsha256 = %064d\nto = /opt/f0\nchecksums = https://example.invalid/sums\n' 0 \
	> "$T/ks/sites/s2/modules/own/module.conf"
check "site_fetches: an upstream module's that the site does not enable, then the site's own" \
	[ "$( (. "$ROOT/build/common.sh" && site_fetches "$T/ks/sites/s2" "$T/ks") | tr '\t' '|' | tr '\n' ' ')" = "m1|f1|1|$(printf '%064d' 1)|https://example.invalid/f1|- own|f0|-|$(printf '%064d' 0)|https://example.invalid/f0|https://example.invalid/sums " ]
# the repo's own: the template enables no module, and the base still carries every upstream module's packages and pins
# shellcheck disable=SC2034 # SRC is read by the sourced common.sh
EXP=$( (SRC=$ROOT; . "$ROOT/build/common.sh" && site_packages "$ROOT/sites/example") | tr ' ' '\n')
check "site_packages sites/example lists samba-server, which the template does not enable" grep -qx samba-server <<EOF2
$EXP
EOF2
check "...and nfs-utils" grep -qx nfs-utils <<EOF2
$EXP
EOF2
# shellcheck disable=SC2034 # SRC is read by the sourced common.sh
check "site_fetches sites/example lists the beszel pin" grep -q "^beszel	beszel-agent	0\.21\.2	$(sed -n 's/^sha256 = //p' "$ROOT/modules/beszel/module.conf")	https://" <<EOF2
$( (SRC=$ROOT; . "$ROOT/build/common.sh" && site_fetches "$ROOT/sites/example"))
EOF2

# inputs_key SRCDIR (§2.4 automatic reuse): what decides repo/ besides dl-cdn's indexes; the site is one line (R171)
# shellcheck disable=SC2034 # TOWEROS_SITE is read by the sourced common.sh
ik() { (TOWEROS_SITE=${2:-s1}; . "$ROOT/build/common.sh" && inputs_key "$T/ks") > "$T/key.$1"; }
kfx
ik 0
check "inputs_key: one 'sha256  path' line per input, in a fixed order, the site as site:<name>" \
	[ "$(cut -d' ' -f3 "$T/key.0" | tr '\n' ' ')" = "config/packages site:s1 config/fetched config/apk-keys.sha256 tools/towerdev/fetch.py build/Dockerfile " ]
check "inputs_key: the hashes are the files' sha256" grep -qx "$(sha256sum < "$T/ks/config/fetched" | cut -d' ' -f1)  config/fetched" "$T/key.0"
check "inputs_key: the site line is a sha256" grep -qx '[0-9a-f]\{64\}  site:s1' "$T/key.0"
ok=0
for f in config/packages config/fetched config/apk-keys.sha256 tools/towerdev/fetch.py build/Dockerfile; do
	cp "$T/ks/$f" "$T/ks.bak"
	echo changed >> "$T/ks/$f"
	ik 1
	cmp -s "$T/key.0" "$T/key.1" && { echo "inputs_key ignores $f"; ok=1; }
	cp "$T/ks.bak" "$T/ks/$f"
done
check "inputs_key: each listed file changes the key" [ "$ok" = 0 ]
echo x >> "$T/ks/config/cmdline"
echo x >> "$T/ks/build/image.sh"
ik 2
check "inputs_key: files that do not drive the closure (cmdline, image.sh) do not" cmp -s "$T/key.0" "$T/key.2"
sed 's/^add = mm-pkg$/add = mm-pkg nn-pkg/' "$T/ks/modules/m2/module.conf" > "$T/mc" && cat "$T/mc" > "$T/ks/modules/m2/module.conf"
ik 3
check "inputs_key: a package a module of the site adds changes the site line" not cmp -s "$T/key.0" "$T/key.3"
check "inputs_key: ...and only it" [ "$(diff "$T/key.0" "$T/key.3" | grep -c '^[<>]')" = 2 ]
kfx
sed 's/^sha256 = 0*1$/sha256 = 2000000000000000000000000000000000000000000000000000000000000001/' "$T/ks/modules/m1/module.conf" > "$T/mc" && cat "$T/mc" > "$T/ks/modules/m1/module.conf"
ik 4
check "inputs_key: a changed [fetch] pin alone does not change it (the fetch keeps a file only by its pin, R191)" cmp -s "$T/key.0" "$T/key.4"
sed 's|^url = https://example.invalid/f1$|url = https://example.invalid/f2|' "$T/ks/modules/m1/module.conf" > "$T/mc" && cat "$T/mc" > "$T/ks/modules/m1/module.conf"
ik 9
check "inputs_key: its URL does (one fresh fetch, never a stale file)" not cmp -s "$T/key.0" "$T/key.9"
check "inputs_key: ...in the site line alone" [ "$(diff "$T/key.0" "$T/key.9" | grep '^[<>]' | cut -d' ' -f4 | sort -u)" = site:s1 ]
kfx
sed 's/^version = 1$/version = 2/' "$T/ks/modules/m1/module.conf" > "$T/mc" && cat "$T/mc" > "$T/ks/modules/m1/module.conf"
ik 9
check "inputs_key: and its version" not cmp -s "$T/key.0" "$T/key.9"
kfx
mkdir -p "$T/ks/modules/m3" && printf '[module]\n[packages]\nadd = unused-pkg\n' > "$T/ks/modules/m3/module.conf"
ik 5
check "inputs_key: a module no site enables changes the site line too (the base carries it)" not cmp -s "$T/key.0" "$T/key.5"
ik 6 s2
check "inputs_key: another site is another site line" [ "$(sed -n 2p "$T/key.6" | cut -d' ' -f3)" = site:s2 ]
check "inputs_key: ...with another hash" [ "$(sed -n 2p "$T/key.6" | cut -d' ' -f1)" != "$(sed -n 2p "$T/key.0" | cut -d' ' -f1)" ]
ik 7 nosuch
check "inputs_key: a site without system.conf is a '-' line" grep -qx -- '-  site:nosuch' "$T/key.7"
(. "$ROOT/build/common.sh" && inputs_key "$T/ks") > "$T/key.8"
check "inputs_key: TOWEROS_SITE defaults to example" grep -q '  site:example$' "$T/key.8"
check "inputs_key: config/features, config/packages.* and config/beszel.pin are no inputs (R171)" \
	not grep -qE 'config/(features|packages\.|beszel\.pin)' "$T/key.0"

finish
