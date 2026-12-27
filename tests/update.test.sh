#!/bin/sh
# tests/update.test.sh: rootfs/usr/local/sbin/tower-update (R174, design §3.12, R24, R25, §5.1): its own checks, the
# stick's site/ built against the new base (gen_build, its layer-build the stub lb: TW_GEN_LAYER_BUILD) and written
# through gen_install as a generation. The writer's own cases are tests/gen.test.sh's. Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh update
# shellcheck disable=SC2016,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
. "$TW_LIB" # entry_conf: the one generator of entry text

UPD=$ROOT/rootfs/usr/local/sbin/tower-update
E=$TW_STICK/loader/entries
V=$TW_STICK/toweros
G=$TW_STICK/gen
RUN=toweros-20261001.1   # running, blessed
OLD=toweros-20260901.1   # newest blessed older than RUN: kept
OLDEST=toweros-20260801.1 # older blessed: pruned
DEAD=toweros-20260915.1  # exhausted +0-3: pruned
NEW=toweros-20261101.1   # the base being installed
OPTS='quiet panic=10 intel_iommu=on' # every base's cmdline
LWORDS='iommu=pt'        # the site's kernel words: the cmdline record of lb's layer manifest
EPOCH=1765152000         # every base's TOWEROS_EPOCH: bases built for generations
FILES='vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline'
TW_SCRATCH=$T/scratch    # the layer build's scratch
export TW_SCRATCH

has() { grep -q -- "$2" "$1"; }
lsd() { (cd "$1" && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' '); }
no_entry() { for _f in "$E/$NEW"*; do [ -e "$_f" ] && return 1; done; return 0; } # none for NEW, of any name

# mkver DIR ID [CMDLINE]: a complete version dir (the six files + SHA256SUMS); its rootfs.cpio.zst a cpio (zstd is a
# stub that cats it) of a root holding the manifest
mkver() {
	mkdir -p "$1" "$T/work/root/etc"
	for f in vmlinuz intel-ucode.img modloop.squashfs; do echo "$2 $f" > "$1/$f"; done
	printf 'TOWEROS_ID=%s\nTOWEROS_BUILT=x\nTOWEROS_EPOCH=%s\n# pkg busybox\n' "$2" "$EPOCH" | tee "$1/manifest" \
		> "$T/work/root/etc/toweros-manifest"
	(cd "$T/work/root" && printf 'etc\netc/toweros-manifest\n' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) \
		> "$1/rootfs.cpio.zst"
	printf '%s\n' "${3:-$OPTS}" > "$1/cmdline"
	resum "$1"
}
# shellcheck disable=SC2086 # FILES: one word a file
resum() { (cd "$1" && PATH=$REALPATH sha256sum $FILES > SHA256SUMS); } # re-seal after an edit
# pfver RC [LINE…]: NEW's root (mkver's, world's last) carrying a preflight (R194) that prints each LINE and exits RC
PFFAIL='preflight: FAIL R187: g1: /etc/libvirt/qemu/nvram blocks qemu (drwx------ root root): chmod o+x /etc/libvirt/qemu/nvram'
PFWARN='preflight: WARN ovmf: ovmf 0.0.202602-r0 -> 0.0.202605-r0: a guest with a TPM may ask for its BitLocker recovery key'
pfver() {
	_rc=$1
	shift
	mkdir -p "$T/work/root/usr/libexec/toweros"
	{
		for _l; do printf "echo '%s'\n" "$_l"; done
		printf 'exit %s\n' "$_rc"
	} > "$T/work/root/usr/libexec/toweros/preflight"
	(cd "$T/work/root" && find . -mindepth 1 | sed 's|^\./||' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) \
		> "$TW_HDDSRC/$NEW/rootfs.cpio.zst"
	resum "$TW_HDDSRC/$NEW"
}
# ver ID [COUNTER]: a version from before generations on the stick: toweros/ID and its entry ID[COUNTER].conf
ver() {
	mkver "$V/$1" "$1"
	entry_conf "$1" "$OPTS" > "$E/$1${2:-}.conf"
}
# golden GEN BASE OPTIONS: a generation's entry (design §3.12a), written out here rather than through entry_conf
golden() {
	printf 'title towerOS %s\nlinux /toweros/%s/vmlinuz\ninitrd /toweros/%s/intel-ucode.img\ninitrd /toweros/%s/rootfs.cpio.zst\ninitrd /gen/%s/layer.cpio.zst\noptions %s\n' \
		"$1" "$2" "$2" "$2" "$1" "$3" > "$T/work/golden"
}

# FAKELB: the layer-build stub (TW_GEN_LAYER_BUILD; "lb ARGS" in $T/calls). With $T/stub/lb.rc (default 0) other than
# 0 it says why on stderr as layer-build's checks do and exits with it; else it writes the layer into --out: its
# layer.cpio.zst $T/stub/lb.layer when that exists (else a cpio with no state-mounts), its manifest's cmdline record
# LWORDS
FAKELB='while [ $# -ge 2 ]; do case $1 in --out) out=$2 ;; esac; shift 2; done
rc=$(cat "$T/stub/lb.rc" 2> /dev/null || echo 0)
[ "$rc" -eq 0 ] || { echo "check: system.conf: the fake check fails" >&2; echo "layer: 1 check(s) failed" >&2; exit "$rc"; }
mkdir -p "$out" || exit 1
if [ -f "$T/stub/lb.layer" ]; then cat "$T/stub/lb.layer"; else (cd "$T/work/root" && echo etc | PATH=$REALPATH cpio -o -H newc 2> /dev/null); fi > "$out/layer.cpio.zst"
printf "# towerOS layer manifest\ncmdline %s\n" "'"$LWORDS"'" > "$out/layer.manifest"'

# POOL: a zfs stub's first lines: zfs list shows nvme/sys and nvme/sys/log (gen_no_pool's and gen_datasets' questions);
# the caller adds its other commands' cases and the esac
POOL='case $1 in list) for a; do :; done; case $a in nvme/sys | nvme/sys/log) ;; *) exit 1 ;; esac ;;'
# world: a healthy stick with site/ (plain versions RUN OLD OLDEST DEAD, memtest) + source, ready for a successful
# install of NEW as generation NEW
world() {
	PATH=$REALPATH rm -rf "$TW_SCRATCH" "$T/work/root"
	ver "$RUN"
	ver "$OLD"
	ver "$OLDEST"
	ver "$DEAD" +0-3
	fx_entry 'memtest.conf' 'title memtest'
	mkdir -p "$TW_STICK/site"
	echo '[host]' > "$TW_STICK/site/system.conf"
	fx_efivar LoaderEntrySelected "$RUN.conf"
	fx_manifest "$RUN"
	mkver "$TW_HDDSRC/$NEW" "$NEW"
	mkdir -p "$TW_PROC/self"
	printf 'tmpfs / tmpfs rw 0 0\n/dev/sdb1 %s vfat rw 0 0\nhdd/backups/toweros %s zfs rw,xattr 0 0\n' \
		"$TW_STICK" "$TW_HDDSRC" > "$TW_PROC/self/mounts"
	printf 'MemTotal:        8000000 kB\nMemAvailable:    4000000 kB\n' > "$TW_PROC/meminfo"
	fx_cmdline "BOOT_IMAGE=/toweros/$RUN/vmlinuz $OPTS"
	stub logger
	stub mountpoint
	stub sync
	df_avail 4000000
	passthru cp; passthru mv; passthru rm
	stub sha256sum 'case $1 in -c) echo "verify ${PWD#"$T"/}" >> "$T/calls" ;; esac
PATH="$REALPATH" exec sha256sum "$@"'
	stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
	# the pool as tower-init leaves it
	stub zfs "$POOL *) exit 1 ;; esac"
	stub lb "$FAKELB"
	TW_GEN_LAYER_BUILD=$T/bin/lb
	export TW_GEN_LAYER_BUILD
}
df_avail() {
	printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sdb1 7800000 1000 %s 1%% %s\n' \
		"$1" "$TW_STICK" > "$T/stub/df.out"
	stub df
}
# hostgen ID BASE: a generation made on the host (tower-config) on the stick: gen/ID (its base BASE) and ID.conf
hostgen() {
	mkdir -p "$G/$1"
	echo "$1 layer" > "$G/$1/layer.cpio.zst"
	printf '# towerOS layer manifest\ncmdline %s\n' "$LWORDS" > "$G/$1/layer.manifest"
	printf '%s\n' "$2" > "$G/$1/base"
	(cd "$G/$1" && PATH=$REALPATH sha256sum base layer.cpio.zst layer.manifest > SHA256SUMS)
	entry_conf "$1" "$LWORDS $OPTS" "$2" > "$E/$1.conf"
}

