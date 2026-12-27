# shellcheck shell=sh disable=SC2015
# /usr/lib/toweros/gen.sh: a host's generations on the stick (R174, design §3.12a). Sourced after lib.sh, as layer.sh and
# modules.sh are (the caller sources both; this file sources nothing):
#   . /usr/lib/toweros/lib.sh && . /usr/lib/toweros/gen.sh
# busybox ash. Each public function runs in a subshell and sets nothing in the caller. Its roots and commands are
# lib.sh's: TW_STICK, TW_RUN, TW_EFIVARS, TW_PROC, TW_ETC, TW_KMSG and PATH (tests/gen.test.sh points them at
# fixtures). SC2015: every `A && B || C` here means C unless both hold.
#
# gen_install [--replace] [--supersede] [--switch] [--sums HASH] BASESRC GENSRC GENID
#   The one stick writer of a generation (tower-update, tower-config, a live switch's confirm; bless only renames
#   entries, under the same lock). Writes toweros/<base>/ when the stick does not keep it already, gen/GENID/ and
#   loader/entries/GENID+3.conf; deletes from the stick every versioned entry and every gen/ and toweros/ item outside
#   the keep set; clears the menu pins. It never reboots.
#   BASESRC    a base's version dir, named by its id, which its manifest's TOWEROS_ID repeats; its SHA256SUMS lists
#              exactly cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz; no other file (a pre-R175 build's NOT-MIRRORED marker refuses)
#   GENSRC     a generation's layer dir (gen_build's OUTDIR): its SHA256SUMS lists exactly base layer.cpio.zst
#              layer.manifest, and base holds BASESRC's id and a newline. From either only the listed files and
#              SHA256SUMS are copied.
#   GENID      the generation's id (gen_mint's): no entry has it, and it sorts above every entry (R24)
#   --replace  an untried trial (+N, no -M: never booted) built on BASESRC's base is pruned rather than refused
#   --supersede  so is one built on a base that sorts below BASESRC's (lib.sh's id_cmp, R24's order), said (step 6):
#              tower-update's, a new base over a trial bless never judged (R192)
#   --switch   the write that keeps a pending live switch (switch.sh's sw_confirm): the one write a pending switch
#              allows, and only that switch's own (step 1)
#   --sums HASH  the sha256 of BASESRC's SHA256SUMS as the caller checked it (tower-update: the bytes
#              it checked): step 2 refuses unless the SHA256SUMS it reads, under the lock, hashes to HASH
#   In order:
#    1. the stick lock, $TW_RUN/toweros/stick.lock (flock -n on fd 9; bless takes it too), refused while held: the
#       caller does not hold it itself. Then a pending live switch, lib.sh's tw_switch_dir (tower-config switch makes
#       it under this lock): without --switch it refuses with gen_switch_pending's line; --switch refuses unless one is
#       pending, its id is GENID and it applied: its file applied present and failed absent (the switch writes either
#       under this lock, so a switch still applying, or cut short, is never kept);
#    2. the sources (BASESRC's SHA256SUMS hashed: HASH, with --sums) and the options: lib.sh's entry_opts (the layer
#       manifest's cmdline record, then the base's cmdline, each one line, no word opt_refused refuses);
#    3. the stick is mounted; no twin (gen_twins): no *.conf.tmp holds the very bytes of an entry of its id, nor two
#       entry files of one id the same bytes, kept or not, no gen/<id>.tmp or toweros/<id>.tmp the whole tree of the
#       dir <id> (lib.sh's entry_twins, dir_twins: maybe a cut rename's second name for the other's clusters [E30],
#       which step 6 would free under it; "a twin on the stick, nothing written: …", a line for each twin, said by
#       lib.sh's twin_said with the way out: gen_twins_said); no entry is a pending trial (gen_trial_pending) but the
#       ones --replace and --supersede prune (an entry of the id bless marked is none: step 6 prunes it); GENID is new
#       and sorts first;
#    4. the keep set: the booted generation, which is blessed, and the newest blessed one older than it (the
#       fallback), with the gen/ dirs their entries name and the bases they use (gen_base; a plain entry from before
#       generations is its own base), and BASESRC when it is the stick's own toweros/<base>. Neither may be the id
#       bless marked (lib.sh's tw_failed_trial: a trial it did not bless, whose counter-less twin was to be emptied):
#       refused, "ID is a trial bless did not bless (its mark TowerOSFailedTrial), and this install would keep it as
#       blessed: boot another entry (sd-boot's menu) and install again, which prunes it; or, to keep ID all the same,
#       clear the mark by hand: chattr -i <its efivarfs file>, then rm it" (the file named: efivarfs makes every
#       variable immutable, so a plain rm fails). Each kept dir is cold-verified; a kept toweros/<base> must hold
#       BASESRC's SHA256SUMS;
#    5. room: the free space plus the delete set is at least the copies plus 16 MiB;
#    6. the prune, said and logged first, after the trial --supersede prunes ("superseding the untried trial FILE
#       (base B)"): every other versioned entry and every *.conf.tmp, then every other item of gen/ and toweros/ (*.tmp
#       too: a cut write's or copy's, with clusters of their own, as none is a twin, step 3), each pass through lib.sh's
#       stick_ordered (R202: a cut never leaves a name on freed clusters) and synced;
#    7. the copies: BASESRC to toweros/<base>/ unless kept, then GENSRC to gen/GENID/, each through <dir>.tmp, synced,
#       cold-verified, held to the SHA256SUMS hashed in step 2, and renamed; each <dir>.tmp is made, and the layer
#       copied, through stick_ordered, the base not (its many clusters): a cut in that flush can leave a damaged file in
#       toweros/<base>.tmp, on which the next run's prune fails;
#    8. the kept dirs cold-verified again (one damaged: what this run copied is removed, no entry);
#    9. the pins LoaderEntryDefault, LoaderEntryPreferred and LoaderConfigTimeout cleared (one that stays: no entry),
#       then bless's mark TowerOSFailedTrial, whose id step 6 pruned (one that stays: said, no more: it names an id no
#       longer on the stick, and every later GENID sorts above this one); then TowerOSNewTrial = GENID, the trial whose
#       failures before the stick early and the backstop bound (R184; one not written: said, and that trial retried);
#   10. GENID+3.conf, through GENID.conf.tmp: entry_conf GENID "<layer words> <base cmdline>" <base>.
#   The stick is rw from step 6 on and remounted ro on every exit (HUP, INT, QUIT and TERM included; a second one
#   during that cleanup is ignored, so it cannot skip the remount). HUP, INT, QUIT (a Ctrl-\) and TERM end the run (rc
#   129, 130, 131, 143) until step 10's rename, and are ignored from just before it: a run that wrote its entry always
#   finishes, rc 0, and says so, so that its caller (a live switch's confirm, tower-update, tower-config boot) never
#   reports a trial the stick holds as not written. Which signal cuts which writer: a subshell takes its own traps, so
#   what its caller ignores with `trap ''` (tower-update and tower-config boot ignore all four over the write) does not
#   keep it from trapping them, and INT, QUIT and TERM cut every writer; HUP cuts all but one that cannot trap it, a
#   writer whose sh was started with HUP ignored (an sh cannot trap a signal ignored at its start): the confirm's
#   (switch.sh's _sw_writer, which starts its sh so, and tower-config confirm, which goes through it) is never cut by a
#   HUP, so that a dropped session cannot cost the reboot of a confirm already answered.
#   Lines "gen: MESSAGE":
#   what it prunes, clears and writes on stdout, why it refused or failed on stderr, each also through tw_log (tag
#   $TW_TAG, default gen).
#   A failure after which the stick is read-only, the kernel's doing on a damaged FAT, says so and the way out.
#   rc 0 written; 2 refused, nothing written; 1 failed after writing (no entry written: the next run prunes what this
#   one left).
#
# gen_switch_pending [TAIL]
#   rc 0 when a live switch is pending (lib.sh's tw_switch_dir), with gen_install's refusal of it on stdout, one line
#   in tower-config's words: "a switch is pending (ID): tower-config confirm keeps it, or the host reboots at AT" when
#   it applied, else (no confirm keeps it) "a failed switch is pending (ID): the host reboots into FROM at AT (reboot
#   now to return sooner)" or "an unfinished switch is pending (ID): the host reboots into FROM at AT" (its files id,
#   from, at, applied and failed). When its timer does not run (lib.sh's tw_switch_timer: it gave up, was killed, or
#   never started), no reboot comes, and the line promises none: "a switch is pending (ID): tower-config confirm keeps
#   it; no timer: reboot to end it", "a failed switch is pending (ID): no timer: reboot to end it", "an unfinished
#   switch is pending (ID): no timer: reboot to end it". Once the timer's reboot has begun (lib.sh's
#   tw_switch_rebooting), whatever the state: "a switch is pending (ID): the host is rebooting into FROM". rc 1 none.
#   tower-update refuses with it before its build too. With TAIL (tower-config's no_switch), an applied switch whose
#   timer runs, its reboot not begun, is "a switch is pending (ID): TAIL".
#
# gen_trial_pending [--id ID] [--below NEWBASE] [BASE]
#   The one rule of a pending trial, gen_install's step 3, tower-update's and tower-config switch's: the first versioned
#   entry (lib.sh's entries_list) with tries left (+N, N >= 1), its file name on stdout, rc 0; none (or no
#   loader/entries), rc 1; 2 usage. With BASE an untried trial (+N, no -M: never booted) built on BASE is none:
#   gen_install --replace prunes it; with --below NEWBASE, one built on a base that sorts below NEWBASE (lib.sh's
#   id_cmp): gen_install --supersede prunes it. With --id ID too, only when its id is ID (tower-config switch: the live
#   generation's, a kept switch's own trial).
#   An entry of the id bless marked (lib.sh's tw_failed_trial: a trial it did not bless, whose rename a twin refused)
#   is none: bless judged it, its pin keeps it from booting (so its tries never run out), and gen_install prunes it
#   (step 6) and clears the pin and the mark (step 9). Whatever name of it a twin line keeps, no repair leaves an
#   install refused on it.
#
# gen_build [--check] BASEDIR SITEDIR GENID OUTDIR
#   Builds generation GENID's layer on the host (R174) with the base's own layer-build, so that the build box's
#   inputs give the build box's bytes. Writes OUTDIR only, gen_install's GENSRC: layer-build's layer.cpio.zst and
#   layer.manifest, then base (the base id and a newline) and SHA256SUMS (those three, bare names). Never the stick.
#   BASEDIR  a base's version dir (toweros/<id>/ on the stick, <update source>/<id>/): its manifest's TOWEROS_ID is
#            the base id and its TOWEROS_EPOCH the layer's --epoch (a base built before generations has none: refused);
#            its rootfs.cpio.zst is the root unpacked
#   SITEDIR  the site source, the stick's site/, read only. Every file the build parses has LF line endings (lib.sh's
#            site_crlf), it holds no link, and no cut write's leftover maybe the only text of its file (gen_site_lost;
#            all refused); it is built from gen_site_copy's copy (no junk)
#   GENID    the generation's id, layer-build's --id
#   OUTDIR   absent or an empty directory
#   --check  a check build (tower-config edit's: does the site build on the base?), whose layer no generation takes:
#            its line says so, naming no id ("check build on BASE: the layer builds (no generation is made)"), in place
#            of "built the layer of GENID on BASE into OUTDIR"
#   In order: the checks (usage, the base, the site, OUTDIR, then the memory: the base unpacked and layer-build's copy
#   of it are both in RAM, 562 MiB measured, some 630 with a guest and a bulk write beside it. MemAvailable in
#   $TW_PROC/meminfo plus what the ZFS cache gives back (_gen_arc) is at least TW_GEN_MIN_MEM_KB; MemAvailable alone is
#   at least an eighth of it, as the cache gives back only once memory is short, and an OOM kill meanwhile would take a
#   guest. None was seen, in a VM of 3 GB, in builds begun with as little as 57 MiB); then, in a scratch dir under
#   TW_SCRATCH, removed on every exit (HUP, INT, QUIT and TERM included: they end the build with 129, 130, 131 or
#   143, a QUIT once layer-build has ended, as a new busybox sh ignores it): the site copied (gen_site_copy), the
#   base's rootfs.cpio.zst unpacked; when the base is not the running one (lib.sh's gen_base of booted_id; no id read,
#   not known to be) and its root has one, the root's preflight, `sh ROOT/usr/libexec/toweros/preflight --root ROOT`
#   (R194): its "preflight: WARN …" lines said as "gen: preflight: WARN …", its FAIL lines on stderr, logged, and then
#   refused, rc 3, "the base's preflight refused this host (BASE): fix what its FAIL lines say, then try again"; an rc
#   but 0 or 2 fails, "the base's preflight failed (rc N)"; and that root's layer-build run with TW_LIBDIR, TW_SHARE and
#   TW_SYSCONF_AWK inside the root and its own scratch inside this one: --base-root ROOT --site COPY --out OUTDIR
#   --epoch EPOCH --id GENID; then base and SHA256SUMS, and lib.sh's layer_sizes warnings, "gen: WARN MESSAGE" on stdout
#   (the layer's size, and the base and the layer as the RAM root, against the running base's limits). layer-build's
#   lines pass through as they are, and its refusal (a site the base refuses, a failed check) is rc 2 with OUTDIR
#   untouched. Lines "gen: MESSAGE" as gen_install's: what it built on stdout, why it refused or failed on stderr, each
#   also logged.
#   rc 0 built; 2 refused, nothing written; 3 the base's preflight refused this host, nothing written (R194: a code of
#   its own, so that a caller's last line names it, not the site); 1 failed, or 129, 130, 131, 143 a signal (OUTDIR is
#   to be discarded).
#   Knobs: TW_SCRATCH (/var/tmp/toweros), TW_GEN_MIN_MEM_KB (1048576: 1 GiB), TW_GEN_LAYER_BUILD (the unpacked root's
#   usr/libexec/toweros/layer-build, run with sh; a test's command in its place gets the same arguments and
#   environment).
#
# gen_site_copy SITEDIR DEST
#   DEST (absent) = a copy of the site source SITEDIR without what no build reads: macOS's ._* and .DS_Store files and
#   tower-config edit's FILE.tower-config.tmp (a write cut by a power loss leaves it), at any depth. The one filter of
#   gen_build, gen_site_same and tower-config (status, diff, edit). rc 0; 1 the copy failed: cp's
#   lines, which name a file no read got whole, then the way out (lib.sh's stick_fat_said), on stderr.
#
# gen_site_lost SITEDIR
#   The refusal of gen_build and tower-config edit, a line on stdout, rc 0, when a FILE.tower-config.tmp that is not
#   empty lies beside a FILE that is, or that cannot be read: FILE as a cut left it on freed clusters (an edit's rename,
#   before R202), or as fsck.vfat -a then emptied it, and the .tmp maybe its only text, which no build may leave out and
#   no edit prune. rc 1 none, nothing printed.
#
# gen_cut_install
#   The refusal of tower-config edit, a line on stdout, rc 0, while the stick holds a cut install's leftover, a *.tmp of
#   toweros/ or gen/: its names may be on clusters the FAT has as free (a base's copy is not stick_ordered, lib.sh), the
#   first a write is given, and the prune of it would then free them under the file written. gen_install prunes before it
#   writes; nothing else may take clusters while one is there. rc 1 none, nothing printed.
#
# gen_site_same SITEDIR
#   rc 0 when SITEDIR (gen_site_copy's copy of it) holds what the live root's $TW_ETC/toweros/site/ holds (the source
#   the live generation was built from: a kept switch's, not the booted one's): the same paths, the same bytes; 1 when
#   it differs; 2 when the live root has no source to compare (or a copy failed). Scratch under TW_SCRATCH, removed on
#   every exit.
#
# gen_site_note SITEDIR GENID
#   The notice of tower-update and tower-config boot: when gen_site_same SITEDIR is 1, one line on stdout, "note:
#   site/ differs from what LIVE was built from: GENID carries the difference (tower-config diff shows it)", LIVE the
#   live generation, whose source gen_site_same compares: the running root's TOWEROS_ID ($TW_ETC/toweros-manifest; a
#   kept switch's, not the booted one; "the live generation" when it does not read as an id). After a fallback, site/
#   still holds the change the failed trial was built from. Else nothing (2, no source to compare, included). rc 0.
#
# gen_no_pool COMMAND
#   The refusal of tower-update and tower-config boot, and tower-config's note of a kept switch: a line on stdout, rc 0,
#   when bless is certain to fail the trial: no pool nvme is imported (its L1), or one whose datasets can be listed
#   lacks nvme/sys/log (its L2 wants the state datasets mounted; this is the last of the base's, in the order tower-init
#   makes them, so one cut short lacks it). The line says the order that ends in a blessed boot: tower-init, or on a
#   machine set up before the import, or the missing datasets by hand (tower-init refuses a pool that exists); then
#   COMMAND, whose gen_datasets makes the ones the new generation adds; then the reboot. rc 1, nothing printed, when the
#   pool has them, and when it is there but cannot be asked (suspended): the next boot may import it whole.
#
# gen_datasets GENDIR
#   A new module's state dataset exists before the generation's first boot (R174, design §3.12a). For each "DATASET MOUNTPOINT"
#   line of usr/share/toweros/state-mounts in GENDIR/layer.cpio.zst (none in the layer: nothing to do) whose DATASET
#   `zfs list` does not show: `zfs create DATASET`, said and logged, as tower-init makes the base's (under nvme/sys,
#   mountpoint=legacy, which they inherit); tower-state mounts it at the next boot. Without nvme/sys (no pools yet) it
#   does nothing: tower-init makes them. Scratch under TW_SCRATCH (/var/tmp/toweros), removed on every exit.
#   rc 0 done; 2 refused (usage, a missing or unreadable layer), nothing created; 1 a zfs create failed (those made
#   before it stay).

