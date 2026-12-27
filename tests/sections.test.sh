#!/bin/sh
# tests/sections.test.sh: the built-in section renderers (R171), rootfs/usr/lib/toweros/sections.sh. The sections of
# tests/fixtures/sites/full/ (a made-up site with every section) rendered over the base's crontab and sshd_config give
# exactly the files written out here, as literals; a small DHCP site shows what a site without the optional sections
# differs in. Runs as root (the renderers chown to 0:0):
#   docker run --rm --network none -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh sections
# shellcheck shell=sh disable=SC2016
. "$(dirname "$0")/harness.sh"
require_root "the renderers chown to 0:0; run it in the rt image"

TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
. "$ROOT/rootfs/usr/lib/toweros/site.sh"
. "$ROOT/rootfs/usr/lib/toweros/sections.sh"

R=$ROOT/rootfs
TAB=$(printf '\t')

active() {
	[ -f "$1" ] || { echo "MISSING $1"; return; }
	awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); gsub(/[ \t]+/, " ") } /^#/ || $0 == "" { next } { print }' "$1"
}
exactly() { # exactly FILE: the active lines of FILE equal stdin's
	_want=$(awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); gsub(/[ \t]+/, " ") } /^#/ || $0 == "" { next } { print }')
	_got=$(active "$1")
	[ "$_got" = "$_want" ] && return 0
	printf -- '--- want %s\n%s\n--- got\n%s\n' "${1#"$T"/}" "$_want" "$_got"
	return 1
}
mode() { stat -c '%a %u:%g' "$1"; }

# mkroot DIR: the base files the edits touch (the generic base's own crontab and sshd_config)
mkroot() {
	mkdir -p "$1/etc/crontabs" "$1/etc/ssh" "$1/usr/share/zoneinfo/America"
	cat "$R/etc/crontabs/root" > "$1/etc/crontabs/root"
	chmod 0600 "$1/etc/crontabs/root"
	cat "$R/etc/ssh/sshd_config" > "$1/etc/ssh/sshd_config"
	chmod 0640 "$1/etc/ssh/sshd_config"
	echo utc > "$1/usr/share/zoneinfo/UTC"
	echo saopaulo > "$1/usr/share/zoneinfo/America/Sao_Paulo"
}

# ------------------------------------------------------------------------------------------- the full site
t full
FULL=$ROOT/tests/fixtures/sites/full/system.conf
# root's keys: the full site's [user root] key values, one per line
awk -f "$TW_SYSCONF_AWK" "$FULL" |
	awk -F '\t' '$1 == "user" && $2 == "root" && $3 == "key" { print $4 }' > "$T/keys"