# snap: the stick and the efivars, names and bytes
snap() {
	(
		cd "$T" || exit 1
		find stick efivars | LC_ALL=C sort
		find stick efivars -type f | LC_ALL=C sort | while IFS= read -r f; do PATH=$REALPATH sha256sum "$f"; done
	)
}
untouched() { snap | cmp -s - "$T/work/before"; } # nothing on the stick or in the efivars changed
scratch_clean() { [ -z "$(ls -A "$TW_SCRATCH" 2> /dev/null)" ] || { echo "    left: $(ls -A "$TW_SCRATCH")"; return 1; }; }
upd() { # upd ARGS…: run tower-update; rc in $rc, stdout/stderr in $T/work/{out,err}, the stick before in $T/work/before
	snap > "$T/work/before"
	sh "$UPD" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
# refused BRE: tower-update's own refusal: exit 2, "tower-update: …BRE" on stderr and in a `logger -t tower-update`
# call, the stick never remounted, nothing on it or in the efivars changed, no scratch left
refused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "^tower-update: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	called_like "^logger -t tower-update refused: .*$1" || { echo "    logger: $(grep '^logger' "$T/calls")"; _ok=1; }
	not called_like 'remount' || { echo '    remounted'; _ok=1; }
	not called_like '^reboot' || _ok=1
	untouched || { echo '    the stick or the efivars changed'; _ok=1; }
	scratch_clean || _ok=1
	return $_ok
}
# grefused BRE: gen.sh refused (rc 2): exit 2, "gen: …BRE" on stderr and in the kernel log under tower-update's tag,
# the stick never remounted, nothing on it or in the efivars changed, no scratch left
grefused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "^gen: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	logged "toweros-update: refused: .*$1" || { echo "    kmsg: $(cat "$TW_KMSG")"; _ok=1; }
	not called_like 'remount' || { echo '    remounted'; _ok=1; }
	untouched || { echo '    the stick or the efivars changed'; _ok=1; }
	scratch_clean || _ok=1
	return $_ok
}
# gfailed BRE: gen_install failed after writing (rc 1): exit 1, "gen: …BRE" on stderr and logged, no entry for NEW,
# the stick remounted ro after rw, no scratch left
gfailed() {
	_ok=0
	eq "$rc" 1 || _ok=1
	has "$T/work/err" "^gen: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	logged "toweros-update: failed: .*$1" || { echo "    kmsg: $(cat "$TW_KMSG")"; _ok=1; }
	no_entry || { echo "    an entry: $(lsd "$E")"; _ok=1; }
	in_order 'remount,rw' "^mount -o remount,ro $TW_STICK\$" || _ok=1
	not has "$T/work/out" installed || { echo '    says installed'; _ok=1; }
	scratch_clean || _ok=1
	return $_ok
}

# ================================================================ refusals, in table order
for bad_id in toweros-00000000.0 Toweros-20261101.1 toweros-2026110.1 toweros-20261101.x toweros-20261101.1.conf \
	'../toweros-20261101.1' toweros-20261101.1+3 ''; do
	t "bad-id[$bad_id]"
	world
	upd "$bad_id"
	check 'refused: bad id' refused 'bad id'
done
t no-args
world
upd
check 'no id → refused' eq "$rc" 2
check 'nothing written' untouched
t too-many-args
world
upd "$NEW" extra
check 'extra argument → refused' eq "$rc" 2

t no-pool
# without the nvme pool bless fails the trial: refused before the source is looked at (with no pool at all, its own
# refusal would blame the source), saying the order
world
stub zfs 'exit 1'
stub zpool 'exit 1'
printf 'tmpfs / tmpfs rw 0 0\n' > "$TW_PROC/self/mounts"
upd "$NEW"
check 'refused, with the order' refused "the nvme pool is not imported, and bless fails any trial without it: run \
tower-init (on a machine set up before: zpool import -N nvme), then tower-update $NEW, then reboot; if neither sees \
the disks, check \[passthrough] ids: correcting them takes a new stick (README §4)\$"
check '...no build' not called_like '^lb '
check '...no stick writer' not called_like '^flock '
t no-pool-hdd-there
# ...with hdd imported and the source sound too
world
stub zfs 'case $1 in list) for a; do :; done; [ "$a" = hdd ] ;; *) exit 1 ;; esac'
stub zpool 'case $* in *" hdd") ;; *) exit 1 ;; esac'
upd "$NEW"
check 'refused' refused 'the nvme pool is not imported'
check '...no build' not called_like '^lb '
t no-state-datasets
world
stub zfs 'case $1 in list) for a; do :; done; [ "$a" = nvme ] ;; *) exit 1 ;; esac'
upd "$NEW"
check 'refused, naming the datasets' refused "the nvme pool lacks nvme/sys/log, .*, then tower-update $NEW, then reboot\$"
t pool-suspended
# a pool that is there but cannot be asked (suspended): not refused, installed as before the refusal
world
stub zfs 'exit 1'
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" "installed $NEW as $NEW+3.conf; reboot to try it (a trial boot: bless keeps it, or the next boot falls back)"
check 'stderr empty' eq "$(cat "$T/work/err")" ''

t source-on-tmpfs
world
printf 'tmpfs %s tmpfs rw 0 0\n' "$TW_HDDSRC" > "$TW_PROC/self/mounts"
upd "$NEW"
check 'refused: source is not on zfs' refused 'source is not on zfs'
t source-not-mounted
world
printf 'tmpfs / tmpfs rw 0 0\nhdd /mnt/hdd zfs rw 0 0\n' > "$TW_PROC/self/mounts"
upd "$NEW"
check 'refused: a parent zfs mount is not enough' refused 'source is not on zfs'

t source-not-mirrored
world
: > "$TW_HDDSRC/$NEW/NOT-MIRRORED"
upd "$NEW"
check 'refused: NOT-MIRRORED' refused 'incomplete or corrupt source'
t source-extra-file
world
: > "$TW_HDDSRC/$NEW/.partial"
upd "$NEW"
check 'refused: an extra (hidden) file' refused 'incomplete or corrupt source'
t source-missing-file
world
rm -f "$TW_HDDSRC/$NEW/modloop.squashfs"
upd "$NEW"
check 'refused: a missing file' refused 'incomplete or corrupt source'
t source-missing-dir
world
rm -rf "${TW_HDDSRC:?}/$NEW"
upd "$NEW"
check 'refused: no source dir' refused 'incomplete or corrupt source'
t source-corrupt
world
echo flipped >> "$TW_HDDSRC/$NEW/rootfs.cpio.zst"
upd "$NEW"
check 'refused: a sha256 mismatch' refused 'incomplete or corrupt source'
check 'checked by tower-update itself: sha256sum -c of the source' called "verify hddsrc/$NEW"
check '...before any build' not called_like '^lb '

t misnamed-dir
world
printf 'TOWEROS_ID=toweros-20261101.2\n' > "$TW_HDDSRC/$NEW/manifest"
resum "$TW_HDDSRC/$NEW"
upd "$NEW"
check 'refused: manifest names another id' refused 'mis-named'