_gen_say() { printf 'gen: %s\n' "$*"; tw_log "${TW_TAG:-gen}" "$*"; }
_gen_refuse() { printf 'gen: %s\n' "$*" >&2; tw_log "${TW_TAG:-gen}" "refused: $*"; exit 2; }
# (rw: gen_install's, once it made the stick writable; a write that failed as the kernel made it read-only says so)
_gen_fail() {
	[ -z "${rw:-}" ] || set -- "$*$(stick_gone_said)"
	printf 'gen: %s\n' "$*" >&2
	tw_log "${TW_TAG:-gen}" "failed: $*"
	exit 1
}

# _gen_in X WORD…: X is one of the WORDs
_gen_in() {
	_gi_x=$1
	shift
	for _gi_w; do [ "$_gi_x" = "$_gi_w" ] && return 0; done
	return 1
}

# _gen_listed DIR NAMES: DIR/SHA256SUMS lists exactly NAMES (sorted, one bare name a line), and each is a file
_gen_listed() (
	l=$(sed 's/^[0-9a-f]\{64\}  \([A-Za-z0-9._-]*\)$/\1/' "$1/SHA256SUMS" 2> /dev/null | LC_ALL=C sort | tr '\n' ' ')
	[ "$l" = "$2 " ] || return 1
	for f in $2; do [ -f "$1/$f" ] || return 1; done
)

