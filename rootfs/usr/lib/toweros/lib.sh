# shellcheck shell=sh
# /usr/lib/toweros/lib.sh: shared runtime helpers (design §3.1). Sourced by every towerOS runtime script:
#   . "${TW_LIB:-/usr/lib/toweros/lib.sh}"
# busybox ash. No `local`: most helpers that need scratch variables run in a subshell `f() ( … )`, so they never
# clobber the caller's variables. Only these set variables in the caller: entry_parse (E_ID, E_LEFT, E_DONE, and its
# scratch _tw_b, _tw_i, _tw_c, _tw_l, _tw_d), proc_stat (PS_PID, PS_STATE, PS_START; _ps_l, _ps_p, _ps_s),
# tw_switch_timer, tw_switch_rebooting and tw_switch_reboots (_st_p, _st_s, _st_l, and proc_stat's), tw_int (_tw_n,
# its value), tw_uptime (_tw_u, and tw_int's) and tw_switch_deadline (_tw_x, and tw_int's), tw_try (TW_ERR; _tw_f,
# _tw_x), and tw_log (_tw_t), gen_base (_tw_gb) and tw_hard_reboot (_tw_r) their scratch: names of their own, which no
# caller uses.
# Every filesystem root comes from a TW_* variable (default: the real path) and every command from PATH, so
# the unit tests (tests/lib.test.sh) point both at fixtures and stubs.
# Functions log through tw_log with tag ${TW_TAG:-lib}; a caller sets TW_TAG to its own name.

: "${TW_EFIVARS:=/sys/firmware/efi/efivars}" "${TW_SYS:=/sys}" "${TW_PROC:=/proc}" "${TW_RUN:=/run}"
: "${TW_DEV:=/dev}" "${TW_ETC:=/etc}" "${TW_STICK:=/media/stick}" "${TW_VARLOG:=/var/log}"
: "${TW_KMSG:=/dev/kmsg}" "${TW_MODULES:=/lib/modules}" "${TW_MODLOOP:=/.modloop}"
: "${TW_HDDSRC:=/mnt/hdd/backups/toweros}" "${TW_GUID:=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f}"
# towerOS's own efivars (never under sd-boot's GUID): TowerOSHardReboot, the reason of the last tw_hard_reboot (R129);
# TowerOSFailedTrial, the id of a trial bless did not bless whose rename a twin refused (tw_failed_trial);
# TowerOSNewTrial, the id of the trial gen_install wrote last, until bless blesses it (tw_new_trial); TowerOSEarlyFails,
# a trial's early failures in a row before the stick is read, and an unrenamed trial's boots in a row without a
# verdict (tw_early_count); TowerOSBlessVerdict, bless's verdict on a trial it marked bad with L1 or L2 failing;
# TowerOSCleanStop, a maintenance boot's clean stop (tower-state's). toweros-early reads and deletes the last three of
# the first boot after them, into /run/toweros/last-reboot (R190)
: "${TW_GUID_TW:=8c3a1f2e-5b7d-4e19-9a6c-0d2f4b6e8a1c}"
: "${TW_SYSRQ_GUARD_S:=30}"
# TW_EARLY_FAILS: how many early failures in a row before the stick is read (toweros-early's, and the backstop's early
# guard) a trial gets, the one sd-boot says it counts or else the one gen_install marked (TowerOSNewTrial) when it is
# the Selected entry, before the next entry of LoaderEntries boots once instead (R184, R201). Without the stick neither
# can tell an unrenamed trial, on which sd-boot counts nothing (R128), from any other boot, nor a rename that never
# reached the stick, and a plain retry would boot it forever. 3, the tries an installed entry
# starts with (+3): an unrenamed trial that never reaches its stick costs the boots a counted one would. And how many
# boots in a row without a verdict any unrenamed trial gets (toweros-early's step 9b, R201).
TW_EARLY_FAILS=3

# ---------------------------------------------------------------- logging, cmdline, flags

# tw_log TAG MSG…: one kernel-log record at KERN_WARNING; klogd later copies the ring buffer into syslog.
# A missing or unwritable kmsg never stops the caller.
tw_log() {
	_tw_t=$1
	shift
	{ printf '<4>toweros-%s: %s\n' "$_tw_t" "$*" >> "$TW_KMSG"; } 2> /dev/null
	return 0
}

# tw_sig_exits: HUP, INT, QUIT and TERM end the shell with 129, 130, 131 or 143 (through its EXIT trap, if any);
# tw_sig_ignore: the four ignored. `{ }` functions: the traps are the calling shell's, or subshell's
tw_sig_exits() { trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 131' QUIT; trap 'exit 143' TERM; }
tw_sig_ignore() { trap '' HUP INT QUIT TERM; }
# tw_sig_hold: over a write that holds the stick lock (a stick writer's, a live switch's), the four ignored and the
# stop signals too, TSTP, TTIN and TTOU: a writer started meanwhile inherits them ignored, and a stopped one (a Ctrl-Z,
# or a tty access from the background) would hold the stick rw and its lock. tw_sig_unhold, once the write returned:
# the stop signals at their defaults again, the four left as they are
tw_sig_hold() { trap '' HUP INT QUIT TERM TSTP TTIN TTOU; }
tw_sig_unhold() { trap - TSTP TTIN TTOU; }

# tw_cmdline_has WORD: WORD is one whitespace-separated word of the kernel cmdline, exactly.
tw_cmdline_has() {
	awk -v w="$1" '{ for (i = 1; i <= NF; i++) if ($i == w) f = 1 } END { exit !f }' "$TW_PROC/cmdline" 2> /dev/null
}

# tw_flag hold|noimport: the cmdline word toweros.<f> or the file $TW_RUN/toweros.<f>; noimport implies hold.
# tw_flag shell: the cmdline word only. A /run file can never turn on the early-failure shell. Any other name: rc 2.
tw_flag() {
	case $1 in
	hold) tw_cmdline_has toweros.hold || [ -e "$TW_RUN/toweros.hold" ] || tw_flag noimport ;;
	noimport) tw_cmdline_has toweros.noimport || [ -e "$TW_RUN/toweros.noimport" ] ;;
	shell) tw_cmdline_has toweros.shell ;;
	*) return 2 ;;
	esac
}

