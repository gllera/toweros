# shellcheck shell=sh
# /usr/lib/toweros/layer.sh: the layer builder of the site layer (R171), and the one home of a layer manifest's path
# record: its formatter and its parser, which switch.sh and tower-config read through layer_rec and layer_recs.
# Sourced (the caller sources site.sh, sections.sh and modules.sh first; the records need none of them: switch.sh
# sources this file alone, after lib.sh); POSIX sh (BusyBox ash, dash).
#
# layer_need_packages ROOT MOD PKG…   rc 0 when ROOT's apk db (lib/apk/db/installed) lists every PKG, a package name
#                       matched whole (no PKG: rc 0). A module's packages come with the base, which carries every
#                       module's (the build's site_packages): nothing runs apk on the target. Otherwise rc 2 and one
#                       line on stderr, the missing ones in PKG order: "layer: module MOD needs P1 P2: build a base
#                       with them" (a ROOT without the db lacks every PKG). Reads only; prints nothing else.
# features_csv FILE     the names FILE switches on (its NAME=1 lines; comments, blanks and padding dropped: the layer's
#                       etc/toweros-features), comma-separated, in file order, on one line (empty when none). rc 0; 1
#                       FILE cannot be read (nothing on stdout).
# layer_toweros_manifest BASEMAN GENID FEATURES LAYERMAN   the generation's etc/toweros-manifest (the running
#                       system's) on stdout: BASEMAN's lines in order, but its TOWEROS_ID=<base> line becomes
#                       TOWEROS_ID=GENID and TOWEROS_BASE=<base>; its TOWEROS_FEATURES value is FEATURES'
#                       (features_csv; the line goes right after TOWEROS_BASE when BASEMAN has none); its
#                       TOWEROS_BASE, "# upstream " and "# layer " lines are dropped (a root that carries a layer
#                       already), and the layer's go before its "# builder " line (last without one): "# upstream
#                       beszel-agent VERSION binary=EXTRACT-SHA256 tarball=SHA256" when LAYERMAN (a layer manifest,
#                       its records before the paths are enough) has a fetch record of beszel-agent, then "# layer
#                       site=<LAYERMAN's site digest>" (the layer's own sha256 cannot be in a file of the layer). rc
#                       0; 1 a file cannot be read or BASEMAN has no TOWEROS_ID line (nothing on stdout).
# state_files ROOT      (re)writes usr/share/toweros/state-skel from usr/share/toweros/state-mounts: for each
#                       "<dataset> <mountpoint>" line the mountpoint is made in ROOT (0755 0:0 when missing, through
#                       modules.sh's gate) and every dir under it is listed as "<mode> <uid> <gid> /<path>", sorted
#                       (image.sh's step 8, moved here). rc 0; 2 refused (a mountpoint outside ROOT or not absolute).
# layer_diff BASE ROOT  the paths of ROOT that BASE lacks or that differ in type, mode, owner, content or link
#                       target, one line each, sorted (LC_ALL=C) with a parent before its children, on stdout:
#                       "<f|d|l> <mode, 4 octal> <uid>:<gid> <sha256|link target|-> <path>" (the path last,
#                       relative to ROOT, may hold spaces; a path with a tab or a newline is refused; the fields as
#                       layer_rec makes them, etc/shadow's sha256 masked alike). rc 0, or rc 2
#                       with nothing on stdout and one "layer: ..." line each on stderr for: a path of BASE gone from
#                       ROOT ("would delete /P"); a changed path under dev/ proc/ sys/ run/ tmp/ ("is runtime state");
#                       a changed base file with a link count above 1 ("is hardlinked in the base": BusyBox cpio -u
#                       unlinks it, the kernel's own write would go through the link); a link target with a blank;
#                       a path that changes type with a directory on either side ("would change type (d → f): a directory cannot
#                       change type in a layer": BusyBox cpio -u cannot replace a directory, and writes through a base
#                       link that became a directory); a node that is no file, dir or link. A name with a tab, a
#                       newline or a backslash, or a link target with a tab or a newline, is refused too (the records
#                       are lines, and sha256sum escapes a backslash). Mtimes are not compared.
# layer_cpio ROOT LIST EPOCH OUT   LIST's paths (layer_diff's lines; field 5 on) as a newc cpio, sorted, every mtime
#                       EPOCH (set on a scratch copy; ROOT is not touched), owners and modes kept (needs root),
#                       zstd -19 into OUT. Two runs on the same tree give the same bytes: cpio gets
#                       --renumber-inodes --ignore-devno, zstd one thread. rc 0; 1 a step failed.
# layer_verify ROOT MANIFEST   rc 0 when every "path" record of MANIFEST (layer_recs's reading) matches ROOT (type,
#                       mode, owner, content or target, as layer_diff lists it); else one "layer: /P differs from the
#                       layer manifest" line each on stderr, rc 1 (a path ROOT lacks is a difference too; a MANIFEST
#                       it cannot read, a read error midway included, is "layer: cannot read MANIFEST", rc 1).
# layer_recs MANIFEST [P]   the path records of the layer manifest MANIFEST, "path TYPE MODE UID:GID X PATH" (PATH the
#                       rest of the line: it may hold blanks), as "TYPE MODE UID:GID X<TAB>PATH" lines in its order;
#                       with P, "TYPE MODE UID:GID X" of P's first record alone (nothing when it has none). rc 0; 1
#                       MANIFEST cannot be read (a read error midway too: never a short list).
# layer_rec ROOT P      ROOT/P's record fields, without following a link: "TYPE MODE UID:GID X" (TYPE f, d, l, or o
#                       for anything else; MODE 4 octal digits; X the sha256 of a file, the target of a link, else -),
#                       as layer_diff makes them, or "-" alone when ROOT/P does not exist. etc/shadow's sha256, here and
#                       in layer_diff's lines, is taken with root's fields 2 and 3 as every layer holds them, * and
#                       empty (image.sh locks root, R13; layer-checks.sh's base_owners holds root:*:: in every layer):
#                       a live shadow whose root hash toweros-early set at boot (R177 item 5) gives the layer's record,
#                       and two shadows that differ only there give one. rc 0; 1 it cannot be read; 2 usage.
# Environment: TW_TMP_ROOT the directory for scratch (default ${TMPDIR:-/tmp}).

