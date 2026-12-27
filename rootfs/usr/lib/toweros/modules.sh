# shellcheck shell=sh
# /usr/lib/toweros/modules.sh: the module engine of the site layer (R171). Sourced after site.sh and sections.sh (the
# caller sources all three; this file sources nothing): it needs sc_* and host_addr/host_iface. POSIX sh (BusyBox
# ash, dash). RECS is a file of sc_parse's records of the site's system.conf; a module is a directory with
# module.conf, files/, perms, render.sh and checks.sh (all but module.conf optional).
# Environment: TW_AWK as site.sh; TW_TMP_ROOT the directory for scratch (default ${TMPDIR:-/tmp}). A module name is
# [a-z][a-z0-9-]*; MODS is "<base modules dir> <site modules dir>", the two separated by a newline (a space also does
# when neither dir holds one). MODLIST is a file of "<name> TAB <dir>" lines (mod_resolve's or mod_all's).
#
# module.conf: sysconf grammar. [module] description; [option NAME] type (default text), default (repeat for a list),
#   required = yes, list = yes, description; [packages] add (words, repeat); [service NAME] runlevel (sysinit|boot|
#   default|shutdown, optional), restart-on (a root path, repeat; mod_records adds the implicit ones); [dataset NAME]
#   mount (a path, canonical: no //, /./ or /../, and no trailing /, /. or /.. but / itself; NAME is nvme/sys/<name>,
#   site.sh's sc_name_ok); [fetch NAME] url, sha256, to, mode (default 0644), version, extract (a tar member; needs
#   extract-sha256), extract-sha256, checksums (the URL of the release's checksums file). Anything else is refused,
#   as is an [option] type site.sh does not know.
#
# layer_put ROOT REL    the one gate for every write into ROOT made outside the chroot. REL is a path under ROOT
#                       (leading slashes ignored). It creates REL's missing parent dirs itself (0755 0:0), walking
#                       them one at a time, and removes an existing symlink at REL, so the caller's write replaces
#                       the link instead of following it. rc 0, the caller then writes ROOT/REL; rc 2 and
#                       "layer: /REL is outside the staged root" when a ".." is in REL or a parent resolves
#                       (readlink -f) to somewhere not under ROOT, which includes a symlink that is absolute
#                       (host-resolved) even when it points inside the root; "layer: /REL: /X is not a directory" when a parent is
#                       something else.
# mod_resolve RECS MODS         "<name> TAB <dir>" per enabled module, in system.conf order. rc 2: "layer: [module
#                       X]: no such module", "layer: modules/X: an upstream module has this name" (a site module
#                       named like an upstream one, enabled or not).
# mod_all MODS          "<name> TAB <dir>" per module of MODS, enabled or not (a dir holding a module.conf): the
#                       upstream ones, then the site's, each set in name order (LC_ALL=C). rc 2 as mod_resolve for a
#                       site module named like an upstream one.
# mod_env RECS NAME MODCONF EPOCH   OPT_<name>='<value>' lines ("-" is "_"; a list's values joined by newlines; the
#                       default when the site gives none), then OPT__epoch; safe to eval.
# mod_packages MODLIST          the union of MODLIST's modules' [packages] add words, sorted, one per line. rc 2 when a
#                       module.conf is refused.
# mod_decls SCHEMA MODLIST       site.sh's declarations of a system.conf: SCHEMA's, then each module's of MODLIST
#                       (mod_resolve's lines), for sc_validate. rc 2 when one fails, after every module was read.
# mod_apply RECS NAME DIR ROOT EPOCH [MODES]   into ROOT, in order, every write through layer_put: files/ (0:0, symlinks
#                       as links; MODES exec, the default: 0644 or 0755 by the exec bit; plain: 0644 whatever the mode,
#                       layer-build's for a site's own module, since a stick's FAT keeps no modes), then perms ("MODE
#                       PATH", config/perms's format; the path must exist and not be a link), with {{opt}},
#                       {{host.name}}, {{host.addr}}, {{host.iface}} replaced in every file that has a {{ (a list option
#                       joined by spaces; an unknown placeholder is refused, naming the file); render.sh as `chroot ROOT
#                       /bin/sh /tmp/.render.sh` with only PATH, LAYER=/ and OPT_* (dev/null is made a character device
#                       for the run when ROOT lacks it; both are removed after, even on a failure); runlevel links
#                       etc/runlevels/<rl>/<svc> -> /etc/init.d/<svc>; each [dataset] as "<name> <mount>" appended to
#                       usr/share/toweros/state-mounts. A refusal mid-way leaves what was written: the caller discards
#                       the staged root. A module's [fetch]es are not its layer's: the base carries every module's
#                       (mod_fetch_all).
# mod_fetch_all ROOT MODS CACHE   every [fetch] of every module of MODS (mod_all's, enabled or not) laid into ROOT
#                       from CACHE/<sha256>, checked against its sha256 (with extract, the tar member and its
#                       extract-sha256), at its `to` through layer_put, its mode (default 0644), 0:0; the build's base
#                       (image.sh). Every module.conf is read, and its pins listed (mod_pins), before anything is
#                       written. rc 0; 2 refused, nothing written (a module.conf refused, a site module named like an
#                       upstream one, two fetches to one `to`, ROOT is /); 1 a cache miss ("layer: module M: fetch F:
#                       URL is not in the cache"), a file that is not its pin, or a write failed.
# mod_pins MODS         one "MODULE TAB FETCH TAB TO TAB SHA256 TAB MODE" line per [fetch] of every module of MODS
#                       (mod_all's set and order): SHA256 the laid file's (extract-sha256 when the module extracts a
#                       member, else sha256), MODE as stat's %a (the module's mode, default 0644, without its leading
#                       zero). A `to` is unique across every module: the base carries them all. rc 0; 2 refused, every
#                       problem on stderr (a module.conf refused, a clash, and per `to` named twice "layer: modules A
#                       and B both fetch to /X" or "layer: module A fetches to /X twice"); 1 a scratch file failed.
# mod_pins_check ROOT MODS   every pin of mod_pins MODS is in ROOT as mod_fetch_all lays it: at its `to` a plain file
#                       (not a link), under no parent that leads out of ROOT, with its SHA256, its mode and 0:0. The
#                       base's own check (check.sh class 3) and the layer's (layer_checks (e)), which a host build
#                       runs: a site may not replace any module's fetched file, enabled or not. One line per miss on
#                       stdout: "module M: fetch F: TO is a link | sits under a link out of the root | is missing | is
#                       not the pinned SHA256 | is U:G:MODE, not 0:0:MODE"; before anything is read, "modules: /DIR
#                       is a link or sits under one out of the root" for a MODS dir under ROOT that leads out of it,
#                       and "module M: PATH is a link" for a module dir or module.conf that is one (paths under ROOT
#                       shown from ROOT). rc 0 none; 1 a miss; 2 refused as mod_pins (its lines on stderr). Reads only.
# mod_checks RECS NAME DIR ROOT [LABEL]   in a subshell, R=ROOT M=DIR, OPT_*, has and a fail that prints "check:
#                       FAIL LABEL: ..." (LABEL default "module NAME"), sources DIR/checks.sh (if any) and calls
#                       checks. rc 1 when a fail ran, else 0. A DIR without module.conf (the site's own dir) has
#                       no options: no OPT_* beyond OPT__epoch.
# mod_records NAME DIR [ROOT]   the manifest's records: "service RL SVC" (a [service] with a runlevel); per
#                       [service SVC], "restart NAME SVC PATH" for each restart-on PATH (a switch reloads SVC when its
#                       init script offers a reload, else restarts it), then "restart-full NAME SVC PATH" for what its
#                       start reads, a full restart, never a reload: /etc/init.d/SVC, then what openrc-run.sh may
#                       source (for a dotted SVC, a multiplexed B.X, /etc/conf.d/B.RUNLEVEL or else /etc/conf.d/B;
#                       then /etc/conf.d/SVC.RUNLEVEL or else /etc/conf.d/SVC): /etc/conf.d/B and each B.*, then
#                       /etc/conf.d/SVC and each SVC.*, any runlevel's, sorted, each when DIR/files/ lays it (a file
#                       or a link) or, given the staged ROOT (layer-build's: the base with the layer over it), when
#                       ROOT holds it, however it got there (a render.sh's write, the site's rootfs/, the base) and
#                       whether the layer carries it or not: a switch acts on a record only when it writes the path,
#                       so one the layer does not change costs nothing. None for a [fetch]'s `to` (the base lays
#                       every module's, mod_fetch_all, and mod_pins_check refuses a layer that differs there: only a
#                       new base changes it, which takes a reboot); no restart-full for an SVC of site.sh's
#                       SC_NEVER_LIVE (a live switch never restarts it, and refuses a restart record of one whose path
#                       it writes) or for sshd (a switch only ever reloads it); each PATH once per SVC and word, in
#                       that order;
#                       "fetch NAME VERSION TO SHA256 EXTRACT-SHA256|-" (a missing version is "-").
# has [-k] FILE ERE...  rc 0 when every ERE matches a line of FILE (comments dropped, blanks squeezed; with -k, FILE
#                       is a modprobe.d file and its lines are modprobe_lines'); on a miss prints the ERE and returns
#                       1; a missing FILE prints "missing", rc 1 (build/check.sh's has).
# modprobe_lines FILE...   each FILE's lines as kmod 34 reads a modprobe.d file (libkmod-config.c; each rule measured
#                       with the image's kmod 34.2), one file at a time: a \ at a line's end joins the next line (a
#                       comment's too), a \ before another character is dropped (the character kept); then a line that
#                       is empty or whose first character is # is none (a # elsewhere is a word kmod passes on); words
#                       split on blanks and tabs alone (a CR stays in its word). A line is printed only when kmod takes
#                       it: alias (two names), blacklist (one), options, install, remove, softdep or weakdep (a name
#                       and more: one blank or tab ends the name, and any byte after it is more, blanks alone too,
#                       printed as the name with no word after it: `install softdog` and two blanks is a command kmod
#                       runs), its module names with each - made _ outside [ ] (kmod's underscores); a ] outside
#                       brackets or an open [ refuses the line, as an unknown command or a missing word does. Printed
#                       with one space between words, and only the words kmod reads of alias and blacklist. rc of awk.
# rc 0 done; 2 refused with a "layer: ..." line on stderr; 1 a write or a scratch file failed.
# Environment, tests only: TW_SETSID (default setsid) the command that makes render.sh a session leader; TW_PROCFS
# (default /proc) where the reaper reads processes.
# Threat model: module code (render.sh, checks.sh) is trusted like any build script. The chroot, the gate and the
# reaper stop mistakes: an absolute path, a forgotten background daemon, a planted link. They do not stop a process
# that deliberately both leaves render.sh's session and chroots out of ROOT, nor root breaking the chroot. A rebuild
# run as root on the host itself could add a PID namespace; the build runs with default capabilities, which have no
# CAP_SYS_ADMIN for one. mod_apply refuses a ROOT that is /.
# Precondition (the reaper): PID 1 reaps orphans. A process render.sh leaves that has already exited is a zombie
# reparented to PID 1, and until it is reaped it keeps render.sh's process group alive, which the reaper's first group
# kill counts as left behind (a spurious refusal). In the build, PID 1 is image.sh's shell in the builder container,
# which reaps every child while it waits on a plain command: run mod_apply (and layer-build) as one, never inside
# $(…) or a pipeline, where that shell reads output instead of waiting.