t dev-build
world
printf 'TOWEROS_ID=%s\nTOWEROS_PROFILE=dev\nTOWEROS_EPOCH=%s\n# pkg busybox\n' "$NEW" "$EPOCH" > "$TW_HDDSRC/$NEW/manifest"
resum "$TW_HDDSRC/$NEW"
upd "$NEW"
check 'refused: a dev build' refused 'dev build'
t release-profile
world
printf 'TOWEROS_ID=%s\nTOWEROS_PROFILE=release\nTOWEROS_EPOCH=%s\n# pkg busybox\n' "$NEW" "$EPOCH" > "$TW_HDDSRC/$NEW/manifest"
resum "$TW_HDDSRC/$NEW"
upd "$NEW"
check 'a TOWEROS_PROFILE=release build installs' eq "$rc" 0

t gate-line-ignored
# a host.conf from a generation built before R175 still has UPDATE_GATE=: tower-update reads no gate
world
mkdir -p "$TW_ETC/toweros" && printf '# rendered\nHOST_IP4="10.0.0.2/24"\nUPDATE_GATE="smoke"\n' > "$TW_ETC/toweros/host.conf"
upd "$NEW"
check 'gate-line-ignored: rc 0' eq "$rc" 0
check 'gate-line-ignored: the install line' has "$T/work/out" "installed $NEW as $NEW+3.conf"
check 'gate-line-ignored: no UNSTAMPED or smoke on stdout' not has "$T/work/out" 'UNSTAMPED\|smoke'
check 'gate-line-ignored: none on stderr' not has "$T/work/err" 'UNSTAMPED\|smoke'
t untested-is-not-an-option
world
upd --untested "$NEW"
check 'untested-is-not-an-option: rc 2' eq "$rc" 2
check 'untested-is-not-an-option: bad id' refused 'bad id'

# lib.sh's opt_refused, the rule gen_install and check.sh class 11 apply too (R174)
for w in softdog.nowayout=0 root=/dev/sda1 console=ttyS0,115200; do
	t "refused-word-in-source[$w]"
	world
	mkver "$TW_HDDSRC/$NEW" "$NEW" "$OPTS $w"
	upd "$NEW"
	check "refused: $w" refused "a word no entry carries: $w"
	check '... exit 2' eq "$rc" 2
done
# the words of the old rig mode mean nothing now (R175): a source carrying one installs, the word carried as any word
for w in toweros.rig toweros.bless_at=60 toweros.wd_t=60 toweros.backstop_s=240 toweros.guests_maxwait=10; do
	t "old-rig-word-in-source[$w]"
	world
	mkver "$TW_HDDSRC/$NEW" "$NEW" "$OPTS $w"
	upd "$NEW"
	check 'rc 0' eq "$rc" 0
	golden "$NEW" "$NEW" "$LWORDS $OPTS $w"
	check 'the word carried, inert' cmp "$T/work/golden" "$E/$NEW+3.conf"
done
t near-miss-words-accepted
world
mkver "$TW_HDDSRC/$NEW" "$NEW" "$OPTS xconsole=1 toweros.rigx"
upd "$NEW"
check 'xconsole= / toweros.rigx accepted' eq "$rc" 0

t stick-not-mounted
# checked before site/: an unmounted stick is not an old one
world
echo 1 > "$T/stub/mountpoint.rc"
rm -rf "$TW_STICK/site"
upd "$NEW"
check 'refused: stick not mounted' refused 'the stick is not mounted at'
check 'mountpoint -q $TW_STICK' called "mountpoint -q $TW_STICK"
t old-stick-refused
# a stick made before generations has no site/: nothing converts it (R174)
world
rm -rf "$TW_STICK/site"
upd "$NEW"
check 'refused: no site/' refused 'this stick predates generations: make a new stick (README §4)'
check 'no build' not called_like '^lb '

t already-installed
world
ver "$NEW" +0-3
upd "$NEW"
check 'refused: a version of the id' refused "already installed: $NEW+0-3.conf"
check '...pointing at tower-config boot' has "$T/work/err" "(tower-config boot --base $NEW makes a new generation on it)\$"
check 'no build' not called_like '^lb '
t already-installed-blessed
world
ver "$NEW"
upd "$NEW"
check 'refused: already installed (blessed)' refused "already installed: $NEW.conf"
t already-installed-generation
# a generation on the base, under a minted id: a failed trial of it
world
hostgen toweros-20261102.1 "$NEW"
PATH=$REALPATH mv "$E/toweros-20261102.1.conf" "$E/toweros-20261102.1+0-3.conf"
upd "$NEW"
check 'refused: a generation runs on the base' refused 'already installed: toweros-20261102.1+0-3.conf'
t other-base-not-installed
# a generation named like the base, on another base: the base itself is not installed (its id is minted below)
world
hostgen "$NEW" "$RUN"
PATH=$REALPATH mv "$E/$NEW.conf" "$E/$NEW+0-3.conf"
TW_TODAY=20261101 upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'installed under the next id of the date' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as toweros-20261101.2+3.conf"

t switch-pending-refused
# a live switch pending: refused before the build and gen_datasets (no minutes spent, no dataset made), in
# gen_install's words; gen_install checks again under the lock
world
SWD=$TW_RUN/toweros/switch
mkdir -p "$SWD"
echo toweros-20261208.1 > "$SWD/id"
echo "$RUN" > "$SWD/from"
echo 12:34:56 > "$SWD/at"
: > "$SWD/applied"
# its timer running: DIR/timer names this shell by its pid and start time (lib.sh's tw_switch_timer)
live_timer
upd "$NEW"
check "applied: refused, in gen_install's words" \
	refused 'a switch is pending (toweros-20261208.1): tower-config confirm keeps it, or the host reboots at 12:34:56$'
check '...no build' not called_like '^lb '
check '...no dataset' not called_like '^zfs create'
check '...no stick writer' not called_like '^flock '
rm "$SWD/applied"
upd "$NEW"
check 'unfinished: refused alike' \
	refused "an unfinished switch is pending (toweros-20261208.1): the host reboots into $RUN at 12:34:56\$"
: > "$SWD/failed"
upd "$NEW"
check 'failed: refused alike' refused "a failed switch is pending (toweros-20261208.1): the host reboots into $RUN at \
12:34:56 (reboot now to return sooner)\$"
rm "$SWD/timer"
upd "$NEW"
check 'no timer (it gave up, or was killed): refused, no reboot promised' \
	refused "a failed switch is pending (toweros-20261208.1): no timer: reboot to end it\$"
check 'no build in any' not called_like '^lb '
check 'the switch left as it was' eq "$(lsd "$SWD")" 'at failed from id '

t pending-trial
# a trial that booted (+2-1), on an older base: refused before the build and gen_datasets (no minutes spent, no dataset
# made), in gen_install's words; gen_install checks again under the lock
world
fx_entry "toweros-20261015.1+2-1.conf"
upd "$NEW"
check 'refused: +2-1 pending' refused 'a trial is pending: toweros-20261015.1+2-1.conf$'
check '...no build' not called_like '^lb '
check '...no dataset' not called_like '^zfs create'
check '...no stick writer' not called_like '^flock '
t pending-untried-newer
# an untried trial (+3) on a newer base: no silent downgrade, refused before the build alike
world
mkver "$V/toweros-20261201.1" toweros-20261201.1
hostgen toweros-20261201.1 toweros-20261201.1
PATH=$REALPATH mv "$E/toweros-20261201.1.conf" "$E/toweros-20261201.1+3.conf"
upd "$NEW"
check 'refused: +3 on a newer base' refused 'a trial is pending: toweros-20261201.1+3.conf$'
check '...no build' not called_like '^lb '
check '...no dataset' not called_like '^zfs create'
t pending-untried-same
# ...nor on <id> itself, which is installed already: step 8's line, pointing at tower-config boot (its --replace takes
# an untried trial on the same base), before the trial check; so is a booted trial on <id>
world
hostgen toweros-20261015.1 "$NEW"
PATH=$REALPATH mv "$E/toweros-20261015.1.conf" "$E/toweros-20261015.1+3.conf"
upd "$NEW"
check 'refused: +3 on <id> itself is installed' refused \
	"already installed: toweros-20261015.1+3.conf (tower-config boot --base $NEW makes a new generation on it)\$"