# The delete set is never held in a word-split string: a vfat name may carry spaces or [ ], and a split word is a
# path relative to the cwd. Each pass walks the stick again and hands every path to CMD quoted; it visits every item
# even after a failure and returns 1 if CMD failed on any (a failed prune is fatal). They read gen_install's $all,
# $keep, $gens and $bases (ids: no blank, no glob character).
# gen_twins: the stick's twins (lib.sh's entry_twins, dir_twins; a pair that could not be compared counts, said by
# twin_said -u; of the id bless marked, a trial it did not bless, a counter-less twin is the name to empty, and the
# next install's prune of that id said), each said by twin_said, a line each. rc 0 none (nothing printed); 1 some.
# gen_install's step 3 refuses on them, and tower-config switch's step 1, whose confirm is a gen_install --switch: both
# through gen_twins_said
gen_twins() (
	t=$({
		entry_twins | while read -r a b u; do twin_said ${u:+-u} "loader/entries/$a" "loader/entries/$b"; echo; done
		dir_twins | while read -r a b u; do twin_said ${u:+-u} "$a" "$b"; echo; done
	})
	[ -n "$t" ] || return 0
	printf '%s\n' "$t"
	return 1
)

# gen_twins_said PREFIX: gen_twins, and its lines said as the refusal, a line each, "PREFIX: a twin on the stick,
# nothing written: <twin>" on stderr and "refused: a twin on the stick, nothing written: <twin>" in the kernel log (tag
# ${TW_TAG:-gen}): each a record of its own, whole (one twin is up to 1008 bytes so for ids of a 3-digit N, lib.sh's
# twin_said; /dev/kmsg takes at most 1024 a write, and drops a longer record whole). rc 0 none (nothing said); 1 said,
# and the caller exits 2
gen_twins_said() (
	_gt_t=$(gen_twins) && return 0
	printf '%s\n' "$_gt_t" | while IFS= read -r _gt_l; do
		printf '%s: a twin on the stick, nothing written: %s\n' "$1" "$_gt_l" >&2
		tw_log "${TW_TAG:-gen}" "refused: a twin on the stick, nothing written: $_gt_l"
	done
	return 1
)