_mod_tab=$(printf '\t')
_mod_nl='
'

# has [-k] FILE ERE...
has() {
	_h_k=0
	[ "$1" != -k ] || { _h_k=1; shift; }
	_h_f=$1
	shift
	[ -f "$_h_f" ] || { echo "missing"; return 1; }
	for _h_re; do
		if [ "$_h_k" = 1 ]; then
			modprobe_lines "$_h_f"
		else
			sed -e 's/#.*//' -e 's/[[:space:]][[:space:]]*/ /g' -e 's/^ //' -e 's/ $//' "$_h_f"
		fi | grep -Eq -- "$_h_re" || { echo "$_h_re"; return 1; }
	done
}

# modprobe_lines FILE...: the program is _mod_kmod_awk, which layer-checks.sh's base policy runs through find -exec
# too. kname is kmod's underscores (an empty name: the line is refused), kline the logical line l as kmod takes it:
# r is kmod's rest (strtok_r's "\0" after the name), whatever follows the one blank or tab that ends the name, decided
# before the trailing blanks are trimmed: a rest of blanks alone is still one (an install's command kmod runs).
modprobe_lines() { awk "$_mod_kmod_awk" "$@"; }
# shellcheck disable=SC2016 # awk's program: its $0 is awk's
_mod_kmod_awk='
function kname(s, r, i, n, c, k) {
	r = ""
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (c == "]") return ""
		if (c == "[") {
			if (!(k = index(substr(s, i), "]"))) return ""
			c = substr(s, i, k)
			i += k - 1
		} else if (c == "-") c = "_"
		r = r c
	}
	return r
}
function kline(t, n, w, i, a, r) {
	if (l == "" || substr(l, 1, 1) == "#") return
	t = l
	sub(/^[ \t]+/, "", t)
	r = match(t, /^[^ \t]+[ \t]+[^ \t]+[ \t]/) && RLENGTH < length(t)
	sub(/[ \t]+$/, "", t)
	n = split(t, w, /[ \t]+/)
	if (w[1] == "blacklist") a = 2
	else if (w[1] ~ /^(alias|options|install|remove|softdep|weakdep)$/) a = 3
	else return
	if (n == 2 && a == 3 && w[1] != "alias" && r) a = 2
	if (n < a || (w[2] = kname(w[2])) == "" || (w[1] == "alias" && (w[3] = kname(w[3])) == "")) return
	if (w[1] == "blacklist" || w[1] == "alias") n = a
	t = w[1]
	for (i = 2; i <= n; i++) t = t " " w[i]
	print t
}
FNR == 1 { if (j) kline(); l = ""; j = 0 }
{
	j = 0
	n = length($0)
	for (i = 1; i <= n; i++) {
		c = substr($0, i, 1)
		if (c == "\\") {
			if (i == n) { j = 1; break }
			c = substr($0, ++i, 1)
		}
		l = l c
	}
	if (j) next
	kline()
	l = ""
}
END { if (j) kline() }'

