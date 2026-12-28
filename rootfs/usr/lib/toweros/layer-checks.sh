# shellcheck shell=sh disable=SC2015
# /usr/lib/toweros/layer-checks.sh: the generic checks that a built layer matches its system.conf (R171). Sourced by
# layer-build and, later, build/check.sh after lib.sh, site.sh, sections.sh and modules.sh (it uses opt_refused, sc_*,
# render_own, _sec_sshd, _sec_scrub, _sec_tz, host_iface, has, modprobe_lines' program and mod_checks), by
# build/check-timers.sh after modules.sh alone (base_timers), and by site_validate (common.sh of the build) on the build
# host, for layer_refusals and layer_notes. POSIX sh (BusyBox ash, dash). SC2015: every `A && B || C` here means C
# unless both hold.
#
# layer_run_checks RECS ROOT MODLIST SITEDIR   every check of a built layer, in order: layer_checks RECS ROOT, each
#   module's of MODLIST (mod_resolve's lines; mod_checks), then SITEDIR/checks.sh's as "site" when it exists, then
#   layer_names SITEDIR. Their lines on stdout; rc the number of those calls that failed (0: all passed). No NOTE:
#   layer-build says those once the layer is built, as build/check.sh runs these checks again on the built root.
#
# layer_names SITEDIR   no name in the site, which the stick holds in site/, is one its FAT cannot hold: one with a
#   control character or one of : * ? " < > |, or one that ends in a dot or a blank (each fails with the image's vfat;
#   the builder's mtools too, but for a dot after another dot or a blank, which it writes and no host can then read).
#   On the build box (no etc/toweros-manifest) no two names of a directory differ in their case alone either: mtools
#   cannot write both, so no stick is made of the site, but a host's vfat keeps such a pair unless both fit 8.3, and its
#   site may have one. What else mtools alone cannot write (con, é) mkstick.sh names. A tab, a newline and a backslash
#   are layer_diff's. One "check: FAIL layer: …" line each on stdout. rc 0 none, 1 at least one. The build's preflight
#   (site_validate) runs it too, before anything is built.
#
# layer_hidden RECS ROOT SITEDIR   one "layer: NOTE: …" line on stderr per file of the site's rootfs/, or of an enabled
#   site module's files/, under a mountpoint of ROOT's state-mounts (or /var/lib/nfs with [module nfs], whose init
#   script mounts it), naming the deepest: the layer lays it, and the dataset mounted there hides it at every boot. Not
#   an empty file: a module ships one to have its directory made on the dataset (state-skel). rc 0. layer-build runs it.
#
# layer_checks RECS ROOT   RECS is sc_parse's records of the site's system.conf; ROOT the staged (or unpacked) root.
#   (a) render_own into an empty dir: every file it writes equals ROOT's, byte for byte
#   (b) sshd_config holds the ListenAddress, AllowUsers and PermitRootLogin lines render_edits writes (and no other
#       of those keys, an Include's files read, none under a Match); the base's own lines are base_sshd's, (g)
#   (c) with [user root] keys: root/.ssh/authorized_keys is the keys exactly, 0600 0:0, in a 0700 root/.ssh
#   (d) each [pool] scrub-day line is in etc/crontabs/root, whatever its blanks (has); etc/localtime equals
#       usr/share/zoneinfo/<timezone>
#   (e) every enabled module has its module.conf in ROOT (usr/share/toweros/modules/ or etc/toweros/site/modules/),
#       and it parses; then every module's [fetch], enabled or not, from ROOT's copies of those two dirs, is the
#       base's file (the build lays every module's): mod_pins_check, check.sh class 3's own, its lines as MESSAGE
#       (a site that replaces any module's fetched file fails). Skipped under TW_FETCH_SKIP=1 (tests only).
#   (f) layer_refusals RECS (below)
#   (g) the base's policy, which every site keeps (below): base_paths, base_inittab, base_sshd, base_programs, base_lvm,
#       base_owners, base_kernel, base_runlevels ROOT ${TW_SHARE:-/usr/share/toweros} (the base's lists: layer-build's
#       TW_SHARE is the base root's, which no site file reaches) with the enabled modules' [service]s, from ROOT's
#       copies of their module.conf, and base_timers ROOT with the [kernel] cmdline words ("production timers: "
#       before each line): check.sh's classes 3 to 15 run the same functions, so a host's layer build runs every
#       check a site can trip (R174). Before base_runlevels, a [service] that its runlevel has already, from the base
#       or from another module, is a miss that names the module, the service and who has it
#   (h) each mountpoint of usr/share/toweros/state-mounts (tower-state's reading: blank and # lines skipped, the first
#       two words) is no link of ROOT and under none: the kernel mounts at the link's target, so the mount table, which
#       bless's L2, tower-state and the switch match the mountpoint against, would show another path (a module's
#       [dataset] mount is canonical already, modules.sh's _mod_load; this needs the root). A last line without its
#       newline (a site's own copy of the file) is refused: its readers take whole lines alone
#   Every path (a), (b), (c), (d), (e) and (h) read is refused when it is a link or sits under a link out of ROOT.
# Every miss prints "check: FAIL layer: MESSAGE" on stdout. rc 0 none, 1 at least one. Scratch under TW_TMP_ROOT
# (default ${TMPDIR:-/tmp}), removed on return.
#
# The base's policy: what the base sets and every site keeps, judged in a combined ROOT (the base with a layer over
# it, or a staged root), one copy of each rule (R174). build/check.sh runs each as its class ("check: FAIL <n>
# MESSAGE"), layer_checks as its (g) ("check: FAIL layer: MESSAGE"). Each prints one MESSAGE line per miss on stdout
# and returns 0 none, 1 at least one; a file it reads that is a link, or sits under a link out of ROOT, is a miss.
#   base_paths ROOT       (class 3) /init links to /sbin/init, /sbin/init to /bin/busybox; no /etc/hostid,
#                         /sbin/hotplug, /etc/libvirt/qemu/networks, /usr/share/zfs/zfs-tests; no */man/* and no
#                         */share/doc/* path
#   base_inittab ROOT     (class 4, §3.5, R37) ::once:/sbin/openrc default; toweros-deadline is the first ::shutdown:
#                         action; no ::wait: or ::reboot: line
#   base_sshd ROOT        (class 5, §3.15) sshd_config's PasswordAuthentication no, KbdInteractiveAuthentication no,
#                         AllowTcpForwarding local, Subsystem sftp internal-sftp, AuthorizedKeysFile, X11Forwarding no:
#                         each line is there, and is the one sshd takes, the first of its keyword before any Match (or
#                         AllowTcpForwarding no; Subsystem with arguments); no Match block sets another value of the
#                         two *Authentication; every Include is read (_bp_sshd)
#   base_programs ROOT    (class 6) prep-xml.sh, tower-health, tower-update, tower-init, tower-config and layer-build
#                         are executable files
#   base_owners ROOT      (class 8) /var/lib/chrony chrony's uid:gid in ROOT's passwd and group (apk gives them in
#                         install order: a module's package can move them), /etc/shadow 0:42 with root locked as
#                         root:*:: (its fields 2 and 3 * and empty, as image.sh leaves them: layer.sh's layer_rec
#                         masks a live shadow's root line so, toweros-early's hash set at boot), qemu-bridge-helper
#                         0:36 4710, /var/lib/swtpm-localca 36:34 750 (swtpm_setup, run as qemu, makes its CA there;
#                         R187)
#   base_runlevels ROOT LISTDIR SERVICES   (class 9, R22) LISTDIR holds the base's runlevels and order.expect (the
#                         format of config/'s; without LISTDIR/runlevels it does nothing): ROOT's copies in
#                         usr/share/toweros/ are those; the links of etc/runlevels/ are LISTDIR/runlevels' and the
#                         "RUNLEVEL SERVICE" lines of the file SERVICES, each to /etc/init.d/SERVICE; ROOT's own
#                         rc-depend (in a chroot, a clean environment) orders each runlevel as order.expect says. What
#                         rc-depend leaves in ROOT's run/openrc/ goes when ROOT had none (a layer never carries it)
#   base_kernel ROOT      (class 10, §3.15) modprobe.d/toweros.conf's lines (has -k: as kmod reads the file), no
#                         line that applies to efi_pstore (an options, install, remove, softdep or alias line: below)
#                         in the modprobe.d dirs kmod 34 reads (below); kvm.conf's lines (has -k),
#                         sysctl.d/90-toweros.conf's disable_ipv6 and hardening lines (R187), the panic policy as the
#                         sysctl service leaves it, network/interfaces' lo, /etc/modules' list
#   base_lvm ROOT         (class 10, §3.15, R207) in a ROOT with LVM, the first line of etc/lvm/lvm.conf that is neither
#                         blank nor a comment is the base's global_filter line as it is (LVM ignores it inside another
#                         section), and no other line of an etc/lvm/*.conf that is no comment names global_filter
#   base_timers ROOT CMDLINE   (class 15, R124, R175) the production timer constants of bless and backstop;
#                         conf.d/watchdog and conf.d/libvirt-guests sourced against the production CMDLINE (a file),
#                         and their -T 360 and 180 lines; each constant set once and never again; no conf.d/watchdog.*
#                         or conf.d/libvirt-guests.* (OpenRC reads a conf.d/NAME.RUNLEVEL in place of conf.d/NAME);
#                         softdog armed (the lines that apply to it are exactly `options softdog nowayout=1
#                         soft_panic=1`) and iTCO_wdt off (blacklisted, no option) in what kmod 34 reads of the
#                         modprobe.d dirs: each top-level *.conf file (no dot file, no other name, no subdir's; a dir
#                         so named hides nothing), the first file of a name in kmod's order of the dirs, etc/, run/,
#                         usr/local/lib/, usr/lib/, lib/ (measured),
#                         so that a required line kmod skips is missing, and a line only there refuses nothing
#                         (the structural misses below still hold); build/check-timers.sh runs it alone
#   The modprobe.d dirs kmod 34 reads, etc/, run/, lib/, usr/lib/ and usr/local/lib/modprobe.d, each read as kmod reads
#   it (_bp_modprobe: every file under it, any depth, a superset of kmod's *.conf, which fails closed for a refusal:
#   base_kernel's efi_pstore refusal reads it; base_timers runs _bp_modprobe for the structural misses alone, and its
#   requirements and its content refusals read kmod's own set, above), through modprobe_lines' program,
#   with the lines that apply to a module NAME as kmod applies them to `modprobe NAME` (_bp_applies: options and
#   blacklist of NAME itself; install, remove, softdep and alias whose name, a pattern, matches NAME, kmod's fnmatch;
#   each measured with the image's kmod 34.2). A miss, and not read: a path of the five that is no directory (kmod reads
#   it as a file), a link under one, at any depth (kmod reads a *.conf one at its target; the base ships none), an
#   entry that is neither a file nor a directory (kmod reads a *.conf fifo), and a dir that find or awk fails to read:
#   the checks never pass what they did not read
#
# layer_refusals RECS   what this release refuses from the records alone, no root read: what its boot side cannot
#   take (ip4 = dhcp; no gw4; an address anywhere but [bridge br0] with ports = lan0, or without [nic lan0]; a
#   [user NAME] other than root); an import key on [pool nvme] or [pool hdd], which the base imports whatever it
#   says (R209); [passthrough] bdfs without ids (bless's L3 finds bdfs on vfio-pci, and
#   only ids binds a device to it); a [kernel] cmdline word no entry's options carry (lib.sh's opt_refused, one line
#   each: gen_install and check.sh class 11 refuse it too, R174); a [module vm-backup] replica that tower-vm-backup
#   refuses every night (SRC = DST, or a DST that has another SRC). A root with no key is no refusal (layer_notes).
#   One "check: FAIL layer: MESSAGE" line each on stdout, in that order. rc 0 none, 1 at least one. layer_checks runs
#   it as its (f); build.sh's preflight runs it (site_validate) before an id is taken, so a refusal costs no build.
#
# layer_notes RECS   what this release takes but says, from the records alone: a [pool NAME] but nvme and hdd with no
#   import key (the base does not import it: one line each, on stderr, R209); root with no key (no `key` in
#   [user root], or no [user root] at all: sshd lets nobody in) prints "layer: NOTE: [user root] has no key: root logs
#   in on the console only" on stderr; so do a replica's SRC that has another DST too (both are made, but tower-health's
#   one line a source is the last one's), a DST under its SRC and a replica given twice. rc 0. build.sh's preflight
#   runs it (site_validate, after layer_refusals pass), and layer-build on a host alone, so a build says it once;
#   layer_checks does not.

