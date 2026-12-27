#!/bin/sh
# tests/gen.test.sh: rootfs/usr/lib/toweros/gen.sh (R174, design §3.12a: the stick, one stick writer). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh gen
# shellcheck shell=sh disable=SC2016,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
. "$TW_LIB"

GEN=$ROOT/rootfs/usr/lib/toweros/gen.sh
E=$TW_STICK/loader/entries
V=$TW_STICK/toweros
G=$TW_STICK/gen
B1=toweros-20261001.1     # the running generation's base
B0=toweros-20260901.1     # the fallback's base
BX=toweros-20260801.1     # the base of a generation the prune takes
RUN=toweros-20261005.1    # running, blessed, on B1
OLD=toweros-20261002.1    # the newest blessed one older than RUN, on B0: the fallback, kept
OLDEST=toweros-20260815.1 # an older blessed one, on BX: pruned
DEAD=toweros-20261004.1   # exhausted (+0-3), on B1: pruned
TRY=toweros-20261006.1    # a trial
NB=toweros-20261101.1     # the base being installed, in $TW_HDDSRC
NEW=toweros-20261208.1    # the generation being installed
BOPTS='quiet panic=10'    # every base's cmdline
WORDS='intel_iommu=on iommu=pt' # the site's kernel words: the layer manifest's cmdline record
SRC=$T/work/gen # GENSRC: gen_build's OUTDIR, in scratch

has() { grep -q -- "$2" "$1"; }
lsd() { (cd "$1" && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' '); }
no_entry() { for _f in "$E/$NEW"*; do [ -e "$_f" ] && return 1; done; return 0; } # none for NEW, of any name

# mkbase DIR ID [CMDLINE]: a base's version dir (the six files + SHA256SUMS)
mkbase() {
	mkdir -p "$1"
	for f in vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs; do echo "$2 $f" > "$1/$f"; done
	printf 'TOWEROS_ID=%s\nTOWEROS_BUILT=x\n# pkg busybox\n' "$2" > "$1/manifest"
	printf '%s\n' "${3:-$BOPTS}" > "$1/cmdline"
	bsum "$1"
}
bsum() { (cd "$1" && PATH=$REALPATH sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS); } # re-seal a base after an edit
# mkgen DIR ID BASE [WORDS]: a generation's layer dir (layer.cpio.zst, layer.manifest, base = BASE and a newline,
# SHA256SUMS listing the three)
mkgen() {
	mkdir -p "$1"
	echo "$2 layer" > "$1/layer.cpio.zst"
	printf '# towerOS layer manifest\nbase %s\nsite 0\nepoch 1\ncmdline %s\npath f 0644 0:0 - etc/x\n' \
		"$3" "${4-$WORDS}" > "$1/layer.manifest"
	printf '%s\n' "$3" > "$1/base"
	gsum "$1"
}
gsum() { (cd "$1" && PATH=$REALPATH sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS); } # re-seal a layer dir after an edit
# stickgen ID BASE [COUNTER]: generation ID on the stick, gen/ID and its entry ID[COUNTER].conf
stickgen() {
	mkgen "$G/$1" "$1" "$2"
	entry_conf "$1" "$WORDS $BOPTS" "$2" > "$E/$1${3:-}.conf"
}
# golden ID BASE OPTIONS: a generation's entry (design §3.12a), written out here rather than through entry_conf
golden() {
	printf 'title towerOS %s\nlinux /toweros/%s/vmlinuz\ninitrd /toweros/%s/intel-ucode.img\ninitrd /toweros/%s/rootfs.cpio.zst\ninitrd /gen/%s/layer.cpio.zst\noptions %s\n' \
		"$1" "$2" "$2" "$2" "$1" "$3" > "$T/work/golden"
}
# modes: each write on the stick $T/calls logs whose mount mode is not its own: rm, mkdir and a layer's cp ordered (the
# last remount rw,sync), a base's cp and mv not
modes() {
	awk -v s="$TW_STICK" '
	$1 == "mount" { m = ($3 ~ /,sync/) ? "sync" : "async"; next }
	index($0, s "/") == 0 || $1 !~ /^(rm|mkdir|cp|mv)$/ { next }
	{ w = ($1 == "mv" || ($1 == "cp" && $NF ~ "/toweros/")) ? "async" : "sync"; if (m != w) print m ": " $0 }' "$T/calls"
}
df_avail() {
	printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sdb1 7800000 1000 %s 1%% %s\n' \
		"$1" "$TW_STICK" > "$T/stub/df.out"
	stub df
}

# world: a healthy stick (bases B1 B0 BX; generations RUN OLD OLDEST DEAD; memtest; site/), NB in $TW_HDDSRC and a
# layer for NEW on NB in $SRC, ready for a successful install of NEW
world() {
	mkbase "$V/$B1" "$B1"
	mkbase "$V/$B0" "$B0"
	mkbase "$V/$BX" "$BX"
	stickgen "$RUN" "$B1"
	stickgen "$OLD" "$B0"
	stickgen "$OLDEST" "$BX"
	stickgen "$DEAD" "$B1" +0-3
	fx_entry memtest.conf 'title memtest'
	mkdir -p "$TW_STICK/site"
	echo '[host]' > "$TW_STICK/site/system.conf"
	fx_efivar LoaderEntrySelected "$RUN.conf"
	fx_manifest "$RUN"
	mkbase "$TW_HDDSRC/$NB" "$NB"
	mkgen "$SRC" "$NEW" "$NB"
	stub mountpoint
	stub sync
	df_avail 4000000
	passthru cp
	passthru mv
	passthru rm
	passthru mkdir
	stub sha256sum 'case $1 in -c) echo "verify ${PWD#"$T"/}" >> "$T/calls" ;; esac
PATH="$REALPATH" exec sha256sum "$@"'
}
# onbase BASE: the layer in $SRC built on BASE instead
onbase() { PATH=$REALPATH rm -rf "$SRC" && mkgen "$SRC" "$NEW" "$1"; }

# snap: the stick and the efivars, names and bytes
snap() {
	(
		cd "$T" || exit 1
		find stick efivars | LC_ALL=C sort
		find stick efivars -type f | LC_ALL=C sort | while IFS= read -r f; do PATH=$REALPATH sha256sum "$f"; done
	)
}
untouched() { snap | cmp -s - "$T/work/before"; }
# gi ARGS…: gen_install in a shell of its own, as its callers run it (lib.sh, then gen.sh): rc in $rc, stdout and
# stderr in $T/work/{out,err}; the stick and the efivars as they were before it ran in $T/work/before
gi() {
	snap > "$T/work/before"
	sh -c '. "$TW_LIB" && . "$1" && shift && gen_install "$@"' gi "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
install() { gi "$TW_HDDSRC/$NB" "$SRC" "$NEW"; } # the install world() is ready for
# refused BRE: rc 2, "gen: …BRE" on stderr and logged, the stick never remounted rw, nothing on it or in the efivars
# changed
refused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "^gen: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	logged "refused: .*$1" || { echo "    kmsg: $(cat "$TW_KMSG")"; _ok=1; }
	not called_like 'remount,rw' || { echo '    remounted rw'; _ok=1; }
	untouched || { echo '    the stick or the efivars changed'; _ok=1; }
	return $_ok
}
# failed BRE: rc 1, "gen: …BRE" on stderr and logged, no entry for NEW, the stick remounted ro after rw
failed() {
	_ok=0
	eq "$rc" 1 || _ok=1
	has "$T/work/err" "^gen: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	logged "failed: .*$1" || { echo "    kmsg: $(cat "$TW_KMSG")"; _ok=1; }
	no_entry || { echo "    an entry: $(lsd "$E")"; _ok=1; }
	in_order 'remount,rw' "^mount -o remount,ro $TW_STICK\$" || _ok=1
	return $_ok
}
# waysout TMP KEPT (BREs): the refusal says the way out: fsck.vfat -r, TMP truncated (never KEPT), until fsck.vfat -n
# names neither, a KEPT emptied (an fsck.vfat -a) given TMP's bytes, then TMP removed by hand (bytes alone cannot tell a
# copy of its own from a twin)
waysout() {
	check '...the way out' has "$T/work/err" "On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering $1 whenever it asks which to truncate (never $2) and Delete to an orphaned long name; if $2 is then empty or gone (an fsck\.vfat -a truncates either name), copy $1 onto it; then remove $1 by hand if it is still there: once no clusters are shared it is empty or a copy of its own, which bytes alone cannot tell from a twin"
}
pruned() { case " $(sed -n 's/^gen: pruning from the stick: //p' "$T/work/out") " in *" $1 "*) return 0 ;; esac; return 1; }

# ================================================================ writes
t install-first
world
install
check 'rc 0' eq "$rc" 0
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'the base copied to toweros/<base>' diff -r "$TW_HDDSRC/$NB" "$V/$NB"
check 'the layer copied to gen/<id>' diff -r "$SRC" "$G/$NEW"
golden "$NEW" "$NB" "$WORDS $BOPTS"
check 'the entry: <id>+3.conf, the base kernel and initrds, then the layer; the layer words, then the base cmdline' \
	cmp "$T/work/golden" "$E/$NEW+3.conf"
check 'entries: the running one, the fallback, the new trial, memtest' \
	eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'gen: the running one, the fallback, the new one' eq "$(lsd "$G")" "$OLD $RUN $NEW "
check 'toweros: the bases those use' eq "$(lsd "$V")" "$B0 $B1 $NB "
check 'site/ untouched' eq "$(cat "$TW_STICK/site/system.conf")" '[host]'
check 'call order: verify kept → rw → entries → sync → dirs → sync → base copy → layer copy → verify kept → entry → ro' \
	in_order "^verify stick/gen/$RUN\$" "^verify stick/gen/$OLD\$" "^verify stick/toweros/$B1\$" "^verify stick/toweros/$B0\$" \
	"^mount -o remount,rw $TW_STICK\$" "^rm -f $E/" "^sync -f $TW_STICK\$" "^rm -rf $TW_STICK/" "^sync -f $TW_STICK\$" \
	"^cp .* $V/$NB.tmp/\$" "^sync -f $TW_STICK\$" "^verify stick/toweros/$NB.tmp\$" "^mv $V/$NB.tmp $V/$NB\$" \
	"^sync -f $TW_STICK\$" "^cp .* $G/$NEW.tmp/\$" "^sync -f $TW_STICK\$" "^verify stick/gen/$NEW.tmp\$" \
	"^mv $G/$NEW.tmp $G/$NEW\$" "^sync -f $TW_STICK\$" \
	"^verify stick/gen/$RUN\$" "^verify stick/gen/$OLD\$" "^verify stick/toweros/$B1\$" "^verify stick/toweros/$B0\$" \
	"^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$" "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'each removal, new dir and small file ordered (stick_ordered), the base copied and every rename not' in_order \
	"^mount -o remount,rw,sync $TW_STICK\$" "^rm -f $E/" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^rm -rf $TW_STICK/" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^mkdir -p $V/$NB.tmp\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^cp .* $V/$NB.tmp/\$" "^mv $V/$NB.tmp $V/$NB\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^mkdir -p $G/$NEW.tmp\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^cp .* $G/$NEW.tmp/\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mv $G/$NEW.tmp $G/$NEW\$" \
	"^mount -o remount,rw,sync $TW_STICK\$" "^mount -o remount,rw,async $TW_STICK\$" \
	"^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$"
check '...so at each command: rm, mkdir and the layer under sync, the base and mv not' eq "$(modes)" ''
check 'every entry delete before any dir delete' in_order "^rm -f $E/$DEAD+0-3.conf\$" "^rm -rf $TW_STICK/"
for x in "loader/entries/$OLDEST.conf" "loader/entries/$DEAD+0-3.conf" "gen/$OLDEST" "gen/$DEAD" "toweros/$BX"; do
	check "the prune names $x" pruned "$x"
done
for x in "loader/entries/$RUN.conf" "loader/entries/$OLD.conf" loader/entries/memtest.conf "gen/$RUN" "gen/$OLD" \
	"toweros/$B1" "toweros/$B0" site; do
	check "...never the kept $x" not pruned "$x"
done
check 'the prune is logged' logged "pruning from the stick: .*$OLDEST.conf"
check 'the prune never touches what is kept' not called_like "^rm .*\($RUN\|$OLD\|$B1\|$B0\|memtest\|site\)"
check 'the last line says what was written' eq "$(tail -n 1 "$T/work/out")" "gen: wrote $NEW+3.conf (base $NB)"
check 'gen/<id> holds the four files' eq "$(lsd "$G/$NEW")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
check 'the lock' called 'flock -n 9'
check 'the lock file is $TW_RUN/toweros/stick.lock' test -e "$TW_RUN/toweros/stick.lock"
check 'remounted ro exactly once, at the end' eq "$(ncalls 'remount,ro')" 1
check 'never a bare sync' not called_like '^sync *$'
check 'never reboots' not called_like '^reboot'