# _gen_each_entry CMD…: CMD PATH for every versioned entry outside the keep set, and every *.conf.tmp (step 3 refused a
# twin, which an rm would free under its entry)
_gen_each_entry() {
	_ge_rc=0
	for _ge_f in $all; do
		entry_parse "$_ge_f"
		# shellcheck disable=SC2086
		_gen_in "$E_ID" $keep || "$@" "$E/$_ge_f" || _ge_rc=1
	done
	for _ge_f in "$E"/*.conf.tmp; do
		[ -e "$_ge_f" ] || continue
		"$@" "$_ge_f" || _ge_rc=1
	done
	return $_ge_rc
}
# _gen_each_dir CMD…: CMD PATH for every item of gen/ and of toweros/ the keep set does not name (step 3 refused a
# twin)
_gen_each_dir() {
	_gd_rc=0
	for _gd_f in "$G"/* "$G"/.[!.]*; do
		[ -e "$_gd_f" ] || continue
		# shellcheck disable=SC2086
		_gen_in "${_gd_f##*/}" $gens || "$@" "$_gd_f" || _gd_rc=1
	done
	for _gd_f in "$V"/* "$V"/.[!.]*; do
		[ -e "$_gd_f" ] || continue
		# shellcheck disable=SC2086
		_gen_in "${_gd_f##*/}" $bases || "$@" "$_gd_f" || _gd_rc=1
	done
	return $_gd_rc
}

# _gen_copy ORDERED SRC DST HASH NAME…: SRC's NAMEs and its SHA256SUMS into DST.tmp (one cp, run through lib.sh's
# stick_ordered when ORDERED is that word: a layer's, a few small files; '' for a base's), synced, cold-verified, held to
# HASH (SRC's SHA256SUMS when gen_install read it), and renamed to DST. A failure removes DST.tmp and ends the run.
_gen_copy() {
	_gc_o=$1 _gc_s=$2 _gc_d=$3 _gc_h=$4
	shift 4
	_gc_n=$#
	for _gc_f in "$@" SHA256SUMS; do set -- "$@" "$_gc_s/$_gc_f"; done
	shift "$_gc_n"
	stick_ordered mkdir -p "$_gc_d.tmp" || _gen_fail "cannot create $_gc_d.tmp"
	if ! $_gc_o cp "$@" "$_gc_d.tmp/"; then
		stick_ordered rm -rf "$_gc_d.tmp"
		stick_sync
		_gen_fail "copy to $_gc_d.tmp failed"
	fi
	stick_sync
	if ! cold_verify "$_gc_d.tmp"; then
		stick_ordered rm -rf "$_gc_d.tmp"
		stick_sync
		_gen_fail "the copy of $_gc_s did not verify on the stick"
	fi
	if [ "$(sha256sum < "$_gc_d.tmp/SHA256SUMS" | cut -d' ' -f1)" != "$_gc_h" ]; then
		stick_ordered rm -rf "$_gc_d.tmp"
		stick_sync
		_gen_fail "the source changed during the write: $_gc_s (run again once it is complete)"
	fi
	mv "$_gc_d.tmp" "$_gc_d" || _gen_fail "cannot rename $_gc_d.tmp"
	stick_sync
	# the target is the verified copy, not a dir the rename landed inside of
	[ "$(sha256sum < "$_gc_d/SHA256SUMS" 2> /dev/null | cut -d' ' -f1)" = "$_gc_h" ] && [ ! -e "$_gc_d/${_gc_d##*/}.tmp" ] ||
		_gen_fail "the rename of $_gc_d.tmp did not produce $_gc_d: no entry written"
}

# _gen_undo: removes what this run copied, gen/GENID and toweros/<base> if it copied that, then syncs
_gen_undo() {
	stick_ordered rm -rf "${G:?}/$id"
	[ -z "$copy_base" ] || stick_ordered rm -rf "${V:?}/$base"
	stick_sync
}

# The stick is remounted ro on every exit once this run made it rw. busybox ash runs an EXIT-only trap on neither HUP
# nor TERM, but it does run the EXIT trap when a signal trap exits [E41]. Once the run is ending, nothing cuts its
# cleanup: a second signal (an impatient second key) would run its trap's exit inside this one and skip the remount;
# ignored, it reaches neither this shell nor the sync and mount, which inherit the ignore, and the first one's code
# stays the run's
_gen_cleanup() {
	tw_sig_ignore
	if [ -n "$rw" ]; then stick_sync; stick_ro; fi
}

