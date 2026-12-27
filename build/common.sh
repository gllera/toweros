# shellcheck shell=sh
# build/common.sh: build-side helpers (design §1, §2). POSIX sh; called by the build (tools/towerdev/build.py, host)
# and the fetch (tools/towerdev/fetch.py, in the builder) through run_ash, sourced by reuse.sh and the container stages
# (image.sh, check.sh). Helper scratch variables carry a _c_ prefix (no `local` in POSIX sh).
#   die MSG…              error on stderr, exit 1            die_rc RC MSG…   the same with exit RC
#   log MSG…              one stdout line (the build tees stdout into out/<id>/build.log)
#   cfg_list FILE         the config lines without comments, blanks and padding
#   package_set CFGDIR    the base's closure roots on one line: config/packages
#   site_packages SITEDIR [SRCDIR]   the modules' packages, which the base carries: the [packages] add words of every
#                         upstream module and of the site's own, enabled or not (mod_all's), sorted, once each, on one
#                         line. SRCDIR (default $SRC) holds the site libraries (rootfs/usr/lib/toweros/) and the
#                         upstream modules (modules/); a site module is SITEDIR/modules/<name>. rc 1, the reason on
#                         stderr, when a module.conf does not load or a site module has an upstream one's name
#   site_fetches SITEDIR [SRCDIR]    one "MODULE TAB NAME TAB VERSION TAB SHA256 TAB URL TAB CHECKSUMS-URL" line per
#                         [fetch] of those modules, upstream's first, each set in name order ("-" for a missing version
#                         or checksums); rc 1 as site_packages
#   site_validate SITEDIR [SRCDIR]   what layer-build refuses from SITEDIR's system.conf alone, judged as it judges it,
#                         after lib.sh's site_crlf (a file the build parses with Windows line endings: "build: <the
#                         file> has Windows line endings: save it with LF", gen_build's rule on a host):
#                         the parser, the modules (mod_resolve), the schema and each enabled module's options
#                         (sc_validate, label system.conf), two [bridge]s (sections.sh's line), then layer-checks.sh's
#                         layer_refusals and layer_names (SITEDIR's file names), with layer-build's lines (the
#                         parser's, the validator's, mod_resolve's and the sections' on stderr, the two's "check: FAIL
#                         layer: ..." on stdout); once they pass, layer_notes' lines on stderr, the build's only copy
#                         of them. Before the notes, _c_modes: a site file with an exec bit (rootfs/, a module's
#                         files/) that no perms line keeps so is refused, naming the file and the line to add, on
#                         stderr: the stick's FAT keeps no modes, so the layer lays it 0644 (R174; build box only,
#                         where the bit is still seen). SRCDIR also holds the schema (rootfs/usr/share/toweros/).
#                         rc 0, or 1
#   sha FILE              FILE's sha256, hex only
#   ID_BRE, is_id S, sort_ids   a build id (toweros-YYYYMMDD.N) as a BRE; S is one; stdin's ids oldest first
#   runlevels [FILE]      config/runlevels' "<runlevel> <service>" lines (the base's; a module's are its layer's)
#   caps_check            Docker's default capabilities and no loop devices (§2.5 step 0, R26)
#   keys_check [DIR PIN]  the apk trust anchor equals config/apk-keys.sha256 (§2.3)
#   lock_lines            stdin's `apk list -I` lines as build/builder.lock holds them: "name=version" per package, in
#                         byte order, any other line dropped
#   LOCK_IMAGE, lock_image [DB]   the builder's packages that write the image's bytes, and their closure by the apk
#                         db DB (default /lib/apk/db/installed), one name a line (§2.3)
#   lock_check [LOCK [LIST [DB]]]   the builder's packages (LIST, a file of `apk list -I` lines; default the running
#                         system's) against LOCK (default $SRC/build/builder.lock), by lock_lines: rc 1 when one that
#                         writes the image differs (unless TOWEROS_BUILDER_DRIFT=warn), a warning for the others; sets
#                         LOCK_DRIFT, the manifest's record of them (§2.3)
#   root_cpio DIR EPOCH OUT   DIR as a newc cpio into OUT, the same bytes from the same tree whatever the instant, on
#                         one kind of file system (a directory's link count is the file system's: ext4, xfs and tmpfs
#                         count 2 and its subdirectories, btrfs 1; BusyBox writes it as it is): every mtime after EPOCH
#                         (DIR's own included) set to EPOCH in DIR first;
#                         "." and each device node with its dirs first, then the other names in byte order; the inode
#                         numbers renumbered and the file system's device number zeroed (BusyBox cpio's
#                         --renumber-inodes --ignore-devno, as layer_cpio's), a device node's own number kept; owners,
#                         modes and hard links kept (§2.5 step 14). rc 0, or 1 (a device node of two links included)
#   builddate_epoch READ APK…  the latest `builddate` of the APKs' .PKGINFO, each read by the command `READ APK`
#                         (image.sh's cached pkginfo): the modloop's epoch, the kernel's and zfs's own build time
#                         (§2.5 step 9). rc 1, nothing on stdout and the apk named on stderr, when one has no single
#                         numeric builddate (the others' alone would date a modloop they did not all date), and rc 1
#                         when no APK is named
#   mod_closure ROOT KVER NAME…   the union of `modprobe -d ROOT -S KVER -D NAME`'s insmod paths, one call per NAME
#                         ([E37]: never several names in one call), relative to ROOT/lib/modules/KVER, in byte order,
#                         once each (§2.5 step 10). rc 1, nothing on stdout, modprobe's output and the name on stderr,
#                         at the first NAME that fails: a closure that misses a name is never printed
#   own_outputs PATH…     chown -R $HOST_UID:$HOST_GID (so the build user can delete outputs)
#   inputs_key SRCDIR     what decides the frozen repo/ besides dl-cdn's indexes (§2.4 automatic reuse); the site
#                         is TOWEROS_SITE (default example)
#   ALPINE_URL            the one Alpine branch the build fetches from (the fetch, reuse.sh)
# Test hooks: TW_PROC (/proc) and TW_DEV (/dev) for caps_check; TW_APK_KEYS (/etc/apk/keys) for keys_check; SRC (the snapshot root, /src in containers).