_lc_fail() { echo "check: FAIL layer: $*"; _lc_bad=1; }

layer_run_checks() {
	_lrc_n=0
	layer_checks "$1" "$2" || _lrc_n=$((_lrc_n + 1))
	# shellcheck disable=SC2154 # _mod_tab is modules.sh's
	while IFS=$_mod_tab read -r _lrc_m _lrc_d; do
		[ -n "$_lrc_m" ] || continue
		mod_checks "$1" "$_lrc_m" "$_lrc_d" "$2" || _lrc_n=$((_lrc_n + 1))
	done < "$3"
	[ ! -f "$4/checks.sh" ] || mod_checks "$1" site "$4" "$2" site || _lrc_n=$((_lrc_n + 1))
	layer_names "$4" || _lrc_n=$((_lrc_n + 1))
	return "$_lrc_n"
}

layer_names() {
	_ln_h=0
	[ ! -f "${TW_ETC:-/etc}/toweros-manifest" ] || _ln_h=1
	! (cd "$1" && find .) | sed -n 's|^\./||p' | LC_ALL=C sort | LC_ALL=C awk -v host="$_ln_h" '
		function no(why) { print "check: FAIL layer: the stick\047s FAT cannot hold the name " $0 ": " why }
		{
			base = $0
			sub(/.*\//, "", base)
			id = substr($0, 1, length($0) - length(base)) tolower(base)
			if (base ~ /[:*?"<>|\001-\010\013-\037]/) no("it has one of : * ? \" < > | or a control character")
			else if (base ~ /[. ]$/) no("it ends in a dot or a blank")
			else if (!host && id in seen)
				print "check: FAIL layer: " $0 " and " seen[id] " differ in their case alone: the build\047s FAT" \
					" tools cannot write both to a stick: rename or remove one"
			else seen[id] = $0
		}' | grep .
}

layer_hidden() {
	_lh_m=$(
		cat "$2/usr/share/toweros/state-mounts" 2> /dev/null
		! sc_has "$1" module nfs || echo 'nvme/sys/nfs /var/lib/nfs' # its init script mounts it, tower-state does not
	)
	for _lh_d in rootfs $(sc_names "$1" module | sed 's|.*|modules/&/files|'); do
		(cd "$3/$_lh_d" 2> /dev/null && find . -type f -size +0c) | sed 's|^\.||'
	done | LC_ALL=C sort -u | LC_ALL=C _lh_m=$_lh_m awk '
		BEGIN {
			n = split(ENVIRON["_lh_m"], l, "\n")
			for (i = 1; i <= n; i++) if (split(l[i], f, " ") >= 2 && f[1] !~ /^#/) {
				sub(/\/+$/, "", f[2])
				ds[f[2]] = f[1]
			}
		}
		{
			mp = ""
			for (m in ds) if (index($0, m "/") == 1 && length(m) > length(mp)) mp = m
			if (mp != "") print "layer: NOTE: " $0 " will not be seen: the state dataset " ds[mp] " is mounted over " mp \
				" at boot. Put the file there on the running machine"
		}' >&2
	return 0
}

# _lc_plain REL: REL under the root is not a link and no parent of it leads out of the root (a link would make a
# check judge the build host's file, or let a module's planted link stand in for the rendered one). rc 1 with the
# failure printed when it is; a missing REL is plain (the caller says "missing")
_lc_plain() {
	if [ -L "$_lc_root/$1" ]; then
		_lc_fail "/$1 is a link; system.conf renders a file"
		return 1
	fi
	_lc_parent "$1" && return 0
	_lc_fail "/$1 is outside the root (a parent directory is a link)"
	return 1
}

# _lc_parent REL: REL's parent directory resolves inside the root (rc 0), or is missing; rc 1 when it leads out
_lc_parent() {
	_lc_d=$(readlink -f "$_lc_root/${1%/*}" 2> /dev/null) || return 0
	case $_lc_d in
	"$_lc_rr" | "$_lc_rr"/*) return 0 ;;
	esac
	return 1
}

layer_checks() {
	_lc_recs=$1 _lc_root=$2 _lc_bad=0
	_lc_rr=$(readlink -f "$_lc_root") || return 1
	_lc_t=$(mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/layer-checks.XXXXXX") || return 1

	# (a)
	mkdir "$_lc_t/own"
	if render_own "$_lc_recs" "$_lc_t/own" 2> "$_lc_t/err"; then
		(cd "$_lc_t/own" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) > "$_lc_t/files"
		while IFS= read -r _lc_f; do
			[ -n "$_lc_f" ] || continue
			_lc_plain "$_lc_f" || continue
			cmp -s "$_lc_t/own/$_lc_f" "$_lc_root/$_lc_f" || _lc_fail "/$_lc_f is not what system.conf renders"
		done < "$_lc_t/files"
	else
		_lc_fail "system.conf does not render: $(cat "$_lc_t/err")"
	fi

	# (b)
	_lc_sshd=$_lc_root/etc/ssh/sshd_config
	_sec_sshd "$_lc_recs" /nonexistent > "$_lc_t/sshd" 2> /dev/null
	if ! _lc_plain etc/ssh/sshd_config; then
		:
	elif [ -f "$_lc_sshd" ]; then
		while IFS= read -r _lc_l; do
			[ -n "$_lc_l" ] || continue
			grep -qxF -- "$_lc_l" "$_lc_sshd" || _lc_fail "sshd_config lacks '$_lc_l'"
		done < "$_lc_t/sshd"
		_bp_sshd "$_lc_root" etc/ssh/sshd_config | grep -E '^[a-z]+ (listenaddress|allowusers|permitrootlogin) ' > "$_lc_t/sshd.got"
		_lc_n=$(wc -l < "$_lc_t/sshd.got")
		if [ "$_lc_n" -ne "$(wc -l < "$_lc_t/sshd")" ]; then
			_lc_fail "sshd_config has $_lc_n ListenAddress/AllowUsers/PermitRootLogin lines, system.conf makes $(wc -l < "$_lc_t/sshd")"
		elif grep -q '^match ' "$_lc_t/sshd.got"; then
			_lc_fail "sshd_config: system.conf's ListenAddress, AllowUsers and PermitRootLogin lines are under a Match block: write them before it"
		fi
	else
		_lc_fail "etc/ssh/sshd_config is missing"
	fi

	# (c)
	sc_get "$_lc_recs" user root key > "$_lc_t/keys"
	if [ -s "$_lc_t/keys" ]; then
		_lc_k=$_lc_root/root/.ssh/authorized_keys
		if [ -L "$_lc_root/root/.ssh" ]; then
			_lc_fail "/root/.ssh is a link; system.conf renders a directory"
		elif _lc_plain root/.ssh/authorized_keys; then
		cmp -s "$_lc_t/keys" "$_lc_k" || _lc_fail "root/.ssh/authorized_keys is not [user root]'s keys"
		[ "$(stat -c '%a %u:%g' "$_lc_k" 2> /dev/null)" = '600 0:0' ] || _lc_fail "root/.ssh/authorized_keys is not 0600 0:0"
		[ "$(stat -c '%a %u:%g' "$_lc_root/root/.ssh" 2> /dev/null)" = '700 0:0' ] || _lc_fail "root/.ssh is not 0700 0:0"
		fi
	fi

	# (d)
	for _lc_p in $(sc_names "$_lc_recs" pool); do
		_sec_scrub "$_lc_recs" "$_lc_p" > "$_lc_t/cron"
		[ -s "$_lc_t/cron" ] || continue
		_lc_plain etc/crontabs/root || continue
		# has squeezes every [[:space:]], but crond's blanks are a space and a tab: a CR at the line's end (a file with
		# Windows line endings) would be part of the pool's name. Not in has: sshd, whose file it reads too, drops a CR
		cat "$_lc_root/etc/crontabs/root" 2> /dev/null | tr '\013\014\015' '???' > "$_lc_t/root"
		has "$_lc_t/root" "^$(tr '\t' ' ' < "$_lc_t/cron" | sed 's/[.*]/\\&/g')\$" > /dev/null ||
			_lc_fail "etc/crontabs/root lacks the scrub line of pool $_lc_p"
	done
	_lc_tz=$(_sec_tz "$_lc_recs")
	if _lc_plain etc/localtime && _lc_plain "usr/share/zoneinfo/$_lc_tz"; then
		cmp -s "$_lc_root/etc/localtime" "$_lc_root/usr/share/zoneinfo/$_lc_tz" || _lc_fail "etc/localtime is not zoneinfo/$_lc_tz"
	fi

	# (e)
	if [ "${TW_FETCH_SKIP:-}" != 1 ]; then
		for _lc_m in $(sc_names "$_lc_recs" module); do
			_lc_mrel=usr/share/toweros/modules/$_lc_m/module.conf
			[ -e "$_lc_root/$_lc_mrel" ] || [ -L "$_lc_root/$_lc_mrel" ] || _lc_mrel=etc/toweros/site/modules/$_lc_m/module.conf
			_lc_mc=$_lc_root/$_lc_mrel
			if [ -L "$_lc_mc" ] || { [ -e "$_lc_mc" ] && ! _lc_parent "$_lc_mrel"; }; then
				_lc_fail "module $_lc_m: /$_lc_mrel is a link or sits under one out of the root"
				continue
			elif [ ! -f "$_lc_mc" ]; then
				_lc_fail "module $_lc_m: no module.conf in the root (usr/share/toweros/modules/ or etc/toweros/site/modules/)"
				continue
			fi
			sc_parse "$_lc_mc" > "$_lc_t/mc" 2> /dev/null || _lc_fail "module $_lc_m: its module.conf in the root does not parse"
		done
		# every module's pin, enabled or not, from the root's copies: mod_pins_check, check.sh class 3's own
		mod_pins_check "$_lc_root" "$_lc_root/usr/share/toweros/modules
$_lc_root/etc/toweros/site/modules" > "$_lc_t/pins" 2> "$_lc_t/pins.err"
		case $? in
		0) ;;
		1) while IFS= read -r _lc_l; do _lc_fail "$_lc_l"; done < "$_lc_t/pins" ;;
		*) while IFS= read -r _lc_l; do _lc_fail "${_lc_l#layer: }"; done < "$_lc_t/pins.err"
			[ -s "$_lc_t/pins.err" ] || _lc_fail "the modules' pins could not be listed" ;;
		esac
	fi

	# (f)
	layer_refusals "$_lc_recs" || _lc_bad=1

	# (g)
	for _lc_c in base_paths base_inittab base_sshd base_programs base_owners base_kernel base_lvm; do
		"$_lc_c" "$_lc_root" > "$_lc_t/g" 2>&1 || _lc_bad=1
		while IFS= read -r _lc_l; do _lc_fail "$_lc_l"; done < "$_lc_t/g"
	done
	# a service is linked into a runlevel once: "RUNLEVEL SERVICE OWNER" lines, OWNER - the base
	: > "$_lc_t/svcs"
	_bp_list "${TW_SHARE:-/usr/share/toweros}/runlevels" 2> /dev/null | sed 's/$/ -/' > "$_lc_t/links"
	for _lc_m in $(sc_names "$_lc_recs" module); do
		_lc_md=$_lc_root/usr/share/toweros/modules/$_lc_m
		[ -e "$_lc_md/module.conf" ] || [ -L "$_lc_md/module.conf" ] || _lc_md=$_lc_root/etc/toweros/site/modules/$_lc_m
		# (e) judges a missing or linked module.conf
		[ -f "$_lc_md/module.conf" ] && [ ! -L "$_lc_md/module.conf" ] || continue
		mod_records "$_lc_m" "$_lc_md" 2> /dev/null | sed -n 's/^service //p' > "$_lc_t/one"
		while read -r _lc_c _lc_l; do
			_lc_d=$(awk -v r="$_lc_c" -v s="$_lc_l" '$1 == r && ("" $2) == ("" s) { print $3; exit }' "$_lc_t/links")
			case $_lc_d in
			'') echo "$_lc_c $_lc_l" >> "$_lc_t/svcs"; echo "$_lc_c $_lc_l $_lc_m" >> "$_lc_t/links"; continue ;;
			-) _lc_d='the base' ;;
			*) _lc_d="module $_lc_d" ;;
			esac
			_lc_fail "module $_lc_m: [service $_lc_l]: $_lc_d has $_lc_l in runlevel $_lc_c already: leave the runlevel out"
		done < "$_lc_t/one"
	done
	base_runlevels "$_lc_root" "${TW_SHARE:-/usr/share/toweros}" "$_lc_t/svcs" > "$_lc_t/g" 2>&1 || _lc_bad=1
	while IFS= read -r _lc_l; do _lc_fail "$_lc_l"; done < "$_lc_t/g"
	sc_one "$_lc_recs" kernel - cmdline > "$_lc_t/cmdline"
	base_timers "$_lc_root" "$_lc_t/cmdline" > "$_lc_t/g" 2>&1 || _lc_bad=1
	while IFS= read -r _lc_l; do _lc_fail "production timers: $_lc_l"; done < "$_lc_t/g"

	# (h)
	if _lc_plain usr/share/toweros/state-mounts && [ -f "$_lc_root/usr/share/toweros/state-mounts" ]; then
		while read -r _lc_ds _lc_mp _; do
			case $_lc_ds in "" | \#*) continue ;; esac
			_lc_p=
			_lc_r=$_lc_mp/
			while [ -n "$_lc_r" ]; do
				_lc_c=${_lc_r%%/*} _lc_r=${_lc_r#*/}
				[ -n "$_lc_c" ] || continue
				_lc_p=$_lc_p/$_lc_c
				[ -L "$_lc_root$_lc_p" ] || continue
				_lc_fail "state-mounts: $_lc_ds mounts at $_lc_mp through the link $_lc_p: the mount table would show another path"
				break
			done
		done < "$_lc_root/usr/share/toweros/state-mounts"
		# what read left is a last line without its newline, which none of the file's readers takes
		case $_lc_ds in
		"" | \#*) ;;
		*) _lc_fail "state-mounts: no newline ends the last line, '$_lc_ds $_lc_mp': its dataset would not be mounted" ;;
		esac
	fi

	rm -rf "$_lc_t"
	return "$_lc_bad"
}