check '...no build' not called_like '^lb '
PATH=$REALPATH mv "$E/toweros-20261015.1+3.conf" "$E/toweros-20261015.1+2-1.conf"
upd "$NEW"
check 'refused: +2-1 on <id> itself alike' refused "already installed: toweros-20261015.1+2-1.conf (tower-config boot"
check '...no build' not called_like '^lb '
t pending-untried-superseded
# an untried trial (+3: installed, never booted) on an older base: the new base supersedes it (gen_install
# --supersede), pruned with its generation and its base, said before the prune
world
mkver "$V/toweros-20261015.1" toweros-20261015.1
hostgen toweros-20261015.1 toweros-20261015.1
PATH=$REALPATH mv "$E/toweros-20261015.1.conf" "$E/toweros-20261015.1+3.conf"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the build ran' called_like '^lb '
check 'said' has "$T/work/out" '^gen: superseding the untried trial toweros-20261015.1+3\.conf (base toweros-20261015\.1)$'
check '...logged' logged 'toweros-update: superseding the untried trial toweros-20261015.1+3\.conf'
check 'the trial pruned: entry, generation, base' \
	not test -e "$E/toweros-20261015.1+3.conf" -o -e "$G/toweros-20261015.1" -o -e "$V/toweros-20261015.1"
check 'entries: the running one, the fallback, the new trial, memtest' \
	eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'installed' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as $NEW+3.conf"

t running-not-blessed
world
rm -f "$E/$RUN.conf"; entry_conf "$RUN" "$OPTS" > "$E/$RUN+0-3.conf"
upd "$NEW"
check 'refused: running entry +0' grefused 'running entry is not blessed'
t running-not-on-stick
world
fx_efivar LoaderEntrySelected "toweros-20261002.1.conf"
upd "$NEW"
check 'refused: the booted id has no entry' grefused 'running entry is not blessed'

t duplicate-running
world
fx_entry "$RUN+0-1.conf"
upd "$NEW"
check 'refused: duplicate entries for the running id' grefused "duplicate entries for $RUN: run tower-stick-check"
t duplicate-fallback
world
fx_entry "$OLD+0-2.conf"
upd "$NEW"
check 'refused: duplicate entries for the kept older id' grefused "duplicate entries for $OLD"

t corrupt-kept-running
world
echo rot >> "$V/$RUN/vmlinuz"
upd "$NEW"
check 'refused: kept running version corrupt' grefused "kept base $RUN is corrupt on the stick"
t corrupt-kept-older
world
echo rot >> "$V/$OLD/rootfs.cpio.zst"
upd "$NEW"
check 'refused: kept older version corrupt' grefused "kept base $OLD is corrupt on the stick"
check 'drop_caches written' eq "$(cat "$TW_PROC/sys/vm/drop_caches")" 1

t not-enough-space
world
df_avail 16384
rm -rf "${V:?}/$OLDEST" "${V:?}/$DEAD"
upd "$NEW"
check 'refused: free ≥ source + 16 MiB fails' grefused 'not enough space on the stick'
check 'df -k of the stick' called_like "^df .*-.*k.* $TW_STICK\$"
t space-counts-delete-set
world
df_avail 16384
dd if=/dev/zero of="$V/$OLDEST/big" bs=1024 count=2048 2> /dev/null
upd "$NEW"
check 'the delete set counts as free' eq "$rc" 0

t lock-busy
# the lock is gen_install's: it takes it after the build, refused while held; tower-update never holds it
world
echo 1 > "$T/stub/flock.rc"
upd "$NEW"
check 'refused: another stick writer' grefused 'another stick writer is running'
check 'flock -n 9, once' eq "$(ncalls '^flock')" 1
check '...after the build' in_order '^lb ' '^flock -n 9$'
check 'lock file is $TW_RUN/toweros/stick.lock' test -e "$TW_RUN/toweros/stick.lock"

# ================================================================ the build (gen_build) and the generation's id
t build-signalled
# the build alone gets a signal (gen_build's own shell, not this run: a kill of it by hand, say; one that ends
# layer-build is gen_build's failure): its code passes on, said and logged; nothing written
world
stub lb "kill -TERM \$PPID
$FAKELB"
upd "$NEW"
check 'rc 143' eq "$rc" 143
check 'said' eq "$(tail -n 1 "$T/work/err")" 'tower-update: the layer build was ended by a signal (rc 143): nothing written'
check '...logged' called_like '^logger -t tower-update failed: the layer build was ended by a signal (rc 143)'
check 'nothing written' untouched
check 'no scratch left' scratch_clean
t build-no-status
# the build's half of the pipeline dies before it records gen_build's status (here a KILL from the layer build, two
# levels down: gen_build's subshell, then that half): refused, never taken for a success; nothing written
world
stub lb 'kill -KILL "$(cut -d" " -f4 "/proc/$PPID/stat")"
'"$FAKELB"
upd "$NEW"
check 'refused: no status' refused 'the layer build ended without a status'
check 'no lock taken' not called_like '^flock'
for sig in HUP:129 INT:130 QUIT:131 TERM:143; do
	t "signal-amid-build[${sig%:*}]"
	# a dropped session, a Ctrl-C, a Ctrl-\ or a TERM to the group while layer-build runs: the run ends with the
	# signal's code, not "ended without a status", nothing written, no scratch left, and only once the build has (else
	# its scratch would be removed under a layer-build still writing into it). The stub outlives the signal (0.5 s,
	# then its out dir), as the real layer-build outlives a QUIT (a new sh ignores it) and ends its own scratch on an
	# INT or a TERM it traps: so each of the four tells whether the pipeline's left half waits for the build
	world
	stub lb "trap '' HUP INT QUIT TERM
