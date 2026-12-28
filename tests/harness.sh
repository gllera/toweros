# tests/harness.sh: the shared unit-test harness (design §5.1). Sourced by every tests/*.test.sh:
# shellcheck shell=sh disable=SC2016,SC2059
#   . "$(dirname "$0")/harness.sh"
# POSIX sh (no local, no ${s:i:1}), so suites may also run under dash and bash --posix.
#
# Provides
#   t NAME                 start a case: reset the world (fixture trees, $T/calls, $T/kmsg, stubs)
#   check DESC CMD...      pass when CMD succeeds; on failure print DESC and the case name, and return 1
#                          (never chain a second assertion with &&: it would run after check, unasserted;
#                          the static suite rejects that; a diagnostic after || is fine)
#   not CMD...             negation usable inside check
#   eq GOT WANT            equal, else prints want/got (for check)
#   alive PID / gone PID   the process is alive / dead within ~2 s (real time; $SLEEP_BIN = the real sleep)
#   git_sandbox            HOME under $T, no operator git config, author t (the host suites that run git)
#   require HINT CMD...    SKIP the rest of the suite (finish, passed) when a CMD is missing here
#   site_val FILE KIND NAME KEY  the first value of KEY in [KIND NAME] ("-": a singleton) of a system.conf (R171)
#   require_root HINT      the same unless uid 0 (a suite whose code chowns to 0:0); HARNESS_UID overrides `id -u`
#   finish                 print the tally; exit 1 on any failure (call it last). A suite that exits without it
#                          prints "<suite>: exited before finish" and fails
#   $T                     temp root, removed on exit
#   HARNESS_AT_EXIT        a command the EXIT trap evals first (a suite's own cleanup: a helper process killed),
#                          where a trap of the suite's own would drop the harness's, and its check that finish ran
#   $ROOT                  the repo root; $TW_LIB = the lib.sh under test
#   stub NAME 'BODY'       $T/bin/NAME: appends "NAME $*" to $T/calls, then runs BODY (sh). Without BODY the
#                          default: prints $T/stub/NAME.out if present, exits with $T/stub/NAME.rc (default 0)
#                          (stub runs hash -r; a stub written by hand needs its own hash -r)
#   passthru NAME          a stub that logs and then runs the real NAME (from $REALPATH)
#   called 'LINE'          $T/calls has exactly this line
#   called_like 'BRE'      $T/calls has a line matching BRE
#   ncalls 'BRE'           prints the number of $T/calls lines matching BRE
#   before 'A' 'B'         the first line equal to A comes before the first line equal to B (both present)
#   before_like BRE BRE    the same with patterns
#   in_order BRE…          $T/calls has a line matching each BRE, each after the previous one's
#   logged 'BRE'           the kmsg fixture ($TW_KMSG) has a line matching BRE
#   wait_for FILE [S]      waits (real time, up to S s, default 5) for FILE to be non-empty
#   fx_efivar NAME VALUE   efivar fixture: 4 attribute bytes (06 00 00 00, BS|RT) + UTF-16LE VALUE + 00 00
#   fx_efivar_guid N V GUID the same under GUID (TW_GUID_TW: towerOS's own variables, NV|BS|RT)
#   fx_efivar_list NAME V… the same with each item NUL-terminated (LoaderEntries layout)
#   fx_cmdline 'WORDS'     $TW_PROC/cmdline
#   fx_uptime S            $TW_PROC/uptime = "S.00 S.00"; uptime_s prints the whole seconds
#   fx_entry FILE [TEXT]   $TW_STICK/loader/entries/FILE
#   fx_manifest ID [K=V…]  $TW_ETC/toweros-manifest with TOWEROS_ID=ID and the extra header lines
#   efivar_path NAME       the fixture file of efivar NAME
#   fx_busybox_root DIR    a chroot-able root: the running busybox and its musl loader copied into DIR, `busybox
#                          --install -s` run inside it (needs root and a dynamic busybox, as alpine's); rc 1 if not
#   fx_smartd DIR          a stand-in for smartd in a fx_busybox_root DIR: smartd 7.5's order and words for a config on
#                          stdin (its first syntax error, exit 2), knowing the directives by name alone; it leaves
#                          DIR/smartd.ran when it ran, and DIR/smartd.disks where the real one goes on to the disks
#   fx_modules DIR         DIR = a copy of modules/ whose samba takes the made-up tests/fixtures/samba/init.d-samba for
#                          the package's init script (its sha256 as render.sh's pin)
#   hexof FILE             the file's bytes as space-separated 2-digit hex (od), one line
#   fx_base_files DIR      what the base's policy reads (layer-checks.sh's base_* functions, check.sh's classes 3 to
#                          15) as a real base holds it, into a fx_busybox_root DIR: the policy files from rootfs/ and
#                          what the packages and image.sh make (/init, chrony's account and dir, a locked shadow,
#                          the bridge helper, swtpm's CA dir). No runlevel lists in usr/share/toweros: base_runlevels
#                          skips without them. Needs root
#
# Fixture roots (exported): TW_EFIVARS TW_SYS TW_PROC TW_RUN TW_DEV TW_ETC TW_STICK TW_VARLOG TW_KMSG TW_MODULES
# TW_MODLOOP TW_HDDSRC, and TH_EFIVARS TH_STICK TH_SYS TH_RUN TH_VARLOG pointing at the same trees.
# Stubbed by default (PATH=$T/bin:$PATH): sleep (advances $TW_PROC/uptime by its argument, never really sleeps),
# reboot, blkid, mount, modprobe, zpool, virsh, arping, chattr, setsid, flock. setsid only logs (it does not run
# its command); a suite that needs the command run overrides it.

ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
TW_LIB=${TW_LIB:-$ROOT/rootfs/usr/lib/toweros/lib.sh}
# no suite inherits TOWEROS_SITE, so the code each suite runs (build.sh, common.sh) keeps its own default, example
# (or a fork's DEFAULT_SITE), unless the suite sets the knob itself (R171)
unset TOWEROS_SITE
REALPATH=$PATH
T=$(mktemp -d "${TMPDIR:-/tmp}/toweros-test.XXXXXX") || exit 1
_fin=
HARNESS_AT_EXIT=
# the EXIT trap: a suite that ends without finish (an `exit 0` in a sourced library's code, say) is not a pass; a
# nonzero status it already has (130/143 from INT/TERM, a deliberate exit 1) is kept; a signal's 130/143 is not reported as a bypassed finish
# shellcheck disable=SC2154
trap '_rc=$?; eval "$HARNESS_AT_EXIT"; rm -rf "$T"; [ -n "$_fin" ] || { [ "$_rc" -eq 130 ] || [ "$_rc" -eq 143 ] || echo "$SUITE: exited before finish"; [ "$_rc" -ne 0 ] || _rc=1; }; exit "$_rc"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export ROOT TW_LIB REALPATH T