# ------------------------------------------------------------------------------------------- the gate

_lay_out() { echo "layer: /$1 is outside the staged root" >&2; return 2; }

# _lay_walk ROOT REL: the checks and the missing parents of layer_put, without touching REL itself. Sets _lay_dir to
# the resolved parent dir and _lay_base to REL's last name.
_lay_walk() {
	_lw_root=$(readlink -f "$1") || { echo "layer: $1: no such root" >&2; return 2; }
	_lw_rel=$2
	while [ "${_lw_rel#/}" != "$_lw_rel" ]; do _lw_rel=${_lw_rel#/}; done
	_lw_pre=${_lw_root%/}
	case $_lw_rel in
	"" | . | .. | */. | */..) _lay_out "$_lw_rel"; return ;;
	esac
	_lay_base=${_lw_rel##*/}
	case $_lw_rel in */*) _lw_par=${_lw_rel%/*} ;; *) _lw_par= ;; esac
	_lay_dir=$_lw_root
	_lw_ifs=$IFS
	case $- in *f*) _lw_f=1 ;; *) _lw_f=0 ;; esac
	set -f
	IFS=/
	# shellcheck disable=SC2086 # split on /
	set -- $_lw_par
	IFS=$_lw_ifs
	[ "$_lw_f" -eq 1 ] || set +f
	for _lw_c; do
		case $_lw_c in
		"" | .) continue ;;
		..) _lay_out "$_lw_rel"; return ;;
		esac
		_lw_n=$_lay_dir/$_lw_c
		if [ -L "$_lw_n" ]; then
			_lw_r=$(readlink -f "$_lw_n") || { _lay_out "$_lw_rel"; return; }
			case $_lw_r in "$_lw_pre" | "$_lw_pre"/*) ;; *) _lay_out "$_lw_rel"; return ;; esac
			[ -d "$_lw_r" ] || { echo "layer: /$_lw_rel: /$_lw_c is not a directory" >&2; return 2; }
			_lay_dir=$_lw_r
		elif [ -d "$_lw_n" ]; then
			_lay_dir=$_lw_n
		elif [ -e "$_lw_n" ]; then
			echo "layer: /$_lw_rel: /$_lw_c is not a directory" >&2
			return 2
		else
			mkdir "$_lw_n" && chmod 0755 "$_lw_n" && chown 0:0 "$_lw_n" || return 1
			_lay_dir=$_lw_n
		fi
	done
	return 0
}

layer_put() {
	_lay_walk "$1" "$2" || return
	[ -L "$_lay_dir/$_lay_base" ] && { rm -f "$_lay_dir/$_lay_base" || return 1; }
	return 0
}

# ------------------------------------------------------------------------------------------- module.conf

_mod_scratch() { mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/modules.XXXXXX"; }

# _mod_decls: the declarations of a module.conf (site.sh's format)
_mod_decls() {
	_d() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7"; }
	_d module no - '' '' '' ''
	_d module no description optional one text ''
	_d option yes - '' '' '' ''
	_d option yes type optional one text ''
	_d option yes default optional list text ''
	_d option yes required optional one enum:yes,no ''
	_d option yes list optional one enum:yes,no ''
	_d option yes description optional one text ''
	_d packages no - '' '' '' ''
	_d packages no add optional list words ''
	_d service yes - '' '' '' ''
	_d service yes runlevel optional one enum:sysinit,boot,default,shutdown ''
	_d service yes restart-on optional list path ''
	_d dataset yes - '' '' '' ''
	_d dataset yes mount required one path ''
	_d fetch yes - '' '' '' ''
	_d fetch yes url required one text ''
	_d fetch yes sha256 required one text ''
	_d fetch yes to required one path ''
	_d fetch yes mode optional one text ''
	_d fetch yes version optional one text ''
	_d fetch yes extract optional one text ''
	_d fetch yes extract-sha256 optional one text ''
	_d fetch yes checksums optional one text ''
}

# _mod_load DIR TMP: DIR/module.conf parsed into TMP/mc.recs and validated. rc 2 with every problem on stderr.
_mod_load() {
	_ml_f=$1/module.conf
	_ml_m=$(basename "$1")
	[ -f "$_ml_f" ] || { echo "layer: $_ml_f: no such file" >&2; return 2; }
	sc_parse "$_ml_f" > "$2/mc.recs" 2> "$2/mc.err" || { sed "s/^/layer: /" "$2/mc.err" >&2; return 2; }
	_mod_decls > "$2/mc.decls"
	sc_validate "$2/mc.recs" "$2/mc.decls" "layer: $_ml_f" || return 2
	_ml_bad=0
	for _ml_o in $(sc_names "$2/mc.recs" option); do
		if [ "$(sc_get "$2/mc.recs" option "$_ml_o" default | wc -l)" -gt 1 ] && [ "$(sc_one "$2/mc.recs" option "$_ml_o" list)" != yes ]; then
			echo "layer: $_ml_f: module $_ml_m: [option $_ml_o] default: given twice (the option is not a list)" >&2
			_ml_bad=1
		fi
		_ml_t=$(sc_one "$2/mc.recs" option "$_ml_o" type)
		[ -n "$_ml_t" ] || continue
		if sc_type_ok "$_ml_t" "" 2>&1 | grep -q 'unknown type'; then
			echo "layer: $_ml_f: module $_ml_m: [option $_ml_o] type: unknown type '$_ml_t'" >&2
			_ml_bad=1
		fi
	done
	for _ml_o in $(sc_names "$2/mc.recs" fetch); do
		_ml_x=$(sc_one "$2/mc.recs" fetch "$_ml_o" extract)
		[ -z "$_ml_x" ] || [ -n "$(sc_one "$2/mc.recs" fetch "$_ml_o" extract-sha256)" ] ||
			{ echo "layer: $_ml_f: [fetch $_ml_o] extract-sha256: missing (required with extract)" >&2; _ml_bad=1; }
		for _ml_k in sha256 extract-sha256; do
			_ml_v=$(sc_one "$2/mc.recs" fetch "$_ml_o" $_ml_k)
			[ -z "$_ml_v" ] || printf '%s\n' "$_ml_v" | LC_ALL=C grep -Eqx '[0-9a-f]{64}' ||
				{ echo "layer: $_ml_f: [fetch $_ml_o] $_ml_k: '$_ml_v' is not a sha256" >&2; _ml_bad=1; }
		done
		for _ml_k in to version; do
			_ml_v=$(sc_one "$2/mc.recs" fetch "$_ml_o" $_ml_k)
			case $_ml_v in *[[:space:]]*)
				echo "layer: $_ml_f: [fetch $_ml_o] $_ml_k: '$_ml_v' holds whitespace (the manifest record is space-separated)" >&2
				_ml_bad=1
				;;
			esac
		done
		_ml_v=$(sc_one "$2/mc.recs" fetch "$_ml_o" mode)
		[ -z "$_ml_v" ] || printf '%s\n' "$_ml_v" | LC_ALL=C grep -Eqx '[0-7]{3,4}' ||
			{ echo "layer: $_ml_f: [fetch $_ml_o] mode: '$_ml_v' is not an octal mode" >&2; _ml_bad=1; }
	done
	# a mountpoint as the mount table shows it: bless's L2, tower-state and the switch match it against
	# /proc/self/mounts (their trailing-slash trim stays, a second guard); and one word: state-mounts is
	# space-separated, its readers take the first word after the dataset, and the table shows a blank as \040
	for _ml_o in $(sc_names "$2/mc.recs" dataset); do
		_ml_v=$(sc_one "$2/mc.recs" dataset "$_ml_o" mount)
		case $_ml_v in
		*[[:space:]]*)
			printf '%s\n' "layer: $_ml_f: [dataset $_ml_o] mount: '$_ml_v' holds whitespace (state-mounts is space-separated, and the mount table shows a blank as \\040)" >&2
			_ml_bad=1
			;;
		*//* | */./* | */../* | */. | */.. | ?*/)
			echo "layer: $_ml_f: [dataset $_ml_o] mount: '$_ml_v' is not canonical (no //, /./, /../, trailing /, /. or /..): the mount table would show another path" >&2
			_ml_bad=1
			;;
		esac
	done
	[ "$_ml_bad" -eq 0 ] || return 2
}