: "${TW_PROC:=/proc}" "${TW_DEV:=/dev}"

# shellcheck disable=SC2034 # used by the scripts that source this file
ALPINE_URL=https://dl-cdn.alpinelinux.org/alpine/v3.24

die() { die_rc 1 "$@"; }
die_rc() {
	_c_rc=$1
	shift
	printf 'build: ERROR: %s\n' "$*" >&2
	exit "$_c_rc"
}
log() { printf '%s\n' "$*"; }
sha() { sha256sum < "$1" | cut -d' ' -f1; }

# shellcheck disable=SC2034 # used by the scripts that source this file
ID_BRE='toweros-[0-9]\{8\}\.[0-9]\{1,\}'
is_id() { printf '%s\n' "$1" | grep -qx "$ID_BRE"; }
# date, then N, both numerically (= sd-boot's order for our ids)
sort_ids() { sort -t. -k1,1 -k2,2n; }

cfg_list() {
	[ -r "$1" ] || die "cannot read $1"
	sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1" | grep -v '^$'
	return 0
}

# package_set CFGDIR: what the fetch fetches the closure of and image.sh installs into the base (one list for both),
# with every module's packages, site_packages's
package_set() {
	cfg_list "$1/packages" | tr '\n' ' '
}

# runlevels [FILE]: the "<runlevel> <service>" lines of config/runlevels (§3.15), blanks squeezed; the same for every
# build (no feature word since R163: a third word stays in the service name, which image.sh then refuses; a module's
# services are its [service] runlevels, in the layer, R171)
runlevels() {
	cfg_list "${1:-$SRC/config/runlevels}" | while read -r _c_rl _c_svc; do
		echo "$_c_rl $_c_svc"
	done
}

# _c_libs SRCDIR: SRCDIR's site libraries (site.sh, sections.sh, modules.sh) sourced, TW_SYSCONF_AWK exported
_c_libs() {
	_c_l=$1/rootfs/usr/lib/toweros
	TW_SYSCONF_AWK=$_c_l/sysconf.awk
	export TW_SYSCONF_AWK
	for _c_f in site sections modules; do
		[ -f "$_c_l/$_c_f.sh" ] || { echo "build: no $_c_l/$_c_f.sh" >&2; return 1; }
		# shellcheck disable=SC1090
		. "$_c_l/$_c_f.sh"
	done
}

