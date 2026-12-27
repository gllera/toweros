#!/bin/sh
# tests/compare-roots.test.sh: tools/compare-roots.sh, an image change's acceptance (R171). Tiny cpios, one allowed and one
# unallowed difference of each kind of ALLOW entry, a mode change under an `active` entry (reported), hostile archives
# (a `..` name, a name below a link: refused, nothing written outside) and the scratch dirs' removal. Runs as root in
# the builder image (zstd, BusyBox cpio, coreutils stat and sha256sum):
# docker run --rm --network none -v "$PWD":/w:ro toweros-builder:test sh /w/tests/run.sh compare-roots
# Env: CR_TOOL the script under test (default the repo's).
# shellcheck shell=sh disable=SC2016,SC2034,SC2154,SC1091
. "$(dirname "$0")/harness.sh"
require "run it in the builder image" zstd cpio stat sha256sum
require_root "the tool compares owners and the fixtures chown"

TOOL=${CR_TOOL:-$ROOT/tools/compare-roots.sh}
mkdir -p "$T/tmp"

# base DIR: the tree every case starts from
base() {
	mkdir -p "$1/etc/conf.d" "$1/lib/apk/db" "$1/usr/bin" "$1/srv/a b" "$1/etc/modprobe.d" "$1/usr/share"
	printf 'tower\n' > "$1/etc/hostname"
	printf '# a comment\nkey=1\n\nother=2\n' > "$1/etc/conf.d/x"
	printf 'b\na\nc\n' > "$1/etc/crontab"
	printf '# build 1\nrev 1\nkeep\n# pkg a 1\n' > "$1/etc/manifest"
	printf 'options zfs a=1\noptions kvm b=2\n' > "$1/etc/modprobe.d/toweros.conf"
	printf 'P:busybox\nV:1\nF:usr/bin\nR:busybox\n\n' > "$1/lib/apk/db/installed"
	printf 'bin\n' > "$1/usr/bin/busybox"
	ln -s busybox "$1/usr/bin/sh"
	printf 'one\n' > "$1/srv/a b/c d"
	printf 'back\n' > "$1/srv/a\\b"
	chmod 644 "$1/etc/hostname" "$1/etc/conf.d/x" "$1/etc/crontab" "$1/etc/manifest" "$1/etc/modprobe.d/toweros.conf"
}
# pack NAME: $T/NAME (a tree) -> $T/NAME.zst (newc, zstd)
pack() { (cd "$T/$1" && find . -mindepth 1 | sort | cpio -o -H newc 2> /dev/null) | zstd -q -19 -f -o "$T/$1.zst"; }
# mk NAME: a copy of the base, to mutate, then `pack NAME`
mk() { rm -rf "${T:?}/$1"; cp -a "$T/base" "$T/$1"; }
# run OLD NEW: out, err and rc of the tool against the allow file $T/allow
run() { out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/$1.zst" "$T/$2.zst" "$T/allow" 2> "$T/err"); rc=$?; }
allow() { printf '%s\n' "$@" > "$T/allow"; }
has() { printf '%s\n' "$out" | grep -qx -- "$1"; }
hasre() { printf '%s\n' "$out" | grep -q -- "$1"; }
clean() { [ -z "$(ls "$T/tmp")" ]; }

# newc ENTRY: a hand-made archive (a hostile one no filesystem can make)
ent() { # ent NAME MODE DATA
	_ns=$((${#1} + 1)) _ds=${#3}
	printf '070701%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x' 1 "$2" 0 0 1 0 "$_ds" 0 0 0 0 "$_ns" 0
	printf '%s' "$1"
	printf '\0'
	head -c $(((4 - (110 + _ns) % 4) % 4)) /dev/zero
	printf '%s' "$3"
	head -c $(((4 - _ds % 4) % 4)) /dev/zero
}
craft() { # craft OUT ENTRY-FILE...: the archive of the entries, trailer included
	_o=$1; shift
	{ cat "$@"; ent 'TRAILER!!!' 0 ''; } | zstd -q -f -o "$T/$_o.zst"
}

base "$T/base"
printf 'P:zstd\nV:1\nF:usr/bin\nR:zstd\nF:usr/lib\nR:libzstd.so\n\nP:busybox\nV:1\nF:usr/bin\nR:busybox\n\n' > "$T/db.zstd"
pack base

# ------------------------------------------------------------------------ usage
t usage
allow "# nothing"
out=$(sh "$TOOL" 2> "$T/err"); rc=$?
check "usage: rc 2 with no argument" [ $rc -eq 2 ]
out=$(sh "$TOOL" "$T/base.zst" "$T/nope.zst" "$T/allow" 2> "$T/err"); rc=$?
check "usage: rc 2 on a missing archive" [ $rc -eq 2 ]
check "usage: it says which" grep -q 'nope.zst: no such file' "$T/err"
allow "frobnicate x"
run base base
check "allow: unknown keyword rc 2" [ $rc -eq 2 ]
check "allow: names the line" grep -q 'allow:1: unknown keyword frobnicate' "$T/err"
allow "# ok" "union only-one"
run base base
check "allow: a short union is refused" [ $rc -eq 2 ]
allow "pkg a b"
run base base
check "allow: pkg takes one name" [ $rc -eq 2 ]

# ------------------------------------------------------------------------ nothing differs
t same
allow "# empty"
run base base
check "same: rc 0" [ $rc -eq 0 ]
check "same: prints nothing" [ -z "$out" ]
check "same: scratch removed" clean

# ------------------------------------------------------------------------ every unallowed kind is reported
t unallowed
allow "# nothing allowed"
mk n
printf 'new\n' > "$T/n/etc/added"
rm "$T/n/etc/hostname"
printf 'changed\n' > "$T/n/etc/crontab"
chmod 600 "$T/n/etc/conf.d/x"
chown 1:1 "$T/n/etc/manifest"
rm "$T/n/usr/bin/sh"; ln -s other "$T/n/usr/bin/sh"
rm "$T/n/srv/a b/c d"; mkdir "$T/n/srv/a b/c d"
printf 'back2\n' > "$T/n/srv/a\\b"
pack n
run base n
check "unallowed: rc 1" [ $rc -eq 1 ]
check "unallowed: added" has "added etc/added"
check "unallowed: removed" has "removed etc/hostname"
check "unallowed: content" hasre '^changed etc/crontab (content '
check "unallowed: mode" has "changed etc/conf.d/x (mode 644 -> 600;)"
check "unallowed: owner" has "changed etc/manifest (owner 0:0 -> 1:1;)"
check "unallowed: link target" hasre '^changed usr/bin/sh (content busybox -> other;)'
check "unallowed: a type change" hasre '^changed srv/a b/c d (type regular file -> directory;'
check "unallowed: a backslash name" hasre '^changed srv/a\\b (content '
check "unallowed: a path with a space is one line" [ "$(printf '%s\n' "$out" | grep -c 'srv/a b')" -eq 1 ]
check "unallowed: scratch removed" clean

# ------------------------------------------------------------------------ path GLOB
t path
mk n
printf 'new\n' > "$T/n/etc/added"
mkdir -p "$T/n/usr/share/zoneinfo/America"; printf 'tz\n' > "$T/n/usr/share/zoneinfo/America/New_York"
rm "$T/n/etc/hostname"
printf 'changed\n' > "$T/n/srv/a b/c d"
pack n
allow "# a glob covers added, changed and removed paths" "path etc/added" "path usr/share/zoneinfo/*" "path etc/host*" "path srv/a b/*"
run base n
check "path: all covered, rc 0" [ $rc -eq 0 ]
check "path: nothing printed" [ -z "$out" ]
allow "path usr/share/zoneinfo/*"
run base n
check "path: the rest is still reported" has "added etc/added"
check "path: the covered ones are not" not hasre 'zoneinfo'

# ------------------------------------------------------------------------ pkg NAME
t pkg
mk n
cp "$T/db.zstd" "$T/n/lib/apk/db/installed"
mkdir -p "$T/n/usr/lib"
printf 'z\n' > "$T/n/usr/bin/zstd"; printf 'l\n' > "$T/n/usr/lib/libzstd.so"
printf 'stray\n' > "$T/n/usr/bin/stray"
pack n
allow "# the db is allowed to change" "path lib/apk/db/*" "pkg zstd"
run base n
check "pkg: rc 1 (the stray file)" [ $rc -eq 1 ]
check "pkg: the stray file is reported" has "added usr/bin/stray"
check "pkg: the package's files are not" [ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]
check "pkg: its directory is covered" not hasre 'usr/lib$'
# a package OLD already has excuses nothing
allow "# busybox is in OLD" "path lib/apk/db/*" "pkg busybox"
mk m; printf 'x\n' > "$T/m/usr/bin/busybox2"
printf 'P:busybox\nV:1\nF:usr/bin\nR:busybox\nR:busybox2\n\n' > "$T/m/lib/apk/db/installed"
pack m
run base m
check "pkg: a package OLD has excuses nothing" has "added usr/bin/busybox2"
# a pkg is no excuse for a change
allow "path lib/apk/db/*" "pkg zstd"
mk m; cp "$T/db.zstd" "$T/m/lib/apk/db/installed"; printf 'z\n' > "$T/m/usr/bin/zstd"; printf 'other\n' > "$T/m/usr/bin/busybox"
mkdir -p "$T/m/usr/lib"; printf 'l\n' > "$T/m/usr/lib/libzstd.so"
pack m
run base m
check "pkg: a changed path is reported" hasre '^changed usr/bin/busybox '
check "pkg: only that one" [ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]

# ------------------------------------------------------------------------ active PATH
t active
mk n
printf '  # other comment\nkey=1\n\n\n  other=2   \n' > "$T/n/etc/conf.d/x"
pack n
allow "# comments and blanks do not count" "active etc/conf.d/x"
run base n
check "active: comments, blanks and spacing are free, rc 0" [ $rc -eq 0 ]
printf 'other=2\nkey=1\n' > "$T/n/etc/conf.d/x"
pack n
run base n
check "active: another order is reported" [ $rc -eq 1 ]
check "active: with the diff" hasre '^changed etc/conf.d/x (content'
printf '# c\nkey=1\nother=3\n' > "$T/n/etc/conf.d/x"
pack n
run base n
check "active: another value is reported" hasre '^changed etc/conf.d/x (content'
# the mode still counts
mk n; chmod 600 "$T/n/etc/conf.d/x"
pack n
run base n
check "active: a mode change is reported" [ $rc -eq 1 ]
check "active: as a mode change" has "changed etc/conf.d/x (mode 644 -> 600;)"
mk n; chown 1:1 "$T/n/etc/conf.d/x"
pack n
run base n
check "active: an owner change is reported" has "changed etc/conf.d/x (owner 0:0 -> 1:1;)"
mk n; rm "$T/n/etc/conf.d/x"; ln -s hostname "$T/n/etc/conf.d/x"
pack n
run base n
check "active: a type change is reported" hasre '^changed etc/conf.d/x (type regular file -> symbolic link'
mk n; rm "$T/n/etc/conf.d/x"
pack n
run base n
check "active: a removal is reported" has "removed etc/conf.d/x"

# ------------------------------------------------------------------------ lines PATH
t lines
mk n
printf 'c\na\nb\na\n' > "$T/n/etc/crontab"
pack n
allow "# a sorted set" "lines etc/crontab"
run base n
check "lines: another order and a repeat are free, rc 0" [ $rc -eq 0 ]
printf 'c\na\nd\n' > "$T/n/etc/crontab"
pack n
run base n
check "lines: another set is reported" hasre '^changed etc/crontab (content'

# ------------------------------------------------------------------------ union OLDPATH NEWPATH...
t union
mk n
printf 'options zfs a=1\n' > "$T/n/etc/modprobe.d/toweros.conf"
printf '# site\noptions kvm b=2\n' > "$T/n/etc/modprobe.d/site.conf"
chmod 644 "$T/n/etc/modprobe.d/site.conf"
pack n
allow "# the file split in two" "union etc/modprobe.d/toweros.conf etc/modprobe.d/toweros.conf etc/modprobe.d/site.conf"
run base n
check "union: the split file is covered, rc 0" [ $rc -eq 0 ]
check "union: nothing printed" [ -z "$out" ]
printf 'options kvm b=3\n' > "$T/n/etc/modprobe.d/site.conf"
pack n
run base n
check "union: a changed line is reported" [ $rc -eq 1 ]
check "union: on the old path" hasre '^changed etc/modprobe.d/toweros.conf (content'
check "union: and the added part is not covered" has "added etc/modprobe.d/site.conf"
printf 'options kvm b=2\noptions extra c=1\n' > "$T/n/etc/modprobe.d/site.conf"
pack n
run base n
check "union: an extra line is reported" hasre '^changed etc/modprobe.d/toweros.conf (content'
printf 'options kvm b=2\n' > "$T/n/etc/modprobe.d/site.conf"
chmod 600 "$T/n/etc/modprobe.d/toweros.conf"
pack n
run base n
check "union: the old path's mode still counts" has "changed etc/modprobe.d/toweros.conf (mode 644 -> 600;)"

# ------------------------------------------------------------------------ except PATH ERE
t except
mk n
printf '# build 2\nrev 2\nkeep\n# pkg a 2\n' > "$T/n/etc/manifest"
pack n
allow "# the build id, the revision and the pkg lines" "except etc/manifest ^(# build|rev |# pkg )"
run base n
check "except: the dropped lines are free, rc 0" [ $rc -eq 0 ]
printf '# build 2\nrev 2\nkeep too\n# pkg a 2\n' > "$T/n/etc/manifest"
pack n
run base n
check "except: another line is reported" hasre '^changed etc/manifest (content'
printf '# build 2\nrev 2\n# pkg a 2\nkeep\nz\n' > "$T/n/etc/manifest"
pack n
run base n
check "except: an extra line is reported" hasre '^changed etc/manifest (content'
mk n; chmod 600 "$T/n/etc/manifest"
pack n
run base n
check "except: a mode change is reported" has "changed etc/manifest (mode 644 -> 600;)"
# an ERE that holds a space and a # is the rest of the line
allow "except etc/manifest ^# pkg a "
mk n; printf '# build 1\nrev 1\nkeep\n' > "$T/n/etc/manifest"
pack n
run base n
check "except: the ERE is the rest of the line" [ $rc -eq 0 ]

# ------------------------------------------------------------------------ hostile archives
t hostile
allow "# nothing"
ent '../evil' 33188 'x' > "$T/e1"
craft h1 "$T/e1"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/h1.zst" "$T/base.zst" "$T/allow" 2> "$T/err"); rc=$?
check "dotdot: rc 2" [ $rc -eq 2 ]
check "dotdot: says so" grep -q 'absolute or \.\. name' "$T/err"
check "dotdot: nothing written beside the scratch dir" [ ! -e "$T/tmp/evil" ]
check "dotdot: nothing written two levels up" [ ! -e "$T/evil" ]
check "dotdot: scratch removed" clean
ent 'etc/../../evil2' 33188 'x' > "$T/e1"
craft h1 "$T/e1"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/base.zst" "$T/h1.zst" "$T/allow" 2> "$T/err"); rc=$?
check "dotdot inside: rc 2 on the NEW archive too" [ $rc -eq 2 ]
rm -rf "$T/outside"; mkdir "$T/outside"
{ ent 'a' 41471 "$T/outside"; ent 'a/f' 33188 'pwn'; } > "$T/e1"
craft h2 "$T/e1"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/h2.zst" "$T/base.zst" "$T/allow" 2> "$T/err"); rc=$?
check "link: rc 2" [ $rc -eq 2 ]
check "link: says so" grep -q 'below a link' "$T/err"
check "link: nothing written outside" [ -z "$(ls "$T/outside")" ]
check "link: scratch removed" clean
ent "$T/abs-evil" 33188 'x' > "$T/e1"
craft h3 "$T/e1"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/h3.zst" "$T/base.zst" "$T/allow" 2> "$T/err"); rc=$?
check "absolute: rc 2 (BusyBox cpio -t strips the /, the raw header name is read)" [ $rc -eq 2 ]
check "absolute: says so" grep -q 'absolute or \.\. name' "$T/err"
check "absolute: nothing written at the absolute path" [ ! -e "$T/abs-evil" ]
check "absolute: scratch removed" clean
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/base.zst" "$T/h3.zst" "$T/allow" 2> "$T/err"); rc=$?
check "absolute: refused on the NEW archive too" [ $rc -eq 2 ]

# ------------------------------------------------------------------------ a path with a space under active and lines
t spaces
mk n; printf 'two\n' > "$T/n/srv/a b/c d"
pack n
allow "# a space in the path" "active srv/a b/c d"
run base n
check "active space: a content change is reported" [ $rc -eq 1 ]
check "active space: as a content change" hasre '^changed srv/a b/c d (content differs'
allow "# a space in the path" "lines srv/a b/c d"
run base n
check "lines space: a content change is reported" hasre '^changed srv/a b/c d (content differs'
mk n; printf '# c\none\n' > "$T/n/srv/a b/c d"
pack n
allow "active srv/a b/c d"
run base n
check "active space: a comment-only change is free" [ $rc -eq 0 ]

# ------------------------------------------------------------------------ an ERE that is no ERE
t badere
allow "# broken" "except etc/manifest ^("
run base base
check "except: an invalid ERE is refused, rc 2" [ $rc -eq 2 ]
check "except: names the line" grep -q 'allow:2: except: not a valid ERE' "$T/err"

# ------------------------------------------------------------------------ device nodes
t devices
mk d1; mknod "$T/d1/dev-null" c 1 3
pack d1
mk d2; mknod "$T/d2/dev-null" c 1 3
pack d2
mk d3; mknod "$T/d3/dev-null" c 1 5
pack d3
allow "# nothing"
run d1 d2
check "devices: the same node is the same, rc 0" [ $rc -eq 0 ]
run d1 d3
check "devices: another minor is reported" [ $rc -eq 1 ]
check "devices: as a content change" hasre '^changed dev-null (content 1:3 -> 1:5'

# ------------------------------------------------------------------------ --strict: the archives, entry by entry (R191)
t strict
# srun OLD NEW: run with --strict
srun() { out=$(TMPDIR="$T/tmp" sh "$TOOL" --strict "$T/$1.zst" "$T/$2.zst" "$T/allow" 2> "$T/err"); rc=$?; }
allow "# nothing"
cp "$T/base.zst" "$T/again.zst"
srun base again
check "strict: the same archive passes, rc 0" [ $rc -eq 0 ]
check "strict: prints nothing" [ -z "$out" ]
# a copy of the tree: the same files, modes, owners and mtimes (cp -a), other inode numbers
mk s1
pack s1
run base s1
check "strict: without it, other inodes are no difference" [ $rc -eq 0 ]
srun base s1
check "strict: with it, they fail, rc 1" [ $rc -eq 1 ]
check "strict: each entry says its field" hasre '^entry etc/hostname (ino [0-9]* -> [0-9]*;)$'
check "strict: scratch removed" clean
# an mtime alone, in the same tree
cp -a "$T/base" "$T/s2"
pack s2
srun s2 s2
check "strict: a tree against itself, rc 0" [ $rc -eq 0 ]
cp "$T/s2.zst" "$T/s2a.zst"
touch -d @1700000000 "$T/s2/etc/crontab"
pack s2
run s2a s2
check "strict: without it, an mtime is no difference" [ $rc -eq 0 ]
srun s2a s2
check "strict: with it, it fails, rc 1" [ $rc -eq 1 ]
check "strict: naming the entry and both mtimes" hasre '^entry etc/crontab (mtime [0-9]* -> 1700000000;)$'
check "strict: and nothing else" [ "$(printf '%s\n' "$out" | wc -l)" = 1 ]
# a path the allow file names is the tree comparison's: its header and data are not held
printf 'rev 2\n' >> "$T/s2/etc/manifest"
touch -d @1700000000 "$T/s2/etc/manifest"
pack s2
allow "# the rev line" 'except etc/manifest ^rev' 'path etc/crontab'
srun s2a s2
check "strict: a named path's header is not held, rc 0" [ $rc -eq 0 ]
# the order: the same entries, two of them swapped
(cd "$T/s2" && find . -mindepth 1 | sort | sed '2{h;d};3{G}' | cpio -o -H newc 2> /dev/null) |
	zstd -q -19 -f -o "$T/s3.zst"
allow "# nothing"
run s2 s3
check "strict: without it, the order is no difference" [ $rc -eq 0 ]
srun s2 s3
check "strict: with it, it fails, rc 1" [ $rc -eq 1 ]
check "strict: at the first place it differs" hasre '^order 2 ('
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/s2.zst" --strict "$T/s3.zst" "$T/allow" 2> "$T/err"); rc=$?
check "strict: usage: --strict comes first, rc 2" [ $rc -eq 2 ]

# ------------------------------------------------------------------------ DIR/* covers DIR's coming and going, not its change
t dirglob
mk n; chmod 700 "$T/n/srv"
mkdir -p "$T/n/opt/x"
pack n
allow "# a glob" "path srv/*" "path opt/*"
run base n
check "dirglob: a mode change of DIR is reported" has "changed srv (mode 755 -> 700;)"
check "dirglob: a DIR added with its files is covered" not hasre 'opt'
mk n; chown 1:1 "$T/n/srv"
pack n
run base n
check "dirglob: an owner change of DIR is reported" has "changed srv (owner 0:0 -> 1:1;)"
mk n; rm -r "${T:?}/n/srv"
pack n
allow "path srv/*"
run base n
check "dirglob: a DIR removed with its files is covered" [ $rc -eq 0 ]
printf 'not zstd\n' > "$T/junk.zst"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$T/junk.zst" "$T/base.zst" "$T/allow" 2> "$T/err"); rc=$?
check "junk: rc 2" [ $rc -eq 2 ]
check "junk: scratch removed" clean

# ------------------------------------------------------------------------ a mixture of every kind of entry, as reported
# (what the shell original printed for the same trees while it existed, the diff's file-name header apart)
t mixture
mk n
printf 'key=1\n  other=3 \n' > "$T/n/etc/conf.d/x"
printf '# build 2\nrev 1\nkeep\nextra\n' > "$T/n/etc/manifest"
printf 'two\n' > "$T/n/srv/a b/c d"
printf 'new\n' > "$T/n/etc/added"
rm "$T/n/etc/hostname"
rm "$T/n/usr/bin/sh"; ln -s other "$T/n/usr/bin/sh"
chmod 600 "$T/n/etc/crontab"
pack n
allow "# a mixture" "active etc/conf.d/x" "except etc/manifest ^# build" "lines srv/a b/c d" "path etc/ad*"
run base n
hdrless() { printf '%s\n' "$1" | grep -v '^    \(---\|+++\) '; }
want='changed etc/conf.d/x (content differs;)
    @@ -1,2 +1,2 @@
     key=1
    -other=2
    +other=3
changed etc/crontab (mode 644 -> 600;)
removed etc/hostname
changed etc/manifest (content differs;)
    @@ -1,3 +1,3 @@
     rev 1
     keep
    -# pkg a 1
    +extra
changed srv/a b/c d (content differs;)
    @@ -1 +1 @@
    -one
    +two
changed usr/bin/sh (content busybox -> other;)'
check "mixture: exit code 1, it reports something" [ $rc -eq 1 ]
check "mixture: the report (the diff's file-name header apart)" [ "$(hdrless "$out")" = "$want" ]

# ------------------------------------------------------------------------ hostile archives BusyBox reads differently
t differential
command -v python3 > /dev/null 2>&1 || { echo "$SUITE: SKIP: no python3 here"; finish; }
mkdir -p "$T/h"
python3 "$ROOT/tests/fixtures/compare-roots/hostile.py" "$T/h"
for f in "$T"/h/*.cpio; do zstd -q -f "$f" -o "${f%.cpio}.zst"; done
hz() { printf '%s' "$T/h/$1.zst"; }
# refuse NAME [WHY]: NAME as OLD and as NEW: rc 2, nothing unpacked or written outside, the scratch dirs gone
refuse() {
	allow "# nothing"
	out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz "$1")" "$(hz base)" "$T/allow" 2> "$T/err"); rc=$?
	check "$1: rc 2 as OLD" [ $rc -eq 2 ]
	check "$1: nothing printed" [ -z "$out" ]
	check "$1: no traceback" not grep -q Traceback "$T/err"
	check "$1: scratch removed, nothing written beside it" clean
	rm -rf "${T:?}/tmp/"* "${T:?}"/tmp/.[!.]*
	out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz base)" "$(hz "$1")" "$T/allow" 2> "$T/err"); rc=$?
	check "$1: rc 2 as NEW" [ $rc -eq 2 ]
	check "$1: scratch removed" clean
	rm -rf "${T:?}/tmp/"* "${T:?}"/tmp/.[!.]*
	[ -z "${2:-}" ] || check "$1: says why" grep -q -- "$2" "$T/err"
}
refuse mask_name
refuse dir_data
refuse mask_link
for x in space plus under minus x; do refuse "hex_$x" "not a cpio archive"; done
refuse hugename
refuse nul_in_name
refuse after_trailer "after its trailer"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz zero_padded)" "$(hz zero_padded)" "$T/allow" 2> "$T/err"); rc=$?
check "trailer: zero padding after it is fine, rc 0" [ $rc -eq 0 ]
# hard links (BusyBox -t prints fewer names than the archive holds) are no disagreement
allow "# nothing"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz base)" "$(hz hardlink)" "$T/allow" 2> "$T/err"); rc=$?
check "hardlink: compared, rc 1" [ $rc -eq 1 ]
check "hardlink: both names are there" has "added etc/b"
check "hardlink: and the empty-sized one" has "added etc/a"
# the backstop predicts what `cpio -t` leaves out, an empty-sized name of nlink 2; one of nlink 1 is printed, so
# leaving that out is a disagreement (backstop NLINK: etc/a's in the parser's entries)
backstop() {
	PYTHONPATH=${TOOL%/*} PYTHONDONTWRITEBYTECODE=1 python3 -c '
import sys
from towerdev import compare_roots as cr
try:
    cr.backstop("a", sys.argv[1], [(b"etc", 0o40755, 1, 0), (b"etc/a", 0o100644, int(sys.argv[2]), 0),
                                   (b"etc/b", 0o100644, 2, 2)])
except cr.Refused as e:
    sys.exit(str(e))' "$T/h/hardlink.cpio" "$1" 2> "$T/err"
}
check "hardlink: the backstop predicts the name cpio -t leaves out" backstop 2
check "hardlink: ...and refuses one of nlink 1 left out" not backstop 1
check "hardlink: ...as a disagreement" grep -q 'read different names' "$T/err"
# duplicate names compare the wrong copy under cpio -idm
for d in eq older link spelt; do
	out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz dup_old)" "$(hz "dup_$d")" "$T/allow" 2> "$T/err"); rc=$?
	check "dup_$d: rc 2" [ $rc -eq 2 ]
	check "dup_$d: names the path" grep -q 'etc/x' "$T/err"
	check "dup_$d: scratch removed" clean
	rm -rf "${T:?}/tmp/"*
done
# a TMPDIR that does not exist is a refusal, not a traceback
out=$(TMPDIR="$T/nonexistent" sh "$TOOL" "$(hz base)" "$(hz base)" "$T/allow" 2> "$T/err"); rc=$?
check "TMPDIR missing: rc 2" [ $rc -eq 2 ]
check "TMPDIR missing: no traceback" not grep -q Traceback "$T/err"
# path GLOB with a POSIX class: [[:digit:]] is a digit, not the set `[:digit` followed by `]`
allow "# a class" 'path opt/[[:digit:]]'
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz glob_old)" "$(hz glob_5)" "$T/allow" 2> "$T/err"); rc=$?
check "glob class: opt/5 is covered by [[:digit:]]" [ $rc -eq 0 ]
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz glob_old)" "$(hz glob_dbr)" "$T/allow" 2> "$T/err"); rc=$?
check "glob class: opt/d] is not" [ $rc -eq 1 ]
check "glob class: reported" has "added opt/d]"
allow "path opt/[[:nosuch:]]"
out=$(TMPDIR="$T/tmp" sh "$TOOL" "$(hz base)" "$(hz base)" "$T/allow" 2> "$T/err"); rc=$?
check "glob class: an unknown class is refused, rc 2" [ $rc -eq 2 ]

finish