# ------------------------------------------------------------------------------------------- resolve, env, packages

# _mod_dirs MODS: sets _md_base and _md_site
_mod_dirs() {
	case $1 in
	*"$_mod_nl"*) _md_base=${1%%"$_mod_nl"*}; _md_site=${1#*"$_mod_nl"} ;;
	*) _md_base=${1%% *}; _md_site=${1#* } ;;
	esac
}

# _mod_clash: rc 2 and mod_resolve's line when a site module dir (_md_site, _mod_dirs's) has an upstream one's name
_mod_clash() {
	for _mcl_s in "$_md_site"/*; do
		[ -d "$_mcl_s" ] || continue
		[ ! -d "$_md_base/${_mcl_s##*/}" ] || { echo "layer: modules/${_mcl_s##*/}: an upstream module has this name" >&2; return 2; }
	done
}

mod_resolve() {
	_mod_dirs "$2"
	_mr_out=
	_mod_clash || return 2
	# a here-document, not $(…) in a for list: [module *] is refused as itself, never glob-expanded into a name that exists
	while IFS= read -r _mr_n; do
		[ -n "$_mr_n" ] || continue
		sc_name_ok module "$_mr_n" || { echo "layer: [module $_mr_n]: bad name" >&2; return 2; }
		if [ -f "$_md_base/$_mr_n/module.conf" ]; then _mr_d=$_md_base/$_mr_n
		elif [ -f "$_md_site/$_mr_n/module.conf" ]; then _mr_d=$_md_site/$_mr_n
		else echo "layer: [module $_mr_n]: no such module" >&2; return 2
		fi
		_mr_out="$_mr_out$_mr_n$_mod_tab$_mr_d$_mod_nl"
	done <<EOT
$(sc_names "$1" module)
EOT
	printf '%s' "$_mr_out"
}

# _mod_q VALUE: VALUE single-quoted for sh
_mod_q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

mod_env() {
	_me_d=$(sc_decls_module "$3" "$2") || return 2
	_me_t=$(_mod_scratch) || return 1
	sc_parse "$3" > "$_me_t/recs" || { rm -rf "$_me_t"; return 2; }
	printf '%s\n' "$_me_d" | while IFS=$_mod_tab read -r _me_k _me_i _me_key _me_need _me_card _me_type _me_def; do
		[ -n "$_me_key" ] || continue
		if [ "$_me_card" = list ]; then
			_me_v=$(sc_get "$1" module "$2" "$_me_key")
			[ -n "$_me_v" ] || _me_v=$(sc_get "$_me_t/recs" option "$_me_key" default)
		else
			_me_v=$(sc_one "$1" module "$2" "$_me_key")
			[ -n "$_me_v" ] || _me_v=$(sc_one "$_me_t/recs" option "$_me_key" default)
		fi
		printf 'OPT_%s=%s\n' "$(printf '%s' "$_me_key" | tr - _)" "$(_mod_q "$_me_v")"
	done
	rm -rf "$_me_t"
	printf 'OPT__epoch=%s\n' "$(_mod_q "$4")"
}

mod_all() {
	_mod_dirs "$1"
	_mod_clash || return 2
	for _mal_d in "$_md_base" "$_md_site"; do
		for _mal_m in "$_mal_d"/*; do
			[ -f "$_mal_m/module.conf" ] && printf '%s\t%s\n' "${_mal_m##*/}" "$_mal_m"
		done | LC_ALL=C sort
	done
	return 0
}

mod_packages() {
	_mp_t=$(_mod_scratch) || return 1
	if (
		while IFS=$_mod_tab read -r _mp_n _mp_d; do
			[ -n "$_mp_n" ] || continue
			_mod_load "$_mp_d" "$_mp_t" || exit 2
			sc_get "$_mp_t/mc.recs" packages - add | tr ' ' '\n' | sed '/^$/d'
		done < "$1"
	) > "$_mp_t/words"; then
		LC_ALL=C sort -u "$_mp_t/words"
		_mp_rc=0
	else
		_mp_rc=2
	fi
	rm -rf "$_mp_t"
	return $_mp_rc
}

mod_decls() {
	sc_decls_schema "$1" || return 2
	_mdc_bad=0
	while IFS=$_mod_tab read -r _mdc_n _mdc_d; do
		[ -n "$_mdc_n" ] || continue
		sc_decls_module "$_mdc_d/module.conf" "$_mdc_n" || _mdc_bad=1
	done < "$2"
	[ "$_mdc_bad" -eq 0 ] || return 2
}

# ------------------------------------------------------------------------------------------- apply

# _mod_tpl SRC DEST NAME-for-messages: SRC with its {{...}} replaced, into DEST. The values come from the
# TW_TPL_* environment (never -v: awk would read backslash escapes in them). rc 2 on an unknown placeholder.
_mod_tpl() {
	_mt_nonl=0
	[ -z "$(tail -c 1 "$1")" ] || _mt_nonl=1
	# shellcheck disable=SC2016,SC2086 # the awk program; TW_AWK may be a command and a word
	TW_TPL__file=$3 TW_TPL__nonl=$_mt_nonl LC_ALL=C ${TW_AWK:-awk} '
	function expand(s,   out, a, b, k, e) {
		out = ""
		while ((a = index(s, "{{")) > 0) {
			b = index(substr(s, a + 2), "}}")
			if (b == 0)
				break
			k = substr(s, a + 2, b - 1)
			e = ""
			if (k ~ /^host\.(name|addr|iface)$/)
				e = "TW_TPL__host_" substr(k, 6)
			else if (k ~ /^[a-z][a-z0-9-]*$/) {
				e = k
				gsub(/-/, "_", e)
				e = "TW_TPL_" e
			}
			if (e == "" || !(e in ENVIRON)) {
				printf "layer: %s: unknown placeholder {{%s}}\n", ENVIRON["TW_TPL__file"], k > "/dev/stderr"
				bad = 1
				exit 2
			}
			out = out substr(s, 1, a - 1) ENVIRON[e]
			s = substr(s, a + b + 3)
		}
		return out s
	}
	NR > 1 { print prev }
	{ prev = expand($0) }
	END { if (!bad && NR > 0) printf "%s%s", prev, (ENVIRON["TW_TPL__nonl"] == "1") ? "" : "\n" }' "$1" > "$2"
}