# _c_site SITEDIR SRCDIR: in the caller's subshell, SRCDIR's site libraries sourced, SITEDIR/system.conf's records in
# $_c_t/recs, its enabled modules ("NAME TAB DIR", mod_resolve's) in $_c_t/mods and the two modules dirs in MODS
# (mod_resolve's argument). The scratch dir goes when the subshell exits.
_c_site() {
	_c_libs "$2" || return 1
	[ -f "$1/system.conf" ] || { echo "build: no $1/system.conf" >&2; return 1; }
	_c_t=$(mktemp -d "${TMPDIR:-/tmp}/site.XXXXXX") || return 1
	# shellcheck disable=SC2064 # the dir is known now
	trap "rm -rf '$_c_t'" EXIT
	MODS="$2/modules
$1/modules"
	sc_parse "$1/system.conf" > "$_c_t/recs" || return 1
	mod_resolve "$_c_t/recs" "$MODS" > "$_c_t/mods" || return 1
}

# _c_all SITEDIR SRCDIR: in the caller's subshell, SRCDIR's site libraries sourced and every module, upstream's and
# SITEDIR's own (mod_all's "NAME TAB DIR" lines), in $_c_t/all; the scratch dir goes when the subshell exits
_c_all() {
	_c_libs "$2" || return 1
	_c_t=$(mktemp -d "${TMPDIR:-/tmp}/site.XXXXXX") || return 1
	# shellcheck disable=SC2064 # the dir is known now
	trap "rm -rf '$_c_t'" EXIT
	mod_all "$2/modules
$1/modules" > "$_c_t/all" || return 1
}

site_packages() {
	(
		_c_all "$1" "${2:-$SRC}" || exit 1
		mod_packages "$_c_t/all" > "$_c_t/pkgs" || exit 1
		paste -sd' ' - < "$_c_t/pkgs"
	)
}

site_validate() {
	(
		_c_l=${2:-$SRC}/rootfs/usr/lib/toweros _c_sch=${2:-$SRC}/rootfs/usr/share/toweros/system.schema
		for _c_f in lib layer-checks; do
			[ -f "$_c_l/$_c_f.sh" ] || { echo "build: no $_c_l/$_c_f.sh" >&2; exit 1; }
		done
		# shellcheck disable=SC1091 # lib.sh: site_crlf, and opt_refused, which layer_refusals judges [kernel] cmdline with
		. "$_c_l/lib.sh" || exit 1
		_c_cr=$(site_crlf "$1" "$1") || { printf '%s\n' "$_c_cr" | sed 's/^/build: /' >&2; exit 1; }
		_c_site "$1" "${2:-$SRC}" || exit 1
		# shellcheck disable=SC1091
		. "$_c_l/layer-checks.sh"
		mod_decls "$_c_sch" "$_c_t/mods" > "$_c_t/decls" || exit 1
		sc_validate "$_c_t/recs" "$_c_t/decls" system.conf || exit 1
		# two [bridge]s stop layer-build at its sections (render_sections), before any check: the same line here
		host_iface "$_c_t/recs" > /dev/null || exit 1
		layer_refusals "$_c_t/recs" || exit 1
		layer_names "$1" || exit 1
		_c_modes "$1" || exit 1
		layer_notes "$_c_t/recs"
	)
}