# ------------------------------------------------------------------------------------------- the base's policy

# _bp_plain ROOT REL: REL under ROOT is no link and no parent of it leads out of ROOT; else says so, rc 1
_bp_plain() {
	if [ -L "$1/$2" ]; then
		echo "/$2 is a link: the base's policy reads a file there"
		return 1
	fi
	_bp_d=$(readlink -f "$1/${2%/*}" 2> /dev/null) || return 0
	_bp_r=$(readlink -f "$1") || return 0
	case $_bp_d in "$_bp_r" | "$_bp_r"/*) return 0 ;; esac
	echo "/$2 is outside the root (a parent directory is a link)"
	return 1
}

# the five modprobe.d dirs kmod 34 reads, in the order the base checks them (the watchdog pass reads them in kmod's)
_bp_mpd='etc/modprobe.d run/modprobe.d lib/modprobe.d usr/lib/modprobe.d usr/local/lib/modprobe.d'

# _bp_modprobe ROOT REL OUT: the modprobe.d dir REL (one of the five, its own path already _bp_plain) as kmod 34 reads
# it, into OUT: the lines of every file under it, any depth, through modprobe_lines' program (modules.sh); an absent
# REL leaves OUT empty. One miss line per path it cannot vouch for, on stdout, and rc 1 (the header's list)
_bp_modprobe() {
	: > "$3" || { echo "cannot write a scratch file for /$2"; return 1; }
	[ -e "$1/$2" ] || [ -L "$1/$2" ] || return 0
	[ -d "$1/$2" ] || { echo "/$2 is not a directory: kmod reads it as a file"; return 1; }
	_bm_nr="/$2 cannot be read (find or awk failed): nothing in it is ruled out"
	_bm_x=$(find "$1/$2" ! -type f ! -type d 2> /dev/null) || { echo "$_bm_nr"; return 1; }
	if [ -n "$_bm_x" ]; then
		printf '%s\n' "$_bm_x" | while IFS= read -r _bm_f; do
			if [ -L "$_bm_f" ]; then
				echo "/$2/${_bm_f#"$1/$2"/} is a link: the base's policy reads a file there"
			else
				echo "/$2/${_bm_f#"$1/$2"/} is neither a file nor a directory: kmod reads it"
			fi
		done
		return 1
	fi
	# shellcheck disable=SC2154 # _mod_kmod_awk is modules.sh's
	find "$1/$2" -type f -exec awk "$_mod_kmod_awk" {} + > "$3" 2> /dev/null || { echo "$_bm_nr"; return 1; }
}

# _bp_applies NAME: the lines of stdin (modprobe_lines') that kmod 34 applies when `modprobe NAME` loads NAME by its
# name, as they are: options and blacklist of NAME, and every install, remove, softdep and alias whose name, a
# pattern, matches NAME (kmod's fnmatch: * ? [ ], [! ]; a shell case pattern is the same)
# shellcheck disable=SC2254 # the name is a pattern
_bp_applies() {
	while read -r _ba_c _ba_n _ba_r; do
		case $_ba_c in
		options | blacklist) [ "$_ba_n" = "$1" ] ;;
		install | remove | softdep | alias) case $1 in $_ba_n) true ;; *) false ;; esac ;;
		*) false ;;
		esac && printf '%s\n' "$_ba_c $_ba_n${_ba_r:+ $_ba_r}"
	done
}

base_paths() (
	r=$1 bad=0
	[ "$(readlink "$r/init")" = /sbin/init ] || { echo "/init is not a symlink to /sbin/init"; bad=1; }
	[ "$(readlink "$r/sbin/init")" = /bin/busybox ] || { echo "/sbin/init is not busybox"; bad=1; }
	for p in etc/hostid sbin/hotplug etc/libvirt/qemu/networks usr/share/zfs/zfs-tests; do
		[ ! -e "$r/$p" ] && [ ! -L "$r/$p" ] || { echo "/$p is present"; bad=1; }
	done
	d=$(find "$r" \( -path '*/man/*' -o -path '*/share/doc/*' \) -print 2> /dev/null | head -n 1)
	[ -z "$d" ] || { echo "documentation is in the root: ${d#"$r"}"; bad=1; }
	return $bad
)

base_inittab() (
	it=$1/etc/inittab
	_bp_plain "$1" etc/inittab || return 1
	bad=0
	grep -qx '::once:/sbin/openrc default' "$it" 2> /dev/null || { echo "inittab has no ::once:/sbin/openrc default"; bad=1; }
	[ "$(grep -v '^[[:space:]]*#' "$it" 2> /dev/null | grep -m 1 '::shutdown:')" = '::shutdown:/usr/local/sbin/toweros-deadline' ] ||
		{ echo "toweros-deadline is not the first ::shutdown: action"; bad=1; }
	! grep -v '^[[:space:]]*#' "$it" 2> /dev/null | grep -Eq '^[^:]*::(wait|reboot):' ||
		{ echo "inittab has a ::wait: or ::reboot: line"; bad=1; }
	return $bad
)

# _bp_sshd ROOT REL [SECTION DEPTH]: ROOT's sshd config REL as sshd (OpenSSH 10.3, measured with sshd -G) reads it, one
# line per keyword line on stdout: "global|match KEYWORD VALUE", global before the first Match line and match from it to
# the file's end, KEYWORD in lower case (kbdinteractiveauthentication for its two other names), VALUE without its
# quotes, its = and its comment, blanks squeezed. An Include is read in its place, a relative path under /etc/ssh, a
# Match in it ending with it. "! MESSAGE" for one it cannot vouch for: a link (_bp_plain); a path in quotes; a file
# that ROOT lacks, but under /etc, where only the image puts one; more than 16 deep (sshd's limit; rc 1)
_bp_sshd() (
	r=$1 s=${3:-global} d=${4:-0}
	[ "$d" -le 16 ] || { echo "! sshd_config: Includes nested more than 16 deep"; return 1; }
	m=$(_bp_plain "$r" "$2") || { echo "! $m"; return 0; }
	awk '{
		gsub(/[\r\f\t]/, " "); sub(/^ +/, "")
		if (!match($0, /^"?[A-Za-z0-9]+"?/)) next
		k = tolower(substr($0, 1, RLENGTH)); v = substr($0, RLENGTH + 1)
		gsub(/"/, "", k); sub(/^ *=? */, "", v); sub(/ #.*/, "", v)
		if (k != "include") gsub(/["\047]/, "", v)
		gsub(/  +/, " ", v); sub(/ $/, "", v)
		if (k == "challengeresponseauthentication" || k == "skeyauthentication") k = "kbdinteractiveauthentication"
		print k, v
	}' "$r/$2" 2> /dev/null | while read -r k v; do
		case $k in
		match) s=match; continue ;;
		include) ;;
		*) printf '%s\n' "$s $k $v"; continue ;;
		esac
		case $v in *[\"\'\\]*) echo "! sshd_config: Include $v: write the path without quotes or a backslash"; continue ;; esac
		set -f # split here, and expanded under ROOT below
		# shellcheck disable=SC2086
		set -- $v
		set +f
		for p; do
			case $p in /*) ;; *) p=/etc/ssh/$p ;; esac
			n=0
			for f in "$r"$p; do
				[ -e "$f" ] || [ -L "$f" ] || continue
				n=1
				_bp_sshd "$r" "${f#"$r/"}" "$s" $((d + 1)) || exit 1
			done
			[ "$n" = 1 ] || case $p in
			*/../*) false ;;
			/etc/*) ;;
			*) false ;;
			esac || echo "! sshd_config: Include $p: no such file in the image, so nothing says what it sets"
		done
	done
)

base_sshd() (
	_bp_plain "$1" etc/ssh/sshd_config || return 1
	r=$(has "$1/etc/ssh/sshd_config" '^PasswordAuthentication no$' '^KbdInteractiveAuthentication no$' \
		'^AllowTcpForwarding local$' '^Subsystem sftp internal-sftp$' '^AuthorizedKeysFile \.ssh/authorized_keys$' \
		'^X11Forwarding no$') || { echo "sshd_config lacks: $r"; return 1; }
	# the lines are there: is each the one sshd takes
	_bp_sshd "$1" etc/ssh/sshd_config | awk '
	BEGIN {
		n = split("PasswordAuthentication no|KbdInteractiveAuthentication no|AllowTcpForwarding local|" \
			"X11Forwarding no|AuthorizedKeysFile .ssh/authorized_keys|Subsystem sftp internal-sftp", want, "|")
		for (i = 1; i <= n; i++) { split(want[i], w, " "); key[i] = tolower(w[1]); name[key[i]] = w[1] }
	}
	$1 == "!" { print substr($0, 3); bad = 1; next }
	!($2 in name) || ($2 == "subsystem" && $3 != "sftp") { next }
	{
		v = substr($0, length($1 " " $2 " ") + 1)
		if ($2 == "subsystem") v = $3 " " $4
		else if ($2 != "authorizedkeysfile") v = tolower(v)
		v = name[$2] " " v
	}
	$1 == "global" { if (!($2 in got)) got[$2] = v; next }
	($2 == "passwordauthentication" || $2 == "kbdinteractiveauthentication") && v !~ / no$/ {
		print "sshd_config: a Match block sets \047" v "\047: no password login, for anyone"; bad = 1
	}
	END {
		for (i = 1; i <= n; i++) {
			g = got[key[i]]
			if (g == want[i] || g == "AllowTcpForwarding no") continue
			if (g == "") print "sshd_config: \047" want[i] "\047 is under a Match block: sshd takes it for that block alone"
			else print "sshd_config: \047" g "\047 is the one sshd takes (the first before any Match), not \047" want[i] "\047"
			bad = 1
		}
		exit bad + 0
	}'
)

base_programs() (
	bad=0
	for p in usr/local/sbin/prep-xml.sh usr/local/bin/tower-health usr/local/sbin/tower-update usr/local/sbin/tower-init \
		usr/local/sbin/tower-config usr/libexec/toweros/layer-build; do
		_bp_plain "$1" "$p" || { bad=1; continue; }
		[ -f "$1/$p" ] && [ -x "$1/$p" ] || { echo "/$p is missing or not executable"; bad=1; }
	done
	return $bad
)

base_owners() (
	r=$1 bad=0
	for p in var/lib/chrony etc/passwd etc/group etc/shadow usr/lib/qemu/qemu-bridge-helper var/lib/swtpm-localca; do
		_bp_plain "$r" "$p" || bad=1
	done
	[ "$bad" = 0 ] || return 1
	w=$(awk -F: '$1 == "chrony" { print $3; exit }' "$r/etc/passwd")
	w=$w:$(awk -F: '$1 == "chrony" { print $3; exit }' "$r/etc/group")
	case $w in
	:* | *:) echo "/etc/passwd or /etc/group has no chrony, which chronyd runs as"; bad=1 ;;
	*) [ "$(stat -c %u:%g "$r/var/lib/chrony" 2> /dev/null)" = "$w" ] ||
		{ echo "/var/lib/chrony is not $w, chrony's in /etc/passwd and /etc/group"; bad=1; } ;;
	esac
	[ "$(stat -c %u:%g "$r/etc/shadow" 2> /dev/null)" = 0:42 ] || { echo "/etc/shadow is not 0:42"; bad=1; }
	[ "$(stat -c %u:%g:%a "$r/usr/lib/qemu/qemu-bridge-helper" 2> /dev/null)" = 0:36:4710 ] ||
		{ echo "qemu-bridge-helper is not 0:36 4710"; bad=1; }
	[ "$(stat -c %u:%g:%a "$r/var/lib/swtpm-localca" 2> /dev/null)" = 36:34:750 ] ||
		{ echo "/var/lib/swtpm-localca is not 36:34 750"; bad=1; }
	grep -q '^root:\*::' "$r/etc/shadow" 2> /dev/null || { echo "root is not locked as root:*:: (fields 2 and 3)"; bad=1; }
	return $bad
)

# _bp_list FILE: config/runlevels' and order.expect's lines, comments and blanks dropped, blanks squeezed (cfg_list's)
_bp_list() { sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]][[:space:]]*/ /g' "$1" | grep -v '^$'; }

base_runlevels() (
	r=$1 l=$2 svcs=$3 bad=0
	[ -f "$l/runlevels" ] || return 0
	t=$(mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/base-runlevels.XXXXXX") || { echo "cannot make a scratch dir"; return 1; }
	trap 'rm -rf "$t"' EXIT
	for f in runlevels order.expect; do
		_bp_plain "$r" "usr/share/toweros/$f" || { bad=1; continue; }
		cmp -s "$l/$f" "$r/usr/share/toweros/$f" 2> /dev/null ||
			{ echo "/usr/share/toweros/$f is not the base's (config/$f)"; bad=1; }
	done
	_bp_plain "$r" etc/runlevels/default || return 1
	{ _bp_list "$l/runlevels"; cat "$svcs"; } | LC_ALL=C sort > "$t/want"
	(cd "$r/etc/runlevels" 2> /dev/null && for x in */*; do
		[ -L "$x" ] || continue
		[ "$(readlink "$x")" = "/etc/init.d/${x#*/}" ] || echo "BADLINK $x"
		echo "${x%%/*} ${x#*/}"
	done) | LC_ALL=C sort > "$t/got"
	cmp -s "$t/want" "$t/got" || {
		echo "etc/runlevels differs from config/runlevels + the layer's services: $(diff "$t/want" "$t/got" | grep '^[-+][^-+]' | tr '\n' ' ')"
		bad=1
	}
	# a clean environment: init scripts are sourced to read depend(), and a stray TW_LIB/RC_* would change them
	rcd() { # rcd RUNLEVEL|'' ARGS…
		_rl=$1
		shift
		env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin ${_rl:+RC_RUNLEVEL=$_rl} chroot "$r" /usr/libexec/rc/bin/rc-depend "$@"
	}
	had=0
	[ ! -e "$r/run/openrc" ] && [ ! -L "$r/run/openrc" ] || had=1
	if rcd '' -u > "$t/rcu" 2>&1; then
		: > "$t/order"
		for rl in sysinit boot default shutdown; do
			s=$(awk -v l="$rl" '$1 == l { print $2 }' "$t/got")
			[ -n "$s" ] || continue
			# shellcheck disable=SC2086
			o=$(rcd "$rl" -a -s -t ineed,iuse,iwant,iafter $s 2> /dev/null) || { echo "rc-depend failed for $rl"; bad=1; }
			i=0
			for x in $o; do
				i=$((i + 1))
				echo "$x $rl $i" >> "$t/order"
			done
		done
		# order.expect: "<runlevel> <A> <B>" = in that runlevel's rc-depend order, A comes before B
		if [ -f "$l/order.expect" ]; then
			_bp_list "$l/order.expect" | while read -r rl a b; do
				pa=$(awk -v s="$a" -v l="$rl" '$1 == s && $2 == l { print $3; exit }' "$t/order")
				pb=$(awk -v s="$b" -v l="$rl" '$1 == s && $2 == l { print $3; exit }' "$t/order")
				if [ -z "$pa" ] || [ -z "$pb" ]; then
					echo "$rl:$a<$b(not both in $rl)"
				elif [ "$pa" -ge "$pb" ]; then
					echo "$rl:$a<$b"
				fi
			done > "$t/order.bad"
			[ ! -s "$t/order.bad" ] || { echo "start order violates config/order.expect: $(tr '\n' ' ' < "$t/order.bad")"; bad=1; }
		else
			echo "no config/order.expect"
			bad=1
		fi
	else
		echo "rc-depend -u failed in the unpacked root: $(tail -n 3 "$t/rcu" | tr '\n' ' ')"
		bad=1
	fi
	[ "$had" = 1 ] || rm -rf "${r:?}/run/openrc"
	return $bad
)

base_kernel() (
	r=$1 bad=0
	for p in etc/modprobe.d/toweros.conf etc/modprobe.d/kvm.conf etc/sysctl.d/90-toweros.conf etc/network/interfaces \
		etc/modules $_bp_mpd \
		etc/sysctl.d lib/sysctl.d usr/lib/sysctl.d etc/sysctl.conf; do
		_bp_plain "$r" "$p" || bad=1
	done
	[ "$bad" = 0 ] || return 1
	m=$(has -k "$r/etc/modprobe.d/toweros.conf" '^softdep xhci_pci pre: vfio-pci$' '^install br_netfilter /bin/false$' \
		'^options softdog nowayout=1 soft_panic=1$' '^blacklist iTCO_wdt$' '^options tiny_power_button power_signal=12$') ||
		{ echo "modprobe.d/toweros.conf lacks: $m"; bad=1; }
	# no line that applies to efi_pstore in a modprobe.d dir kmod 34 reads: toweros-early alone sets its options (R206;
	# up to linux 6.18.68 one at the load loses the panics' records), and an install, remove, softdep or alias changes
	# how its `modprobe efi_pstore` loads it (a blacklist does not apply to a load by name)
	t=$(mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/base-kernel.XXXXXX") || { echo "cannot make a scratch dir"; return 1; }
	trap 'rm -rf "$t"' EXIT
	for p in $_bp_mpd; do
		_bp_modprobe "$r" "$p" "$t/m" || { bad=1; continue; }
		o=$(_bp_applies efi_pstore < "$t/m" | grep -v '^blacklist ' | head -n 1)
		[ -z "$o" ] || {
			echo "modprobe.d has an efi_pstore line (/$p: '$o'): toweros-early alone sets how it loads"
			bad=1
		}
	done
	m=$(has -k "$r/etc/modprobe.d/kvm.conf" '^options kvm .*ignore_msrs=1' '^options kvm .*halt_poll_ns=0' '^options kvm_intel nested=1$') ||
		{ echo "modprobe.d/kvm.conf lacks: $m"; bad=1; }
	m=$(has "$r/etc/sysctl.d/90-toweros.conf" '^net\.ipv6\.conf\.all\.disable_ipv6 ?= ?1$' '^net\.ipv6\.conf\.default\.disable_ipv6 ?= ?1$' \
		'^kernel\.dmesg_restrict ?= ?1$' '^kernel\.kptr_restrict ?= ?2$' '^user\.max_user_namespaces ?= ?0$') ||
		{ echo "sysctl.d/90-toweros.conf lacks: $m"; bad=1; }
	# the panic policy (config/cmdline, design §3.15's sysctl row) as the sysctl service leaves it: OpenRC applies /lib
	# and /usr/lib/sysctl.d (unless /etc/sysctl.d has the same name), then /etc/sysctl.d, then /etc/sysctl.conf, each
	# after the cmdline; Alpine's 00-alpine.conf sets kernel.panic = 120 (seen in a booted image). The last value set
	# wins. A link among them is a miss (it would be read from outside the root), and is not read.
	files() {
		for _f in "$r"/lib/sysctl.d/*.conf "$r"/usr/lib/sysctl.d/*.conf; do
			[ -f "$_f" ] && [ ! -f "$r/etc/sysctl.d/${_f##*/}" ] && echo "$_f"
		done
		for _f in "$r"/etc/sysctl.d/*.conf "$r/etc/sysctl.conf"; do [ -f "$_f" ] && echo "$_f"; done
	}
	while IFS= read -r f; do
		[ ! -L "$f" ] || { echo "${f#"$r"} is a link: the base's policy reads a file there"; bad=1; }
	done << EOF
$(files)
EOF
	eff() { # KEY: the value the last applied file sets for KEY (dots), empty if none sets it
		files | while IFS= read -r _f; do [ -L "$_f" ] || cat "$_f"; echo; done |
			awk -F= -v k="$1" '{ sub(/#.*/, ""); key = $1; gsub(/[ \t]/, "", key); gsub(/\//, ".", key)
				if (key == k && NF >= 2) { v = substr($0, index($0, "=") + 1); gsub(/^[ \t]+|[ \t]+$/, "", v); last = v } }
				END { print last }'
	}
	for kv in kernel.panic=10 kernel.panic_on_oops=0 kernel.softlockup_panic=0 kernel.hardlockup_panic=0 kernel.watchdog_thresh=30; do
		v=$(eff "${kv%%=*}")
		if [ "${kv%%=*}" = kernel.panic ]; then
			[ "$v" = "${kv#*=}" ] || { echo "sysctl ${kv%%=*} ends as '${v:-unset}', not ${kv#*=} (sysctl.d after the cmdline)"; bad=1; }
		else
			[ -z "$v" ] || [ "$v" = "${kv#*=}" ] || { echo "sysctl ${kv%%=*} ends as '$v', not ${kv#*=}"; bad=1; }
		fi
	done
	m=$(has "$r/etc/network/interfaces" '^auto lo$' '^iface lo inet loopback$') || { echo "network/interfaces lacks: $m"; bad=1; }
	m=$(has "$r/etc/modules" '^tun$' '^vhost_net$' '^button$' '^evdev$' '^tiny_power_button$') || { echo "/etc/modules lacks: $m"; bad=1; }
	return $bad
)

