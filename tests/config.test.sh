#!/bin/sh
# tests/config.test.sh: rootfs/usr/local/sbin/tower-config (R174, R177, design §3.12c and §3.12d: edit, boot, switch,
# confirm, status, diff). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh config
# The layer build is a fake (TW_GEN_LAYER_BUILD, as tests/gen.test.sh's): it refuses a site whose system.conf has a
# `bogus` key, and otherwise lays the site into etc/toweros/site/ of an uncompressed cpio (zstd is a stub that cats).
# The live root a switch writes is $T (TW_ROOT), so that $TW_ROOT/etc is the harness's TW_ETC: the base's tree with
# the running generation's layer over it.
# shellcheck shell=sh disable=SC2016,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
. "$TW_LIB"

CFG=$ROOT/rootfs/usr/local/sbin/tower-config
E=$TW_STICK/loader/entries
V=$TW_STICK/toweros
G=$TW_STICK/gen
SITE=$TW_STICK/site
SWD=$TW_RUN/toweros/switch # a pending switch's state dir
B1=toweros-20261201.1   # the running generation's base
B0=toweros-20261101.1   # the fallback's base
BN=toweros-20261207.1   # a base only in $TW_HDDSRC
RUN=toweros-20261205.1  # running, blessed, on B1
OLD=toweros-20261202.1  # blessed, older, on B0: the fallback
DEAD=toweros-20261204.1 # exhausted (+0-3), on B1
TRY=toweros-20261206.1  # a trial (+3), on B1
NEW=toweros-20261208.1  # the first generation tower-config makes (TW_TODAY)
NEW2=toweros-20261208.2 # the second
BOPTS='quiet panic=10'  # every base's cmdline
CONF='[host]
name = t'               # site/system.conf as the running generation has it
AT='[0-2][0-9]:[0-5][0-9]:[0-5][0-9]' # an "at": local time, HH:MM:SS
UUID=9b2e7c41-3f5a-4d68-a1c0-6e8f2d4b7a93 # the kernel's random uuid, made up: a switch's nonce
TW_TODAY=20261208 TW_SCRATCH=$T/scratch
export TW_TODAY TW_SCRATCH

has() { grep -q -- "$2" "$1"; }
lsd() { (cd "$1" && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' '); }
# cpio_dot DIR OUT: DIR's tree (files and dirs; DIR itself left out) as a newc cpio whose names start with ./, header
# by header: busybox cpio -o strips the ./ (a real base's names carry none), and sw_hand_edits reads either. Fixture
# names hold no blank. Uncompressed: zstd is a stub that cats it, rt has no zstd
cpio_dot() (
	out=$2
	cd "$1" || exit 1
	n=0
	{
		for p in $(find . -mindepth 1 | LC_ALL=C sort); do
			n=$((n + 1))
			# shellcheck disable=SC2046
			set -- $(stat -c '%f %u %g %s' "$p")
			z=0
			[ ! -f "$p" ] || z=$4
			_newc_hdr "$p" "$((0x$1))" "$2" "$3" "$z" "$n"
			[ ! -f "$p" ] || { cat "$p" && _newc_pad "$z"; }
		done
		_newc_hdr 'TRAILER!!!' 0 0 0 0 0
	} > "$out"
)

# FAKELB: the fake layer-build. It keeps the base id of the root it was handed and the site's system.conf, refuses a
# `bogus` key with a parser-like line, and otherwise writes into --out a layer and its manifest, as layer-build lays
# them: the site's rootfs/ over the root, etc/toweros/site/ = the site, usr/share/toweros/state-mounts naming
# nvme/sys/samba and each site line `ds = DATASET MOUNTPOINT`, etc/toweros-manifest (TOWEROS_ID the --id,
# TOWEROS_BASE), and the in-layer copy of the manifest
# (etc/toweros/layer.manifest, which lists every path but itself). The manifest: base, cmdline (a site line
# `cmdline = WORDS`, else intel_iommu=on), a `service default NAME` for a site line `svc = NAME`, each site line
# `rec = RECORD`'s RECORD, and a path record per dir and file
FAKELB='while [ $# -ge 2 ]; do
	case $1 in --base-root) root=$2 ;; --site) site=$2 ;; --out) out=$2 ;; --id) id=$2 ;; esac
	shift 2
done
base=$(sed -n "s/^TOWEROS_ID=//p" "$root/etc/toweros-manifest")
echo "$base" > "$T/work/lb.base"
cp "$site/system.conf" "$T/work/lb.conf"
if grep -q "^bogus" "$site/system.conf"; then echo "system.conf: [host] bogus: unknown key" >&2; exit 2; fi
l=$T/work/lb.root
rm -rf "$l" && mkdir -p "$l/etc/toweros" "$l/usr/share/toweros" "$out" || exit 1
[ ! -d "$site/rootfs" ] || cp -a "$site/rootfs/." "$l/" || exit 1
cp -a "$site" "$l/etc/toweros/site" || exit 1
{ echo "nvme/sys/samba /var/lib/samba"; sed -n "s/^ds = //p" "$site/system.conf"; } > "$l/usr/share/toweros/state-mounts"
printf "TOWEROS_ID=%s\nTOWEROS_BASE=%s\n" "$id" "$base" > "$l/etc/toweros-manifest"
cmd=$(sed -n "s/^cmdline = //p" "$site/system.conf")
{
	printf "# towerOS layer manifest\nbase %s\ncmdline %s\n" "$base" "${cmd:-intel_iommu=on}"
	sed -n "s/^svc = /service default /p" "$site/system.conf"
	sed -n "s/^rec = //p" "$site/system.conf"
	(cd "$l" && find . -mindepth 1 | sed "s|^\./||" | LC_ALL=C sort | while read -r p; do
		r=$(stat -c "%a %u:%g" "$p")
		m=${r%% *}
		while [ ${#m} -lt 4 ]; do m=0$m; done
		if [ -d "$p" ]; then x=- t=d; else x=$(sha256sum < "$p" | cut -d" " -f1) t=f; fi
		echo "path $t $m ${r#* } $x $p"
	done)
} > "$out/layer.manifest"
cp "$out/layer.manifest" "$l/etc/toweros/layer.manifest" || exit 1
(cd "$l" && find . -mindepth 1 | sed "s|^\./||" | LC_ALL=C sort | cpio -o -H newc 2> /dev/null) > "$out/layer.cpio.zst"'

# mkbase DIR ID: a base's version dir (the six files + SHA256SUMS) whose rootfs.cpio.zst is a root (names with ./)
# holding its manifest, etc/toweros-features (no hdd service on) and etc/motd, and whose manifest has TOWEROS_EPOCH
mkbase() {
	mkdir -p "$1" "$T/work/r.$2/etc"
	for f in vmlinuz intel-ucode.img modloop.squashfs; do echo "$2 $f" > "$1/$f"; done
	printf 'TOWEROS_ID=%s\nTOWEROS_EPOCH=1765152000\n' "$2" > "$T/work/r.$2/etc/toweros-manifest"
	printf 'samba=0\nnfs=0\n' > "$T/work/r.$2/etc/toweros-features"
	printf 'welcome to %s\n' "$2" > "$T/work/r.$2/etc/motd"
	cpio_dot "$T/work/r.$2" "$1/rootfs.cpio.zst"
	printf 'TOWEROS_ID=%s\nTOWEROS_BUILT=x\nTOWEROS_EPOCH=1765152000\n# pkg busybox\n' "$2" > "$1/manifest"
	printf '%s\n' "$BOPTS" > "$1/cmdline"
	(cd "$1" && PATH=$REALPATH sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
}
# stickgen ID BASE [COUNTER]: generation ID on the stick, its layer built by FAKELB from site/ on BASE, and its entry
# ID[COUNTER].conf
stickgen() {
	"$T/bin/lb" --base-root "$T/work/r.$2" --site "$SITE" --out "$G/$1" --epoch 1 --id "$1"
	printf '%s\n' "$2" > "$G/$1/base"
	(cd "$G/$1" && PATH=$REALPATH sha256sum base layer.cpio.zst layer.manifest > SHA256SUMS)
	entry_conf "$1" "intel_iommu=on $BOPTS" "$2" > "$E/$1${3:-}.conf"
}

# RMDROPPED: an rm stub that cannot remove a dropped switch's renamed dir (DIR.dropped.PID), LEFTOVER the BRE of the
# line's end that says so
RMDROPPED='case $* in *.dropped.*) exit 1 ;; esac
PATH=$REALPATH exec rm "$@"'
LEFTOVER="$RUN → $NEW is dropped, but $SWD\\.dropped\\.[0-9]* cannot be removed\$"
# UPTIME: a sleep stub's lines that move the uptime on by its argument's whole seconds and never wait (the harness's)
UPTIME='u=$(cut -d" " -f1 "$TW_PROC/uptime" 2> /dev/null); u=${u%%.*}; s=${1%%.*}
case $u in "" | *[!0-9]*) u=0 ;; esac; case $s in "" | *[!0-9]*) s=0 ;; esac
u=$((u + s)); echo "$u.00 $u.00" > "$TW_PROC/uptime"'
# EFFECTS: a setsid stub's line that runs the real setsid for any command but the timer's (sw_timer's), the effects',
# with the stubs' PATH
EFFECTS='case $* in *sw_timer*) ;; *) exec "$(PATH=$REALPATH command -v setsid)" "$@" ;; esac'
# ANNOUNCE: a stub's lines that announce a timer as sw_timer does: DIR/timer, through timer.tmp, "PID START" of its
# parent (tower-config, alive while the switch runs), whose stat $TW_PROC/PID shows, as /proc does on the host
ANNOUNCE='ln -sfn "/proc/$PPID" "$TW_PROC/$PPID"
echo "$PPID $(sed "s/.*) //" "/proc/$PPID/stat" | cut -d" " -f20)" > "$TW_RUN/toweros/switch/timer.tmp" &&
	PATH=$REALPATH mv -f "$TW_RUN/toweros/switch/timer.tmp" "$TW_RUN/toweros/switch/timer"'
# pool DATASETS: the datasets zfs list shows (none: the empty string). zpool list, the harness's stub, finds the pool
# nvme; nopool: neither does, no pool nvme is imported. POOL: the base's, as tower-init makes them, in its order
POOL='nvme
nvme/sys
nvme/sys/qemu
nvme/sys/libvirt
nvme/sys/log'
pool() { printf '%s\n' "$1" > "$T/stub/zfs.ds"; }
nopool() { : > "$T/stub/zfs.ds"; echo 1 > "$T/stub/zpool.rc"; }
# world: a stick with bases B1 and B0, generations RUN (running, blessed) and OLD (its fallback), site/ as RUN has it;
# the live root TW_ROOT=$T is B1's tree with RUN's layer over it (its etc/toweros/site/, etc/toweros-manifest and
# etc/toweros/layer.manifest), nothing mounted; the pool nvme as tower-init leaves it (POOL), nvme/sys/samba not yet;
# ready for a boot or a switch.
# The timer (setsid, when its command is sw_timer's; any other runs the real setsid: the effects') and the services
# (rc-service) are stubs that log, and each also logs into $T/work/fd9 when it holds an fd 9 (the stick lock's). The
# timer keeps the deadline it was armed with in $T/work/dl.armed, its parent's pid, tower-config's, in $T/work/tcpid,
# its SigIgn mask (/proc's hex) in $T/work/timer.sigign, and its process group and session, tower-config's, in
# $T/work/tc.pgrp and tc.sid; it announces itself as sw_timer does (DIR/timer, through timer.tmp) with that pid and its
# start time, alive while tower-config runs ($TW_PROC/PID is the real /proc/PID, where lib.sh's tw_switch_timer reads
# it). rc-service keeps its SigIgn mask in $T/work/rc.sigign and its session in rc.sid. The kernel's random uuid,
# $TW_PROC/sys/kernel/random/uuid, is UUID
world() {
	stub lb "$FAKELB"
	TW_GEN_LAYER_BUILD=$T/bin/lb TW_ROOT=$T
	export TW_GEN_LAYER_BUILD TW_ROOT
	rm -rf "${T:?}/usr" "${T:?}/var"
	mkdir -p "$SITE" "$G" "$TW_PROC/self"
	printf '%s\n' "$CONF" > "$SITE/system.conf"
	mkbase "$V/$B1" "$B1"
	mkbase "$V/$B0" "$B0"
	stickgen "$RUN" "$B1"
	stickgen "$OLD" "$B0"
	fx_entry memtest.conf 'title memtest'
	fx_efivar LoaderEntrySelected "$RUN.conf"
	for _z in "$V/$B1/rootfs.cpio.zst" "$G/$RUN/layer.cpio.zst"; do
		(cd "$T" && PATH=$REALPATH cpio -idmu < "$_z" 2> /dev/null)
	done
	: > "$TW_PROC/self/mounts"
	mkdir -p "$TW_PROC/sys/kernel/random"
	echo "$UUID" > "$TW_PROC/sys/kernel/random/uuid"
	printf 'MemTotal:        8000000 kB\nMemAvailable:    4000000 kB\n' > "$TW_PROC/meminfo"
	printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sdb1 7800000 1000 4000000 1%% %s\n' \
		"$TW_STICK" > "$T/stub/df.out"
	stub df
	stub mountpoint
	stub sync
	# -dc as dd, not cat: busybox cat's sendfile probes its input's end with one more call, which fails (SIGPIPE) on a
	# pipe whose reader is gone (cpio, done once past its trailer); dd's last call is a read
	stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
	# zfs list NAME succeeds when NAME is a line of $T/stub/zfs.ds; zfs create is logged
	pool "$POOL"
	stub zfs 'case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" ;;
create) exit 0 ;;
*) exit 1 ;;
esac'
	stub setsid '[ ! -e "/proc/$$/fd/9" ] || echo setsid >> "$T/work/fd9"
'"$EFFECTS"'
cat "$TW_RUN/toweros/switch/deadline" > "$T/work/dl.armed" 2> /dev/null
echo "$PPID" > "$T/work/tcpid"
sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$$/status" > "$T/work/timer.sigign"
cut -d" " -f5 "/proc/$$/stat" > "$T/work/tc.pgrp"
cut -d" " -f6 "/proc/$$/stat" > "$T/work/tc.sid"
'"$ANNOUNCE"'
exit 0'
	# sleep: a fraction (the switch's polls for its timer's announcement) a real one, as the stub above runs
	# meanwhile; whole seconds the harness's (the uptime moved on, no wait). nowait, below, waits for no fraction
	stub sleep "case \$1 in *.*) exec '$SLEEP_BIN' \"\$1\" ;; esac
$UPTIME"
	stub rc-service '[ ! -e "/proc/$$/fd/9" ] || echo "rc-service $*" >> "$T/work/fd9"
sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$$/status" > "$T/work/rc.sigign"
cut -d" " -f6 "/proc/$$/stat" > "$T/work/rc.sid"
exit 0'
	: > "$T/calls"
}
# nowait: world's sleep stub without its real waits, for a case in which nothing runs meanwhile that a poll could wait
# for (no timer ever announces itself, no mark comes): the polls are counted and logged all the same, at once
nowait() { stub sleep "$UPTIME"; }

# snap: the stick and the efivars, names and bytes
snap() {
	(
		cd "$T" || exit 1
		find stick efivars | LC_ALL=C sort
		find stick efivars -type f | LC_ALL=C sort | while IFS= read -r f; do PATH=$REALPATH sha256sum "$f"; done
	)
}
untouched() { snap | cmp -s - "$T/work/before"; }
# tc ARGS…: tower-config, as root runs it, stdin /dev/null: rc in $rc, stdout and stderr in $T/work/{out,err}; the
# stick and the efivars as they were before in $T/work/before; the clock's seconds as it started and ended in tc_t0 and
# tc_t1. tcin FILE ARGS…: the same, stdin FILE. enter ARGS…: the same, a line on stdin (an Enter)
tc() { tcin /dev/null "$@"; }
tcin() {
	_in=$1
	shift
	snap > "$T/work/before"
	tc_t0=$(date +%s)
	sh "$CFG" "$@" < "$_in" > "$T/work/out" 2> "$T/work/err"
	rc=$?
	tc_t1=$(date +%s)
}
# at_within SECS [AT]: AT (default the pending switch's at) is the local time SECS after a second within the last tc's
# run, as sw_arm writes it
at_within() {
	_a=${2-$(cat "$SWD/at")}
	_t=$tc_t0
	while [ "$_t" -le "$tc_t1" ]; do
		[ "$_a" != "$(date -d "@$((_t + $1))" +%H:%M:%S)" ] || return 0
		_t=$((_t + 1))
	done
	echo "    at $_a: not $1 s after $tc_t0 to $tc_t1"
	return 1
}
enter() { echo > "$T/work/enter"; tcin "$T/work/enter" "$@"; }
# editor BODY: EDITOR is a script that logs "editor FILE" and runs BODY on the copy ($1)
editor() {
	stub editor "$1"
	EDITOR=$T/bin/editor
	export EDITOR
}
copy() { for _c in "$TW_RUN"/toweros/edit.*/"$1"; do [ -f "$_c" ] && echo "$_c"; done; } # the edit copy of FILE
scratch_clean() {
	[ -z "$(ls -A "$TW_SCRATCH" 2> /dev/null)" ] || { echo "    left: $(ls -A "$TW_SCRATCH")"; return 1; }
}
# refused BRE: rc 2, "tower-config: …BRE" as the last stderr line, the stick never remounted rw, nothing on it or in
# the efivars changed, no dataset made, no scratch left
refused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	tail -n 1 "$T/work/err" | grep -q -- "^tower-config: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	not called_like 'remount,rw' || { echo '    remounted rw'; _ok=1; }
	untouched || { echo '    the stick or the efivars changed'; _ok=1; }
	not called_like '^zfs create' || { echo '    a dataset made'; _ok=1; }
	scratch_clean || _ok=1
	return $_ok
}
# swrefused BRE: refused, and no switch began: no state dir (nor its .tmp), no timer, the live root's layer manifest
# still RUN's
swrefused() {
	_ok=0
	refused "$1" || _ok=1
	{ [ ! -e "$SWD" ] && [ ! -e "$SWD.tmp" ]; } || { echo '    a state dir made'; _ok=1; }
	not called_like '^setsid' || { echo '    a timer armed'; _ok=1; }
	cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest" || { echo '    the live root changed'; _ok=1; }
	return $_ok
}
# swfailed BRE: rc 1 before any live write: "tower-config: …BRE" last on stderr, and as swrefused, no switch began
swfailed() {
	_ok=0
	eq "$rc" 1 || _ok=1
	tail -n 1 "$T/work/err" | grep -q -- "^tower-config: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	{ [ ! -e "$SWD" ] && [ ! -e "$SWD.tmp" ]; } || { echo '    a state dir left'; _ok=1; }
	cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest" || { echo '    the live root changed'; _ok=1; }
	untouched || { echo '    the stick or the efivars changed'; _ok=1; }
	scratch_clean || _ok=1
	return $_ok
}
motd() { mkdir -p "$SITE/rootfs/etc" && echo hello > "$SITE/rootfs/etc/motd"; } # a change: a plain file of rootfs/
# tcgroup ARGS…: tc, tower-config leading a process group of its own (the real setsid), as a session's foreground
# group: a stub's $HUP then sends SIGHUP to the whole group, as a dropped session does (to nothing outside tcgroup)
SETSID=$(PATH=$REALPATH command -v setsid)
HUP='[ -z "${TC_GROUP:-}" ] || kill -s HUP -"$(cut -d" " -f5 /proc/$$/stat)"'
tcgroup() {
	snap > "$T/work/before"
	TC_GROUP=1 "$SETSID" sh "$CFG" "$@" < /dev/null > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
# HUPTC, INTTC: a stub's line that sends SIGHUP, SIGINT to tower-config's process group (tcgroup's; its timer stub
# kept it), as a dropped session or a Ctrl-C does: the terminal's foreground group
HUPTC='[ -z "${TC_GROUP:-}" ] || kill -s HUP -"$(cat "$T/work/tc.pgrp")"'
INTTC='[ -z "${TC_GROUP:-}" ] || kill -s INT -"$(cat "$T/work/tc.pgrp")"'
# nosetsid: $T/nos holds a link to each command of $REALPATH but setsid, and the setsid stub is gone: with
# PATH=$T/bin:$T/nos no setsid is found
nosetsid() {
	rm -f "$T/bin/setsid"
	mkdir -p "$T/nos"
	_ifs=$IFS
	IFS=:
	for _d in $REALPATH; do
		for _f in "$_d"/*; do
			_n=${_f##*/}
			[ -x "$_f" ] && [ "$_n" != setsid ] && [ ! -e "$T/nos/$_n" ] && ln -s "$_f" "$T/nos/$_n"
		done
	done
	IFS=$_ifs
}

