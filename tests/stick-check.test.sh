#!/bin/sh
# tests/stick-check.test.sh: rootfs/usr/local/sbin/tower-stick-check (design §3.14, R36), under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh stick-check
# A good stick = two version dirs with their SHA256SUMS and cmdline, entries from entry_conf, BOOTX64.EFI and
# its loader/toweros-bootx64.sha256, loader.conf; each case breaks one thing.
. "$(dirname "$0")/harness.sh"
SUT=$ROOT/rootfs/usr/local/sbin/tower-stick-check
. "$TW_LIB" # entry_conf: the one generator of entry text
CMD='isolcpus=2-7 intel_iommu=on iommu=pt cpufreq.default_governor=performance panic=10 watchdog_thresh=30 pstore.kmsg_bytes=4096'
E=$TW_STICK/loader/entries
A=toweros-20261003.1 B=toweros-20260901.2

mkver() { # mkver ID: the version dir toweros/ID with its seven files
	_d=$TW_STICK/toweros/$1
	mkdir -p "$_d"
	for _f in vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest; do
		printf '%s %s bytes\n' "$1" "$_f" > "$_d/$_f"
	done
	printf '%s\n' "$CMD" > "$_d/cmdline"
	(cd "$_d" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
}
mounts_dataset() {
	printf '%s\n' 'tmpfs / tmpfs rw,relatime 0 0' 'nvme/sys/libvirt /var/lib/libvirt zfs rw,xattr,noacl 0 0' \
		"nvme/sys/log $TW_VARLOG zfs rw,noatime,xattr,noacl 0 0" > "$TW_PROC/self/mounts"
}
good() { # a fresh world (harness fresh: fixture trees, calls, kmsg, stubs) with a good stick
	fresh
	mkdir -p "$TW_STICK/EFI/BOOT" "$TW_PROC/self"
	printf 'MZ fake systemd-bootx64.efi\n' > "$TW_STICK/EFI/BOOT/BOOTX64.EFI"
	sha256sum < "$TW_STICK/EFI/BOOT/BOOTX64.EFI" | cut -d' ' -f1 > "$TW_STICK/loader/toweros-bootx64.sha256"
	printf 'timeout 3\nreboot-on-error yes\n' > "$TW_STICK/loader/loader.conf"
	mkver $A
	mkver $B
	entry_conf $A "$CMD" > "$E/$A.conf"
	entry_conf $B "$CMD" > "$E/$B.conf"
	fx_cmdline "$CMD"
	mounts_dataset
	stub sync
}
run() { sh "$SUT" > "$T/out" 2> "$T/err"; rc=$?; }
DST=$TW_VARLOG/toweros/stick-check
res() { tail -n 1 "$DST" 2> /dev/null; } # the newest result line
has() { res | grep -q -- "$1"; }         # it matches the BRE
inrange() { [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
snap() { (cd "$TW_STICK" && find . | sort | while read -r f; do if [ -f "$f" ]; then echo "$f $(cksum < "$f")"; else echo "$f"; fi; done); }

t good-stick
good; snap > "$T/snap.before"; t0=$(date +%s); run; t1=$(date +%s)
check 'exit 0' [ "$rc" = 0 ]
check 'stderr empty' not [ -s "$T/err" ]
check "one line '<epoch> ok 2 <ids>'" [ "$(wc -l < "$DST")" = 1 ]
check 'ok, 2 versions, the ids as detail' has "^[0-9][0-9]* ok 2 $B $A\$"
ep=$(res | cut -d' ' -f1)
check 'epoch = now' inrange "$ep" "$t0" "$t1"
check 'the line also on stdout' [ "$(cat "$T/out")" = "$(res)" ]
check 'dataset /var/log: nothing in /run' [ ! -e "$TW_RUN/toweros/stick-check" ]
check 'cold: the page cache dropped (drop_caches = 1)' [ "$(cat "$TW_PROC/sys/vm/drop_caches")" = 1 ]
check 'never remounts (no mount call at all)' not called_like '^mount'
check 'never syncs' not called_like '^sync'
check 'shared stick lock: writers (bless, tower-update) are never read mid-change' called 'flock -s 9'
check 'the lock file is /run/toweros/stick.lock' [ -e "$TW_RUN/toweros/stick.lock" ]
snap > "$T/snap.after"
check 'the stick is unchanged (never writes it)' cmp -s "$T/snap.before" "$T/snap.after"
run
check 'appends: a second run adds a line' [ "$(wc -l < "$DST")" = 2 ]
check 'nothing logged on success' not [ -s "$TW_KMSG" ]

# a lock file that cannot be opened (a directory of that name; `exec 9> DIR` ends a busybox ash script unless it is
# `command exec`): the check still runs to its result line, which fails and names `lock`
t lock-unopenable
good; mkdir -p "$TW_RUN/toweros/stick.lock"; run
check 'the shell was not ended: a result line' [ -s "$DST" ]
check 'fails: exit 1' [ "$rc" = 1 ]
check 'the fault is named lock, once' has '^[0-9][0-9]* fail 2 lock$'

# the same unopenable lock met at more than one call site: a version dir's failed re-read (checked again under the
# lock) and the entries' read; fault()'s dedupe names `lock` once, and the failed dir is still named
t lock-unopenable-twice
good; mkdir -p "$TW_RUN/toweros/stick.lock"
printf 'X' | dd of="$TW_STICK/toweros/$B/rootfs.cpio.zst" bs=1 seek=3 conv=notrunc 2> /dev/null; run
check 'a result line' [ -s "$DST" ]
check 'exit 1' [ "$rc" = 1 ]
check 'the failed re-read and the lock fault, lock once' has "^[0-9][0-9]* fail 2 lock $B\$"

t lock-scope # the shared lock covers only what writers change (entries, loader.conf, random-seed), never the re-read
good; passthru sha256sum; run
check 'ok' has ' ok 2 '
check 'the lock is taken only after the last version-dir re-read' [ "$(awk '
	$0 == "sha256sum -c SHA256SUMS" { s = NR } $0 == "flock -s 9" && !l { l = NR } END { print (s && l > s) }' "$T/calls")" = 1 ]
if PATH=$REALPATH command -v flock > /dev/null 2>&1; then
	# real flock, a slow re-read (2 s per version dir): a bless-style exclusive lock gets in meanwhile
	good; rm -f "$T/bin/flock"; hash -r
	stub sha256sum '[ "$1" = -c ] && PATH=$REALPATH sleep 2; PATH=$REALPATH exec sha256sum "$@"'
	run & bg=$!
	i=0
	while ! grep -q '^sha256sum -c' "$T/calls" && [ $i -lt 50 ]; do PATH=$REALPATH sleep 0.1; i=$((i + 1)); done
	got=0 i=0 # busybox flock has no -w: poll -n for up to 1 s
	while [ "$got" = 0 ] && [ $i -lt 10 ]; do
		( exec 8> "$TW_RUN/toweros/stick.lock" && PATH=$REALPATH flock -n 8 ) && got=1
		[ "$got" = 1 ] || PATH=$REALPATH sleep 0.1
		i=$((i + 1))
	done
	wait $bg
	check 'a writer (blocking exclusive flock) is not held up by the cold re-read' [ "$got" = 1 ]
	check 'and the check still completes ok' has ' ok 2 '
fi

t version-deleted-mid-check # gen_install's prune (gen.sh, step 6) removes a version while the unlocked re-read runs
good
stub sha256sum "if [ \"\$1\" = -c ] && [ \"\${PWD##*/}\" = $B ]; then rm -rf \"\$PWD\" \"$E/$B.conf\"; exit 1; fi
PATH=\$REALPATH exec sha256sum \"\$@\""
run
check 'a dir gone by the time it failed is neither a fault nor counted' has "^[0-9]* ok 1 $A\$"
check 'exit 0' [ "$rc" = 0 ]

t trial-entry-and-tmp
good; mkver toweros-20261010.1; entry_conf toweros-20261010.1 "$CMD" > "$E/toweros-20261010.1+2-1.conf"
mkdir -p "$TW_STICK/toweros/toweros-20261011.1.tmp"; echo junk > "$TW_STICK/toweros/toweros-20261011.1.tmp/vmlinuz"
entry_conf toweros-20261012.1 "x" > "$E/toweros-20261012.1.conf.tmp"
run
check 'a counted entry is checked like any other; .tmp dir and .conf.tmp ignored' has ' ok 3 '
check 'exit 0' [ "$rc" = 0 ]

# what a power cut leaves on free clusters (R202), which the next writer trips on: a name its dir lists and no lookup
# finds (a dangling link stands in for the EIO), or a file no read gets whole (cat's stub: root reads any file). A fault,
# unread, once; each name and the way out, gen_install's words, on stderr and in the kernel log
fat='maybe on free clusters: its FAT is damaged, as a power cut amid a write can leave it: on the pulled stick, run fsck\.vfat -a until fsck\.vfat -n is clean (one pass may not be enough), then try again$'
unread() { logged "toweros-stick-check: $1 cannot be .*, $fat" && grep -q -- "^tower-stick-check: $1 cannot be .*, $fat" "$T/err"; }
t unread-name
for p in gen/toweros-20261011.1.tmp toweros/toweros-20261011.1 loader/entries/x.conf.tmp 'site/modules/win 11' site/.hidden; do
	good; mkdir -p "$TW_STICK/${p%/*}"; ln -s /nowhere "$TW_STICK/$p"; run
	check "$p: fail unread" has '^[0-9]* fail 2 unread$'
	check '...the name and the way out, logged and said' unread "$p"
done
t unread-file
for p in toweros/toweros-20261011.1.tmp/vmlinuz site/system.conf; do
	good; mkdir -p "$TW_STICK/${p%/*}"; echo x > "$TW_STICK/$p"
	stub cat "for a; do [ \"\$a\" != '$TW_STICK/$p' ] || exit 1; done; PATH=\$REALPATH exec cat \"\$@\""
	run
	check "$p: fail unread" has '^[0-9]* fail 2 unread$'
	check '...the name and the way out, logged and said' unread "$p"
done
good; mkdir -p "$TW_STICK/site"; ln -s /nowhere "$TW_STICK/site/a"; ln -s /nowhere "$TW_STICK/site/b"; run
check 'two names: unread once' has '^[0-9]* fail 2 unread$'
check '...both said' eq "$(grep -c "$fat" "$T/err")" 2
t unread-gone-meanwhile
# a writer renames or removes a name while the unlocked walk runs: held to be still there under the lock
good; mkdir -p "$TW_STICK/site"; ln -s /nowhere "$TW_STICK/site/x.tower-config.tmp"
stub flock "rm -f '$TW_STICK/site/x.tower-config.tmp'"
run
check 'ok' has ' ok 2 '

# wayout TMP KEPT (BREs): the twin said in the kernel log and on stderr, with the way out: fsck.vfat -r, TMP truncated
# (never KEPT), until fsck.vfat -n names neither, a KEPT emptied (an fsck.vfat -a) given TMP's bytes, then TMP removed
# by hand
wayout() {
	_w="toweros-stick-check: $1 holds the very [a-z]* of $2, maybe a cut rename's second name for its clusters \[E30\]\. On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering $1 whenever it asks which to truncate (never $2) and Delete to an orphaned long name; if $2 is then empty or gone (an fsck\.vfat -a truncates either name), copy $1 onto it; then remove $1 by hand if it is still there"
	logged "$_w" && grep -q -- "${_w#toweros-}" "$T/err"
}
t twin-tmp
# a *.conf.tmp with the very bytes of an entry of its id (lib.sh's entry_twins) may be a cut rename's second name for
# that entry's clusters, which no writer may remove: gen_install refuses until fsck.vfat tells. A fault, twin:<path>
good; cp "$E/$A.conf" "$E/$A.conf.tmp"; run
check 'fail twin:<path>' has "^[0-9]* fail 2 twin:loader/entries/$A.conf.tmp\$"
check 'exit 1' [ "$rc" = 1 ]
check 'read under the shared lock' called 'flock -s 9'
check 'the way out, logged and said' wayout "loader/entries/$A\.conf\.tmp" "loader/entries/$A\.conf"
good; entry_conf $A "$CMD" > "$E/$A+0-3.conf.tmp"; run
check "an entry_rename's NEWNAME.tmp: its id is its name's without .tmp" \
	has "^[0-9]* fail 2 twin:loader/entries/$A+0-3.conf.tmp\$"
good; echo 'title cut' > "$E/$A.conf.tmp"; run
check 'other bytes: a cut copy of its own, ignored' has ' ok 2 '
good; cp "$E/$A.conf" "$E/$A+1-2.conf"; run
check 'two entry files of one id, the same bytes (a cut bless): twin:, beside dup:' \
	eq "$(res | cut -d' ' -f2-)" "fail 2 twin:loader/entries/$A+1-2.conf dup:$A"
check '...the way out, the counter-less name kept' wayout "loader/entries/$A+1-2\.conf" "loader/entries/$A\.conf"
good; cp "$E/$A.conf" "$E/$A+1-2.conf"; cp "$E/$A.conf" "$E/$A.conf.tmp"; cp -r "$TW_STICK/toweros/$A" "$TW_STICK/toweros/$A.tmp"; run
check 'four twins (the .conf.tmp beside each entry file): each a record of its own, every record whole' whole
check '...all four said' eq "$(grep -c '^<4>toweros-stick-check: [^ ]* holds the very ' "$TW_KMSG")" 4
good; entry_conf $A "$CMD" | sed 's/^title .*/title other/' > "$E/$A+1-2.conf"; run
check '...other bytes: dup: (and entry:) alone' not has 'twin:'

t twin-failed-trial
# of the id bless marked (TowerOSFailedTrial, its twin_pin: a trial it did not bless, whose rename a twin refused), a
# counter-less entry twin of a counted one is the name to empty, never to keep (it would boot that trial as blessed):
# twin:<its path>, and the way out bless's own refusal said, with what the next install does
FT="toweros-stick-check: loader/entries/$A\.conf holds the very bytes of loader/entries/$A+1-2\.conf, maybe a cut \
rename's second name for its clusters \[E30\], and the trial of its id was not blessed: never keep \
loader/entries/$A\.conf, which would boot it as blessed\. On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n \
names neither of the two, answering loader/entries/$A\.conf whenever it asks which to truncate; then remove \
loader/entries/$A\.conf by hand, whatever fsck left in it, and remove loader/entries/$A+1-2\.conf too or rename it \
loader/entries/$A+0-2\.conf (a +0 name: sd-boot boots it only when no other entry can)\. The next install, once no \
twin is left, prunes $A and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept\$"
good; cp "$E/$A.conf" "$E/$A+1-2.conf"; fx_efivar_guid TowerOSFailedTrial $A "$TW_GUID_TW"; run
check 'twin: the counter-less name' eq "$(res | cut -d' ' -f2-)" "fail 2 twin:loader/entries/$A.conf dup:$A"
check 'exit 1' [ "$rc" = 1 ]
check '...the way out: never keep it; what the next install does' logged "$FT"
check '...on stderr too' grep -q -- "${FT#toweros-}" "$T/err"
check '...every record whole' whole
good; cp "$E/$A.conf" "$E/$A+0-2.conf"; fx_efivar_guid TowerOSFailedTrial $A "$TW_GUID_TW"; run
check 'the counted one +0 already: left as it is' \
	logged "remove loader/entries/$A+0-2\.conf too or leave it (a +0 name: sd-boot boots it only when no other entry can)"
good; cp "$E/$A.conf" "$E/$A+1-2.conf"; fx_efivar_guid TowerOSFailedTrial $A "$TW_GUID_TW"; stub cmp 'exit 2'; run
check 'unread: the counter-less name all the same' eq "$(res | cut -d' ' -f2-)" "fail 2 twin:loader/entries/$A.conf dup:$A"
check '...said so' logged "toweros-stick-check: loader/entries/$A\.conf could not be compared with loader/entries/$A+1-2\.conf (a read failed): counted as a twin, .*, and the trial of its id was not blessed: never keep loader/entries/$A\.conf"
check '...every record whole' whole
good; cp "$E/$A.conf" "$E/$A+1-2.conf"; fx_efivar_guid TowerOSFailedTrial $B "$TW_GUID_TW"; run
check 'a mark of another id: the counter-less name kept' wayout "loader/entries/$A+1-2\.conf" "loader/entries/$A\.conf"
good; cp "$E/$A.conf" "$E/$A.conf.tmp"; fx_efivar_guid TowerOSFailedTrial $A "$TW_GUID_TW"; run
check 'its .conf.tmp: the .tmp to empty, as ever' wayout "loader/entries/$A\.conf\.tmp" "loader/entries/$A\.conf"

t twin-dir
# a toweros/<id>.tmp or gen/<id>.tmp dir with the whole tree of the dir beside it (lib.sh's dir_twins) may be
# _gen_copy's rename cut between its two writes: a fault too, twin:<path>; one that differs is a copy cut short, ignored
# as every *.tmp dir is
good; cp -r "$TW_STICK/toweros/$A" "$TW_STICK/toweros/$A.tmp"; run
check 'fail twin:toweros/<id>.tmp' has "^[0-9]* fail 2 twin:toweros/$A.tmp\$"
check 'exit 1' [ "$rc" = 1 ]
check 'the way out, logged and said' wayout "toweros/$A\.tmp" "toweros/$A"
C=toweros-20261005.1 # no entry: a dir of an install cut short
good; mkdir -p "$TW_STICK/gen/$C" "$TW_STICK/gen/$C.tmp"; run
check 'gen/: two empty dirs (a dir has clusters)' eq "$(res | cut -d' ' -f2-)" "fail 2 gen:$C twin:gen/$C.tmp"
good; cp -r "$TW_STICK/toweros/$A" "$TW_STICK/toweros/$A.tmp"; rm "$TW_STICK/toweros/$A.tmp/cmdline"; run
check 'a copy cut short: ignored' has ' ok 2 '

t twin-unread
# a comparison that cannot read fails closed (lib.sh's entry_twins, dir_twins): a twin, twin:<path>, said so
good; cp "$E/$A.conf" "$E/$A.conf.tmp"; stub cmp 'exit 2'; run
check 'cmp cannot read: twin:<path>' has "^[0-9]* fail 2 twin:loader/entries/$A.conf.tmp\$"
check '...said: the read failed' logged "toweros-stick-check: loader/entries/$A\.conf\.tmp could not be compared with loader/entries/$A\.conf (a read failed): counted as a twin"
check '...on stderr too' grep -q "^tower-stick-check: loader/entries/$A\.conf\.tmp could not be compared with" "$T/err"
good; mkdir -p "$TW_STICK/toweros/$A.tmp"; stub diff 'exit 2'; run
check 'diff cannot read: twin:<path>' has "^[0-9]* fail 2 twin:toweros/$A.tmp\$"
check '...said: the read failed' logged "toweros-stick-check: toweros/$A\.tmp could not be compared with toweros/$A (a read failed)"

mkgen() { # mkgen ID BASE [WORDS]: gen/ID/ (layer, manifest with a cmdline record of WORDS, base, SHA256SUMS) and its entry
	_g=$TW_STICK/gen/$1
	mkdir -p "$_g"
	printf '%s layer\n' "$1" > "$_g/layer.cpio.zst"
	printf 'base %s\nsite example\n%s' "$2" "${3:+cmdline $3
}" > "$_g/layer.manifest"
	printf '%s\n' "$2" > "$_g/base"
	(cd "$_g" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
	entry_conf "$1" "${3:+$3 }$CMD" "$2" > "$E/$1.conf"
}
G=toweros-20261101.1

t gen-entry-ok
good; mkgen $G $A 'nohz_full=2-7 quiet'; run
check 'a generation and its entry: ok, <n> counts toweros/* only' has "^[0-9]* ok 2 $B $A\$"
check 'exit 0' [ "$rc" = 0 ]
good; mkgen $G $B; run
check 'a layer with no cmdline words: options = the base cmdline' has ' ok 2 '
good; mkgen $G $A 'quiet'; entry_conf $G "quiet $CMD toweros.rig" $A > "$E/$G.conf"; run
check 'a word after the generation options: fail' has "fail 2 entry:$G.conf\$"
fx_cmdline "quiet $CMD toweros.rig"; run
check '... with toweros.rig on the cmdline too (R175: no rig mode)' has "fail 2 entry:$G.conf\$"

t gen-dir-corrupt
good; mkgen $G $A 'quiet'; printf 'X' | dd of="$TW_STICK/gen/$G/layer.cpio.zst" bs=1 seek=2 conv=notrunc 2> /dev/null; run
check 'a flipped byte in a generation dir: fail gen:<id>' has "fail 2 gen:$G\$"
check 'exit 1' [ "$rc" = 1 ]
good; mkgen $G $A; rm "$TW_STICK/gen/$G/SHA256SUMS"; run
check 'a generation dir without SHA256SUMS fails' has "fail 2 gen:$G\$"

t gen-entry-wrong-base
good; mkgen $G $A 'quiet'; entry_conf $G "quiet $CMD" $B > "$E/$G.conf"; run
check 'the entry names another base than gen/<id>/base: fail entry:<file>' has "fail 2 entry:$G.conf\$"
good; mkgen $G $A 'quiet'; entry_conf $G "quiet $CMD" > "$E/$G.conf"; run
check 'a plain-layout entry for a generation id: fail' has "fail 2 entry:$G.conf\$"
good; mkgen $G $A 'quiet'; entry_conf $G "$CMD" $A > "$E/$G.conf"; run
check 'options without the layer words: fail' has "fail 2 entry:$G.conf\$"
good; mkgen $G $A 'quiet'; rm -rf "${TW_STICK:?}/toweros/$A"; run
check 'the base dir is gone: its entry and the generation entry fail' has "fail 1 entry:$G.conf entry:$A.conf\$"
good; mkgen $G $A 'quiet'; rm "$TW_STICK/gen/$G/layer.manifest"; (cd "$TW_STICK/gen/$G" && sha256sum layer.cpio.zst base > SHA256SUMS); run
check 'a generation without layer.manifest: fail entry' has "fail 2 entry:$G.conf\$"
# lib.sh's entry_opts, what gen_install writes (R174): an entry with a word it refuses is none a writer made
good; mkgen $G $A 'quiet softdog.nowayout=0'; run
check 'a refused word in the layer words: fail entry, even when the entry says it' has "fail 2 entry:$G.conf\$"
good; mkgen $G $A 'quiet'; printf 'cmdline nohz_full=2-7\n' >> "$TW_STICK/gen/$G/layer.manifest"
(cd "$TW_STICK/gen/$G" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS); run
check 'two cmdline records: fail entry' has "fail 2 entry:$G.conf\$"

t gen-tmp-ignored
good; mkgen $G $A 'quiet'; mkdir -p "$TW_STICK/gen/toweros-20261102.1.tmp"; echo junk > "$TW_STICK/gen/toweros-20261102.1.tmp/layer.cpio.zst"; run
check 'a gen/*.tmp dir is neither verified nor a fault' has ' ok 2 '
check 'exit 0' [ "$rc" = 0 ]

t flipped-byte
good; printf 'X' | dd of="$TW_STICK/toweros/$B/rootfs.cpio.zst" bs=1 seek=3 conv=notrunc 2> /dev/null; run
check 'exit 1' [ "$rc" = 1 ]
check "fail 2 $B" has "^[0-9]* fail 2 $B\$"
check 'logged to kmsg' logged "toweros-stick-check: .*fail.*$B"
t missing-sums
good; rm "$TW_STICK/toweros/$A/SHA256SUMS"; run
check 'a version dir without SHA256SUMS fails' has "fail 2 $A\$"

t bootx64
good; printf 'MZ other\n' > "$TW_STICK/EFI/BOOT/BOOTX64.EFI"; run
check 'BOOTX64 != toweros-bootx64.sha256: fail bootx64' has '^[0-9]* fail 2 bootx64$'
good; rm "$TW_STICK/loader/toweros-bootx64.sha256"; run
check 'no toweros-bootx64.sha256: fail bootx64' has 'fail 2 bootx64$'
good; rm "$TW_STICK/EFI/BOOT/BOOTX64.EFI"; run
check 'no BOOTX64.EFI: fail bootx64' has 'fail 2 bootx64$'
good; printf '%s  BOOTX64.EFI\n' "$(cat "$TW_STICK/loader/toweros-bootx64.sha256")" > "$TW_STICK/loader/toweros-bootx64.sha256"; run
check 'sha256sum-style line (hash + name) accepted' has ' ok 2 '

t entries
good; sed 's|^initrd /toweros/[^/]*/rootfs|initrd /toweros/x/rootfs|' "$E/$A.conf" > "$T/e"; cat "$T/e" > "$E/$A.conf"; run
check 'an initrd line differs: fail entry:<file>' has "fail 2 entry:$A.conf\$"
good; sed 's|^title .*|title towerOS|' "$E/$B.conf" > "$T/e"; cat "$T/e" > "$E/$B.conf"; run
check 'title differs' has "fail 2 entry:$B.conf\$"
good; echo 'sort-key toweros' >> "$E/$A.conf"; run
check 'an extra line fails' has "fail 2 entry:$A.conf\$"
good; sed '/^initrd .*intel-ucode/d' "$E/$A.conf" > "$T/e"; cat "$T/e" > "$E/$A.conf"; run
check 'a missing line fails' has "fail 2 entry:$A.conf\$"
good; entry_conf $A "${CMD% *}" > "$E/$A.conf"; run
check 'options != the version cmdline: fail' has "fail 2 entry:$A.conf\$"
good; entry_conf $A "$CMD toweros.noimport" > "$E/$A.conf"; run
check 'an extra word fails' has "fail 2 entry:$A.conf\$"
good; entry_conf toweros-20261010.1 "$CMD" > "$E/toweros-20261010.1+3.conf"; run
check 'an entry without its version dir fails' has "fail 2 entry:toweros-20261010.1+3.conf\$"
# other bytes (a trailing blank line, which the line checks ignore); the same bytes are a twin (twin-tmp)
good; { entry_conf $A "$CMD"; echo; } > "$E/$A+0-3.conf"; run
check 'two entry files for one id: fail dup:<id>' has "fail 2 dup:$A\$"
good; rm -f "$E"/*; run
check 'no versioned entry: fail' has 'fail 2 no-entries$'
good; rm -rf "$TW_STICK/loader/entries"; run
check 'no entries dir: fail' has 'fail 2 no-entries$'

t rig-word-entry
# no rig mode (R175): an entry's options are entry_opts exactly, whatever the running cmdline holds
for w in toweros.rig 'toweros.rig console=tty0 console=ttyS0,115200n8' 'toweros.rig toweros.bless_at=60' \
	toweros.wd_t=60 console=ttyS0,115200n8; do
	good; entry_conf $A "$CMD $w" > "$E/$A.conf"; run
	check "options adding '$w': fail" has "fail 2 entry:$A.conf\$"
	fx_cmdline "$CMD $w"; run
	check "... with them on the running cmdline too: fail" has "fail 2 entry:$A.conf\$"
done

t loader
good; printf 'timeout 3\n' > "$TW_STICK/loader/loader.conf"; run
check 'loader.conf without reboot-on-error yes: fail' has 'fail 2 loader.conf$'
good; printf 'timeout 3\nreboot-on-error yes\ndefault toweros-*\n' > "$TW_STICK/loader/loader.conf"; run
check 'loader.conf with an extra line: fail' has 'fail 2 loader.conf$'
good; rm "$TW_STICK/loader/loader.conf"; run
check 'no loader.conf: fail' has 'fail 2 loader.conf$'
good; : > "$TW_STICK/loader/random-seed"; run
check 'random-seed present: fail' has 'fail 2 random-seed$'
good; : > "$TW_STICK/loader/random-seed"; printf 'X' | dd of="$TW_STICK/toweros/$A/vmlinuz" bs=1 seek=1 conv=notrunc 2> /dev/null; run
check 'several faults: every one listed' has "fail 2 $A random-seed\$"

t versions
good; rm -rf "${TW_STICK:?}/toweros/$A" "${TW_STICK:?}/toweros/$B" "${E:?}"/*; run
check 'no version dir at all: fail' has 'fail 0 no-versions no-entries$'

t destination
good; printf '%s\n' 'tmpfs / tmpfs rw 0 0' "tmpfs $TW_VARLOG tmpfs rw 0 0" > "$TW_PROC/self/mounts"; run
check 'tmpfs /var/log: the result goes to /run/toweros/stick-check' grep -q ' ok 2 ' "$TW_RUN/toweros/stick-check"
check 'tmpfs /var/log: nothing under /var/log' [ ! -e "$DST" ]
good; printf '%s\n' 'nvme/sys/log /mnt/elsewhere zfs rw 0 0' > "$TW_PROC/self/mounts"; run
check 'the dataset mounted elsewhere is not /var/log' grep -q ' ok 2 ' "$TW_RUN/toweros/stick-check"
good; printf '%s\n' "nvme/sys/logx $TW_VARLOG zfs rw 0 0" > "$TW_PROC/self/mounts"; run
check 'another dataset on /var/log is not nvme/sys/log' [ ! -e "$DST" ]
good; printf '%s\n' "nvme/sys/log $TW_VARLOG zfs rw 0 0" "tmpfs $TW_VARLOG tmpfs rw 0 0" > "$TW_PROC/self/mounts"; run
check 'a tmpfs mounted over the dataset hides it: /run' [ ! -e "$DST" ]
good; rm -f "$TW_PROC/self/mounts"; run
check 'no mounts table: /run' grep -q ' ok 2 ' "$TW_RUN/toweros/stick-check"

finish