base_lvm() (
	r=$1 bad=0 own='devices { global_filter = [ "r|^/dev/zd|", "r|^/dev/zvol/|" ] }'
	[ -n "$(find "$r/sbin" "$r/usr/sbin" "$r/bin" "$r/usr/bin" -name lvm 2> /dev/null)" ] || return 0
	set -- "$r"/etc/lvm/*.conf
	[ -e "$r/etc/lvm/lvm.conf" ] || set -- "$r/etc/lvm/lvm.conf"
	for f; do
		p=etc/lvm/${f##*/} n=0
		_bp_plain "$r" "$p" || { bad=1; continue; }
		[ "$p" != etc/lvm/lvm.conf ] || n=1
		[ -f "$f" ] && [ "$(grep -v '^[[:space:]]*#' "$f" | grep -c global_filter)" = "$n" ] &&
			{ [ "$n" = 0 ] || [ "$(grep -v '^[[:space:]]*\(#\|$\)' "$f" | head -n 1)" = "$own" ]; } && continue
		echo "/$p: LVM would activate the volume groups inside the VMs' disks: lvm.conf's first line stays the base's," \
			"$own, and nothing else sets global_filter (a site's own patterns go in devices/filter, best in /etc/lvm/lvmlocal.conf)"
		bad=1
	done
	return $bad
)