TW_EFIVARS=$T/efivars TW_SYS=$T/sys TW_PROC=$T/proc TW_RUN=$T/run TW_DEV=$T/dev TW_ETC=$T/etc
TW_STICK=$T/stick TW_VARLOG=$T/varlog TW_KMSG=$T/kmsg TW_MODULES=$T/modules TW_MODLOOP=$T/modloop
TW_HDDSRC=$T/hddsrc
export TW_EFIVARS TW_SYS TW_PROC TW_RUN TW_DEV TW_ETC TW_STICK TW_VARLOG TW_KMSG TW_MODULES TW_MODLOOP TW_HDDSRC
TH_EFIVARS=$TW_EFIVARS TH_STICK=$TW_STICK TH_SYS=$TW_SYS TH_RUN=$TW_RUN TH_VARLOG=$TW_VARLOG
export TH_EFIVARS TH_STICK TH_SYS TH_RUN TH_VARLOG
PATH=$T/bin:$PATH
export PATH
SLEEP_BIN=$(PATH=$REALPATH command -v sleep) # the real sleep (PATH's is the stub)
TW_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
TW_GUID_TW=8c3a1f2e-5b7d-4e19-9a6c-0d2f4b6e8a1c # lib.sh's own vendor GUID (towerOS variables)

pass=0 fail=0 tname=
SUITE=$(basename "$0" .test.sh)