[ -e '$T/work/sent' ] || { : > '$T/work/sent'; kill -s ${sig%:*} -\"\$(cut -d' ' -f5 /proc/\$\$/stat)\"; PATH=\$REALPATH sleep 0.5; }
$FAKELB
echo ended > '$T/work/lb.done'"
	snap > "$T/work/before"
	"$(PATH=$REALPATH command -v setsid)" sh "$UPD" "$NEW" > "$T/work/out" 2> "$T/work/err"
	rc=$?
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'the build had ended by then' test -s "$T/work/lb.done"
	wait_for "$T/work/lb.done"
	check 'no status line' not has "$T/work/err" 'without a status'
	check 'nothing written' untouched
	check 'no scratch left' scratch_clean
done
t second-signal-in-cleanup
# a signal while the run's scratch is removed (an impatient key, to the whole group: the rm too, here its parent
# first), after a failed build (before the write, where the run does not ignore it), cuts nothing: the scratch goes,
# and the run's code stays
world
echo 1 > "$T/stub/lb.rc"
stub rm "case \"\$*\" in \"-rf $TW_SCRATCH/update.\"*) kill -TERM \$PPID \$\$ ;; esac
PATH=\"\$REALPATH\" exec rm \"\$@\""
upd "$NEW"
check 'the cleanup ran' called_like "^rm -rf $TW_SCRATCH/update\."
check 'rc 1, the failed build' eq "$rc" 1
check 'no scratch left' scratch_clean
t site-refused-by-base
# the new base's layer-build refuses the site: its lines, then where to fix it; nothing written
world
echo 2 > "$T/stub/lb.rc"
upd "$NEW"
check 'refused: fix it for this base' refused "fix it for this base: tower-config edit --base $NEW"
check "stderr: the layer's lines as they are, then the hint" eq "$(cat "$T/work/err")" "$(printf '%s\n' \
	'check: system.conf: the fake check fails' 'layer: 1 check(s) failed' \
	"tower-update: fix it for this base: tower-config edit --base $NEW")"
check 'nothing installed: no lock taken' not called_like '^flock'
t site-carries-update-gate
# a stick's site/ written before R175 still has [host] update-gate: the base's real layer-build (this tree's, its
# libraries and schema, run on the stub base) refuses the key; then the hint; nothing written. The refusal comes
# before anything that needs root, so id says 0 here
world
printf '[host]\nname = tower\nip4 = 198.51.100.10/24\nupdate-gate = none\n' > "$TW_STICK/site/system.conf"
mkdir -p "$T/work/share/modules"
cp "$ROOT/rootfs/usr/share/toweros/system.schema" "$T/work/share/"
stub id 'echo 0'
stub lb 'L=$ROOT/rootfs/usr/lib/toweros
TW_LIBDIR=$L TW_SHARE=$T/work/share TW_SYSCONF_AWK=$L/sysconf.awk \
	exec sh "$ROOT/rootfs/usr/libexec/toweros/layer-build" "$@"'
upd "$NEW"
check 'exit 2' eq "$rc" 2
check 'refused: fix it for this base' refused "fix it for this base: tower-config edit --base $NEW"
check "stderr: the layer's unknown-key line, then the hint" eq "$(cat "$T/work/err")" "$(printf '%s\n' \
	'system.conf: [host] update-gate: unknown key' "tower-update: fix it for this base: tower-config edit --base $NEW")"
check 'the real layer-build ran' called_like '^lb --base-root '
check 'nothing installed: no lock taken' not called_like '^flock'
t build-refused
# gen_build's own refusal says why in its line: no hint
world
printf 'MemTotal:        8000000 kB\nMemAvailable:    1000 kB\n' > "$TW_PROC/meminfo"
upd "$NEW"
check 'refused: too little memory' grefused 'not enough memory for a layer build'
check 'its line alone' eq "$(cat "$T/work/err")" 'gen: not enough memory for a layer build: 1000 KiB available, 1048576 KiB needed'
check 'no layer-build' not called_like '^lb '
t preflight-refusal-exit2
# the new base's preflight refuses the host (R194): its FAIL line, then gen_build's refusal, last, so no hint follows;
# exit 2, nothing built or written
world
pfver 2 "$PFFAIL"
upd "$NEW"
check 'refused by gen_build' grefused "the base's preflight refused this host ($NEW)"
check 'stderr: the FAIL line, then the refusal, no hint' eq "$(cat "$T/work/err")" "$(printf 'gen: %s\n' "$PFFAIL" \
	"the base's preflight refused this host ($NEW): fix what its FAIL lines say, then try again")"
check 'no layer-build' not called_like '^lb '
check 'nothing installed: no lock taken' not called_like '^flock'
t preflight-warn-said
# its WARN lines are said, and the install goes on
world
pfver 0 "$PFWARN"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the WARN line on stdout' has "$T/work/out" "^gen: preflight: WARN ovmf: ovmf 0\.0\.202602-r0 -> 0\.0\.202605-r0: "
check 'installed' has "$T/work/out" "^installed $NEW as $NEW+3\.conf"
t build-failed
world
echo 1 > "$T/stub/lb.rc"
upd "$NEW"
check 'exit 1' eq "$rc" 1
check "gen_build's line, no hint" eq "$(tail -n 1 "$T/work/err")" 'gen: layer-build failed (rc 1)'
check 'nothing written' untouched
check 'no scratch left' scratch_clean
check 'nothing installed: no lock taken' not called_like '^flock'

t gen-id-is-base-id
world
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the layer built: base, site (a copy), the scratch OUTDIR, the base epoch, --id = the base id' \
	called_like "^lb --base-root $TW_SCRATCH/gen-build\.[^/ ]*/root --site $TW_SCRATCH/gen-build\.[^/ ]*/site --out $TW_SCRATCH/update\.[^/ ]*/gen --epoch $EPOCH --id $NEW\$"
check 'one build' eq "$(ncalls '^lb ')" 1
check 'gen/<id>: the layer built' eq "$(lsd "$G/$NEW")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
printf '%s\n' "$NEW" > "$T/work/want-base"
check '...on the base <id>' cmp "$T/work/want-base" "$G/$NEW/base"
golden "$NEW" "$NEW" "$LWORDS $OPTS"
check "the entry: <id>+3.conf, the base's kernel and initrds, the layer; the site's words, then the base cmdline" \
	cmp "$T/work/golden" "$E/$NEW+3.conf"
check 'says so as ever' eq "$(tail -n 1 "$T/work/out")" "installed $NEW as $NEW+3.conf; reboot to try it (a trial boot: bless keeps it, or the next boot falls back)"
check 'no scratch left' scratch_clean
t site-changed-notice
# site/ that differs from what the running generation was built from (a change not booted yet, or one a fallback left
# behind) is built into the update too: a notice on stdout, not a refusal
world
mkdir -p "$TW_ETC/toweros/site"
echo '[host]' > "$TW_ETC/toweros/site/system.conf"
upd "$NEW"
check 'site/ as running: rc 0' eq "$rc" 0
check '...no notice' not has "$T/work/out" '^note: '
t site-changed-notice-differs
world
mkdir -p "$TW_ETC/toweros/site"
printf '[host]\nname = old\n' > "$TW_ETC/toweros/site/system.conf"
upd "$NEW"
check 'site/ changed: rc 0' eq "$rc" 0
check '...the notice' has "$T/work/out" \
	"^note: site/ differs from what $RUN was built from: $NEW carries the difference (tower-config diff shows it)\$"
check '...the reboot hint still last' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as $NEW+3.conf"
t gen-id-minted
# gen/<id> is left from an earlier run that failed: the next id of that date; the leftover is pruned
world
mkdir -p "$G/$NEW"; echo junk > "$G/$NEW/layer.cpio.zst"
TW_TODAY=20261101 upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'built as toweros-20261101.2' called_like '^lb .* --id toweros-20261101\.2$'
check 'says which' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as toweros-20261101.2+3.conf"
golden toweros-20261101.2 "$NEW" "$LWORDS $OPTS"
check 'its entry boots the base <id>' cmp "$T/work/golden" "$E/toweros-20261101.2+3.conf"
check 'gen: the new generation alone (the leftover pruned)' eq "$(lsd "$G")" 'toweros-20261101.2 '
check 'toweros: the kept versions and the base' eq "$(lsd "$V")" "$OLD $RUN $NEW "
t host-gen-today
# the running entry is a generation tower-config made today, on RUN: <id> sorts below it, so it is installed under a
# minted id that sorts first (it used to be refused: sd-boot would never boot it)
world
HG=toweros-20261208.1
hostgen "$HG" "$RUN"
fx_efivar LoaderEntrySelected "$HG.conf"
fx_manifest "$HG"
TW_TODAY=20261208 upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'says which' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as toweros-20261208.2+3.conf"
golden toweros-20261208.2 "$NEW" "$LWORDS $OPTS"
check 'the entry boots the new base' cmp "$T/work/golden" "$E/toweros-20261208.2+3.conf"
check 'entries: the running generation, its fallback RUN, the trial, memtest' \
	eq "$(lsd "$E")" "memtest.conf $RUN.conf $HG.conf toweros-20261208.2+3.conf "
check 'gen: the running one, the new one' eq "$(lsd "$G")" "$HG toweros-20261208.2 "
check 'toweros: RUN (both kept ones use it), the new base' eq "$(lsd "$V")" "$RUN $NEW "
t id-below-entry-minted
# a base older than the running version: a boot-counted trial under a minted id
world
I=toweros-20260920.1
mkver "$TW_HDDSRC/$I" "$I"
TW_TODAY=20261002 upd "$I"
check 'rc 0' eq "$rc" 0
check 'says which' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $I as toweros-20261002.1+3.conf"
golden toweros-20261002.1 "$I" "$LWORDS $OPTS"
check 'the entry boots the older base' cmp "$T/work/golden" "$E/toweros-20261002.1+3.conf"
t clock-behind-minted
# an entry sorts above <id> and the clock is behind it: the id still sorts first
world
fx_entry 'toweros-20261201.1+0-3.conf'
TW_TODAY=20261101 upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the next id of the newest entry date' eq "$(tail -n 1 "$T/work/out" | cut -d';' -f1)" "installed $NEW as toweros-20261201.2+3.conf"
check 'the exhausted entry pruned' not test -e "$E/toweros-20261201.1+0-3.conf"

t twin-refused-before-build
# a twin on the stick (gen.sh's gen_twins): refused before the build and gen_datasets, a line each in gen_install's
# words (no minutes spent, no dataset made); gen_install checks again under the lock
world
cp "$E/$OLD.conf" "$E/$OLD.conf.tmp"
cp -r "$V/$OLD" "$V/$OLD.tmp"
upd "$NEW"
check 'rc 2' eq "$rc" 2
check 'each twin a line, on stderr' \
	eq "$(grep -c '^tower-update: a twin on the stick, nothing written: [^ ]* holds the very ' "$T/work/err")" 2
check '...the entry one' has "$T/work/err" "^tower-update: a twin on the stick, nothing written: loader/entries/$OLD\.conf\.tmp holds the very bytes of loader/entries/$OLD\.conf"
check '...each in the kernel log' eq "$(grep -c 'toweros-update: refused: a twin on the stick, nothing written: ' "$TW_KMSG")" 2
check '...every record whole' whole
check 'no build' not called_like '^lb '
check 'no dataset' not called_like '^zfs create'
check 'nothing written' untouched
check 'no scratch left' scratch_clean
t datasets-before-install
# a module the new base brings needs state: its dataset is made before the stick is written
world
mkdir -p "$T/work/layer/usr/share/toweros"
echo 'nvme/sys/samba /var/lib/samba' > "$T/work/layer/usr/share/toweros/state-mounts"
(cd "$T/work/layer" && find . -mindepth 1 | sed 's|^\./||' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) > "$T/stub/lb.layer"
stub zfs "$POOL create) exit 0 ;; *) exit 1 ;; esac"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the dataset made' called 'zfs create nvme/sys/samba'
check '...after the build, before the write' in_order '^lb ' '^zfs create nvme/sys/samba$' 'remount,rw'
t datasets-fail
world
mkdir -p "$T/work/layer/usr/share/toweros"
echo 'nvme/sys/samba /var/lib/samba' > "$T/work/layer/usr/share/toweros/state-mounts"
(cd "$T/work/layer" && find . -mindepth 1 | sed 's|^\./||' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) > "$T/stub/lb.layer"
stub zfs "$POOL *) exit 1 ;; esac"
upd "$NEW"
check 'exit 1' eq "$rc" 1
check "gen_datasets' line" has "$T/work/err" '^gen: zfs create nvme/sys/samba failed'
check 'the stick untouched' untouched
check 'no scratch left' scratch_clean
t datasets-signalled
# gen_datasets alone gets a signal (its subshell, not this run): its code passes on, said and logged as step 10's is
world
mkdir -p "$T/work/layer/usr/share/toweros"
echo 'nvme/sys/samba /var/lib/samba' > "$T/work/layer/usr/share/toweros/state-mounts"
(cd "$T/work/layer" && find . -mindepth 1 | sed 's|^\./||' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) > "$T/stub/lb.layer"
stub zfs "$POOL"' create) kill -TERM $PPID ;; *) exit 1 ;; esac'
upd "$NEW"
check 'rc 143' eq "$rc" 143
check 'said' eq "$(tail -n 1 "$T/work/err")" 'tower-update: making the new datasets was ended by a signal (rc 143): nothing written to the stick (a dataset it made stays)'
check '...logged' called_like '^logger -t tower-update failed: making the new datasets was ended by a signal (rc 143)'
check 'the stick untouched' untouched
check 'no scratch left' scratch_clean

# ================================================================ happy path
t happy
world
fx_entry "$NEW.conf.tmp"                    # stray from an interrupted run
mkver "$V/$NEW.tmp" "$NEW"                  # stray copy dir
mkdir -p "$V/$NEW"; echo junk > "$V/$NEW/junk" # entry-less dir of the new id: pruned, not "installed"
mkdir -p "$V/toweros-20260701.1"            # entry-less older dir
fx_efivar LoaderEntryDefault "$OLD.conf"
fx_efivar LoaderEntryPreferred "$OLD.conf"
fx_efivar LoaderConfigTimeout "menu-force"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'prints the reboot hint last' eq "$(tail -n 1 "$T/work/out")" "installed $NEW as $NEW+3.conf; reboot to try it (a trial boot: bless keeps it, or the next boot falls back)"
check 'entries = running, older blessed, new +3, memtest' \
	eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'toweros = running, older, new' eq "$(lsd "$V")" "$OLD $RUN $NEW "
check 'new base = the source bytes' diff -r "$TW_HDDSRC/$NEW" "$V/$NEW"
check 'gen = the new generation' eq "$(lsd "$G")" "$NEW "
check 'site/ untouched' eq "$(lsd "$TW_STICK/site"):$(cat "$TW_STICK/site/system.conf")" 'system.conf :[host]'
golden "$NEW" "$NEW" "$LWORDS $OPTS"
check 'entry golden' cmp "$T/work/golden" "$E/$NEW+3.conf"
check 'call order: check source → build → verify kept → rw → delete entries → sync → delete dirs → sync → copy the base → verify → rename → copy the layer → verify → rename → verify kept → +3.conf → sync → ro' \
	in_order "^verify hddsrc/$NEW\$" '^lb ' "^verify stick/toweros/$RUN\$" "^verify stick/toweros/$OLD\$" \
	"^mount -o remount,rw $TW_STICK\$" "^rm -f $E/" "^sync -f $TW_STICK\$" "^rm -rf $V/" "^sync -f $TW_STICK\$" \
	"^cp .* $V/$NEW.tmp/\$" "^sync -f $TW_STICK\$" "^verify stick/toweros/$NEW.tmp\$" "^mv $V/$NEW.tmp $V/$NEW\$" \
	"^sync -f $TW_STICK\$" "^cp .* $G/$NEW.tmp/\$" "^sync -f $TW_STICK\$" "^verify stick/gen/$NEW.tmp\$" \
	"^mv $G/$NEW.tmp $G/$NEW\$" "^sync -f $TW_STICK\$" "^verify stick/toweros/$RUN\$" "^verify stick/toweros/$OLD\$" \
	"^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$" "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'all entry deletes before any dir delete' in_order "^rm -f $E/$DEAD+0-3.conf\$" "^rm -rf $V/"
check 'entry deletes: oldest, exhausted, stray .conf.tmp' \
	eval "called 'rm -f $E/$OLDEST.conf' && called 'rm -f $E/$DEAD+0-3.conf' && called 'rm -f $E/$NEW.conf.tmp'"
check 'the delete phase never touches the kept versions' not called_like "^rm .*\($RUN\|$OLD\)"
# what goes is said and logged before it goes (an operator reading the log after the fact sees the delete set)
check 'the delete set is printed, once' eq "$(grep -c '^gen: pruning from the stick: ' "$T/work/out")" 1
pruned() { case " $(sed -n 's/^gen: pruning from the stick: //p' "$T/work/out") " in *" $1 "*) return 0 ;; esac; return 1; }
for x in "loader/entries/$OLDEST.conf" "loader/entries/$DEAD+0-3.conf" "loader/entries/$NEW.conf.tmp" "toweros/$OLDEST" \
	"toweros/$DEAD" "toweros/$NEW" "toweros/$NEW.tmp" toweros/toweros-20260701.1; do
	check "...names $x" pruned "$x"