_lr_fail() { echo "check: FAIL layer: $*"; _lr_bad=1; }

layer_refusals() {
	_lr_recs=$1 _lr_bad=0
	if [ "$(sc_one "$_lr_recs" host - ip4)" = dhcp ]; then
		_lr_fail "ip4 = dhcp is not in this release: give a static address with its prefix"
	else
		[ -n "$(sc_one "$_lr_recs" host - gw4)" ] || _lr_fail "[host] gw4: required in this release: bless's arping needs the gateway"
		if [ "$(host_iface "$_lr_recs" 2> /dev/null)" != br0 ] || [ "$(sc_one "$_lr_recs" bridge br0 ports)" != lan0 ]; then
			_lr_fail "bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0"
		elif ! sc_has "$_lr_recs" nic lan0; then
			_lr_fail "bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0, and declare [nic lan0]"
		fi
	fi
	# a here-document, not $(…) in a for list: a name is never glob-expanded (the records may be unvalidated)
	while IFS= read -r _lr_u; do
		[ -z "$_lr_u" ] || [ "$_lr_u" = root ] ||
			_lr_fail "[user $_lr_u]: users other than root are not in this release"
	done <<EOT
$(sc_names "$_lr_recs" user)
EOT
	for _lr_p in nvme hdd; do
		[ -z "$(sc_one "$_lr_recs" pool "$_lr_p" import)" ] ||
			_lr_fail "[pool $_lr_p] import: the base imports nvme and hdd at every boot: leave it out"
	done
	[ -z "$(sc_one "$_lr_recs" passthrough - bdfs)" ] || [ -n "$(sc_one "$_lr_recs" passthrough - ids)" ] ||
		_lr_fail "[passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it"
	# the words no entry's options carry: lib.sh's opt_refused, gen_install's rule (a word is never glob-expanded)
	_lr_c=$(sc_one "$_lr_recs" kernel - cmdline) _lr_o=$-
	set -f
	for _lr_w in $_lr_c; do
		_lr_m=$(opt_refused "$_lr_w") && _lr_fail "[kernel] cmdline: $_lr_m"
	done
	case $_lr_o in *f*) ;; *) set +f ;; esac
	# the replicas that tower-vm-backup refuses every night: DST exists, with no snapshot of SRC's
	while IFS= read -r _lr_w; do
		[ -z "$_lr_w" ] || _lr_fail "[module vm-backup] replica $_lr_w"
	done <<EOT