t install-shared-base
# a generation on the base the stick holds already, passed as the stick's own copy (tower-config boot)
world
onbase "$B1"
gi "$V/$B1" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'no base copied' not called_like "^cp .*/toweros/"
check 'toweros: B0 B1' eq "$(lsd "$V")" "$B0 $B1 "
golden "$NEW" "$B1" "$WORDS $BOPTS"
check 'the entry boots B1' cmp "$T/work/golden" "$E/$NEW+3.conf"
t install-shared-base-from-source
# the same base from $TW_HDDSRC, with the stick's bytes: nothing copied
world
PATH=$REALPATH cp -r "$V/$B1" "$TW_HDDSRC/$B1"
onbase "$B1"
gi "$TW_HDDSRC/$B1" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'no base copied' not called_like "^cp .*/toweros/"
check 'the layer copied' diff -r "$SRC" "$G/$NEW"
t install-second-generation
# NEW on NB, blessed; then a second generation on NB copies no base, and keeps NEW (running) and RUN (its fallback)
world
install
check 'the first: rc 0' eq "$rc" 0
PATH=$REALPATH mv "$E/$NEW+3.conf" "$E/$NEW.conf"
fx_efivar LoaderEntrySelected "$NEW.conf"
fx_manifest "$NEW"
N2=toweros-20261208.2
PATH=$REALPATH rm -rf "$SRC"
mkgen "$SRC" "$N2" "$NB"
: > "$T/calls"
gi "$TW_HDDSRC/$NB" "$SRC" "$N2"
check 'the second: rc 0' eq "$rc" 0
check 'no base copied' not called_like "^cp .*/toweros/"
check 'gen: RUN, NEW, the second' eq "$(lsd "$G")" "$RUN $NEW $N2 "
check 'toweros: B1 NB (B0 went with OLD)' eq "$(lsd "$V")" "$B1 $NB "
check 'entries: RUN, NEW, the second +3, memtest' eq "$(lsd "$E")" "memtest.conf $RUN.conf $NEW.conf $N2+3.conf "

t prune-unused-base
world
mkbase "$V/toweros-20260701.1" toweros-20260701.1 # a base no entry uses
install
check 'rc 0' eq "$rc" 0
check 'the base only a pruned generation used is gone' not test -e "$V/$BX"
check 'a base no entry used is gone' not test -e "$V/toweros-20260701.1"
check 'the bases a kept generation uses stay' eq "$(lsd "$V")" "$B0 $B1 $NB "
t prune-unused-base-shared-fallback
# the fallback on the running one's base: no kept generation uses B0 any more
world
PATH=$REALPATH rm -rf "$E/$OLD.conf" "${G:?}/$OLD"
stickgen "$OLD" "$B1"
install
check 'rc 0' eq "$rc" 0
check 'B0 is gone' eq "$(lsd "$V")" "$B1 $NB "

t keep-blessed-older
world
PATH=$REALPATH cp -r "$G/$OLD" "$T/work/old-gen"
PATH=$REALPATH cp -r "$V/$B0" "$T/work/old-base"
PATH=$REALPATH cp "$E/$OLD.conf" "$T/work/old.conf"
install
check 'rc 0' eq "$rc" 0
check 'the fallback entry kept as it was' cmp "$T/work/old.conf" "$E/$OLD.conf"
check '...its generation' diff -r "$T/work/old-gen" "$G/$OLD"
check '...its base' diff -r "$T/work/old-base" "$V/$B0"
check 'an older blessed one is not kept' not test -e "$E/$OLDEST.conf"
check '...nor its generation' not test -e "$G/$OLDEST"
t keep-plain-fallback
# a fallback made before generations: a plain entry, toweros/<id> its own base, no gen/ dir
world
PATH=$REALPATH rm -rf "$E/$OLD.conf" "${G:?}/$OLD"
entry_conf "$OLD" "$BOPTS" > "$E/$OLD.conf"
mkbase "$V/$OLD" "$OLD"
install
check 'rc 0' eq "$rc" 0
check 'its toweros/<id> kept' test -d "$V/$OLD"
check 'toweros: B1 OLD NB' eq "$(lsd "$V")" "$B1 $OLD $NB "
check 'gen: RUN NEW' eq "$(lsd "$G")" "$RUN $NEW "

t base-src-on-stick-kept
# tower-config boot --base BX: the base passed is the stick's own copy, which no kept generation uses; it stays
world
onbase "$BX"
gi "$V/$BX" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'no base copied' not called_like "^cp .*/toweros/"
check 'toweros: BX B0 B1' eq "$(lsd "$V")" "$BX $B0 $B1 "
golden "$NEW" "$BX" "$WORDS $BOPTS"
check 'the entry boots BX' cmp "$T/work/golden" "$E/$NEW+3.conf"

t tmp-leftovers-pruned
# a power cut mid-write leaves *.tmp, or a renamed dir with no entry: the next writer prunes them
world
mkdir -p "$G/x.tmp" "$V/y.tmp" "$G/$NEW.tmp" "$G/$NEW" "$V/$NB"
echo part > "$G/x.tmp/layer.cpio.zst"
echo part > "$V/y.tmp/vmlinuz"
echo junk > "$G/$NEW/junk"
echo junk > "$V/$NB/junk"
fx_entry z.conf.tmp
install
check 'rc 0' eq "$rc" 0
check 'gen/x.tmp gone' not test -e "$G/x.tmp"
check 'toweros/y.tmp gone' not test -e "$V/y.tmp"
check 'loader/entries/z.conf.tmp gone' not test -e "$E/z.conf.tmp"
check 'gen/<id>.tmp gone' not test -e "$G/$NEW.tmp"
check 'an entry-less gen/<id> is written afresh' diff -r "$SRC" "$G/$NEW"
check 'an entry-less toweros/<base> is written afresh' diff -r "$TW_HDDSRC/$NB" "$V/$NB"
t prune-odd-names
# stick names are never word-split or globbed: an odd name is pruned as itself, the cwd never touched
world
mkdir -p "$V/old copy" "$G/x[b]" "$T/cwd/copy"
echo precious > "$T/cwd/copy/f"
echo precious > "$T/cwd/xb"
: > "$E/a b.conf.tmp"
cd "$T/cwd" || exit 1
install
cd / || exit 1
check 'rc 0' eq "$rc" 0
check 'cwd/copy survives' test -f "$T/cwd/copy/f"
check 'cwd/xb survives' test -f "$T/cwd/xb"
check "'old copy' pruned" not test -e "$V/old copy"
check "'x[b]' pruned" not test -e "$G/x[b]"
check "'a b.conf.tmp' pruned" not test -e "$E/a b.conf.tmp"
for tw in "$OLD:the kept fallback" "$OLDEST:an entry the prune takes" "$DEAD+0-3:an exhausted entry"; do
	t "twin-refused[${tw#*:}]"
	# a *.conf.tmp with the very bytes of an entry of its id is a cut rename's second name for that entry's clusters
	# [E30]: the prune's rm would free the clusters the entry still uses (twice, the entry pruned too). Refused before
	# any write, both named, fsck.vfat on the pulled stick
	world
	cp "$E/${tw%%:*}.conf" "$E/${tw%%:*}.conf.tmp"
	install
	check 'refused: the twin and its entry named' \
		refused "loader/entries/${tw%%:*}\.conf\.tmp holds the very bytes of loader/entries/${tw%%:*}\.conf, maybe a cut rename's second name for its clusters"
	waysout "loader/entries/${tw%%:*}\.conf\.tmp" "loader/entries/${tw%%:*}\.conf"