# siggrp GEN SIG: a stub's line that sends SIG, once, to the process group it runs in (tcgroup's: tower-config's own),
# as a Ctrl-C, a Ctrl-\\, a dropped session or a TERM to the group does, once GEN's entry is on the stick; the stub
# ignores it.
# siggrp_tmp GEN SIG: the same, once GEN's entry is written but not yet renamed (GEN.conf.tmp)
siggrp() { _siggrp "$E/$1+3.conf" "$2"; }
siggrp_tmp() { _siggrp "$E/$1.conf.tmp" "$2"; }
_siggrp() {
	echo "trap '' HUP INT QUIT TERM
[ -z \"\${TC_GROUP:-}\" ] || [ ! -e '$1' ] || [ -e '$T/work/sent' ] ||
	{ : > '$T/work/sent'; kill -s $2 -\"\$(cut -d' ' -f5 /proc/\$\$/stat)\"; }"
}
# sigbuild SIG: a stub's line that sends SIG, once, to the process group it runs in (tcgroup's), as siggrp does: put in
# the layer build, a signal amid the build. A stub is a new sh: it dies of HUP, INT or TERM, and ignores QUIT (as the
# real layer-build does), going on to its end
sigbuild() {
	echo "[ -z \"\${TC_GROUP:-}\" ] || [ -e '$T/work/sent' ] ||
	{ : > '$T/work/sent'; kill -s $1 -\"\$(cut -d' ' -f5 /proc/\$\$/stat)\"; }"
}
# tcgroupin FILE ARGS…: tcgroup, stdin FILE
tcgroupin() {
	_in=$1
	shift
	snap > "$T/work/before"
	TC_GROUP=1 "$SETSID" sh "$CFG" "$@" < "$_in" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}

# ================================================================ edit
t edit-unknown-key-refused
world
editor 'echo "bogus = 1" >> "$1"'
tc edit
check 'refused: the build refuses the edited site' refused "site/system.conf does not build on $B1"
check "the layer's line passes through" has "$T/work/err" '^system.conf: \[host\] bogus: unknown key$'
check '...before the refusal line' eq "$(sed -n 1p "$T/work/err")" 'system.conf: [host] bogus: unknown key'
check 'site/system.conf unchanged' eq "$(cat "$SITE/system.conf")" "$CONF"
c=$(copy system.conf)
check 'the edited copy is kept, in /run/toweros/edit.<pid>/' test -f "$c"
check '...holding the edit' eq "$(cat "$c")" "$CONF
bogus = 1"
check '...and its path printed' has "$T/work/err" "your edit is kept in $c\$"
check 'the editor ran on that copy' called "editor $c"
check 'built on the running base' eq "$(cat "$T/work/lb.base")" "$B1"

t edit-ok-written
world
editor 'echo "name2 = u" >> "$1"'
tc edit
check 'rc 0' eq "$rc" 0
check 'site/system.conf holds the edit' eq "$(cat "$SITE/system.conf")" "$CONF
name2 = u"
check 'the build saw the edited file' eq "$(cat "$T/work/lb.conf")" "$CONF
name2 = u"
check 'built on the running base' eq "$(cat "$T/work/lb.base")" "$B1"
check 'said' eq "$(tail -n 1 "$T/work/out")" "site/system.conf written (it builds on $B1)"
check '...and logged' logged 'toweros-config: site/system.conf written'
check "the build said as a check build, which makes no generation" eq "$(sed -n 1p "$T/work/out")" \
	"gen: check build on $B1: the layer builds (no generation is made)"
check '...logged so' logged "toweros-config: check build on $B1: the layer builds"
check '...no id said as built' not has "$T/work/out" '^gen: built the layer of'
check 'under the stick lock' called 'flock -n 9'
check 'the lock file' test -e "$TW_RUN/toweros/stick.lock"
check 'rw for the write only: lock, rw, the write, ro' \
	in_order '^flock -n 9$' "^mount -o remount,rw $TW_STICK\$" "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'built before the stick was made rw' before_like '^lb ' 'remount,rw'
check 'no .tmp left in site/' eq "$(lsd "$SITE")" 'system.conf '
check 'the copy removed' eq "$(copy system.conf)" ''
check 'no scratch left' scratch_clean
check 'no entry written' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf "
check 'no generation written' eq "$(lsd "$G")" "$OLD $RUN "
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t edit-new-file
# a file site/ does not hold yet, under a dir it does not hold yet
world
editor 'echo hello > "$1"'
tc edit rootfs/etc/motd
check 'rc 0' eq "$rc" 0
check 'site/rootfs/etc/motd written' eq "$(cat "$SITE/rootfs/etc/motd")" hello
t edit-base-from-source
# --base ID: the stick does not hold ID, the update source does (read only)
world
mkbase "$TW_HDDSRC/$BN" "$BN"
editor 'echo "name2 = u" >> "$1"'
tc edit --base "$BN"
check 'rc 0' eq "$rc" 0
check 'built on that base' eq "$(cat "$T/work/lb.base")" "$BN"
check 'said' eq "$(tail -n 1 "$T/work/out")" "site/system.conf written (it builds on $BN)"
check 'the base not copied to the stick' not test -e "$V/$BN"
t edit-base-on-stick
world
editor 'echo "name2 = u" >> "$1"'
tc edit --base "$B0"
check 'rc 0' eq "$rc" 0
check 'built on the stick copy of that base' eq "$(cat "$T/work/lb.base")" "$B0"
t base-preflight-refused
# another base checks the host first with its own preflight (R194), edit's check build and boot alike: what they build
# becomes a trial on this host. Its refusal is gen_build's 3, no site's: the last line says so, rc 2, the edit kept
world
mkdir -p "$T/work/r.$B0/usr/libexec/toweros"
printf '%s\n' 'echo "preflight: FAIL R187: g1: /x blocks qemu (drwx------ root root): chmod o+x /x"' 'exit 2' \
	> "$T/work/r.$B0/usr/libexec/toweros/preflight"
cpio_dot "$T/work/r.$B0" "$V/$B0/rootfs.cpio.zst"
(cd "$V/$B0" && PATH=$REALPATH sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
editor 'echo "name2 = u" >> "$1"'
rm -f "$T/work/lb.base" # world's own layers left it
tc edit --base "$B0"
c=$(copy system.conf)
check 'edit: refused, the preflight named' refused \
	"the preflight of $B0 refused this host (its lines above say why): nothing written; your edit is kept in $c\$"
check "edit: the preflight's FAIL line first" has "$T/work/err" '^gen: preflight: FAIL R187: g1: /x blocks qemu'
check "edit: gen_build's refusal before the last line" eq "$(tail -n 2 "$T/work/err" | sed -n 1p)" \
	"gen: the base's preflight refused this host ($B0): fix what its FAIL lines say, then try again"
check 'edit: no layer built' not test -e "$T/work/lb.base"
check 'edit: the copy kept' test -f "$c"
rm -f "$T/work/lb.base"
tc boot --base "$B0"
check 'boot: refused, the preflight named' refused \
	"the preflight of $B0 refused this host (its lines above say why): nothing written\$"
check 'boot: no layer built' not test -e "$T/work/lb.base"
tc boot
check 'boot on the running base: no preflight, rc 0' eq "$rc" 0
check '...built on B1' eq "$(cat "$T/work/lb.base")" "$B1"
t edit-base-missing-refused
world
editor ':'
tc edit --base "$BN"
check 'refused: neither on the stick nor in the source' refused "base $BN is neither on the stick nor in $TW_HDDSRC"
check 'before the editor' not called_like '^editor'

t edit-unchanged-noop
world
editor ':'
tc edit
check 'rc 0' eq "$rc" 0
check 'said' eq "$(tail -n 1 "$T/work/out")" 'site/system.conf unchanged: nothing written'
check 'the editor ran' called_like '^editor '
check 'no build' not called_like '^lb '
check 'no lock' not called_like '^flock'
check 'no remount' not called_like 'remount'
check 'nothing changed' untouched
check 'the copy removed' eq "$(copy system.conf)" ''
t edit-new-file-left-empty
world
editor ':'
tc edit perms
check 'rc 0' eq "$rc" 0
check 'no file made' not test -e "$SITE/perms"
check 'nothing changed' untouched

t edit-path-escape-refused
world
editor ':'
tc edit ../x
check 'refused: ../x' refused 'not a path inside site/: \.\./x'
check 'the editor never ran' not called_like '^editor'
tc edit rootfs/../../loader/loader.conf
check 'refused: a .. further in' refused 'not a path inside site/: rootfs/\.\./\.\./loader/loader\.conf'
tc edit /etc/passwd
check 'refused: an absolute path' refused 'not a path inside site/: /etc/passwd'
mkdir -p "$SITE/rootfs"
tc edit rootfs
check 'refused: a directory' refused 'site/rootfs is a directory'
tc edit conf.d/
check 'refused: a trailing /' refused 'not a file name: conf\.d/'
check 'no copy made' eq "$(copy x)$(copy passwd)$(copy loader.conf)" ''
t edit-path-unplain-refused
# a // or a . part names the file otherwise than find does, which the [E30] guard compares it with: refused, but one
# leading ./
world
editor ':'
mkdir -p "$SITE/etc"
for p in etc//motd etc/./motd ././system.conf . etc/. .//system.conf; do
	tc edit "$p"
	check "refused: $p" refused 'not a plain path inside site/'
	check '...naming it' eq "$(tail -n 1 "$T/work/err")" \
		"tower-config: not a plain path inside site/ (a . part or a //): $p"
done
check 'the editor never ran' not called_like '^editor'
check 'no copy made' eq "$(copy motd)$(copy system.conf)" ''
t edit-path-dot-slash
# one leading ./ is dropped: site/FILE as plainly named
world
editor 'echo "name2 = u" >> "$1"'
tc edit ./system.conf
check 'rc 0' eq "$rc" 0
check 'site/system.conf holds the edit' eq "$(cat "$SITE/system.conf")" "$CONF
name2 = u"
check 'said as site/system.conf' eq "$(tail -n 1 "$T/work/out")" "site/system.conf written (it builds on $B1)"
check 'no .tmp left in site/' eq "$(lsd "$SITE")" 'system.conf '

t edit-editor-fails-refused
world
editor 'echo "name2 = u" >> "$1"; exit 3'
tc edit
check 'refused: the editor failed' refused 'the editor exited with rc 3'
check 'the copy kept' test -f "$(copy system.conf)"
t edit-build-failed
# the build fails (not a refusal): rc 1, nothing written, the copy kept
world
editor 'echo "name2 = u" >> "$1"'
stub lb 'echo "layer: cannot copy the base root" >&2; exit 1'
tc edit
check 'rc 1' eq "$rc" 1
check 'said' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the build of site/ on $B1 failed (rc 1): nothing written; your edit is kept in $(copy system.conf)"
check 'site/system.conf unchanged' eq "$(cat "$SITE/system.conf")" "$CONF"
check 'never remounted rw' not called_like 'remount,rw'
check 'no scratch left' scratch_clean
for sig in HUP:129 INT:130 QUIT:131 TERM:143; do
	t "edit-signal-amid-build[${sig%:*}]"
	# a dropped session, a Ctrl-C, a Ctrl-\ or a TERM to the group while layer-build runs: the run ends with the
	# signal's code (a Ctrl-\ as a Ctrl-C: the shell would else ignore it, and the build's subshell die of it, its
	# scratch left in RAM), no line saying it failed, nothing written, the copy kept, no scratch left
	world
	editor 'echo "name2 = u" >> "$1"'
	stub lb "$(sigbuild "${sig%:*}")
$FAKELB"
	tcgroup edit
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no failure line' not has "$T/work/err" '^tower-config: '
	check 'site/system.conf unchanged' eq "$(cat "$SITE/system.conf")" "$CONF"
	check 'never remounted rw' not called_like 'remount,rw'
	check 'the copy kept' test -f "$(copy system.conf)"
	check 'no scratch left' scratch_clean
done
t edit-build-signalled
# the build alone gets a signal (its subshell, not this run: a kill of it by hand, say): its code passes on, said and
# logged, with where the edit is kept
world
editor 'echo "name2 = u" >> "$1"'
stub lb "kill -TERM \$PPID
$FAKELB"
tc edit
check 'rc 143' eq "$rc" 143
check 'said' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the build of site/ on $B1 was ended by a signal (rc 143): nothing written; your edit is kept in $(copy system.conf)"
check '...logged' logged "toweros-config: failed: the build of site/ on $B1 was ended by a signal (rc 143)"
check 'never remounted rw' not called_like 'remount,rw'
check 'the copy kept' test -f "$(copy system.conf)"
check 'no scratch left' scratch_clean
t edit-second-signal-in-cleanup
# a Ctrl-C at the write's sync ends the run; a second signal while its cleanup syncs (an impatient second key) cuts
# nothing: the stick is remounted ro all the same, and the first signal's code stays
world
editor 'echo "name2 = u" >> "$1"'
stub sync "if [ ! -e '$T/work/s1' ]; then : > '$T/work/s1'; kill -INT \"\$PPID\"
elif [ ! -e '$T/work/s2' ]; then : > '$T/work/s2'; kill -TERM \"\$PPID\"; fi"
tc edit
check 'the second signal came' test -e "$T/work/s2"
check 'rc 130, the first signal' eq "$rc" 130
check 'remounted ro after it' in_order "^mount -o remount,rw $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'no scratch left' scratch_clean
t edit-lock-held-refused
world
editor 'echo "name2 = u" >> "$1"'
stub flock 'exit 1'
tc edit
check 'refused: another writer' refused 'another stick writer is running'
check 'the copy kept' test -f "$(copy system.conf)"
t edit-lock-unopenable-refused
# the lock file cannot be opened: refused with its line (busybox ash would exit at a failed exec redirection)
world
editor 'echo "name2 = u" >> "$1"'
mkdir -p "$TW_RUN/toweros/stick.lock"
tc edit
check 'refused' refused "another stick writer is running (cannot open the lock): nothing written; your edit is kept in"
check 'the copy kept' test -f "$(copy system.conf)"
t edit-leftover-list-unwritable-refused
# the leftovers' lists cannot be made in the edit dir (a directory where one goes): refused with its line, the copy
# kept (busybox ash would exit at a failed redirection of :)
world
editor 'echo "name2 = u" >> "$1"; mkdir "${1%/*}/prune"'
tc edit
check 'refused' refused 'cannot write in .*: nothing written; your edit is kept in'
check 'the copy kept' test -f "$(copy system.conf)"
t edit-new-file-copy-unmakeable-refused
# the empty copy of a new file cannot be made in the edit dir (a directory where it goes): refused with its line
# (busybox ash would exit at a failed redirection of :)
world
editor 'echo hello > "$1"'
stub mkdir 'PATH=$REALPATH mkdir "$@" || exit; [ "$1" != -m ] || PATH=$REALPATH mkdir "$3/motd"'
tc edit rootfs/etc/motd
check 'refused' refused 'cannot make .*/edit\.[0-9]*/motd$'
check 'no editor run' not called_like '^editor'
t edit-changed-meanwhile-refused
# site/system.conf changed on the stick while the editor ran (another session's edit): never overwritten
world
editor 'echo "name2 = u" >> "$1"; echo "name3 = other" >> "'"$SITE"'/system.conf"'
tc edit
check 'rc 2' eq "$rc" 2
check 'refused: changed during the edit' has "$T/work/err" '^tower-config: site/system.conf changed during the edit'
check 'never remounted rw' not called_like 'remount,rw'
check 'the copy kept' test -f "$(copy system.conf)"
check "the other session's edit stays" eq "$(cat "$SITE/system.conf")" "$CONF
name3 = other"

t edit-junk-name-refused
# a name no build reads (gen_site_copy leaves it out) is no site file to edit
world
editor 'echo x > "$1"'
for n in rootfs/._motd .DS_Store system.conf.tower-config.tmp; do
	tc edit "$n"
	check "refused: $n" refused "no build reads site/$n"
done
# ...under the names vfat takes for them too, its case and trailing dots aside (the stick's lookups ignore both)
for n in rootfs/._MOTD .ds_store System.conf.TOWER-CONFIG.TMP system.conf.tower-config.tmp. .DS_Store..; do
	tc edit "$n"
	check "refused: $n" refused "no build reads site/$n"
done
check 'the editor never ran' not called_like '^editor'
t edit-path-dotted-ok
# a . inside a name, or a name that starts with one, is plain
world
editor 'echo x > "$1"'
for p in rootfs/etc/foo.d/x.conf rootfs/root/.profile; do
	tc edit "$p"
	check "$p: rc 0" eq "$rc" 0
	check '...written' eq "$(cat "$SITE/$p")" x
	check '...said so' eq "$(tail -n 1 "$T/work/out")" "site/$p written (it builds on $B1)"
done
t edit-temp-name
# the write goes through FILE.tower-config.tmp, a name no site file is expected to have: a cut write's leftover is
# left out of every build, status and diff (gen.sh's gen_site_copy), and the next edit's write prunes it
world
editor 'echo "name2 = u" >> "$1"'
passthru mv
tc edit
check 'rc 0' eq "$rc" 0
check 'through system.conf.tower-config.tmp' called "mv -f $SITE/system.conf.tower-config.tmp $SITE/system.conf"
t edit-prunes-leftover
# a cut copy (a partial new file, its own clusters) left by an earlier edit of any file: pruned under the lock, the
# stick rw, before the write
world
mkdir -p "$SITE/rootfs/etc"
echo hello > "$SITE/rootfs/etc/motd"
printf '[host]\nna' > "$SITE/system.conf.tower-config.tmp"
echo hel > "$SITE/rootfs/etc/motd.tower-config.tmp"
editor 'echo "name2 = u" >> "$1"'
passthru rm
passthru mv
tc edit
check 'rc 0' eq "$rc" 0
check 'the leftovers pruned' eq "$(lsd "$SITE")$(lsd "$SITE/rootfs/etc")" 'rootfs system.conf motd '
check 'site/system.conf written' eq "$(cat "$SITE/system.conf")" "$CONF
name2 = u"
check 'pruned under the lock, the stick rw, before the write' in_order '^flock -n 9$' "^mount -o remount,rw $TW_STICK\$" \
	"^rm -f $SITE/rootfs/etc/motd.tower-config.tmp\$" "^sync -f $TW_STICK\$" "^mv -f $SITE/system.conf.tower-config.tmp $SITE/system.conf\$"
check 'said' has "$T/work/out" '^pruning from site/: '
t edit-write-ordered
# what a cut leaves (lib.sh's stick_ordered, stick_mv): leftovers pruned, a new dir made and the tmp written with the
# stick mounted sync, the rename not, the old FILE held open (fd 8) until the rename is synced
world
echo x > "$SITE/perms"
echo part > "$SITE/x.tower-config.tmp"
editor 'echo y > "$1"'
passthru cp
passthru rm
passthru mkdir
stub mv 'PATH=$REALPATH mv "$@"; echo "held $(readlink "/proc/$PPID/fd/8")" >> "$T/calls"'
stub sync 'echo "held $(readlink "/proc/$PPID/fd/8")" >> "$T/calls"'
: > "$T/calls"
tc edit perms
check 'rc 0' eq "$rc" 0
check 'the order' in_order "^mount -o remount,rw $TW_STICK\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^rm -f $SITE/x.tower-config.tmp\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^cp .* $SITE/perms.tower-config.tmp\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^sync -f $TW_STICK\$" "^mv -f $SITE/perms.tower-config.tmp $SITE/perms\$" "^held $SITE/perms (deleted)\$" \
	"^sync -f $TW_STICK\$" "^held $SITE/perms (deleted)\$" "^sync -f $TW_STICK\$" '^held $' "^mount -o remount,ro $TW_STICK\$"
: > "$T/calls"
tc edit rootfs/etc/new/x
check 'a new dir: rc 0' eq "$rc" 0
check '...made ordered' in_order "^mount -o remount,rw,sync $TW_STICK\$" "^mkdir -p $SITE/rootfs/etc/new\$" \
	"^cp .* $SITE/rootfs/etc/new/x.tower-config.tmp\$" "^mount -o remount,rw,async $TW_STICK\$" "^mv -f $SITE/rootfs/etc/new/x"
t edit-gone-read-only
# a damaged FAT met amid the write: the line says so, and the way out, in gen_install's words; never writable again
world
echo "/dev/sdb1 $TW_STICK vfat rw,nosuid 0 0" > "$TW_PROC/self/mounts"
editor 'echo "name2 = u" >> "$1"'
stub mv "PATH=\$REALPATH mv \"\$@\"; sed -i 's/ rw,/ ro,/' '$TW_PROC/self/mounts'; echo gone >> '$T/calls'"
tc edit
check 'rc 1' eq "$rc" 1
check 'the cause and the way out' has "$T/work/err" \
	'^tower-config: cannot write site/system.conf; your edit is kept in .*: the kernel has set the stick read-only: run this again, up to three times, as each run can clear some of what a power cut left; if it still fails, its FAT is damaged, .* run fsck\.vfat -a until fsck\.vfat -n is clean (one pass may not be enough), then try again$'
check 'never writable again' eq "$(sed '1,/^gone$/d' "$T/calls" | grep -c 'remount,rw')" 0
check 'the copy kept' test -f "$(copy system.conf)"
t edit-leftover-only-copy
# a leftover whose FILE a cut left on freed clusters (an older base's edit), read back as an error or emptied by
# fsck.vfat -a, may hold FILE's only text: never pruned, whatever file is edited; refused, both named, the way out
world
mkdir -p "$SITE/rootfs/etc"
echo hello > "$SITE/rootfs/etc/motd"
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf.tower-config.tmp"
cp "$SITE/system.conf.tower-config.tmp" "$T/work/text"
says="site/system.conf is empty or cannot be read, and site/system.conf.tower-config.tmp, a cut write's, may hold its only text: on the pulled stick, run fsck\.vfat -a until fsck\.vfat -n is clean, copy the \.tmp onto it if that text is whole, then remove the \.tmp (a file meant to be empty needs that last step alone, which the host can do: README §7, Removing a file from site/)"
for how in empty unreadable; do
	if [ $how = empty ]; then
		: > "$SITE/system.conf"
	else
		# a read that fails: a stand-in for the EIO, as root reads any file
		echo x > "$SITE/system.conf"
		stub cat "for a; do [ \"\$a\" != '$SITE/system.conf' ] || exit 1; done; PATH=\$REALPATH exec cat \"\$@\""
	fi
	editor 'echo bye > "$1"'
	for f in rootfs/etc/motd system.conf; do
		: > "$T/calls"
		tc edit $f
		check "$how: edit $f: refused" refused "$says; nothing written\$"
		check '...before the editor' not called_like '^editor'
		check '...the leftover as it was' cmp "$T/work/text" "$SITE/system.conf.tower-config.tmp"
	done
	for c in boot switch; do
		: > "$T/calls"
		tc $c
		check "$how: $c: refused, no layer of an emptied file" has "$T/work/err" "^gen: $says\$"
		check '...rc 2' eq "$rc" 2
		check '...the stick untouched' untouched
	done
done
t edit-leftover-only-copy-locked
# FILE goes bad while the editor runs: looked for again under the lock, before the prune
world
echo x > "$SITE/perms"
echo y > "$SITE/perms.tower-config.tmp"
editor 'echo "name2 = u" >> "$1"; : > "'"$SITE"'/perms"'
tc edit
check 'rc 2' eq "$rc" 2
check 'refused, the copy kept' has "$T/work/err" \
	"^tower-config: site/perms is empty or cannot be read, and site/perms.tower-config.tmp, .*; nothing written; your edit is kept in $(copy system.conf)\$"
check 'the leftover as it was' eq "$(cat "$SITE/perms.tower-config.tmp")" y
check 'never remounted rw' not called_like 'remount,rw'
t edit-unreadable-said
# a site file no read gets whole (cp's EIO, a stand-in): cp names it, and the refusal says the way out, FILE's own copy
# and the build's alike
world
fatsaid='its FAT is damaged, .* run fsck\.vfat -a until fsck\.vfat -n is clean (one pass may not be enough), then try again'
stub cp "for a; do case \$a in '$SITE' | '$SITE/system.conf') echo \"cp: error reading '\$a': I/O error\" >&2; exit 1 ;; esac; done; PATH=\$REALPATH exec cp \"\$@\""
tc edit
check 'the file: refused, the way out' refused "cannot copy site/system.conf to .*; on an I/O error of the stick, $fatsaid\$"
editor 'echo bye > "$1"'
tc edit perms
check 'another one, the build: refused' refused 'cannot copy site/ into .*: nothing written; your edit is kept in .*'
check '...the way out' has "$T/work/err" "^gen: $SITE not copied: on an I/O error of the stick, $fatsaid\$"
for l in "$V/toweros-20261209.1.tmp" "$G/toweros-20261209.2.tmp"; do
	t "edit-cut-install-leftover[${l#"$TW_STICK"/}]"
	# a cut base copy's .tmp may name clusters the FAT has as free: an edit could be given them, and the next install's
	# prune of the .tmp would then free them under site/FILE. No edit before that prune: refused, before the editor
	world
	mkdir -p "$l"
	editor 'echo "name2 = u" >> "$1"'
	tc edit
	check 'refused, the way out' refused \
		"${l#"$TW_STICK"/} is a cut install's leftover, maybe on clusters the FAT has as free, which this write could be given: run that install again, or tower-config boot, which prunes it; nothing written\$"
	check 'before the editor' not called_like '^editor'
	check 'the leftover stays (gen_install prunes it)' test -d "$l"
	check 'never remounted rw' not called_like 'remount,rw'
	rm -rf "$l"
	# one an install leaves while the editor runs: looked for again under the lock
	editor 'echo "name2 = u" >> "$1"; mkdir -p "'"$l"'"'
	tc edit
	check 'meanwhile: rc 2' eq "$rc" 2
	check '...refused, the copy kept' has "$T/work/err" \
		"^tower-config: ${l#"$TW_STICK"/} is a cut install's leftover, .*; nothing written; your edit is kept in $(copy system.conf)\$"
	check '...never remounted rw' not called_like 'remount,rw'
done
t edit-leftover-empty-pruned
# an empty leftover holds nothing: pruned, though its FILE is empty too
world
: > "$SITE/empty"
: > "$SITE/empty.tower-config.tmp"
editor 'echo "name2 = u" >> "$1"'
tc edit
check 'rc 0' eq "$rc" 0
check 'pruned' not test -e "$SITE/empty.tower-config.tmp"
t edit-shared-leftover-kept
# a leftover with its file's very bytes is a cut rename's second name for the same clusters [E30]: removing it would
# free the clusters the file still uses, so it stays (no build reads it), said; editing that file refuses
world
mkdir -p "$SITE/rootfs/etc"
echo hello > "$SITE/rootfs/etc/motd"
cp "$SITE/rootfs/etc/motd" "$SITE/rootfs/etc/motd.tower-config.tmp"
editor 'echo "name2 = u" >> "$1"'
tc edit
check 'another file: rc 0' eq "$rc" 0
check '...the leftover kept' test -f "$SITE/rootfs/etc/motd.tower-config.tmp"
check '...and said' has "$T/work/out" '^site/rootfs/etc/motd.tower-config.tmp is kept'
editor 'echo bye > "$1"'
: > "$T/calls"
tc edit rootfs/etc/motd
check 'that file: refused, nothing written' refused 'site/rootfs/etc/motd.tower-config.tmp'
check '...the file as it was' eq "$(cat "$SITE/rootfs/etc/motd")" hello
check '...the copy kept' test -f "$(copy motd)"
rm -rf "$TW_RUN"/toweros/edit.*
: > "$T/calls"
tc edit ./rootfs/etc/motd
check 'that file as ./PATH: refused all the same' refused 'site/rootfs/etc/motd.tower-config.tmp'
check '...the file as it was' eq "$(cat "$SITE/rootfs/etc/motd")" hello
t edit-shared-leftover-alias
# vfat looks a name up with its case and trailing dots aside, and by its 8.3 name too: an edit of the file a kept
# leftover holds, or of the leftover itself, under another of its names is refused all the same (compared as files,
# not as names; a hard link stands in for the alias). Else it would write the leftover's clusters, or free them
world
mkdir -p "$SITE/rootfs/etc"
echo hello > "$SITE/rootfs/etc/motd"
cp "$SITE/rootfs/etc/motd" "$SITE/rootfs/etc/motd.tower-config.tmp"
ln "$SITE/rootfs/etc/motd" "$SITE/rootfs/etc/Motd"
ln "$SITE/rootfs/etc/motd.tower-config.tmp" "$SITE/rootfs/etc/motdto-1"
editor 'echo bye > "$1"'
for p in rootfs/etc/Motd rootfs/etc/motdto-1; do
	rm -rf "$TW_RUN"/toweros/edit.*
	: > "$T/calls"
	tc edit "$p"
	check "$p: refused, nothing written" refused \
		"site/rootfs/etc/motd.tower-config.tmp names site/rootfs/etc/motd's clusters, a cut write's second name \\[E30\\]"
	check '...the file as it was' eq "$(cat "$SITE/rootfs/etc/motd")" hello
	check '...the leftover as it was' eq "$(cat "$SITE/rootfs/etc/motd.tower-config.tmp")" hello
	check '...no other tmp made' eq "$(find "$SITE" -name "${p##*/}.tower-config.tmp")" ''
	check '...the copy kept' test -f "$(copy "${p##*/}")"
done
t leftover-ignored
# status, diff and boot leave a leftover out, as they leave macOS's junk out
world
cp "$SITE/system.conf" "$SITE/system.conf.tower-config.tmp"
echo junk > "$SITE/x.tower-config.tmp"
tc status
check 'status: as live' eq "$(tail -n 1 "$T/work/out")" 'site: as live'
tc diff
check 'diff: no output' eq "$(cat "$T/work/out")" ''
tc boot
check 'boot: rc 0' eq "$rc" 0
check "boot: the layer's site source holds no leftover" eq "$(lsd "$T/work/lb.root/etc/toweros/site")" 'system.conf '

# ================================================================ boot
t boot-writes-trial
world
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
tc boot
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW (trial)"
# a site/ that differs from what the running generation was built from (after a fallback, the failed change is still
# there): a notice, not a refusal
check 'site/ differs from the running source: the notice' has "$T/work/out" \
	"^note: site/ differs from what $RUN was built from: $NEW carries the difference (tower-config diff shows it)\$"
check 'built from site/' eq "$(cat "$T/work/lb.conf")" "$CONF
name2 = u"
check 'on the running base' eq "$(cat "$T/work/lb.base")" "$B1"
check 'GENID: gen_mint, --id' called_like "^lb .* --id $NEW\$"
check 'the entry: a trial, +3' test -f "$E/$NEW+3.conf"
check 'entries: the running one, its fallback, the new trial' \
	eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'the entry boots B1 and the new layer' \
	eq "$(entry_conf "$NEW" "intel_iommu=on $BOPTS" "$B1")" "$(cat "$E/$NEW+3.conf")"
check 'gen/<id>: the layer, base, SHA256SUMS' eq "$(lsd "$G/$NEW")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
check '...on B1' eq "$(cat "$G/$NEW/base")" "$B1"
check 'no base copied' eq "$(lsd "$V")" "$B0 $B1 "
check "the new module's dataset made" called 'zfs create nvme/sys/samba'
check 'the dataset before the stick write' before_like '^zfs create' 'remount,rw'
check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
check 'no scratch left' scratch_clean
check 'site/ untouched' eq "$(cat "$SITE/system.conf")" "$CONF
name2 = u"
check 'logged' logged "toweros-config: next boot: $NEW (trial)"
for sig in HUP:129 INT:130 QUIT:131 TERM:143; do
	t "boot-signal-after-entry[${sig%:*}]"
	# a Ctrl-C, a Ctrl-\, a dropped session or a TERM to the group once the entry is written: the run says its last
	# line, rc 0
	world
	printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
	stub sync "$(siggrp "$NEW" "${sig%:*}")"
	tcgroup boot
	check 'the signal came' test -e "$T/work/sent"
	check 'rc 0' eq "$rc" 0
	check 'the last line' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW (trial)"
	check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
	check 'no scratch left' scratch_clean
	t "boot-signal-before-entry[${sig%:*}]"
	# ...before it: the writer's signal code passes on (a Ctrl-\'s too: the write aborts, not finishes), no entry, the
	# stick ro again, no scratch left
	world
	printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
	stub sync "$(siggrp_tmp "$NEW" "${sig%:*}")"
	tcgroup boot
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no entry' not test -e "$E/$NEW+3.conf"
	check 'no last line' not has "$T/work/out" '^next boot'
	check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
	check 'no scratch left' scratch_clean
	t "boot-signal-amid-build[${sig%:*}]"
	# ...or while layer-build runs: the signal's code (a Ctrl-\ as a Ctrl-C), no line saying it failed, nothing
	# written, no scratch left
	world
	printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
	stub lb "$(sigbuild "${sig%:*}")
$FAKELB"
	tcgroup boot
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no failure line' not has "$T/work/err" '^tower-config: '
	check 'nothing written' untouched
	check 'no dataset made' not called_like '^zfs create'
	check 'no scratch left' scratch_clean
done
t boot-build-signalled
# the build alone gets a signal (its subshell, not this run: a kill of it by hand, say): its code passes on, said and
# logged
world
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
stub lb "kill -TERM \$PPID
$FAKELB"
tc boot
check 'rc 143' eq "$rc" 143
check 'said' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the build of site/ on $B1 was ended by a signal (rc 143): nothing written"
check '...logged' logged "toweros-config: failed: the build of site/ on $B1 was ended by a signal (rc 143)"
check 'nothing written' untouched
check 'no scratch left' scratch_clean
t boot-stop-keys-ignored
# a Ctrl-Z (TSTP), or a tty access from the background (TTIN, TTOU), cannot stop the write, the stick rw and its lock
# held: from the write on, ignored with HUP, INT, QUIT and TERM, in this run and in its writer; the build and the
# datasets before it run with them at their defaults. SIGIGN: a stub's lines that keep its own SigIgn mask in
# $T/work/WHO.sigign and tower-config's (tcgroup's: its process group's leader) in $T/work/tc.sigign
SIGIGN='sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$$/status" > "$T/work/$who.sigign"
sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$(cut -d" " -f5 /proc/$$/stat)/status" > "$T/work/tc.sigign"'
world
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
stub zfs "who=zfs
$SIGIGN"'
case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" ;;
create) exit 0 ;;
*) exit 1 ;;
esac'
stub sync "who=write
$SIGIGN"
tcgroup boot
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW (trial)"
for n in 20 21 22; do
	check "the write: signal $n ignored" sigign write "$n"
	check '...in this run too' sigign tc "$n"
	check '...the datasets before it: at its default' not sigign zfs "$n"
done
check '...and HUP, as before' sigign write 1
t boot-dry-run-writes-nothing
world
tc boot --dry-run
check 'rc 0' eq "$rc" 0
check 'built' called_like "^lb .* --id $NEW\$"
check 'says what it would write' \
	eq "$(tail -n 1 "$T/work/out")" "dry run: would write gen/$NEW/ and $NEW+3.conf on base $B1, the next boot's trial; nothing written"
check 'no stick write' untouched
check 'never remounted' not called_like 'remount'
check 'no zfs create' not called_like '^zfs create'
check 'no scratch left' scratch_clean
t boot-twice-replaces
# two boots before a reboot: the second replaces the first's untried trial
world
tc boot
check 'first: rc 0' eq "$rc" 0
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
tc boot
check 'second: rc 0' eq "$rc" 0
check 'second: the next id' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW2 (trial)"
check 'one trial left, the second' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW2+3.conf "
check "the first one's generation pruned" eq "$(lsd "$G")" "$OLD $RUN $NEW2 "
t boot-base-on-stick
world
tc boot --base "$B0"
check 'rc 0' eq "$rc" 0
check 'site/ as running: no notice' not has "$T/work/out" '^note: '

check 'built on B0' eq "$(cat "$T/work/lb.base")" "$B0"
check 'the entry boots B0' eq "$(entry_conf "$NEW" "intel_iommu=on $BOPTS" "$B0")" "$(cat "$E/$NEW+3.conf")"
t boot-base-not-on-stick-refused
# a base reaches the stick only through tower-update, which checks it (its release build, its sums)
world
mkbase "$TW_HDDSRC/$BN" "$BN"
tc boot --base "$BN"
check 'refused, pointing at tower-update' refused "base $BN is not on the stick: install it with tower-update $BN"
check 'no build' not called_like '^lb '
t boot-site-refused
world
printf '%s\nbogus = 1\n' "$CONF" > "$SITE/system.conf"
tc boot
check 'refused: site/ does not build' refused "site/ does not build on $B1: nothing written"
check "the layer's line first" eq "$(sed -n 1p "$T/work/err")" 'system.conf: [host] bogus: unknown key'
t boot-pending-trial-refused
# a trial bless has not judged yet (booted once) is never replaced
world
stickgen "$TRY" "$B1" +2-1
tc boot
check 'rc 2' eq "$rc" 2
check "gen_install's line" has "$T/work/err" "^gen: a trial is pending: $TRY+2-1.conf"
check 'no entry for the new id' not test -e "$E/$NEW+3.conf"
check 'no scratch left' scratch_clean
t boot-note-names-live
# after a kept switch the live generation is the switch's: site/ is held to its source, and the note names it
world
motd
enter switch
check 'switch: kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
echo 'name2 = u' >> "$SITE/system.conf"
tc boot
check 'rc 0' eq "$rc" 0
check 'the note names the live generation' has "$T/work/out" \
	"^note: site/ differs from what $NEW was built from: $NEW2 carries the difference (tower-config diff shows it)\$"
check 'next boot: the new trial' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW2 (trial)"
t boot-no-pool-refused
# without the nvme pool bless fails the trial, which would take the host back to the settings the change repairs:
# refused before the build, --dry-run too, saying the order; once tower-init made the pool, the same command writes
NOPOOL='the nvme pool is not imported, and bless fails any trial without it: run tower-init (on a machine set up before: zpool import -N nvme), then'
NODISK='; if neither sees the disks, check [passthrough] ids: correcting them takes a new stick (README §4)'
world
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
nopool
for a in '' ' --dry-run' " --base $B0"; do
	# shellcheck disable=SC2086 # the option and its value are words
	tc boot $a
	check "boot$a: refused" refused "$NOPOOL tower-config boot${a#" --dry-run"}, then reboot$(echo "$NODISK" | sed 's/\[/\\&/')\$"
	check '...no build' not called_like '^lb '
	check '...nothing on stdout' eq "$(cat "$T/work/out")" ''
done
check 'logged' logged "toweros-config: refused: $NOPOOL"
rm "$T/stub/zpool.rc"
pool "$POOL"
tc boot
check 'after tower-init: rc 0' eq "$rc" 0
check '...the trial' eq "$(tail -n 1 "$T/work/out")" "next boot: $NEW (trial)"
t boot-init-cut-refused
# a tower-init cut before the last dataset bless wants: a trial would fail its L2 as surely
for ds in nvme "$(printf 'nvme\nnvme/sys')" "$(printf 'nvme\nnvme/sys\nnvme/sys/qemu\nnvme/sys/libvirt')"; do
	world
	pool "$ds"
	tc boot
	check "after $(echo "$ds" | tail -n 1): refused" refused \
		'the nvme pool lacks nvme/sys/log, and bless fails any trial without its state datasets: .*, then tower-config boot, then reboot$'
	check '...no build' not called_like '^lb '
done
t boot-pool-suspended
# a pool that is there but cannot be asked (suspended: zpool list finds it, zfs list fails for every dataset) is not
# refused: a reboot may import it whole again, and the trial then passes. As before the refusal: rc, lines and trial
world
printf '%s\nname2 = u\n' "$CONF" > "$SITE/system.conf"
pool ''
tc boot
check 'rc 0' eq "$rc" 0
check 'stdout' eq "$(sed 's|into /.*|into OUT|' "$T/work/out")" \
	"gen: built the layer of $NEW on $B1 into OUT
note: site/ differs from what $RUN was built from: $NEW carries the difference (tower-config diff shows it)
gen: wrote $NEW+3.conf (base $B1)
next boot: $NEW (trial)"
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'the entry, a +3 trial' test -e "$E/$NEW+3.conf"
t edit-no-pool
# edit writes site/ only: it needs no pool
world
nopool
editor 'echo "name2 = u" >> "$1"'
tc edit
check 'rc 0' eq "$rc" 0
check 'written' eq "$(cat "$SITE/system.conf")" "$CONF
name2 = u"
t boot-usage-refused
world
tc boot --base
check 'refused: --base needs an id' refused 'usage: tower-config'
tc boot now
check 'refused: an unknown word' refused 'usage: tower-config'
t boot-while-pending-refused
# a switch pending: its confirm is the one stick write allowed, so boot refuses before it builds
world
motd
tc switch
check 'switch: left pending, rc 3' eq "$rc" 3
echo 'name2 = u' >> "$SITE/system.conf"
live_timer
: > "$T/calls"
tc boot
check 'refused' refused "a switch is pending ($NEW): tower-config confirm keeps it, or wait for the reboot\$"
check 'no build' not called_like '^lb '
check 'still pending' eq "$(cat "$SWD/id")" "$NEW"
rm "$SWD/timer"
tc boot
check 'no timer (it gave up, or was killed): refused, no reboot promised' \
	refused "a switch is pending ($NEW): tower-config confirm keeps it; no timer: reboot to end it\$"

# ================================================================ switch
t switch-trial-running-refused
# the boot is a trial bless has not judged yet (sd-boot reports the entry as <id>.conf, R25)
world
motd
stickgen "$TRY" "$B1" +2-1
fx_efivar LoaderEntrySelected "$TRY.conf"
: > "$T/calls"
tc switch
check 'refused: a trial runs' \
	swrefused "$TRY is a trial bless has not kept yet: wait for bless, which judges it within about ten minutes of its boot\$"
check 'no build' not called_like '^lb '
# (tower-config boot is no way out: it refuses such a boot too)
tc boot
check 'boot refuses too' eq "$rc" 2
check "...gen_install's line" has "$T/work/err" "^gen: a trial is pending: $TRY+2-1.conf"
t switch-pending-refused
world
motd
mkdir -p "$SWD"
echo "$NEW2" > "$SWD/id"
: > "$SWD/applied"
live_timer
tc switch
check 'refused: one is pending' refused "a switch is pending ($NEW2): tower-config confirm keeps it\$"
check 'no build' not called_like '^lb '
check 'no timer' not called_like '^setsid'
check 'the state dir as it was' eq "$(lsd "$SWD")" 'applied id timer '
check 'the live root as it was' cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest"
rm "$SWD/timer"
tc switch
check 'its timer gone: refused, no reboot promised' \
	refused "a switch is pending ($NEW2): tower-config confirm keeps it; no timer: reboot to end it\$"
t switch-pending-under-lock-refused
# a switch made pending between the first check and the lock (the flock stub makes it, its timer tower-config's own
# process): the check under the lock refuses, before the build
world
motd
stub flock 'case $* in "-n 9")
	[ -d "$TW_RUN/toweros/switch" ] || { mkdir -p "$TW_RUN/toweros/switch" && echo "'"$NEW2"'" > "$TW_RUN/toweros/switch/id" &&
		: > "$TW_RUN/toweros/switch/applied" && { '"$ANNOUNCE"'; }; } ;;
esac'
tc switch
check 'refused: one is pending' refused "a switch is pending ($NEW2): tower-config confirm keeps it\$"
check '...found under the lock' called 'flock -n 9'
check 'no build' not called_like '^lb '
check 'no timer' not called_like '^setsid'
check 'the state dir as the other switch made it' eq "$(lsd "$SWD")" 'applied id timer '
t switch-no-next-boot-refused
# every versioned entry exhausted between the first check and the lock (the flock stub renames each to +0-3): nothing
# would boot next, so nothing to reboot into: refused before the build
world
motd
stub flock 'case $* in "-n 9")
	for f in "$TW_STICK"/loader/entries/toweros-*.conf; do PATH=$REALPATH mv "$f" "${f%.conf}+0-3.conf"; done ;;
esac'
tc switch
check 'refused: rc 2' eq "$rc" 2
check '...the line' eq "$(tail -n 1 "$T/work/err")" \
	'tower-config: no entry on the stick would boot next: a switch left unconfirmed would have nothing to reboot into'
check 'no build' not called_like '^lb '
check 'the live root as it was' cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest"
check 'no state dir' not test -e "$SWD"
check 'no timer' not called_like '^setsid'
t switch-uptime-unreadable-refused
# no uptime to arm a deadline by: refused before the state dir, nothing written
world
motd
echo x > "$TW_PROC/uptime"
tc switch
check 'refused' swrefused "cannot read the uptime in $TW_PROC/uptime: no timer could be armed; nothing written\$"
check '...after the build' called_like '^lb '
for v in none x 'a b' ''; do
	t "switch-nonce-unreadable-refused[$v]"
	# no nonce to tell this switch's timer from a late one of a switch dropped before (the kernel's uuid does not
	# read, or is no uuid): refused before the state dir, nothing written
	world
	motd
	case $v in
	none) rm "$TW_PROC/sys/kernel/random/uuid" ;;
	*) printf '%s\n' "$v" > "$TW_PROC/sys/kernel/random/uuid" ;;
	esac
	tc switch
	check "refused ($v)" swrefused \
		"cannot read a uuid in $TW_PROC/sys/kernel/random/uuid: no timer could be armed; nothing written\$"
done
t switch-lock-held-refused
world
motd
stub flock 'exit 1'
tc switch
check 'refused: another writer' swrefused 'another stick writer is running'
check 'no build' not called_like '^lb '
t switch-lock-unopenable-refused
# the lock file cannot be opened: busybox ash would exit at a failed exec redirection, past the refusal
world
motd
mkdir -p "$TW_RUN/toweros/stick.lock"
tc switch
check 'refused, with its line' swrefused 'another stick writer is running (cannot open the lock)$'
check 'no build' not called_like '^lb '
t switch-no-setsid-refused
# no setsid: no timer could be armed, so nothing is written
world
motd
nosetsid
_path=$PATH
PATH=$T/bin:$T/nos
tc switch
PATH=$_path
check 'refused' swrefused 'setsid is missing: no timer could be armed; nothing written$'
t switch-timer-late
# the timer announces itself after a while (its libraries loading): the switch polls for it, and writes nothing live
# before it
world
motd
stub setsid "$EFFECTS
{ '$SLEEP_BIN' 0.5; $ANNOUNCE; } > /dev/null 2>&1 &"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'polled' called 'sleep 0.1'
check '...every poll before the first live write' \
	eq "$(sed -n '/tower-switch\.tmp/,$p' "$T/calls" | grep -c '^sleep 0\.1$')" 0
check 'applied' test -e "$SWD/applied"
t switch-timer-not-started
# setsid starts nothing (no announcement in 5 s), then a timer whose pid is not alive: each time the switch is
# dropped (renamed away, then removed) before any live write, rc 1
world
motd
nowait
passthru mv
stub setsid 'exit 0'
tc switch
check 'failed, nothing written, no reboot' \
	swfailed 'the timer did not start within 5 s, so nothing was applied: nothing written, and no reboot comes$'
check 'polled for 5 s: 50 times 0.1 s' eq "$(ncalls '^sleep 0\.1$')" 50
check 'the state dir renamed away, then removed' called_like "^mv -T $SWD $SWD\.dropped\.[0-9]*\$"
check '...nothing left of it' eq "$(lsd "$TW_RUN/toweros")" 'stick.lock '
check 'no write' not called_like '^mv .*tower-switch.tmp'
check 'no effects' not called_like '^rc-service'
stub setsid "echo 2147483646 > '$SWD/timer'"
tc switch
check 'a dead pid: failed alike' \
	swfailed 'the timer did not start within 5 s, so nothing was applied: nothing written, and no reboot comes$'
check '...nothing left of it' eq "$(lsd "$TW_RUN/toweros")" 'stick.lock '
check '...no write' not called_like '^mv .*tower-switch.tmp'
stub setsid 'exit 0'
stub rm "$RMDROPPED"
tc switch
check 'renamed away, it cannot be removed: failed, said so, and no switch pends (nothing reboots)' \
	swfailed "the timer did not start within 5 s, so nothing was applied: $LEFTOVER"
t switch-dropped-dir-busy
# the dropped switch's renamed dir cannot be removed at once (a late timer's announcement landed in it while rm -rf
# ran): removed after a nap, and the run says what a drop says
world
motd
nowait
stub setsid 'exit 0'
stub rm "case \$* in *'$SWD.dropped.'*) [ -e '$T/work/rm1' ] || { : > '$T/work/rm1'; exit 1; } ;; esac
PATH=\$REALPATH exec rm \"\$@\""
tc switch
check 'dropped as ever' \
	swfailed 'the timer did not start within 5 s, so nothing was applied: nothing written, and no reboot comes$'
check '...removed at the second try, after a nap' \
	in_order "^rm -rf $SWD\\.dropped\\." '^sleep 1$' "^rm -rf $SWD\\.dropped\\."
check '...nothing left of it' eq "$(lsd "$TW_RUN/toweros")" 'stick.lock '
t switch-other-trial-refused
# tower-update's trial of another base: the switch would replace it, so it refuses before any write
world
motd
stickgen "$TRY" "$B0" +3
: > "$T/calls"
tc switch
check 'refused: a trial of another base, which a boot on that base replaces' \
	swrefused "a trial is pending: $TRY+3.conf: reboot into it first, or replace it with tower-config boot --base $B0\$"
check 'no build' not called_like '^lb '
stickgen "$TRY" "$B1" +2-1
rm "$E/$TRY+3.conf"
tc switch
check 'refused: a trial of the running base that booted once, which no boot replaces' \
	swrefused "a trial is pending: $TRY+2-1.conf: reboot into it first\$"
t switch-other-trial-way-out
# the command that refusal names works: the trial of the other base is replaced; a plain boot's refuses
world
motd
stickgen "$TRY" "$B0" +3
tc boot
check 'boot on the running base: refused' has "$T/work/err" "^gen: a trial is pending: $TRY+3.conf"
tc boot --base "$B0"
check 'boot --base: rc 0' eq "$rc" 0
check '...the trial replaced' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
for tw in "$E/$RUN.conf:$E/$RUN.conf.tmp:loader/entries/$RUN.conf.tmp" "$G/$OLD:$G/$OLD.tmp:gen/$OLD.tmp"; do
	t "switch-twin-refused[${tw##*:}]"
	# a twin on the stick: the confirm (gen_install --switch) would refuse it after the live apply, and the change go
	# with the reboot, so the switch refuses first, under the lock, before the build: gen.sh's gen_twins, its way out
	world
	motd
	cp -r "${tw%%:*}" "$(printf '%s' "$tw" | cut -d: -f2)"
	tc switch
	check 'refused: the twin said' swrefused "a twin on the stick, nothing written: ${tw##*:} holds the very"
	check '...with the way out' has "$T/work/err" 'On the pulled stick, run fsck\.vfat -r'
	check 'under the lock' called 'flock -n 9'
	check 'no build' not called_like '^lb '
done
t switch-twins-each-a-line
# two twins: each its own refusal line, on stderr and in the kernel log, every record at most 1024 bytes (/dev/kmsg
# drops a longer write whole)
world
motd
cp "$E/$RUN.conf" "$E/$RUN.conf.tmp"
cp -r "$G/$OLD" "$G/$OLD.tmp"
tc switch
check 'refused' swrefused 'a twin on the stick, nothing written: '
check 'two lines on stderr, one a twin' \
	eq "$(grep -c '^tower-config: a twin on the stick, nothing written: [^ ]* holds the very ' "$T/work/err")" 2
check 'two records' eq "$(grep -c 'toweros-config: refused: a twin on the stick, nothing written: [^ ]* holds the very ' "$TW_KMSG")" 2
check 'every record whole' whole
t switch-nothing-refused
world
tc switch
check 'refused: site/ is what runs' swrefused "site/ holds what $RUN runs: nothing to switch"
check 'no build' not called_like '^lb '
t switch-reboot-refused
world
motd
printf '%s\ncmdline = quiet\n' "$CONF" > "$SITE/system.conf"
tc switch
check 'refused, offering a boot' swrefused 'the change takes a reboot: tower-config boot writes it for the next boot$'
check "the classification's line first" eq "$(sed -n 1p "$T/work/err")" 'switch: the kernel command line changes'
check 'built on the running base' eq "$(cat "$T/work/lb.base")" "$B1"
t switch-hand-edit-refused
# etc/motd is new to the layer: the live one should be the base's, and it was edited by hand
world
motd
echo mine > "$T/etc/motd"
tc switch
check 'refused, naming the file' \
	swrefused 'edited by hand: /etc/motd: tower-config switch --force overwrites them, or edit site/ to match$'
check 'the hand edit stays' eq "$(cat "$T/etc/motd")" mine
t switch-unwritable-refused
# a write the apply could not make (the live etc/x a link, where the change lays a directory): refused before anything
# is written, --force or not, and before the hand-edit check, whose --force could not make it either
world
motd
mkdir -p "$SITE/rootfs/etc/x" "$T/work/elsewhere" && echo y > "$SITE/rootfs/etc/x/y"
ln -s "$T/work/elsewhere" "$T/etc/x"
for f in '' --force --dry-run; do
	tc switch $f
	check "refused ($f)" swrefused \
		'the live root cannot take the change (the lines above): tower-config boot writes it for the next boot$'
	check "...sw_writable's lines first ($f)" eq "$(head -n 2 "$T/work/err")" "$(printf '%s\n' \
		'switch: cannot write /etc/x: it is a link' 'switch: cannot write /etc/x/y: /etc/x is a link')"
	check "...nothing through the link ($f)" eq "$(ls -A "$T/work/elsewhere")" ''
done
rm "$TW_PROC/self/mounts"
tc switch
check 'the mounts cannot be read: refused' \
	swrefused 'cannot check that the live root takes the change (the line above): nothing written$'
check '...the line first' eq "$(sed -n 1p "$T/work/err")" 'switch: cannot read the state mounts'
t switch-hand-edit-unchecked-refused
# the live files cannot be held to what the running generation laid (the base's copy of a new path cannot be
# unpacked: the base's second unpack, the build's being the first): refused, --force or not
world
motd
stub zstd 'case $2 in */rootfs.cpio.zst)
	n=$(($(cat "$T/work/nzstd" 2> /dev/null || echo 0) + 1)); echo "$n" > "$T/work/nzstd"
	[ "$n" -lt 2 ] || exit 1 ;;
esac
case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
tc switch --force
check 'refused' swrefused 'cannot check the live files for hand edits (the line above): nothing written$'
check "sw_hand_edits's line" grep -qx "switch: cannot unpack $V/$B1/rootfs.cpio.zst" "$T/work/err"
check 'the live motd as it was' eq "$(cat "$T/etc/motd")" "welcome to $B1"
t switch-duration-bad
world
motd
for w in 5s 9s 61m 3601s 0m 2 m 1h 2x 's' -1m 99999999999999999999m; do
	tc switch --confirm-within "$w"
	check "refused: --confirm-within $w" swrefused "--confirm-within $w: give <n>s or <n>m, from 10s to 60m\$"
done
check 'never built' not called_like '^lb '
tc switch --confirm-within
check 'refused: no DURATION' swrefused 'usage: tower-config'
tc switch --now
check 'refused: an unknown word' swrefused 'usage: tower-config'

t switch-dry-run
world
motd
tc switch --dry-run
check 'rc 0' eq "$rc" 0
check 'the line' eq "$(tail -n 1 "$T/work/out")" "dry run: $RUN → $NEW: 5 paths, file /etc/motd; nothing written"
check 'built' called_like "^lb .* --id $NEW\$"
check 'nothing written to the stick' untouched
check 'no state dir' not test -e "$SWD"
check 'no timer' not called_like '^setsid'
check 'the live root untouched: its motd' eq "$(cat "$T/etc/motd")" "welcome to $B1"
check '...its layer manifest' cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest"
check 'no scratch left' scratch_clean
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t switch-pending-no-tty
# no Enter can come (a dropped session, ssh without a tty): the switch is live, left pending, the timer armed
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
# mv as it is, and into fd9 when one of the apply's renames holds an fd 9; the apply's first rename notes whether the
# applying line was out before it
stub mv 'case $* in *.tower-switch.tmp*) [ ! -e "/proc/$$/fd/9" ] || echo "mv $*" >> "$T/work/fd9"
	[ -e "$T/work/applying" ] || grep -c "^applying " "$T/work/out" > "$T/work/applying" ;; esac
PATH=$REALPATH exec mv "$@"'
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'left pending: the last line' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
# (the reboot comes the window after the prompt; until then the timer stands at the window plus the apply's allowance,
# which a slow effect may move later, so that AT is no bound: the line says it as it stands)
check 'before the apply, the line that says what comes' has "$T/work/out" \
	"^applying $RUN → $NEW: 6 paths, foo start, file /etc/motd; unless kept, the host reboots into $RUN 2 min after the prompt that follows (its timer stands at $AT for now)\$"
check '...out before its first write' eq "$(cat "$T/work/applying")" 1
check "...its time the deadline as armed then: the window + the apply's allowance" \
	at_within 420 "$(sed -n 's/^applying .* stands at \([0-9:]*\) for now)$/\1/p' "$T/work/out")"
check '...logged' logged "toweros-config: applying $RUN → $NEW: 6 paths, foo start, file /etc/motd; unless kept"
check '...before the effects'"'"' lines' awk '/^applying / { a = NR } /^switch: start foo: ok$/ { b = NR }
	END { exit !(a && b && a < b) }' "$T/work/out"
check '...no line was typed: no hint' not has "$T/work/out" '^only an empty line'
check 'the summary' has "$T/work/out" "^$RUN → $NEW: 6 paths, foo start, file /etc/motd\$"
check '...logged' logged "toweros-config: $RUN → $NEW: 6 paths"
check 'the prompt' has "$T/work/out" "^press Enter within 2 min to keep it; otherwise the host reboots into $RUN\$"
check 'the effects said' has "$T/work/out" '^switch: start foo: ok$'
check "...logged as this run's, from the effects' own sh" logged '^<4>toweros-config: start foo: ok$'
check 'the state dir: every file' eq "$(lsd "$SWD")" 'applied at base deadline from gen id live nonce plan stage timer '
check '...id' eq "$(cat "$SWD/id")" "$NEW"
check '...nonce: the kernel'"'"'s random uuid, this switch'"'"'s alone' eq "$(cat "$SWD/nonce")" "$UUID"
check '...live' eq "$(cat "$SWD/live")" "$RUN"
check '...from' eq "$(cat "$SWD/from")" "$RUN"
check '...base: the stick'"'"'s' eq "$(cat "$SWD/base")" "$V/$B1"
check '...at' grep -qx "$AT" "$SWD/at"
check '...gen: the layer, as gen_install takes it' eq "$(lsd "$SWD/gen")" \
	'SHA256SUMS base layer.cpio.zst layer.manifest '
check '...stage: the layer unpacked' cmp -s "$SWD/stage/etc/toweros/layer.manifest" "$SWD/gen/layer.manifest"
check '...plan' has "$SWD/plan" '^write new f etc/motd$'
# one second more: the uptime's whole seconds may be most of a second short of it, and the timer must never fire
# before the prompt's window ends
check 'the timer armed with the apply'"'"'s allowance: uptime 60 + 120 + 300 + 1' eq "$(cat "$T/work/dl.armed")" 481
check '...re-armed at the prompt: uptime + the window + 1' eq "$(cat "$SWD/deadline")" 181
check 'no tmp left' eq "$(ls -d "$SWD".tmp "$SWD"/*.tmp 2> /dev/null)" ''
check 'the state dir, then the timer, then the first live write' \
	in_order "^mv -T $SWD.tmp $SWD\$" '^setsid ' '^mv .*tower-switch.tmp'
check 'the timer: sw_timer on the state dir and its nonce, the library its $1, forked out by a second setsid' \
	called_like "^setsid setsid sh -c .* sh $TW_LIB sw_timer $SWD $UUID\$"
check '...its sh sources switch-timer.sh beside lib.sh' called_like '^setsid setsid sh -c .*/switch-timer\.sh" .* sw_timer '
check '...and no other library (the timer needs lib.sh and its own part alone)' \
	not grep -qE '^setsid setsid sh -c .*/(gen|site|switch|layer)\.sh" .* sw_timer ' "$T/calls"
check '...the effects, every library' \
	called_like '^setsid sh -c .*/gen\.sh" .*/site\.sh" .*/switch\.sh" .* sw_effects '
check '...it starts with HUP, INT and TERM at their defaults (sw_timer ignores HUP itself; kill PID ends it)' \
	not sigign timer 1
check '...INT' not sigign timer 2
check '...TERM' not sigign timer 15
check 'the effects: sw_effects (the plan, the live root, the dir, the window + the allowance), in their own session' \
	called_like "^setsid sh -c .* sh $TW_LIB sw_effects $SWD/plan $T/* $SWD 420\$"
check "...so a service starts outside tower-config's session, out of the terminal's reach" test -s "$T/work/rc.sid"
check "...not tower-config's" test "$(cat "$T/work/rc.sid")" != "$(cat "$T/work/tc.sid")"
check 'the effects after the writes' in_order '^mv .*tower-switch.tmp' '^rc-service foo start$'
check 'the live etc/motd is the new one' eq "$(cat "$T/etc/motd")" hello
check 'the live layer manifest is the new one' cmp -s "$T/etc/toweros/layer.manifest" "$SWD/gen/layer.manifest"
check 'the live id is the new one' eq "$(manifest_get TOWEROS_ID)" "$NEW"
check 'neither the timer, the apply nor a service holds the stick lock' not test -e "$T/work/fd9"
check 'a service starts with PIPE at its default, as at boot (OpenRC keeps an ignored one ignored)' not sigign rc 13
check '...HUP, INT and TERM too (openrc-run catches INT and TERM whatever it inherits)' not sigign rc 1
check '...INT' not sigign rc 2
check '...TERM' not sigign rc 15
check 'nothing on the stick' untouched
check 'no scratch left' scratch_clean
t switch-summary-restarts
# the summary names each service the plan restarts, restart-full's as restart's: it runs a restart
world
motd
printf '%s\nrec = restart-full m foo /etc/motd\nrec = restart m bar /etc/motd\n' "$CONF" > "$SITE/system.conf"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'the summary' has "$T/work/out" "^$RUN → $NEW: 6 paths, foo restart, bar restart, file /etc/motd\$"
check 'foo restarted' called 'rc-service foo restart'
t switch-hup-amid-apply
# a dropped session: SIGHUP to the whole foreground group (tower-config, its subshells, the tool running) amid the live
# writes, and SIGHUP and SIGINT (a Ctrl-C) to it amid the effects. Ignored there: the writes finish; the effects run in
# a session of their own, which neither reaches (openrc-run would abort a start on an INT); applied is made, the
# switch stays pending
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub mv "case \$* in *.tower-switch.tmp*) $HUP ;; esac
PATH=\$REALPATH exec mv \"\$@\""
stub rc-service "$HUPTC
$INTTC
cut -d' ' -f5 /proc/\$\$/stat > '$T/work/rc.pgrp'"
tcgroup switch
check 'rc 3: left pending' eq "$rc" 3
check 'the HUPs were sent amid the writes and the effects' in_order '^mv .*tower-switch.tmp' '^rc-service foo start$'
check "...the service ran on after them" test -s "$T/work/rc.pgrp"
check "...outside the group they went to" test "$(cat "$T/work/rc.pgrp")" != "$(cat "$T/work/tc.pgrp")"
check 'applied' test -e "$SWD/applied"
check '...not failed' not test -e "$SWD/failed"
check 'every write made: the live layer manifest is the new one' \
	cmp -s "$T/etc/toweros/layer.manifest" "$SWD/gen/layer.manifest"
check 'the live etc/motd is the new one' eq "$(cat "$T/etc/motd")" hello
check 'the effect said' has "$T/work/out" '^switch: start foo: ok$'
check 'left pending' has "$T/work/out" '^pending: '
check 'no scratch left' scratch_clean
t switch-stop-keys-ignored
# a Ctrl-Z (TSTP) or a tty access from the background (TTIN, TTOU) cannot stop the run amid its live writes: ignored
# from the state dir on, as HUP, INT, QUIT and TERM; the timer and the services start with them at their defaults, and
# they are at their defaults again at the prompt (its read of DIR/at)
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub mv "case \$* in *.tower-switch.tmp*) sed -n 's/^SigIgn:[[:space:]]*//p' /proc/\$\$/status > '$T/work/apply.sigign' ;; esac
PATH=\$REALPATH exec mv \"\$@\""
stub cat "for a; do :; done
[ \"\$a\" != '$SWD/at' ] || sed -n 's/^SigIgn:[[:space:]]*//p' /proc/\$\$/status > '$T/work/prompt.sigign'
PATH=\$REALPATH exec cat \"\$@\""
tc switch
check 'rc 3: left pending' eq "$rc" 3
for n in 20 21 22; do
	check "the apply's writes: signal $n ignored" sigign apply "$n"
	check "...the timer's: at its default" not sigign timer "$n"
	check "...a service's: at its default" not sigign rc "$n"
	check "...at the prompt: at its default" not sigign prompt "$n"
done
t switch-hup-before-timer
# SIGHUP between the state dir's rename and the timer's start: ignored, the timer is armed (else a pending switch that
# nothing reboots, which boot and tower-update refuse until a reboot)
world
motd
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
[ \"\$*\" != '-T $SWD.tmp $SWD' ] || $HUP"
tcgroup switch
check 'rc 3: left pending' eq "$rc" 3
check 'the timer armed after the HUP' in_order "^mv -T $SWD.tmp $SWD\$" '^setsid '
check 'applied' test -e "$SWD/applied"
t switch-build-failed
# the build fails (not a refusal): rc 1 before any live write, said so
world
motd
stub lb 'echo "layer: cannot copy the base root" >&2; exit 1'
tc switch
check 'failed, nothing written, no reboot' \
	swfailed "the build of site/ on $B1 failed (rc 1): nothing written, and no reboot comes\$"
check 'no timer' not called_like '^setsid'
t switch-build-signalled
# the build alone gets a signal (its subshell, not this run: a kill of it by hand, say): its code passes on, said and
# logged; nothing written
world
motd
stub lb "kill -TERM \$PPID
$FAKELB"
tc switch
check 'rc 143' eq "$rc" 143
check 'said' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the build of site/ on $B1 was ended by a signal (rc 143): nothing written, and no reboot comes"
check '...logged' logged "toweros-config: failed: the build of site/ on $B1 was ended by a signal (rc 143)"
check 'no switch began' not test -e "$SWD"
check 'no timer' not called_like '^setsid'
check 'nothing written' untouched
check 'no scratch left' scratch_clean
t switch-state-dir-fails
# the pending switch cannot be put in place (its rename fails): its half-made dir removed, rc 1 before any live write
world
motd
stub mv "[ \"\$*\" != '-T $SWD.tmp $SWD' ] || exit 1
PATH=\$REALPATH exec mv \"\$@\""
tc switch
check 'failed, nothing written, no reboot' \
	swfailed "cannot write the pending switch into $SWD.tmp: nothing written, and no reboot comes\$"
check 'no timer' not called_like '^setsid'
check '...no write' not called_like '^mv .*tower-switch.tmp'
t switch-apply-refused
# sw_apply refuses before any write (the new layer's own manifest does not read): the switch is dropped whole, renamed
# first, so that its timer finds no state dir and ends with nothing done
world
motd
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
[ \"\$2\" != '$SWD.tmp/stage' ] || rm -f '$SWD.tmp/stage/etc/toweros/layer.manifest'"
tc switch
check 'rc 2' eq "$rc" 2
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the apply refused (the line above): $RUN → $NEW is dropped; nothing written"
check "the apply's line first" has "$T/work/err" "^switch: cannot read $SWD/stage/etc/toweros/layer.manifest\$"
check 'the timer had been armed' called_like '^setsid '
check 'the state dir renamed away, then removed' called_like "^mv -T $SWD $SWD\.dropped\.[0-9]*\$"
check '...nothing left of it' eq "$(lsd "$TW_RUN/toweros")" 'stick.lock '
check 'the live root untouched' cmp -s "$T/etc/toweros/layer.manifest" "$G/$RUN/layer.manifest"
check '...its motd' eq "$(cat "$T/etc/motd")" "welcome to $B1"
check 'no effects' not called_like '^rc-service'
check 'nothing on the stick' untouched
check 'no scratch left' scratch_clean
stub rm "$RMDROPPED"
tc switch
check 'renamed away, it cannot be removed: failed, said so, and no switch pends (nothing reboots)' \
	swfailed "the apply refused (the line above): $LEFTOVER"
t switch-dataset-made
# a new module's state dataset: made by the effects, the switch applied
world
motd
printf '%s\nds = nvme/sys/foo /var/lib/foo\n' "$CONF" > "$SITE/system.conf"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'in the summary' has "$T/work/out" "^$RUN → $NEW: .*, dataset nvme/sys/foo, "
check 'made' called 'zfs create nvme/sys/foo'
check 'said' has "$T/work/out" '^switch: dataset nvme/sys/foo /var/lib/foo: ok$'
check 'applied' test -e "$SWD/applied"
t switch-dataset-fails
# the dataset cannot be made: the switch fails as a failed apply does (§3.12c: a module's state dataset exists before
# its generation is kept); the other effects still ran, and every line is said
world
motd
printf '%s\nds = nvme/sys/foo /var/lib/foo\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub zfs 'case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" ;;
create) echo "cannot create $2: out of space" >&2; exit 1 ;;
*) exit 1 ;;
esac'
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: a state dataset was not made (the line above): $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check "the effect's line said" has "$T/work/out" '^switch: dataset nvme/sys/foo /var/lib/foo: FAILED (rc 1)$'
check "...zfs's own line passed" has "$T/work/err" '^cannot create nvme/sys/foo: out of space$'
check 'the start of its module skipped' has "$T/work/out" '^switch: start foo: skipped (a state dataset was not made)$'
check '...not run' not called_like '^rc-service foo start'
check 'failed marked' test -e "$SWD/failed"
check '...not applied' not test -e "$SWD/applied"
check '...its deadline brought in: the uptime + 30 s + 1, not the allowance (481)' eq "$(cat "$SWD/deadline")" 91
check '...at with it: 30 s after the run' at_within 30
check 'no prompt' not has "$T/work/out" '^press Enter'
tc confirm
check 'a confirm refuses it' eq "$rc" 2
check '...no entry' not test -e "$E/$NEW+3.conf"
# dsfail BODY: switch-dataset-fails' world, its zfs create stub running BODY before it fails
dsfail() {
	world
	motd
	printf '%s\nds = nvme/sys/foo /var/lib/foo\n' "$CONF" > "$SITE/system.conf"
	stub zfs 'case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" ;;
create) '"$1"'; exit 1 ;;
*) exit 1 ;;
esac'
	tc switch
}
t switch-dataset-fails-no-timer
# ...its timer gone meanwhile (killed, or starved of forks): the line promises no reboot
dsfail "echo 2147483646 1 > '$SWD/timer'"
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: a state dataset was not made (the line above): $RUN → $NEW is not kept; no timer: reboot to end it"
check 'failed marked' test -e "$SWD/failed"
t switch-dataset-fails-rebooting
# ...its timer's reboot begun meanwhile (its mark, the timer alive): said so, no time promised
dsfail ": > '$SWD/rebooting'"
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: a state dataset was not made (the line above): $RUN → $NEW is not kept; the host is rebooting into $RUN"
t switch-rebooting-amid-effects
# the timer's reboot begins amid the effects (an effect slower than the window and the allowance; the timer is
# tower-config's stub here: its mark made, the timer alive): no deadline moves past it, no prompt, rc 1
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub rc-service "case \$2 in status) exit 3 ;; esac
: > '$SWD/rebooting'"
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: too late: $RUN → $NEW is not kept; the host is rebooting into $RUN"
check 'no prompt' not has "$T/work/out" '^press Enter'
check 'no pending line' not has "$T/work/out" '^pending: '
check 'not applied' not test -e "$SWD/applied"
check '...failed marked' test -e "$SWD/failed"
check 'the deadline as the last re-arm before the mark left it' eq "$(cat "$SWD/deadline")" 481
t switch-effects-rearm
# each effect starts with the deadline re-armed (the uptime + the window + the allowance + 1): slow starts (here 300 s
# each, 600 s in all) do not reach the deadline of a switch armed before them. The timer is a stub here: what it would
# read, the deadline and the uptime after each start, is kept in $T/work/ups ("UPTIME DEADLINE")
world
motd
printf '%s\nsvc = foo\nsvc = bar\n' "$CONF" > "$SITE/system.conf"
stub rc-service 'case $2 in status) exit 3 ;; esac
cat "$TW_RUN/toweros/switch/deadline" >> "$T/work/dls"
u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + 300)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
echo "$u $(cat "$TW_RUN/toweros/switch/deadline")" >> "$T/work/ups"'
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'the deadline each start met' eq "$(tr '\n' ' ' < "$T/work/dls")" \
	"$(printf '%s ' $((60 + 420 + 1)) $((360 + 420 + 1)))"