# _c_perm PATH PERMS…: the mode the last line for /PATH of the PERMS files (in that order: the order layer-build
# applies them) gives, empty when none does; the lines read as modules.sh's _mod_perms reads them: MODE the first word,
# the path the rest (a blank in it, or a #, is the path's), with or without its /; a # line, a last one without newline
_c_perm() {
	_c_pp=$1
	shift
	for _c_pf; do
		[ -f "$_c_pf" ] || continue
		while read -r _c_pm _c_pq || [ -n "$_c_pm" ]; do
			case $_c_pm in "" | \#*) continue ;; esac
			while [ "${_c_pq#/}" != "$_c_pq" ]; do _c_pq=${_c_pq#/}; done
			[ "/$_c_pq" != "$_c_pp" ] || printf '%s\n' "$_c_pm"
		done < "$_c_pf"
	done | tail -n 1
}

# _c_modes SITEDIR: SITEDIR's files under rootfs/ and modules/*/files/ with an exec bit whose last perms line (the
# module's perms, then the site's, for a module's file) gives none: one "build: …" line each on stderr, rc 1
_c_modes() (
	cd "$1" || exit 1
	find rootfs modules -type f \( -perm -100 -o -perm -010 -o -perm -001 \) 2> /dev/null | LC_ALL=C sort > "$_c_t/x"
	bad=0
	while IFS= read -r f; do
		case $f in
		rootfs/*) p=/${f#rootfs/} perms="perms" add="$1/perms" ;;
		modules/*/files/*)
			m=${f#modules/}
			m=${m%%/*}
			p=/${f#modules/"$m"/files/} perms="modules/$m/perms perms" add="$1/modules/$m/perms (or $1/perms)"
			;;
		*) continue ;;
		esac
		# shellcheck disable=SC2086 # the perms files, no blank in them
		k=$(_c_perm "$p" $perms)
		case ${k#"${k%???}"} in *[1357]*) continue ;; esac
		o=$(stat -c %a "$f")
		[ ${#o} -ge 4 ] || o=0$o
		echo "build: $1/$f is executable, and no perms line keeps it so (the stick's FAT keeps no modes: the layer lays it 0644): add '$o $p' to $add" >&2
		bad=1
	done < "$_c_t/x"
	exit $bad
)

site_fetches() {
	(
		_c_all "$1" "${2:-$SRC}" || exit 1
		mkdir "$_c_t/m" || exit 1
		while IFS=$(printf '\t') read -r _c_n _c_d; do
			[ -n "$_c_n" ] || continue
			_mod_load "$_c_d" "$_c_t/m" || exit 1
			for _c_x in $(sc_names "$_c_t/m/mc.recs" fetch); do
				_c_v=$(sc_one "$_c_t/m/mc.recs" fetch "$_c_x" version)
				_c_s=$(sc_one "$_c_t/m/mc.recs" fetch "$_c_x" checksums)
				printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_c_n" "$_c_x" "${_c_v:--}" \
					"$(sc_one "$_c_t/m/mc.recs" fetch "$_c_x" sha256)" "$(sc_one "$_c_t/m/mc.recs" fetch "$_c_x" url)" "${_c_s:--}"
			done
		done < "$_c_t/all"
	)
}

# caps_check: CapEff must have CHOWN (0), SYS_CHROOT (18) and MKNOD (27), and must not have SYS_ADMIN (21);
# no /dev/loop* may exist. Without SYS_CHROOT every apk install script fails; without CHOWN owners silently
# become 0:0 (pkg §2, kern §5.4); SYS_ADMIN or a loop device means a privileged container.
caps_check() {
	_c_hex=$(awk '$1 == "CapEff:" { print $2 }' "$TW_PROC/self/status" 2> /dev/null)
	case $_c_hex in
	'' | *[!0-9a-fA-F]*)
		echo "caps_check: no CapEff in $TW_PROC/self/status" >&2
		return 1
		;;
	esac
	_c_v=$((0x$_c_hex))
	for _c_b in 0 18 27; do
		if [ $(((_c_v >> _c_b) & 1)) -ne 1 ]; then
			echo "caps_check: CapEff=$_c_hex lacks capability bit $_c_b (Docker's default set is required, R26)" >&2
			return 1
		fi
	done
	if [ $(((_c_v >> 21) & 1)) -ne 0 ]; then
		echo "caps_check: CapEff=$_c_hex has CAP_SYS_ADMIN: refusing a privileged container (R26)" >&2
		return 1
	fi
	# shellcheck disable=SC2010
	_c_n=$(ls "$TW_DEV" 2> /dev/null | grep -c '^loop')
	if [ "$_c_n" -ne 0 ]; then
		echo "caps_check: $_c_n loop device node(s) in $TW_DEV: refusing (R26)" >&2
		return 1
	fi
	log "caps CapEff=$_c_hex loop=$_c_n"
}

# keys_check [DIR] [PIN]: `sha256sum` of every file in DIR (default /etc/apk/keys) equals PIN
# (default $SRC/config/apk-keys.sha256), as a set. Those keys are the whole trust anchor of every apk signature
# check (pkg §5). The pin holds the x86_64 image's keys: an arm64 builder has other keys and refuses.
keys_check() {
	_c_d=${1:-${TW_APK_KEYS:-/etc/apk/keys}} _c_p=${2:-$SRC/config/apk-keys.sha256}
	_c_got=$(cd "$_c_d" 2> /dev/null && for _c_f in *; do [ -f "$_c_f" ] && sha256sum -- "$_c_f"; done | sort)
	_c_want=$(cfg_list "$_c_p" | sort)
	if [ -z "$_c_want" ] || [ "$_c_got" != "$_c_want" ]; then
		echo "keys_check: $_c_d does not match $_c_p:" >&2
		printf '%s\n' "$_c_got" | sed 's/^/  have /' >&2
		return 1
	fi
	log "keys $(printf '%s\n' "$_c_got" | wc -l) apk keys match the pin"
}

# lock_lines: `apk list -I`'s "<name>-<version> <arch> {<origin>} (<license>) [installed]" as "<name>=<version>" (an
# Alpine version holds no `-` but its -r<n>), what `apk add` takes for that version exactly
lock_lines() {
	sed -n 's/^\([^ ]*\)-\([^- ]*-r[0-9][0-9]*\) .*/\1=\2/p' | LC_ALL=C sort
}

# LOCK_IMAGE: the builder's packages that write the image's bytes, the roots of lock_image: BusyBox (cpio, tar, sed,
# find, …), coreutils, squashfs-tools, zstd, kmod (depmod), apk-tools, the stick's mtools, dosfstools and sfdisk, and
# musl. The others (python3 and curl for the fetch, which verifies what it downloads; Alpine's base files) only warn
LOCK_IMAGE="apk-tools busybox coreutils dosfstools kmod mtools musl sfdisk squashfs-tools zstd"

# lock_image [DB]: LOCK_IMAGE's packages and everything they depend on (their shared libraries, …), by the apk db DB
# (default /lib/apk/db/installed): each D: name resolved to the installed package that is it or provides it (p:);
# one name a line, in byte order. rc 1 when DB cannot be read
lock_image() {
	[ -r "${1:-/lib/apk/db/installed}" ] || return 1
	awk -v roots="$LOCK_IMAGE" '
		function flush(  n, a, i, x) {
			if (p != "") {
				have[p] = 1; prov[p] = p; deps[p] = d
				n = split(pv, a, " ")
				for (i = 1; i <= n; i++) { x = a[i]; sub(/[<>=~].*/, "", x); if (!(x in prov)) prov[x] = p }
			}
			p = ""; d = ""; pv = ""
		}
		/^P:/ { p = substr($0, 3) }
		/^D:/ { d = d " " substr($0, 3) }
		/^p:/ { pv = pv " " substr($0, 3) }
		/^$/ { flush() }
		END {
			flush()
			n = split(roots, q, " ")
			for (i = 1; i <= n; i++) if (q[i] in have) { want[q[i]] = 1; st[++top] = q[i] }
			while (top > 0) {
				x = st[top--]
				m = split(deps[x], a, " ")
				for (j = 1; j <= m; j++) {
					y = a[j]
					if (y ~ /^!/) continue
					sub(/[<>=~].*/, "", y)
					if ((y in prov) && !(prov[y] in want)) { want[prov[y]] = 1; st[++top] = prov[y] }
				}
			}
			for (x in want) print x
		}' "${1:-/lib/apk/db/installed}" | LC_ALL=C sort
}

# lock_check [LOCK [LIST [DB]]]: the builder's packages (LIST, a file of `apk list -I` lines, else the running
# system's; DB its apk db, default /lib/apk/db/installed) against LOCK (default $SRC/build/builder.lock), by
# lock_lines. The Dockerfile installs the lock's versions, but Alpine serves only the newest of each: a locked version
# that is gone gives a builder at the newest. Each package that differs is one stderr line ("(writes the image)" when
# lock_image holds it, or LOCK_IMAGE when DB cannot be read), and LOCK_DRIFT (otherwise "none") records them all, the
# manifest's `# builder … drift=`: "NAME:LOCKED>INSTALLED" joined by ",", "-" for one absent, "!" before a name that
# writes the image. rc 1, refused, when one that writes the image differs, unless TOWEROS_BUILDER_DRIFT=warn; else
# rc 0, the lines a warning. An empty lock is refused
# shellcheck disable=SC2034 # LOCK_DRIFT: the caller's (image.sh's manifest, bump-lock.sh)
lock_check() {
	_c_lk=${1:-$SRC/build/builder.lock}
	if [ -n "${2:-}" ]; then _c_have=$(lock_lines < "$2"); else _c_have=$(apk list -I 2> /dev/null | lock_lines); fi
	_c_want=$(cfg_list "$_c_lk" | LC_ALL=C sort)
	LOCK_DRIFT=none
	if [ -z "$_c_want" ]; then
		echo "lock_check: $_c_lk holds no package" >&2
		return 1
	fi
	if [ "$_c_have" = "$_c_want" ]; then
		log "lock $(printf '%s\n' "$_c_want" | wc -l) packages match $_c_lk"
		return 0
	fi
	# shellcheck disable=SC2086 # LOCK_IMAGE: names, split
	_c_img=$(lock_image "${3:-}") || _c_img=$(printf '%s\n' $LOCK_IMAGE)
	# "NAME LOCKED INSTALLED IMAGE(0|1)" per package that differs, in byte order
	_c_d=$({
		printf '%s\n' "$_c_want" | sed -n 's/^\([^=]*\)=\(.*\)/L \1 \2/p'
		printf '%s\n' "$_c_have" | sed -n 's/^\([^=]*\)=\(.*\)/I \1 \2/p'
		printf '%s\n' "$_c_img" | sed -n 's/^\(..*\)/M \1/p'
	} | awk '$1 == "L" { l[$2] = $3; n[$2] = 1 } $1 == "I" { i[$2] = $3; n[$2] = 1 } $1 == "M" { m[$2] = 1 }
		END {
			for (p in n) {
				a = (p in l) ? l[p] : "-"
				b = (p in i) ? i[p] : "-"
				if (a != b) print p, a, b, ((p in m) ? 1 : 0)
			}
		}' | LC_ALL=C sort)
	LOCK_DRIFT=$(printf '%s\n' "$_c_d" | awk '{ printf "%s%s%s:%s>%s", (NR > 1 ? "," : ""), ($4 ? "!" : ""), $1, $2, $3 }')
	_c_rc=0
	if printf '%s\n' "$_c_d" | grep -q ' 1$'; then
		if [ "${TOWEROS_BUILDER_DRIFT:-refuse}" != warn ]; then
			echo "lock_check: refused: the builder's packages are not $_c_lk's, and one that writes the image differs (a locked version Alpine no longer serves, or a new tool): build with TOWEROS_BUILDER_DRIFT=warn, the drift recorded in the manifest (a fork's or an adopter's build, until it merges upstream's new lock), or bump the lock upstream (sh build/bump-lock.sh, design §2.3):" >&2
			_c_rc=1
		else
			echo "lock_check: WARNING: TOWEROS_BUILDER_DRIFT=warn, and a package that writes the image is not the lock's: this build's bytes may not be the locked builder's" >&2
		fi
	fi
	[ "$_c_rc" = 1 ] ||
		echo "lock_check: WARNING: the builder's packages are not $_c_lk's (the manifest's # builder line records it): upstream bumps the lock (sh build/bump-lock.sh, design §2.3), and a fork merges it:" >&2
	printf '%s\n' "$_c_d" | awk '{
		printf "  %s: ", $1
		if ($2 == "-") printf "not locked, installed %s", $3
		else if ($3 == "-") printf "locked %s, not installed", $2
		else printf "locked %s, installed %s", $2, $3
		print ($4 ? " (writes the image)" : "")
	}' >&2
	return "$_c_rc"
}

# root_cpio DIR EPOCH OUT: the mtimes clamped, not set: a package's own older mtimes stay; what the build wrote (the
# overlay's copies, the generated files, the edits) carries the wall clock, after the commit, and becomes EPOCH. The
# hard links come last, as BusyBox writes them (each name of one, its data on the last). The base's dev/ holds device
# nodes (console, null, …, which apk's --initdb makes; a host's layer build chroots into the base and uses its
# dev/null), and BusyBox's --ignore-devno zeroes a node's own number with the file system's. So the nodes go
# first, behind "." and their dirs, all of them entries without data, and that head is written again with each node's
# number: first with 0, which must be BusyBox's bytes exactly (the layout proven), then with the numbers in its place
root_cpio() {
	[ -d "$1" ] || { echo "root_cpio: no dir $1" >&2; return 1; }
	_c_w=$(mktemp -d "${TMPDIR:-/tmp}/root_cpio.XXXXXX") || return 1
	_root_cpio "$_c_w" "$@"
	_c_rc=$?
	rm -rf "$_c_w"
	return "$_c_rc"
}
_root_cpio() { # WORK DIR EPOCH OUT
	_c_w=$1 _c_d=$2 _c_e=$3 _c_o=$4
	{ touch -d "@$_c_e" "$_c_w/ref" && find "$_c_d" -newer "$_c_w/ref" -exec touch -h -d "@$_c_e" {} +; } || return 1
	# the names as BusyBox writes them: ".", the others without "./"
	(cd "$_c_d" && find . | sed 's|^\./||' | LC_ALL=C sort) > "$_c_w/all" || return 1
	(cd "$_c_d" && find . \( -type c -o -type b \) | sed 's|^\./||' | LC_ALL=C sort) > "$_c_w/nodes" || return 1
	: > "$_c_w/head"
	if [ -s "$_c_w/nodes" ]; then
		while IFS= read -r _c_n; do
			[ "$(stat -c %h "$_c_d/$_c_n")" = 1 ] || { echo "root_cpio: device node $_c_n has more than one link" >&2; return 1; }
			_c_p=$_c_n
			while case $_c_p in */*) true ;; *) false ;; esac do
				_c_p=${_c_p%/*}
				echo "$_c_p"
			done
			echo "$_c_n"
		done < "$_c_w/nodes" > "$_c_w/h"
		{ echo .; LC_ALL=C sort -u "$_c_w/h"; } > "$_c_w/head" || return 1
	fi
	LC_ALL=C sort "$_c_w/head" | LC_ALL=C comm -23 "$_c_w/all" - > "$_c_w/rest" || return 1
	cat "$_c_w/head" "$_c_w/rest" > "$_c_w/list" || return 1
	(cd "$_c_d" && cpio -o -H newc --renumber-inodes --ignore-devno < "$_c_w/list" > "$_c_o") || return 1
	[ -s "$_c_w/head" ] || return 0
	# the head again: BusyBox renumbers in the list's order, from 1; a dir or a node carries no data
	_c_i=0
	while IFS= read -r _c_n; do
		_c_i=$((_c_i + 1))
		_c_s=$(stat -c '%f %u %g %h %Y %t %T' "$_c_d/$_c_n") || return 1
		# shellcheck disable=SC2086 # stat's seven fields, split: digits and hex alone, no glob character
		_c_hdr "$_c_i" "$_c_n" 0 0 $_c_s >> "$_c_w/z" || return 1
		# shellcheck disable=SC2086 # the same
		_c_hdr "$_c_i" "$_c_n" 1 1 $_c_s >> "$_c_w/r" || return 1
	done < "$_c_w/head"
	_c_l=$(wc -c < "$_c_w/z") || return 1
	if ! head -c "$_c_l" "$_c_o" | cmp -s - "$_c_w/z"; then
		echo "root_cpio: BusyBox cpio did not write the head of $_c_d as expected: its device numbers are not restored" >&2
		return 1
	fi
	{ cat "$_c_w/r" && tail -c +"$((_c_l + 1))" "$_c_o"; } > "$_c_w/cpio" && cat "$_c_w/cpio" > "$_c_o"
}
# _c_hdr INO NAME KEEP_MAJOR KEEP_MINOR MODE UID GID NLINK MTIME MAJOR MINOR (stat's %f %u %g %h %Y %t %T, the mode
# and the numbers in hex): the newc header of NAME, a dir or a device node (no data), its name, NUL and padding;
# MAJOR and MINOR written when KEEP_*, else 0
_c_hdr() {
	_ch_ma=0 _ch_mi=0
	[ "$3" = 1 ] && _ch_ma=0x${10}
	[ "$4" = 1 ] && _ch_mi=0x${11}
	_ch_ns=$(($(printf %s "$2" | wc -c) + 1))
	printf '070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%s\000' "$1" "0x$5" "$6" "$7" "$8" "$9" 0 0 0 \
		"$_ch_ma" "$_ch_mi" "$_ch_ns" 0 "$2" || return 1
	_ch_p=$(((4 - (110 + _ch_ns) % 4) % 4))
	while [ "$_ch_p" -gt 0 ]; do printf '\000'; _ch_p=$((_ch_p - 1)); done
}

# builddate_epoch READ APK…: each apk's one builddate line, the largest kept
builddate_epoch() {
	_c_rd=$1 _c_be=0
	shift
	if [ $# -eq 0 ]; then
		echo "builddate_epoch: no apk named" >&2
		return 1
	fi
	for _c_apk; do
		_c_b=$("$_c_rd" "$_c_apk" | sed -n 's/^builddate = //p')
		case $_c_b in
		'' | *[!0-9]*)
			echo "no single numeric builddate in the .PKGINFO of ${_c_apk##*/}" >&2
			return 1
			;;
		esac
		[ "$_c_b" -le "$_c_be" ] || _c_be=$_c_b
	done
	echo "$_c_be"
}