done
for x in "loader/entries/$RUN.conf" "loader/entries/$OLD.conf" "toweros/$RUN" "toweros/$OLD" site; do
	check "...never the kept $x" not pruned "$x"
done
check 'the delete set is logged' logged "toweros-update: pruning from the stick: .*$OLDEST.conf"
check 'kept entries never renamed' not called_like "^mv .*\($RUN\|$OLD\)"
for v in LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout; do
	check "$v cleared, chattr -i first" before "chattr -i $(efivar_path $v)" "rm -f $(efivar_path $v)"
	check "$v gone" not test -e "$(efivar_path $v)"
	check "$v logged" logged "toweros-update: cleared $v"
done
check 'remounted ro exactly once, at the end' eq "$(ncalls 'remount,ro')" 1
check 'never a bare sync' not called_like '^sync *$'
check 'never reboots' not called_like '^reboot'
check 'lock taken' called 'flock -n 9'
check 'no scratch left' scratch_clean

t happy-no-older-blessed
world
rm -f "$E/$OLD.conf" "$E/$OLDEST.conf"; rm -rf "${V:?}/$OLD" "${V:?}/$OLDEST"
upd "$NEW"
check 'rc 0 with no fallback older than the running one' eq "$rc" 0
check 'toweros = running, new' eq "$(lsd "$V")" "$RUN $NEW "