done
for tw in "$OLDEST+1-2:$OLDEST:a cut bless, an id the prune takes" "$OLD+1-2:$OLD:a cut bless, the kept fallback" \
	"$DEAD+1-2:$DEAD+0-3:a cut mark_bad, an exhausted id"; do
	t "versioned-twin-refused[${tw##*:}]"
	# two entry files of one id with the same bytes are a cut rename's two names on one chain [E30]: the prune would
	# free it twice (fat_fs_error, the stick ro mid-prune), and a kept id's duplicate leaves the operator one obvious
	# move, removing a name, which frees the other's clusters. Refused before any write, with the way out
	world
	k=${tw#*:} k=${k%%:*}
	cp "$E/$k.conf" "$E/${tw%%:*}.conf"
	install
	check 'refused: the twin and the name kept' \
		refused "loader/entries/${tw%%:*}\.conf holds the very bytes of loader/entries/$k\.conf, maybe a cut rename's second name"
	waysout "loader/entries/${tw%%:*}\.conf" "loader/entries/$k\.conf"
done
t twins-each-a-line
# three twins (an entry's .conf.tmp, a cut bless, a dir): each its own refusal line, on stderr and in the kernel log,
# every record whole (a line of three would pass the 1024 bytes /dev/kmsg takes, and be dropped whole)
world
cp "$E/$OLD.conf" "$E/$OLD.conf.tmp"
cp "$E/$OLDEST.conf" "$E/$OLDEST+1-2.conf"
cp -r "$G/$OLD" "$G/$OLD.tmp"
install
check 'refused' refused 'a twin on the stick, nothing written: '
check 'three lines on stderr, one a twin' eq "$(grep -c '^gen: a twin on the stick, nothing written: [^ ]* holds the very ' "$T/work/err")" 3
check 'three records, one a twin' eq "$(grep -c 'refused: a twin on the stick, nothing written: [^ ]* holds the very ' "$TW_KMSG")" 3
check 'each with its way out' eq "$(grep -c 'so the stick is refused until it is gone$' "$TW_KMSG")" 3
check 'every record whole' whole
t twin-unread-refused
# a comparison that cannot read fails closed (lib.sh's entry_twins, dir_twins): refused as a twin, said so
world
cp "$E/$OLD.conf" "$E/$OLD.conf.tmp"
cp -r "$G/$OLD" "$G/$OLD.tmp"
stub cmp 'case "$*" in *loader/entries/*) exit 2 ;; esac; PATH="$REALPATH" exec cmp "$@"'
stub diff 'exit 2'
install
check 'refused: each said, the read failed' \
	refused "loader/entries/$OLD\.conf\.tmp could not be compared with loader/entries/$OLD\.conf (a read failed): counted as a twin"
check '...the dir too' has "$T/work/err" "gen/$OLD\.tmp could not be compared with gen/$OLD (a read failed)"
check 'every record whole' whole
t twin-refused-pin-kept
# a fallback pinned by bless (a failed trial whose rename was refused for a twin) stays while the twin does: an install
# refuses before step 9, which alone clears it; the repaired stick's next install clears it, and sd-boot's own order
# (the new +3 entry first) is back
world
fx_efivar LoaderEntryDefault "$OLD.conf"
cp "$E/$OLD.conf" "$E/$OLD.conf.tmp"
install
check 'refused' refused "loader/entries/$OLD\.conf\.tmp holds the very bytes of loader/entries/$OLD\.conf"
check 'the pin kept' test -e "$(efivar_path LoaderEntryDefault)"
rm -f "$E/$OLD.conf.tmp"
install
check 'repaired: rc 0' eq "$rc" 0
check '...the pin cleared' not test -e "$(efivar_path LoaderEntryDefault)"
check '...said' has "$T/work/out" "^gen: cleared LoaderEntryDefault ($OLD\.conf)\$"
check '...the trial written' test -f "$E/$NEW+3.conf"
# MARK, bless's mark of a trial it did not bless (TowerOSFailedTrial, towerOS's GUID; lib.sh's tw_failed_trial)
MARK=$TW_EFIVARS/TowerOSFailedTrial-$TW_GUID_TW
t twin-failed-trial
# a trial bless did not bless (TRY, newer than RUN: its mark_bad refused for a cut bless's counter-less twin, the
# fallback RUN pinned and booted): the twin line says what bless's own refusal said, the counter-less name the one to
# empty, never to keep, the counted one removed or renamed +0, and what the next install does. Repaired so, the next
# install prunes TRY, clears the pin and the mark, and writes its trial
world
stickgen "$TRY" "$B1"
cp "$E/$TRY.conf" "$E/$TRY+1-2.conf"
fx_efivar LoaderEntryDefault "$RUN.conf"
fx_efivar_guid TowerOSFailedTrial "$TRY" "$TW_GUID_TW"
install
check 'refused: the counter-less name never to keep' \
	refused "loader/entries/$TRY\.conf holds the very bytes of loader/entries/$TRY+1-2\.conf, maybe a cut rename's second name for its clusters \[E30\], and the trial of its id was not blessed: never keep loader/entries/$TRY\.conf, which would boot it as blessed\. On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering loader/entries/$TRY\.conf whenever it asks which to truncate; then remove loader/entries/$TRY\.conf by hand, whatever fsck left in it, and remove loader/entries/$TRY+1-2\.conf too or rename it loader/entries/$TRY+0-2\.conf (a +0 name: sd-boot boots it only when no other entry can)\. The next install, once no twin is left, prunes $TRY and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept\$"
check '...every record whole' whole
check '...the pin and the mark kept' test -e "$(efivar_path LoaderEntryDefault)" -a -e "$MARK"
PATH=$REALPATH rm "$E/$TRY.conf"
PATH=$REALPATH mv "$E/$TRY+1-2.conf" "$E/$TRY+0-2.conf"
install
check 'repaired as said: rc 0' eq "$rc" 0
check '...the trial pruned, entry and generation' not test -e "$E/$TRY+0-2.conf" -o -e "$G/$TRY"
check '...the pin cleared' not test -e "$(efivar_path LoaderEntryDefault)"
check '...the mark cleared' not test -e "$MARK"
check '...said' has "$T/work/out" "^gen: cleared TowerOSFailedTrial ($TRY)\$"
check '...the new trial written' test -f "$E/$NEW+3.conf"
t twin-failed-trial-other-id
# a mark of another id: twin_order's order, the counter-less name kept
world
stickgen "$TRY" "$B1"
cp "$E/$TRY.conf" "$E/$TRY+1-2.conf"
fx_efivar_guid TowerOSFailedTrial "$OLDEST" "$TW_GUID_TW"
install
check 'another id marked: the counted name to empty' \
	refused "loader/entries/$TRY+1-2\.conf holds the very bytes of loader/entries/$TRY\.conf, maybe a cut rename's second name"
waysout "loader/entries/$TRY+1-2\.conf" "loader/entries/$TRY\.conf"
for k in "$RUN:the generation booted" "$OLD:its fallback"; do
	t "failed-trial-kept-refused[${k#*:}]"
	# the marked id in the keep set (a counter-less twin kept and booted, or chosen in the menu): an install would keep
	# as blessed a trial bless did not bless. Refused before any write, with the ways out
	world
	fx_efivar_guid TowerOSFailedTrial "${k%%:*}" "$TW_GUID_TW"
	install
	check 'refused' refused "${k%%:*} is a trial bless did not bless (its mark TowerOSFailedTrial), and this install would keep it as blessed: boot another entry (sd-boot's menu) and install again, which prunes it; or, to keep ${k%%:*} all the same, clear the mark by hand: chattr -i $MARK, then rm it\$"
done
t twin-failed-countdown-repaired
# a cut countdown's twin of a trial bless did not bless (TRY+3 and TRY+2-1: the countdown refused, the fallback RUN
# pinned and booted, TRY marked): the line keeps the name with fewer tries left. Repaired so, its survivor still has
# tries, and the pin keeps it from booting, so it never counts down: no pending trial (gen_trial_pending skips the
# marked id), and the install prunes it, clears the pin and the mark, and writes its trial
world
stickgen "$TRY" "$B1" +3
cp "$E/$TRY+3.conf" "$E/$TRY+2-1.conf"
fx_efivar LoaderEntryDefault "$RUN.conf"
fx_efivar_guid TowerOSFailedTrial "$TRY" "$TW_GUID_TW"
install
check 'refused: TRY+3 the name to empty, TRY+2-1 kept' \
	refused "loader/entries/$TRY+3\.conf holds the very bytes of loader/entries/$TRY+2-1\.conf, maybe a cut rename's second name"
waysout "loader/entries/$TRY+3\.conf" "loader/entries/$TRY+2-1\.conf"
PATH=$REALPATH rm "$E/$TRY+3.conf"
check 'repaired: TRY+2-1 is no pending trial' eq "$(sh -c '. "$TW_LIB" && . "$1" && gen_trial_pending; echo "rc $?"' x "$GEN")" 'rc 1'
install
check '...the install: rc 0' eq "$rc" 0
check '...TRY pruned, entry and generation' not test -e "$E/$TRY+2-1.conf" -o -e "$G/$TRY"
check '...the pin cleared' not test -e "$(efivar_path LoaderEntryDefault)"
check '...the mark cleared' not test -e "$MARK"
check '...the new trial written' test -f "$E/$NEW+3.conf"
t trial-pending-unmarked
# without the mark, the same survivor is a pending trial, as ever: refused
world
stickgen "$TRY" "$B1" +2-1
install
check 'refused' refused "a trial is pending: $TRY+2-1\.conf\$"
fx_efivar_guid TowerOSFailedTrial "$OLDEST" "$TW_GUID_TW"
install
check 'another id marked: refused all the same' refused "a trial is pending: $TRY+2-1\.conf\$"
t failed-trial-mark-not-cleared
# a mark that cannot be cleared names an id the prune took: said, and the install goes on
world
fx_efivar_guid TowerOSFailedTrial "$OLDEST" "$TW_GUID_TW"
stub rm 'case "$*" in *TowerOSFailedTrial*) exit 1 ;; esac; PATH="$REALPATH" exec rm "$@"'
install
check 'rc 0' eq "$rc" 0
check 'said' has "$T/work/out" "^gen: could not clear TowerOSFailedTrial ($OLDEST): it names an id no longer on the stick\$"
check 'the trial written' test -f "$E/$NEW+3.conf"
t versioned-dup-other-bytes-pruned
# a pruned id's second entry file with other bytes has clusters of its own: pruned with it
world
echo 'title other' > "$E/$OLDEST+0-1.conf"
install
check 'rc 0' eq "$rc" 0
check 'both pruned' not test -e "$E/$OLDEST+0-1.conf" -o -e "$E/$OLDEST.conf"
t tmp-other-bytes-pruned
# a *.conf.tmp with other bytes than its id's entry is a cut copy with clusters of its own: pruned
world
echo 'title cut' > "$E/$OLD.conf.tmp"
install
check 'rc 0' eq "$rc" 0
check 'pruned' not test -e "$E/$OLD.conf.tmp"
check '...said' pruned "loader/entries/$OLD.conf.tmp"
for tw in "gen/$OLD:the kept fallback's layer" "toweros/$B0:the kept fallback's base" "gen/$OLDEST:a layer the prune takes" \
	"toweros/$BX:a base the prune takes"; do
	t "dir-twin-refused[${tw#*:}]"
	# a *.tmp dir with the whole tree of the dir beside it is _gen_copy's `mv X.tmp X` cut between its two writes [E30]:
	# the prune's rm -rf of it would take the kept dir's files and free its clusters (or free them twice, the dir pruned
	# too). Refused before any write, both named, with the way out
	world
	cp -r "$TW_STICK/${tw%%:*}" "$TW_STICK/${tw%%:*}.tmp"
	install
	check 'refused: the twin and its dir named' \
		refused "${tw%%:*}\.tmp holds the very tree of ${tw%%:*}, maybe a cut rename's second name for its clusters"
	waysout "${tw%%:*}\.tmp" "${tw%%:*}"
done
t dir-tmp-cut-copy-pruned
# a *.tmp dir that differs from the dir beside it (a copy cut short: a file missing, one short) has clusters of its own:
# pruned, and the dir beside it kept
world
cp -r "$G/$OLD" "$G/$OLD.tmp"
rm "$G/$OLD.tmp/base"
cp -r "$V/$B0" "$V/$B0.tmp"
echo cut > "$V/$B0.tmp/rootfs.cpio.zst"
install
check 'rc 0' eq "$rc" 0
check 'pruned, said' pruned "gen/$OLD.tmp"
check '...and the base' pruned "toweros/$B0.tmp"
check 'gone' not test -e "$G/$OLD.tmp" -o -e "$V/$B0.tmp"
check 'the kept dirs whole' cold_verify "$G/$OLD"
check '...both' cold_verify "$V/$B0"

t pins-cleared
world
fx_efivar LoaderEntryDefault "$OLD.conf"
fx_efivar LoaderEntryPreferred "$OLD.conf"
fx_efivar LoaderConfigTimeout menu-force
install
check 'rc 0' eq "$rc" 0
for v in LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout; do
	check "$v cleared, chattr -i first" before "chattr -i $(efivar_path $v)" "rm -f $(efivar_path $v)"
	check "$v gone" not test -e "$(efivar_path $v)"
	check "$v said" has "$T/work/out" "^gen: cleared $v"
done
check 'cleared before the +3 entry exists' \
	before_like "^rm -f $(efivar_path LoaderEntryPreferred)\$" "^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$"
t pins-absent
world
install
check 'rc 0' eq "$rc" 0
check 'no pin: no chattr' not called_like '^chattr'

t new-trial-marked
# the new trial's id in TowerOSNewTrial (towerOS's GUID): early and the backstop bound its failures before the stick
# (R184). One an older install left is overwritten, after the pins and before the +3 entry exists; nothing said
NT=$TW_EFIVARS/TowerOSNewTrial-$TW_GUID_TW
world
fx_efivar LoaderEntryDefault "$OLD.conf"
fx_efivar_guid TowerOSNewTrial "$OLD" "$TW_GUID_TW"
install
check 'rc 0' eq "$rc" 0
check 'TowerOSNewTrial holds NEW' holds "$NT" "$NEW"
check 'written after the pins' before_like "^rm -f $(efivar_path LoaderEntryDefault)\$" "^chattr -i $NT\$"
check '...and before the +3 entry exists' before_like "^chattr -i $NT\$" "^mv $E/$NEW.conf.tmp $E/$NEW+3.conf\$"
check 'nothing said' not has "$T/work/out" TowerOSNewTrial

t new-trial-mark-not-written
# a mark that cannot be written is said; the entry is written all the same (that trial is retried as before)
world
mkdir -p "$NT"
install
check 'rc 0' eq "$rc" 0
check 'the trial written' test -f "$E/$NEW+3.conf"
check 'said' has "$T/work/out" "^gen: could not mark $NEW in TowerOSNewTrial: "

t install-five-args
# no EXTRA (R175): a fourth argument is a usage error, whatever the running cmdline holds
world
fx_cmdline "$BOPTS toweros.rig console=ttyS0,115200 toweros.bless_at=60"
gi "$TW_HDDSRC/$NB" "$SRC" "$NEW" 'toweros.rig'
check 'BASESRC GENSRC GENID EXTRA: refused, usage' refused 'usage: gen_install \[--replace\] \[--supersede\] \[--switch\] \[--sums HASH\] BASESRC GENSRC GENID$'
gi --sums "$(PATH=$REALPATH sha256sum < "$TW_HDDSRC/$NB/SHA256SUMS" | cut -d' ' -f1)" "$TW_HDDSRC/$NB" "$SRC" "$NEW" 'toweros.rig'
check '... after --sums HASH too' refused 'usage: gen_install'
t no-layer-words
world
mkgen "$SRC" "$NEW" "$NB" ''
install
check 'rc 0' eq "$rc" 0
golden "$NEW" "$NB" "$BOPTS"
check 'no layer words: the base cmdline alone' cmp "$T/work/golden" "$E/$NEW+3.conf"
t source-extra-file
world
echo log > "$SRC/build.log"
install
check 'rc 0' eq "$rc" 0
check 'an unlisted file is not copied' not test -e "$G/$NEW/build.log"

# ================================================================ --replace
t replace-untried-same-base
world
stickgen "$TRY" "$B1" +3
onbase "$B1"
gi --replace "$V/$B1" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'the untried trial entry is gone' not test -e "$E/$TRY+3.conf"
check '...and its generation' not test -e "$G/$TRY"
check '...named in the prune' pruned "loader/entries/$TRY+3.conf"
check 'one trial left: the new one' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
golden "$NEW" "$B1" "$WORDS $BOPTS"
check 'the new entry' cmp "$T/work/golden" "$E/$NEW+3.conf"
t replace-other-base-refused
# --replace is the same base only: an untried trial on an older one is --supersede's (tower-update's), not this
world
stickgen "$TRY" "$B0" +3
onbase "$B1"
gi --replace "$V/$B1" "$SRC" "$NEW"
check 'refused: an untried trial of another base' refused "a trial is pending: $TRY+3.conf"
t trial-pending-id
# gen_trial_pending [--id ID] [--below NEWBASE] [BASE]: with BASE an untried trial built on it is none, with --below
# one on a base that sorts below NEWBASE; with --id too, only when its id is ID (tower-config switch: a kept switch's
# own trial, the live generation's; a tower-config boot trial is not)
# gtp ARGS…: gen_trial_pending in a shell of its own (lib.sh, then gen.sh), its stdout, stderr into $T/work/err
gtp() { sh -c '. "$TW_LIB" && . "$1" && shift && gen_trial_pending "$@"' gtp "$GEN" "$@" 2> "$T/work/err"; }
world
stickgen "$TRY" "$B1" +3
gtp "$B1" > /dev/null
check 'BASE: the untried trial on it is none' eq "$?" 1
gtp --id "$TRY" "$B1" > /dev/null
check '--id its own id: none' eq "$?" 1
check '--id another id: pending' eq "$(gtp --id "$NEW" "$B1")" "$TRY+3.conf"
check '--id, another base: pending' eq "$(gtp --id "$TRY" "$B0")" "$TRY+3.conf"
check 'no BASE: pending' eq "$(gtp)" "$TRY+3.conf"
gtp --below "$NB" > /dev/null
check '--below a newer base: the untried trial on an older one is none' eq "$?" 1
check '--below its own base: pending' eq "$(gtp --below "$B1")" "$TRY+3.conf"
check '--below an older base: pending' eq "$(gtp --below "$B0")" "$TRY+3.conf"
check '--below, --id another id: pending' eq "$(gtp --id "$NEW" --below "$NB")" "$TRY+3.conf"
gtp --below "$NB" "$B0" > /dev/null
check '--below and BASE: either one makes it none' eq "$?" 1
rm "$E/$TRY+3.conf"
stickgen "$TRY" "$B1" +2-1
check '--id its own id, booted once: pending' eq "$(gtp --id "$TRY" "$B1")" "$TRY+2-1.conf"
check '--below a newer base, booted once: pending' eq "$(gtp --below "$NB")" "$TRY+2-1.conf"
rm "$E/$TRY+2-1.conf"
stickgen "$TRY" "$B1" +1-2
check 'one try left: pending' eq "$(gtp "$B1")" "$TRY+1-2.conf"
rm "$E/$TRY+1-2.conf"
stickgen "$TRY" "$B1" +0-3
gtp "$B1" > /dev/null
check 'no try left: none' eq "$?" 1
gtp --id > /dev/null
check 'usage: --id takes an id' eq "$?" 2
check '...said' eq "$(cat "$T/work/err")" 'gen: usage: gen_trial_pending [--id ID] [--below NEWBASE] [BASE]'
gtp --below > /dev/null
check 'usage: --below takes a base' eq "$?" 2
check '...said' eq "$(cat "$T/work/err")" 'gen: usage: gen_trial_pending [--id ID] [--below NEWBASE] [BASE]'
t replace-booted-trial-refused
# the trial running now, before bless kept it: booted once (-1), so no untried one
world
stickgen "$TRY" "$B1" +2-1
fx_efivar LoaderEntrySelected "$TRY.conf"
fx_manifest "$TRY"
onbase "$B1"
gi --replace "$V/$B1" "$SRC" "$NEW"
check 'refused: a booted trial' refused "a trial is pending: $TRY+2-1.conf"

# ================================================================ --supersede (tower-update: a newer base)
BT=toweros-20261003.1 # an untried trial's own base, older than NB
t supersede-untried-older-base
# an untried trial (installed, never booted) on a base older than NB: pruned with its generation and its base, which
# nothing kept boots, and said first; the new trial is the marked one (R184), the superseded one's mark replaced
world
mkbase "$V/$BT" "$BT"
stickgen "$TRY" "$BT" +3
fx_efivar_guid TowerOSNewTrial "$TRY" "$TW_GUID_TW"
gi --supersede --sums "$(PATH=$REALPATH sha256sum < "$TW_HDDSRC/$NB/SHA256SUMS" | cut -d' ' -f1)" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'said' has "$T/work/out" "^gen: superseding the untried trial $TRY+3\.conf (base $BT)\$"
check '...logged' logged "superseding the untried trial $TRY+3\.conf (base $BT)"
check '...before the prune' eq "$(sed -n 1p "$T/work/out")" "gen: superseding the untried trial $TRY+3.conf (base $BT)"
check 'the trial entry pruned' pruned "loader/entries/$TRY+3.conf"
check '...its generation' pruned "gen/$TRY"
check '...its base, which nothing kept boots' pruned "toweros/$BT"
check 'entries: the running one, the fallback, the new trial, memtest' \
	eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
check 'gen: the running one, the fallback, the new one' eq "$(lsd "$G")" "$OLD $RUN $NEW "
check 'toweros: the bases those use' eq "$(lsd "$V")" "$B0 $B1 $NB "
check 'TowerOSNewTrial holds NEW, not the superseded trial' holds "$NT" "$NEW"
golden "$NEW" "$NB" "$WORDS $BOPTS"
check 'the new entry' cmp "$T/work/golden" "$E/$NEW+3.conf"
t supersede-untried-running-base
# a tower-config boot trial on the running base, then a newer base: the trial goes, its base stays (the running one's)
world
stickgen "$TRY" "$B1" +3
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'said' has "$T/work/out" "^gen: superseding the untried trial $TRY+3\.conf (base $B1)\$"
check 'the trial pruned' not test -e "$E/$TRY+3.conf" -o -e "$G/$TRY"
check 'its base kept' eq "$(lsd "$V")" "$B0 $B1 $NB "
t supersede-newer-refused
# no silent downgrade: an untried trial on a base above NB refuses as ever
world
mkbase "$V/toweros-20261201.1" toweros-20261201.1
stickgen "$TRY" toweros-20261201.1 +3
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: a trial on a newer base' refused "a trial is pending: $TRY+3.conf"
t supersede-same-refused
# ...and one on NB itself
world
stickgen "$TRY" "$NB" +3
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: a trial on the same base' refused "a trial is pending: $TRY+3.conf"
check '...not said' not has "$T/work/out" superseding
t supersede-booted-refused
# a trial that booted (+2-1: bless judged it, or is judging it now) on an older base: refused
world
mkbase "$V/$BT" "$BT"
stickgen "$TRY" "$BT" +2-1
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: a booted trial' refused "a trial is pending: $TRY+2-1.conf"
t supersede-no-room-not-said
# a refusal after step 3 (no room) says no superseding: nothing went
world
mkbase "$V/$BT" "$BT"
stickgen "$TRY" "$BT" +3
df_avail 1000
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: no room' refused 'not enough space on the stick'
check '...not said' not has "$T/work/out" superseding

t supersede-running-unrenamed-trial-refused
# firmware that cannot rename (R184): the running entry is an unrenamed +3 trial on an older base, bless has not kept
# it. Step 3 would call it untried, but step 4 refuses a running entry that is not blessed: nothing is pruned
world
PATH=$REALPATH mv "$E/$RUN.conf" "$E/$RUN+3.conf"
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: the running entry is not blessed' refused 'the running entry is not blessed'
check '...nothing superseded' not has "$T/work/out" superseding
check '...the running entry still there' test -e "$E/$RUN+3.conf"

# ================================================================ --sums (tower-update: the base tower-update checked)
hsum() { PATH=$REALPATH sha256sum < "$1/SHA256SUMS" | cut -d' ' -f1; } # hsum DIR: the hash --sums takes
t sums-match
world
gi --sums "$(hsum "$TW_HDDSRC/$NB")" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
check 'the base copied' diff -r "$TW_HDDSRC/$NB" "$V/$NB"
golden "$NEW" "$NB" "$WORDS $BOPTS"
check 'the entry' cmp "$T/work/golden" "$E/$NEW+3.conf"
t sums-match-replace
world
stickgen "$TRY" "$B1" +3
onbase "$B1"
gi --replace --sums "$(hsum "$V/$B1")" "$V/$B1" "$SRC" "$NEW"
check 'rc 0, with --replace first' eq "$rc" 0
check 'the untried trial replaced' eq "$(lsd "$E")" "memtest.conf $OLD.conf $RUN.conf $NEW+3.conf "
t sums-mismatch-refused
# the source re-pushed after the caller checked it: other bytes, sealed again
world
h=$(hsum "$TW_HDDSRC/$NB")
echo EVIL > "$TW_HDDSRC/$NB/rootfs.cpio.zst"
bsum "$TW_HDDSRC/$NB"
gi --sums "$h" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: the source changed' refused "the source changed since it was checked (--sums): $TW_HDDSRC/$NB"
check '...under the lock' called 'flock -n 9'
check '...before any prune' not has "$T/work/out" 'pruning'
check 'no base copy' not test -e "$V/$NB.tmp"
t sums-other-hash-refused
world
gi --sums "$(printf '%064d' 0)" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: a hash the source does not have' refused 'the source changed since it was checked (--sums)'
for bad in xyz "$(printf '%063d' 0)" "$(printf '%065d' 0)" "$(printf 'A%063d' 0)" ''; do
	t "sums-not-a-sha256-refused[$bad]"
	world
	gi --sums "$bad" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
	check 'refused: not a sha256' refused "--sums: '$bad' is not a sha256"
done
t sums-usage-refused
world
gi --sums
check '--sums alone' refused 'usage: gen_install'
gi --sums "$(hsum "$TW_HDDSRC/$NB")" "$TW_HDDSRC/$NB" "$SRC"
check 'two arguments after --sums HASH' refused 'usage: gen_install'

# ================================================================ a pending switch (switch.sh's state dir)
SWD=$TW_RUN/toweros/switch
# pend ID: a live switch to ID pending, applied, as tower-config switch leaves it (its id, its deadline's local time),
# its timer running: DIR/timer names this shell, by its pid and start time (lib.sh's tw_switch_timer reads its stat in
# $TW_PROC, here the real one's)
pend() {
	mkdir -p "$SWD/gen" && echo "$1" > "$SWD/id" && echo 12:34:56 > "$SWD/at" && : > "$SWD/applied" &&
		live_timer
}
t switch-pending-refused
world
pend "$TRY"
install
check 'refused: a switch is pending' refused \
	"a switch is pending ($TRY): tower-config confirm keeps it, or the host reboots at 12:34:56"
check '...under the lock' called 'flock -n 9'
check 'the switch left as it was' eq "$(cat "$SWD/id")" "$TRY"
t switch-pending-refused-replace
# tower-config boot's write
world
pend "$TRY"
gi --replace "$V/$B1" "$SRC" "$NEW"
check 'refused with --replace too' refused "a switch is pending ($TRY)"
t switch-pending-refused-supersede
# tower-update's write, an untried trial on an older base pending too: the switch refuses it first
world
stickgen "$TRY" "$B1" +3
pend "$TRY"
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused with --supersede too' refused "a switch is pending ($TRY)"
t switch-not-keepable-refused
# a switch no confirm keeps (failed; or neither applied nor failed: still applying, or cut short): tower-config's
# words, no confirm offered (tower-update's refusal)
world
pend "$TRY"
echo "$RUN" > "$SWD/from"
: > "$SWD/failed"
install
check 'failed: refused' \
	refused "a failed switch is pending ($TRY): the host reboots into $RUN at 12:34:56 (reboot now to return sooner)\$"
check '...no confirm offered' not has "$T/work/err" confirm
rm "$SWD/failed" "$SWD/applied"
install
check 'unfinished: refused' refused "an unfinished switch is pending ($TRY): the host reboots into $RUN at 12:34:56\$"
check '...no confirm offered' not has "$T/work/err" confirm
check 'the switch left as it was' eq "$(lsd "$SWD")" 'at from gen id timer '
t switch-no-timer-refused
# a pending switch whose timer does not run (it gave up, was killed, or its pid names another process now): no reboot
# comes, and the line promises none
world
pend "$TRY"
echo "$RUN" > "$SWD/from"
echo "$$ $(($(startof $$) + 1))" > "$SWD/timer"
install
check 'applied: refused, no reboot promised' \
	refused "a switch is pending ($TRY): tower-config confirm keeps it; no timer: reboot to end it\$"
rm "$SWD/timer"
: > "$SWD/failed"
install
check 'failed: refused alike' refused "a failed switch is pending ($TRY): no timer: reboot to end it\$"
rm "$SWD/failed" "$SWD/applied"
install
check 'unfinished: refused alike' refused "an unfinished switch is pending ($TRY): no timer: reboot to end it\$"
check 'the switch left as it was' eq "$(lsd "$SWD")" 'at from gen id '
t switch-rebooting-refused
# the timer's reboot has begun (its mark DIR/rebooting, the timer alive), whatever the deadline says (re-armed since):
# the line says so, and promises neither a confirm nor a time
world
pend "$TRY"
echo "$RUN" > "$SWD/from"
: > "$SWD/rebooting"
install
check 'refused: the host is rebooting' refused "a switch is pending ($TRY): the host is rebooting into $RUN\$"
: > "$SWD/failed"
install
check 'failed: the same' refused "a switch is pending ($TRY): the host is rebooting into $RUN\$"
rm "$SWD/timer"
install
check 'the mark, its timer gone: no reboot comes' \
	refused "a failed switch is pending ($TRY): no timer: reboot to end it\$"
t switch-own-write
# the confirm's write (sw_confirm): --replace --switch, the pending switch's own id
world
pend "$NEW"
gi --replace --switch "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0
golden "$NEW" "$NB" "$WORDS $BOPTS"
check 'the entry' cmp "$T/work/golden" "$E/$NEW+3.conf"
check 'the layer' diff -r "$SRC" "$G/$NEW"
check 'the state dir is the confirm'"'"'s to remove' test -d "$SWD"
t switch-own-write-sums
world
pend "$NEW"
gi --switch --sums "$(hsum "$TW_HDDSRC/$NB")" "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'rc 0: --switch before --sums' eq "$rc" 0
check 'the entry' test -f "$E/$NEW+3.conf"
t switch-id-mismatch-refused
world
pend "$TRY"
gi --replace --switch "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: another generation is pending' refused "--switch: the pending switch is $TRY, not $NEW"
t switch-none-refused
world
gi --replace --switch "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: no switch pending' refused '--switch: no switch is pending'
t switch-failed-refused
# a failed apply is never kept, even by a confirm that checked before the switch marked it (it marks it under the lock)
world
pend "$NEW"
: > "$SWD/failed"
gi --replace --switch "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: its apply failed' refused "--switch: the switch to $NEW did not apply"
t switch-not-applied-refused
# a switch still applying, or cut short (a dropped session): no applied
world
pend "$NEW"
rm "$SWD/applied"
gi --replace --switch "$TW_HDDSRC/$NB" "$SRC" "$NEW"
check 'refused: not applied' refused "--switch: the switch to $NEW did not apply"

# ================================================================ refusals: rc 2, nothing written
t lock-held-refused
world
echo 1 > "$T/stub/flock.rc"
install
check 'refused: another stick writer' refused 'another stick writer is running'
check 'flock -n 9' called 'flock -n 9'
t lock-unopenable-refused
# the lock file cannot be opened: refused with its line (busybox ash would exit at a failed exec redirection)
world
mkdir -p "$TW_RUN/toweros/stick.lock"
install
check 'refused' refused 'another stick writer is running (cannot open the lock)$'
check 'no flock' not called_like '^flock'
t pending-trial-refused
world
stickgen "$TRY" "$B1" +2-1
install
check 'refused: a booted trial pending' refused "a trial is pending: $TRY+2-1.conf"
t pending-untried-refused
world
stickgen "$TRY" "$NB" +3
install
check 'refused: an untried trial, without --replace' refused "a trial is pending: $TRY+3.conf"
t pending-untried-older-refused
world
stickgen "$TRY" "$B1" +3
install
check 'refused: an untried trial on an older base, without --supersede' refused "a trial is pending: $TRY+3.conf"
t no-room
world
df_avail 1000
install
check 'refused: free + the delete set < the copies + 16 MiB' refused 'not enough space on the stick'
check 'df -k of the stick' called_like "^df .*-.*k.* $TW_STICK\$"
t room-counts-delete-set
world
df_avail 15000
install
check 'without the big file: refused' refused 'not enough space on the stick'
t room-counts-delete-set-big
world
df_avail 15000
dd if=/dev/zero of="$V/$BX/big" bs=1024 count=2048 2> /dev/null
install
check 'a pruned base counts as free' eq "$rc" 0
t room-shared-base
# a base kept on the stick is not copied, so it needs no room
world
df_avail 16420
PATH=$REALPATH rm -rf "$E/$OLDEST.conf" "${G:?}/$OLDEST" "${V:?}/$BX" "$E/$DEAD+0-3.conf" "${G:?}/$DEAD"
onbase "$B1"
gi "$V/$B1" "$SRC" "$NEW"
check 'rc 0' eq "$rc" 0

t usage-refused
world
gi "$TW_HDDSRC/$NB" "$SRC"
check 'two arguments' refused 'usage: gen_install'
gi --replace "$TW_HDDSRC/$NB" "$SRC" "$NEW" x y
check 'five after --replace' refused 'usage: gen_install'
gi --supersede "$TW_HDDSRC/$NB" "$SRC" "$NEW" x
check 'four after --supersede' refused 'usage: gen_install'
for bad in toweros-00000000.0 Toweros-20261208.1 toweros-2026120.1 toweros-20261208.x "$NEW+3" ''; do
	t "bad-id-refused[$bad]"
	world
	gi "$TW_HDDSRC/$NB" "$SRC" "$bad"
	check 'refused: bad id' refused 'bad generation id'
done
t not-mounted-refused
world
echo 1 > "$T/stub/mountpoint.rc"
install
check 'refused: the stick is not mounted' refused 'the stick is not mounted'
check 'mountpoint -q $TW_STICK' called "mountpoint -q $TW_STICK"
t already-installed-refused
world
stickgen "$NEW" "$NB"
install
check 'refused: an entry has the id' refused "already installed: $NEW.conf"
t sorts-below-refused
world
fx_entry 'toweros-20261209.1+0-3.conf'
install
check 'refused: an entry sorts above (R24)' refused "$NEW sorts below toweros-20261209.1"
t running-not-blessed-refused
world
PATH=$REALPATH mv "$E/$RUN.conf" "$E/$RUN+0-3.conf"
install
check 'refused: the running entry +0' refused 'the running entry is not blessed'
t duplicate-refused
# a second entry file with other bytes (the same bytes are a twin: versioned-twin-refused)
world
entry_conf "$OLD" "$WORDS $BOPTS" "$B0" | sed 's/^title .*/title stale/' > "$E/$OLD+0-2.conf"
install
check 'refused: two entries for the fallback' refused "duplicate entries for $OLD"
t kept-entry-other-base-refused
# RUN's entry boots B0, while gen/RUN says B1: the keep set would keep a base the entry does not boot
world
entry_conf "$RUN" "$WORDS $BOPTS" "$B0" > "$E/$RUN.conf"
install
check 'refused: RUN.conf boots B0, gen/RUN/base says B1' refused "$RUN.conf does not boot toweros/$B1"
t kept-gen-missing-refused
# generation 1's id is its base's: an entry naming gen/<id>/ with that dir gone is a broken fallback
world
PATH=$REALPATH rm -rf "$E/$OLD.conf" "${G:?}/$OLD"
entry_conf "$OLD" "$WORDS $BOPTS" "$OLD" > "$E/$OLD.conf"
mkbase "$V/$OLD" "$OLD"
install
check "refused: the fallback's gen/ dir is gone" refused "kept generation $OLD is corrupt on the stick"
t corrupt-kept-base-refused
world
echo rot >> "$V/$B0/rootfs.cpio.zst"
install
check 'refused: the fallback base' refused "kept base $B0 is corrupt on the stick"
check 'drop_caches written' eq "$(cat "$TW_PROC/sys/vm/drop_caches")" 1
t corrupt-kept-gen-refused
world
echo rot >> "$G/$RUN/layer.cpio.zst"
install
check 'refused: the running generation' refused "kept generation $RUN is corrupt on the stick"
t base-bytes-differ-refused
# the stick's toweros/B1 (kept) and BASESRC: one id, two builds
world
mkbase "$TW_HDDSRC/$B1" "$B1" 'quiet panic=20'
onbase "$B1"
gi "$TW_HDDSRC/$B1" "$SRC" "$NEW"
check 'refused: one id, two builds' refused "toweros/$B1 holds other bytes than"

t source-misnamed-refused
world
printf 'TOWEROS_ID=toweros-20261101.2\n' > "$TW_HDDSRC/$NB/manifest"
bsum "$TW_HDDSRC/$NB"
install
check 'refused: the manifest names another id' refused 'mis-named base'
t source-marker-refused
world
: > "$TW_HDDSRC/$NB/NOT-MIRRORED"
install
check 'refused: a NOT-MIRRORED marker' refused 'incomplete or corrupt base'
t source-base-unlisted-refused
world
(cd "$TW_HDDSRC/$NB" && PATH=$REALPATH sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst manifest cmdline > SHA256SUMS)
install
check 'refused: SHA256SUMS lists five' refused 'incomplete or corrupt base'
t source-gen-unlisted-refused
world
(cd "$SRC" && PATH=$REALPATH sha256sum layer.cpio.zst layer.manifest > SHA256SUMS)
install
check 'refused: SHA256SUMS lists two' refused 'incomplete or corrupt generation'
t source-gen-other-base-refused
world
onbase "$B0"
install
check 'refused: the layer was built on B0' refused "$SRC/base does not hold $NB"
t source-gen-base-crlf-refused
world
printf '%s\r\n' "$NB" > "$SRC/base"
gsum "$SRC"
install
check 'refused: base is the id and a newline, exactly' refused "$SRC/base does not hold $NB"
t source-cmdline-lines-refused
world
printf 'quiet\npanic=10\n' > "$TW_HDDSRC/$NB/cmdline"
bsum "$TW_HDDSRC/$NB"
install
check 'refused: a two-line base cmdline' refused 'not one line'
# lib.sh's entry_opts, the rule build/check.sh class 11, mkstick and tower-stick-check apply too (R174)
for w in softdog.nowayout=0 root=/dev/sda1 console=ttyS0,115200; do
	t "refused-word-in-layer[$w]"
	world
	mkgen "$SRC" "$NEW" "$NB" "$WORDS $w"
	install
	check "refused: $w in the layer words" refused "a word no entry carries: $w"
done
t console-in-base-refused
world
mkbase "$TW_HDDSRC/$NB" "$NB" "$BOPTS console=tty0"
install
check 'refused: console= in the base cmdline' refused 'a word no entry carries: console=tty0'
# the words of the old rig mode mean nothing now (R175): an entry carries them as any word
for w in toweros.rig toweros.bless_at=60 toweros.wd_t=60; do
	t "old-rig-word-in-layer[$w]"
	world
	mkgen "$SRC" "$NEW" "$NB" "$WORDS $w"
	install
	check 'rc 0' eq "$rc" 0
	golden "$NEW" "$NB" "$WORDS $w $BOPTS"
	check 'the word carried, inert' cmp "$T/work/golden" "$E/$NEW+3.conf"
done

# ================================================================ failures after writing: rc 1, no entry
t verify-new-fails
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/gen/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/gen/'"$NEW"'.tmp/layer.cpio.zst" ;; esac'
install
check 'failed: the copy did not verify' failed 'did not verify on the stick'
check 'its .tmp removed' not test -e "$G/$NEW.tmp"
check 'no gen/<id>' not test -e "$G/$NEW"
t fallback-damaged
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/gen/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/gen/'"$OLD"'/layer.cpio.zst" ;; esac'
install
check 'failed: names the fallback' failed "fallback generation $OLD damaged during the write"
check 'the new generation removed' not test -e "$G/$NEW"
check 'the base it copied removed' not test -e "$V/$NB"
check 'rm -rf → sync → ro' in_order "^rm -rf $G/$NEW\$" "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'no pin touched' not called_like '^chattr'
t fallback-base-damaged
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/gen/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/toweros/'"$B1"'/vmlinuz" ;; esac'
install
check 'failed: names the base' failed "fallback base $B1 damaged during the write"
check 'the new generation removed' not test -e "$G/$NEW"
check 'the running base stays' test -d "$V/$B1"
t undo-ordered
# what a failed run takes away again goes as the prune does, each name before its clusters
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
case "$*" in *"/gen/'"$NEW"'.tmp/") echo rot >> "$TW_STICK/gen/'"$OLD"'/layer.cpio.zst" ;; esac'
install
check 'failed' failed "fallback generation $OLD damaged during the write"
check 'the removals ordered' eq "$(modes)" ''
t undo-copy-ordered
world
stub cp 'PATH="$REALPATH" cp "$@" || exit
echo rot >> "$TW_STICK/toweros/'"$NB"'.tmp/vmlinuz"'
install
check 'failed: the copy' failed 'did not verify on the stick'
check 'its .tmp removed, ordered' eq "$(modes)" ''
for at in "rm -f:could not prune the old entries" "rm -rf:could not prune the old generations" \
	"mkdir -p:cannot create" "cp:copy to .* failed"; do
	t "gone-read-only[${at%%:*}]"
	# a damaged FAT met amid the write: the kernel sets the stick read-only, whatever the command's own rc (an rm exits
	# 0). The run ends there, its line the cause and the way out, and never makes the stick writable again
	world
	mkdir -p "$TW_PROC/self"
	echo "/dev/sdb1 $TW_STICK vfat rw,nosuid 0 0" > "$TW_PROC/self/mounts"
	c=${at%%:*}
	stub "${c%% *}" "PATH=\"\$REALPATH\" ${c%% *} \"\$@\"