# _layer_installed ROOT: "NAME VERSION" per installed package, sorted, from ROOT/lib/apk/db/installed (records
# separated by blank lines; names and versions are strings)
_layer_installed() {
	awk '
		function flush() { if (("" p) != "") print p " " v; p = ""; v = "" }
		/^$/ { flush(); next }
		/^P:/ { p = substr($0, 3); next }
		/^V:/ { v = substr($0, 3); next }
		END { flush() }
	' "$1/lib/apk/db/installed" | sort
}

# _layer_tmp NAME FUNC ARGS…: FUNC TMP ARGS… in a subshell, TMP a fresh scratch dir (layer-NAME.XXXXXX under
# TW_TMP_ROOT, default ${TMPDIR:-/tmp}), removed after whatever FUNC returned. rc FUNC's; 1 when TMP cannot be made.
_layer_tmp() {
	_lt_n=$1 _lt_f=$2
	shift 2
	_lt_t=$(mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/layer-$_lt_n.XXXXXX") || return 1
	("$_lt_f" "$_lt_t" "$@")
	_lt_rc=$?
	rm -rf "$_lt_t"
	return "$_lt_rc"
}

layer_need_packages() { # layer_need_packages ROOT MOD PKG…
	_ln_root=$1 _ln_mod=$2
	shift 2
	[ $# -gt 0 ] || return 0
	if [ -f "$_ln_root/lib/apk/db/installed" ]; then
		_ln_have=$(_layer_installed "$_ln_root" | cut -d' ' -f1)
	else
		_ln_have=
	fi
	_ln_miss=
	for _ln_p; do
		printf '%s\n' "$_ln_have" | grep -qxF -- "$_ln_p" || _ln_miss="$_ln_miss $_ln_p"
	done
	[ -n "$_ln_miss" ] || return 0
	echo "layer: module $_ln_mod needs${_ln_miss}: build a base with them" >&2
	return 2
}

# ------------------------------------------------------------------------------------------- the generation's manifest

features_csv() { # features_csv FILE
	[ -r "$1" ] || return 1
	sed -n -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/=1$//p' "$1" | paste -sd, -
}

layer_toweros_manifest() { # layer_toweros_manifest BASEMAN GENID FEATURES LAYERMAN
	[ -r "$1" ] && [ -r "$4" ] || return 1
	_lt_f=$(features_csv "$3") || return 1
	LC_ALL=C awk -v id="$2" -v feat="$_lt_f" -v lm="$4" '
		BEGIN {
			while ((getline l < lm) > 0) {
				split(l, r, " ")
				if (r[1] == "site") site = r[2]
				else if (r[1] == "fetch" && r[2] == "beszel-agent")
					up = "# upstream beszel-agent " r[3] " binary=" r[6] " tarball=" r[5]
			}
			close(lm)
		}
		function layer_lines() { if (up != "") out[++n] = up; out[++n] = "# layer site=" site; put = 1 }
		/^TOWEROS_ID=/ && !at { out[++n] = "TOWEROS_ID=" id; out[++n] = "TOWEROS_BASE=" substr($0, 12); at = n; next }
		/^TOWEROS_FEATURES=/ { out[++n] = "TOWEROS_FEATURES=" feat; hasf = 1; next }
		/^TOWEROS_BASE=/ || /^# (upstream|layer) / { next }
		/^# builder / && !put { layer_lines() }
		{ out[++n] = $0 }
		END {
			if (!at) exit 1
			if (!put) layer_lines()
			for (i = 1; i <= n; i++) {
				print out[i]
				if (i == at && !hasf) print "TOWEROS_FEATURES=" feat
			}
		}' "$1"
}

# ------------------------------------------------------------------------------------------- state-skel

state_files() { _layer_tmp skel _state_files "$@"; } # state_files ROOT
_state_files() { # TMP ROOT
	_sf_tmp=$1 _sf_root=$2
	_mod_dir "$_sf_root" usr/share/toweros || return
	_lay_walk "$_sf_root" usr/share/toweros/state-mounts || return
	# shellcheck disable=SC2154 # _lay_dir and _lay_base are _lay_walk's results
	_sf_mounts=$_lay_dir/$_lay_base
	_lay_walk "$_sf_root" usr/share/toweros/state-skel || return
	_sf_skel=$_lay_dir/$_lay_base
	[ ! -L "$_sf_skel" ] || rm -f "$_sf_skel" || return 1
	: > "$_sf_tmp/skel"
	if [ -f "$_sf_mounts" ]; then
		while read -r _sf_ds _sf_mp; do
			[ -n "$_sf_ds" ] || continue
			case $_sf_mp in
			/*) ;;
			*) echo "layer: state-mounts: '$_sf_mp' is not an absolute path" >&2; return 2 ;;
			esac
			_mod_dir "$_sf_root" "${_sf_mp#/}" || return
			(cd "$_sf_root" && find ".$_sf_mp" -type d) | LC_ALL=C sort > "$_sf_tmp/dirs"
			while read -r _sf_d; do
				printf '%s %s\n' "$(stat -c '%a %u %g' "$_sf_root/${_sf_d#./}")" "${_sf_d#.}"
			done < "$_sf_tmp/dirs" >> "$_sf_tmp/skel"
		done < "$_sf_mounts"
	fi
	cat "$_sf_tmp/skel" > "$_sf_skel" && chmod 0644 "$_sf_skel" && chown 0:0 "$_sf_skel" || return 1
}

# ------------------------------------------------------------------------------------------- the records
# A path record's fields have one formatter (lfmt, with etc/shadow's sha256 from _layer_shadow) and one parser (lrec),
# whoever lists, verifies or compares: layer_diff, layer_verify, layer_rec, layer_recs, and through them switch.sh and
# tower-config.

# _layer_awk: the awk functions of a path record, prepended to an awk program (awk "$_layer_awk"'…'):
#   lrec(L)      1 when the line L is a path record ("path" and at least 5 more fields, one blank apart, as layer-build
#                writes them), its fields 2 to 5 in LR_R ("TYPE MODE UID:GID X") and its PATH, the rest of the line, in
#                LR_P; else 0, both as they were
#   lfmt(H, M)   stat's %f (H, the raw mode in hex) and %a (M) as a record's "TYPE MODE"
_layer_awk='
function lrec(l, x, i, p) {
	if (substr(l, 1, 5) != "path " || split(l, x, " ") < 6) return 0
	p = l
	for (i = 0; i < 5; i++) sub(/^[^ ]* /, "", p)
	LR_R = x[2] " " x[3] " " x[4] " " x[5]
	LR_P = p
	return 1
}
function lfmt(h, m) {
	h = tolower(substr(h, 1, 1))
	while (length(m) < 4) m = "0" m
	return ((h == "8") ? "f" : (h == "4") ? "d" : (h == "a") ? "l" : "o") " " m
}
'

# _layer_shadow FILE: the sha256sum line ("SHA256  -") of the shadow FILE with root's fields 2 and 3 as every layer
# holds them, * and empty: etc/shadow's X in every record (the header's layer_rec). rc 1 when FILE cannot be read
_layer_shadow() {
	# the bytes through a variable: a pipe would hide sed's rc (the trailing . keeps the last newline)
	_ls_c=$(sed 's/^root:[^:]*:[^:]*:/root:*::/' "$1" && echo .) || return 1
	printf '%s' "${_ls_c%.}" | sha256sum
}

layer_recs() { # layer_recs MANIFEST [P]
	LY_M=$1 LY_P=${2-} LY_N=$# LC_ALL=C awk "$_layer_awk"'BEGIN {
		while ((r = (getline l < ENVIRON["LY_M"])) > 0) {
			if (!lrec(l)) continue
			if (ENVIRON["LY_N"] == 1) print LR_R "\t" LR_P
			else if (LR_P == ENVIRON["LY_P"]) { print LR_R; exit }
		}
		exit (r < 0)
	}'
}

layer_rec() ( # layer_rec ROOT P
	[ $# -eq 2 ] || { echo "layer: usage: layer_rec ROOT P" >&2; exit 2; }
	f=${1%/}/$2
	[ -e "$f" ] || [ -L "$f" ] || { echo -; exit 0; }
	r=$(stat -c '%f %a %u:%g' "$f") || exit 1
	r=$(printf '%s\n' "$r" | LC_ALL=C awk "$_layer_awk"'{ print lfmt($1, $2) " " $3 }') || exit 1
	x=-
	case $r in
	'f '*)
		if [ "$2" = etc/shadow ]; then x=$(_layer_shadow "$f"); else x=$(sha256sum < "$f"); fi || exit 1
		x=${x%% *}
		;;
	'l '*) x=$(readlink "$f") || exit 1 ;;
	esac
	echo "$r $x"
)

# ------------------------------------------------------------------------------------------- listing and diff

# _layer_list ROOT OUT: every path of ROOT (not ROOT itself) as TAB-separated "type mode owner nlink x path" lines
# (type f|d|l|o; mode 4 octal digits; x the sha256 of a file, the target of a link, else "-"), unsorted. rc 2 for a
# path holding a tab or a newline, 1 a step failed.
_layer_list() { _layer_tmp list _layer_list_in "$@"; }
_layer_list_in() { # TMP ROOT OUT
	_ly_t=$1
	shift
	_ly_tab=$(printf '\t')
	_ly_nl='
'
	_ly_bad=$(cd "$1" && find . -mindepth 1 \( -name "*$_ly_tab*" -o -name "*$_ly_nl*" -o -name '*[\\]*' \) -print | head -n 1)
	if [ -n "$_ly_bad" ]; then
		echo "layer: /${_ly_bad#./}: the name holds a tab, a newline or a backslash" >&2
		return 2
	fi
	# each link and its target as two "C " lines, in one pass; "BAD <link>" instead for a target with a tab or a
	# newline, which would break the line-oriented records (readlink ends its line with one \n: an unreadable link,
	# printing nothing, is BAD too)
	(cd "$1" && find . -mindepth 1 -type l -exec sh -c '
		nl="
"
		tab=$(printf "\t")
		for f; do
			t=$(readlink "$f"; echo x)
			t=${t%x}
			case $t in *"$nl") t=${t%"$nl"} ;; *) echo "BAD $f"; continue ;; esac
			case $t in *"$nl"* | *"$tab"*) echo "BAD $f"; continue ;; esac
			printf "C %s\nC %s\n" "$f" "$t"
		done' sh {} +) > "$_ly_t/links" || return 1
	_ly_bad=$(sed -n 's/^BAD //p' "$_ly_t/links" | head -n 1)
	if [ -n "$_ly_bad" ]; then
		echo "layer: /${_ly_bad#./}: the link target holds a tab or a newline" >&2
		return 2
	fi
	(
		cd "$1" || exit 1
		find . -mindepth 1 -exec stat -c '%f %a %u:%g %h %n' {} + | sed 's/^/A /'
		find . -mindepth 1 -type f -exec sha256sum {} + | sed 's/^/B /'
	) > "$_ly_t/in" || return 1
	# etc/shadow's sha256 as every record takes it (_layer_shadow), for a file there not reached through a link: its
	# B line comes after the plain one, which it replaces
	if [ -d "$1/etc" ] && [ ! -L "$1/etc" ] && [ -f "$1/etc/shadow" ] && [ ! -L "$1/etc/shadow" ]; then
		_ly_x=$(_layer_shadow "$1/etc/shadow") && echo "B ${_ly_x%% *}  ./etc/shadow" >> "$_ly_t/in" || return 1
	fi
	LC_ALL=C awk "$_layer_awk"'
		function strip(p) { sub(/^\.\//, "", p); return p }
		{ tag = substr($0, 1, 1); line = substr($0, 3) }
		tag == "A" {
			split(line, f, " ")
			p = line
			for (i = 0; i < 4; i++) sub(/^[^ ]+ /, "", p)
			p = strip(p)
			split(lfmt(f[1], f[2]), tm, " ")
			path[++np] = p; typ[p] = tm[1]; mod[p] = tm[2]; own[p] = f[3]; hl[p] = f[4]
			next
		}
		tag == "B" { sha[strip(substr(line, 67))] = substr(line, 1, 64); next }
		tag == "C" { if (!(lk % 2)) lp = strip(line); else tg[lp] = line; lk++; next }
		END {
			for (i = 1; i <= np; i++) {
				p = path[i]; t = typ[p]; x = "-"
				if (t == "f") x = (p in sha) ? sha[p] : "-"
				else if (t == "l") x = (p in tg) ? tg[p] : "-"
				printf "%s\t%s\t%s\t%s\t%s\t%s\n", t, mod[p], own[p], hl[p], x, p
			}
		}' "$_ly_t/in" "$_ly_t/links" > "$2"
}

layer_diff() { _layer_tmp diff _layer_diff "$@"; } # layer_diff BASE ROOT
_layer_diff() { # TMP BASE ROOT
	_ld_t=$1
	_ld_tab=$(printf '\t')
	_layer_list "$2" "$_ld_t/b" || return
	_layer_list "$3" "$_ld_t/r" || return
	: > "$_ld_t/err"
	{ sed "s/^/B$_ld_tab/" "$_ld_t/b"; sed "s/^/R$_ld_tab/" "$_ld_t/r"; } | LC_ALL=C awk -F '\t' -v ef="$_ld_t/err" -v lf="$_ld_t/lines" '
		$1 == "B" { bt[$7] = $2; bm[$7] = $3; bo[$7] = $4; bh[$7] = $5; bx[$7] = $6; next }
		{ n++; rt[n] = $2; rmo[n] = $3; ro[n] = $4; rx[n] = $6; rp[n] = $7; seen[$7] = 1 }
		END {
			printf "" > lf
			printf "" > ef
			for (i = 1; i <= n; i++) {
				p = rp[i]; t = rt[i]
				isnew = !(p in bt)
				if (!isnew && bt[p] == t && bm[p] == rmo[i] && bo[p] == ro[i] && bx[p] == rx[i]) continue
				if (p ~ /^(dev|proc|sys|run|tmp)(\/|$)/) { print "layer: /" p " is runtime state" > ef; continue }
				if (!isnew && bt[p] != t && (bt[p] == "d" || t == "d")) { print "layer: /" p " would change type (" bt[p] " → " t "): a directory cannot change type in a layer" > ef; continue }
				if (t == "o") { print "layer: /" p " is not a file, a directory or a link" > ef; continue }
				if (!isnew && bt[p] == "f" && bh[p] > 1) { print "layer: /" p " is hardlinked in the base" > ef; continue }
				if (t == "l" && rx[i] ~ /[ \t]/) { print "layer: /" p ": the link target holds a blank" > ef; continue }
				print p "\t" t " " rmo[i] " " ro[i] " " rx[i] " " p > lf
			}
			for (p in bt) if (!(p in seen)) print "layer: would delete /" p > ef
		}' || return 1
	if [ -s "$_ld_t/err" ]; then
		LC_ALL=C sort "$_ld_t/err" >&2
		return 2
	fi
	LC_ALL=C sort "$_ld_t/lines" | cut -f2-
}

# ------------------------------------------------------------------------------------------- cpio

layer_cpio() { _layer_tmp cpio _layer_cpio "$@"; } # layer_cpio ROOT LIST EPOCH OUT
_layer_cpio() { # TMP ROOT LIST EPOCH OUT
	_lc_t=$1 _lc_root=$2 _lc_list=$3 _lc_epoch=$4 _lc_out=$5
	_lc_c=$_lc_t/c
	mkdir "$_lc_c" || return 1
	: > "$_lc_t/names"
	while IFS= read -r _lc_line; do
		[ -n "$_lc_line" ] || continue
		_lc_ty=${_lc_line%% *}
		_lc_r=${_lc_line#* }
		_lc_m=${_lc_r%% *}
		_lc_r=${_lc_r#* }
		_lc_o=${_lc_r%% *}
		_lc_r=${_lc_r#* }
		_lc_x=${_lc_r%% *}
		_lc_p=${_lc_r#* }
		printf '%s\n' "$_lc_p" >> "$_lc_t/names"
		case $_lc_p in */*) [ -d "$_lc_c/${_lc_p%/*}" ] || mkdir -p "$_lc_c/${_lc_p%/*}" || return 1 ;; esac
		case $_lc_ty in
		d) mkdir -p "$_lc_c/$_lc_p" || return 1 ;;
		l) ln -s "$_lc_x" "$_lc_c/$_lc_p" || return 1 ;;
		f) cat "$_lc_root/$_lc_p" > "$_lc_c/$_lc_p" || return 1 ;;
		*) echo "layer: /$_lc_p: not a file, a directory or a link" >&2; return 1 ;;
		esac
		if [ "$_lc_ty" = l ]; then
			chown -h "$_lc_o" "$_lc_c/$_lc_p" || return 1
		else
			chown "$_lc_o" "$_lc_c/$_lc_p" && chmod "$_lc_m" "$_lc_c/$_lc_p" || return 1
		fi
	done < "$_lc_list"
	# every mtime EPOCH, after the last write into the copy (only the listed names go into the cpio)
	(cd "$_lc_c" && find . -mindepth 1 -exec touch -h -d "@$_lc_epoch" {} +) || return 1
	# parent first: a tab ends each name, so it sorts below every other byte of a name
	sed "s/\$/$(printf '\t')/" "$_lc_t/names" | LC_ALL=C sort | cut -f1 > "$_lc_t/sorted"
	(cd "$_lc_c" && cpio -o -H newc --renumber-inodes --ignore-devno < "$_lc_t/sorted" > "$_lc_t/cpio" 2> "$_lc_t/cpio.err") ||
		{ cat "$_lc_t/cpio.err" >&2; return 1; }
	zstd -q -19 -T1 -f -o "$_lc_out" "$_lc_t/cpio" || return 1
}

# ------------------------------------------------------------------------------------------- verify

layer_verify() { _layer_tmp verify _layer_verify "$@"; } # layer_verify ROOT MANIFEST
_layer_verify() { # TMP ROOT MANIFEST
	_lv_t=$1
	_layer_list "$2" "$_lv_t/r" || return
	# ROOT's listing, then each record of MANIFEST (lrec) held to it, in its order
	LY_M=$3 LC_ALL=C awk -F '\t' "$_layer_awk"'
		{ have[$6] = $1 " " $2 " " $3 " " $5 }
		END {
			while ((r = (getline l < ENVIRON["LY_M"])) > 0)
				if (lrec(l) && (!(LR_P in have) || have[LR_P] != LR_R))
					print "layer: /" LR_P " differs from the layer manifest"
			if (r < 0) print "layer: cannot read " ENVIRON["LY_M"]
		}' "$_lv_t/r" > "$_lv_t/out" || return 1
	if [ -s "$_lv_t/out" ]; then
		cat "$_lv_t/out" >&2
		return 1
	fi
}