gen_install() (
	set +f
	usage='usage: gen_install [--replace] [--supersede] [--switch] [--sums HASH] BASESRC GENSRC GENID'
	replace='' supersede='' switch='' sums=''
	if [ "${1:-}" = --replace ]; then
		replace=1
		shift
	fi
	if [ "${1:-}" = --supersede ]; then
		supersede=1
		shift
	fi
	if [ "${1:-}" = --switch ]; then
		switch=1
		shift
	fi
	if [ "${1:-}" = --sums ]; then
		[ $# -ge 2 ] || _gen_refuse "$usage"
		sums=$2
		shift 2
		case $sums in *[!0-9a-f]*) _gen_refuse "--sums: '$sums' is not a sha256" ;; esac
		[ ${#sums} -eq 64 ] || _gen_refuse "--sums: '$sums' is not a sha256"
	fi
	[ $# -eq 3 ] || _gen_refuse "$usage"
	bsrc=${1%/} gsrc=${2%/} id=$3
	S=$TW_STICK
	E=$S/loader/entries V=$S/toweros G=$S/gen
	rw='' copy_base=''
	trap _gen_cleanup EXIT
	tw_sig_exits
	# Without a tty a dropped ssh session sends no HUP: the first write to the dead stdout raises SIGPIPE, which ash
	# dies of without running the EXIT trap. Ignored, the write just fails and the run finishes (each line is logged).
	trap '' PIPE

	# 1: one stick writer at a time (lib.sh's tw_stick_fd)
	mkdir -p "$TW_RUN/toweros"
	tw_stick_fd || _gen_refuse "another stick writer is running (cannot open the lock)"
	flock -n 9 || _gen_refuse "another stick writer is running"
	# ...and none while a live switch is pending (switch.sh's state dir) but its confirm's own write
	sw=$(tw_switch_dir)
	if [ -z "$switch" ]; then
		! w=$(gen_switch_pending) || _gen_refuse "$w"
	else
		[ -d "$sw" ] || _gen_refuse "--switch: no switch is pending"
		swid=$(tw_switch_get id)
		[ "$swid" = "$id" ] || _gen_refuse "--switch: the pending switch is ${swid:-unreadable}, not $id"
		[ "$(tw_switch_state "$sw")" = applied ] || _gen_refuse "--switch: the switch to $id did not apply"
	fi

	# 2: the sources and the options. The hashes are taken before the options are read: the copies are held to them,
	# and the options are read again from the copies (step 7).
	_tw_is_id "$id" && [ "$id" != toweros-00000000.0 ] || _gen_refuse "bad generation id: '$id'"
	base=${bsrc##*/}
	_tw_is_id "$base" && [ "$(manifest_get TOWEROS_ID "$bsrc/manifest")" = "$base" ] ||
		_gen_refuse "mis-named base: $bsrc/manifest does not say ${base:-an id}"
	[ ! -e "$bsrc/NOT-MIRRORED" ] &&
		_gen_listed "$bsrc" 'cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz' ||
		_gen_refuse "incomplete or corrupt base: $bsrc"
	_gen_listed "$gsrc" 'base layer.cpio.zst layer.manifest' || _gen_refuse "incomplete or corrupt generation: $gsrc"
	printf '%s\n' "$base" | cmp -s - "$gsrc/base" ||
		_gen_refuse "$gsrc/base does not hold $base: the layer was built on another base"
	hb=$(sha256sum < "$bsrc/SHA256SUMS" | cut -d' ' -f1)
	# --sums: the bytes the caller checked, held here under the lock, before anything is written (a re-push since)
	[ -z "$sums" ] || [ "$hb" = "$sums" ] ||
		_gen_refuse "the source changed since it was checked (--sums): $bsrc (run again once it is complete)"
	hg=$(sha256sum < "$gsrc/SHA256SUMS" | cut -d' ' -f1)
	opts=$(entry_opts "$bsrc" "$gsrc") || _gen_refuse "$opts"

	# 3: the stick is mounted, no *.tmp is a twin, no trial is pending, GENID is new and sorts first (R24)
	mountpoint -q "$S" || _gen_refuse "the stick is not mounted at $S"
	all=$(entries_list) || _gen_refuse "the stick is not mounted at $S (no loader/entries)"
	# a twin may be a second name for an entry's or a dir's clusters: step 6's rm of it would free them under the name
	# kept (twice, once that is pruned too), and an rm -rf takes a dir's files first
	gen_twins_said gen || exit 2
	# --replace: an untried trial (never booted: no -M) on this base goes with the prune; --supersede: one on an older
	# base, kept in sup to be said before the prune (the first such: no writer leaves two trials)
	f=$(gen_trial_pending ${supersede:+--below "$base"} ${replace:+"$base"}) && _gen_refuse "a trial is pending: $f"
	sup=''
	if [ -n "$supersede" ] && sup=$(gen_trial_pending ${replace:+"$base"}); then
		entry_parse "$sup"
		sup="$sup (base $(gen_base "$E_ID"))"
	fi
	[ -z "$(entry_files "$id")" ] || _gen_refuse "already installed: $(entry_files "$id" | tr '\n' ' ')"
	for f in $all; do
		entry_parse "$f"
		[ "$(id_cmp "$id" "$E_ID")" = '>' ] || _gen_refuse "$id sorts below $E_ID: sd-boot would never boot it"
	done

	# 4: the keep set (R25: LoaderEntrySelected is <id>.conf; booted_id strips it), each kept dir sound before anything
	# is written (R24)
	run=$(booted_id) || _gen_refuse "the running entry is not blessed (no running id)"
	[ -f "$E/$run.conf" ] || _gen_refuse "the running entry is not blessed: no $run.conf"
	older=$(blessed_older_than "$run")
	keep="$run $older" gens='' bases=''
	# a trial bless did not bless (its mark), kept as blessed: a counter-less twin of it was kept (or chosen in the menu)
	# shellcheck disable=SC2086
	if ft=$(tw_failed_trial) && _gen_in "$ft" $keep; then
		_gen_refuse "$ft is a trial bless did not bless (its mark TowerOSFailedTrial), and this install would keep it as blessed: boot another entry (sd-boot's menu) and install again, which prunes it; or, to keep $ft all the same, clear the mark by hand: chattr -i $(_tw_efivar TowerOSFailedTrial "$TW_GUID_TW"), then rm it"
	fi
	for k in $keep; do
		[ "$(entry_files "$k" | grep -c .)" -eq 1 ] || _gen_refuse "duplicate entries for $k: run tower-stick-check"
		# both are blessed: $k.conf. A generation's entry names its layer; any other is a plain version, its own base.
		if grep -qxF "initrd /gen/$k/layer.cpio.zst" "$E/$k.conf"; then
			gens="$gens $k"
			b=$(gen_base "$k")
		else
			b=$k
		fi
		_tw_is_id "$b" && grep -qxF "linux /toweros/$b/vmlinuz" "$E/$k.conf" ||
			_gen_refuse "$k.conf does not boot toweros/$b, the base of its generation: run tower-stick-check"
		# shellcheck disable=SC2086
		_gen_in "$b" $bases || bases="$bases $b"
	done
	# the source is the stick's own copy (tower-config boot --base): it is kept, never pruned under the copy. (busybox
	# ash's test has -ef.)
	# shellcheck disable=SC2086,SC3013
	if [ "$bsrc" -ef "$V/$base" ] && ! _gen_in "$base" $bases; then bases="$bases $base"; fi
	for k in $gens; do cold_verify "$G/$k" || _gen_refuse "kept generation $k is corrupt on the stick"; done
	for b in $bases; do cold_verify "$V/$b" || _gen_refuse "kept base $b is corrupt on the stick"; done
	# shellcheck disable=SC2086
	if _gen_in "$base" $bases; then
		cmp -s "$bsrc/SHA256SUMS" "$V/$base/SHA256SUMS" ||
			_gen_refuse "the stick's toweros/$base holds other bytes than $bsrc"
	else
		copy_base=1
	fi

	# 5: room for the copies
	free=$(df -Pk "$S" | awk 'NR == 2 { print $4 }')
	case $free in '' | *[!0-9]*) _gen_refuse "not enough space on the stick (df gave '$free')" ;; esac
	need=$({ du -sk "$gsrc"; [ -z "$copy_base" ] || du -sk "$bsrc"; } | awk '{ s += $1 } END { print s + 0 }')
	gain=$({ _gen_each_entry du -sk; _gen_each_dir du -sk; } | awk '{ s += $1 } END { print s + 0 }')
	[ $((free + gain)) -ge $((need + 16384)) ] ||
		_gen_refuse "not enough space on the stick: ${free} KiB free + ${gain} KiB pruned < ${need} KiB + 16 MiB"

	# 6: the prune, entries first (an entry without its dirs is dropped by sd-boot; a dir without an entry is inert).
	# The delete set is said and logged first (relative to the stick), so the log shows what went even if a later
	# step fails. A failed delete ends the run: a surviving +0-* entry or an unprunable leftover must never stay
	# silently, and `mv X.tmp X` onto a surviving dir would move the copy INTO it, under the old bytes.
	del=$({ _gen_each_entry echo; _gen_each_dir echo; } | sed "s|^$S/||" | tr '\n' ' ')
	[ -z "$sup" ] || _gen_say "superseding the untried trial $sup"
	[ -z "$del" ] || _gen_say "pruning from the stick: $del"
	rw=1
	stick_rw || _gen_refuse "cannot remount $S rw"
	stick_ordered _gen_each_entry rm -f || { stick_sync; _gen_fail "could not prune the old entries in $E: nothing copied"; }
	stick_sync
	stick_ordered _gen_each_dir rm -rf || { stick_sync; _gen_fail "could not prune the old generations and bases: nothing copied"; }
	stick_sync
	for p in "$G/$id" ${copy_base:+"$V/$base"}; do
		[ ! -e "$p" ] && [ ! -e "$p.tmp" ] || _gen_fail "could not prune: $p still exists after the prune"
	done

	# 7: the copies, the base first (an entry-less base is inert; a layer without its base is not)
	stick_ordered mkdir -p "$G" || _gen_fail "cannot create $G"
	[ -z "$copy_base" ] ||
		_gen_copy '' "$bsrc" "$V/$base" "$hb" cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz
	_gen_copy stick_ordered "$gsrc" "$G/$id" "$hg" base layer.cpio.zst layer.manifest
	# the entry's options are the stick's: read again from the copies, they are the words checked in step 2
	[ "$(entry_opts "$V/$base" "$G/$id")" = "$opts" ] || {
		_gen_undo
		_gen_fail "the source changed during the write: $bsrc/cmdline or $gsrc/layer.manifest; $id removed"
	}

	# 8: the kept dirs too, after the write
	for k in $gens; do
		cold_verify "$G/$k" || {
			_gen_undo
			_gen_fail "fallback generation $k damaged during the write; $id removed, no entry written"
		}
	done
	for b in $bases; do
		cold_verify "$V/$b" || {
			_gen_undo
			_gen_fail "fallback base $b damaged during the write; $id removed, no entry written"
		}
	done

	# 9 (before 10): menu-key pins and a persisted timeout would outvote the new entry (R24). Cleared before the +3
	# entry exists, so no interruption can leave a +3 entry that a surviving pin outvotes. A pin that cannot be cleared
	# ends the run: sd-boot would boot the pinned fallback instead of the trial, and the +3 entry would block every
	# later run. gen/GENID stays entry-less; the next run prunes it.
	for v in LoaderEntryDefault LoaderEntryPreferred LoaderConfigTimeout; do
		val=$(efivar_get "$v") || continue
		efivar_del "$v" || _gen_fail "could not clear $v ($val): no entry written"
		_gen_say "cleared $v ($val)"
	done
	# ...and bless's mark of a trial it did not bless: step 4 refused it kept, so step 6 pruned it
	if val=$(efivar_get TowerOSFailedTrial "$TW_GUID_TW"); then
		if efivar_del TowerOSFailedTrial "$TW_GUID_TW"; then
			_gen_say "cleared TowerOSFailedTrial ($val)"
		else
			_gen_say "could not clear TowerOSFailedTrial ($val): it names an id no longer on the stick"
		fi
	fi
	# ...and the new trial's id, lib.sh's tw_new_trial (R184): early and the backstop bound its failures before the
	# stick, on which sd-boot counts nothing should it fail to rename it; bless deletes it once it blesses the id
	efivar_set TowerOSNewTrial "$id" "$TW_GUID_TW" ||
		_gen_say "could not mark $id in TowerOSNewTrial: should it fail before its stick is read, it is retried as before"

	# 10: the entry, through a .conf.tmp that sd-boot never matches. From the rename on no signal ends the run: one
	# that wrote its entry finishes and says so, rc 0 (a confirm's caller would else say "not kept" of a trial the
	# stick holds)
	stick_ordered entry_conf "$id" "$opts" "$base" > "$E/$id.conf.tmp" || _gen_fail "cannot write $E/$id.conf.tmp"
	stick_sync
	tw_sig_ignore
	mv "$E/$id.conf.tmp" "$E/$id+3.conf" || _gen_fail "cannot rename $id.conf.tmp"
	stick_sync
	_gen_say "wrote $id+3.conf (base $base)"
	exit 0
)

# shellcheck disable=SC2120 # TAIL is tower-config's
gen_switch_pending() (
	sw=$(tw_switch_dir)
	[ -d "$sw" ] || exit 1
	id=$(tw_switch_get id "$sw")
	if tw_switch_rebooting "$sw"; then
		echo "a switch is pending ($id): the host is rebooting into $(tw_switch_get from "$sw")"
		exit 0
	fi
	# a reboot is promised only while the timer runs (it may have given up, been killed, or never started)
	case $(tw_switch_state "$sw") in
	failed) echo "a failed switch is pending ($id): $(tw_switch_reboots "$(tw_switch_get from "$sw")" "$sw")" ;;
	unfinished)
		echo "an unfinished switch is pending ($id): $(tw_switch_reboots "$(tw_switch_get from "$sw")" "$sw" '')"
		;;
	*)
		if ! tw_switch_timer "$sw"; then
			echo "a switch is pending ($id): tower-config confirm keeps it; no timer: reboot to end it"
		elif [ -n "${1:-}" ]; then
			echo "a switch is pending ($id): $1"
		else
			echo "a switch is pending ($id): tower-config confirm keeps it, or the host reboots at" \
				"$(tw_switch_get at "$sw")"
		fi
		;;
	esac
)