case \"${c%% *} \$*\" in \"$c\"*\"$TW_STICK/\"*) sed -i 's/ rw,/ ro,/' '$TW_PROC/self/mounts'; echo gone >> '$T/calls'; [ '$c' != cp ] || exit 1 ;; esac"
	install
	check 'failed, the cause and the way out' failed \
		"${at#*:}.*: the kernel has set the stick read-only: run this again, up to three times, as each run can clear some of what a power cut left; if it still fails, its FAT is damaged, .*: on the pulled stick, run fsck\.vfat -a until fsck\.vfat -n is clean (one pass may not be enough), then try again\$"
	check 'never writable again' eq "$(sed '1,/^gone$/d' "$T/calls" | grep -c 'remount,rw')" 0
done
t source-changed-during-write
# the layer rebuilt between the checks and the copy (df runs in between)
world
stub df 'cat "$T/stub/df.out"; echo other > "$T/work/gen/layer.cpio.zst"
cd "$T/work/gen" && PATH="$REALPATH" sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS'
install
check 'failed: the source changed' failed 'the source changed during the write'
check 'no gen/<id>' not test -e "$G/$NEW"
check 'no gen/<id>.tmp' not test -e "$G/$NEW.tmp"
t pin-stays
world
fx_efivar LoaderEntryPreferred "$OLD.conf"
stub rm 'case "$*" in *LoaderEntryPreferred*) exit 1 ;; esac
PATH="$REALPATH" exec rm "$@"'
install
check 'failed: a pin that stays' failed 'could not clear LoaderEntryPreferred'
check 'no .conf.tmp' not test -e "$E/$NEW.conf.tmp"
t sighup-mid-copy
world
stub cp 'PATH="$REALPATH" cp "$@"; kill -HUP "$PPID"'
install
check 'exit 129' eq "$rc" 129
check 'remounted ro by the trap' in_order 'remount,rw' "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
check 'no entry written' no_entry
t sigterm-mid-copy
world
stub cp 'PATH="$REALPATH" cp "$@"; kill -TERM "$PPID"'
install
check 'exit 143' eq "$rc" 143
check 'remounted ro by the trap' called "mount -o remount,ro $TW_STICK"
for sig in HUP INT QUIT TERM; do
	t "second-signal-in-cleanup[$sig]"
	# a HUP mid-copy ends the run; a second signal while its cleanup syncs (an impatient second key) cuts nothing:
	# the stick is remounted ro all the same, and the first signal's code stays
	world
	stub cp 'PATH="$REALPATH" cp "$@"; : > "$T/work/s1"; kill -HUP "$PPID"'
	stub sync "[ ! -e '$T/work/s1' ] || [ -e '$T/work/s2' ] || { : > '$T/work/s2'; kill -$sig \"\$PPID\"; }"
	install
	check 'the second signal came' test -e "$T/work/s2"
	check 'exit 129, the first signal' eq "$rc" 129
	check 'remounted ro after it' in_order 'remount,rw' "^sync -f $TW_STICK\$" "^mount -o remount,ro $TW_STICK\$"
	check 'no entry written' no_entry