# ---------------------------------------------------------------- stubs
stub() { # stub NAME ['BODY']
	_stub_file "$@"
	chmod +x "$T/bin/$1"
	hash -r # the shell may have cached the real NAME's path
}
_stub_file() { # NAME ['BODY']: stub's script, not yet executable
	{
		printf '#!/bin/sh\n'
		printf 'echo "%s $*" >> "%s/calls"\n' "$1" "$T"
		if [ $# -ge 2 ]; then
			printf '%s\n' "$2"
		else
			printf '[ -f "%s/stub/%s.out" ] && cat "%s/stub/%s.out"\n' "$T" "$1" "$T" "$1"
			printf 'exit "$(cat "%s/stub/%s.rc" 2>/dev/null || echo 0)"\n' "$T" "$1"
		fi
	} > "$T/bin/$1"
}
passthru() { stub "$1" "PATH=\"\$REALPATH\" exec $1 \"\$@\""; }

default_stubs() { # fresh's, into the empty $T/bin: one chmod and one hash -r for all (it runs before every case)
	for s in reboot blkid mount modprobe zpool virsh arping chattr setsid flock; do _stub_file "$s"; done
	# sleep: advance the uptime fixture by the whole seconds of its argument; never block
	_stub_file sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime" 2>/dev/null); u=${u%%.*}; s=${1%%.*}
case $u in ""|*[!0-9]*) u=0;; esac; case $s in ""|*[!0-9]*) s=0;; esac
u=$((u + s)); echo "$u.00 $u.00" > "$TW_PROC/uptime"'
	chmod +x "$T/bin/"*
	hash -r
}

# ---------------------------------------------------------------- world reset
fresh() {
	rm -rf "${T:?}/bin" "$T/stub" "$T/efivars" "$T/sys" "$T/proc" "$T/run" "$T/dev" "$T/etc" "$T/stick" \
		"$T/varlog" "$T/modules" "$T/modloop" "$T/hddsrc" "$T/work"
	hash -r
	mkdir -p "$T/bin" "$T/stub" "$TW_EFIVARS" "$TW_SYS" "$TW_PROC/sys/vm" "$TW_RUN" "$TW_DEV" "$TW_ETC" \
		"$TW_STICK/loader/entries" "$TW_STICK/toweros" "$TW_VARLOG" "$TW_MODULES" "$TW_MODLOOP" "$TW_HDDSRC" "$T/work"
	: > "$T/calls"
	: > "$TW_KMSG"
	: > "$TW_PROC/cmdline"
	echo "60.00 60.00" > "$TW_PROC/uptime"
	default_stubs
}