check 'the timer not due after the second start: its deadline still ahead of the uptime' \
	awk 'NR == 2 { ok = $1 < $2 } END { exit !ok }' "$T/work/ups"
check 'applied' test -e "$SWD/applied"
t switch-sshd-refused
# sshd refuses the new sshd_config (its reload runs sshd -t first, and keeps the running sshd): the switch is not kept,
# as for a dataset (the next boot's sshd would refuse it too), no prompt, rc 1
world
mkdir -p "$SITE/rootfs/etc/ssh"
echo 'PermitRootLogin bogus' > "$SITE/rootfs/etc/ssh/sshd_config"
stub rc-service 'case "$1 $2" in "sshd status") exit 0 ;; "sshd reload") exit 1 ;; esac'
tc switch
check 'rc 1' eq "$rc" 1
check "the effect's line" has "$T/work/out" '^switch: reload sshd: FAILED (rc 1)$'
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: sshd refused the change (the line above): $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check 'failed marked' test -e "$SWD/failed"
check '...its deadline brought in: the uptime + 30 s + 1' eq "$(cat "$SWD/deadline")" 91
check '...at with it' at_within 30
check '...not applied' not test -e "$SWD/applied"
check 'no prompt' not has "$T/work/out" '^press Enter'
t switch-sshd-stopped-refused
# ...and with sshd stopped: no reload, but the test its start runs first (sshd -t, as the image's init script's
# checkconfig: the live root's usr/sbin/sshd), which refuses it: not kept, as a reload's refusal, no prompt, rc 1
world
mkdir -p "$SITE/rootfs/etc/ssh"
echo 'PermitRootLogin bogus' > "$SITE/rootfs/etc/ssh/sshd_config"
stub rc-service 'case "$1 $2" in "sshd status") exit 3 ;; esac'
stub sshd 'echo "$TW_ROOT/etc/ssh/sshd_config: line 1: Bad configuration option" >&2; exit 255'
mkdir -p "$T/usr/sbin"
ln -s "$T/bin/sshd" "$T/usr/sbin/sshd"
tc switch
check 'rc 1' eq "$rc" 1
check 'sshd -t on the live sshd_config' called "sshd -t -f $T/etc/ssh/sshd_config"
check 'no reload, no start' not called_like '^rc-service sshd \(reload\|start\)'
check "sshd's own line" has "$T/work/err" 'Bad configuration option'
check "the effect's line" has "$T/work/out" '^switch: sshd -t (sshd is stopped): FAILED (rc 255)$'
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: sshd refused the change (the line above): $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check 'failed marked' test -e "$SWD/failed"
check 'no prompt' not has "$T/work/out" '^press Enter'
t switch-effects-not-run
# the effects cannot run at all (sw_effects' rc 2: the plan is gone once the apply has read it): no dataset is known
# to exist, so the switch fails as a failed apply does
world
motd
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
case \$* in *etc/toweros/layer.manifest.tower-switch.tmp*) rm -f '$SWD/plan' ;; esac"
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the effects did not run (the line above): $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check "sw_effects' line first" has "$T/work/err" "^switch: cannot read $SWD/plan\$"
check 'failed marked' test -e "$SWD/failed"
check '...its deadline brought in: the uptime + 30 s + 1' eq "$(cat "$SWD/deadline")" 91
check '...not applied' not test -e "$SWD/applied"
t switch-interrupt-at-prompt
# Ctrl-C at the prompt: the switch stays pending, said as at the end of the window, rc 3. stdin a fifo held open (no
# end of input); the INT sent once the prompt is out
world
motd
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
(
	n=0
	until [ -s "$T/work/tcpid" ] && grep -q '^press Enter' "$T/work/out" 2> /dev/null; do
		n=$((n + 1))
		[ "$n" -le 200 ] || exit 1
		"$SLEEP_BIN" 0.1
	done
	kill -INT "$(cat "$T/work/tcpid")"
) &
t0=$(date +%s)
tcin "$T/work/in" switch --confirm-within 30s
t1=$(date +%s)
exec 3>&-
wait
check 'rc 3: left pending' eq "$rc" 3
check 'the pending line, last' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
check 'at the INT, not at the end of the window' test "$((t1 - t0))" -lt 20
check 'still pending, applied' test -e "$SWD/applied"
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t switch-quit-at-prompt
# a Ctrl-\ (QUIT) at the prompt is taken as a Ctrl-C: the pending line, rc 3, no scratch left
world
motd
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
(
	n=0
	until [ -s "$T/work/tcpid" ] && grep -q '^press Enter' "$T/work/out" 2> /dev/null; do
		n=$((n + 1))
		[ "$n" -le 200 ] || exit 1
		"$SLEEP_BIN" 0.1
	done
	kill -QUIT "$(cat "$T/work/tcpid")"
) &
t0=$(date +%s)
tcin "$T/work/in" switch --confirm-within 30s
t1=$(date +%s)
exec 3>&-
wait
check 'rc 3: left pending' eq "$rc" 3
check 'the pending line, last' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
check 'at the QUIT, not at the end of the window' test "$((t1 - t0))" -lt 20
check 'still pending, applied' test -e "$SWD/applied"
check 'no scratch left' scratch_clean
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t switch-hup-at-prompt
# a HUP at the prompt (a dropped session) ends the run, rc 129: the switch stays pending, applied, its timer armed.
# stdin a fifo held open (no end of input); the HUP sent once the prompt is out
world
motd
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
(
	n=0
	until [ -s "$T/work/tcpid" ] && grep -q '^press Enter' "$T/work/out" 2> /dev/null; do
		n=$((n + 1))
		[ "$n" -le 200 ] || exit 1
		"$SLEEP_BIN" 0.1
	done
	kill -HUP "$(cat "$T/work/tcpid")"
) &
t0=$(date +%s)
tcin "$T/work/in" switch --confirm-within 30s
t1=$(date +%s)
exec 3>&-
wait
check 'rc 129' eq "$rc" 129
check 'at the HUP, not at the end of the window' test "$((t1 - t0))" -lt 20
check 'still pending, applied' test -e "$SWD/applied"
check '...its timer armed' test -e "$SWD/timer"
check 'not kept' not test -e "$E/$NEW+3.conf"
t switch-applied-under-lock
# applied is made once the deadline is re-armed to the window, and under the stick lock: a confirm, which takes the
# lock, finds the switch applied, never half done. applied is made a fifo here (by the effects' rc-service stub),
# whose open blocks until a reader comes. The probe waits for the fifo (up to 60 s), then for the window's deadline
# (up to 3 s: it never comes when applied is made first), reads the deadline and tries the lock (the real flock),
# then reads the fifo (for 30 s at most), which lets the switch go on
world
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
passthru flock
stub rc-service '[ -e "$TW_RUN/toweros/switch/applied" ] || PATH=$REALPATH mkfifo "$TW_RUN/toweros/switch/applied"'
(
	n=0
	until [ -p "$SWD/applied" ] || [ "$n" -gt 1200 ]; do
		n=$((n + 1))
		"$SLEEP_BIN" 0.05
	done
	n=0
	until [ "$(cat "$SWD/deadline" 2> /dev/null)" = 181 ] || [ "$n" -gt 60 ]; do
		n=$((n + 1))
		"$SLEEP_BIN" 0.05
	done
	cat "$SWD/deadline" > "$T/work/dl.at.applied"
	"$SLEEP_BIN" 0.2
	if PATH=$REALPATH flock -n "$TW_RUN/toweros/stick.lock" true; then echo free; else echo held; fi \
		> "$T/work/lock.at.applied"
	PATH=$REALPATH timeout 30 cat "$SWD/applied" > /dev/null
) &
tc switch
wait
check 'rc 3: left pending' eq "$rc" 3
check 'applied made after the re-arm to the window (uptime 60 + 120 + 1)' eq "$(cat "$T/work/dl.at.applied")" 181
check '...under the stick lock' eq "$(cat "$T/work/lock.at.applied")" held
check 'the switch pending, applied' test -p "$SWD/applied"
t switch-window-10s
world
motd
tc switch --confirm-within 10s
check '10s: rc 3, left pending' eq "$rc" 3
check '...the prompt' has "$T/work/out" "^press Enter within 10 s to keep it"
check '...the deadline' eq "$(cat "$SWD/deadline")" 71
check '...armed with the allowance' eq "$(cat "$T/work/dl.armed")" 371
t switch-window-60m
world
motd
tc switch --confirm-within 060m
check '60m: rc 3, left pending' eq "$rc" 3
check '...the prompt' has "$T/work/out" "^press Enter within 60 min to keep it"
check '...the deadline' eq "$(cat "$SWD/deadline")" 3661
t switch-force
world
motd
echo mine > "$T/etc/motd"
tc switch --force
check 'rc 3: left pending' eq "$rc" 3
check 'the hand edit named' has "$T/work/out" '^overwriting hand edits: /etc/motd$'
check '...and logged' logged 'toweros-config: overwriting hand edits: /etc/motd'
check 'the file overwritten' eq "$(cat "$T/etc/motd")" hello
check 'left pending' has "$T/work/out" '^pending: '
t switch-force-dry-run
world
motd
echo mine > "$T/etc/motd"
tc switch --force --dry-run
check 'dry run: rc 0' eq "$rc" 0
check '...says what it would overwrite' has "$T/work/out" '^dry run: would overwrite hand edits: /etc/motd$'
check '...nothing written' eq "$(cat "$T/etc/motd")" mine
check '...no state dir' not test -e "$SWD"
# The prompt's drain of a tty's typed-ahead input (an Enter typed before the result is out is no answer) is untested
# here: it acts only when stdin is a tty, and nothing here drives one: this image has no pty driver (no script, no
# python3), and the host's sh cannot run tower-config (dash's read has no -t)
t switch-enter-keeps
# Enter, an empty line: the confirm writes it through gen_install (the real one, on the fixture stick), after the
# switch has let go of the stick lock (the real flock: gen_install takes it again)
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
passthru flock
stub rc-service "if PATH=\$REALPATH flock -n '$TW_RUN/toweros/stick.lock' true; then echo free; else echo held; fi \
> '$T/work/at-effects'"
enter switch
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check '...logged' logged "toweros-config: kept: next boot: $NEW (trial)"
check 'the stick lock held through the effects' eq "$(cat "$T/work/at-effects")" held
check 'the entry, a +3 trial' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check '...booting B1 and the new layer' \
	eq "$(entry_conf "$NEW" "intel_iommu=on $BOPTS" "$B1")" "$(cat "$E/$NEW+3.conf")"