done
for sig in HUP INT QUIT TERM; do
	t "signal-after-entry[$sig]"
	# a dropped session, a Ctrl-C, a Ctrl-\ or a TERM once the entry is in place (at the sync after its rename): the run
	# that wrote it finishes and says so, rc 0 (a confirm's caller would else say not kept of a switch the stick holds)
	world
	stub sync "[ ! -e '$E/$NEW+3.conf' ] || kill -$sig \"\$PPID\""
	install
	check 'rc 0' eq "$rc" 0
	check 'the entry in place' test -f "$E/$NEW+3.conf"
	check '...its tmp gone' not test -e "$E/$NEW.conf.tmp"
	check 'the last line says it' eq "$(tail -n 1 "$T/work/out")" "gen: wrote $NEW+3.conf (base $NB)"
	check 'remounted ro' called "mount -o remount,ro $TW_STICK"
done
for sig in HUP:129 QUIT:131; do
	t "signal-before-entry[${sig%:*}]"
	# ...but not before the rename: a HUP (or a Ctrl-\, its own trap's code) at the sync of NEW.conf.tmp ends the run,
	# no entry (the next run prunes the tmp), the stick ro again
	world
	stub sync "[ ! -e '$E/$NEW.conf.tmp' ] || [ -e '$T/work/sig' ] || { : > '$T/work/sig'; kill -${sig%:*} \"\$PPID\"; }"
	install
	check "exit ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no entry written' not test -e "$E/$NEW+3.conf"
	check 'remounted ro by the trap' called "mount -o remount,ro $TW_STICK"
