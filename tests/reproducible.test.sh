#!/bin/sh
# tests/reproducible.test.sh: what makes two builds of one commit from one set of inputs the same bytes (design §2.5
# steps 9 and 14), build/common.sh's root_cpio (the base's cpio: mtimes clamped to the commit's time, names in byte
# order, inodes renumbered, the file system's device number zeroed, a device node's own kept) and builddate_epoch (the
# modloop's epoch: the later builddate of the kernel's and zfs's apks).
# Runs as root in toweros-builder (BT reproducible), whose BusyBox cpio and tar the build uses; python3 reads the
# archive's headers.
# shellcheck shell=sh disable=SC1091
. "$(dirname "$0")/harness.sh"
require "run it in toweros-builder: BT reproducible" cpio zstd python3 gzip
require_root "the fixture trees carry owners"

EPOCH=1790000000 # 2026-09-21T14:13:20Z, the commit's time
OLD=1700000000   # a package's own mtime, before it
# hdr CPIO: one "name mode uid gid nlink mtime size ino devmajor devminor rdevmajor rdevminor" line per newc entry,
# the trailer included
hdr() {
	python3 - "$1" << 'PY'
import sys
data = open(sys.argv[1], "rb").read()
i = 0
while i < len(data):
    h = data[i:i + 110]
    f = [int(h[6 + 8 * k:14 + 8 * k], 16) for k in range(13)]
    ino, mode, uid, gid, nlink, mtime, size, dmaj, dmin, rmaj, rmin, nsize, _ = f
    name = data[i + 110:i + 110 + nsize - 1].decode()
    print(name, oct(mode), uid, gid, nlink, mtime, size, ino, dmaj, dmin, rmaj, rmin)
    i += 110 + nsize
    i += -i % 4
    i += size + -size % 4
    if name == "TRAILER!!!":
        break
PY
}
field() { awk -v n="$1" -v k="$2" '$1 == n { print $k }' "$3"; }
# tree DIR: a staging root as the build leaves it: files, dirs and a link written now, one file and its dir with a
# package's older mtime, a file of three hard links, owners and a set-id mode, and device nodes as the base's dev/
# has them (apk's --initdb makes them; a host's layer build chroots into the base and uses its dev/null), one
# deeper
tree() {
	rm -rf "$1"
	mkdir -p "$1/etc/nodes" "$1/usr/bin" "$1/usr/share/zoneinfo/Area" "$1/var/lib/chrony" "$1/old" "$1/dev"
	mknod -m 0666 "$1/dev/null" c 1 3
	mknod -m 0600 "$1/dev/console" c 5 1
	mknod -m 0644 "$1/etc/nodes/zero" c 1 5
	echo hostname > "$1/etc/hostname"
	echo tool > "$1/usr/bin/tool"
	ln -s tool "$1/usr/bin/alias"
	echo zone > "$1/usr/share/zoneinfo/Area/One"
	ln "$1/usr/share/zoneinfo/Area/One" "$1/usr/share/zoneinfo/Area/Two"
	ln "$1/usr/share/zoneinfo/Area/One" "$1/usr/share/zoneinfo/Solo"
	chown 101:102 "$1/var/lib/chrony"
	chmod 4710 "$1/usr/bin/tool"
	echo pkg > "$1/old/pkg"
	touch -d "@$OLD" "$1/old/pkg" "$1/old"
}
pack() { (. "$ROOT/build/common.sh" && root_cpio "$1" "$EPOCH" "$2") > "$T/out" 2>&1; }

t root-cpio-same-bytes
tree "$T/a"
# the same tree again, later, elsewhere: other inode numbers, another file system (tmpfs), later mtimes
mkdir -p /dev/shm/rt.$$
tree "/dev/shm/rt.$$/b"
touch -d '@1800000000' "/dev/shm/rt.$$/b/etc/hostname"
check "root_cpio: rc 0" pack "$T/a" "$T/a.cpio"
check "the second tree packs" pack "/dev/shm/rt.$$/b" "$T/b.cpio"
check "the two trees give the same bytes" cmp -s "$T/a.cpio" "$T/b.cpio"
rm -rf "/dev/shm/rt.$$"

t root-cpio-headers
tree "$T/a"
pack "$T/a" "$T/a.cpio"
hdr "$T/a.cpio" > "$T/h"
check "a file written now gets the commit's time" eq "$(field etc/hostname 6 "$T/h")" "$EPOCH"
check "so does a dir" eq "$(field usr/bin 6 "$T/h")" "$EPOCH"
check "and a link" eq "$(field usr/bin/alias 6 "$T/h")" "$EPOCH"
check "and the root" eq "$(field . 6 "$T/h")" "$EPOCH"
check "a package's older mtime is kept (a file)" eq "$(field old/pkg 6 "$T/h")" "$OLD"
check "and its dir's" eq "$(field old 6 "$T/h")" "$OLD"
check "no mtime after the commit's" [ -z "$(awk -v e="$EPOCH" '$6 > e' "$T/h")" ]
check "inode numbers are the archive's own, from 1 (no file system's)" \
	eq "$(awk '$1 != "TRAILER!!!" { print $8 }' "$T/h" | sort -n | uniq | head -n 1)" 1