t happy-pins-absent
world
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'absent pins: no chattr' not called_like '^chattr'
check '...nothing said cleared' not has "$T/work/out" cleared

t booted-id-from-manifest
world
rm -f "$(efivar_path LoaderEntrySelected)"
upd "$NEW"
check 'no LoaderEntrySelected → TOWEROS_ID of the manifest' eq "$rc" 0
check 'running kept' test -d "$V/$RUN"

t no-carry-over
# no rig mode (R175): the running cmdline's words, the old rig, knob and console words among them, never reach the entry
world
fx_cmdline "BOOT_IMAGE=x console=ttyS0,115200 $OPTS toweros.rig toweros.bless_at=60 toweros.wd_t=60 console=tty0"
upd "$NEW"
check 'rc 0' eq "$rc" 0
golden "$NEW" "$NEW" "$LWORDS $OPTS"
check 'the entry holds the layer words and the source cmdline alone' cmp "$T/work/golden" "$E/$NEW+3.conf"

# ================================================================ failures after writing
t verify-new-fails
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/toweros/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/toweros/'"$NEW"'.tmp/vmlinuz" ;; esac'
upd "$NEW"
check 'failed: the copy did not verify' gfailed 'did not verify on the stick'
check '.tmp dir removed' not test -e "$V/$NEW.tmp"
check 'no new dir' not test -e "$V/$NEW"

t fallback-damaged
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/gen/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/toweros/'"$OLD"'/vmlinuz" ;; esac'
upd "$NEW"
check 'failed: names the fallback' gfailed "fallback base $OLD damaged during the write"
check 'the new generation removed' not test -e "$G/$NEW"
check '...and the base copied' not test -e "$V/$NEW"
check 'rm -rf new → sync → ro' in_order "^rm -rf $G/$NEW\$" "^rm -rf $V/$NEW\$" "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"

t sighup-mid-copy
world
stub cp 'PATH="$REALPATH" cp "$@"
case "$*" in *"/toweros/'"$NEW"'.tmp/") kill -HUP "$PPID" ;; esac'
upd "$NEW"
check 'exit 129' eq "$rc" 129
check 'remounted ro by the trap' in_order 'remount,rw' "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'no verify of the new copy' not called_like "^verify stick/toweros/$NEW"
check 'no entry written' no_entry
check 'no scratch left' scratch_clean
t sigterm-mid-copy
world
stub cp 'PATH="$REALPATH" cp "$@"
case "$*" in *"/toweros/'"$NEW"'.tmp/") kill -TERM "$PPID" ;; esac'
upd "$NEW"
check 'exit 143' eq "$rc" 143
check 'remounted ro by the trap' called "mount -o remount,ro $TW_STICK"
t refusal-before-rw-no-ro
world
echo 1 > "$T/stub/flock.rc"
upd "$NEW"
check 'a refusal before stick_rw never remounts' not called_like 'remount'


# ================================================================ review findings
# SIGPIPE: `ssh tower tower-update <id>` without -t gets no SIGHUP when the session drops; the first write to the
# dead stdout raises SIGPIPE. The run must still finish (or at least remount ro and clear every pin).
t sigpipe-stdout-closed
world
fx_efivar LoaderEntryDefault "$OLD.conf"
fx_efivar LoaderEntryPreferred "$OLD.conf"
fx_efivar LoaderConfigTimeout "menu-force"
{ sh "$UPD" "$NEW" 2> "$T/work/err"; echo $? > "$T/work/rc"; } | true
rc=$(cat "$T/work/rc")
check 'rc 0 with stdout on a closed pipe' eq "$rc" 0
check 'remounted ro' called "mount -o remount,ro $TW_STICK"
for v in LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout; do
	check "$v cleared despite the closed stdout" not test -e "$(efivar_path $v)"