done
t sigpipe-stdout-closed
# no tty, the session dropped: the first write to the dead stdout must not end the run
world
fx_efivar LoaderEntryPreferred "$OLD.conf"
{ sh -c '. "$TW_LIB" && . "$1" && shift && gen_install "$@"' gi "$GEN" "$TW_HDDSRC/$NB" "$SRC" "$NEW" 2> "$T/work/err"
	echo $? > "$T/work/rc"; } | true
check 'rc 0 with stdout on a closed pipe' eq "$(cat "$T/work/rc")" 0
check 'the pin cleared' not test -e "$(efivar_path LoaderEntryPreferred)"
check 'the entry written' test -f "$E/$NEW+3.conf"
check 'remounted ro' called "mount -o remount,ro $TW_STICK"

# ================================================================ gen_build (R174, design §3.12a: a layer built on the host)
TW_SCRATCH=$T/scratch # gen_build's and gen_datasets' scratch
export TW_SCRATCH
EPOCH=1765152000    # the fixture base's TOWEROS_EPOCH
BB=$TW_HDDSRC/$NB   # BASEDIR
SITE=$TW_STICK/site # SITEDIR: the stick's site/
OUT=$T/work/built   # OUTDIR
# FAKELB: a fake layer-build. It records its environment, the root's manifest and the site it was handed, then
# refuses with a line ($T/stub/lb.rc, default 0) or writes the two files into --out
FAKELB='printf "TW_LIBDIR=%s\nTW_SHARE=%s\nTW_SYSCONF_AWK=%s\nTW_SCRATCH=%s\n" \
	"$TW_LIBDIR" "$TW_SHARE" "$TW_SYSCONF_AWK" "$TW_SCRATCH" > "$T/work/lb.env"
while [ $# -ge 2 ]; do
	case $1 in --base-root) root=$2 ;; --site) site=$2 ;; --out) out=$2 ;; esac
	shift 2
done
cp "$root/etc/toweros-manifest" "$T/work/lb.manifest"
(cd "$site" && find . -mindepth 1 | sed "s|^\./||" | LC_ALL=C sort | tr "\n" " ") > "$T/work/lb.site"
rc=$(cat "$T/stub/lb.rc" 2> /dev/null || echo 0)
[ "$rc" -eq 0 ] || { echo "layer: the fake layer-build refuses" >&2; exit "$rc"; }
mkdir -p "$out" && echo layer > "$out/layer.cpio.zst" &&
	printf "# towerOS layer manifest\ncmdline %s\n" intel_iommu=on > "$out/layer.manifest" || exit 1
[ ! -f "$T/stub/lb.size" ] || head -c "$(cat "$T/stub/lb.size")" /dev/zero > "$out/layer.cpio.zst"'

# mkcpio DIR FILE: DIR's tree as a newc cpio (uncompressed: zstd is a stub that cats it, rt has no zstd)
mkcpio() { (cd "$1" && find . -mindepth 1 | sed 's|^\./||' | PATH=$REALPATH cpio -o -H newc 2> /dev/null) > "$2"; }
# bbase: BB, a base whose manifest has TOWEROS_EPOCH and whose rootfs.cpio.zst is a root with its manifest and its own
# layer-build (FAKELB, logging "root-layer-build ARGS")
bbase() {
	_r=$T/work/root
	PATH=$REALPATH rm -rf "$_r"
	mkdir -p "$_r/etc" "$_r/usr/lib/toweros" "$_r/usr/share/toweros" "$_r/usr/libexec/toweros"
	printf 'TOWEROS_ID=%s\nTOWEROS_EPOCH=%s\n' "$NB" "$EPOCH" > "$_r/etc/toweros-manifest"
	printf '#!/bin/sh\necho "root-layer-build $*" >> "$T/calls"\n%s\n' "$FAKELB" > "$_r/usr/libexec/toweros/layer-build"
	mkbase "$BB" "$NB"
	printf 'TOWEROS_ID=%s\nTOWEROS_BUILT=x\nTOWEROS_EPOCH=%s\n# pkg busybox\n' "$NB" "$EPOCH" > "$BB/manifest"
	mkcpio "$_r" "$BB/rootfs.cpio.zst"
	bsum "$BB"
}
# bworld: ready for a successful gen_build of NEW on BB from the stick's site/ into OUT, through the hook (lb)
bworld() {
	PATH=$REALPATH rm -rf "$TW_SCRATCH"
	bbase
	mkdir -p "$SITE/rootfs/srv"
	printf '[host]\nname = t\n' > "$SITE/system.conf"
	echo motd > "$SITE/rootfs/srv/motd"
	meminfo 4000000
	stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
	stub lb "$FAKELB"
	TW_GEN_LAYER_BUILD=$T/bin/lb
	export TW_GEN_LAYER_BUILD
}
meminfo() { printf 'MemTotal:        8000000 kB\nMemAvailable:    %s kB\n' "$1" > "$TW_PROC/meminfo"; }
# arcstats SIZE C_MIN EVICTABLE: the ZFS cache's kstat, each in KiB (the file's bytes): EVICTABLE over the four lists that
# hold data, beside what no build may count, the ghost lists' and the dirty data (anon)
arcstats() {
	mkdir -p "$TW_PROC/spl/kstat/zfs"
	{
		printf '9 1 0x01 147 39984 5227646181 303385847632\nname                            type data\n'
		printf '%-31s 4    %s\n' c $(($1 * 1024)) c_min $(($2 * 1024)) c_max 7516192768 size $(($1 * 1024)) \
			anon_size 268435456 anon_evictable_data 0 \
			mru_size $(($1 * 512)) mru_evictable_data $(($3 * 1024 - 3072)) mru_evictable_metadata 1024 \
			mru_ghost_size 536870912 mru_ghost_evictable_data 536870912 mru_ghost_evictable_metadata 0 \
			mfu_size $(($1 * 512)) mfu_evictable_data 1024 mfu_evictable_metadata 1024 \
			mfu_ghost_size 536870912 mfu_ghost_evictable_data 536870912 mfu_ghost_evictable_metadata 0
	} > "$TW_PROC/spl/kstat/zfs/arcstats"
}
# gb ARGS…: gen_build in a shell of its own (lib.sh, then gen.sh): rc in $rc, stdout and stderr in $T/work/{out,err};
# the stick as it was before in $T/work/before
gb() {
	snap > "$T/work/before"
	sh -c '. "$TW_LIB" && . "$1" && shift && gen_build "$@"' gb "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
build() { gb "$BB" "$SITE" "$NEW" "$OUT"; } # the build bworld() is ready for
scratch_clean() {
	[ -z "$(ls -A "$TW_SCRATCH" 2> /dev/null)" ] || { echo "    left: $(ls -A "$TW_SCRATCH")"; return 1; }
}
SCR="$TW_SCRATCH/gen-build\.[^/ ]*" # a gen_build scratch dir, as a BRE
# brefused BRE: rc 2, "gen: …BRE" on stderr and logged, nothing unpacked, nothing in OUTDIR, no scratch left, the
# stick as it was
brefused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "^gen: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	logged "refused: .*$1" || { echo "    kmsg: $(cat "$TW_KMSG")"; _ok=1; }
	not called_like '^zstd' || { echo '    unpacked'; _ok=1; }
	for _f in base layer.cpio.zst layer.manifest; do [ ! -e "$OUT/$_f" ] || { echo "    wrote $_f"; _ok=1; }; done
	scratch_clean || _ok=1
	untouched || { echo '    the stick changed'; _ok=1; }
	return $_ok
}

t build-args
bworld
build
check 'rc 0' eq "$rc" 0
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'the base unpacked: zstd -dc of its rootfs.cpio.zst' called "zstd -dc $BB/rootfs.cpio.zst"
check "the hook: --base-root, --site in scratch, --out OUTDIR, --epoch = the base's TOWEROS_EPOCH, --id GENID" \
	called_like "^lb --base-root $SCR/root --site $SCR/site --out $OUT --epoch $EPOCH --id $NEW\$"
check "the hook ran instead of the root's layer-build" not called_like '^root-layer-build'
r=$(sed -n 's/^lb --base-root \([^ ]*\) .*/\1/p' "$T/calls")
check 'the root is the unpacked base' \
	eq "$(cat "$T/work/lb.manifest")" "$(printf 'TOWEROS_ID=%s\nTOWEROS_EPOCH=%s' "$NB" "$EPOCH")"
check "the root's libraries, share and sysconf.awk; layer-build's scratch inside gen_build's" \
	eq "$(cat "$T/work/lb.env")" "$(printf 'TW_LIBDIR=%s\nTW_SHARE=%s\nTW_SYSCONF_AWK=%s\nTW_SCRATCH=%s' \
		"$r/usr/lib/toweros" "$r/usr/share/toweros" "$r/usr/lib/toweros/sysconf.awk" "${r%/root}")"
check 'the site handed over' eq "$(cat "$T/work/lb.site")" 'rootfs rootfs/srv rootfs/srv/motd system.conf '
t build-out
bworld
build
check 'rc 0' eq "$rc" 0
check 'OUTDIR: the layer, base and SHA256SUMS' eq "$(lsd "$OUT")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
printf '%s\n' "$NB" > "$T/work/want-base"
check 'base: the base id and a newline, exactly' cmp "$T/work/want-base" "$OUT/base"
check 'SHA256SUMS: base, layer.cpio.zst, layer.manifest, bare names' \
	eq "$(sed 's/^[0-9a-f]\{64\}  //' "$OUT/SHA256SUMS" | tr '\n' ' ')" 'base layer.cpio.zst layer.manifest '
check '...that verify' sh -c 'cd "$1" && PATH=$REALPATH sha256sum -c SHA256SUMS > /dev/null' sh "$OUT"
check 'the line says what was built' eq "$(cat "$T/work/out")" "gen: built the layer of $NEW on $NB into $OUT"
check '...and logs it' logged "built the layer of $NEW on $NB"
check 'the stick untouched' untouched
t build-check
# --check: a check build (tower-config edit's), whose layer no generation takes: said as one, no id said as built
bworld
gb --check "$BB" "$SITE" "$NEW" "$OUT"
check 'rc 0' eq "$rc" 0
check 'built all the same: --id GENID' called_like "^lb --base-root $SCR/root --site $SCR/site --out $OUT --epoch $EPOCH --id $NEW\$"
check 'OUTDIR complete' eq "$(lsd "$OUT")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
check 'the line says a check build' eq "$(cat "$T/work/out")" "gen: check build on $NB: the layer builds (no generation is made)"
check '...and logs it so' logged "check build on $NB: the layer builds"
check '...never as an id built' not logged 'built the layer of'
t build-own-layer-build
# without the hook: the unpacked root's own layer-build
bworld
unset TW_GEN_LAYER_BUILD
build
check 'rc 0' eq "$rc" 0
check "the root's layer-build ran" \
	called_like "^root-layer-build --base-root $SCR/root --site $SCR/site --out $OUT --epoch $EPOCH --id $NEW\$"
check 'OUTDIR complete' eq "$(lsd "$OUT")" 'SHA256SUMS base layer.cpio.zst layer.manifest '
t build-then-install
# gen_build's OUTDIR is gen_install's GENSRC
world
bworld
build
check 'built: rc 0' eq "$rc" 0
gi "$BB" "$OUT" "$NEW"
check 'installed: rc 0' eq "$rc" 0
check 'the layer copied to gen/<id>' diff -r "$OUT" "$G/$NEW"

t build-low-mem
bworld
meminfo 1048575
build
check 'refused: MemAvailable under 1 GiB' \
	brefused 'not enough memory for a layer build: 1048575 KiB available, 1048576 KiB needed'
meminfo 1048576
build
check '1 GiB: built' eq "$rc" 0
t build-mem-knob
bworld
TW_GEN_MIN_MEM_KB=4000001 build
check 'refused: under TW_GEN_MIN_MEM_KB' \
	brefused 'not enough memory for a layer build: 4000000 KiB available, 4000001 KiB needed'