check 'gen/<id>: the layer the switch laid' cmp -s "$G/$NEW/layer.manifest" "$T/etc/toweros/layer.manifest"
check 'no base copied' eq "$(lsd "$V")" "$B0 $B1 "
check 'the state dir gone' not test -e "$SWD"
check '...none left renamed' eq "$(lsd "$TW_RUN/toweros")" 'stick.lock '
check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
check 'no scratch left' scratch_clean
for how in enter confirm; do
	t "switch-no-pool-kept-says-so[$how]"
	# without the nvme pool a switch works, and is kept; what bless needs before the next reboot is said, just before
	# the last line, by the Enter's session and by a confirm's
	world
	motd
	nopool
	if [ "$how" = enter ]; then
		enter switch
	else
		tc switch
		check 'left pending: rc 3' eq "$rc" 3
		check '...no note: nothing is kept' not has "$T/work/out" '^note: '
		tc confirm
	fi
	check "$how: rc 0" eq "$rc" 0
	check "$how: the note, then the last line" eq "$(tail -n 2 "$T/work/out")" \
		"note: do not reboot yet: $NOPOOL tower-config boot, then reboot$NODISK
kept: next boot: $NEW (trial)"
	check "$how: the entry, a +3 trial" test -e "$E/$NEW+3.conf"
	rm "$T/stub/zpool.rc"
	pool "$POOL"
	tc boot
	check "$how: the order's boot, once the pool is there: rc 0" eq "$rc" 0
	check "$how: ...in the kept switch's place" eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW2+3.conf "