done
check 'entry written' test -f "$E/$NEW+3.conf"
check 'reboot hint still logged' called_like "^logger -t tower-update installed $NEW as $NEW+3.conf"
check 'no scratch left' scratch_clean
# updsig FILE SIG: tower-update NEW leading a process group of its own (setsid), SIG sent to it once, by the sync that
# first finds FILE (the entry, or its .conf.tmp before the rename), as a Ctrl-C, a Ctrl-\\, a dropped session or a
# TERM to the group does; the stub ignores it
updsig() {
	stub sync "trap '' HUP INT QUIT TERM
[ ! -e '$1' ] || [ -e '$T/work/sent' ] ||
	{ : > '$T/work/sent'; kill -s $2 -\"\$(cut -d' ' -f5 /proc/\$\$/stat)\"; }"
	"$(PATH=$REALPATH command -v setsid)" sh "$UPD" "$NEW" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
for sig in HUP:129 INT:130 QUIT:131 TERM:143; do
	t "signal-after-entry[${sig%:*}]"
	# a signal to the group once the entry is written: the run says its last line, rc 0
	world
	updsig "$E/$NEW+3.conf" "${sig%:*}"
	check 'the signal came' test -e "$T/work/sent"
	check 'rc 0' eq "$rc" 0
	check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
		"installed $NEW as $NEW+3.conf; reboot to try it (a trial boot: bless keeps it, or the next boot falls back)"
	check 'no scratch left' scratch_clean
	t "signal-before-entry[${sig%:*}]"
	# ...before it: gen_install's signal code passes on (a Ctrl-\'s too: it aborts, not finishes), no entry, no last
	# line, the stick ro again
	world
	updsig "$E/$NEW.conf.tmp" "${sig%:*}"
	check 'the signal came' test -e "$T/work/sent"
	check "rc ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no entry' not test -e "$E/$NEW+3.conf"
	check 'no last line' not has "$T/work/out" '^installed'
	check 'the stick ro again' called "mount -o remount,ro $TW_STICK"
	check 'no scratch left' scratch_clean
done
t stop-keys-ignored
# a Ctrl-Z (TSTP), or a tty access from the background (TTIN, TTOU), cannot stop the write, the stick rw and its lock
# held: ignored with HUP, INT, QUIT and TERM over it, in this run and in gen_install; at their defaults again once it
# returns (the last line's logger), and before it (the build). Each stub keeps its own SigIgn mask in
# $T/work/WHO.sigign, and the write's sync tower-update's too (its process group's leader: setsid) in upd.sigign
world
SIGIGN='sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$$/status" > "$T/work/$who.sigign"'
stub sync "who=write
$SIGIGN"'
sed -n "s/^SigIgn:[[:space:]]*//p" "/proc/$(cut -d" " -f5 /proc/$$/stat)/status" > "$T/work/upd.sigign"'
stub logger "case \$* in *installed*) who=last; $SIGIGN ;; esac"
stub lb "who=lb
$SIGIGN
$FAKELB"
"$(PATH=$REALPATH command -v setsid)" sh "$UPD" "$NEW" > "$T/work/out" 2> "$T/work/err"
check 'rc 0' eq $? 0
for n in 20 21 22; do
	check "the write: signal $n ignored" sigign write "$n"
	check '...in this run too' sigign upd "$n"
	check '...the build before it: at its default' not sigign lb "$n"
	check '...the last line after it: at its default' not sigign last "$n"
done
check 'HUP still ignored at the last line, as before' sigign last 1
t last-line-rc-0
# the last line is said (and logged through logger, which may fail): rc 0 all the same
world
echo 1 > "$T/stub/logger.rc"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'the last line' eq "$(tail -n 1 "$T/work/out")" \
	"installed $NEW as $NEW+3.conf; reboot to try it (a trial boot: bless keeps it, or the next boot falls back)"
t pins-cleared-before-entry
world
fx_efivar LoaderEntryPreferred "$OLD.conf"
upd "$NEW"
check 'rc 0' eq "$rc" 0
check 'pins cleared before the +3 rename (no window where a pin outvotes a +3 entry)' \
	before_like "^rm -f $(efivar_path LoaderEntryPreferred)\$" "^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$"

# stick names are never word-split or globbed: an odd name is pruned as itself, the cwd is never touched
t prune-odd-names
world
mkdir -p "$V/old copy" "$V/x[b]" "$T/cwd/copy"
echo precious > "$T/cwd/copy/f"; echo precious > "$T/cwd/xb"; echo precious > "$T/cwd/b.conf.tmp"
: > "$E/a b.conf.tmp"
(cd "$T/cwd" && sh "$UPD" "$NEW" > "$T/work/out" 2> "$T/work/err"); rc=$?
check 'rc 0' eq "$rc" 0
check 'cwd/copy survives' test -f "$T/cwd/copy/f"
check 'cwd/xb survives' test -f "$T/cwd/xb"
check 'cwd/b.conf.tmp survives' test -f "$T/cwd/b.conf.tmp"
check "'old copy' pruned from the stick" not test -e "$V/old copy"
check "'x[b]' pruned from the stick" not test -e "$V/x[b]"
check "'a b.conf.tmp' pruned" not test -e "$E/a b.conf.tmp"
check 'toweros = running, older, new' eq "$(lsd "$V")" "$OLD $RUN $NEW "
t space-counts-odd-names
world
df_avail 16384
rm -rf "${V:?}/$OLDEST" "${V:?}/$DEAD"
mkdir -p "$V/old copy"
dd if=/dev/zero of="$V/old copy/big" bs=1024 count=2048 2> /dev/null
(cd "$T/cwd" 2> /dev/null || mkdir -p "$T/cwd"; cd "$T/cwd" && sh "$UPD" "$NEW" > "$T/work/out" 2> "$T/work/err"); rc=$?
check 'a delete-set item with a space counts as free' eq "$rc" 0

# TOCTOU: the source is re-pushed between the source check and the copy. Before gen_install reads it (during the
# build, or right up to its read under the lock): --sums "$h" refuses, nothing written; once gen_install has read it:
# the copy is held to what it read
RESUM='echo EVIL > "$TW_HDDSRC/'"$NEW"'/rootfs.cpio.zst"
(cd "$TW_HDDSRC/'"$NEW"'" && PATH="$REALPATH" sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)'
t source-swapped-during-build
world
stub lb "$RESUM
$FAKELB"
upd "$NEW"
check 'refused: source changed' grefused "the source changed since it was checked (--sums): $TW_HDDSRC/$NEW"
check 'no copy made' not test -e "$V/$NEW.tmp"
check 'no gen dir' not test -e "$G/$NEW"
t source-swapped-at-lock
# after step 12, before gen_install's first read of SHA256SUMS: the re-push lands while it takes the lock
world
stub flock "$RESUM"
upd "$NEW"
check 'refused: source changed' grefused "the source changed since it was checked (--sums): $TW_HDDSRC/$NEW"
check 'the lock was taken first' called 'flock -n 9'
check 'no copy made' not test -e "$V/$NEW.tmp"
check 'no new dir' not test -e "$V/$NEW"
t source-swapped-after-check
world
stub df 'cat "$T/stub/df.out"; echo EVIL > "$TW_HDDSRC/'"$NEW"'/rootfs.cpio.zst"
cd "$TW_HDDSRC/'"$NEW"'" && PATH="$REALPATH" sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS'
upd "$NEW"
check 'failed: source changed' gfailed 'the source changed during the write'
check 'no new dir' not test -e "$V/$NEW"
check 'no .tmp dir' not test -e "$V/$NEW.tmp"
# SHA256SUMS must cover exactly the six files
t sums-partial
world
(cd "$TW_HDDSRC/$NEW" && sha256sum vmlinuz > SHA256SUMS)
echo ANYTHING > "$TW_HDDSRC/$NEW/rootfs.cpio.zst"
upd "$NEW"
check 'refused: SHA256SUMS lists one file' refused 'incomplete or corrupt source'
t sums-duplicate
world
# shellcheck disable=SC2086
(cd "$TW_HDDSRC/$NEW" && sha256sum $FILES vmlinuz > SHA256SUMS)
upd "$NEW"
check 'refused: a duplicate line' refused 'incomplete or corrupt source'
t sums-path
world
(cd "$TW_HDDSRC/$NEW" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest ./cmdline > SHA256SUMS)
upd "$NEW"
check 'refused: a path instead of a name' refused 'incomplete or corrupt source'
t sums-five
world
(cd "$TW_HDDSRC/$NEW" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs cmdline > SHA256SUMS)
echo "# unlisted" >> "$TW_HDDSRC/$NEW/manifest"
upd "$NEW"
check 'refused: manifest unlisted' refused 'incomplete or corrupt source'

# a pin that cannot be cleared outvotes the +3 entry: refuse with no entry written (the design requires the pins cleared)
t pin-clear-fails
world
fx_efivar LoaderEntryDefault "$OLD.conf"
stub rm 'case "$*" in *LoaderEntryDefault*) echo "rm: EPERM" >&2; exit 1 ;; esac
PATH="$REALPATH" exec rm "$@"'
upd "$NEW"
check 'failed: could not clear the pin' gfailed "could not clear LoaderEntryDefault ($OLD.conf)"
check 'no .conf.tmp left' not test -e "$E/$NEW.conf.tmp"

# prune failures are never ignored: a leftover toweros/<id> that survives the prune must not swallow the copy
t prune-dir-fails-leftover-new
world
mkdir -p "$V/$NEW"; echo junk > "$V/$NEW/vmlinuz"
stub rm 'case "$*" in "-rf $TW_STICK/toweros/'"$NEW"'") exit 1 ;; esac
PATH="$REALPATH" exec rm "$@"'
upd "$NEW"
check 'failed: prune failed' gfailed 'could not prune'
check 'no copy made' not called_like '^cp .*\.tmp/$'
check 'the leftover never received the copy' not test -e "$V/$NEW/$NEW.tmp"
t prune-entry-fails
world
stub rm 'case "$*" in "-f $TW_STICK/loader/entries/'"$DEAD"'+0-3.conf") exit 1 ;; esac
PATH="$REALPATH" exec rm "$@"'
upd "$NEW"
check 'failed: prune failed' gfailed 'could not prune'
check 'no dir deleted after a failed entry delete' not called_like "^rm -rf $V/"
check 'no copy made' not called_like '^cp .*\.tmp/$'
t leftover-survives-prune
world
mkdir -p "$V/$NEW"; echo junk > "$V/$NEW/vmlinuz"
stub rm 'case "$*" in "-rf $TW_STICK/toweros/'"$NEW"'") exit 0 ;; esac
PATH="$REALPATH" exec rm "$@"'
upd "$NEW"
check 'a silent rm that leaves toweros/<id>' gfailed "$V/$NEW still exists after the prune"
check 'the leftover never received the copy' not test -e "$V/$NEW/$NEW.tmp"

t rename-lands-inside
world
stub mv 'case "$*" in "$TW_STICK/toweros/'"$NEW"'.tmp $TW_STICK/toweros/'"$NEW"'") mkdir -p "$TW_STICK/toweros/'"$NEW"'" ;; esac
PATH="$REALPATH" exec mv "$@"'
upd "$NEW"
check 'a dir appearing before the rename' gfailed "did not produce $V/$NEW"

finish