t build-warm-cache
# the ZFS cache of a host that has run for a while fills what its guests leave, and MemAvailable does not count it: a
# build counts what the cache gives back, its size over its own floor (c_min)
bworld
meminfo 356724
arcstats 1848810 90677 1800000
build
check 'built' eq "$rc" 0
check 'nothing said of it' eq "$(cat "$T/work/err")" ''
t build-warm-cache-short
bworld
meminfo 300000
arcstats 839252 90677 800000
build
check 'one KiB short, the cache counted: refused, saying both' brefused \
	'not enough memory for a layer build: 300000 KiB available and 748575 KiB the ZFS cache can give back, 1048576 KiB needed$'
arcstats 839253 90677 800000
build
check 'the last KiB there: built' eq "$rc" 0
t build-cache-not-given-back
# only what the cache can give back now: not its floor, not what is dirty or in use (its lists say what they can evict)
bworld
meminfo 1048575
arcstats 90677 90677 80000
build
check 'at its floor: nothing counted' \
	brefused 'not enough memory for a layer build: 1048575 KiB available, 1048576 KiB needed$'
meminfo 400000
echo garbage > "$TW_PROC/spl/kstat/zfs/arcstats"
build
check 'a kstat that does not read: nothing counted' \
	brefused 'not enough memory for a layer build: 400000 KiB available, 1048576 KiB needed$'
arcstats 1848810 90677 648575
build
check 'what it can evict, when that is less' brefused \
	'not enough memory for a layer build: 400000 KiB available and 648575 KiB the ZFS cache can give back, 1048576 KiB needed$'
arcstats 1848810 90677 648576
build
check '...enough: built' eq "$rc" 0
t build-cache-cold
# after a boot the cache is far below c_min: it gives nothing back, and takes nothing from what is available
bworld
meminfo 1048576
arcstats 9974 90677 5000
build
check '1 GiB available: built' eq "$rc" 0
t build-cache-huge
# 2 TiB and more to give back, in KiB past a 32-bit count
bworld
meminfo 4000000
arcstats 2200000000 90677 2148000000
build
check 'built' eq "$rc" 0
t build-cache-floor
# the cache gives back only once memory is short: an eighth of what a build needs is there before that, whatever the
# cache holds. The refusal names the cache, the setting, and the command that lowers it now, to where MemAvailable is
# half of what a build needs (its size less 524288 - 131071 KiB, in bytes); its zpool sync makes the cache shrink, which
# it does only when a pool is next used
bworld
meminfo 131071
arcstats 4000000 90677 3900000
build
check 'refused' brefused 'not enough memory for a layer build: 131071 KiB available, 131072 KiB needed before the ZFS cache gives back any of its 3900000 KiB: lower the cache (echo 3693345792 > /sys/module/zfs/parameters/zfs_arc_max; zpool sync nvme) and try again; \[zfs\] arc-max in system.conf keeps it lower at every boot$'
meminfo 999
TW_GEN_MIN_MEM_KB=8000 build
check 'an eighth of TW_GEN_MIN_MEM_KB' brefused '999 KiB available, 1000 KiB needed before the ZFS cache'
meminfo 131072
build
check 'an eighth there: built' eq "$rc" 0
t build-sizes
# R3's warnings as the build box gives them (lib.sh's layer_sizes): the layer's own size, and the base and the layer
# as the RAM root; a warning, never a refusal
bworld
build
check 'a small layer: no warning' not has "$T/work/out" 'WARN'
t build-sizes-layer
bworld
echo 5000001 > "$T/stub/lb.size"
build
check 'a layer over 5 MB: rc 0' eq "$rc" 0
check '...warned on stdout' has "$T/work/out" '^gen: WARN layer.cpio.zst is 5000001 B > 5 MB$'
check '...and logged' logged 'WARN layer.cpio.zst is 5000001 B'
t build-no-meminfo-refused
bworld
rm "$TW_PROC/meminfo"
build
check 'refused: no MemAvailable' brefused "cannot read MemAvailable in $TW_PROC/meminfo"
t build-crlf-refused
bworld
printf '[host]\r\nname = t\r\n' > "$SITE/system.conf"
build
check 'refused: CRLF, naming the file' brefused 'site/system.conf has Windows line endings: save it with LF'
# every site file the build parses, not only system.conf (lib.sh's site_crlf, the build box's preflight's too)
for cf in perms checks.sh modules/m/module.conf modules/m/perms modules/m/checks.sh modules/m/render.sh; do
	t "build-crlf-refused[$cf]"
	bworld
	mkdir -p "$SITE/modules/m"
	printf 'a\r\nb\r\n' > "$SITE/$cf"
	build
	check "refused: CRLF in $cf, naming it" brefused "site/$cf has Windows line endings: save it with LF"
done
t build-crlf-payload-taken
# a payload the build lays as it is (rootfs/, a module's files/) is not parsed: CRLF there is the site's business
bworld
printf 'a\r\n' > "$SITE/rootfs/srv/motd"
mkdir -p "$SITE/modules/m/files/etc"
printf '[x]\r\nk = {{v}}\r\n' > "$SITE/modules/m/files/etc/x.ini"
build
check 'rc 0' eq "$rc" 0
t build-link-refused
bworld
ln -s /etc/passwd "$SITE/rootfs/srv/passwd"
build
check 'refused: a link in the site' brefused "a link in the site source: $SITE/rootfs/srv/passwd"
t build-junk-ignored
# a site/ edited on macOS: AppleDouble ._* files and .DS_Store at any depth; and what a cut tower-config edit leaves
# (its FILE.tower-config.tmp): gen_site_copy's one filter
bworld
for j in ._system.conf .DS_Store rootfs/.DS_Store rootfs/srv/._motd system.conf.tower-config.tmp \
	rootfs/srv/motd.tower-config.tmp; do echo junk > "$SITE/$j"; done
build
check 'rc 0' eq "$rc" 0
check "the hook's --site holds no junk" eq "$(cat "$T/work/lb.site")" 'rootfs rootfs/srv rootfs/srv/motd system.conf '
check 'site/ keeps it: gen_build never writes the stick' untouched
t build-scratch-removed
bworld
build
check 'built' eq "$rc" 0
check 'no scratch left after a build' scratch_clean
PATH=$REALPATH rm -rf "$OUT"
echo 2 > "$T/stub/lb.rc"
build
check 'refused by layer-build' eq "$rc" 2
check 'no scratch left after a refusal' scratch_clean
for sig in HUP:129 INT:130 QUIT:131 TERM:143; do
	t "build-scratch-removed-signal[${sig%:*}]"
	# a dropped session, a Ctrl-C, a Ctrl-\ or a TERM while layer-build runs: the build ends with the signal's code, its
	# scratch removed (a Ctrl-\ too: the subshell would else take QUIT's default and leave the base root in RAM)
	bworld
	stub lb "kill -${sig%:*} \$PPID
$FAKELB"
	build
	check "exit ${sig#*:}" eq "$rc" "${sig#*:}"
	check 'no scratch left' scratch_clean
done
for sig in HUP INT QUIT TERM; do
	t "build-scratch-removed-second-signal[$sig]"
	# a second signal while the scratch is being removed (an impatient second key, to the whole group: the rm too)
	# cuts nothing: the scratch goes, the first signal's code stays
	bworld
	stub lb "kill -HUP \$PPID
$FAKELB"
	stub rm "case \"\$*\" in \"-rf $TW_SCRATCH/gen-build.\"*) kill -$sig \$PPID \$\$ ;; esac
PATH=\"\$REALPATH\" exec rm \"\$@\""
	build
	check 'exit 129, the first signal' eq "$rc" 129
	check 'no scratch left' scratch_clean
done
t build-layer-refused
bworld
echo 2 > "$T/stub/lb.rc"
build
check 'rc 2' eq "$rc" 2
check "layer-build's lines pass through, alone" eq "$(cat "$T/work/err")" 'layer: the fake layer-build refuses'
check 'logged' logged "refused: layer-build refused $SITE"
check 'no OUTDIR' not test -e "$OUT"
t build-layer-failed
bworld
echo 1 > "$T/stub/lb.rc"
build
check 'rc 1' eq "$rc" 1
check 'said' has "$T/work/err" '^gen: layer-build failed (rc 1)'
check 'logged' logged 'failed: layer-build failed (rc 1)'
check 'no scratch left' scratch_clean
t build-unpack-fails
bworld
stub zstd 'echo "zstd: corrupted block detected" >&2; exit 1'
build
check 'rc 1' eq "$rc" 1
check 'said' has "$T/work/err" "^gen: cannot unpack $BB/rootfs.cpio.zst"
check 'no layer-build' not called_like '^lb '
check 'no scratch left' scratch_clean

# ---------------------------------------------------------------- the base's preflight (R194)
PFFAIL='preflight: FAIL R187: g1: /etc/libvirt/qemu/nvram blocks qemu (drwx------ root root): chmod o+x /etc/libvirt/qemu/nvram'
PFWARN='preflight: WARN ovmf: ovmf 0.0.202602-r0 -> 0.0.202605-r0: a guest with a TPM may ask for its BitLocker recovery key'
PFREF="the base's preflight refused this host ($NB): fix what its FAIL lines say, then try again"
# pfbase RC [LINE…]: bworld's BB again, its root carrying a preflight that logs "root-preflight ARGS", prints each
# LINE and exits RC
pfbase() {
	_rc=$1
	shift
	{
		printf 'echo "root-preflight $*" >> "$T/calls"\n'
		for _l; do printf "echo '%s'\n" "$_l"; done
		printf 'exit %s\n' "$_rc"
	} > "$T/work/root/usr/libexec/toweros/preflight"
	mkcpio "$T/work/root" "$BB/rootfs.cpio.zst"
	bsum "$BB"
}
t build-preflight-refuses
# a base that is not the running one checks the host first, with its own preflight on its unpacked root: its FAIL lines
# and the refusal on stderr, its WARN lines on stdout, each logged; no layer built, nothing in OUTDIR. rc 3, a refusal
# its callers tell from a site's
bworld
fx_efivar LoaderEntrySelected "$B1.conf" # running: B1, a build of its own (its own base)
pfbase 2 "$PFWARN" "$PFFAIL"
build
check 'rc 3' eq "$rc" 3
check "the root's preflight, on the root" called_like "^root-preflight --root $SCR/root\$"
check 'stderr: the FAIL line, then the refusal' eq "$(cat "$T/work/err")" "$(printf 'gen: %s\n' "$PFFAIL" "$PFREF")"
check 'stdout: the WARN line' eq "$(cat "$T/work/out")" "gen: $PFWARN"
check 'the refusal logged' logged "refused: the base's preflight refused this host ($NB)"
check '...and its lines' logged 'preflight: FAIL R187: g1: /etc/libvirt/qemu/nvram blocks qemu'
check 'no layer-build' not called_like '^lb '
check 'no OUTDIR' not test -e "$OUT"
check 'no scratch left' scratch_clean
check 'the stick untouched' untouched
t build-preflight-warns
# WARN lines alone: said and logged, before the build, which goes on
bworld
fx_efivar LoaderEntrySelected "$B1.conf"
pfbase 0 "$PFWARN"
build
check 'rc 0' eq "$rc" 0
check 'the WARN line, then the line of the build' eq "$(cat "$T/work/out")" \
	"$(printf 'gen: %s\n' "$PFWARN" "built the layer of $NEW on $NB into $OUT")"