# tw_int X: X, digits only, without its leading zeros ("0" for zeros only), printed and left in _tw_n; rc 1, nothing
# printed, when X is empty, holds another character, or has more than 18 digits (beyond the shell's arithmetic).
# tw_uptime: $TW_PROC/uptime's whole seconds, read by the shell itself, as tw_int's; rc 1 when it does not read.
# `{ }` functions with no fork of their own: `tw_uptime > /dev/null` forks nothing, its value in _tw_n
tw_int() {
	case $1 in '' | *[!0-9]*) return 1 ;; esac
	_tw_n=$1
	while case $_tw_n in 0?*) true ;; *) false ;; esac; do _tw_n=${_tw_n#0}; done
	[ ${#_tw_n} -le 18 ] || return 1
	echo "$_tw_n"
}
tw_uptime() {
	_tw_u=''
	{ read -r _tw_u _ < "$TW_PROC/uptime"; } 2> /dev/null
	tw_int "${_tw_u%%.*}"
}

# tw_token MAX TEXT…: TEXT (its words joined by a blank) as one word efivar_set takes and a boots field holds: every
# byte outside A-Za-z0-9._+- an _, cut to MAX bytes; "unknown" when nothing is left. The records that outlive a reboot
# in towerOS's efivars (tw_hard_reboot's, bless's verdict, R129, R190)
tw_token() (
	m=$1
	shift
	v=$(printf '%s' "$*" | tr -c 'A-Za-z0-9._+-' '_' | cut -c "1-$m")
	echo "${v:-unknown}"
)

# tw_try CMD…: CMD, its stdout as it is and its stderr into a file in RAM ($TW_RUN/toweros/stderr.<pid>; never a pipe,
# which a process CMD leaves behind may hold open for good), then removed. Returns CMD's rc and leaves in TW_ERR the
# last two lines of that stderr with text in them as one line for a failure's log line: each byte outside printable
# ASCII a blank, blanks squeezed, the two joined by " | ", cut to 200 bytes; empty when none. A file that cannot be made
# runs CMD all the same, TW_ERR empty. Never for a CMD that starts a daemon (rc-service … start): the daemon would keep
# the file, deleted, as its stderr for life. A `{ }` function: TW_ERR is the caller's
# shellcheck disable=SC2034 # TW_ERR: the callers read it
tw_try() {
	TW_ERR='' _tw_f=$TW_RUN/toweros/stderr.$$
	if mkdir -p "$TW_RUN/toweros" 2> /dev/null && { command : > "$_tw_f"; } 2> /dev/null; then
		"$@" 2> "$_tw_f"
		_tw_x=$?
		TW_ERR=$(tr -c ' -~\n' ' ' < "$_tw_f" 2> /dev/null |
			awk 'NF { $1 = $1; a = b; b = $0 } END { if (a != "") a = a " | "; print substr(a b, 1, 200) }')
		rm -f "$_tw_f"
	else
		"$@"
		_tw_x=$?
	fi
	return "$_tw_x"
}

# opt_refused WORD: WORD is one that no entry's options carry (R174, the one rule of every writer and check:
# gen_install, mkstick, tower-stick-check, build/check.sh class 11, layer_refusals for [kernel] cmdline): root=* (the
# root is the initrds', in RAM), softdog.* (it overrides modprobe.d's armed watchdog, R124), console=* (the kernel
# console is a harness's, added outside the entries: the boot test's SMBIOS kernel-cmdline-extra), efi_pstore.*
# and efi-pstore.* (the kernel's one name: toweros-early alone sets its options, R206, as layer-checks.sh's
# base_kernel refuses one in modprobe.d),
# firmware_class.path=* and firmware-class.path=* (a firmware dir of the layer's: layer-build's boot-only pattern
# holds lib/firmware/ alone), a bare -- (the kernel's parser stops there and hands every word after it to init as
# an argument: the base's too, which entry_opts puts last, panic=10 among them), module_blacklist=*,
# module-blacklist=*, initcall_blacklist=* and initcall-blacklist=* (the kernel refuses a named module's load, or
# its init function's: softdog's disarms the watchdog, efi_pstore's drops pstore; the kernel reads - and _ alike),
# any word that holds a " (the kernel's parser and kmod's both strip the quotes, so
# "softdog.soft_noboot=1" is softdog.soft_noboot=1 to them: no quoted word is read as written), and any word that
# holds a byte outside printable ASCII, 0x21-0x7e (the callers split words on IFS, space, tab and newline, where the
# kernel's parser also splits at a VT, an FF, a CR and a raw NBSP, 0xa0, and kmod's at a VT, an FF and a CR: so
# quiet<VT>softdog.soft_noboot=1 is one word here and two to them; no cmdline needs such a byte. The bracket is a
# byte range: ash, dash and bash agree in the C and UTF-8 locales). Prints "a word no entry carries: WORD", one
# line, and rc 0; rc 1, nothing printed, when WORD is fine: any other word, those of the retired rig mode too, which
# mean nothing (R175).
opt_refused() {
	case $1 in
	*[!!-~]* | *'"'* | root=* | softdog.* | console=* | efi_pstore.* | efi-pstore.* | firmware_class.path=* | \
		firmware-class.path=* | -- | module_blacklist=* | module-blacklist=* | initcall_blacklist=* | \
		initcall-blacklist=*)
		echo "a word no entry carries: $1"
		;;
	*) return 1 ;;
	esac
}

# site_crlf SITEDIR [LABEL]: every site file the build parses has LF line endings: system.conf, perms, checks.sh, and
# its own modules' module.conf, perms, checks.sh and render.sh (R174; a payload the build lays as it is, rootfs/ and
# a module's files/, is not parsed and not screened). Prints "LABEL/PATH has Windows line endings: save it with LF"
# (LABEL default site) for each file with a CR, sorted, and rc 1; rc 0 when none has one. gen_build's and the build
# box's preflight's (site_validate) one rule.
site_crlf() (
	set +f
	cd "$1" 2> /dev/null || exit 0
	cr=$(printf '\r') bad=0
	for f in system.conf perms checks.sh modules/*/module.conf modules/*/perms modules/*/checks.sh modules/*/render.sh; do
		[ -f "$f" ] || continue
		! grep -q "$cr" "$f" || { echo "${2:-site}/$f has Windows line endings: save it with LF"; bad=1; }
	done
	exit $bad
)

# layer_sizes BASE_BYTES LAYER_BYTES LAYER_ZST_BYTES: R3's size warnings of a generation (build/check.sh class 14,
# gen_build on a host): BASE_BYTES and LAYER_BYTES the base's and the layer's cpio uncompressed (the RAM root is both),
# LAYER_ZST_BYTES the layer's layer.cpio.zst. One MESSAGE line per limit passed, on stdout; rc 0. Each limit is the
# larger of the last one and a measured build plus 10 %, rounded up (0.05 GiB, 5 MB): a site whose own modules fetch
# about 52 MB of programs, at about 330 MB uncompressed (R176; the example site's base with every upstream module's
# packages is 278,357,596 B, 2026-12-08); a layer 7,375 B.
layer_sizes() {
	[ $(($1 + $2)) -le 375809639 ] || echo "the RAM root (the base and the layer, uncompressed) is $(($1 + $2)) B > 0.35 GiB"
	[ "$3" -le 5000000 ] || echo "layer.cpio.zst is $3 B > 5 MB"
	return 0
}

# entry_opts BASEDIR [GENDIR]: the options an entry carries (§2.8): GENDIR's layer manifest's cmdline record (the
# site's [kernel] cmdline; none, or empty: no words), then BASEDIR's cmdline; without GENDIR (a plain version from
# before generations) BASEDIR's cmdline alone. rc 0 prints them, one line. rc 1 prints why not, one line: no layer
# manifest, the record or the cmdline not one line, an empty cmdline, or a word opt_refused refuses.
entry_opts() (
	set -f
	w=''
	if [ -n "${2:-}" ]; then
		[ -f "$2/layer.manifest" ] || { echo "no $2/layer.manifest"; return 1; }
		w=$(sed -n 's/^cmdline //p' "$2/layer.manifest") || { echo "cannot read $2/layer.manifest"; return 1; }
	fi
	c=$(cat "$1/cmdline" 2> /dev/null)
	case $w$c in *'
'*)
		if [ -n "${2:-}" ]; then
			echo "the layer's cmdline record or the base's cmdline is not one line: $2/layer.manifest, $1/cmdline"
		else
			echo "$1/cmdline is not one line"
		fi
		return 1
		;;
	esac
	[ -n "$c" ] || { echo "$1/cmdline is empty"; return 1; }
	for x in $w $c; do opt_refused "$x" && return 1; done
	printf '%s%s\n' "${w:+$w }" "$c"
)

# ---------------------------------------------------------------- efivars (boot §3)

# _tw_efivar NAME [GUID]: the efivarfs file; GUID defaults to sd-boot's (the Loader* variables)
_tw_efivar() { printf '%s/%s-%s' "$TW_EFIVARS" "$1" "${2:-$TW_GUID}"; }

# efivar_get NAME [GUID]: the UTF-16LE string value as ASCII (no trailing newline); rc 1 if absent.
efivar_get() (
	f=$(_tw_efivar "$1" "${2:-}")
	[ -e "$f" ] || return 1
	tail -c +5 "$f" | tr -d '\000'
)