# ---------------------------------------------------------------- cases and checks
t() { tname=$1; fresh; }
bad() { fail=$((fail + 1)); printf 'FAIL [%s] %s\n' "$tname" "$*"; }
check() { # check DESCRIPTION COMMAND...: rc 0 on a pass, 1 on a failure (so `check … || diagnostic` works)
	_d=$1; shift
	if "$@"; then pass=$((pass + 1)); else bad "$_d"; return 1; fi
}
not() { ! "$@"; }
eq() { [ "$1" = "$2" ] || { printf '    want [%s]\n    got  [%s]\n' "$2" "$1"; return 1; }; }
alive() { [ -r "/proc/$1/stat" ] && [ "$(cut -d' ' -f3 "/proc/$1/stat")" != Z ]; }
gone() { # gone PID: dead (absent or a zombie) within ~2 s (real time)
	_n=0
	while [ "$_n" -lt 20 ]; do
		alive "$1" || return 0
		"$SLEEP_BIN" 0.1
		_n=$((_n + 1))
	done
	return 1
}
git_sandbox() { # git reads no operator config (signing, hooks, default branch) and commits as t
	unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR \
		GIT_NAMESPACE GIT_PREFIX
	HOME=$T/home GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
	export HOME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME \
		GIT_COMMITTER_EMAIL
	mkdir -p "$HOME"
}
site_val() { # site_val FILE KIND NAME KEY: the first value of KEY in [KIND NAME] ("-" for a singleton) of the system.conf
	# FILE, verbatim, through sysconf.awk's TAB records (kind, name, key, value); nothing when absent or unparsable (R171)
	LC_ALL=C awk -f "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$1" 2> /dev/null |
		awk -F '\t' -v k="$2" -v n="$3" -v f="$4" '$1 == k && $2 == n && $3 == f { print $4; exit }'
}
require() { # require HINT CMD…: every CMD must exist, else "<suite>: SKIP: no CMD here (HINT)" and the suite ends, passed
	_h=$1; shift
	for _c; do
		command -v "$_c" > /dev/null 2>&1 || { echo "$SUITE: SKIP: no $_c here ($_h)"; finish; }
	done
}
require_root() { # require_root HINT: SKIP unless uid 0 ($HARNESS_UID, default id -u)
	[ "${HARNESS_UID:-$(id -u)}" = 0 ] || { echo "$SUITE: SKIP: not root here ($1)"; finish; }
}
finish() {
	_fin=1
	printf '%s: %d passed, %d failed\n' "$SUITE" "$pass" "$fail"
	[ "$fail" -eq 0 ]
	exit
}

called() { grep -qxF -- "$1" "$T/calls"; }
called_like() { grep -q -- "$1" "$T/calls"; }
ncalls() { grep -c -- "$1" "$T/calls"; }
before() { # before 'A' 'B'
	_a=$(grep -nxF -- "$1" "$T/calls" | head -n 1 | cut -d: -f1)
	_b=$(grep -nxF -- "$2" "$T/calls" | head -n 1 | cut -d: -f1)
	[ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ]
}
before_like() { # before_like 'BRE-A' 'BRE-B': the first line matching A comes before the first matching B
	_a=$(grep -n -- "$1" "$T/calls" | head -n 1 | cut -d: -f1)
	_b=$(grep -n -- "$2" "$T/calls" | head -n 1 | cut -d: -f1)
	[ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ]
}
in_order() { # in_order BRE…: a line matching each BRE, each after the previous match
	_n=0
	for _p; do
		_l=$(grep -n -- "$_p" "$T/calls" | awk -F: -v n="$_n" '$1 > n { print $1; exit }')
		[ -n "$_l" ] || { printf '    no line after %s matching [%s]\n' "$_n" "$_p"; return 1; }
		_n=$_l
	done
}
logged() { grep -q -- "$1" "$TW_KMSG"; }
wait_for() { # real time: PATH's sleep is the stub
	_n=0
	while [ ! -s "$1" ] && [ "$_n" -lt "$(( ${2:-5} * 10 ))" ]; do
		PATH=$REALPATH sleep 0.1
		_n=$((_n + 1))
	done
	[ -s "$1" ]
}