done
t switch-pool-there-no-note
world
motd
enter switch
check 'kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check 'no note' not has "$T/work/out" '^note: '
t switch-pool-suspended-no-note
world
motd
pool ''
enter switch
check 'kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check 'no note' not has "$T/work/out" '^note: '
t switch-no-pool-kept-at-the-end
# the run's other ways to a kept line, once its confirm did not end 0 (the state dir stays) or another session kept it:
# the note there too, before the last line
world
motd
nopool
stub mv "case \$1 in '$SWD') exit 1 ;; esac
PATH=\$REALPATH exec mv \"\$@\""
enter switch
check 'rc 0' eq "$rc" 0
check 'the note, then the last line' eq "$(tail -n 2 "$T/work/out" | sed 's/: run .*//')" \
	"note: do not reboot yet: the nvme pool is not imported, and bless fails any trial without it
kept: next boot: $NEW (trial)"
t switch-enter-rename-fails
# the Enter's confirm writes the entry, but the state dir cannot be renamed away: kept all the same, and the last line
# says so (no pending line: the next boot is the kept trial)
world
motd
stub mv "case \$1 in '$SWD') exit 1 ;; esac
PATH=\$REALPATH exec mv \"\$@\""
enter switch
check 'rc 0' eq "$rc" 0
check "the confirm's line" eq "$(cat "$T/work/err")" \
	"switch: kept as the next boot's trial, but $SWD stays: the host reboots into $NEW at $(cat "$SWD/at")"
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check 'no pending line' not has "$T/work/out" '^pending: '
check 'the entry, a +3 trial' test -e "$E/$NEW+3.conf"
check 'DIR/from: the kept trial' eq "$(cat "$SWD/from")" "$NEW"
for sig in HUP INT QUIT TERM; do
	t "switch-enter-signal-after-entry[$sig]"
	# the Enter's confirm wrote the entry, then a signal to the group: the run says its last line, rc 0
	world
	motd
	stub sync "$(siggrp "$NEW" "$sig")"
	echo > "$T/work/enter"
	tcgroupin "$T/work/enter" switch
	check 'the signal came' test -e "$T/work/sent"
	check 'rc 0' eq "$rc" 0
	check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
	check 'the state dir gone' not test -e "$SWD"
	t "switch-enter-signal-before-entry[$sig]"
	# ...before it: not kept, said, and the switch's last line as when no confirm kept it, rc 3. But for a HUP (a
	# dropped session): the Enter was the answer, and the confirm's writer ignores it; the run says its last line, rc 0
	world
	motd
	stub sync "$(siggrp_tmp "$NEW" "$sig")"
	echo > "$T/work/enter"
	tcgroupin "$T/work/enter" switch
	check 'the signal came' test -e "$T/work/sent"
	if [ "$sig" = HUP ]; then
		check 'rc 0' eq "$rc" 0
		check 'kept: the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
		check '...the entry' test -e "$E/$NEW+3.conf"
		check '...the state dir gone' not test -e "$SWD"
		continue
	fi
	check 'rc 3: left pending' eq "$rc" 3
	check 'not kept, said' has "$T/work/err" '^switch: not kept: '
	check 'the pending line, last' eq "$(tail -n 1 "$T/work/out")" \
		"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
	check 'no entry' not test -e "$E/$NEW+3.conf"
	check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