check 'fixture: the full site has five root keys' eq "$(wc -l < "$T/keys" | tr -d ' ')" 5
cp "$FULL" "$T/full.conf"
sc_parse "$T/full.conf" > "$T/full.recs"
mkroot "$T/r"
mkroot "$T/base"
render_sections "$T/full.recs" "$T/r"
check 'render_sections rc 0' [ $? -eq 0 ]
check 'host_addr' eq "$(host_addr "$T/full.recs")" 198.51.100.10
check 'host_iface = the bridge' eq "$(host_iface "$T/full.recs")" br0
check 'etc/hostname' exactly "$T/r/etc/hostname" <<'EOF2'
hv1
EOF2
printf '127.0.0.1\tlocalhost\n198.51.100.10\thv1\n' > "$T/want-hosts"
check 'etc/hosts = the two lines, byte for byte' cmp -s "$T/r/etc/hosts" "$T/want-hosts"
check 'etc/hosts has a tab' grep -q "^198.51.100.10${TAB}hv1$" "$T/r/etc/hosts"
check 'etc/resolv.conf: the two dns' exactly "$T/r/etc/resolv.conf" <<'EOF2'
nameserver 203.0.113.53
nameserver 203.0.113.54
EOF2
check 'etc/network/interfaces (7 lines)' exactly "$T/r/etc/network/interfaces" <<'EOF2'
auto lo
iface lo inet loopback
auto br0
iface br0 inet static
bridge-ports lan0
address 198.51.100.10/24
gateway 198.51.100.1
EOF2
check 'interfaces has 7 active lines' eq "$(active "$T/r/etc/network/interfaces" | wc -l | tr -d ' ')" 7
check 'udev rules (2 lines)' exactly "$T/r/etc/udev/rules.d/70-toweros-net.rules" <<'EOF2'
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="02:00:00:00:00:10", NAME="lan0"
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="02:00:00:00:00:11", NAME="lan1"
EOF2
check 'modprobe.d/site.conf' exactly "$T/r/etc/modprobe.d/site.conf" <<'EOF2'
options vfio-pci ids=1af4:10f0,1af4:10f1
blacklist nouveau
blacklist snd_hda_intel
blacklist btusb
EOF2
check 'modprobe.d/zfs.conf' exactly "$T/r/etc/modprobe.d/zfs.conf" <<'EOF2'
options zfs zfs_arc_max=4294967296 zfs_arc_min=536870912 zfs_txg_timeout=5
EOF2
check 'etc/toweros/host.conf = the four lines bless reads' exactly "$T/r/etc/toweros/host.conf" <<'EOF2'
HOST_IP4="198.51.100.10/24"
HOST_GW4="198.51.100.1"
VFIO_BDFS="0000:03:00.0 0000:03:00.1"
HOST_USB_BDF="0000:04:00.0"
EOF2
check 'host.conf names system.conf in its header' sh -c 'sed -n 1,2p "$1" | grep -c "^# .*system.conf" | grep -qx 2' _ "$T/r/etc/toweros/host.conf"
check 'etc/toweros/pools' eq "$(cat "$T/r/etc/toweros/pools")" "nvme${TAB}-
hdd${TAB}-"
check 'etc/toweros-features' eq "$(cat "$T/r/etc/toweros-features")" 'samba=1
nfs=1'
check 'etc/localtime = the UTC file ([host] timezone = UTC), regular' sh -c '[ -f "$1" ] && [ ! -L "$1" ] && [ "$(cat "$1")" = utc ]' _ "$T/r/etc/localtime"
check 'sshd_config (9 lines)' exactly "$T/r/etc/ssh/sshd_config" <<'EOF2'
ListenAddress 198.51.100.10
AllowUsers root
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowTcpForwarding local
Subsystem sftp internal-sftp
AuthorizedKeysFile .ssh/authorized_keys
X11Forwarding no
EOF2
check 'sshd_config keeps the base mode' eq "$(mode "$T/r/etc/ssh/sshd_config")" "$(mode "$T/base/etc/ssh/sshd_config")"
check 'root authorized_keys = the 5 values' cmp -s "$T/r/root/.ssh/authorized_keys" "$T/keys"
check 'authorized_keys 0600 0:0' eq "$(mode "$T/r/root/.ssh/authorized_keys")" '600 0:0'
check 'root/.ssh 0700 0:0' eq "$(mode "$T/r/root/.ssh")" '700 0:0'
{
	cat "$T/base/etc/crontabs/root"
	printf '0\t3\t5\t*\t*\t/usr/sbin/zpool scrub nvme\n0\t3\t19\t*\t*\t/usr/sbin/zpool scrub hdd\n'
} > "$T/want-cron"
check 'crontab = base + the two scrub lines' cmp -s "$T/r/etc/crontabs/root" "$T/want-cron"
check 'the base crontab has no scrub line (the pools are the site config)' not grep -q 'zpool scrub' "$R/etc/crontabs/root"
check 'crontab keeps the base mode' eq "$(mode "$T/r/etc/crontabs/root" | cut -d' ' -f1)" 600
check 'dirs created 0755 0:0' eq "$(mode "$T/r/etc/toweros")" '755 0:0'
check 'own files 0644 0:0' eq "$(mode "$T/r/etc/hosts")" '644 0:0'

t timezone
# a [host] timezone other than UTC: etc/localtime is that zone's file, a regular file
sed 's|^timezone = .*|timezone = America/Sao_Paulo|' "$T/full.conf" > "$T/tz.conf"
sc_parse "$T/tz.conf" > "$T/tz.recs"
mkroot "$T/tz"
render_sections "$T/tz.recs" "$T/tz"
check 'render_sections rc 0' [ $? -eq 0 ]
check 'etc/localtime = the zone'"'"'s file, regular' sh -c '[ -f "$1" ] && [ ! -L "$1" ] && [ "$(cat "$1")" = saopaulo ]' _ "$T/tz/etc/localtime"

t full-own-only
mkdir "$T/e"
render_own "$T/full.recs" "$T/e"
check 'render_own rc 0' [ $? -eq 0 ]
(cd "$T/e" && find . -type f | sort) > "$T/got-paths"
cat > "$T/want-paths" <<'EOF2'
./etc/hostname
./etc/hosts
./etc/modprobe.d/site.conf
./etc/modprobe.d/zfs.conf
./etc/network/interfaces
./etc/resolv.conf
./etc/toweros-features
./etc/toweros/host.conf
./etc/toweros/pools
./etc/udev/rules.d/70-toweros-net.rules
EOF2
check 'render_own writes exactly its ten paths' cmp -s "$T/got-paths" "$T/want-paths" ||
	diff "$T/want-paths" "$T/got-paths"
check 'ten' eq "$(wc -l < "$T/got-paths" | tr -d ' ')" 10

t import-pools
# the pools whose section says import = yes, for import-hdd (R209); etc/toweros/pools keeps its lines, every pool's
printf '%s\n' '[host]' 'name = h' 'ip4 = dhcp' '[pool nvme]' '[pool tank]' 'import = yes' '[pool old]' 'import = no' \
	'[pool bare]' '[pool media.2]' 'vdevs = mirror a b' 'import = yes' > "$T/p.conf"