# _mod_write SRC ROOT REL MODE: SRC copied to ROOT/REL through the gate, MODE, 0:0
_mod_write() {
	layer_put "$2" "$3" || return
	rm -f "$_lay_dir/$_lay_base" && cat "$1" > "$_lay_dir/$_lay_base" && chmod "$4" "$_lay_dir/$_lay_base" &&
		chown 0:0 "$_lay_dir/$_lay_base" || return 1
}

# _mod_dir ROOT REL: REL is a dir in ROOT (made 0755 0:0 when missing). Unlike layer_put it never removes a link at
# REL, and leaves one alone: it writes nothing there, and a file below it meets layer_put's gate (a link out is
# refused there, naming the file; a planted link must not be healed away).
_mod_dir() {
	_lay_walk "$1" "$2" || return
	_mdr_t=$_lay_dir/$_lay_base
	[ ! -L "$_mdr_t" ] || return 0
	if [ -d "$_mdr_t" ]; then
		:
	elif [ -e "$_mdr_t" ]; then
		echo "layer: /${2#/} is not a directory" >&2
		return 2
	else
		mkdir "$_mdr_t" && chmod 0755 "$_mdr_t" && chown 0:0 "$_mdr_t" || return 1
	fi
}

# _mod_lay SRC ROOT PREFIX TMP MODES [TPL]: SRC's tree into ROOT/PREFIX (PREFIX empty: ROOT itself), every write
# through the gate: files 0644, or 0755 with an exec bit unless MODES is plain (SRC's modes ignored), dirs it makes
# 0755, all 0:0, links as links. With TPL, a text file holding a {{ is templated first (_mod_tpl), named TPL/<its path
# under SRC> in a refusal. Also layer-build's, plain, for the site's rootfs/ and its own copy.
_mod_lay() {
	[ -d "$1" ] || return 0
	(cd "$1" && find . -print | sed '1d; s|^\./||' | LC_ALL=C sort) > "$4/lay.lst" || return 1
	[ -z "$3" ] || _mod_dir "$2" "$3" || return
	while IFS= read -r _ml_rel; do
		_ml_src=$1/$_ml_rel
		_ml_dst=${3:+$3/}$_ml_rel
		if [ -L "$_ml_src" ]; then
			layer_put "$2" "$_ml_dst" || return
			ln -s "$(readlink "$_ml_src")" "$_lay_dir/$_lay_base" || return 1
		elif [ -d "$_ml_src" ]; then
			_mod_dir "$2" "$_ml_dst" || return
		elif [ -f "$_ml_src" ]; then
			if [ "$5" != plain ] && [ -x "$_ml_src" ]; then _ml_mode=0755; else _ml_mode=0644; fi
			# shellcheck disable=SC2094 # reads the same file twice, writes none
			# a file with a NUL byte is binary: copied verbatim, never templated (awk would turn the NULs into newlines)
			if [ -n "$6" ] && grep -qF '{{' "$_ml_src" && tr -d '\000' < "$_ml_src" | cmp -s - "$_ml_src"; then
				_mod_tpl "$_ml_src" "$4/tpl.out" "$6/$_ml_rel" || return 2
				_mod_write "$4/tpl.out" "$2" "$_ml_dst" "$_ml_mode" || return
			else
				_mod_write "$_ml_src" "$2" "$_ml_dst" "$_ml_mode" || return
			fi
		else
			echo "layer: $_ml_src: not a file, a directory or a link" >&2
			return 2
		fi
	done < "$4/lay.lst"
}

# _mod_files DIR ROOT TMP MODES: step 1
_mod_files() { _mod_lay "$1/files" "$2" "" "$3" "$4" files; }

# _mod_perms DIR ROOT: step 1's last part; the last line counts without its newline too (a hand-written file)
_mod_perms() {
	[ -f "$1/perms" ] || return 0
	while read -r _mpm_mode _mpm_path || [ -n "$_mpm_mode" ]; do
		case $_mpm_mode in "" | \#*) continue ;; esac
		printf '%s\n' "$_mpm_mode" | LC_ALL=C grep -Eqx '[0-7]{3,4}' || { echo "layer: $1/perms: '$_mpm_mode' is not an octal mode" >&2; return 2; }
		_lay_walk "$2" "$_mpm_path" || return
		_mpm_t=$_lay_dir/$_lay_base
		if [ -L "$_mpm_t" ] || [ ! -e "$_mpm_t" ]; then
			echo "layer: $1/perms: /${_mpm_path#/} is not in the staged root (or is a link)" >&2
			return 2
		fi
		chmod "$_mpm_mode" "$_mpm_t" || return 1
	done < "$1/perms"
}

# _mod_fetch MODULE NAME RECS ROOT CACHE TMP: mod_fetch_all's for one [fetch NAME] of MODULE (RECS its module.conf's
# records). rc 0; 1 a cache miss, a file that is not its pin, a write failed; layer_put's 2 at a gate refusal.
_mod_fetch() {
	_mf_p="layer: module $1: fetch $2:"
	_mf_url=$(sc_one "$3" fetch "$2" url)
	_mf_sha=$(sc_one "$3" fetch "$2" sha256)
	_mf_to=$(sc_one "$3" fetch "$2" to)
	_mf_md=$(sc_one "$3" fetch "$2" mode)
	_mf_x=$(sc_one "$3" fetch "$2" extract)
	_mf_xs=$(sc_one "$3" fetch "$2" extract-sha256)
	_mf_c=$5/$_mf_sha
	[ -f "$_mf_c" ] || { echo "$_mf_p $_mf_url is not in the cache" >&2; return 1; }
	[ "$(sha256sum "$_mf_c" | cut -d' ' -f1)" = "$_mf_sha" ] ||
		{ echo "$_mf_p $_mf_c does not match sha256 $_mf_sha" >&2; return 1; }
	if [ -n "$_mf_x" ]; then
		tar -xOf "$_mf_c" "$_mf_x" > "$6/fetched" 2> /dev/null || { echo "$_mf_p $_mf_x is not in $_mf_c" >&2; return 1; }
		[ "$(sha256sum "$6/fetched" | cut -d' ' -f1)" = "$_mf_xs" ] ||
			{ echo "$_mf_p $_mf_x does not match extract-sha256 $_mf_xs" >&2; return 1; }
		_mod_write "$6/fetched" "$4" "$_mf_to" "${_mf_md:-0644}"
	else
		_mod_write "$_mf_c" "$4" "$_mf_to" "${_mf_md:-0644}"
	fi
}