done
# lineup LINE: a switch answered with LINE, a line that is not empty: left pending, as at the end of input, the prompt
# saying "press Enter"
lineup() {
	world
	motd
	printf '%s\n' "$1" > "$T/work/line"
	tcin "$T/work/line" switch
	check "$1: rc 3" eq "$rc" 3
	check "$1: left pending: the last line" eq "$(tail -n 1 "$T/work/out")" \
		"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
	check "$1: why, just before it" eq "$(tail -n 2 "$T/work/out" | head -n 1)" 'only an empty line (Enter) keeps it'
	check "$1: ...logged" logged 'toweros-config: only an empty line (Enter) keeps it'
	check "$1: not kept" not has "$T/work/out" '^kept: '
	check "$1: the switch pends, applied" test -e "$SWD/applied"
	check "$1: nothing on the stick" untouched
}
t switch-line-n-pending
lineup n
t switch-line-y-pending
lineup y
t switch-line-blanks-pending
# a line of blanks is no empty line (read with IFS empty)
lineup '   '
# answer_after LINE [CMD]: tower-config switch --confirm-within 30s, its stdin a fifo held open (no end of input); once
# its prompt is out another session's tower-config confirm runs (its lines in $T/work/out2 and err2), then CMD (eval'd),
# then LINE is typed
answer_after() {
	PATH=$REALPATH mkfifo "$T/work/in"
	exec 3<> "$T/work/in"
	(
		n=0
		until grep -q '^press Enter' "$T/work/out" 2> /dev/null; do
			n=$((n + 1))
			[ "$n" -le 200 ] || exit 1
			"$SLEEP_BIN" 0.1
		done
		sh "$CFG" confirm < /dev/null > "$T/work/out2" 2> "$T/work/err2"
		eval "${2:-}"
		printf '%s\n' "$1" >&3
	) &
	tcin "$T/work/in" switch --confirm-within 30s
	exec 3>&-
	wait
}
t switch-nothing-pending-at-end
# another session keeps the switch while the prompt waits, then replaces its trial (tower-config boot's --replace
# prunes it): no entry and no state dir by the end, and the last line promises nothing, rc 0
world
motd
answer_after y "PATH=\$REALPATH rm '$E/$NEW+3.conf'"
check 'the other session kept it' eq "$(tail -n 1 "$T/work/out2")" "kept: next boot: $NEW (trial)"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
	'no switch is pending: another session kept or ended it; tower-config status'