# ---------------------------------------------------------------- fixtures
efivar_path() { printf '%s/%s-%s\n' "$TW_EFIVARS" "$1" "$TW_GUID"; }
_u16() { # UTF-16LE of ASCII $1 as printf octal escapes (no terminator)
	_s=$1 _o=
	while [ -n "$_s" ]; do
		_c=${_s%"${_s#?}"}
		_s=${_s#?}
		_o="$_o$(printf '\\%03o' "'$_c")\\000"
	done
	printf '%s' "$_o"
}
fx_efivar() { # NAME VALUE
	printf "\\006\\000\\000\\000$(_u16 "$2")\\000\\000" > "$(efivar_path "$1")"
}
fx_efivar_guid() { # NAME VALUE GUID: the same under another vendor GUID (lib.sh's TW_GUID_TW for towerOS's own)
	printf "\\007\\000\\000\\000$(_u16 "$2")\\000\\000" > "$TW_EFIVARS/$1-$3"
}
fx_efivar_list() { # NAME ITEM...
	_n=$1; shift
	_f="\\006\\000\\000\\000"
	for _i; do _f="$_f$(_u16 "$_i")\\000\\000"; done
	printf "$_f" > "$(efivar_path "$_n")"
}
fx_cmdline() { printf '%s\n' "$1" > "$TW_PROC/cmdline"; }
fx_uptime() { echo "$1.00 $1.00" > "$TW_PROC/uptime"; }
uptime_s() { _u=$(cut -d' ' -f1 "$TW_PROC/uptime"); echo "${_u%%.*}"; }
startof() { sed 's/.*) //' "/proc/$1/stat" | cut -d' ' -f20; } # PID's start time: field 22 of its stat
procpid() { ln -sfn "/proc/$1" "$TW_PROC/$1"; }                 # $TW_PROC/PID is /proc/PID, as on the host
live_timer() { procpid $$ && echo "$$ $(startof $$)" > "$SWD/timer"; } # DIR/timer names a running process: this one
# whole: every kernel-log record at most 1024 bytes, newline included (/dev/kmsg drops a longer write whole)
whole() { awk 'length($0) > 1023 { exit 1 }' "$TW_KMSG"; }
# sigign WHO SIG: signal number SIG is ignored in the SigIgn mask $T/work/WHO.sigign recorded
sigign() { _m=$(cat "$T/work/$1.sigign") && [ $(((0x$_m >> ($2 - 1)) & 1)) -eq 1 ]; }
_newc_hdr() { # NAME MODE UID GID SIZE INO: a newc header, the name, its padding
	printf '070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%s\000' "$6" "$2" "$3" "$4" 1 0 "$5" 0 0 0 0 \
		"$((${#1} + 1))" 0 "$1"
	_newc_pad "$((110 + ${#1} + 1))"
}
_newc_pad() { head -c "$(((4 - $1 % 4) % 4))" /dev/zero; } # N: zeros up to a multiple of 4
fx_entry() { printf '%s\n' "${2:-title x}" > "$TW_STICK/loader/entries/$1"; }
fx_manifest() { # ID [KEY=VALUE...]
	{
		echo "TOWEROS_ID=$1"
		shift
		for _kv; do echo "$_kv"; done
		echo "# pkg busybox-1.37.0-r30 x86_64 {busybox} (GPL-2.0-only) [installed]"
	} > "$TW_ETC/toweros-manifest"
}
fx_busybox_root() { # DIR
	_bb=$(readlink -f "$(command -v busybox)") && [ -n "$_bb" ] || return 1
	mkdir -p "$1/bin" "$1/sbin" "$1/usr/bin" "$1/usr/sbin" "$1/lib" "$1/etc" "$1/tmp" "$1/dev" "$1/proc" || return 1
	cp "$_bb" "$1/bin/busybox" || return 1
	for _ld in /lib/ld-musl-*.so.1; do [ -e "$_ld" ] && cp "$_ld" "$1/lib/"; done
	chmod 1777 "$1/tmp"
	chroot "$1" /bin/busybox --install -s || return 1
}
fx_modules() { # DIR
	cp -a "$ROOT/modules" "$1" || return 1
	_s=$(sha256sum < "$ROOT/tests/fixtures/samba/init.d-samba") && [ -n "$_s" ] || return 1
	sed -i "s/^SAMBA_STOCK_SHA256=.*/SAMBA_STOCK_SHA256=${_s%% *}/" "$1/samba/render.sh"
}
fx_base_files() { # DIR
	for _p in etc/inittab etc/ssh/sshd_config etc/modprobe.d/toweros.conf etc/modprobe.d/kvm.conf \
		etc/sysctl.d/90-toweros.conf etc/network/interfaces etc/modules etc/conf.d/watchdog etc/conf.d/libvirt-guests \
		usr/lib/toweros/lib.sh usr/libexec/toweros/backstop usr/libexec/toweros/bless usr/libexec/toweros/layer-build \
		usr/local/sbin/prep-xml.sh usr/local/bin/tower-health usr/local/sbin/tower-update usr/local/sbin/tower-init \
		usr/local/sbin/tower-config; do
		mkdir -p "$1/${_p%/*}" && cp -p "$ROOT/rootfs/$_p" "$1/$_p" && chown 0:0 "$1/$_p" || return 1
	done
	rm -f "$1/init" && ln -s /sbin/init "$1/init" || return 1
	mkdir -p "$1/var/lib/chrony" "$1/usr/lib/qemu" && chown 101:102 "$1/var/lib/chrony" || return 1
	printf 'root:*::0:::::\n' > "$1/etc/shadow" && chown 0:42 "$1/etc/shadow" && chmod 0640 "$1/etc/shadow" || return 1
	[ -f "$1/etc/passwd" ] || printf 'root:x:0:0:root:/root:/bin/sh\n' > "$1/etc/passwd" || return 1
	[ -f "$1/etc/group" ] || printf 'root:x:0:\nusers:x:100:\n' > "$1/etc/group" || return 1
	echo 'chrony:x:101:102:chrony:/var/log/chrony:/sbin/nologin' >> "$1/etc/passwd" || return 1
	echo 'chrony:x:102:' >> "$1/etc/group" || return 1
	mkdir -p "$1/var/lib/swtpm-localca" && chown 36:34 "$1/var/lib/swtpm-localca" && chmod 0750 "$1/var/lib/swtpm-localca" ||
		return 1
	: > "$1/usr/lib/qemu/qemu-bridge-helper" && chown 0:36 "$1/usr/lib/qemu/qemu-bridge-helper" &&
		chmod 4710 "$1/usr/lib/qemu/qemu-bridge-helper"
}
fx_smartd() { # DIR
	mkdir -p "$1/usr/sbin" && cat > "$1/usr/sbin/smartd" << 'SMARTD' && chmod 0755 "$1/usr/sbin/smartd"
#!/bin/sh
echo "$*" > /smartd.ran
[ "$*" = '-q onecheck -c -' ] || { echo "stand-in: arguments: $*"; exit 1; }
bad() { echo "$1"; echo 'Configuration file <stdin> has fatal syntax errors.'; exit 2; }
echo 'Opened configuration file <stdin>'
n=0
# no -r: a \ at a line's end joins the next one, as in smartd.conf
while read dev words; do
	n=$((n + 1))
	case $dev in '' | '#'*) continue ;; DEVICESCAN) break ;; esac
	set -- ${words%%#*}
	[ $# -gt 0 ] || echo "Drive: $dev, implied '-a' Directive on line $n of file <stdin>"
	while [ $# -gt 0 ]; do
		case $1 in
		-a | -H | -f | -t) shift ;;
		-d | -n | -s | -m | -M | -W | -o | -S | -l)
			[ $# -gt 1 ] || bad "File <stdin> line $n (drive $dev): Missing argument to $1 Directive"
			shift 2 ;;
		*) bad "File <stdin> line $n (drive $dev): unknown Directive: $1"; shift ;;
		esac
	done
done
: > /smartd.disks
exit 17
SMARTD
}
hexof() { od -An -v -tx1 "$1" | tr -s ' \n' '  ' | sed 's/^ //; s/ $//'; }
want_bytes() { # VALUE: efivar_set's bytes for VALUE, as hexof prints them
	printf '07 00 00 00'
	for _b in $(printf '%s' "$1" | od -An -v -tx1); do printf ' %s 00' "$_b"; done
	printf ' 00 00\n'
}
holds() { eq "$(hexof "$1" 2> /dev/null)" "$(want_bytes "$2")"; } # holds FILE VALUE: efivar_set's bytes for VALUE
oneshot_is() { holds "$(efivar_path LoaderEntryOneShot)" "$1"; }
no_oneshot() { [ ! -e "$(efivar_path LoaderEntryOneShot)" ]; }

fresh