# _mod_pin_lines NAME RECS: mod_pins' lines for one module, RECS its loaded module.conf
_mod_pin_lines() {
	for _mpl_f in $(sc_names "$2" fetch); do
		_mpl_s=$(sc_one "$2" fetch "$_mpl_f" extract-sha256)
		[ -n "$_mpl_s" ] || _mpl_s=$(sc_one "$2" fetch "$_mpl_f" sha256)
		_mpl_m=$(sc_one "$2" fetch "$_mpl_f" mode)
		printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$_mpl_f" "$(sc_one "$2" fetch "$_mpl_f" to)" "$_mpl_s" \
			"$(printf '%s\n' "${_mpl_m:-0644}" | sed 's/^0*\(.\)/\1/')"
	done
}

# _mod_pin_dups PINS: rc 2 and one stderr line per later fetch whose `to` an earlier one names; 1 awk failed
_mod_pin_dups() {
	awk -F '\t' '($3 in at) {
		if (at[$3] == $1) print "layer: module " $1 " fetches to " $3 " twice"
		else print "layer: modules " at[$3] " and " $1 " both fetch to " $3
		next
	} { at[$3] = $1 }' "$1" > "$1.dup" || return 1
	[ -s "$1.dup" ] || return 0
	cat "$1.dup" >&2
	return 2
}

mod_pins() {
	_mpn_t=$(_mod_scratch) || return 1
	( _mod_pins "$1" "$_mpn_t" )
	_mpn_rc=$?
	rm -rf "$_mpn_t"
	return $_mpn_rc
}
# _mod_pins MODS TMP
_mod_pins() {
	mod_all "$1" > "$2/all" || return 2
	set -f
	: > "$2/pins"
	_mpn_i=0
	while IFS=$_mod_tab read -r _mpn_n _mpn_d; do
		_mpn_i=$((_mpn_i + 1))
		mkdir "$2/$_mpn_i" || return 1
		_mod_load "$_mpn_d" "$2/$_mpn_i" || return 2
		_mod_pin_lines "$_mpn_n" "$2/$_mpn_i/mc.recs" >> "$2/pins" || return 1
	done < "$2/all"
	_mod_pin_dups "$2/pins" || return $?
	cat "$2/pins"
}

# _mod_in RESOLVED-ROOT PATH: PATH resolves inside the root, or does not exist
_mod_in() {
	_mi_r=$(readlink -f "$2" 2> /dev/null) || return 0
	case $_mi_r in "$1" | "$1"/*) return 0 ;; esac
	return 1
}

# _mod_shown ROOT PATH: PATH from ROOT when it is under ROOT, else PATH
_mod_shown() {
	case $2 in "$1"/*) printf '%s\n' "${2#"$1"}" ;; *) printf '%s\n' "$2" ;; esac
}

mod_pins_check() {
	_mpc_t=$(_mod_scratch) || return 1
	( _mod_pins_check "$1" "$2" "$_mpc_t" )
	_mpc_rc=$?
	rm -rf "$_mpc_t"
	return $_mpc_rc
}
# _mod_pins_check ROOT MODS TMP
_mod_pins_check() {
	_mpc_rr=$(cd "$1" && pwd -P) || return 1
	set +f
	_mod_dirs "$2"
	_mpc_bad=0
	for _mpc_d in "$_md_base" "$_md_site"; do
		case $_mpc_d in
		"$1"/*)
			if [ -L "$_mpc_d" ] || ! _mod_in "$_mpc_rr" "$_mpc_d"; then
				echo "modules: $(_mod_shown "$1" "$_mpc_d") is a link or sits under one out of the root"
				_mpc_bad=1
				continue
			fi
			;;
		esac
		for _mpc_m in "$_mpc_d"/*; do
			for _mpc_x in "$_mpc_m" "$_mpc_m/module.conf"; do
				[ -L "$_mpc_x" ] || continue
				echo "module ${_mpc_m##*/}: $(_mod_shown "$1" "$_mpc_x") is a link"
				_mpc_bad=1
			done
		done
	done
	[ "$_mpc_bad" -eq 0 ] || return 1
	mod_pins "$2" > "$3/pins" || return 2
	while IFS=$_mod_tab read -r _mpc_m _mpc_f _mpc_to _mpc_s _mpc_md; do
		_mpc_rel=${_mpc_to#/} _mpc_p="module $_mpc_m: fetch $_mpc_f: $_mpc_to"
		if [ -L "$1/$_mpc_rel" ]; then
			echo "$_mpc_p is a link"
		elif ! _mod_in "$_mpc_rr" "$1/${_mpc_rel%/*}"; then
			echo "$_mpc_p sits under a link out of the root"
		elif [ ! -f "$1/$_mpc_rel" ]; then
			echo "$_mpc_p is missing"
		else
			[ "$(sha256sum < "$1/$_mpc_rel" | cut -d' ' -f1)" = "$_mpc_s" ] || echo "$_mpc_p is not the pinned $_mpc_s"
			_mpc_o=$(stat -c %u:%g:%a "$1/$_mpc_rel")
			[ "$_mpc_o" = "0:0:$_mpc_md" ] || echo "$_mpc_p is $_mpc_o, not 0:0:$_mpc_md"
		fi
	done < "$3/pins" > "$3/out"
	cat "$3/out"
	[ ! -s "$3/out" ] || return 1
}

mod_fetch_all() {
	_mF_t=$(_mod_scratch) || return 1
	( _mod_fetch_all "$1" "$2" "$3" "$_mF_t" )
	_mF_rc=$?
	rm -rf "$_mF_t"
	return $_mF_rc
}
# _mod_fetch_all ROOT MODS CACHE TMP: every module.conf read into TMP/<n>/ and its pins listed first (a `to` named
# twice is refused), then the files laid
_mod_fetch_all() {
	[ "$(readlink -f "$1")" != / ] || { echo "layer: mod_fetch_all: the root is /, refused" >&2; return 2; }
	mod_all "$2" > "$4/all" || return 2
	set -f
	: > "$4/pins"
	_mfa_i=0
	while IFS=$_mod_tab read -r _mfa_n _mfa_d; do
		_mfa_i=$((_mfa_i + 1))
		mkdir "$4/$_mfa_i" || return 1
		_mod_load "$_mfa_d" "$4/$_mfa_i" || return 2
		_mod_pin_lines "$_mfa_n" "$4/$_mfa_i/mc.recs" >> "$4/pins" || return 1
	done < "$4/all"
	_mod_pin_dups "$4/pins" || return $?
	_mfa_i=0
	while IFS=$_mod_tab read -r _mfa_n _mfa_d; do
		_mfa_i=$((_mfa_i + 1))
		for _mfa_f in $(sc_names "$4/$_mfa_i/mc.recs" fetch); do
			_mod_fetch "$_mfa_n" "$_mfa_f" "$4/$_mfa_i/mc.recs" "$1" "$3" "$4" || return 1
		done
	done < "$4/all"
}