sc_parse "$T/p.conf" > "$T/p.recs"
mkdir "$T/p"
render_own "$T/p.recs" "$T/p"
check 'rc 0' [ $? -eq 0 ]
check 'etc/toweros/import-pools: those with yes alone' eq "$(cat "$T/p/etc/toweros/import-pools")" 'tank
media.2'
check '...0644 0:0' eq "$(mode "$T/p/etc/toweros/import-pools")" '644 0:0'
check 'etc/toweros/pools: every pool, as ever' eq "$(cat "$T/p/etc/toweros/pools")" "nvme${TAB}-
tank${TAB}-
old${TAB}-
bare${TAB}-
media.2${TAB}mirror a b"

# ------------------------------------------------------------------------------------------- a small DHCP site
t dhcp-site
cat > "$T/h.conf" <<'EOF2'
[host]
name = h
ip4 = dhcp
[nic eth0]
mac = 02:00:00:00:00:01
[bridge br0]
ports = eth0
EOF2
sc_parse "$T/h.conf" > "$T/h.recs"
mkroot "$T/h"
render_sections "$T/h.recs" "$T/h"
check 'rc 0' [ $? -eq 0 ]
check 'host_addr empty for dhcp' eq "$(host_addr "$T/h.recs")" ''
check 'interfaces: dhcp, no address' exactly "$T/h/etc/network/interfaces" <<'EOF2'
auto lo
iface lo inet loopback
auto br0
iface br0 inet dhcp
bridge-ports eth0
EOF2
check 'hosts: 127.0.1.1' eq "$(cat "$T/h/etc/hosts")" "127.0.0.1${TAB}localhost
127.0.1.1${TAB}h"
check 'no resolv.conf' not test -e "$T/h/etc/resolv.conf"
check 'no site.conf, no zfs.conf' not test -e "$T/h/etc/modprobe.d"
check 'no root key: PermitRootLogin no, no AllowUsers, no ListenAddress' eq "$(active "$T/h/etc/ssh/sshd_config" | head -n 1)" 'PermitRootLogin no'
check 'sshd has no AllowUsers or ListenAddress' not grep -q -e '^AllowUsers' -e '^ListenAddress' "$T/h/etc/ssh/sshd_config"
check 'one PermitRootLogin' eq "$(grep -c '^PermitRootLogin' "$T/h/etc/ssh/sshd_config")" 1
check 'no root/.ssh' not test -e "$T/h/root/.ssh"
check 'no timezone: the UTC file' eq "$(cat "$T/h/etc/localtime")" utc
check 'no pools: crontab is the base' cmp -s "$T/h/etc/crontabs/root" "$T/base/etc/crontabs/root"
check 'features all off' eq "$(cat "$T/h/etc/toweros-features")" 'samba=0
nfs=0'
check 'pools file is empty' test ! -s "$T/h/etc/toweros/pools"
check 'no import-pools' not test -e "$T/h/etc/toweros/import-pools"

t nic-only
printf '[host]\nname = n\nip4 = 10.0.0.5/24\ngw4 = 10.0.0.1\n[nic eth0]\nmac = 02:00:00:00:00:01\n' > "$T/n.conf"
sc_parse "$T/n.conf" > "$T/n.recs"
check 'host_iface = the first nic' eq "$(host_iface "$T/n.recs")" eth0
mkdir "$T/n"
render_own "$T/n.recs" "$T/n"
check 'static on the nic, no bridge-ports' exactly "$T/n/etc/network/interfaces" <<'EOF2'
auto lo
iface lo inet loopback
auto eth0
iface eth0 inet static
address 10.0.0.5/24
gateway 10.0.0.1
EOF2

# ------------------------------------------------------------------------------------------- refusals
t refusals
printf '[host]\nname = h\nip4 = dhcp\ntimezone = Mars/Base\n' > "$T/m.conf"
sc_parse "$T/m.conf" > "$T/m.recs"
mkroot "$T/m"
render_sections "$T/m.recs" "$T/m" 2> "$T/err"
check 'unknown timezone: rc 2' eq $? 2
check 'unknown timezone: the message' eq "$(cat "$T/err")" 'sections: [host] timezone: no zoneinfo for Mars/Base'
check 'nothing written' not test -e "$T/m/etc/hostname"
printf '[host]\nname = h\nip4 = dhcp\n[bridge a]\nports = x\n[bridge b]\nports = y\n' > "$T/b.conf"
sc_parse "$T/b.conf" > "$T/b.recs"
mkdir "$T/b"
render_own "$T/b.recs" "$T/b" 2> "$T/err"
check 'two bridges: rc 2' eq $? 2
check 'two bridges: the message' eq "$(cat "$T/err")" 'sections: one [bridge] at most in this release'
check 'two bridges: nothing written' eq "$(find "$T/b" -type f | wc -l | tr -d ' ')" 0
host_iface "$T/b.recs" 2> /dev/null
check 'host_iface refuses two bridges' eq $? 2

finish