check 'no pending line' not has "$T/work/out" '^pending: '
t switch-other-switch-at-end
# ...and then makes another switch (the state dir another switch's, its nonce not this run's): the last line names it
world
motd
answer_after y "PATH=\$REALPATH rm '$E/$NEW+3.conf'; mkdir '$SWD'; echo $NEW2 > '$SWD/id'; echo x > '$SWD/nonce'"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
	"the pending switch is $NEW2: another session kept or ended this one; tower-config status"
t switch-same-id-other-switch-at-end
# ...and then another switch of the same id (a pruned trial's id minted again): its nonce, not its id, tells it is not
# this run's; the last line names it
world
motd
answer_after y "PATH=\$REALPATH rm '$E/$NEW+3.conf'; mkdir '$SWD'; echo $NEW > '$SWD/id'; echo x > '$SWD/nonce'"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
	"the pending switch is $NEW: another session kept or ended this one; tower-config status"
t switch-kept-by-another-session
# another session keeps the switch while the prompt waits, then a `y` comes: the hint, then the last line says it
# was kept, not that it pends
world
motd
answer_after y
check 'the other session kept it' eq "$(tail -n 1 "$T/work/out2")" "kept: next boot: $NEW (trial)"
check 'rc 0' eq "$rc" 0
check 'the hint' has "$T/work/out" '^only an empty line (Enter) keeps it$'
check 'the last line: kept by the other session' eq "$(tail -n 1 "$T/work/out")" \
	"kept (by another session): next boot: $NEW (trial)"
check '...logged' logged "toweros-config: kept (by another session): next boot: $NEW (trial)"
check 'no pending line' not has "$T/work/out" '^pending: '
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t switch-no-pool-kept-by-another-session
world
motd
nopool
answer_after y
check 'the note, then the last line' eq "$(tail -n 2 "$T/work/out" | sed 's/: run .*//')" \
	"note: do not reboot yet: the nvme pool is not imported, and bless fails any trial without it
kept (by another session): next boot: $NEW (trial)"
t switch-enter-after-another-session
# an Enter once another session has kept the switch: this confirm finds none pending, and the last line says kept
world
motd
answer_after ''
check 'the other session kept it' eq "$(tail -n 1 "$T/work/out2")" "kept: next boot: $NEW (trial)"
check 'rc 0' eq "$rc" 0
check "this confirm's line" eq "$(cat "$T/work/err")" 'switch: no switch is pending'
check 'the last line: kept by the other session' eq "$(tail -n 1 "$T/work/out")" \
	"kept (by another session): next boot: $NEW (trial)"
check 'no pending line' not has "$T/work/out" '^pending: '
check 'no hint: the line was empty' not has "$T/work/out" '^only an empty line'
t switch-enter-after-newer-switch
# an Enter once another session has kept this switch and then made a newer one, left pending (its prompt unanswered):
# this confirm keeps its own id alone, so it refuses the newer one, and the last line says its own was kept
world
motd
answer_after '' 'mkdir -p "$SWD/gen" && echo "$NEW2" > "$SWD/id" && echo "$RUN" > "$SWD/from" &&
	echo 12:34:56 > "$SWD/at" && echo 9999 > "$SWD/deadline" && echo "$V/$B1" > "$SWD/base" && : > "$SWD/applied" &&
	: > "$T/calls"'
check 'the other session kept it' eq "$(tail -n 1 "$T/work/out2")" "kept: next boot: $NEW (trial)"
check 'rc 0' eq "$rc" 0
check "this confirm's line: the newer switch is not its own" eq "$(cat "$T/work/err")" \
	"switch: the pending switch is $NEW2, not $NEW"
check 'the last line: its own kept, by the other session' eq "$(tail -n 1 "$T/work/out")" \
	"kept (by another session): next boot: $NEW (trial)"
check 'no write' not called 'flock -n 9'
check 'the newer switch left pending' eq "$(cat "$SWD/id")" "$NEW2"
check '...the stick: its own trial alone' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
t switch-enter-too-late
# an Enter once the timer holds the lock at its deadline for its reboot (the lock not taken, the uptime past it, its
# mark DIR/rebooting, the timer alive): the confirm's line, then the run's last, "not kept: …", rc 1 (as every path
# that ends with the host rebooting unconfirmed), and no pending line promises a confirm
world
motd
stub flock 'case $* in "-n 8")
	echo "999.00 999.00" > "$TW_PROC/uptime"
	: > "$TW_RUN/toweros/switch/rebooting"
	exit 1
	;;
esac'
enter switch
check 'rc 1' eq "$rc" 1
check "the confirm's line" eq "$(tail -n 1 "$T/work/err")" "switch: too late: the host is rebooting into $RUN"
check '...then the last line' eq "$(tail -n 1 "$T/work/out")" "not kept: the host is rebooting into $RUN"
check 'no pending line' not has "$T/work/out" '^pending: '
check 'still pending, applied' test -e "$SWD/applied"
check 'nothing on the stick' untouched
t switch-enter-mark-late
# an Enter while the timer has taken the lock for its reboot but not yet marked it: the confirm looks for the mark (up
# to 1 s), finds it, and the run ends as too late does, rc 1
world
motd
stub flock "case \$* in '-n 8')
	echo '999.00 999.00' > '$TW_PROC/uptime'
	( '$SLEEP_BIN' 0.3; : > '$SWD/rebooting' ) > /dev/null 2>&1 &
	exit 1
	;;
esac"
enter switch
check 'rc 1' eq "$rc" 1
check "the confirm's line" eq "$(tail -n 1 "$T/work/err")" "switch: too late: the host is rebooting into $RUN"
check '...then the last line' eq "$(tail -n 1 "$T/work/out")" "not kept: the host is rebooting into $RUN"
check 'nothing on the stick' untouched
t switch-enter-another-holds
# an Enter while another session holds the lock past the deadline (a confirm keeping it; the timer waiting for it, its
# reboot not begun): no "too late", and the pending line follows
world
motd
nowait
stub flock 'case $* in "-n 8") echo "999.00 999.00" > "$TW_PROC/uptime"; exit 1 ;; esac'
enter switch
check 'rc 3: left pending' eq "$rc" 3
check "the confirm's line" eq "$(cat "$T/work/err")" \
	"switch: another session holds the switch (a confirm, or the timer's reboot)"
check 'then the pending line' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
check 'nothing on the stick' untouched
t switch-boot-trial-refused
# an untried tower-config boot trial on the running base, which may carry the very change: a switch left unconfirmed
# would reboot into it, so the switch refuses, nothing written
world
motd
stickgen "$TRY" "$B1" +3
: > "$T/calls"
enter switch
check 'refused' \
	swrefused "a trial is pending: $TRY+3.conf: reboot into it first, or replace it with tower-config boot\$"
check 'no build' not called_like '^lb '
check 'the trial left' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $TRY+3.conf "
t switch-pinned-fallback
# bless's pin of the fallback (LoaderEntryDefault) and its mark, the failed trial left with tries on the stick: no trial
# is pending (gen.sh's gen_trial_pending), and an unconfirmed switch's reboot boots the pinned entry, as sd-boot takes
# the pin: the prompt, the last line, DIR/from and status name it, not the trial
world
motd
stickgen "$TRY" "$B1" +2-1
fx_efivar LoaderEntryDefault "$RUN.conf"
fx_efivar_guid TowerOSFailedTrial "$TRY" "$TW_GUID_TW"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'the prompt names the pinned entry' has "$T/work/out" \
	"^press Enter within 2 min to keep it; otherwise the host reboots into $RUN\$"
check '...the last line' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
check '...DIR/from' eq "$(cat "$SWD/from")" "$RUN"
live_timer
tc status
check '...status' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: confirm by $(cat "$SWD/at"), or the host reboots into $RUN"
t switch-after-kept-switch
# a kept switch's own trial, the live generation's: reverting to it is reverting to what runs, so a second switch goes
# on, its reboot into that trial, and its confirm replaces it
world
motd
enter switch
check 'the first switch kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
echo 'name2 = u' >> "$SITE/system.conf"
enter switch
check 'rc 0' eq "$rc" 0
check 'the reboot target named: the live trial' has "$T/work/out" "otherwise the host reboots into $NEW\$"
check 'kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW2 (trial)"
check 'the trial replaced' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW2+3.conf "
check '...its generation pruned' eq "$(lsd "$G")" "$OLD $RUN $NEW2 "
t switch-apply-fails
# the first live write fails: marked failed, so that no confirm keeps it; the timer reboots
world
motd
stub cp 'for a; do :; done
case $a in *.tower-switch.tmp) exit 1 ;; esac
PATH=$REALPATH exec cp "$@"'
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the apply failed: $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check "the apply's line first" has "$T/work/err" '^switch: cannot write /etc/motd$'
check '...the applying line before it' has "$T/work/out" \
	"^applying $RUN → $NEW: 5 paths, file /etc/motd; unless kept, the host reboots into $RUN 2 min after the prompt that follows (its timer stands at $AT for now)\$"