# _mod_reap ROOT SID: after render.sh (the leader of session and group SID) has exited. Sends SIGKILL to the whole
# group, blind to what a scan would see (the kernel kills every member at once and a fork racing it fails, so a chain
# that starts its next link and exits cannot outrun it); a group that still existed (kill rc 0) is a finding. Then,
# pass after pass until a pass finds none, it kills what a scan finds alive in session SID or with a root that is ROOT
# or below it (a nested chroot), and kills the group again. The scan skips a zombie, but an unreaped one keeps the group
# alive, so the first group kill counts it: the header's precondition, PID 1 reaps orphans.
# rc 0 nothing was left; 1 something was found and killed; 2 it could not tell or could not finish (an unreadable
# proc dir, ROOT being /, still finding processes after 100 passes), the reason on stderr.
_mod_reap() {
	_mre_root=$(readlink -f "$1") || return 2
	_mre_sid=$2
	_mre_fs=${TW_PROCFS:-/proc}
	[ "$_mre_root" != / ] || { echo "layer: reaper: the staged root is /" >&2; return 2; }
	[ -r "$_mre_fs/self/stat" ] || { echo "layer: reaper: $_mre_fs is not readable" >&2; return 2; }
	case $- in *f*) _mre_f=1 ;; *) _mre_f=0 ;; esac
	set +f # the proc glob; _mod_apply runs with globbing off
	_mre_left=0
	_mre_n=0
	_mre_rc=
	while [ -z "$_mre_rc" ]; do
		_mre_n=$((_mre_n + 1))
		[ "$_mre_n" -le 100 ] || { echo "layer: reaper: processes keep appearing under $_mre_root" >&2; _mre_rc=2; break; }
		if kill -KILL "-$_mre_sid" 2> /dev/null; then [ "$_mre_n" -gt 1 ] || _mre_left=1; fi
		_mre_hit=0
		for _mre_p in "$_mre_fs"/[0-9]*; do
			_mre_st=$(cat "$_mre_p/stat" 2> /dev/null) || continue
			_mre_st=${_mre_st##*) } # after "pid (comm) ": state ppid pgrp session ...
			# shellcheck disable=SC2086 # split on blanks
			set -- $_mre_st
			[ "$1" != Z ] || continue
			_mre_in=0
			if [ "$3" = "$_mre_sid" ] || [ "$4" = "$_mre_sid" ]; then _mre_in=1; fi
			_mre_r=$(readlink "$_mre_p/root" 2> /dev/null)
			case $_mre_r in "$_mre_root" | "$_mre_root"/*) _mre_in=1 ;; esac
			[ "$_mre_in" -eq 1 ] || continue
			_mre_hit=1
			kill -KILL "${_mre_p##*/}" 2> /dev/null
		done
		[ "$_mre_hit" -eq 1 ] || { _mre_rc=$_mre_left; break; }
		_mre_left=1
		sleep 0.02 2> /dev/null
	done
	[ "$_mre_f" -eq 0 ] || set -f
	return "$_mre_rc"
}

# _mod_render NAME DIR ROOT: step 2; the OPT_* variables named in _ma_names (_mod_apply's) are set in this shell
_mod_render() {
	[ -f "$2/render.sh" ] || return 0
	_mrn_name=$1 _mrn_root=$3
	_mrn_ok=0
	_mrn_dev=0
	_mrn_chroot=$(command -v chroot) || { echo "layer: no chroot here" >&2; return 1; }
	_mrn_setsid=$(command -v "${TW_SETSID:-setsid}") || { echo "layer: no setsid here" >&2; return 1; }
	[ -r "${TW_PROCFS:-/proc}/self/stat" ] || { echo "layer: module $1: ${TW_PROCFS:-/proc} is not readable" >&2; return 2; }
	_mod_write "$2/render.sh" "$3" tmp/.render.sh 0644 || return
	if [ ! -e "$3/dev/null" ] && [ ! -L "$3/dev/null" ]; then
		layer_put "$3" dev/null || return
		mknod "$3/dev/null" c 1 3 && chmod 0666 "$3/dev/null" || return 1
		_mrn_dev=1
	fi
	set --
	for _mrn_v in $_ma_names; do
		eval "set -- \"\$@\" \"$_mrn_v=\$$_mrn_v\""
	done
	# render.sh leads its own session (a background child of this non-job-control shell is no group leader, so setsid
	# does not fork and $! is the session and group id); _mod_reap then empties it
	"$_mrn_setsid" env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LAYER=/ "$@" "$_mrn_chroot" "$_mrn_root" /bin/sh /tmp/.render.sh < /dev/null &
	_mrn_pid=$!
	wait "$_mrn_pid" || _mrn_ok=$?
	# nothing render.sh left running may race the gate. If something was, the staged root is not trusted to be
	# written to again: no cleanup, no links, no state-mounts; the caller discards the root.
	_mod_reap "$_mrn_root" "$_mrn_pid"
	_mrn_rr=$?
	if [ "$_mrn_rr" -ne 0 ]; then
		echo "layer: module $_mrn_name: render.sh left processes running (killed, or reaper rc $_mrn_rr)" >&2
		return 2
	fi
	# cleanup through the gate: render.sh may have replaced tmp or dev with a link out
	if layer_put "$_mrn_root" tmp/.render.sh; then rm -f "$_lay_dir/$_lay_base"; else _mrn_ok=2; fi
	if [ "$_mrn_dev" -eq 1 ]; then
		if layer_put "$_mrn_root" dev/null; then rm -f "$_lay_dir/$_lay_base"; else _mrn_ok=2; fi
	fi
	[ "$_mrn_ok" -eq 0 ] || { echo "layer: module $_mrn_name: render.sh failed (rc $_mrn_ok)" >&2; return 2; }
}

# _mod_services NAME RECS ROOT: step 3
_mod_services() {
	for _ms_s in $(sc_names "$2" service); do
		_ms_rl=$(sc_one "$2" service "$_ms_s" runlevel)
		[ -n "$_ms_rl" ] || continue
		_lay_walk "$3" "etc/init.d/$_ms_s" || return
		if [ ! -x "$_lay_dir/$_lay_base" ] || [ -d "$_lay_dir/$_lay_base" ]; then
			echo "layer: module $1: [service $_ms_s]: /etc/init.d/$_ms_s is not an executable file" >&2
			return 2
		fi
		layer_put "$3" "etc/runlevels/$_ms_rl/$_ms_s" || return
		ln -s "/etc/init.d/$_ms_s" "$_lay_dir/$_lay_base" || return 1
	done
}