check 'logged' logged 'preflight: WARN ovmf: ovmf 0.0.202602-r0'
check 'the preflight, then the layer-build' in_order '^root-preflight ' '^lb '
check 'stderr empty' eq "$(cat "$T/work/err")" ''
t build-preflight-same-base-skipped
# a build on the running base (tower-config's, without --base) runs none: the host runs that base already. The running
# generation's base is its gen/ID/base (lib.sh's gen_base of booted_id)
bworld
mkgen "$G/$RUN" "$RUN" "$NB"
fx_efivar LoaderEntrySelected "$RUN.conf"
pfbase 2 "$PFFAIL"
build
check 'rc 0' eq "$rc" 0
check 'no preflight' not called_like '^root-preflight'
check 'built' eq "$(cat "$T/work/out")" "gen: built the layer of $NEW on $NB into $OUT"
t build-preflight-no-running-id
# no running id to read (no LoaderEntrySelected, no manifest): the base is not known to run, and its preflight runs
bworld
pfbase 0
build
check 'rc 0' eq "$rc" 0
check 'the preflight ran' called_like '^root-preflight '
t build-preflight-failed
# a preflight that ends otherwise than 0 or 2 (a signal, a broken runner): the build fails, no layer built
bworld
fx_efivar LoaderEntrySelected "$B1.conf"
pfbase 1
build
check 'rc 1' eq "$rc" 1
check 'said' eq "$(tail -n 1 "$T/work/err")" "gen: the base's preflight failed (rc 1)"
check 'logged' logged "failed: the base's preflight failed (rc 1)"
check 'no layer-build' not called_like '^lb '
check 'no scratch left' scratch_clean
# unpack ZST DIR: _gen_unpack ZST DIR in a shell of its own (lib.sh, then gen.sh): rc in $rc, stderr in $T/work/err
unpack() {
	sh -c '. "$TW_LIB" && . "$1" && shift && _gen_unpack "$@"' u "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
t unpack-ok
mkdir -p "$T/work/tree/etc" "$T/work/u"
echo x > "$T/work/tree/etc/x"
mkcpio "$T/work/tree" "$T/work/u.zst"
stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
unpack "$T/work/u.zst" "$T/work/u"
check 'rc 0' eq "$rc" 0
check 'the tree' eq "$(cat "$T/work/u/etc/x")" x
check 'no marker left' not test -e "$T/work/u.unzstd"
t unpack-long-padding
# an archive with more bytes after its trailer than a pipe holds: cpio ends at the trailer while zstd still has output
# to write, and zstd, killed by SIGPIPE, would leave the marker and fail a good tree
mkdir -p "$T/work/tree/etc" "$T/work/u"
echo x > "$T/work/tree/etc/x"
mkcpio "$T/work/tree" "$T/work/u.zst"
{ cat "$T/work/u.zst"; head -c 300000 /dev/zero; } > "$T/work/pad.zst"
stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
unpack "$T/work/pad.zst" "$T/work/u"
check 'rc 0' eq "$rc" 0
check 'the tree' eq "$(cat "$T/work/u/etc/x")" x
check 'no marker left' not test -e "$T/work/u.unzstd"
t unpack-cpio-fails
# cpio fails partway (rc 3, its line on stderr) while zstd still writes: the drain keeps cpio's rc, so rc 1 and its lines
mkdir -p "$T/work/tree/etc" "$T/work/u"
echo x > "$T/work/tree/etc/x"
mkcpio "$T/work/tree" "$T/work/u.zst"
{ cat "$T/work/u.zst"; head -c 300000 /dev/zero; } > "$T/work/pad.zst"
stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
stub cpio 'head -c 100 > /dev/null; echo "cpio: bad archive" >&2; exit 3'
unpack "$T/work/pad.zst" "$T/work/u"
check 'rc 1' eq "$rc" 1
check "cpio's line passes through" has "$T/work/err" 'cpio: bad archive'
t unpack-zstd-fails
# zstd fails with no output: cpio takes an empty input for an empty archive (rc 0), so the marker tells the failure
mkdir -p "$T/work/u"
stub zstd 'echo "zstd: corrupted block detected" >&2; exit 1'
unpack "$T/work/u.zst" "$T/work/u"
check 'rc 1' eq "$rc" 1
t unpack-marker-unmakeable
# the marker cannot be made (a dangling link where it goes: busybox ash would end the pipe's side at a failed
# redirection of :, and the zstd failure would pass for an empty tree): rc 1 all the same
mkdir -p "$T/work/u"
ln -s "$T/nowhere/x" "$T/work/u.unzstd"
stub zstd 'exit 1'
unpack "$T/work/u.zst" "$T/work/u"
check 'rc 1' eq "$rc" 1
t build-no-epoch-refused
# a base built before generations
bworld
printf 'TOWEROS_ID=%s\nTOWEROS_BUILT=x\n# pkg busybox\n' "$NB" > "$BB/manifest"
build
check 'refused: no TOWEROS_EPOCH' \
	brefused "$BB/manifest has no TOWEROS_EPOCH: a base built before generations cannot build one"
t build-no-id-refused
bworld
printf 'TOWEROS_BUILT=x\nTOWEROS_EPOCH=%s\n' "$EPOCH" > "$BB/manifest"
build
check 'refused: no TOWEROS_ID' brefused "$BB/manifest has no TOWEROS_ID"
t build-no-rootfs-refused
bworld
rm "$BB/rootfs.cpio.zst"
build
check 'refused: no rootfs.cpio.zst' brefused "no $BB/rootfs.cpio.zst"
t build-no-site-refused
bworld
rm "$SITE/system.conf"
build
check 'refused: no system.conf' brefused "no $SITE/system.conf"
t build-out-not-empty-refused
bworld
mkdir -p "$OUT"
echo old > "$OUT/SHA256SUMS"
build
check 'refused: OUTDIR holds something' brefused "$OUT is not an empty directory"
check 'OUTDIR as it was' eq "$(lsd "$OUT"):$(cat "$OUT/SHA256SUMS")" 'SHA256SUMS :old'
t build-usage-refused
bworld
gb "$BB" "$SITE" "$NEW"
check 'three arguments' brefused 'usage: gen_build \[--check\] BASEDIR SITEDIR GENID OUTDIR'
gb --check "$BB" "$SITE" "$NEW"
check '--check and three arguments' brefused 'usage: gen_build \[--check\] BASEDIR SITEDIR GENID OUTDIR'
gb --nope "$BB" "$SITE" "$NEW" "$OUT"
check 'another option: five arguments' brefused 'usage: gen_build \[--check\] BASEDIR SITEDIR GENID OUTDIR'
gb "$BB" "$SITE" "$NEW+3" "$OUT"
check 'a bad id' brefused "bad generation id: '$NEW+3'"

# ================================================================ gen_site_note (design §3.12a: tower-update's and
# tower-config boot's notice)
# gsn ARGS…: gen_site_note in a shell of its own: rc in $rc, stdout and stderr in $T/work/{out,err}
gsn() {
	sh -c '. "$TW_LIB" && . "$1" && shift && gen_site_note "$@"' gsn "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
# sworld: world's site/ ('[host]'), and the live root's source, $TW_ETC/toweros/site/, another
sworld() {
	world
	PATH=$REALPATH rm -rf "$TW_SCRATCH"
	mkdir -p "$TW_ETC/toweros/site"
	printf '[host]\nname = old\n' > "$TW_ETC/toweros/site/system.conf"
}
t site-note-names-live
# the live generation, the live root's TOWEROS_ID (a kept switch's), is what site/ is held to, and what the note names
sworld
fx_manifest "$TRY"
gsn "$TW_STICK/site" "$NEW"
check 'rc 0' eq "$rc" 0
check 'the note names the live generation, not the booted one' eq "$(cat "$T/work/out")" \
	"note: site/ differs from what $TRY was built from: $NEW carries the difference (tower-config diff shows it)"
check 'stderr empty' eq "$(cat "$T/work/err")" ''
check 'no scratch left' scratch_clean
rm "$TW_ETC/toweros-manifest"
gsn "$TW_STICK/site" "$NEW"
check 'no live id: rc 0' eq "$rc" 0
check '...said without one' eq "$(cat "$T/work/out")" \
	"note: site/ differs from what the live generation was built from: $NEW carries the difference (tower-config diff shows it)"
t site-note-same
sworld
cp "$TW_STICK/site/system.conf" "$TW_ETC/toweros/site/system.conf"
gsn "$TW_STICK/site" "$NEW"
check 'rc 0' eq "$rc" 0
check 'no note' eq "$(cat "$T/work/out")" ''
t site-note-cannot-compare
# no live source to compare (gen_site_same's rc 2): no note
sworld
rm -rf "$TW_ETC/toweros/site"
gsn "$TW_STICK/site" "$NEW"
check 'rc 0' eq "$rc" 0
check 'no note' eq "$(cat "$T/work/out")" ''

# ================================================================ gen_datasets (design §3.12a: a new module's dataset)
DG=$T/work/dsgen # GENDIR
SM='nvme/sys/qemu /etc/libvirt/qemu
nvme/sys/libvirt /var/lib/libvirt
nvme/sys/log /var/log
# a comment
nvme/sys/samba /var/lib/samba' # a layer's state-mounts with samba enabled
# dworld [STATE-MOUNTS|-]: DG, whose layer.cpio.zst (a cpio: zstd cats it) holds etc/x and
# usr/share/toweros/state-mounts = STATE-MOUNTS (default $SM; - none); zfs a stub that logs its calls: `zfs list …
# NAME` succeeds when NAME is a line of $T/stub/zfs.ds (nvme/sys and the base's three), `zfs create` exits
# $T/stub/zfs-create.rc (default 0)
dworld() {
	PATH=$REALPATH rm -rf "$TW_SCRATCH" "$T/work/dsroot"
	mkdir -p "$T/work/dsroot/usr/share/toweros" "$T/work/dsroot/etc" "$DG"
	echo x > "$T/work/dsroot/etc/x"
	[ "${1-}" = - ] || printf '%s\n' "${1-$SM}" > "$T/work/dsroot/usr/share/toweros/state-mounts"
	mkcpio "$T/work/dsroot" "$DG/layer.cpio.zst"
	printf 'nvme/sys\nnvme/sys/qemu\nnvme/sys/libvirt\nnvme/sys/log\n' > "$T/stub/zfs.ds"
	stub zstd 'case $1 in -dc) exec dd if="$2" bs=1M 2> /dev/null ;; esac
exit 1'
	stub zfs 'case $1 in
list) for a; do :; done; grep -qxF -- "$a" "$T/stub/zfs.ds" ;;
create) exit "$(cat "$T/stub/zfs-create.rc" 2> /dev/null || echo 0)" ;;
*) exit 1 ;;
esac'
}
gd() { # gd ARGS…: gen_datasets in a shell of its own: rc in $rc, stdout and stderr in $T/work/{out,err}
	sh -c '. "$TW_LIB" && . "$1" && shift && gen_datasets "$@"' gd "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}

t datasets-new
dworld
gd "$DG"
check 'rc 0' eq "$rc" 0
check "one zfs create" eq "$(ncalls '^zfs create')" 1
check "samba's dataset" called 'zfs create nvme/sys/samba'
check 'said' \
	eq "$(cat "$T/work/out")" 'gen: created nvme/sys/samba (state for /var/lib/samba, mounted from the next boot)'
check 'logged' logged 'created nvme/sys/samba'
check 'no scratch left' scratch_clean
t datasets-existing
dworld
echo nvme/sys/samba >> "$T/stub/zfs.ds"
gd "$DG"
check 'rc 0' eq "$rc" 0
check 'no zfs create' not called_like '^zfs create'
check 'nothing said' eq "$(cat "$T/work/out")" ''
t datasets-no-pool
# no nvme/sys yet: tower-init makes the datasets
dworld
: > "$T/stub/zfs.ds"
gd "$DG"
check 'rc 0' eq "$rc" 0
check 'no zfs create' not called_like '^zfs create'
t datasets-none-in-layer
# no module adds a dataset: the layer has no state-mounts
dworld -
gd "$DG"
check 'rc 0' eq "$rc" 0
check 'no zfs create' not called_like '^zfs create'
check 'no scratch left' scratch_clean
t datasets-create-fails
dworld
echo 1 > "$T/stub/zfs-create.rc"
gd "$DG"
check 'rc 1' eq "$rc" 1
check 'said' has "$T/work/err" '^gen: zfs create nvme/sys/samba failed'
check 'logged' logged 'failed: zfs create nvme/sys/samba failed'
check 'no scratch left' scratch_clean
t datasets-no-layer-refused
dworld
gd "$T/work/nowhere"
check 'rc 2' eq "$rc" 2
check 'said' has "$T/work/err" "^gen: no $T/work/nowhere/layer.cpio.zst"
check 'no zfs create' not called_like '^zfs create'

# ================================================================ gen_no_pool (design §3.12: no trial bless cannot keep)
np() { # np ARGS…: gen_no_pool in a shell of its own, as gd
	sh -c '. "$TW_LIB" && . "$1" && shift && gen_no_pool "$@"' np "$GEN" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
t no-pool-none
# the pool as tower-init leaves it: nothing to say
dworld
np 'tower-config boot'
check 'rc 1' eq "$rc" 1
check 'nothing printed' eq "$(cat "$T/work/out" "$T/work/err")" ''
t no-pool-not-imported
# a new machine, or one whose pool did not import: the order, for both
dworld
: > "$T/stub/zfs.ds"
echo 1 > "$T/stub/zpool.rc"
np 'tower-config boot'
check 'rc 0' eq "$rc" 0
check 'the line' eq "$(cat "$T/work/out")" "the nvme pool is not imported, and bless fails any trial without it: run \
tower-init (on a machine set up before: zpool import -N nvme), then tower-config boot, then reboot; if neither sees the \
disks, check [passthrough] ids: correcting them takes a new stick (README §4)"
check 'zfs only asked' not called_like '^zfs [^l]'
t no-pool-datasets-missing
# a pool nvme that tower-init did not make, or not to its end: tower-init refuses one that exists, so the line names
# the datasets, nvme/sys among them; nvme/sys/log, the last of the base's, stands for them
for ds in nvme "$(printf 'nvme\nnvme/sys\nnvme/sys/qemu\nnvme/sys/libvirt')"; do
	dworld
	printf '%s\n' "$ds" > "$T/stub/zfs.ds"
	np 'tower-config boot'
	check 'rc 0' eq "$rc" 0
	check 'the line' eq "$(cat "$T/work/out")" "the nvme pool lacks nvme/sys/log, and bless fails any trial without \
its state datasets: make the missing ones (zfs create -o mountpoint=legacy nvme/sys, then zfs create for each in \
/usr/share/toweros/state-mounts), then tower-config boot, then reboot"
done
t no-pool-suspended
# a pool that is there but answers for no dataset (suspended): nothing is known, so nothing is said
dworld
: > "$T/stub/zfs.ds"
np 'tower-config boot'
check 'rc 1' eq "$rc" 1
check 'nothing printed' eq "$(cat "$T/work/out" "$T/work/err")" ''
check 'asked zpool' called 'zpool list -H -o name nvme'

finish