check 'failed marked' test -e "$SWD/failed"
check '...not applied' not test -e "$SWD/applied"
check 'the timer armed' called_like '^setsid '
check '...its deadline brought in: the uptime + 30 s + 1, not the allowance (481)' eq "$(cat "$SWD/deadline")" 91
check '...at with it: 30 s after the run' at_within 30
check 'no effects' not called_like '^rc-service'
check 'no prompt' not has "$T/work/out" '^press Enter'
check 'nothing on the stick' untouched
tc confirm
check 'a confirm refuses it' eq "$rc" 2
check "...sw_confirm's line" has "$T/work/err" "^switch: the switch to $NEW did not apply: it is not kept"
check '...no entry' not test -e "$E/$NEW+3.conf"
t switch-failed-unwritable
# the apply fails, and failed cannot be made (a directory there): said all the same, rc 1 (not the shell's exit at the
# redirection); with no applied a confirm refuses it all the same
world
motd
stub cp 'for a; do :; done
case $a in *.tower-switch.tmp) exit 1 ;; esac
PATH=$REALPATH exec cp "$@"'
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
[ \"\$*\" != '-T $SWD.tmp $SWD' ] || PATH=\$REALPATH mkdir '$SWD/failed'"
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: the apply failed: $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check '...not applied' not test -e "$SWD/applied"
check '...its deadline brought in all the same' eq "$(cat "$SWD/deadline")" 91
t switch-applied-unwritable
# applied cannot be made (a directory there): the switch is marked failed and said so, rc 1, no prompt
world
motd
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
[ \"\$*\" != '-T $SWD.tmp $SWD' ] || PATH=\$REALPATH mkdir '$SWD/applied'"
tc switch
check 'rc 1' eq "$rc" 1
check 'the line' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: cannot mark the switch applied: $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check 'failed marked' test -f "$SWD/failed"
check 'no prompt' not has "$T/work/out" '^press Enter'
check "the deadline brought in from the window's (uptime + 120 s + 1) to the uptime + 30 s + 1" \
	eq "$(cat "$SWD/deadline")" 91
t switch-applied-unwritable-short-window
# ...a window shorter than that: the deadline stays the window's, never later
world
motd
stub mv "PATH=\$REALPATH mv \"\$@\" || exit
[ \"\$*\" != '-T $SWD.tmp $SWD' ] || PATH=\$REALPATH mkdir '$SWD/applied'"
tc switch --confirm-within 10s
check 'a window shorter than 30 s: rc 1' eq "$rc" 1
check '...the deadline never later: the window'"'"'s, uptime + 10 s + 1' eq "$(cat "$SWD/deadline")" 71
check '...and said as the timer keeps it' eq "$(tail -n 1 "$T/work/err")" \
	"tower-config: cannot mark the switch applied: $RUN → $NEW is not kept; the host reboots into $RUN at $(cat "$SWD/at") (reboot now to return sooner)"
check '...at 10 s after the run' at_within 10

# ================================================================ confirm
t confirm-from-another-session
# the switch left pending (no tty); a confirm from another session keeps it
world
motd
tc switch
check 'switch: left pending, rc 3' eq "$rc" 3
check '...pending' has "$T/work/out" '^pending: '
: > "$T/calls"
tc confirm
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check 'the entry, a +3 trial' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'through gen_install, under the stick lock' called 'flock -n 9'
check 'the state dir gone' not test -e "$SWD"
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t confirm-its-own-id
# tower-config confirm keeps the id it read and named: a dir that holds another id by sw_confirm's own read (a newer
# switch made in between) is refused, nothing written
world
motd
tc switch
check 'switch: pending' has "$T/work/out" '^pending: '
stub cat "for a; do :; done
PATH=\$REALPATH cat \"\$@\"; r=\$?
if [ \"\$a\" = '$SWD/id' ] && [ ! -e '$T/work/swapped' ]; then : > '$T/work/swapped'; echo '$NEW2' > '$SWD/id'; fi
exit \$r"
: > "$T/calls"
tc confirm
check 'rc 2' eq "$rc" 2
check 'the line names both' eq "$(cat "$T/work/err")" "switch: the pending switch is $NEW2, not $NEW"
check 'no kept line' not has "$T/work/out" '^kept'
check 'no write' not called 'flock -n 9'
check 'still pending' eq "$(cat "$SWD/id")" "$NEW2"
for sig in HUP INT QUIT TERM; do
	t "confirm-signal-after-entry[$sig]"
	# a signal to the group once the confirm's entry is written: the run says its last line, rc 0
	world
	motd
	tc switch
	check 'switch: pending' has "$T/work/out" '^pending: '
	stub sync "$(siggrp "$NEW" "$sig")"
	tcgroup confirm
	check 'the signal came' test -e "$T/work/sent"
	check 'rc 0' eq "$rc" 0
	check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
	check 'the state dir gone' not test -e "$SWD"
done
for sig in HUP INT QUIT TERM; do
	t "confirm-signal-at-rename[$sig]"
	# a signal to the group in the instant the writer ignores them before its entry's rename (its mv held 0.5 s, the
	# real time a confirm that stopped waiting would need to find no entry): nothing between the confirm and the
	# writer ends of it (the writer's own sh ignores them too), so the confirm waits for the entry and keeps it, rc 0
	world
	motd
	tc switch
	check 'switch: pending' has "$T/work/out" '^pending: '
	stub mv "case \$* in *'$NEW.conf.tmp'*) [ -z \"\${TC_GROUP:-}\" ] || [ -e '$T/work/sent' ] || {
	: > '$T/work/sent'; kill -s $sig -\"\$(cut -d' ' -f5 /proc/\$\$/stat)\"; '$SLEEP_BIN' 0.5; } ;; esac
PATH=\$REALPATH exec mv \"\$@\""
	tcgroup confirm
	check 'the signal came' test -e "$T/work/sent"
	check 'rc 0' eq "$rc" 0
	check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
	check 'the entry' test -e "$E/$NEW+3.conf"
	check 'the state dir gone' not test -e "$SWD"
done
t confirm-hup-before-entry
# ...before it, a HUP (a dropped session): the confirm's writer ignores it, and the switch is kept, rc 0
world
motd
tc switch
check 'switch: pending' has "$T/work/out" '^pending: '
stub sync "$(siggrp_tmp "$NEW" HUP)"
tcgroup confirm
check 'the signal came' test -e "$T/work/sent"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
check 'the entry' test -e "$E/$NEW+3.conf"
check 'the state dir gone' not test -e "$SWD"
for sig in INT:130 QUIT:131 TERM:143; do
	t "confirm-signal-before-entry[${sig%:*}]"
	# ...an INT, a QUIT or a TERM: the writer's signal code passes on, no entry, the switch still pending
	world
	motd
	tc switch
	check 'switch: pending' has "$T/work/out" '^pending: '
	stub sync "$(siggrp_tmp "$NEW" "${sig%:*}")"
	tcgroup confirm
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no entry' not test -e "$E/$NEW+3.conf"
	check 'no kept line' not has "$T/work/out" '^kept'
	check 'still pending' eq "$(cat "$SWD/id")" "$NEW"
	check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
done
t confirm-stop-keys-ignored
# as boot's: from the confirm on, TSTP, TTIN and TTOU are ignored in this run and in its writer; HUP too, in the
# writer (a new sh started with it ignored, which no trap of its own undoes), so that a dropped session cannot cancel
# the keep; INT, QUIT and TERM are the writer's own until its entry
world
motd
tc switch
check 'switch: pending' has "$T/work/out" '^pending: '
# the first sync's mask too (write1), before the entry, where the writer's own traps hold (the last is past them)
stub sync "who=write
$SIGIGN
[ -e \"\$T/work/write1.sigign\" ] || { cp \"\$T/work/write.sigign\" \"\$T/work/write1.sigign\"
	ls '$E' > \"\$T/work/write1.entries\"; }"
tcgroup confirm
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
for n in 20 21 22; do
	check "the write: signal $n ignored" sigign write "$n"
	check '...in this run too' sigign tc "$n"
done
check 'the first sync before the entry' not grep -q "^$NEW" "$T/work/write1.entries"
check '...the write: HUP ignored' sigign write1 1
for n in 2 15; do
	check "...signal $n not: it cancels a confirm before its entry" not sigign write1 "$n"
done
t confirm-none-refused
world
tc confirm
check 'refused: none pending' refused 'no switch is pending$'
t confirm-usage-refused
world
tc confirm now
check 'refused: confirm takes nothing' refused 'usage: tower-config'

# ================================================================ status
t status-lines
world
stickgen "$DEAD" "$B1" +0-3
stickgen "$TRY" "$B1" +3
tc status
check 'rc 0' eq "$rc" 0
check 'one line per generation, newest first; the running one marked; then the site' eq "$(cat "$T/work/out")" \
	"$TRY base $B1 trial
$RUN base $B1 blessed running
$DEAD base $B1 bad
$OLD base $B0 blessed
site: as live"
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'nothing written' untouched
t status-site-changed
world
echo 'name2 = u' >> "$SITE/system.conf"
tc status
check 'rc 0' eq "$rc" 0
check 'site: changed since the live one (the booted one)' eq "$(tail -n 1 "$T/work/out")" "site: changed since $RUN"
t status-site-new-file
world
mkdir -p "$SITE/rootfs/etc"
echo hello > "$SITE/rootfs/etc/motd"
tc status
check 'a new file: changed' eq "$(tail -n 1 "$T/work/out")" "site: changed since $RUN"
t status-site-junk-ignored
# a site/ edited on macOS: ._* and .DS_Store, which gen_build leaves out
world
echo junk > "$SITE/._system.conf"
echo junk > "$SITE/.DS_Store"
tc status
check 'as live' eq "$(tail -n 1 "$T/work/out")" 'site: as live'
t status-site-cannot-compare
# the live root holds no source (gen_site_same's rc 2): said so, not as a change
world
rm -rf "$T/etc/toweros/site"
tc status
check 'rc 0' eq "$rc" 0
check 'cannot compare' eq "$(tail -n 1 "$T/work/out")" \
	"site: cannot compare with the live source ($TW_ETC/toweros/site/)"
t status-pending
# a switch live and pending: first, as a generation that runs live and has not booted
world
motd
tc switch
check 'switch: left pending, rc 3' eq "$rc" 3
live_timer # a timer alive (the stub's pid, the switch's run, is gone)
tc status
check 'rc 0' eq "$rc" 0
check 'the pending switch first' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: confirm by $(cat "$SWD/at"), or the host reboots into $RUN"
check '...its at' grep -qx "$AT" "$SWD/at"
check 'then the generations; site/ as the live source' \
	eq "$(sed -n '2,$p' "$T/work/out")" "$RUN base $B1 blessed running
$OLD base $B0 blessed
site: as live"
t status-failed-switch
# a switch whose apply failed: no confirm keeps it, so neither status nor a refusal offers one
world
motd
stub cp 'for a; do :; done
case $a in *.tower-switch.tmp) exit 1 ;; esac
PATH=$REALPATH exec cp "$@"'
tc switch
check 'switch: rc 1' eq "$rc" 1
at=$(cat "$SWD/at")
live_timer
tc status
check 'rc 0' eq "$rc" 0
check 'the failed switch first' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 failed switch, live: the host reboots into $RUN at $at"
tc switch
check 'a switch refused, no confirm offered' \
	refused "a failed switch is pending ($NEW): the host reboots into $RUN at $at (reboot now to return sooner)\$"
tc boot
check 'a boot refused alike' \
	refused "a failed switch is pending ($NEW): the host reboots into $RUN at $at (reboot now to return sooner)\$"
rm "$SWD/timer"
tc switch
check 'its timer gone: a switch refused, no reboot promised' \
	refused "a failed switch is pending ($NEW): no timer: reboot to end it\$"
tc boot
check '...a boot alike' refused "a failed switch is pending ($NEW): no timer: reboot to end it\$"
t status-unfinished-switch
# a switch still applying, or cut short: neither applied nor failed, so no confirm keeps it either
world
mkdir -p "$SWD"
echo "$NEW" > "$SWD/id"
echo "$RUN" > "$SWD/from"
echo 12:34:56 > "$SWD/at"
echo "$V/$B1" > "$SWD/base"
live_timer
tc status
check 'rc 0' eq "$rc" 0
check 'the unfinished switch first' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 unfinished switch, live: the host reboots into $RUN at 12:34:56"
motd
tc switch
check 'a switch refused, no confirm offered' \
	refused "an unfinished switch is pending ($NEW): the host reboots into $RUN at 12:34:56\$"
tc boot
check 'a boot refused alike' refused "an unfinished switch is pending ($NEW): the host reboots into $RUN at 12:34:56\$"
rm "$SWD/timer"
tc status
check 'cut short before its timer announced itself: no reboot comes' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 unfinished switch, live: no timer: reboot to end it (confirm still keeps an applied one)"
tc switch
check '...a switch refused, no reboot promised' \
	refused "an unfinished switch is pending ($NEW): no timer: reboot to end it\$"
tc boot
check '...a boot alike' refused "an unfinished switch is pending ($NEW): no timer: reboot to end it\$"
t status-rebooting
# the timer's reboot has begun (its mark, the timer alive), its deadline re-armed since or not: no confirm, no time
world
mkdir -p "$SWD"
echo "$NEW" > "$SWD/id"
echo "$RUN" > "$SWD/from"
echo 12:34:56 > "$SWD/at"
echo 9999 > "$SWD/deadline"
echo "$V/$B1" > "$SWD/base"
: > "$SWD/applied"
: > "$SWD/rebooting"
live_timer
tc status
check 'rc 0' eq "$rc" 0
check 'the switch first' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: the host is rebooting into $RUN"
motd
tc boot
check 'a boot refused, no confirm offered' refused "a switch is pending ($NEW): the host is rebooting into $RUN\$"
tc switch
check 'a switch alike' refused "a switch is pending ($NEW): the host is rebooting into $RUN\$"
t status-no-timer
# a pending switch whose timer is gone (killed, or it gave up): no reboot comes, and status promises none
world
motd
tc switch
check 'switch: left pending, rc 3' eq "$rc" 3
check "its timer's pid, the switch's run's, is gone" not alive "$(cut -d' ' -f1 "$SWD/timer")"
tc status
check 'rc 0' eq "$rc" 0
check 'no timer: no reboot promised' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: no timer: reboot to end it (confirm still keeps an applied one)"
echo junk > "$SWD/timer"
tc status
check 'a timer file that is no pid: the same' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: no timer: reboot to end it (confirm still keeps an applied one)"
procpid $$
echo "$$" > "$SWD/timer"
tc status
check 'a live pid, no start time: the same' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: no timer: reboot to end it (confirm still keeps an applied one)"
echo "$$ $(($(startof $$) + 1))" > "$SWD/timer"
tc status
check 'a pid given again since (another start time): the same' eq "$(sed -n 1p "$T/work/out")" \
	"$NEW base $B1 pending switch, live: no timer: reboot to end it (confirm still keeps an applied one)"
rm "$SWD/timer"
echo 'the reboot failed' > "$SWD/timer-ended"
tc status
w='no timer (the reboot failed): reboot to end it (confirm still keeps an applied one)'
check 'a timer that gave up: why, from DIR/timer-ended' \
	eq "$(sed -n 1p "$T/work/out")" "$NEW base $B1 pending switch, live: $w"
t switch-rearm-half-fails-at-prompt
# the last re-arm shortens the deadline (from the effects' window + 300 s to the window), so it writes at first: when
# that write fails, nothing moved, and every line names the at the effects armed, the deadline the timer keeps; never
# the window's time after the deadline renewed (the reboot would come some 300 s before the time named)
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub rc-service "case \$2 in status) exit 3 ;; esac
PATH=\$REALPATH cp '$SWD/at' '$T/work/at.effects'
mkdir -p '$SWD/at.tmp'"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'the deadline the effects armed: not renewed' eq "$(cat "$SWD/deadline")" 481
check '...nor at' eq "$(cat "$SWD/at")" "$(cat "$T/work/at.effects")"
check 'the prompt names it' has "$T/work/out" \
	"^press Enter by $(cat "$T/work/at.effects") to keep it; otherwise the host reboots into $RUN\$"
check '...the log line' logged \
	"toweros-config: cannot re-arm the timer of $NEW: it reboots at $(cat "$T/work/at.effects")"
check '...the last line' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$T/work/at.effects"); otherwise the host reboots into $RUN"
t switch-rearm-fails-at-prompt
# ...and when its second write, the deadline's, fails: at is the window's time, earlier than the deadline the timer
# keeps (the effects', window + 300 s), and the lines name it: they tell of less time than the timer gives; the prompt
# waits for the deadline
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub rc-service "case \$2 in status) exit 3 ;; esac
PATH=\$REALPATH cp '$SWD/at' '$T/work/at.effects'
mkdir -p '$SWD/deadline.tmp'"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'logged' logged "toweros-config: cannot re-arm the timer of $NEW: it reboots at $(cat "$SWD/at")"
check 'the deadline the effects armed' eq "$(cat "$SWD/deadline")" 481
check '...at moved: the window s time' test "$(cat "$SWD/at")" != "$(cat "$T/work/at.effects")"
check 'the prompt names at' has "$T/work/out" \
	"^press Enter by $(cat "$SWD/at") to keep it; otherwise the host reboots into $RUN\$"
check 'no window promised' not has "$T/work/out" '^press Enter within'
check 'left pending' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
t switch-rearm-fails-waits-to-deadline
# ...and the prompt waits until that deadline, not for the window: here the deadline 4 s ahead of the uptime (the
# effect set it), the window 30 s, stdin open with no line: the time out ends the run within the deadline's seconds
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub rc-service "case \$2 in status) exit 3 ;; esac
mkdir -p '$SWD/deadline.tmp'
u=\$(cut -d' ' -f1 '$TW_PROC/uptime'); echo \$((\${u%%.*} + 4)) > '$SWD/deadline'"
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
t0=$(PATH=$REALPATH date +%s)
tcin "$T/work/in" switch --confirm-within 30s
t1=$(PATH=$REALPATH date +%s)
exec 3>&-
check 'rc 3: left pending' eq "$rc" 3
check 'the prompt names the deadline' has "$T/work/out" '^press Enter by '
check 'timed out at the deadline (3 s), not at the window (30 s)' test "$((t1 - t0))" -lt 15
check '...left pending' eq "$(tail -n 1 "$T/work/out")" \
	"pending: tower-config confirm keeps it until $(cat "$SWD/at"); otherwise the host reboots into $RUN"
t switch-slow-steps-wait-to-deadline
# the re-arm succeeded, but the steps between it and the prompt's read took time (here the deadline 4 s ahead of the
# uptime when the prompt reads DIR/at, once applied, as after 27 s of a window of 30 s): the read waits what is left
# to the deadline, not the whole window, so that an Enter never comes after the timer's reboot began
world
motd
stub cat "for a; do :; done
PATH=\$REALPATH cat \"\$@\"; r=\$?
if [ \"\$a\" = '$SWD/at' ] && [ -e '$SWD/applied' ]; then
	u=\$(PATH=\$REALPATH cut -d' ' -f1 '$TW_PROC/uptime'); echo \$((\${u%%.*} + 4)) > '$SWD/deadline'
fi
exit \$r"
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
t0=$(PATH=$REALPATH date +%s)
tcin "$T/work/in" switch --confirm-within 30s
t1=$(PATH=$REALPATH date +%s)
exec 3>&-
check 'rc 3: left pending' eq "$rc" 3
check 'the prompt names the window' has "$T/work/out" '^press Enter within 30 s '
check 'timed out at the deadline (3 s), not at the window (30 s)' test "$((t1 - t0))" -lt 15
check '...left pending' has "$T/work/out" '^pending: tower-config confirm keeps it'
t switch-enter-other-switch-same-id
# the Enter keeps this switch alone, told by its nonce under the lock (sw_confirm GENID NONCE): a switch of the same id
# made since in the state dir (here its nonce changed in place) is not kept; the confirm says so and the last line
# names it
world
motd
PATH=$REALPATH mkfifo "$T/work/in"
exec 3<> "$T/work/in"
(
	n=0
	until grep -q '^press Enter' "$T/work/out" 2> /dev/null; do
		n=$((n + 1))
		[ "$n" -le 200 ] || exit 1
		"$SLEEP_BIN" 0.1
	done
	echo x > "$SWD/nonce"
	printf '\n' >&3
) &
tcin "$T/work/in" switch --confirm-within 30s
exec 3>&-
wait
check 'rc 0' eq "$rc" 0
check 'not kept' not test -e "$E/$NEW+3.conf"
check "the confirm's line" eq "$(cat "$T/work/err")" \
	"switch: the pending switch is $NEW, another switch of that id (made since by another session)"
check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
	"the pending switch is $NEW: another session kept or ended this one; tower-config status"
t switch-timer-gone-at-prompt
# the timer ends during the window (killed, or the change itself starves it of forks): the last line promises no reboot
world
motd
printf '%s\nsvc = foo\n' "$CONF" > "$SITE/system.conf"
stub rc-service "echo 2147483646 1 > '$SWD/timer'"
tc switch
check 'rc 3: left pending' eq "$rc" 3
check 'the prompt promises no reboot' has "$T/work/out" '^press Enter within 2 min to keep it; no timer: reboot to end it$'
check 'left pending, no reboot promised' eq "$(tail -n 1 "$T/work/out")" \
	'pending: tower-config confirm keeps it; no timer: reboot to end it'
t switch-rebooting-at-prompt
# the timer's reboot begins just before the prompt (its mark made at the prompt's read of DIR/at, once applied: the
# timer alive, sw_arm checked before it, and the timer marked after): no prompt is offered, the run ends as one not
# kept does
world
motd
stub cat "for a; do :; done
PATH=\$REALPATH cat \"\$@\"; r=\$?
[ \"\$a\" != '$SWD/at' ] || [ ! -e '$SWD/applied' ] || : > '$SWD/rebooting'
exit \$r"
tc switch
check 'rc 1' eq "$rc" 1
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "not kept: the host is rebooting into $RUN"
check 'no prompt' not has "$T/work/out" '^press Enter'
check 'the summary, then the last line' eq "$(tail -n 2 "$T/work/out" | head -n 1)" "$RUN → $NEW: 5 paths, file /etc/motd"
check 'no pending line' not has "$T/work/out" '^pending: '
t status-live
# a kept switch: its trial runs live, not booted
world
motd
enter switch
check 'switch: kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
tc status
check 'rc 0' eq "$rc" 0
check 'the trial runs live' eq "$(cat "$T/work/out")" "$NEW base $B1 trial live
$RUN base $B1 blessed running
$OLD base $B0 blessed
site: as live"
echo 'name2 = u' >> "$SITE/system.conf"
tc status
check 'site: changed since the live one' eq "$(tail -n 1 "$T/work/out")" "site: changed since $NEW"

# ================================================================ diff
t diff-site
world
printf '[host]\nname = u\n' > "$SITE/system.conf"
tc diff
check 'rc 0' eq "$rc" 0
check "the live generation's source, then site/" eq "$(sed -n '1,2p' "$T/work/out" | cut -f1)" \
	"--- $RUN/system.conf
+++ site/system.conf"
check 'the change' eq "$(grep '^[-+][^-+]' "$T/work/out")" '-name = t
+name = u'
check 'no layer records: site/ has no layer' not has "$T/work/out" '^[-+] path '
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'nothing written' untouched
check 'no scratch left' scratch_clean
t diff-same
world
tc diff
check 'rc 0' eq "$rc" 0
check 'no output' eq "$(cat "$T/work/out")" ''
t diff-junk-ignored
world
echo junk > "$SITE/.DS_Store"
tc diff
check 'no output' eq "$(cat "$T/work/out")" ''
t diff-live
# after a kept switch the live generation is the switch's: a bare diff holds site/ to its source, as status does
world
echo 'name2 = u' >> "$SITE/system.conf"
enter switch
check 'switch: kept' eq "$(tail -n 1 "$T/work/out")" "kept: next boot: $NEW (trial)"
tc diff
check 'rc 0' eq "$rc" 0
check 'no output: site/ holds what runs live' eq "$(cat "$T/work/out")" ''
echo 'name3 = v' >> "$SITE/system.conf"
tc diff
check 'rc 0' eq "$rc" 0
check "the live generation's source, then site/" eq "$(sed -n '1,2p' "$T/work/out" | cut -f1)" \
	"--- $NEW/system.conf
+++ site/system.conf"
check 'the change' eq "$(grep '^[-+][^-+]' "$T/work/out")" '+name3 = v'
check 'no scratch left' scratch_clean
t diff-pending
# a pending switch's generation runs live before the stick holds it: a bare diff holds site/ to the live source still
world
echo 'name2 = u' >> "$SITE/system.conf"
tc switch
check 'switch: left pending, rc 3' eq "$rc" 3
tc diff
check 'rc 0' eq "$rc" 0
check 'no output: site/ holds what runs live' eq "$(cat "$T/work/out")" ''
echo 'name3 = v' >> "$SITE/system.conf"
tc diff
check "the live generation's source, then site/" eq "$(sed -n '1,2p' "$T/work/out" | cut -f1)" \
	"--- $NEW/system.conf
+++ site/system.conf"
t diff-generations
# two generations: their sources, then their layers' path records that differ (each layer's etc/toweros-manifest
# names its own id)
world
printf '[host]\nname = u\n' > "$SITE/system.conf"
tc boot
check 'boot: rc 0' eq "$rc" 0
tc diff "$RUN" "$NEW"
check 'rc 0' eq "$rc" 0
check 'the sources' eq "$(grep '^[-+][^-+]' "$T/work/out")" "-name = t
+name = u
- $(grep ' etc/toweros-manifest$' "$G/$RUN/layer.manifest")
- $(grep 'etc/toweros/site/system.conf$' "$G/$RUN/layer.manifest")
+ $(grep ' etc/toweros-manifest$' "$G/$NEW/layer.manifest")
+ $(grep 'etc/toweros/site/system.conf$' "$G/$NEW/layer.manifest")"
check 'the labels' eq "$(grep '^[-+][-+]' "$T/work/out" | cut -f1)" "--- $RUN/system.conf
+++ $NEW/system.conf"
tc diff "$NEW"
check 'one id: against site/' eq "$(cat "$T/work/out")" ''
t diff-no-live-source
# a bare diff with no live source to hold site/ to: refused
world
rm -r "$TW_ETC/toweros/site"
tc diff
check 'refused' refused "cannot copy the live source $TW_ETC/toweros/site/ into "
check 'no scratch left' scratch_clean
t diff-unknown-refused
world
tc diff toweros-20990101.1
check 'refused: no such generation' refused 'no generation toweros-20990101.1 on the stick'
tc diff ../x
check 'refused: not an id' refused 'no generation \.\./x on the stick'

# ================================================================ every command: an old stick
t old-stick-refused
# a stick made before generations: no site/
world
rm -rf "$SITE"
editor ':'
for a in edit boot 'boot --dry-run' switch 'switch --dry-run' confirm status diff; do
	# shellcheck disable=SC2086
	tc $a
	check "$a: refused" refused 'this stick predates generations: make a new stick (README §4)'
done
check 'never the editor' not called_like '^editor'
check 'never a build' not called_like '^lb '
t not-mounted-refused
world
stub mountpoint 'exit 1'
tc status
check 'refused' refused "the stick is not mounted at $TW_STICK"
t usage-refused
world
tc
check 'no command' refused 'usage: tower-config'
tc rebuild
check 'no such verb' refused 'usage: tower-config'
tc status x
check 'status takes nothing' refused 'usage: tower-config'
tc diff a b c
check 'diff takes two at most' refused 'usage: tower-config'

finish