# efivar_get_list NAME: a list of NUL-terminated UTF-16LE strings (LoaderEntries), one item per line.
efivar_get_list() (
	f=$(_tw_efivar "$1")
	[ -e "$f" ] || return 1
	tail -c +5 "$f" | od -An -v -tu1 | awk '
		{ for (i = 1; i <= NF; i++) { n++; if (n % 2) { if ($i == 0) { if (s != "") print s; s = "" } else s = s sprintf("%c", $i + 0) } } }
		END { if (s != "") print s }'
)

# efivar_set NAME VALUE [GUID]: NV|BS|RT (07 00 00 00) + UTF-16LE VALUE + NUL, in exactly one write(). Every Loader*
# variable is immutable, even one just created, so an existing file is `chattr -i`'d first (boot §3).
efivar_set() (
	case $2 in '' | *[!A-Za-z0-9._+-]*) return 1 ;; esac
	f=$(_tw_efivar "$1" "${3:-}")
	s=$2 fmt='\007\000\000\000'
	while [ -n "$s" ]; do
		c=${s%"${s#?}"}
		s=${s#?}
		fmt="$fmt$c\\000"
	done
	[ -e "$f" ] && chattr -i "$f" 2> /dev/null
	# one printf = one write(): VALUE's charset holds no '%' or '\', so it is safe inside the format
	# shellcheck disable=SC2059
	printf "$fmt\\000\\000" > "$f"
)

# efivar_del NAME [GUID]: `chattr -i`, then `rm -f`. Never a bare rm: it prompts (and blocks) on a tty. rc 0 if absent.
efivar_del() (
	f=$(_tw_efivar "$1" "${2:-}")
	[ -e "$f" ] || return 0
	chattr -i "$f" 2> /dev/null
	rm -f "$f"
)

# ---------------------------------------------------------------- ids and entries

# _tw_is_id S: S is toweros-YYYYMMDD.N
_tw_is_id() {
	case $1 in toweros-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].[0-9]*) ;; *) return 1 ;; esac
	case ${1#toweros-????????.} in *[!0-9]*) return 1 ;; esac
	return 0
}

# entry_parse FILE: for ^(toweros-[0-9]{8}\.[0-9]+)(\+([0-9]+)(-([0-9]+))?)?\.conf$ (on FILE's basename) sets
# E_ID, E_LEFT (empty = counter-less) and E_DONE. rc 1 (and all three empty) for anything else.
entry_parse() {
	E_ID='' E_LEFT='' E_DONE=''
	_tw_b=${1##*/}
	case $_tw_b in *.conf) ;; *) return 1 ;; esac
	_tw_b=${_tw_b%.conf}
	_tw_i=${_tw_b%%+*}
	_tw_is_id "$_tw_i" || return 1
	[ "$_tw_i" = "$_tw_b" ] && { E_ID=$_tw_i; return 0; }
	_tw_c=${_tw_b#"$_tw_i"+}
	_tw_l=${_tw_c%%-*}
	case $_tw_l in '' | *[!0-9]*) return 1 ;; esac
	if [ "$_tw_l" != "$_tw_c" ]; then
		_tw_d=${_tw_c#"$_tw_l"-}
		case $_tw_d in '' | *[!0-9]*) return 1 ;; esac
	else
		_tw_d=
	fi
	E_ID=$_tw_i E_LEFT=$_tw_l E_DONE=$_tw_d
	return 0
}

