#!/bin/sh
# tests/samba.test.sh: the samba and nfs modules' files. The samba guard (design §3.11: samba_guard in
# modules/samba/render.sh, the build edit of the pinned stock script, R163) + the module's smb.conf and conf.d, and
# the nfs module's files (§3.11b, R149), the templates rendered here with the host values of tests/fixtures/sites/full/
# (a made-up site, R171). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh samba
. "$(dirname "$0")/harness.sh"

SMB=$T/samba.guarded # samba_guard's edit of the script below, as a build edits the package's /etc/init.d/samba
fx_modules "$T/um"
MS=$T/um/samba # its pin is the made-up script's
MN=$ROOT/modules/nfs
CONF=$T/smb.conf # modules/samba/files/etc/samba/smb.conf with the site's {{host.iface}} {{host.addr}}

setup() {
	for s in einfo ewarn eerror ebegin eend ewend checkpath mountpoint rc-service after before need use; do stub "$s"; done
}

# a made-up stand-in for samba-server-openrc's /etc/init.d/samba [E17], with the one line the guard edits
cp "$ROOT/tests/fixtures/samba/init.d-samba" "$T/samba.stock"

# [host] ip4 without its prefix length: the address the templates get as {{host.addr}} (the full fixture site's)
IP4=$(site_val "$ROOT/tests/fixtures/sites/full/system.conf" host - ip4)
IP4=${IP4%/*}
tpl() { sed -e "s|{{host.iface}}|br0|g" -e "s|{{host.addr}}|$IP4|g" "$1"; } # tpl FILE: the site's host values filled in
tpl "$MS/files/etc/samba/smb.conf" > "$CONF"

# ================================================================ samba guard
# guard FILE [PIN]: modules/samba/render.sh's samba_guard (in a subshell: its die exits that)
guard() ( SAMBA_RENDER_LIB=1; . "$MS/render.sh"; samba_guard "$@" )
smb_start_pre() ( RC_SVCNAME=samba; . "$SMB" > /dev/null; start_pre )

t samba-guard-edit
# measured on the script in a built base (samba-server-openrc 4.23.8-r0): this holds the pin to that value; that the
# package still ships it, a build with samba enabled says
check "render.sh's pin is the package's script's" grep -qx \
	'SAMBA_STOCK_SHA256=64383d96f9bb8ad895ba69e76ac61322ac0ff7000b79f3403b3e718476b08601' "$ROOT/modules/samba/render.sh"
cp "$T/samba.stock" "$SMB"
chmod 0755 "$SMB"
ino=$(stat -c %i "$SMB")
guard "$SMB" > "$T/work/out" 2>&1
check 'samba_guard edits the stock script: rc 0' eq $? 0
check '...silently' not test -s "$T/work/out"
check 'the file keeps its inode and mode (apk'"'"'s 0755, 0:0)' eq "$(stat -c '%i %a' "$SMB")" "$ino 755"
check 'no temp file left beside it' not test -e "$SMB.guard"

t samba-guard-refusals
cp "$T/samba.stock" "$T/work/s"
echo '# an upstream change elsewhere' >> "$T/work/s"
guard "$T/work/s" > "$T/work/out" 2>&1
check 'a stock script changed anywhere fails the build (the sha256 pin)' eq $? 1
check '...and says so' grep -q 'samba_guard: .* is not the pinned stock script' "$T/work/out"
check '...nothing edited' not grep -q mountpoint "$T/work/s"
grep -v '^	checkpath --directory "\$piddir"$' "$T/samba.stock" > "$T/work/s"
guard "$T/work/s" "$(sha256sum < "$T/work/s" | cut -d' ' -f1)" > "$T/work/out" 2>&1
check 'no start_pre line to edit: refused (even with its own pin)' eq $? 1
check '...and says so' grep -q 'has 0 start_pre lines' "$T/work/out"
sed '/^	checkpath --directory "\$piddir"$/p' "$T/samba.stock" > "$T/work/s"
guard "$T/work/s" "$(sha256sum < "$T/work/s" | cut -d' ' -f1)" > "$T/work/out" 2>&1
check 'two start_pre lines: refused' eq $? 1
check '...and says so' grep -q 'has 2 start_pre lines' "$T/work/out"
check '...nothing edited' not grep -q mountpoint "$T/work/s"
guard "$T/work/none" > "$T/work/out" 2>&1
check 'no file: refused' eq $? 1
check '...and says so' grep -q "samba_guard: no $T/work/none" "$T/work/out"

t samba-refuses-without-hdd
setup
echo 1 > "$T/stub/mountpoint.rc"
smb_start_pre
check 'start_pre refuses' eq $? 1
check 'asked about the hdd pool, not a share (R151)' called 'mountpoint -q /mnt/hdd'
check 'eerror names the mount' called 'eerror /mnt/hdd not mounted'
check 'piddir still checked first' before 'checkpath --directory /run/samba' 'mountpoint -q /mnt/hdd'

t samba-passes-with-hdd
setup
smb_start_pre
check 'start_pre passes' eq $? 0
check 'piddir checked' called 'checkpath --directory /run/samba'
check 'mountpoint asked' called 'mountpoint -q /mnt/hdd'
check 'no eerror' not called_like '^eerror'

t samba-checkpath-fails
setup
echo 1 > "$T/stub/checkpath.rc"
smb_start_pre
check 'a checkpath failure refuses too' eq $? 1

t samba-diff-is-start_pre-only
setup
diff -u "$T/samba.stock" "$SMB" | sed 1,2d > "$T/work/diff"
check 'the scripts differ' test -s "$T/work/diff"
check 'one hunk, one line changed' eq "$(grep -c '^@@' "$T/work/diff")" 1
check 'the removed line is the stock start_pre body' eq "$(grep '^-' "$T/work/diff")" '-	checkpath --directory "$piddir"'
check 'the added line is the guard' eq "$(grep '^+' "$T/work/diff")" '+	checkpath --directory "$piddir" && mountpoint -q /mnt/hdd || { eerror "/mnt/hdd not mounted"; return 1; }'
check 'the changed line sits inside start_pre' sh -c 'awk "/^start_pre\\(\\)/ { f = 1; next } f && /^}/ { exit } f" "$1" | grep -q mountpoint' x "$SMB"

t samba-conf-d
SCD=$MS/files/etc/conf.d/samba
check 'conf.d/samba present' test -f "$SCD"
check 'daemon_list is smbd alone: no nmbd (R181)' eq "$(sh -c '. "$1"; echo "$daemon_list"' x "$SCD")" 'smbd'
check 'rc_after=tower-state: smbd stops before the state mounts' eq "$(sh -c '. "$1"; echo "$rc_after"' x "$SCD")" 'tower-state'

t smb-conf
check 'smb.conf present' test -f "$CONF"
cat > "$T/work/smb.want" << EOF
[global]
	map to guest = Bad User
	disable netbios = yes
	smb ports = 445
	create mask = 0777
	directory mask = 0777
	bind interfaces only = yes
	interfaces = br0 $IP4
	passdb backend = smbpasswd
	smb passwd file = /var/lib/samba/private/smbpasswd
include = /var/lib/samba/shares.conf
EOF
# compare the settings, ignoring comments, blank lines and indentation
norm() { sed -e 's/[;#].*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1" | grep .; }
check 'exactly the [global] lines, then the shares include' eq "$(norm "$CONF")" "$(norm "$T/work/smb.want")"
check 'no share of its own: [global] is the only section (R151)' eq "$(grep -c '^[[:space:]]*\[' "$CONF")" 1
check 'no server min protocol (SMB2+ default)' not grep -qi 'min protocol' "$CONF"
check 'the shares include is the last setting' eq "$(norm "$CONF" | tail -1)" 'include = /var/lib/samba/shares.conf'

t samba-accounts
# render ACCOUNTS...: modules/samba/render.sh's samba_render on a staged root whose passwd is $T/work/r/etc/passwd
# (the base's ids), with OPT_account the arguments one a line; the stdout of the subshell is its stderr, then the rc
mkdir -p "$T/work/r/etc/init.d"
cat > "$T/work/passwd.base" << EOF
root:x:0:0:root:/root:/bin/ash
qemu:x:36:34:qemu:/dev/null:/sbin/nologin
guest:x:405:100:guest:/dev/null:/sbin/nologin
nobody:x:65534:65534:nobody:/:/sbin/nologin
EOF
render() {
	cp "$T/work/passwd.base" "$T/work/r/etc/passwd"
	: > "$T/work/r/etc/shadow"
	cp "$T/samba.stock" "$T/work/r/etc/init.d/samba"
	( LAYER=$T/work/r OPT__epoch=86400 OPT_account=$(printf '%s\n' "$@"); . "$MS/render.sh" ) > "$T/work/out" 2>&1
}
render share:1001 smbuser:1002
check 'a live fork'"'"'s account = smbuser:1002 renders: rc 0' eq $? 0
check '...its passwd line' eq "$(grep '^smbuser:' "$T/work/r/etc/passwd")" 'smbuser:x:1002:100:smbuser:/dev/null:/sbin/nologin'
check '...and the other account' grep -q '^share:x:1001:100:' "$T/work/r/etc/passwd"
check '...its shadow line' eq "$(grep '^smbuser:' "$T/work/r/etc/shadow")" 'smbuser:!:1:0:99999:7:::'
for a in x:0 y:36 y:999 y:405 y:65534; do
	render "$a"
	check "account $a refused: rc 1" eq $? 1
	check '...with the account in the message' grep -q "samba render.sh: account $a: " "$T/work/out"
	check '...passwd untouched' eq "$(cmp "$T/work/passwd.base" "$T/work/r/etc/passwd"; echo $?)" 0
done
render share:1001 share:1002
check 'a name twice: refused' eq $? 1
check '...says so' grep -q 'the name share is declared twice' "$T/work/out"
check '...nothing written, even the first' eq "$(cmp "$T/work/passwd.base" "$T/work/r/etc/passwd"; echo $?)" 0
render a:1001 b:1001
check 'a uid twice: refused' eq $? 1
check '...says so' grep -q 'uid 1001 is declared twice' "$T/work/out"
render guest:1001
check 'a name already in the base with another uid: refused' eq $? 1
check '...says so' grep -q 'guest is already uid 405' "$T/work/out"
render guest:405
check 'the base user with its own uid is below 1000: refused' eq $? 1
# a uid is a number, not its digits: passwd's readers take 01001 as 1001, and musl's wrap one above 32 bits to another's
render share:1001 b:01001
check 'a uid repeated with a leading zero: refused' eq $? 1
check '...says so' grep -q 'samba render.sh: account b:01001: uid 01001 is declared twice' "$T/work/out"
render b:01001
check 'a leading zero alone: rc 0' eq $? 0
for a in x:4294968298 x:4294967295 x:99999999999999999999; do
	render "$a"
	check "account $a refused: rc 1" eq $? 1
	check '...says so' grep -q "samba render.sh: account $a: uid ${a#x:} is above 4294967294, the highest" "$T/work/out"
	check '...nothing written' not grep -q '^x:' "$T/work/r/etc/passwd"
done
render x:4294967294
check 'the highest uid: rc 0' eq $? 0

# ================================================================ nfs switch (R149, design §3.11b)
NFI=$MN/files/etc/init.d/nfs
NFC=$T/nfs.conf.d # conf.d/nfs with the site's {{host.addr}}
tpl "$MN/files/etc/conf.d/nfs" > "$NFC"

t nfs-files
check 'init.d/nfs present and executable in git' test -x "$NFI"
check 'conf.d/nfs present' test -f "$NFC"
check 'exports present, comments only' sh -c 'grep -qv "^#" "$1" && exit 1; exit 0' x "$MN/files/etc/exports"
check 'OPTS_RPC_NFSD: 8 threads, v4 only, bound to the LAN address' eq "$(sh -c '. "$1"; echo "$OPTS_RPC_NFSD"' x "$NFC")" "8 -N 3 -H $IP4"
check 'OPTS_RPC_MOUNTD: v2/v3 off (no rpcbind registration)' eq "$(sh -c '. "$1"; echo "$OPTS_RPC_MOUNTD"' x "$NFC")" '-N 2 -N 3'
check 'the stock script needs portmap and statd; ours names neither in code' not sh -c 'grep -v "^#" "$1" | grep -q "portmap\|rpc\.statd"' x "$NFI"

SD=$T/var/lib/nfs # the state dir under test (statedir=)
nfs_setup() {
	setup
	for s in modprobe mount umount start-stop-daemon exportfs rpc.nfsd rpc.mountd zfs; do stub "$s"; done
	# mountpoint -q PATH: rc 0 when PATH is a line of $T/stub/mounted (none by default); real ln and mkdir under $T
	stub mountpoint 'for a; do :; done; grep -qxF -- "$a" "$T/stub/mounted" 2> /dev/null'
	: > "$T/stub/mounted"
	rm -rf "${T:?}/var"
	mkdir -p "$TW_PROC/fs/nfsd" "$SD"
	printf 'nodev\tproc\nnodev\tnfsd\n' > "$TW_PROC/filesystems"
}
is_mounted() { echo "$1" >> "$T/stub/mounted"; }
openrc_ends() { # eend and ewend return their first argument, as OpenRC's do (the default stubs return 0)
	# shellcheck disable=SC2016 # the stub bodies expand when they run
	for s in eend ewend; do stub "$s" 'exit "${1:-0}"'; done
}
nfs_run() ( # nfs_run FUNCTION
	RC_SVCNAME=nfs exportfs=$T/bin/exportfs nfsd=$T/bin/rpc.nfsd mountd=$T/bin/rpc.mountd statedir=$SD
	. "$NFC"
	. "$NFI" > /dev/null
	"$1"
)
NOSTATE='eerror nvme/sys/nfs does not exist or nvme is not imported: with nvme imported, make it once (zfs create -o mountpoint=legacy nvme/sys/nfs); nfs not started on the RAM root'

t nfs-defaults
nfs_setup
check 'state on nvme/sys/nfs at /var/lib/nfs (conf.d leaves both at the defaults)' eq "$(sh -c 'RC_SVCNAME=nfs; . "$1"; . "$2" > /dev/null; echo "$statefs $statedir"' x "$NFC" "$NFI")" 'nvme/sys/nfs /var/lib/nfs'

t nfs-start-pre
nfs_setup # the dataset exists (zfs list rc 0), nothing mounted yet
nfs_run start_pre
check 'rc 0' eq $? 0
check 'asked whether the state dir is mounted' called "mountpoint -q $SD"
check 'asked whether the dataset exists' called 'zfs list -H -o name nvme/sys/nfs'
check 'the dataset mounted on the state dir' called "mount -t zfs nvme/sys/nfs $SD"
check 'the state mount before the nfsd mount' before "mount -t zfs nvme/sys/nfs $SD" "mount -t nfsd -o nodev,noexec,nosuid nfsd $TW_PROC/fs/nfsd"
check 'nfsd already a filesystem: no modprobe' not called_like '^modprobe'
check 'asked whether /proc/fs/nfsd is mounted' called "mountpoint -q $TW_PROC/fs/nfsd"
check 'mounted (the stub says not)' called "mount -t nfsd -o nodev,noexec,nosuid nfsd $TW_PROC/fs/nfsd"
check 'v4 recovery dirs' called "checkpath -d -m 0755 $SD/v4recovery $SD/v4root"
check 'statd dirs, as the apk ships them' called "checkpath -d -m 0700 -o nobody:root $SD/sm $SD/sm.bak"
check 'the dirs after the state mount' before "mount -t zfs nvme/sys/nfs $SD" "checkpath -d -m 0755 $SD/v4recovery $SD/v4root"
check 'an empty shares.exports made' test -f "$SD/shares.exports"
check '... and empty' not test -s "$SD/shares.exports"
check 'exports.d/shares.exports links to it' eq "$(readlink "$TW_ETC/exports.d/shares.exports")" "$SD/shares.exports"
check 'no eerror' not called_like '^eerror'

t nfs-start-pre-mounted
nfs_setup
is_mounted "$SD"
is_mounted "$TW_PROC/fs/nfsd"
nfs_run start_pre
check 'rc 0' eq $? 0
check 'state dir already mounted: no zfs call' not called_like '^zfs'
check 'nothing mounted' not called_like '^mount '
check 'the link made' eq "$(readlink "$TW_ETC/exports.d/shares.exports")" "$SD/shares.exports"

t nfs-start-pre-keeps-exports
nfs_setup
is_mounted "$SD"
is_mounted "$TW_PROC/fs/nfsd"
echo '/mnt/hdd/share 198.51.100.0/24(rw,all_squash,anonuid=65534,anongid=100,no_subtree_check)' > "$SD/shares.exports"
mkdir -p "$TW_ETC/exports.d"
ln -s /elsewhere/shares.exports "$TW_ETC/exports.d/shares.exports"
nfs_run start_pre
check 'rc 0' eq $? 0
check 'shares.exports kept as written' eq "$(cat "$SD/shares.exports")" '/mnt/hdd/share 198.51.100.0/24(rw,all_squash,anonuid=65534,anongid=100,no_subtree_check)'
check 'a stale link repointed at the state dir' eq "$(readlink "$TW_ETC/exports.d/shares.exports")" "$SD/shares.exports"

t nfs-start-pre-no-dataset
nfs_setup
echo 1 > "$T/stub/zfs.rc"
nfs_run start_pre
check 'refuses without nvme/sys/nfs' eq $? 1
check 'eerror says how to make it' called "$NOSTATE"
check 'logged to kmsg' logged '^<4>toweros-nfs: nvme/sys/nfs does not exist or nvme is not imported; nfs not started$'
check 'nothing mounted' not called_like '^mount '
check 'nfsd not touched: no modprobe' not called_like '^modprobe'
check 'no nfsd mountpoint asked' not called "mountpoint -q $TW_PROC/fs/nfsd"
check 'no state dirs made' not called_like '^checkpath'
check 'no exports link' not test -e "$TW_ETC/exports.d/shares.exports"
check 'no shares.exports on the RAM root' not test -e "$SD/shares.exports"

t nfs-start-pre-mount-fails
nfs_setup
echo 1 > "$T/stub/mount.rc"
nfs_run start_pre
check 'refuses when the dataset does not mount' eq $? 1
check 'eerror names it' called_like '^eerror .*cannot mount nvme/sys/nfs'
check 'logged to kmsg' logged '^<4>toweros-nfs: cannot mount nvme/sys/nfs'
check 'one mount tried, no nfsd mount' eq "$(ncalls '^mount ')" 1
check 'no state dirs made' not called_like '^checkpath'
check 'no exports link' not test -e "$TW_ETC/exports.d/shares.exports"

t nfs-start-pre-module
nfs_setup
is_mounted "$SD"
is_mounted "$TW_PROC/fs/nfsd"
printf 'nodev\tproc\n' > "$TW_PROC/filesystems"
nfs_run start_pre
check 'rc 0' eq $? 0
check 'modprobe nfsd when /proc/filesystems lacks it' called 'modprobe -q nfsd'
check 'already mounted: no mount' not called_like '^mount '

t nfs-start-pre-no-module
nfs_setup
is_mounted "$SD"
printf 'nodev\tproc\n' > "$TW_PROC/filesystems"
echo 1 > "$T/stub/modprobe.rc"
nfs_run start_pre
check 'refuses when the module does not load' eq $? 1
check 'eerror' called_like '^eerror'
check 'nothing mounted' not called_like '^mount '
check 'no exports link' not test -e "$TW_ETC/exports.d/shares.exports"

t nfs-start
nfs_setup
openrc_ends
nfs_run start
check 'rc 0' eq $? 0
check 'exportfs -r first' called 'exportfs -r'
check 'mountd with the conf.d options' called "start-stop-daemon --start --quiet --exec $T/bin/rpc.mountd -- -N 2 -N 3"
check 'nfsd with the conf.d options' called "rpc.nfsd 8 -N 3 -H $IP4"
check 'exports before mountd' before 'exportfs -r' "start-stop-daemon --start --quiet --exec $T/bin/rpc.mountd -- -N 2 -N 3"
check 'mountd before nfsd' before "start-stop-daemon --start --quiet --exec $T/bin/rpc.mountd -- -N 2 -N 3" "rpc.nfsd 8 -N 3 -H $IP4"
check 'no exportfs warning' not called_like '^ewend [1-9]'
check '... and no kmsg line' not logged 'toweros-nfs: exportfs'

# exportfs -r exits non-zero at start (an exports file it cannot read, say; it still exports the entries it took):
# a warning, and nfs starts anyway. With OpenRC's eend an `eend $? || return 1` would fail the start here.
t nfs-start-exports-rejected
nfs_setup
openrc_ends
echo 1 > "$T/stub/exportfs.rc"
nfs_run start
check 'rc 0: a rejected export does not keep nfs down' eq $? 0
check 'exportfs -r ran' called 'exportfs -r'
check 'its status is a warning (ewend), not an error (eend)' called_like '^ewend 1 .*exportfs -r'
check '... no eend 1' not called_like '^eend 1'
check 'logged to kmsg' logged '^<4>toweros-nfs: exportfs -r exited 1'
check 'mountd started' called "start-stop-daemon --start --quiet --exec $T/bin/rpc.mountd -- -N 2 -N 3"
check 'nfsd started' called "rpc.nfsd 8 -N 3 -H $IP4"

# mountd that does not start still fails the start (only exportfs's status became a warning).
t nfs-start-mountd-fails
nfs_setup
openrc_ends
is_mounted "$SD" # start_pre mounted the dataset
echo 1 > "$T/stub/start-stop-daemon.rc"
nfs_run start
check 'rc 1' eq $? 1
check 'no nfsd started' not called_like '^rpc\.nfsd'
check 'undo: unexported' called 'exportfs -ua'
check 'undo: the state dataset unmounted (OpenRC runs no stop for a service that never started)' called "umount $SD"
check 'undo logged to kmsg' logged 'toweros-nfs: start failed; exports, mountd and the nvme/sys/nfs mount undone'

# rpc.nfsd refusing (`-N 2` on nfs-utils 2.6, "Unsupported version", seen in a booted image as
# "/var/lib/nfs still mounted after the stop"): the start fails and mountd, the exports and the mount are undone.
t nfs-start-nfsd-fails
nfs_setup
openrc_ends
is_mounted "$SD"
echo 1 > "$T/stub/rpc.nfsd.rc"
nfs_run start
check 'rc 1' eq $? 1
check 'nfsd was tried with the conf.d options' called "rpc.nfsd 8 -N 3 -H $IP4"
check 'undo: mountd stopped' called "start-stop-daemon --stop --quiet --exec $T/bin/rpc.mountd"
check 'undo: unexported' called 'exportfs -ua'
check 'undo: the state dataset unmounted' called "umount $SD"
check 'the undo comes after the failed nfsd' before "rpc.nfsd 8 -N 3 -H $IP4" "umount $SD"

t nfs-start-nfsd-fails-not-mounted
nfs_setup
openrc_ends
echo 1 > "$T/stub/rpc.nfsd.rc"
nfs_run start
check 'rc 1' eq $? 1
check 'nothing to unmount: no umount' not called_like '^umount'

t nfs-stop
nfs_setup
is_mounted "$SD"
nfs_run stop
check 'rc 0' eq $? 0
check 'nfsd threads to 0' called 'rpc.nfsd 0'
check 'mountd stopped' called "start-stop-daemon --stop --quiet --exec $T/bin/rpc.mountd"
check 'unexported' called 'exportfs -ua'
check 'nfsd before mountd' before 'rpc.nfsd 0' "start-stop-daemon --stop --quiet --exec $T/bin/rpc.mountd"
check 'mountd before the unexport' before "start-stop-daemon --stop --quiet --exec $T/bin/rpc.mountd" 'exportfs -ua'
check 'the state dataset unmounted' called "umount $SD"
check '... after the unexport' before 'exportfs -ua' "umount $SD"

t nfs-stop-not-mounted
nfs_setup
nfs_run stop
check 'rc 0' eq $? 0
check 'state dir not a mountpoint: no umount' not called_like '^umount'

t nfs-stop-umount-fails
nfs_setup
is_mounted "$SD"
echo 1 > "$T/stub/umount.rc"
nfs_run stop
check 'rc 0: nfsd is down, the dataset only stays mounted' eq $? 0
check 'ewarn names the state dir' called_like "^ewarn .*$SD"

t nfs-reload
nfs_setup
nfs_run reload
check 'rc 0' eq $? 0
check 'reload re-exports' called 'exportfs -r'
check 'nothing restarted' not called_like '^rpc\.nfsd\|^start-stop-daemon'

finish