gen_trial_pending() (
	set +f
	usage='gen: usage: gen_trial_pending [--id ID] [--below NEWBASE] [BASE]'
	only='' below=''
	if [ "${1:-}" = --id ]; then
		[ $# -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; exit 2; }
		only=$2
		shift 2
	fi
	if [ "${1:-}" = --below ]; then
		[ $# -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; exit 2; }
		below=$2
		shift 2
	fi
	[ $# -le 1 ] || { echo "$usage" >&2; exit 2; }
	ft=$(tw_failed_trial) || ft=''
	for f in $(entries_list); do
		entry_parse "$f"
		[ -n "$E_LEFT" ] && [ "$E_LEFT" -ge 1 ] || continue
		# the id bless marked: judged, and pinned off (it would never count down)
		[ "$E_ID" != "$ft" ] || continue
		# untried (no -M: bless never judged it), of ID with --id: none on BASE, nor on a base below NEWBASE
		if [ -z "$E_DONE" ] && [ "${only:-$E_ID}" = "$E_ID" ]; then
			b=$(gen_base "$E_ID")
			[ -z "${1:-}" ] || [ "$b" != "$1" ] || continue
			[ -z "$below" ] || [ "$(id_cmp "$b" "$below")" != '<' ] || continue
		fi
		echo "$f"
		exit 0
	done
	exit 1
)

gen_site_copy() {
	cp -a "$1" "$2" || {
		echo "gen: $1 not copied: on an I/O error of the stick, $(stick_fat_said)" >&2
		return 1
	}
	find "$2" -type f \( -name '._*' -o -name .DS_Store -o -name '*.tower-config.tmp' \) -exec rm -f {} + || return 1
}

gen_site_lost() (
	w=$(find "$1" -type f -name '*.tower-config.tmp' | while IFS= read -r l; do
		f=${l%.tower-config.tmp}
		[ -s "$l" ] && [ -f "$f" ] || continue
		[ ! -s "$f" ] || ! cat "$f" > /dev/null 2>&1 || continue
		echo "site/${f#"$1"/} is empty or cannot be read, and site/${l#"$1"/}, a cut write's, may hold its only text: on the pulled stick, run fsck.vfat -a until fsck.vfat -n is clean, copy the .tmp onto it if that text is whole, then remove the .tmp (a file meant to be empty needs that last step alone, which the host can do: README §7, Removing a file from site/)"
		break
	done)
	[ -n "$w" ] && echo "$w"
)

gen_cut_install() (
	for l in "$TW_STICK"/toweros/*.tmp "$TW_STICK"/gen/*.tmp; do
		[ -e "$l" ] || continue
		echo "${l#"$TW_STICK"/} is a cut install's leftover, maybe on clusters the FAT has as free, which this write could be given: run that install again, or tower-config boot, which prunes it"
		exit 0
	done
	exit 1
)

# _gen_site_sum DIR: one line per item of DIR, sorted: "d PATH" for a directory, "f SHA256 PATH" for any other. rc 1
# when DIR cannot be read.
_gen_site_sum() (
	cd "$1" || exit 1
	find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r p; do
		if [ -d "$p" ]; then echo "d $p"; else echo "f $(sha256sum < "$p" | cut -d' ' -f1) $p"; fi
	done
)

gen_site_same() (
	[ -d "$TW_ETC/toweros/site" ] || exit 2
	_gen_scratch gen-site || _gen_fail "cannot make a scratch dir under $_gs_r"
	gen_site_copy "$1" "$s/site" 2> /dev/null && gen_site_copy "$TW_ETC/toweros/site" "$s/run" 2> /dev/null || exit 2
	[ "$(_gen_site_sum "$s/site")" = "$(_gen_site_sum "$s/run")" ]
)

gen_site_note() (
	gen_site_same "$1"
	[ $? -eq 1 ] || exit 0
	l=$(manifest_get TOWEROS_ID 2> /dev/null) && _tw_is_id "$l" || l='the live generation'
	printf 'note: site/ differs from what %s was built from: %s carries the difference (tower-config diff shows it)\n' \
		"$l" "$2"
	exit 0
)

# _gen_unpack ZST DIR [NAME…]: the zstd cpio ZST unpacked into DIR (NAMEs only, when given); rc 1 when zstd or cpio
# fails (cpio's lines on stderr then). The pipe's rc is cpio's, and cpio takes an empty input for an empty archive: the
# marker DIR.unzstd, made first and removed once zstd succeeds, tells zstd's failure (it stays behind then), and one
# that cannot be made is rc 1 at once (`command`: busybox ash exits at a failed redirection of :, a special builtin).
# cpio ends at the archive's trailer: the reader then drains what follows (padding beyond a pipe's worth, say), so
# that zstd is never killed by SIGPIPE mid-write, leaving the marker for a good layer. The layers and bases built here
# pad to 512 bytes, which cpio's read has already taken: the drain is for any other archive.
_gen_unpack() {
	_gu_z=$1 _gu_d=$2
	shift 2
	command : > "$_gu_d.unzstd" || return 1
	{ zstd -dc "$_gu_z" && rm -f "$_gu_d.unzstd"; } |
		(cd "$_gu_d" && cpio -idm "$@" 2> "$_gu_d.cpio-err"; _gu_rc=$?; cat > /dev/null; exit "$_gu_rc") ||
		{ cat "$_gu_d.cpio-err" >&2; return 1; }
	[ ! -e "$_gu_d.unzstd" ]
}

# _gen_scratch NAME: s = a new dir under TW_SCRATCH, removed on every exit of the calling subshell (a signal trap's
# exit runs the EXIT trap [E41]): HUP, INT, QUIT (a Ctrl-\, whose default a subshell would else take, dying with the
# dir left in RAM) and TERM end it with 129, 130, 131 or 143, and a second one while the dir is removed is ignored, by
# the rm too (as in _gen_cleanup). rc 1 when it cannot be made; the caller says so, _gs_r the dir it tried (gen.sh's
# callers fail; switch.sh's sw_hand_edits cannot check)
_gen_scratch() {
	_gs_r=${TW_SCRATCH:-/var/tmp/toweros}
	s=''
	trap 'tw_sig_ignore; [ -z "$s" ] || rm -rf "$s"' EXIT
	tw_sig_exits
	mkdir -p "$_gs_r" && s=$(mktemp -d "$_gs_r/$1.XXXXXX")
}

# _gen_arc: "GIVES SIZE", in KiB: what the ZFS cache (the ARC, which MemAvailable leaves out) gives back when memory is
# short, and its size. GIVES is its size over c_min, the least it shrinks to, and never more than its lists can evict
# now (dirty and used buffers are on none). "0 0" when its kstat does not read
_gen_arc() {
	awk '$1 == "size" { z = $3 } $1 == "c_min" { m = $3 } $1 ~ /^m[rf]u_evictable_/ { e += $3 }
		END { g = z - m; if (e < g) g = e; if (g < 0) g = 0; printf "%.0f %.0f\n", g / 1024, z / 1024 }' \
		"$TW_PROC/spl/kstat/zfs/arcstats" 2> /dev/null || echo 0 0
}

gen_build() (
	# as in gen_install, a write to a dead stdout (a dropped session without a tty) must not end the run, here before
	# the scratch is removed. layer-build inherits the ignored PIPE, as it would from tower-update, which ignores it too.
	trap '' PIPE
	chk=''
	[ "${1:-}" != --check ] || { chk=1; shift; }
	[ $# -eq 4 ] || _gen_refuse "usage: gen_build [--check] BASEDIR SITEDIR GENID OUTDIR"
	b=${1%/} site=${2%/} id=$3 out=${4%/}
	_tw_is_id "$id" && [ "$id" != toweros-00000000.0 ] || _gen_refuse "bad generation id: '$id'"
	base=$(manifest_get TOWEROS_ID "$b/manifest") && _tw_is_id "$base" || _gen_refuse "$b/manifest has no TOWEROS_ID"
	epoch=$(manifest_get TOWEROS_EPOCH "$b/manifest") ||
		_gen_refuse "$b/manifest has no TOWEROS_EPOCH: a base built before generations cannot build one"
	case $epoch in '' | *[!0-9]*) _gen_refuse "$b/manifest: TOWEROS_EPOCH '$epoch' is not a number of seconds" ;; esac
	[ -f "$b/rootfs.cpio.zst" ] || _gen_refuse "no $b/rootfs.cpio.zst"
	# the site as an editor on another system leaves it: CRLF in a file the build parses is refused (lib.sh's
	# site_crlf, the build box's preflight's too); the junk is left out of the copy (gen_site_copy)
	[ -f "$site/system.conf" ] || _gen_refuse "no $site/system.conf"
	! w=$(gen_site_lost "$site") || _gen_refuse "$w"
	crlf=$(site_crlf "$site" site) || _gen_refuse "$(printf '%s\n' "$crlf" | head -n 1)"
	l=$(find "$site" -type l | sed -n 1p)
	[ -z "$l" ] || _gen_refuse "a link in the site source: $l (a site holds files and directories only)"
	[ ! -e "$out" ] || { [ -d "$out" ] && [ -z "$(ls -A "$out")" ]; } || _gen_refuse "$out is not an empty directory"
	min=${TW_GEN_MIN_MEM_KB:-1048576}
	mem=$(awk '$1 == "MemAvailable:" { print $2; exit }' "$TW_PROC/meminfo" 2> /dev/null)
	case $mem in '' | *[!0-9]*) _gen_refuse "cannot read MemAvailable in $TW_PROC/meminfo" ;; esac
	arc=$(_gen_arc)
	arcz=${arc#* } arc=${arc% *} now=$((min / 8))
	w="$mem KiB available"
	[ "$arc" -eq 0 ] || w="$w and $arc KiB the ZFS cache can give back"
	[ $((mem + arc)) -ge "$min" ] || _gen_refuse "not enough memory for a layer build: $w, $min KiB needed"
	# the cache lowered to where MemAvailable is half of min: above its own floor, as arc is min less mem or more. ZFS
	# takes the number at once, but shrinks the cache only when a pool next asks it for memory: hence the zpool sync
	[ "$mem" -ge "$now" ] ||
		_gen_refuse "not enough memory for a layer build: $mem KiB available, $now KiB needed before the ZFS cache gives back any of its $arc KiB: lower the cache (echo $(((arcz + mem - min / 2) * 1024)) > /sys/module/zfs/parameters/zfs_arc_max; zpool sync nvme) and try again; [zfs] arc-max in system.conf keeps it lower at every boot"

	_gen_scratch gen-build || _gen_fail "cannot make a scratch dir under $_gs_r"
	r=$s/root
	mkdir "$r" || _gen_fail "cannot make $r"
	gen_site_copy "$site" "$s/site" || _gen_fail "cannot copy $site without its junk"
	_gen_unpack "$b/rootfs.cpio.zst" "$r" || _gen_fail "cannot unpack $b/rootfs.cpio.zst"

	# R194: a base that is not the running one (lib.sh's gen_base of booted_id; with no id to read, any base is another)
	# checks the host first with its own preflight, run on this root with the running base's sh as layer-build is: its
	# FAIL lines refuse, its WARN lines are said. A build on the running base (tower-config's) runs none: the host runs
	# that base already
	if [ -f "$r/usr/libexec/toweros/preflight" ] && { ! rb=$(booted_id) || [ "$(gen_base "$rb")" != "$base" ]; }; then
		pf=$(sh "$r/usr/libexec/toweros/preflight" --root "$r" < /dev/null)
		rc=$?
		case $rc in 0 | 2) ;; *) _gen_fail "the base's preflight failed (rc $rc)" ;; esac
		printf '%s\n' "$pf" | while IFS= read -r l; do
			case $l in
			'') ;;
			'preflight: FAIL '*) printf 'gen: %s\n' "$l" >&2; tw_log "${TW_TAG:-gen}" "$l" ;;
			*) _gen_say "$l" ;;
			esac
		done
		# refused as _gen_refuse refuses, but rc 3: its callers tell it from a site's refusal by the code
		[ "$rc" = 0 ] || {
			m="the base's preflight refused this host ($base): fix what its FAIL lines say, then try again"
			printf 'gen: %s\n' "$m" >&2
			tw_log "${TW_TAG:-gen}" "refused: $m"
			exit 3
		}
	fi

	if [ -n "${TW_GEN_LAYER_BUILD:-}" ]; then
		set -- "$TW_GEN_LAYER_BUILD"
	else
		[ -f "$r/usr/libexec/toweros/layer-build" ] || _gen_refuse "base $base has no layer-build: it cannot build one"
		set -- sh "$r/usr/libexec/toweros/layer-build"
	fi
	TW_LIBDIR=$r/usr/lib/toweros TW_SHARE=$r/usr/share/toweros TW_SYSCONF_AWK=$r/usr/lib/toweros/sysconf.awk \
		TW_SCRATCH=$s "$@" --base-root "$r" --site "$s/site" --out "$out" --epoch "$epoch" --id "$id"
	rc=$?
	case $rc in
	0) ;;
	# its lines said why; the log keeps that it refused
	2) tw_log "${TW_TAG:-gen}" "refused: layer-build refused $site on $base (its lines on stderr)"; exit 2 ;;
	*) _gen_fail "layer-build failed (rc $rc)" ;;
	esac
	[ -s "$out/layer.cpio.zst" ] && [ -s "$out/layer.manifest" ] ||
		_gen_fail "layer-build left no layer.cpio.zst or layer.manifest in $out"
	printf '%s\n' "$base" > "$out/base" && (cd "$out" && sha256sum base layer.cpio.zst layer.manifest > SHA256SUMS) ||
		_gen_fail "cannot write $out/base and $out/SHA256SUMS"
	if [ -n "$chk" ]; then
		_gen_say "check build on $base: the layer builds (no generation is made)"
	else
		_gen_say "built the layer of $id on $base into $out"
	fi
	# R3's size warnings, as the build box gives them (check.sh class 14)
	bb=$(zstd -dc "$b/rootfs.cpio.zst" | wc -c) lb=$(zstd -dc "$out/layer.cpio.zst" | wc -c) lz=$(wc -c < "$out/layer.cpio.zst")
	layer_sizes "$bb" "$lb" "$lz" | while IFS= read -r w; do _gen_say "WARN $w"; done
	exit 0
)

gen_no_pool() (
	# the dataset before the pool: a pool suspended between the two is one that cannot be asked
	! tw_zfs_has nvme/sys/log || exit 1
	if tw_zfs_has nvme; then
		echo "the nvme pool lacks nvme/sys/log, and bless fails any trial without its state datasets: make the" \
			"missing ones (zfs create -o mountpoint=legacy nvme/sys, then zfs create for each in" \
			"/usr/share/toweros/state-mounts), then $1, then reboot"
	else
		! zpool list -H -o name nvme < /dev/null > /dev/null 2>&1 || exit 1
		echo "the nvme pool is not imported, and bless fails any trial without it: run tower-init (on a machine set up" \
			"before: zpool import -N nvme), then $1, then reboot; if neither sees the disks, check [passthrough] ids:" \
			"correcting them takes a new stick (README §4)"
	fi
)

gen_datasets() (
	[ $# -eq 1 ] || _gen_refuse "usage: gen_datasets GENDIR"
	g=${1%/}
	[ -f "$g/layer.cpio.zst" ] || _gen_refuse "no $g/layer.cpio.zst"
	tw_zfs_has nvme/sys || exit 0
	_gen_scratch gen-datasets || _gen_fail "cannot make a scratch dir under $_gs_r"
	mkdir "$s/l" || _gen_fail "cannot make $s/l"
	_gen_unpack "$g/layer.cpio.zst" "$s/l" usr/share/toweros/state-mounts ||
		_gen_refuse "cannot unpack $g/layer.cpio.zst"
	f=$s/l/usr/share/toweros/state-mounts
	[ -e "$f" ] || [ -L "$f" ] || exit 0
	[ -f "$f" ] && [ ! -L "$f" ] || _gen_refuse "the layer's usr/share/toweros/state-mounts is not a file"
	# tower-state's reading of the file
	while read -r ds mp _; do
		case $ds in '' | \#*) continue ;; esac
		tw_zfs_has "$ds" && continue
		zfs create "$ds" < /dev/null || _gen_fail "zfs create $ds failed"
		_gen_say "created $ds (state for $mp, mounted from the next boot)"
	done < "$f"
	exit 0
)