# _tw_num_cmp A B: decimal digit strings of any length → <, = or > (no octal, no overflow)
_tw_num_cmp() (
	a=$1 b=$2
	while case $a in 0?*) true ;; *) false ;; esac; do a=${a#0}; done
	while case $b in 0?*) true ;; *) false ;; esac; do b=${b#0}; done
	if [ ${#a} -ne ${#b} ]; then
		[ ${#a} -lt ${#b} ] && echo '<' || echo '>'
	elif [ "$a" = "$b" ]; then
		echo '='
	else
		# equal length: lexical order = numeric order
		[ "$(printf '%s\n%s\n' "$a" "$b" | sort | sed -n 1p)" = "$a" ] && echo '<' || echo '>'
	fi
)

# id_cmp A B: prints <, = or >: the date, then N, both numerically (= sd-boot's strverscmp_improved order for
# our ids, boot §1.2). rc 2 when either is not an id.
id_cmp() (
	_tw_is_id "$1" && _tw_is_id "$2" || return 2
	a=${1#toweros-} b=${2#toweros-}
	r=$(_tw_num_cmp "${a%%.*}" "${b%%.*}")
	[ "$r" = '=' ] && r=$(_tw_num_cmp "${a#*.}" "${b#*.}")
	echo "$r"
)

# entries_list: the versioned entry files (basenames) in $TW_STICK/loader/entries, newest first by id_cmp;
# for one id the counter-less file first. rc 1 when the entries dir is missing.
entries_list() (
	set +f
	d=$TW_STICK/loader/entries
	[ -d "$d" ] || return 1
	for f in "$d"/*.conf; do
		[ -f "$f" ] || continue
		entry_parse "$f" || continue
		x=${E_ID#toweros-}
		printf '%s %s %s %s\n' "${x%%.*}" "${x#*.}" "${E_LEFT:+1}" "${f##*/}"
	done | awk '{ if (NF == 3) { $4 = $3; $3 = 0 } n = $2; sub(/^0+/, "", n); if (n == "") n = "0"; print $1, length(n), n, $3, $4 }' |
		sort -k1,1r -k2,2nr -k3,3r -k4,4n -k5,5 | cut -d' ' -f5
)

# entry_files ID: every entry file that parses to ID (counter-less first). More than one is a duplicate.
entry_files() (
	l=$(entries_list) || return 1
	for f in $l; do
		entry_parse "$f" && [ "$E_ID" = "$1" ] && echo "$f"
	done
	return 0
)

# newest_blessed [EXCEPT…]: the newest counter-less E_ID not among EXCEPT (with or without .conf). Empty if none.
newest_blessed() (
	l=$(entries_list) || return 1
	for f in $l; do
		entry_parse "$f" && [ -z "$E_LEFT" ] || continue
		for x; do [ "$E_ID" = "${x%.conf}" ] && continue 2; done
		echo "$E_ID"
		return 0
	done
	return 0
)

# blessed_older_than ID: the newest counter-less E_ID that sorts below ID. Empty if none.
blessed_older_than() (
	l=$(entries_list) || return 1
	for f in $l; do
		entry_parse "$f" && [ -z "$E_LEFT" ] || continue
		[ "$(id_cmp "$E_ID" "$1")" = '<' ] || continue
		echo "$E_ID"
		return 0
	done
	return 0
)

# ---------------------------------------------------------------- boot state

# countpath_file: the basename of LoaderBootCountPath (\loader\entries\<file>); rc 1 if absent.
countpath_file() (
	v=$(efivar_get LoaderBootCountPath) || return 1
	v=$(printf '%s\n' "$v" | sed 's/.*\\//')
	[ -n "$v" ] || return 1
	printf '%s\n' "$v"
)

# first_entry: the first id of LoaderEntries (sd-boot's menu order), minus .conf; rc 1 if absent.
first_entry() (
	v=$(efivar_get_list LoaderEntries | head -n 1)
	[ -n "$v" ] || return 1
	printf '%s\n' "${v%.conf}"
)

# entry_after ID: the first towerOS entry (an id) older than ID that LoaderEntries lists after ID, minus .conf: the one
# below ID in sd-boot's menu, read without the stick. sd-boot lists the bad (+0) entries last (boot §1.2), so a newer
# id after ID is a bad one, never a fallback: skipped, as are ID again (a second file of the id) and sd-boot's own
# entries (auto-reboot-to-firmware-setup). Nothing printed when there is none or ID is not listed; rc 1 without
# LoaderEntries
entry_after() (
	l=$(efivar_get_list LoaderEntries) || return 1
	set -f
	IFS='
'
	seen=
	for x in $l; do
		x=${x%.conf}
		if [ -z "$seen" ]; then
			[ "$x" = "$1" ] && seen=1
		elif _tw_is_id "$x" && [ "$(id_cmp "$x" "$1")" = '<' ]; then
			echo "$x"
			return 0
		fi
	done
	return 0
)

# tw_new_trial: gen_install's mark, the efivar TowerOSNewTrial: the id of the trial it wrote last, which bless deletes
# when it blesses that id. Its id on stdout; rc 1 none (or none that reads as an id)
tw_new_trial() (
	i=$(efivar_get TowerOSNewTrial "$TW_GUID_TW" 2> /dev/null) || return 1
	_tw_is_id "$i" || return 1
	echo "$i"
)

# tw_early_count ID: one more early failure in a row before the stick is read of the trial ID (the one sd-boot says it
# counts, else LoaderEntrySelected minus .conf when tw_new_trial names it), toweros-early's or the backstop's early
# guard; or one more boot of the unrenamed trial ID (toweros-early's step 9b, R201). towerOS's NV efivar
# TowerOSEarlyFails holds COUNT.ID: a count of another id, or one that does not read, starts again at 1, and the count
# stops at TW_EARLY_FAILS. One write, none when the value stays; a failed write is logged and the count printed all the
# same. toweros-early deletes the variable when it ends ok on any boot but an unrenamed trial's, bless when it blesses.
# Prints the count; rc 2 without ID
tw_early_count() (
	[ -n "$1" ] || return 2
	v=$(efivar_get TowerOSEarlyFails "$TW_GUID_TW" 2> /dev/null)
	n=0
	if [ "${v#*.}" = "$1" ]; then
		case ${v%%.*} in [1-9] | [1-9][0-9]) n=${v%%.*} ;; esac
	fi
	n=$((n + 1))
	[ "$n" -gt "$TW_EARLY_FAILS" ] && n=$TW_EARLY_FAILS
	[ "$n.$1" = "$v" ] || efivar_set TowerOSEarlyFails "$n.$1" "$TW_GUID_TW" 2> /dev/null ||
		tw_log "${TW_TAG:-lib}" "could not record the count $n of $1 in TowerOSEarlyFails"
	echo "$n"
)

# manifest_get KEY [FILE]: the value of the KEY= header line of FILE (default $TW_ETC/toweros-manifest),
# surrounding quotes stripped. rc 1 if the file or the key is missing.
manifest_get() (
	f=${2:-$TW_ETC/toweros-manifest}
	[ -r "$f" ] || return 1
	l=$(grep -m 1 "^$1=" "$f") || return 1
	v=${l#*=}
	case $v in
	\"*\") v=${v#\"} v=${v%\"} ;;
	\'*\') v=${v#\'} v=${v%\'} ;;
	esac
	printf '%s\n' "$v"
)

# booted_id: LoaderEntrySelected minus .conf when it is an id, else TOWEROS_ID from the manifest (R8).
booted_id() (
	s=$(efivar_get LoaderEntrySelected 2> /dev/null)
	s=${s%.conf}
	if _tw_is_id "$s"; then
		echo "$s"
		return 0
	fi
	s=$(manifest_get TOWEROS_ID) || return 1
	[ -n "$s" ] || return 1
	echo "$s"
)

# entry_conf ID OPTIONS [BASE]: the entry text (§2.8), the single generator for build, provisioning, a test harness,
# tower-update and tower-stick-check. With BASE (a generation) the kernel and initrds are BASE's, plus the
# generation's own layer initrd from /gen/ID/ on the stick.
entry_conf() {
	if [ -n "${3:-}" ]; then
		printf 'title towerOS %s\nlinux /toweros/%s/vmlinuz\ninitrd /toweros/%s/intel-ucode.img\ninitrd /toweros/%s/rootfs.cpio.zst\ninitrd /gen/%s/layer.cpio.zst\noptions %s\n' \
			"$1" "$3" "$3" "$3" "$1" "$2"
		return
	fi
	printf 'title towerOS %s\nlinux /toweros/%s/vmlinuz\ninitrd /toweros/%s/intel-ucode.img\ninitrd /toweros/%s/rootfs.cpio.zst\noptions %s\n' \
		"$1" "$1" "$1" "$1" "$2"
}

# gen_base ID: the base id of generation ID: the content of $TW_STICK/gen/ID/base when that file exists, else ID
# (a plain build is its own base).
gen_base() {
	if [ -f "$TW_STICK/gen/$1/base" ]; then
		read -r _tw_gb < "$TW_STICK/gen/$1/base" && [ -n "$_tw_gb" ] && { echo "$_tw_gb"; return 0; }
	fi
	echo "$1"
}

# gen_mint [CANDIDATE]: the id a new generation takes. CANDIDATE when it is an id above every entry's E_ID with
# neither a gen/ dir nor an entry; else toweros-D.N: D the later of today (date -u; knob TW_TODAY=YYYYMMDD) and the
# newest entry's date, N one more than the highest N of date D among the entries and the gen/ dirs (1 if none).
# A host clock behind the stick's newest entry (before NTP) therefore still sorts first. Always rc 0.
gen_mint() (
	set +f
	newest='' ids=''
	for f in $(entries_list 2> /dev/null); do
		entry_parse "$f" || continue
		[ -n "$newest" ] || newest=$E_ID
		ids="$ids $E_ID"
	done
	for g in "$TW_STICK"/gen/*; do
		[ -d "$g" ] && _tw_is_id "${g##*/}" && ids="$ids ${g##*/}"
	done
	c=$1
	if [ -n "$c" ] && _tw_is_id "$c" && [ ! -e "$TW_STICK/gen/$c" ] && [ -z "$(entry_files "$c")" ] &&
		{ [ -z "$newest" ] || [ "$(id_cmp "$c" "$newest")" = '>' ]; }; then
		echo "$c"
		return 0
	fi
	d=${TW_TODAY:-$(date -u +%Y%m%d)}
	nd=${newest#toweros-}
	nd=${nd%%.*}
	[ -z "$nd" ] || [ "$(_tw_num_cmp "$nd" "$d")" != '>' ] || d=$nd
	m=0
	for i in $ids; do
		x=${i#toweros-}
		[ "$(_tw_num_cmp "${x%%.*}" "$d")" = '=' ] || continue
		[ "$(_tw_num_cmp "${x#*.}" "$m")" = '>' ] && m=${x#*.}
	done
	while case $m in 0?*) true ;; *) false ;; esac; do m=${m#0}; done
	echo "toweros-$d.$((m + 1))"
)

# loader_conf: loader/loader.conf's text (R23: no default entry), the single generator for mkstick.sh and
# tower-stick-check.
loader_conf() { printf 'timeout 3\nreboot-on-error yes\n'; }

# release_ok DIR: DIR/manifest is not a dev build: TOWEROS_PROFILE=release, or no TOWEROS_PROFILE line (a build
# from before profiles). Any other value (dev) is never shippable (design §2.11). A missing manifest is not refused
# here: every caller's file-set check refuses it.
release_ok() (
	p=$(manifest_get TOWEROS_PROFILE "$1/manifest") || return 0
	[ -z "$p" ] || [ "$p" = release ]
)

# ---------------------------------------------------------------- the stick

# stick_find: the partition sd-boot started from (LoaderDevicePartUUID, lower-cased), or without sd-boot the
# TOWEROS label. Prints the device(s); rc 0 for exactly one, 1 for none, 2 for several.
stick_find() (
	pu=$(efivar_get LoaderDevicePartUUID 2> /dev/null | tr 'A-Z' 'a-z')
	if [ -n "$pu" ]; then
		out=$(blkid -c /dev/null -t "PARTUUID=$pu" -o device 2> /dev/null)
	else
		out=$(blkid -c /dev/null -t LABEL=TOWEROS -o device 2> /dev/null)
	fi
	out=$(printf '%s\n' "$out" | grep .)
	[ -n "$out" ] || return 1
	printf '%s\n' "$out"
	[ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ] || return 2
)

stick_rw() { mount -o remount,rw "$TW_STICK"; }
stick_ro() { mount -o remount,ro "$TW_STICK"; }
# syncfs of the stick only. Never a bare sync: it blocks on a suspended pool.
stick_sync() { sync -f "$TW_STICK"; }
# What a cut leaves (R202). vfat has no journal, and what one sync writes reaches the stick in any order: a name whose
# clusters the FAT has as free, be they just freed or just taken, is damage: a file of one cluster still reads whole, a
# longer one or a dir gives EIO, and the next removal of the name meets a FAT error, on which the kernel sets the stick
# read-only and every write after it fails. Two ways to give the stick an order, measured cut by cut on linux 6.18; a
# cut then leaves at worst clusters no name has, which nothing trips on:
# stick_ordered CMD…: CMD, which removes from the stick or makes small files or dirs on it, with the stick mounted sync:
#   a name goes before its clusters are freed, and comes after they are taken; then async again. Not for a base's copy
#   (a write per cluster and FAT, minutes: a cut in its flush can still leave a damaged .tmp), nor for a rename (sync
#   writes its two names apart, and a cut between them is a twin). A subshell that ignores HUP, INT, QUIT and TERM, so
#   that no signal leaves the stick mounted sync: the caller's traps run after it. rc CMD's; 1 also when a mount fails,
#   or the stick has gone read-only (stick_gone_ro): CMD not run when it had before, and never mounted rw again
stick_ordered() (
	tw_sig_ignore
	! stick_gone_ro && mount -o remount,rw,sync "$TW_STICK" || exit 1
	"$@"
	rc=$?
	! stick_gone_ro && mount -o remount,rw,async "$TW_STICK" || exit 1
	exit "$rc"
)
# stick_mv TMP FILE: TMP renamed over FILE (there or not), synced. The kernel frees the old FILE's clusters at its last
# close: held open here until the rename is on the stick. A subshell that ignores the signals, as above: the clusters
# are freed, and the remount ro is not refused as busy, once it returns. rc 0; 1 failed, or gone read-only
stick_mv() (
	tw_sig_ignore
	[ ! -e "$2" ] || exec 8< "$2"
	mv -f "$1" "$2" && stick_sync || exit 1
	exec 8<&-
	stick_sync
	! stick_gone_ro
)
# stick_gone_ro: the stick is mounted read-only: in a writer, which mounted it rw, the kernel's doing (above)
stick_gone_ro() {
	awk -v s="$TW_STICK" '$2 == s { o = $4 } END { exit !(o ~ /^ro(,|$)/) }' "$TW_PROC/self/mounts" 2> /dev/null
}
# stick_fat_said: the damage and the way out, the end of a line that says how it showed: gen_install's and tower-config
# edit's failure (after stick_gone_said's own way out), tower-stick-check's fault. fsck.vfat -a (dosfstools 4.2) took one to three passes on
# the damaged images measured
stick_fat_said() {
	echo 'its FAT is damaged, as a power cut amid a write can leave it: on the pulled stick, run fsck.vfat -a until fsck.vfat -n is clean (one pass may not be enough), then try again'
}
# stick_gone_said: a failed writer's line ends in it: ": the kernel has set the stick read-only: …" when it has, else
# nothing. A removal takes the name before it meets the FAT error, so the next run gets further: an install run again
# once or twice cleared all 15 cut base copies measured, with no fsck
stick_gone_said() {
	! stick_gone_ro || echo ": the kernel has set the stick read-only: run this again, up to three times, as each run can clear some of what a power cut left; if it still fails, $(stick_fat_said)"
}
# tw_stick_fd: the stick lock, $TW_RUN/toweros/stick.lock, opened on fd 9 of the caller's shell (a `{ }` function: the
# fd stays open after it returns), not yet taken: the caller flocks it, makes its dir when it may, and says its own
# refusal. Non-zero when the file cannot be opened: `command`, as busybox ash ends a script at a plain `exec 9>`
# whose redirection fails
tw_stick_fd() { command exec 9> "$TW_RUN/toweros/stick.lock"; }

# Twins. A vfat rename writes the new name before it removes the old one [E30]: a rename cut between the two can leave
# both names on one cluster chain. Removing either frees the clusters the other still uses (removing both frees them
# twice: fat_fs_error, the stick remounted ro), and truncating either does too: no writer touches a twin. Bytes (a
# dir's whole tree) tell it as well as anything here can: a twin has its partner's start cluster and size, while a
# write or copy cut short differs. No tool here sees a start cluster, so a copy of the same bytes on clusters of its
# own counts as a twin too, and stays refused until removed; fsck.vfat on the pulled stick tells the two apart (-n
# says two names "share clusters"), and twin_said says what to do. A comparison that cannot read (an I/O error) fails
# closed: the two count as a twin, said so.
#
# twin_said [-u] TMP KEPT: one twin (paths relative to the stick), said for the operator: what it may be, and
# the way out, measured with dosfstools 4.2 (alpine 3.24's): fsck.vfat -r names the two names sharing clusters in the
# order of their slots, then asks which to truncate ("1) Truncate first to 0 bytes and restart", "2) Truncate second to
# 0 bytes"); answered TMP, whichever its slot, it empties TMP and leaves KEPT whole. A file so truncated is done in that
# run. A dir so truncated is deleted, in that run when its slot is the first (the restart's pass), else at the next;
# its long name's leftover then asks "Orphaned long file name part ... 1) Delete 2) Leave it" at the run after,
# answered Delete (left, -n names it at every run): one run to three, hence "until fsck.vfat -n names neither", which
# holds on a stick whose other faults -n keeps reporting (a boot sector that differs from its backup). -a truncates
# the second name it meets, which may be KEPT: a KEPT so emptied (or, a dir, deleted) then gets TMP's bytes back,
# before TMP, if still there, is removed by hand: empty, or a copy of its own that bytes cannot tell from a twin. In
# that order, so that an operator acting step by step never removes the only copy. -u: the two could not be compared
# (a read failed), said so. TMP a counter-less entry and KEPT a counted one of its id (twin_unblessed's order, the only
# one that so orders a pair: the trial of that id was not blessed): TMP is never kept (it would boot that trial as
# blessed): once no clusters are shared it is removed, whatever fsck left in it, and KEPT is removed or renamed to its
# +0 name, ID+0-D.conf (or left as it is, when it has that name); and the next install, once no twin is left, prunes
# that id and clears bless's pin and mark (gen.sh's gen_install, steps 4, 6 and 9). One twin is one line, a record of
# up to 1008 bytes as its callers log it for ids of a 3-digit N (1024 for a 5-digit N with 2-digit counters): a caller
# logs each twin as a record of its own (/dev/kmsg takes at most 1024 bytes a write, and drops a longer record whole).
twin_said() (
	_ts_u=
	[ "$1" != -u ] || { _ts_u=1; shift; }
	_ts_k=bytes
	[ ! -d "$TW_STICK/$1" ] || _ts_k=tree
	if [ -n "$_ts_u" ]; then
		printf '%s' "$1 could not be compared with $2 (a read failed): counted as a twin, maybe a cut rename's second name for its clusters [E30] or a failing stick"
	else
		printf '%s' "$1 holds the very $_ts_k of $2, maybe a cut rename's second name for its clusters [E30]"
	fi
	if entry_parse "$1" && [ -z "$E_LEFT" ] && _ts_i=$E_ID && entry_parse "$2" && [ -n "$E_LEFT" ] &&
		[ "$E_ID" = "$_ts_i" ]; then
		_ts_z=${2%/*}/$E_ID+0-${E_DONE:-0}.conf
		_ts_k="rename it $_ts_z"
		[ "$2" != "$_ts_z" ] || _ts_k='leave it'
		printf '%s' ", and the trial of its id was not blessed: never keep $1, which would boot it as blessed. On the pulled stick, run fsck.vfat -r until fsck.vfat -n names neither of the two, answering $1 whenever it asks which to truncate; then remove $1 by hand, whatever fsck left in it, and remove $2 too or $_ts_k (a +0 name: sd-boot boots it only when no other entry can). The next install, once no twin is left, prunes $E_ID and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept"
		return 0
	fi
	printf '%s' ". On the pulled stick, run fsck.vfat -r until fsck.vfat -n names neither of the two, answering $1 whenever it asks which to truncate (never $2) and Delete to an orphaned long name; if $2 is then empty or gone (an fsck.vfat -a truncates either name), copy $1 onto it; then remove $1 by hand if it is still there: once no clusters are shared it is empty or a copy of its own, which bytes alone cannot tell from a twin, so the stick is refused until it is gone"
)

# twin_order A B: two names of loader/entries with the very same bytes (basenames: versioned entry files of one id, or
# one of them a *.conf.tmp), "TMP KEPT": a .tmp is the one to empty; of two entry files the name a rename made last
# is kept, the counter-less one (bless decided), else the one with fewer tries left (mark_bad's, the countdown's)
twin_order() (
	case $1 in *.tmp) echo "$1 $2"; return 0 ;; esac
	case $2 in *.tmp) echo "$2 $1"; return 0 ;; esac
	entry_parse "$1"
	l=${E_LEFT:--1}
	entry_parse "$2"
	if [ "$l" -le "${E_LEFT:--1}" ]; then echo "$2 $1"; else echo "$1 $2"; fi
)

# twin_unblessed TMP KEPT: twin_order's pair, for an id whose trial was not blessed (entry_rename's rename to a counted
# name; entry_twins' id of tw_failed_trial): a counter-less KEPT and a counted TMP are swapped, the counter-less name
# the one to empty (kept, it would boot as blessed a trial that was not); any other pair as it is. "TMP KEPT"
twin_unblessed() (
	if entry_parse "$2" && [ -z "$E_LEFT" ] && entry_parse "$1" && [ -n "$E_LEFT" ]; then
		echo "$2 $1"
	else
		echo "$1 $2"
	fi
)

# _twin_pairs DIR UNBLESSED NAME…: each two NAMEs of DIR (basenames, no blank) with the same non-empty bytes, each pair
# once in NAMEs' order, "TMP KEPT" a line, "TMP KEPT unread" when the two could not be compared (cmp's rc 2): in
# twin_order's order, or twin_unblessed's when UNBLESSED is non-empty. The pair rule of entry_twins and entry_rename;
# rc 0
_twin_pairs() (
	d=$1 ub=$2
	shift 2
	while [ $# -gt 1 ]; do
		a=$1
		shift
		[ -s "$d/$a" ] || continue
		for b; do
			cmp -s "$d/$a" "$d/$b"
			case $? in 0) u='' ;; 1) continue ;; *) u=' unread' ;; esac
			o=$(twin_order "$a" "$b")
			[ -z "$ub" ] || o=$(twin_unblessed "${o% *}" "${o#* }")
			echo "$o$u"
		done
	done
	return 0
)

# tw_failed_trial: bless's mark (its twin_pin), the efivar TowerOSFailedTrial: the id of a trial bless did not bless,
# marked bad or counted down, whose rename a twin on the stick refused, so that its names stayed. A counter-less twin of
# that id is then the name to empty (entry_twins). bless clears the mark before it blesses that id, gen_install when
# it prunes it (its step 9). The id on stdout; rc 1 none (or none that reads as an id)
tw_failed_trial() (
	i=$(efivar_get TowerOSFailedTrial "$TW_GUID_TW" 2> /dev/null) || return 1
	_tw_is_id "$i" || return 1
	echo "$i"
)

# entry_twins: the twins of $TW_STICK/loader/entries, "TMP KEPT" (basenames, twin_order's) a line, "TMP KEPT unread"
# when the two could not be compared (cmp's rc 2, a read failed: such a pair counts as a twin): each *.conf.tmp
# that holds the very bytes of a versioned entry of its id (its name without .tmp, entry_parse'd: gen_install's
# GENID.conf.tmp, entry_rename's NEWNAME.tmp of an older image), and each two entry files of one id with the same
# bytes (a cut rename of bless, mark_bad or the countdown). An empty file has no clusters (start cluster 0): none.
# Of the id bless marked (tw_failed_trial: a trial it did not bless), a counter-less entry and a counted one are said
# in twin_unblessed's order, the counter-less one to empty, as bless's entry_rename said them. Nothing printed for none
# (or no entries dir); rc 0
entry_twins() (
	set +f
	d=$TW_STICK/loader/entries
	ft=$(tw_failed_trial) || ft=
	for p in "$d"/*.conf.tmp; do
		[ -s "$p" ] || continue
		n=${p##*/}
		entry_parse "${n%.tmp}" || continue
		for f in $(entry_files "$E_ID"); do
			cmp -s "$p" "$d/$f"
			case $? in 0) echo "$n $f" ;; 1) ;; *) echo "$n $f unread" ;; esac
		done
	done
	# the ids with two entry files or more (entries_list keeps an id's files together)
	for i in $(entries_list 2> /dev/null | while read -r f; do entry_parse "$f" && echo "$E_ID"; done | uniq -d); do
		ub=
		[ "$i" != "$ft" ] || ub=1
		# shellcheck disable=SC2046
		_twin_pairs "$d" "$ub" $(entry_files "$i")
	done
	return 0
)

# dir_twins: each gen/<id>.tmp and toweros/<id>.tmp dir of $TW_STICK whose whole tree (names, kinds and bytes: busybox
# diff -r, which streams) is that of the dir <id> beside it, "TMP DIR" (relative to the stick) a line, "TMP DIR unread"
# when the trees could not be read whole (such a pair counts as a twin): diff's rc 2, or any line on its stderr
# (busybox 1.37's diff says there a file it cannot open, and still exits 0 for it). gen.sh's _gen_copy renames X.tmp to
# X, and an rm -rf of one name of a twin takes the other's files and frees its clusters. A dir has clusters even when
# empty: two empty dirs count. Nothing printed for none; rc 0
dir_twins() (
	set +f
	for p in "$TW_STICK"/gen/*.tmp "$TW_STICK"/toweros/*.tmp; do
		[ -d "$p" ] || continue
		x=${p%.tmp}
		_tw_is_id "${x##*/}" || continue
		[ -d "$x" ] || continue
		# its stderr alone: stdout, the differences, to /dev/null
		e=$(diff -r "$x" "$p" 2>&1 > /dev/null)
		r=$?
		if [ "$r" -gt 1 ] || [ -n "$e" ]; then
			echo "${p#"$TW_STICK"/} ${x#"$TW_STICK"/} unread"
		elif [ "$r" -eq 0 ]; then
			echo "${p#"$TW_STICK"/} ${x#"$TW_STICK"/}"
		fi
	done
	return 0
)

# entry_rename FILE NEWNAME: the only way any component renames an entry (names relative to
# $TW_STICK/loader/entries unless they contain a '/'). The caller holds the stick lock and has the stick rw.
# A vfat rename writes the new directory entry before removing the old one [E30], so an interrupted rename can
# leave two names sharing one cluster chain (twins, above); `mv` onto the survivor would free clusters the other still
# uses. FILE that is NEWNAME already (the same file, -ef), the id's one entry file, is left as it is: rc 0, nothing
# said. Else when NEWNAME exists, or FILE's id has more than one entry file, it repairs: twins first refuse it: when two
# of the names it touches (the id's entry files, NEWNAME, NEWNAME.tmp) hold the same non-empty bytes, or cannot be
# compared (cmp's rc 2, a read failed: twin_said -u), rc 3, nothing changed, each pair logged once, a record of its
# own, with twin_said: "entry_rename: refused, nothing renamed: <twin_said>". A pair is said in twin_order's order, as
# entry_twins says it, but for a rename to a counted NEWNAME (mark_bad's +0-D, the countdown's), which keeps FILE's id
# unblessed: twin_unblessed's, a counter-less entry twin of a counted one the name to empty, never to keep (it would
# boot as blessed a trial that was not), and the counted one removed or renamed to its +0 name (twin_said). Else
# every name but FILE is removed (none shares FILE's clusters: other bytes, or empty), synced, and FILE renamed to the
# free NEWNAME, synced. There is no copy: a cut at any point leaves no two names with the same bytes but a cut rename's
# own twin. A NEWNAME.tmp alone (no NEWNAME, one entry file) is left as it is: the plain rename frees no cluster.
# rc 0 renamed; 3 a twin, refused; 2 the twin check cut short (a fork that failed), nothing changed, not logged here;
# 1 any other failure, each logged here (FILE missing or no versioned entry, the entries dir unread, a removal or a
# rename that failed), and its caller logs its own line too.
entry_rename() (
	d=$TW_STICK/loader/entries
	case $1 in */*) src=$1 ;; *) src=$d/$1 ;; esac
	new=$d/${2##*/}
	[ -f "$src" ] || { tw_log "${TW_TAG:-lib}" "entry_rename: $src missing"; return 1; }
	entry_parse "$src" || { tw_log "${TW_TAG:-lib}" "entry_rename: $src is not a versioned entry"; return 1; }
	id=$E_ID
	# a counted NEWNAME (its E_LEFT set) keeps the id unblessed
	nl=
	! entry_parse "$new" || nl=$E_LEFT
	files=$(entry_files "$id") || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot list $d"; return 1; }
	if [ "$(printf '%s\n' "$files" | grep -c .)" -le 1 ]; then
		# FILE is NEWNAME already (mark_bad of a trial at +0-D), the id's one entry file: nothing to rename or repair
		# shellcheck disable=SC3013
		[ ! "$src" -ef "$new" ] || return 0
		if [ ! -e "$new" ]; then
			mv "$src" "$new" || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot rename ${src##*/} to ${new##*/}"; return 1; }
			return 0
		fi
	fi
	# the names the repair touches, as basenames (entry names: ids, no blank), each once (NEWNAME is mostly one of the
	# id's entry files already), each pair compared once
	# shellcheck disable=SC2086
	set -- $files
	[ ! -f "$new" ] || printf '%s\n' "$files" | grep -qxF "${new##*/}" || set -- "$@" "${new##*/}"
	[ ! -f "$new.tmp" ] || set -- "$@" "${new##*/}.tmp"
	# cut short (a fork that failed in its loop: it ends rc 0 only when done), it rules no twin out: rc 2, nothing changed
	tw=$(_twin_pairs "$d" "$nl" "$@") || return 2
	if [ -n "$tw" ]; then
		while read -r a b u; do
			tw_log "${TW_TAG:-lib}" "entry_rename: refused, nothing renamed: $(twin_said ${u:+-u} "loader/entries/$a" "loader/entries/$b")"
		done <<- EOF
			$tw
		EOF
		return 3
	fi
	# FILE itself is never removed, however it was spelled (busybox ash's test has -ef; twins are two inodes)
	# shellcheck disable=SC3013
	for f in $files; do
		[ "$d/$f" -ef "$src" ] || stick_ordered rm -f "$d/$f" || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot remove $f in the repair"; return 1; }
	done
	# shellcheck disable=SC3013
	if [ -e "$new" ] && [ ! "$new" -ef "$src" ]; then
		stick_ordered rm -f "$new" || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot remove ${new##*/} in the repair"; return 1; }
	fi
	if [ -e "$new.tmp" ]; then
		stick_ordered rm -f "$new.tmp" || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot remove ${new##*/}.tmp in the repair"; return 1; }
	fi
	stick_sync
	# shellcheck disable=SC3013
	if [ ! "$new" -ef "$src" ]; then
		mv "$src" "$new" || { tw_log "${TW_TAG:-lib}" "entry_rename: cannot rename ${src##*/} to ${new##*/} in the repair"; return 1; }
	fi
	stick_sync
	tw_log "${TW_TAG:-lib}" "entry_rename: repaired duplicate entries of $id ($(echo $files)) into ${new##*/}"
)

# ---------------------------------------------------------------- watchdog and forced reboot

# wd_drop: SIGKILL the busybox watchdog daemon (only a process whose comm is `watchdog`). With nowayout softdog
# keeps counting, so it panics one timeout later and panic=10 resets the board, unless reboot(2) comes first (R124).
# Always rc 0, never blocks.
wd_drop() (
	pid=$(cat "$TW_RUN/watchdog.pid" 2> /dev/null)
	case $pid in '' | *[!0-9]*)
		tw_log "${TW_TAG:-lib}" "wd_drop: no watchdog pid in $TW_RUN/watchdog.pid; nothing dropped"
		return 0 ;;
	esac
	comm=$(cat "$TW_PROC/$pid/comm" 2> /dev/null)
	if [ "$comm" = watchdog ]; then
		kill -KILL "$pid" 2> /dev/null
		# the kernel pings once at the close (nowayout); softdog fires one timeout after that ping and panics,
		# and panic=10 resets the board 10 s later
		to=$(cat "$TW_SYS/class/watchdog/watchdog0/timeout" 2> /dev/null)
		case $to in
		'' | *[!0-9]*) when='one timeout from now (reset 10 s later)' ;;
		*) when="~$to s from now (reset ~$((to + 10)) s)" ;;
		esac
		tw_log "${TW_TAG:-lib}" "SIGKILLed the watchdog daemon (pid $pid): softdog panics $when unless reboot(2) comes first"
	else
		tw_log "${TW_TAG:-lib}" "wd_drop: pid $pid is '$comm', not the watchdog daemon; nothing dropped"
	fi
	return 0
)

# tw_sysrq_guard [FILE]: the sysrq guard, spawned (setsid, stdio on /dev/null) and never waited for: sysrq `b` after
# TW_SYSRQ_GUARD_S s (emergency_restart(), no notifiers, no device_shutdown(); the trigger file ignores the sysrq mask
# [E28]), unless FILE exists by then, the caller's stand-down (toweros-early's stop, its noimport). It bounds what its
# caller does next: an efivarfs call, a remount, a device_shutdown() that blocks on a hung device (R11)
# shellcheck disable=SC2120 # FILE is toweros-early's, outside this file
tw_sysrq_guard() {
	# shellcheck disable=SC2016
	setsid sh -c 'sleep "$1"; [ -n "$3" ] && [ -e "$3" ] || echo b > "$2"' tw-sysrq-guard "$TW_SYSRQ_GUARD_S" \
		"$TW_PROC/sysrq-trigger" "${1:-}" < /dev/null > /dev/null 2>&1 &
}

# tw_hard_reboot REASON: reboot(2) without sync, guarded. The guard (tw_sysrq_guard, with no stand-down) is spawned
# first, so that a remount or a device_shutdown() that blocks on a hung device is still bounded (R11).
# Never syncs. Returns (rc 1) only if reboot itself returns.
tw_hard_reboot() {
	tw_log "${TW_TAG:-lib}" "hard reboot: $*"
	# shellcheck disable=SC2119 # no stand-down
	tw_sysrq_guard
	# the reason, as a record the next boot reads (R129): an NV efivar under towerOS's GUID, written after the guard
	# is armed (bounded) and never synced; the next boot's toweros-early moves it into /run/toweros/last-reboot, and
	# tower-state into /var/log/toweros/boots (R190). A failed write is logged.
	_tw_r=$(tw_token 120 "$*")
	efivar_set TowerOSHardReboot "$_tw_r" "$TW_GUID_TW" 2> /dev/null ||
		tw_log "${TW_TAG:-lib}" "hard reboot: could not record the reason in TowerOSHardReboot"
	mount -o remount,ro "$TW_STICK" > /dev/null 2>&1
	reboot -n -f
	return 1
}

# ---------------------------------------------------------------- mounts, records

# hdd_services: the services import-hdd starts once hdd is imported and mounted, each one only when the image's
# etc/toweros-features says NAME=1 (R149); a switch that turns one on starts it so (switch.sh). One line: samba nfs
hdd_services() { echo 'samba nfs'; }

# tw_switch_dir: the state dir of a pending live switch (switch.sh), $TW_RUN/toweros/switch, in RAM so that any reboot
# ends it. While it exists gen.sh's gen_install refuses every write but the switch's own confirm.
tw_switch_dir() { echo "$TW_RUN/toweros/switch"; }

# tw_switch_get NAME [DIR]: the file NAME of a pending switch's state dir (DIR, default tw_switch_dir), printed as it
# is (each caller's $(...) drops its trailing newline); rc 1, nothing printed, when it cannot be read.
tw_switch_get() { cat "${2:-$(tw_switch_dir)}/$1" 2> /dev/null; }

# tw_switch_deadline [DIR]: the pending switch's deadline, DIR/deadline (DIR default tw_switch_dir), as its timer reads
# it (switch.sh's sw_timer): its first line, read by the shell itself, held to tw_int; printed and left in _tw_n, rc 1
# when it does not read as one. With DIR, no fork of its own, as tw_uptime
tw_switch_deadline() {
	_tw_x=''
	{ IFS= read -r _tw_x < "${1:-$(tw_switch_dir)}/deadline"; } 2> /dev/null
	tw_int "$_tw_x"
}

# proc_stat FILE: a process's stat file (proc(5)'s /proc/PID/stat), read by the shell itself (read: no fork), into
# PS_PID (field 1), PS_STATE (field 3: R, S, D, Z…) and PS_START (field 22: its start, in clock ticks since the boot);
# rc 1, all three empty, when it does not read as one
proc_stat() {
	PS_PID='' PS_STATE='' PS_START='' _ps_l=''
	{ read -r _ps_l < "$1"; } 2> /dev/null || return 1
	_ps_p=${_ps_l%% *}
	# the fields after the command's name, which is in parentheses and may hold blanks or parentheses: from field 3
	_ps_l=${_ps_l##*) }
	# shellcheck disable=SC2086 # the fields, split (numbers and the state letter: no glob character)
	set -- $_ps_l
	[ $# -ge 20 ] || return 1
	_ps_s=$1
	shift 19
	case $_ps_p in '' | *[!0-9]*) return 1 ;; esac
	case $1 in '' | *[!0-9]*) return 1 ;; esac
	PS_PID=$_ps_p PS_STATE=$_ps_s PS_START=$1
}

# tw_switch_timer [DIR]: the pending switch's timer runs (switch.sh's sw_timer): DIR/timer (DIR default tw_switch_dir)
# holds "PID START", and $TW_PROC/PID/stat names that process, no zombie, started at START (proc_stat), so that a pid
# the kernel has given again since names no timer. rc 0 it runs, else 1 (no file, no pid, no such process, another
# start)
tw_switch_timer() {
	_st_p='' _st_s='' _st_l=''
	{ read -r _st_p _st_s _st_l < "${1:-$(tw_switch_dir)}/timer"; } 2> /dev/null
	case $_st_p in '' | *[!0-9]*) return 1 ;; esac
	proc_stat "$TW_PROC/$_st_p/stat" && [ "$PS_PID" = "$_st_p" ] && [ "$PS_STATE" != Z ] && [ "$PS_START" = "$_st_s" ]
}

# tw_switch_rebooting [DIR]: the pending switch's timer has begun its reboot: its mark DIR/rebooting (DIR default
# tw_switch_dir; made by the timer once its deadline passed, under its lock when it could take it, and taken away when
# it gives up) is there, and the timer runs (tw_switch_timer). A deadline re-armed since (an effect, the switch's own
# re-arm) changes nothing: the reboot goes on. rc 0 it has, else 1
tw_switch_rebooting() { [ -e "${1:-$(tw_switch_dir)}/rebooting" ] && tw_switch_timer "${1:-}"; }

# tw_switch_state [DIR]: the pending switch's state (DIR default tw_switch_dir), printed: failed (DIR/failed: the apply
# or a dataset failed), else applied (DIR/applied: a confirm may keep it), else unfinished (neither: still applying, or
# cut short); no confirm keeps the last two, and the timer reboots
tw_switch_state() {
	if [ -e "${1:-$(tw_switch_dir)}/failed" ]; then
		echo failed
	elif [ -e "${1:-$(tw_switch_dir)}/applied" ]; then
		echo applied
	else
		echo unfinished
	fi
}

# tw_switch_reboots FROM [DIR [TAIL]]: the reboot clause of the pending switch's lines (DIR default tw_switch_dir),
# printed: "the host reboots into FROM at AT", then TAIL (default " (reboot now to return sooner)"; none when given
# empty), while its timer runs (tw_switch_timer; AT DIR/at), else "no timer: reboot to end it": a reboot is promised
# only while the timer runs
tw_switch_reboots() {
	if tw_switch_timer "${2:-}"; then
		echo "the host reboots into $1 at $(tw_switch_get at "${2:-}")${3- (reboot now to return sooner)}"
	else
		echo 'no timer: reboot to end it'
	fi
}

# tw_zfs_mounted DS MP: the last $TW_PROC/self/mounts entry for MP (the visible one: a later mount hides an earlier)
# is DS, type zfs
tw_zfs_mounted() {
	awk -v d="$1" -v m="$2" '$2 == m { s = $1; t = $3 } END { exit !(s == d && t == "zfs") }' \
		"$TW_PROC/self/mounts" 2> /dev/null
}

# tw_zfs_has DS: zfs list shows DS (its pool imported, DS there); nothing read or printed
tw_zfs_has() { zfs list -H -o name "$1" < /dev/null > /dev/null 2>&1; }

# tw_skel ROOT SKEL FN [MP]: every dir of the state-skel file SKEL ("MODE UID GID /PATH" lines, blank and # lines
# skipped; at or under MP only, when given) that ROOT lacks (ROOT/PATH; ROOT empty: the running root), made with
# install -d; an existing one is left as it is, never chmod'ed or chown'ed. FN PATH runs for each one it cannot make,
# right after install's own line, and the rest are still made: tower-state's ewarn at boot, switch.sh's line in a
# switch. rc 0; else the last failed install's
tw_skel() (
	rc=0
	while read -r m u g p; do
		case $m in '' | \#*) continue ;; esac
		if [ $# -ge 4 ]; then
			case $p in "$4" | "$4"/*) ;; *) continue ;; esac
		fi
		[ ! -d "$1$p" ] || continue
		install -d -m "$m" -o "$u" -g "$g" "$1$p" < /dev/null || {
			rc=$?
			"$3" "$p"
		}
	done < "$2"
	exit "$rc"
)

# tw_record_file NAME: where a runtime record goes: $TW_VARLOG/toweros/NAME (the directory created) when /var/log is
# the nvme/sys/log dataset, else $TW_RUN/toweros/NAME (lost at the next boot; tower-health reads both)
tw_record_file() {
	if tw_zfs_mounted nvme/sys/log "$TW_VARLOG"; then
		mkdir -p "$TW_VARLOG/toweros"
		echo "$TW_VARLOG/toweros/$1"
	else
		echo "$TW_RUN/toweros/$1"
	fi
}

# cold_verify DIR: drop the page cache (only), then check DIR/SHA256SUMS against the bytes on the medium.
# An empty or missing SHA256SUMS fails, as does one with a line that is no sha256, two blanks and a bare name: GNU's
# sha256sum -c (the image's) skips such a line and exits 0 for the others, busybox's fails.
cold_verify() {
	{ echo 1 > "$TW_PROC/sys/vm/drop_caches"; } 2> /dev/null
	[ -s "$1/SHA256SUMS" ] && ! grep -qv '^[0-9a-f]\{64\}  [A-Za-z0-9._-]\{1,\}$' "$1/SHA256SUMS" || return 1
	(cd "$1" && sha256sum -c SHA256SUMS > /dev/null)
}