$(sc_get "$_lr_recs" module vm-backup replica | awk '
	{ i = index($0, " -> "); s = substr($0, 1, i - 1); d = substr($0, i + 4); r = "\047" $0 "\047: " }
	s == d { print r "a dataset cannot be its own replica"; next }
	!(d in of) { of[d] = s; next }
	of[d] != s { print r d " is the replica of " of[d] " already, and takes no other source\047s: give each its own" }')
EOT
	return "$_lr_bad"
}

layer_notes() {
	sc_names "$1" pool | while read -r _ln_p; do
		case $_ln_p in nvme | hdd) continue ;; esac
		[ -n "$(sc_one "$1" pool "$_ln_p" import)" ] ||
			echo "layer: NOTE: [pool $_ln_p] has no import: the base does not import it. Write import = yes if it should, or import = no if a module or a guest of yours uses it" >&2
	done
	[ -n "$(sc_get "$1" user root key)" ] ||
		echo "layer: NOTE: [user root] has no key: root logs in on the console only" >&2
	sc_get "$1" module vm-backup replica | awk '
	{ i = index($0, " -> "); s = substr($0, 1, i - 1); d = substr($0, i + 4); r = "layer: NOTE: [module vm-backup] " }
	seen[$0]++ { print r "replica \047" $0 "\047 is given twice: once is enough"; next }
	index(d, s "/") == 1 { print r d " is under its source " s ": it is lost with it (and a zvol takes none)" }
	++n[s] == 2 {
		print r s " has more than one replica: tower-health reports a source once, so the last one\047s ok hides" \
			" another\047s failure"
	}' >&2
	return 0
}