check "no file system's device number" [ -z "$(awk '$9 != 0 || $10 != 0' "$T/h")" ]
check "a device node keeps its own: dev/null 1 3" eq "$(field dev/null 11 "$T/h") $(field dev/null 12 "$T/h")" "1 3"
check "dev/console 5 1" eq "$(field dev/console 11 "$T/h") $(field dev/console 12 "$T/h")" "5 1"
check "etc/nodes/zero 1 5" eq "$(field etc/nodes/zero 11 "$T/h") $(field etc/nodes/zero 12 "$T/h")" "1 5"
check "and its mode" eq "$(field dev/console 2 "$T/h")" 0o20600
check "the clamp holds for it too" eq "$(field dev/null 6 "$T/h")" "$EPOCH"
check "nothing else has one" [ -z "$(awk '$1 !~ /^(dev\/(null|console)|etc\/nodes\/zero)$/ && ($11 != 0 || $12 != 0)' "$T/h")" ]
check "owners kept" eq "$(field var/lib/chrony 3 "$T/h"):$(field var/lib/chrony 4 "$T/h")" 101:102
check "the set-id mode kept" eq "$(field usr/bin/tool 2 "$T/h")" 0o104710
check "the device nodes and their dirs first, then the names in byte order, the hard links last" \
	eq "$(awk '{ print $1 }' "$T/h" | tr '\n' ' ')" \
	". dev dev/console dev/null etc etc/nodes etc/nodes/zero etc/hostname old old/pkg usr usr/bin usr/bin/alias usr/bin/tool usr/share usr/share/zoneinfo usr/share/zoneinfo/Area var var/lib var/lib/chrony usr/share/zoneinfo/Solo usr/share/zoneinfo/Area/Two usr/share/zoneinfo/Area/One TRAILER!!! "
check "the three hard links share one inode number" \
	eq "$(awk '$1 ~ /zoneinfo\/(Solo|Area\/One|Area\/Two)$/ { print $8 }' "$T/h" | uniq | wc -l)" 1
mkdir "$T/u"
(cd "$T/u" && cpio -idm < "$T/a.cpio" 2> /dev/null)
check "unpacked, they are one file of three links again" \
	eq "$(stat -c '%i %h' "$T/u/usr/share/zoneinfo/Solo")" "$(stat -c '%i %h' "$T/u/usr/share/zoneinfo/Area/One")"
check "with its content" eq "$(cat "$T/u/usr/share/zoneinfo/Area/Two")" zone
check "dev/null unpacks as the null device" eq "$(stat -c '%F %t %T %a' "$T/u/dev/null")" "character special file 1 3 666"
check "and can be written to (a device of number 0:0 gives ENXIO)" sh -c "[ -c '$T/u/dev/null' ] && echo x > '$T/u/dev/null'"
check "dev/console as the console" eq "$(stat -c '%F %t %T %a' "$T/u/dev/console")" "character special file 5 1 600"

t root-cpio-bad
check "a root that is not there fails" not pack "$T/none" "$T/x.cpio"
tree "$T/a"
ln "$T/a/dev/null" "$T/a/dev/null2"
check "a device node of two links is refused (BusyBox would write it last, out of place)" not pack "$T/a" "$T/x.cpio"
check "naming it" grep -q 'dev/null' "$T/out"

# apk OUT [PKGINFO-LINE…]: an apk's gzipped tar with a .PKGINFO of its name and those lines; rd APK: its .PKGINFO, as
# image.sh's pkginfo reads it
apk() {
	_o=$1 _n=${1##*/}
	shift
	rm -rf "$T/p" && mkdir -p "$T/p"
	printf '%s\n' "pkgname = ${_n%.apk}" "$@" > "$T/p/.PKGINFO"
	(cd "$T/p" && tar -czf "$_o" .PKGINFO)
}
rd() { tar -xzOf "$1" .PKGINFO 2> /dev/null; }
epoch() { (. "$ROOT/build/common.sh" && builddate_epoch rd "$@") 2> "$T/err"; }

t builddate-epoch
apk "$T/linux-lts.apk" 'pkgver = 6.18.57-r0' 'builddate = 1796667251'
apk "$T/zfs-lts.apk" 'builddate = 1796660000' 'depend = linux-lts=6.18.57-r0'
check "the later builddate of the two" eq "$(epoch "$T/linux-lts.apk" "$T/zfs-lts.apk")" 1796667251
check "in either order" eq "$(epoch "$T/zfs-lts.apk" "$T/linux-lts.apk")" 1796667251
apk "$T/zfs-lts.apk" 'builddate = 1796670000'
check "the zfs one when it is the later" eq "$(epoch "$T/linux-lts.apk" "$T/zfs-lts.apk")" 1796670000
apk "$T/zfs-lts.apk" 'pkgver = 2.4.1-r0'
check "one without a builddate: rc 1, though the other has one" not epoch "$T/linux-lts.apk" "$T/zfs-lts.apk"
check "nothing printed" eq "$(epoch "$T/linux-lts.apk" "$T/zfs-lts.apk")" ""
check "the apk named" eq "$(cat "$T/err")" 'no single numeric builddate in the .PKGINFO of zfs-lts.apk'
apk "$T/zfs-lts.apk" 'builddate = 17966x0000'
check "a builddate that is not a number: rc 1" not epoch "$T/linux-lts.apk" "$T/zfs-lts.apk"
apk "$T/zfs-lts.apk" 'builddate = 1796660000' 'builddate = 1796670000'
check "two builddates: rc 1" not epoch "$T/linux-lts.apk" "$T/zfs-lts.apk"
printf 'not an apk\n' > "$T/bad.apk"
check "an apk that does not read: rc 1" not epoch "$T/linux-lts.apk" "$T/bad.apk"
check "named" eq "$(cat "$T/err")" 'no single numeric builddate in the .PKGINFO of bad.apk'
check "no apk named: rc 1, nothing printed" not epoch
check "said" eq "$(cat "$T/err")" 'builddate_epoch: no apk named'

finish