# mod_closure ROOT KVER NAME…: the loop runs in this shell, so a failure returns from the function (a loop piped into
# sort is a subshell, and its exit ended only that subshell)
mod_closure() {
	_c_mr=$1 _c_mk=$2 _c_ml=
	shift 2
	for _c_mn; do
		_c_mo=$(modprobe -d "$_c_mr" -S "$_c_mk" -D "$_c_mn" 2>&1) || {
			printf '%s\n' "$_c_mo" >&2
			echo "modprobe -D $_c_mn failed in $_c_mr" >&2
			return 1
		}
		_c_ml="$_c_ml
$(printf '%s\n' "$_c_mo" | awk '$1 == "insmod" { print $2 }')"
	done
	printf '%s\n' "$_c_ml" | sed -e '/^$/d' -e "s|^$_c_mr/lib/modules/$_c_mk/||" | LC_ALL=C sort -u
}

own_outputs() {
	[ -n "$HOST_UID" ] || return 0
	chown -R "$HOST_UID:${HOST_GID:-$HOST_UID}" "$@"
}

# inputs_key SRCDIR: one "sha256  path" line per input of the closure other than dl-cdn's indexes, in a fixed order:
# config/packages; the site (R171), "sha256  site:NAME", NAME being TOWEROS_SITE (default example) and the sha256 being
# of its site_packages and site_fetches lines (every module's packages, which the base adds, and [fetch]es, which the
# fetch downloads, whichever modules the site enables); fetched; the apk trust anchor; and the two files that turn them
# into repo/ (tools/towerdev/fetch.py, the builder's Dockerfile; build/fetch.sh until the fetch became Python, so every
# older inputs.key differs once). The fetch lines carry each module's and fetch's name, version and URLs, so the site
# line moves when a module is renamed or a URL changes with the same pinned file (one fresh fetch, never a stale one);
# not the pin (R191): a changed pin alone reuses the inputs whole, whose upstream step keeps a file only when it has
# its pin and downloads every other. An absent file is a "-  path" line, a site without system.conf "-  site:NAME".
# rc 1 when the site does not resolve. The fetch writes it as inputs.key; build/reuse.sh compares it with the
# snapshot's (§2.4, R104).
inputs_key() {
	_c_kf "$1" config/packages
	_c_ks=${TOWEROS_SITE:-example}
	if [ -f "$1/sites/$_c_ks/system.conf" ]; then
		_c_kp=$(site_packages "$1/sites/$_c_ks" "$1") && _c_kx=$(site_fetches "$1/sites/$_c_ks" "$1") || return 1
		_c_kx=$(printf '%s\n' "$_c_kx" | cut -f1-3,5-)
		printf '%s  site:%s\n' "$(printf 'packages %s\n%s\n' "$_c_kp" "$_c_kx" | sha256sum | cut -d' ' -f1)" "$_c_ks"
	else
		printf -- '-  site:%s\n' "$_c_ks"
	fi
	for _c_f in config/fetched config/apk-keys.sha256 tools/towerdev/fetch.py build/Dockerfile; do _c_kf "$1" "$_c_f"; done
}
# _c_kf SRCDIR PATH: inputs_key's line for one file
_c_kf() {
	if [ -f "$1/$2" ]; then
		printf '%s  %s\n' "$(sha "$1/$2")" "$2"
	else
		printf -- '-  %s\n' "$2"
	fi
}