base_timers() (
	R=$1 CMDF=$2 nf=0
	set +f
	miss() { echo "$*"; nf=$((nf + 1)); }
	for p in usr/libexec/toweros/backstop usr/libexec/toweros/bless etc/conf.d/watchdog etc/conf.d/libvirt-guests \
		$_bp_mpd; do
		_bp_plain "$R" "$p" || nf=1
	done
	[ "$nf" = 0 ] || return 1
	W=$(mktemp -d "${TW_TMP_ROOT:-${TMPDIR:-/tmp}}/base-timers.XXXXXX") || { echo "cannot make a scratch dir"; return 1; }
	trap 'rm -rf "$W"' EXIT
	mkdir -p "$W/proc"
	cp "$CMDF" "$W/proc/cmdline" || { echo "cannot read $CMDF"; return 1; }

	# const FILE NAME=VALUE…: each assignment is a line of FILE, exactly once, and nothing else in FILE assigns NAME
	# again: no later `NAME=…`, `export NAME=…`, `: ${NAME:=…}`, `read … NAME`, `eval`/`readonly` naming it, guarded
	# or not (R175: no word of the cmdline shortens a timer). Comment lines are skipped.
	const() {
		_f=$1
		shift
		[ -f "$R/$_f" ] || { miss "/$_f is missing"; return; }
		for _a; do
			_n=${_a%%=*}
			[ "$(grep -cx "$_a" "$R/$_f")" = 1 ] || { miss "/$_f does not set $_a (exactly once)"; continue; }
			# every other line that names NAME where it could set it
			awk -v n="$_n" -v a="$_a" '
				{ t = $0; sub(/^[ \t]+/, "", t) }
				t ~ /^#/ { next }
				t != a && (t ~ ("(^|[^A-Za-z0-9_$])" n "=") || t ~ ("[$][{]" n ":?[=?]") ||
					t ~ ("^(read|eval|readonly|export|local|typeset|declare|unset)[ \t].*(^|[^A-Za-z0-9_$])" n "([^A-Za-z0-9_]|$)")) {
					print t
				}' "$R/$_f" > "$W/assign"
			while IFS= read -r _l; do
				miss "/$_f assigns $_n again: '$_l'"
			done < "$W/assign"
		done
	}
	const usr/libexec/toweros/backstop EARLY_GUARD_S=300 BACKSTOP_S=720
	const usr/libexec/toweros/bless BLESS_AT_S=540 BLESS_DEADLINE_S=600 BLESS_STREAK=6 POLL_S=10

	# with PROC: a clean environment whose /proc/cmdline is PROC's (the conf.d files source nothing, R175)
	with() {
		_p=$1
		shift
		env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin TW_PROC="$_p" TW_RUN="$W/run" TW_KMSG=/dev/null sh -c "$@"
	}
	v=$(with "$W/proc" '. "$1" && printf "%s\n" "$WATCHDOG_OPTS"' sh "$R/etc/conf.d/watchdog" 2> /dev/null)
	[ "$v" = '-T 360' ] || miss "conf.d/watchdog gives '$v' on a production cmdline, not '-T 360'"
	v=$(with "$W/proc" '. "$1" && printf "%s|%s\n" "$LIBVIRT_SHUTDOWN" "$LIBVIRT_MAXWAIT"' sh "$R/etc/conf.d/libvirt-guests" 2> /dev/null)
	[ "$v" = 'shutdown|180' ] || miss "conf.d/libvirt-guests gives '$v' on a production cmdline, not 'shutdown|180'"
	# and set once, never again: a second assignment keyed on a word of the cmdline gives the right value above and
	# shortens the timer on a boot that carries the word (a site's rootfs/ may lay its own conf.d file). After the
	# sourced checks, so that their line comes first.
	const etc/conf.d/watchdog 'WATCHDOG_OPTS="-T 360"'
	const etc/conf.d/libvirt-guests 'LIBVIRT_MAXWAIT="180"'

	# OpenRC sources conf.d/NAME.RUNLEVEL in place of conf.d/NAME when it is there (openrc-run.sh; watchdog starts in
	# sysinit, libvirt-guests stops in shutdown), and a NAME.X service reads conf.d/NAME too: the base needs no variant
	for _f in "$R"/etc/conf.d/watchdog.* "$R"/etc/conf.d/libvirt-guests.*; do
		[ -e "$_f" ] || [ -L "$_f" ] || continue
		miss "/etc/conf.d/${_f##*/} is present: OpenRC reads a conf.d/NAME.RUNLEVEL in place of conf.d/NAME (the base needs none)"
	done

	# the armed watchdog (R124): the lines kmod 34 applies to softdog and to iTCO_wdt, from what it reads of the
	# modprobe.d dirs (the header's): each dir's structural misses (_bp_modprobe; its superset read goes unused), then
	# its top-level *.conf files, a name taken from the first dir that has it as a file, in kmod's order (no order of
	# the files is needed: one softdog line, a blacklist)
	# the same five dirs as _bp_mpd, in kmod's order
	_seen=/
	set --
	for _d in etc/modprobe.d run/modprobe.d usr/local/lib/modprobe.d usr/lib/modprobe.d lib/modprobe.d; do
		_bp_modprobe "$R" "$_d" "$W/one" || { nf=$((nf + 1)); continue; }
		for _f in "$R/$_d"/*.conf; do
			[ -f "$_f" ] || continue
			case $_seen in *"/${_f##*/}/"*) continue ;; esac
			_seen="$_seen${_f##*/}/"
			set -- "$@" "$_f"
		done
	done
	: > "$W/modprobe"
	[ $# -eq 0 ] || modprobe_lines "$@" > "$W/modprobe" 2> /dev/null ||
		miss "modprobe.d cannot be read (awk failed): nothing in it is ruled out"
	o=$(_bp_applies softdog < "$W/modprobe")
	# shellcheck disable=SC2086,SC2116 # the lines on one
	[ "$o" = 'options softdog nowayout=1 soft_panic=1' ] ||
		miss "modprobe.d softdog options are '$(echo $o)', not exactly 'options softdog nowayout=1 soft_panic=1'"
	_bp_applies iTCO_wdt < "$W/modprobe" > "$W/itco"
	grep -qx 'blacklist iTCO_wdt' "$W/itco" || miss "modprobe.d has no 'blacklist iTCO_wdt' (a locked TCO never resets, R124)"
	o=$(grep '^options ' "$W/itco")
	# shellcheck disable=SC2086,SC2116
	[ -z "$o" ] || miss "modprobe.d sets an iTCO_wdt option ('$(echo $o)'): the TCO is not used (R124)"
	[ "$nf" = 0 ]
)