# _mod_datasets RECS ROOT TMP: step 4
_mod_datasets() {
	sc_names "$1" dataset > "$3/ds.lst"
	while IFS= read -r _md_d; do
		_md_m=$(sc_one "$1" dataset "$_md_d" mount)
		layer_put "$2" usr/share/toweros/state-mounts || return
		_md_f=$_lay_dir/$_lay_base
		[ -e "$_md_f" ] || { : > "$_md_f" && chmod 0644 "$_md_f" && chown 0:0 "$_md_f" || return 1; }
		printf '%s %s\n' "$_md_d" "$_md_m" >> "$_md_f" || return 1
	done < "$3/ds.lst"
}

# _mod_apply RECS NAME DIR ROOT EPOCH TMP MODES
_mod_apply() {
	[ "$(readlink -f "$4")" != / ] || { echo "layer: module $2: the staged root is /, refused" >&2; return 2; }
	set -f
	_mod_load "$3" "$6" || return 2
	_ma_recs=$6/mc.recs
	_ma_e=$(mod_env "$1" "$2" "$3/module.conf" "$5") || return 2
	eval "$_ma_e"
	_ma_names=$(printf '%s\n' "$_ma_e" | sed -n 's/^\(OPT_[A-Za-z0-9_]*\)=.*/\1/p')
	# shellcheck disable=SC2163 # export by name
	for _ma_v in $_ma_names; do export "$_ma_v"; done
	# the template values: TW_TPL_<name> (a list joined by spaces), TW_TPL__host_*
	for _ma_v in $_ma_names; do
		eval "_ma_x=\$$_ma_v"
		_ma_x=$(printf '%s\n' "$_ma_x" | tr '\n' ' ' | sed 's/ $//')
		eval "TW_TPL_${_ma_v#OPT_}=\$_ma_x; export TW_TPL_${_ma_v#OPT_}"
	done
	TW_TPL__host_name=$(sc_one "$1" host - name)
	TW_TPL__host_addr=$(host_addr "$1") || return 2
	TW_TPL__host_iface=$(host_iface "$1") || return 2
	export TW_TPL__host_name TW_TPL__host_addr TW_TPL__host_iface
	_mod_files "$3" "$4" "$6" "$7" || return
	_mod_perms "$3" "$4" || return
	_mod_render "$2" "$3" "$4" || return
	_mod_services "$2" "$_ma_recs" "$4" || return
	_mod_datasets "$_ma_recs" "$4" "$6"
}

mod_apply() {
	_mA_t=$(_mod_scratch) || return 1
	( _mod_apply "$1" "$2" "$3" "$4" "$5" "$_mA_t" "${6:-exec}" )
	_mA_rc=$?
	rm -rf "$_mA_t"
	return $_mA_rc
}

# ------------------------------------------------------------------------------------------- checks, records

mod_checks() {
	[ -n "$5" ] || set -- "$1" "$2" "$3" "$4" "module $2"
	_mc_t=$(_mod_scratch) || return 1
	if [ -f "$3/module.conf" ]; then
		_mc_e=$(mod_env "$1" "$2" "$3/module.conf" 0) || { rm -rf "$_mc_t"; return 2; }
	else
		_mc_e="OPT__epoch='0'"
	fi
	(
		eval "$_mc_e"
		# shellcheck disable=SC2034 # R and M are read by the sourced checks.sh
		R=$4 M=$3 _mc_flag=$_mc_t/failed _mc_label=$5
		fail() { echo "check: FAIL $_mc_label: $*"; : > "$_mc_flag"; }
		[ -f "$M/checks.sh" ] || exit 0
		unset -f checks
		# shellcheck disable=SC1091
		. "$M/checks.sh"
		case $(type checks 2>&1) in *function*) ;; *) fail "checks.sh defines no checks function"; exit 0 ;; esac
		checks
		exit 0
	) < /dev/null
	_mc_x=$?
	[ "$_mc_x" -eq 0 ] || { echo "check: FAIL $5: checks.sh exited $_mc_x"; : > "$_mc_t/failed"; }
	[ ! -e "$_mc_t/failed" ]
	_mc_rc=$?
	rm -rf "$_mc_t"
	return $_mc_rc
}

# _mod_once WORDS: "WORDS PATH" for each line PATH of stdin that is not empty, once each, in order
_mod_once() {
	_mon_seen=$_mod_nl
	while IFS= read -r _mon_p; do
		[ -n "$_mon_p" ] || continue
		case $_mon_seen in *"$_mod_nl$_mon_p$_mod_nl"*) continue ;; esac
		_mon_seen=$_mon_seen$_mon_p$_mod_nl
		echo "$1 $_mon_p"
	done
}

mod_records() {
	_mo_t=$(_mod_scratch) || return 1
	_mod_load "$2" "$_mo_t" || { rm -rf "$_mo_t"; return 2; }
	_mo_r=$_mo_t/mc.recs
	for _mo_s in $(sc_names "$_mo_r" service); do
		_mo_rl=$(sc_one "$_mo_r" service "$_mo_s" runlevel)
		[ -z "$_mo_rl" ] || echo "service $_mo_rl $_mo_s"
		# its restart-on paths (restart), then what its start reads (restart-full): its files/', and with ROOT whatever
		# ROOT holds there (render.sh's and the base's too), but for a service never restarted live or sshd (only ever
		# reloaded). A [fetch]'s to is the base's: no layer differs there. What openrc-run.sh sources: for a dotted
		# SVC, B.RUNLEVEL or else B (B its name to the first dot); then SVC.RUNLEVEL or else SVC; matched as words of
		# a listing, never as a glob
		sc_get "$_mo_r" service "$_mo_s" restart-on | _mod_once "restart $1 $_mo_s"
		case " $SC_NEVER_LIVE sshd " in *" $_mo_s "*) continue ;; esac
		_mo_b=${_mo_s%%.*}
		[ "$_mo_b" != "$_mo_s" ] || _mo_b=
		{
			for _mo_x in "$2/files" ${3:+"$3"}; do
				[ ! -e "$_mo_x/etc/init.d/$_mo_s" ] && [ ! -L "$_mo_x/etc/init.d/$_mo_s" ] || echo "/etc/init.d/$_mo_s"
			done
			for _mo_n in ${_mo_b:+"$_mo_b"} "$_mo_s"; do
				for _mo_x in "$2/files" ${3:+"$3"}; do
					for _mo_f in "$_mo_x/etc/conf.d/"*; do
						case ${_mo_f##*/} in
						"$_mo_n" | "$_mo_n".*)
							[ ! -e "$_mo_f" ] && [ ! -L "$_mo_f" ] || echo "/etc/conf.d/${_mo_f##*/}"
							;;
						esac
					done
				done | LC_ALL=C sort
			done
		} | _mod_once "restart-full $1 $_mo_s"
	done
	for _mo_f in $(sc_names "$_mo_r" fetch); do
		_mo_v=$(sc_one "$_mo_r" fetch "$_mo_f" version)
		_mo_x=$(sc_one "$_mo_r" fetch "$_mo_f" extract-sha256)
		echo "fetch $_mo_f ${_mo_v:--} $(sc_one "$_mo_r" fetch "$_mo_f" to) $(sc_one "$_mo_r" fetch "$_mo_f" sha256) ${_mo_x:--}"
	done
	rm -rf "$_mo_t"
}
