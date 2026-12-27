# shellcheck shell=sh
# /usr/lib/toweros/switch.sh: the live switch (R177): what a new generation's layer does to a running host, or why it
# takes a reboot. design.md §3.12d is the one full description: every plan line, refusal, write, effect and line, in
# tower-config switch's order (§3.12c). Sourced after lib.sh, gen.sh and site.sh (the caller sources them):
#   . /usr/lib/toweros/lib.sh && . /usr/lib/toweros/gen.sh && . /usr/lib/toweros/site.sh && . /usr/lib/toweros/switch.sh
# It sources, from beside lib.sh (TW_LIB's dir), layer.sh (a path record's formatter and parser: layer_rec, layer_recs)
# and its part switch-timer.sh (the pending switch and its timer: sw_next_boot, sw_pending, sw_arm, sw_drop, sw_confirm,
# sw_timer, whose header is theirs). busybox ash. Each public function here runs in a subshell and sets nothing in the
# caller. Its commands are PATH's, and site.sh's parser TW_SYSCONF_AWK (tests/switch.test.sh points it at the repo's).
# A path P is relative, as a manifest's record holds it (it may hold blanks); a state path is the state dataset's.
#
# _SW_NEVER
#   The services a switch never restarts live, by their OpenRC names: libvirtd, libvirt-guests (its stop shuts down
#   every VM) and virtlogd; the boot machinery (toweros-early, toweros-bless, watchdog, zfs-import, zfs-import-hdd,
#   tower-state); networking; the early services that must not move (devfs, sysfs, cgroups, udev, udev-trigger,
#   udev-settle, hwclock, modules, sysctl, hostname, killprocs, mount-ro); and the mounts the boot starts as
#   dependencies (root, fsck, localmount, procfs, bootmisc): networking needs localmount, so its restart would stop
#   networking, and sshd with it.
#   sshd is reloaded, never restarted.
#
# sw_classify RUNMAN NEWMAN LIVE STAGE   switching LIVE (the live root; RUNMAN its layer manifest) to NEWMAN's
#                         generation (STAGE its layer, unpacked): rc 0 the plan on stdout, one line each; 2 the change
#                         takes a reboot, a "switch: WHY" line each on stderr, nothing on stdout; 1 a file it cannot
#                         read, a system.conf that does not parse, or usage. Writes nothing.
# sw_verify MANIFEST [ROOT]   ROOT (default TW_ROOT) against MANIFEST's path records, state paths skipped: rc 0 it
#                         holds them; 1 a "switch: /P differs from the layer manifest" line each on stdout; 2 usage, or
#                         MANIFEST or the state mounts cannot be read.
# sw_writable PLAN LIVE   rc 0 sw_apply can make every write of PLAN; 1 not, a "switch: cannot write /P: WHY" line
#                         each on stderr; 2 it could not check. Reads only.
# sw_hand_edits PLAN RUNMAN BASEZST LIVE   the paths PLAN writes that were edited by hand, "/P" each on stdout: rc 0
#                         none; 1 some; 2 it could not check (BASEZST the base's rootfs.cpio.zst).
# sw_apply PLAN STAGE NEWMAN LIVE   writes PLAN's paths into LIVE, then its layer manifest: rc 0 written; 1 failed at
#                         the first failure ("switch: cannot write /P"), nothing written after it; 2 refused, nothing
#                         written.
# sw_effects PLAN LIVE [DIR SECS]   runs PLAN's actions, a line each on stdout, the pending switch's deadline in DIR
#                         re-armed SECS ahead before each: rc 0 each ok or left alone; 1 one failed; 3 a dataset one
#                         failed; 4 one of sshd's, and no dataset one; 2 usage, or PLAN cannot be read.
#
# Knobs: TW_ROOT (empty: /) the live root, sw_verify's default; TW_SCRATCH (/var/tmp/toweros, sw_hand_edits' base
# copies); TW_LIB (/usr/lib/toweros/lib.sh), whose dir holds layer.sh and switch-timer.sh; lib.sh's TW_RUN (tw_flag,
# the effects' OpenRC svcdir), TW_PROC (tw_zfs_mounted, tw_flag, self/mounts), TW_KMSG (tw_log) and TW_TAG (switch);
# switch-timer.sh's.

# beside lib.sh: layer.sh, the records; switch-timer.sh, the pending switch and its timer
_sw_lib=${TW_LIB:-/usr/lib/toweros/lib.sh}
# shellcheck source=SCRIPTDIR/layer.sh
. "${_sw_lib%/*}/layer.sh"
# shellcheck source=SCRIPTDIR/switch-timer.sh
. "${_sw_lib%/*}/switch-timer.sh"

# the list is site.sh's SC_NEVER_LIVE, which modules.sh reads too
_SW_NEVER=$SC_NEVER_LIVE

# _sw_has_path MANIFEST REL: MANIFEST has a path record of REL (layer_recs's)
_sw_has_path() { [ -n "$(layer_recs "$1" "$2")" ]; }

# _sw_new STAGE LIVE NEWMAN REL: the new generation's REL, a file, printed: STAGE's; else, when NEWMAN has no path
# record of REL (the layer leaves the base's in place), LIVE's. rc 1, "switch: cannot read FILE" on stderr, when it
# is no file.
_sw_new() {
	if [ -f "$1/$4" ] || _sw_has_path "$3" "$4"; then
		_sw_file "$1/$4"
	else
		_sw_file "$2/$4"
	fi
}
# _sw_file FILE: FILE, printed, when it is a readable file; else "switch: cannot read FILE" on stderr and rc 1
_sw_file() {
	if [ -f "$1" ] && [ -r "$1" ]; then echo "$1"; else echo "switch: cannot read $1" >&2; return 1; fi
}

# _sw_modules SYSCONF: the [module NAME] names of SYSCONF, in file order. rc 1 when it does not parse (sc_parse's line).
_sw_modules() (
	r=$(sc_parse "$1") || exit 1
	printf '%s\n' "$r" | sc_names - module
)

# _sw_keys FILE: the keys FILE sets, one a line, as sysctl -p reads them: a line's first word, up to a blank or =, its
# leading blanks and a leading - dropped; blank lines and # or ; comments skipped. rc 1, "switch: cannot read FILE" on
# stderr, when it cannot be read (a read error midway too)
_sw_keys() {
	_sw_file "$1" > /dev/null || return 1
	SW_F=$1 LC_ALL=C awk 'BEGIN {
		while ((r = (getline l < ENVIRON["SW_F"])) > 0) {
			sub(/^[ \t]+/, "", l)
			if (l == "" || l ~ /^[#;]/) continue
			sub(/^-/, "", l)
			sub(/[ \t=].*/, "", l)
			if (l != "") print l
		}
		if (r < 0) { print "switch: cannot read " ENVIRON["SW_F"] > "/dev/stderr"; exit 1 }
	}'
}

# _sw_target STAGE LIVE NEWMAN P: the file the link STAGE/P points to, printed: its target (readlink), an absolute
# one taken from the root, a relative one from the link's dir, its . and .. resolved by name, to REL; then STAGE/REL
# when STAGE holds REL or NEWMAN has a path record of it, else LIVE/REL (the base's, as _sw_new's). rc 1, nothing
# printed, when the target leaves the root (a .. above it) or a component on the way is a link in STAGE or LIVE (whose
# own target may lie anywhere): such a link sets nothing
_sw_target() (
	t=$(readlink "$1/$4") || exit 1
	case $t in
	/*) ;;
	*) t=${4%/*}/$t ;;
	esac
	set -f
	IFS=/
	r=''
	for c in $t; do
		case $c in
		'' | .) continue ;;
		..)
			[ -n "$r" ] || exit 1
			r=${r%/*}
			continue
			;;
		esac
		r=$r/$c
		[ ! -L "$1$r" ] && [ ! -L "$2$r" ] || exit 1
	done
	[ -n "$r" ] || exit 1
	if [ -e "$1$r" ] || _sw_has_path "$3" "${r#/}"; then
		printf '%s\n' "$1$r"
	else
		printf '%s\n' "$2$r"
	fi
)

# _sw_drops NEWMAN LIVE STAGE: "P<TAB>KEY" for each KEY that a sysctl file P of NEWMAN stops setting, design §3.12d's
# "/P drops KEY" (the vendor files that a new etc/sysctl.d/N.conf masks: the boot then no longer sets their keys; a
# link's target, _sw_target's, sets keys only when it is a file, and none when it is reached through a link): each KEY
# once per P, in the order the live files set them. rc 1 when a file cannot be read (_sw_keys's line)
_sw_drops() (
	recs=$(layer_recs "$1") || { echo "switch: cannot read $1" >&2; exit 1; }
	nm=$1 l=$2 st=$3
	tab=$(printf '\t')
	while IFS=$tab read -r rec p; do
		case $p in
		etc/sysctl.d/*/* | lib/sysctl.d/*/* | usr/lib/sysctl.d/*/*) continue ;;
		etc/sysctl.conf | etc/sysctl.d/*.conf | lib/sysctl.d/*.conf | usr/lib/sysctl.d/*.conf) ;;
		*) continue ;;
		esac
		[ "${rec%% *}" != d ] || continue
		if [ -e "$l/$p" ] || [ -L "$l/$p" ]; then
			set -- "$l/$p"
		else
			case $p in
			etc/sysctl.d/*) set -- "$l/lib/sysctl.d/${p##*/}" "$l/usr/lib/sysctl.d/${p##*/}" ;;
			*) set -- ;;
			esac
		fi
		old=''
		for f; do
			[ -f "$f" ] || continue
			k=$(_sw_keys "$f") || exit 1
			old="$old$k
"
		done
		[ -n "$old" ] || continue
		new='' f=$st/$p
		if [ -L "$f" ]; then f=$(_sw_target "$st" "$l" "$nm" "$p") || f=''; fi
		if [ -n "$f" ] && [ -f "$f" ] && [ ! -L "$f" ]; then new=$(_sw_keys "$f") || exit 1; fi
		printf '%s' "$old" | SW_K=$new SW_P=$p LC_ALL=C awk 'BEGIN {
			n = split(ENVIRON["SW_K"], k, "\n")
			for (i = 1; i <= n; i++) s[k[i]] = 1
		}
		$0 != "" && !($0 in s) && !($0 in d) { d[$0] = 1; print ENVIRON["SW_P"] "\t" $0 }'
	done << EOF
$recs
EOF
)

sw_classify() (
	[ $# -eq 4 ] || { echo "switch: usage: sw_classify RUNMAN NEWMAN LIVE STAGE" >&2; exit 1; }
	runman=$1 newman=$2 live=${3%/} stage=${4%/}
	_sw_file "$runman" > /dev/null && _sw_file "$newman" > /dev/null || exit 1
	sm=usr/share/toweros/state-mounts ft=etc/toweros-features sc=etc/toweros/site/system.conf
	lsm=$(_sw_file "$live/$sm") && lft=$(_sw_file "$live/$ft") && lsc=$(_sw_file "$live/$sc") || exit 1
	nsm=$(_sw_new "$stage" "$live" "$newman" "$sm") && nft=$(_sw_new "$stage" "$live" "$newman" "$ft") &&
		nsc=$(_sw_new "$stage" "$live" "$newman" "$sc") || exit 1
	lmod=$(_sw_modules "$lsc") && nmod=$(_sw_modules "$nsc") || exit 1
	drops=$(_sw_drops "$newman" "$live" "$stage") || exit 1
	# the inputs through the environment (no escape processing of a -v value): a file is read whole by getline, and
	# read again from its start when LIVE's stands for STAGE's too
	SW_RM=$runman SW_NM=$newman SW_LSM=$lsm SW_NSM=$nsm SW_LFT=$lft SW_NFT=$nft SW_LMOD=$lmod SW_NMOD=$nmod \
		SW_HDD=$(hdd_services) SW_NEVER=$_SW_NEVER SW_DROPS=$drops LC_ALL=C awk "$_layer_awk"'
	# rest(S, C): S less its first C words (single blanks: the records are written so)
	function rest(s, c) {
		while (c-- > 0) sub(/^[^ ]* ?/, "", s)
		return s
	}
	# take(K, LINE): one line of input K: R, N the manifests (a path record read by lrec, of layer.sh); s, S the
	# state-mounts; f, F the features (lower case LIVE, upper case the new generation)
	function take(k, l, n, x, i, d) {
		n = split(l, x, " ")
		if (k == "f" || k == "F") {
			ft[k, l] = 1
		} else if (k == "s" || k == "S") {
			if (n < 1 || x[1] ~ /^#/) return
			# a mountpoint without its trailing slashes (/ stays), as the mount has it
			while (length(x[2]) > 1 && x[2] ~ /\/$/) sub(/\/$/, "", x[2])
			d = x[1] " " x[2]
			if (!((k, d) in st)) { st[k, d] = 1; nst[k]++; sto[k, nst[k]] = d; std[k, nst[k]] = x[1] }
		} else if (x[1] == "base") {
			base[k] = rest(l, 1)
		} else if (x[1] == "cmdline") {
			cmd[k] = ""
			for (i = 2; i <= n; i++) cmd[k] = cmd[k] " " x[i]
		} else if (x[1] == "boot-only") {
			bo[rest(l, 1)] = 1
		} else if (x[1] == "service" && n >= 3) {
			sv[k, l] = 1
			ns[k]++; so[k, ns[k]] = l; sr[k, ns[k]] = x[2]; sn[k, ns[k]] = x[3]
		} else if ((x[1] == "restart" || x[1] == "restart-full") && n >= 4 && k == "N") {
			nr++; rk[nr] = x[1]; rs[nr] = x[3]; rp[nr] = rest(l, 3)
		} else if (lrec(l)) {
			rec[k, LR_P] = LR_R; ty[k, LR_P] = x[2]
			npth[k]++; po[k, npth[k]] = LR_P
		}
	}
	# load(K, F): every line of F as input K; a read error (getline -1) is no short input: rc 1
	function load(k, f, l, r) {
		while ((r = (getline l < f)) > 0) take(k, l)
		if (r < 0) {
			print "switch: cannot read " f > "/dev/stderr"
			exit 1
		}
		close(f)
	}
	function why(s) { nw++; w[nw] = s }
	function say(s) { np++; p[np] = s }
	BEGIN {
		load("R", ENVIRON["SW_RM"]); load("N", ENVIRON["SW_NM"])
		load("s", ENVIRON["SW_LSM"]); load("S", ENVIRON["SW_NSM"])
		load("f", ENVIRON["SW_LFT"]); load("F", ENVIRON["SW_NFT"])
		nh = split(ENVIRON["SW_HDD"], hs, " ")
		split(ENVIRON["SW_NEVER"], x, " ")
		for (i in x) nev[x[i]] = 1
		nd = split(ENVIRON["SW_DROPS"], x, "\n")
		for (i = 1; i <= nd; i++) {
			if ((j = index(x[i], "\t")) == 0) continue
			q = substr(x[i], 1, j - 1)
			ndk[q]++; dk[q, ndk[q]] = substr(x[i], j + 1)
		}
		split(ENVIRON["SW_LMOD"], x, "\n")
		for (i in x) lmod[x[i]] = 1
		nmo = split(ENVIRON["SW_NMOD"], mo, "\n")

		# the refusals, every one
		if (base["N"] != base["R"]) why("built on " base["N"] ", the running layer on " base["R"])
		if (cmd["N"] != cmd["R"]) why("the kernel command line changes")
		for (i = 1; i <= npth["R"]; i++) if (!(("N", po["R", i]) in rec)) why("removes /" po["R", i])
		for (i = 1; i <= npth["N"]; i++) {
			q = po["N", i]
			if (("R", q) in rec && ty["R", q] != ty["N", q])
				why("/" q " changes type (" ty["R", q] " → " ty["N", q] ")")
		}
		# the writes: NEWMAN order, the etc/runlevels/ paths in a second pass
		for (pass = 1; pass <= 2; pass++)
			for (i = 1; i <= npth["N"]; i++) {
				q = po["N", i]
				if ((pass == 1) == (substr(q, 1, 14) == "etc/runlevels/")) continue
				if (("R", q) in rec && rec["R", q] == rec["N", q]) continue
				nwr++; wr[nwr] = q; wt[q] = 1
				# the boot-only pattern (of layer-build), then what only a service never restarted live reads, at its
				# start: its conf.d and init.d files, NAME or NAME.X (openrc-run.sh sources conf.d/NAME.RUNLEVEL instead
				# of conf.d/NAME, and a multiplexed NAME.X reads conf.d/NAME), and etc/libvirt/ (libvirtd)
				sn0 = substr(q, 12)
				sub(/\..+$/, "", sn0)
				if (q in bo || q ~ /^etc\/libvirt(\/|$)/ || (q ~ /^etc\/(conf|init)\.d\/[^\/]+$/ && sn0 in nev))
					why("/" q " takes a reboot")
				for (j = 1; j <= ndk[q]; j++) why("/" q " drops " dk[q, j] ": takes a reboot")
			}
		# a stop: a service NEWMAN has no record of at all (one dropped from one of two runlevels, or moved to
		# another, is not stopped: its runlevel link is a removal, refused), or an hdd service turned off; once each
		for (i = 1; i <= ns["N"]; i++) nsv[sn["N", i]] = 1
		for (i = 1; i <= ns["R"]; i++) {
			if (sn["R", i] in nsv || sn["R", i] in stopped) continue
			stopped[sn["R", i]] = 1; why("stops " sn["R", i])
		}
		for (i = 1; i <= nh; i++) {
			if (!(("f", hs[i] "=1") in ft) || ("F", hs[i] "=1") in ft || hs[i] in stopped) continue
			stopped[hs[i]] = 1; why("stops " hs[i])
		}
		for (i = 1; i <= nst["s"]; i++) if (!(("S", sto["s", i]) in st)) why("drops the state dataset " std["s", i])
		# the restart records whose path is written: sshd is reloaded; a service never restarted live refused, whether
		# it starts or not; each other service once, in the order of its first such record, its kind the strongest
		# (restart-full over restart)
		for (i = 1; i <= nr; i++) {
			q = rp[i]
			sub(/^\//, "", q)
			if (!(q in wt)) continue
			if (rs[i] == "sshd") { rsshd = 1; continue }
			if (rs[i] in nev) {
				if (!(rs[i] in refused)) { refused[rs[i]] = 1; why(rs[i] " is never restarted live") }
				continue
			}
			if (!(rs[i] in kind)) { nre++; re[nre] = rs[i]; kind[rs[i]] = rk[i] }
			else if (rk[i] == "restart-full") kind[rs[i]] = rk[i]
		}
		# the starts (a new service record, an hdd service turned on), each service once and with the kind of its restart
		# (a start that finds the service started restarts it); the restarts of the others after them
		for (i = 1; i <= ns["N"]; i++) {
			if (("R", so["N", i]) in sv || sr["N", i] == "shutdown" || sn["N", i] in started) continue
			started[sn["N", i]] = 1; nsta++; sta[nsta] = sn["N", i]
		}
		for (i = 1; i <= nh; i++) {
			if (!(("F", hs[i] "=1") in ft) || ("f", hs[i] "=1") in ft) continue
			hstarted[hs[i]] = 1; nhst++; hst[nhst] = hs[i]
		}
		if (nw) {
			for (i = 1; i <= nw; i++) print "switch: " w[i] > "/dev/stderr"
			exit 2
		}

		# the plan
		for (i = 1; i <= nmo; i++) if (mo[i] != "" && !(mo[i] in lmod)) say("module " mo[i])
		for (i = 1; i <= nwr; i++) say("write " ((("R", wr[i]) in rec) ? "changed" : "new") " " ty["N", wr[i]] " " wr[i])
		for (i = 1; i <= nwr; i++)
			if (ty["N", wr[i]] == "f" && ("N", "etc/toweros/site/rootfs/" wr[i]) in rec) say("file " wr[i])
		if ("etc/hostname" in wt) say("hostname")
		for (i = 1; i <= nwr; i++) {
			q = wr[i]
			if (ty["N", q] != "d" && (q == "etc/sysctl.conf" || q ~ /^(etc|lib|usr\/lib)\/sysctl\.d\/[^\/]*\.conf$/))
				say("sysctl " q)
		}
		for (i = 1; i <= nst["S"]; i++) if (!(("s", sto["S", i]) in st)) say("dataset " sto["S", i])
		for (i = 1; i <= nsta; i++)
			if (!(sta[i] in hstarted)) say("start " sta[i] ((sta[i] in kind) ? " " kind[sta[i]] : ""))
		for (i = 1; i <= nhst; i++) say("start-hdd " hst[i] ((hst[i] in kind) ? " " kind[hst[i]] : ""))
		if (rsshd || "etc/ssh/sshd_config" in wt) say("reload sshd")
		for (i = 1; i <= nre; i++) if (!(re[i] in started || re[i] in hstarted)) say(kind[re[i]] " " re[i])
		for (i = 1; i <= np; i++) print p[i]
	}'
)

# ---------------------------------------------------------------- laying a generation into the running root

# _sw_keep STAGEFILE LIVEFILE: STAGEFILE with root's fields 2 and 3 taken from LIVEFILE's root line (none, or no
# LIVEFILE: STAGEFILE as it is). rc 1 when a file cannot be read.
_sw_keep() {
	[ -e "$2" ] || set -- "$1" /dev/null
	SW_LV=$2 LC_ALL=C awk '
	BEGIN {
		FS = OFS = ":"
		while ((r = (getline l < ENVIRON["SW_LV"])) > 0) {
			split(l, x, ":")
			if (x[1] == "root") { k2 = x[2]; k3 = x[3]; have = 1; break }
		}
		if (r < 0) exit 1
	}
	$1 == "root" && have { $2 = k2; $3 = k3 }
	{ print }' "$1"
}

# _sw_mps LIVE: the MOUNTPOINTs of LIVE's state datasets that are mounted, one a line (design §3.12d's state path).
# Fails closed: rc 1, nothing printed, when LIVE's state-mounts or $TW_PROC/self/mounts cannot be read (no path could
# then be told from a dataset's)
_sw_mps() {
	# both read whole first: a missing file, a directory or a read error is a failure, not a short list
	_sm_t=$(cat "$1/usr/share/toweros/state-mounts" 2> /dev/null) && cat "$TW_PROC/self/mounts" > /dev/null 2>&1 ||
		return 1
	_sm_o=
	while read -r _sm_ds _sm_mp _; do
		case $_sm_ds in '' | \#*) continue ;; esac
		# without its trailing slashes (/ stays), as the mount has it
		while case $_sm_mp in ?*/) true ;; *) false ;; esac; do _sm_mp=${_sm_mp%/}; done
		! tw_zfs_mounted "$_sm_ds" "$1$_sm_mp" || _sm_o="$_sm_o$_sm_mp
"
	done << EOF
$_sm_t
EOF
	printf '%s' "$_sm_o"
}

# _sw_under P MPS: /P is at or under one of the mountpoints MPS (_sw_mps's lines), each taken literally; rc 0 leaves
# that mountpoint in _su_m
_sw_under() {
	while IFS= read -r _su_m; do
		[ -n "$_su_m" ] || continue
		case /$1 in "$_su_m" | "$_su_m"/*) return 0 ;; esac
	done << EOF
$2
EOF
	return 1
}

# _sw_write LINE: LINE is a plan's "write new|changed TYPE PATH" line: _sw_wk its kind (new or changed), _sw_wt its
# TYPE, _sw_wp its PATH (the rest of the line, blanks and all). rc 1, nothing set, for any other line
_sw_write() {
	case $1 in "write new "* | "write changed "*) ;; *) return 1 ;; esac
	_sw_wk=${1#write }
	_sw_wk=${_sw_wk%% *}
	_sw_wt=${1#write * }
	_sw_wt=${_sw_wt%% *}
	_sw_wp=${1#write * * }
}

# _sw_dhcp ROOT: ROOT's host.conf (etc/toweros/host.conf, sections.sh's) gives no static address, HOST_IP4="dhcp": its
# etc/resolv.conf is then the DHCP client's (udhcpc's script replaces it at each lease), whatever the layer laid
_sw_dhcp() { grep -qx 'HOST_IP4="dhcp"' "$1/etc/toweros/host.conf" 2> /dev/null; }

sw_verify() (
	[ $# -eq 1 ] || [ $# -eq 2 ] || { echo "switch: usage: sw_verify MANIFEST [ROOT]" >&2; exit 2; }
	r=${2-${TW_ROOT:-}}
	r=${r%/}
	_sw_file "$1" > /dev/null || exit 2
	recs=$(layer_recs "$1") || { echo "switch: cannot read $1" >&2; exit 2; }
	mps=$(_sw_mps "$r") || { echo "switch: cannot read the state mounts" >&2; exit 2; }
	dhcp=''
	! _sw_dhcp "$r" || dhcp=1
	tab=$(printf '\t')
	bad=0
	while IFS=$tab read -r rec p; do
		[ -n "$p" ] || continue
		! _sw_under "$p" "$mps" || continue
		[ -z "$dhcp" ] || [ "$p" != etc/resolv.conf ] || continue
		[ "$(layer_rec "$r" "$p")" != "$rec" ] || continue
		echo "switch: /$p differs from the layer manifest"
		bad=1
	done << EOF
$recs
EOF
	exit "$bad"
)

# _sw_mounts LIVE: the mountpoints of $TW_PROC/self/mounts under LIVE, LIVE's own root left out, each as LIVE's path
# (/M, its octal escapes read: \040 a blank), one a line. rc 1 when the file cannot be read
_sw_mounts() {
	SW_L=$1 SW_F=$TW_PROC/self/mounts LC_ALL=C awk '
	# dec(S): S with each \ooo of the kernel read as its character
	function dec(s, o, i) {
		o = ""
		while ((i = index(s, "\\")) > 0) {
			if (substr(s, i + 1, 3) !~ /^[0-7][0-7][0-7]$/) { o = o substr(s, 1, i); s = substr(s, i + 1); continue }
			o = o substr(s, 1, i - 1) sprintf("%c", substr(s, i + 1, 1) * 64 + substr(s, i + 2, 1) * 8 + substr(s, i + 3, 1))
			s = substr(s, i + 4)
		}
		return o s
	}
	BEGIN {
		l = ENVIRON["SW_L"]
		while ((r = (getline x < ENVIRON["SW_F"])) > 0) {
			split(x, f, " ")
			m = dec(f[2])
			if (substr(m, 1, length(l) + 1) == l "/" && length(m) > length(l) + 1) print substr(m, length(l) + 1)
		}
		exit (r < 0)
	}'
}

# _sw_cannot LIVE P TYPE DIRS MOUNTS: why sw_apply could not write P (a "write" line's TYPE) into LIVE, printed; nothing
# when it can. DIRS: the plan's d paths, "/D" each between newlines; MOUNTS: _sw_mounts's lines
_sw_cannot() {
	_sc_a='' _sc_r=$2
	# its parents, from the top: real directories, or made first (a d line)
	while case $_sc_r in */*) true ;; *) false ;; esac; do
		_sc_a=${_sc_a:+$_sc_a/}${_sc_r%%/*}
		_sc_r=${_sc_r#*/}
		if [ -L "$1/$_sc_a" ]; then
			echo "/$_sc_a is a link"
			return
		elif [ -d "$1/$_sc_a" ]; then
			:
		elif [ -e "$1/$_sc_a" ]; then
			echo "/$_sc_a is no directory"
			return
		else
			case $4 in *"$_sw_nl/$_sc_a$_sw_nl"*) ;; *) echo "/$_sc_a is missing"; return ;; esac
		fi
	done
	# on the live root's own filesystem: at or under no other mount
	if _sw_under "$2" "$5"; then
		echo "$_su_m is another mount"
		return
	fi
	# no type that mkdir (d) or mv -T (f, l: it replaces anything but a directory) refuses
	if [ "$3" = d ]; then
		if [ -L "$1/$2" ]; then
			echo 'it is a link'
		elif [ -e "$1/$2" ] && [ ! -d "$1/$2" ]; then
			echo 'it is no directory'
		fi
	elif [ -d "$1/$2" ] && [ ! -L "$1/$2" ]; then
		echo 'it is a directory'
	fi
}
_sw_nl='
'

sw_writable() (
	[ $# -eq 2 ] || { echo "switch: usage: sw_writable PLAN LIVE" >&2; exit 2; }
	plan=$1 l=${2%/}
	_sw_file "$plan" > /dev/null || exit 2
	if ! mps=$(_sw_mps "$l") || ! mnt=$(_sw_mounts "$l"); then
		echo "switch: cannot read the state mounts" >&2
		exit 2
	fi
	ds=$_sw_nl
	while IFS= read -r w; do
		_sw_write "$w" || continue
		[ "$_sw_wt" != d ] || ds="$ds/$_sw_wp$_sw_nl"
	done < "$plan"
	bad=0
	while IFS= read -r w; do
		_sw_write "$w" || continue
		! _sw_under "$_sw_wp" "$mps" || continue
		why=$(_sw_cannot "$l" "$_sw_wp" "$_sw_wt" "$ds" "$mnt")
		[ -n "$why" ] || continue
		echo "switch: cannot write /$_sw_wp: $why" >&2
		bad=1
	done < "$plan"
	exit "$bad"
)

sw_hand_edits() (
	[ $# -eq 4 ] || { echo "switch: usage: sw_hand_edits PLAN RUNMAN BASEZST LIVE" >&2; exit 2; }
	plan=$1 runman=$2 zst=$3 l=${4%/}
	_sw_file "$plan" > /dev/null && _sw_file "$runman" > /dev/null || exit 2
	mps=$(_sw_mps "$l") || { echo "switch: cannot read the state mounts" >&2; exit 2; }
	# the names of the base's copies of the new paths
	set --
	while IFS= read -r w; do
		_sw_write "$w" || continue
		[ "$_sw_wk" = new ] || continue
		! _sw_under "$_sw_wp" "$mps" || continue
		# each glob character escaped: a sed only for a path that holds one
		case $_sw_wp in
		*[][*?\\]*) e=$(printf '%s\n' "$_sw_wp" | sed 's/[][*?\\]/\\&/g') ;;
		*) e=$_sw_wp ;;
		esac
		set -- "$@" "$e" "./$e"
	done < "$plan"
	if [ $# -gt 0 ]; then
		# shellcheck disable=SC2154 # s and _gs_r are gen.sh's _gen_scratch's
		_gen_scratch hand-edits || { echo "switch: cannot make a scratch dir under $_gs_r" >&2; exit 2; }
		# shellcheck disable=SC2154 # s is _gen_scratch's
		{ mkdir "$s/b" && _gen_unpack "$zst" "$s/b" "$@"; } || { echo "switch: cannot unpack $zst" >&2; exit 2; }
	fi
	# the edited paths are printed once every path is checked: rc 2 prints none
	edited='' dhcp=''
	! _sw_dhcp "$l" || dhcp=1
	while IFS= read -r w; do
		_sw_write "$w" || continue
		! _sw_under "$_sw_wp" "$mps" || continue
		[ -z "$dhcp" ] || [ "$_sw_wp" != etc/resolv.conf ] || continue
		have=$(layer_rec "$l" "$_sw_wp") || { echo "switch: cannot read $l/$_sw_wp" >&2; exit 2; }
		if [ "$_sw_wk" = new ]; then
			want=$(layer_rec "$s/b" "$_sw_wp") || { echo "switch: cannot read the base's /$_sw_wp" >&2; exit 2; }
		else
			want=$(layer_recs "$runman" "$_sw_wp")
		fi
		[ "$have" != "$want" ] || continue
		edited="$edited/$_sw_wp
"
	done < "$plan"
	[ -n "$edited" ] || exit 0
	printf '%s' "$edited"
	exit 1
)

# _sw_put TYPE STAGE LIVE P REC: STAGE/P written onto LIVE/P (sw_apply's ways), then held to REC. Its tmp, _sp_t, has a
# name of its own, not P's and a suffix: a P's name may be as long as a name can be (255 bytes)
_sw_put() {
	_sp_s=$2/$4 _sp_l=$3/$4
	_sp_t=${_sp_l%/*}/.tower-switch.tmp
	[ -n "$5" ] || return 1
	case $1 in
	d)
		[ -d "$_sp_s" ] && [ ! -L "$_sp_s" ] || return 1
		{ [ -d "$_sp_l" ] && [ ! -L "$_sp_l" ]; } || mkdir "$_sp_l" || return 1
		_sp_o=$(stat -c '%u:%g' "$_sp_s") && _sp_m=$(stat -c '%a' "$_sp_s") || return 1
		chown "$_sp_o" "$_sp_l" && chmod "$_sp_m" "$_sp_l" || return 1
		;;
	f)
		[ -f "$_sp_s" ] && [ ! -L "$_sp_s" ] || return 1
		rm -f "$_sp_t" 2> /dev/null
		cp -p "$_sp_s" "$_sp_t" || return 1
		if [ "$4" = etc/shadow ]; then _sw_keep "$_sp_s" "$_sp_l" > "$_sp_t" || return 1; fi
		mv -fT "$_sp_t" "$_sp_l" || return 1
		;;
	l)
		[ -L "$_sp_s" ] || return 1
		_sp_x=$(readlink "$_sp_s") && _sp_o=$(stat -c '%u:%g' "$_sp_s") || return 1
		rm -f "$_sp_t" 2> /dev/null
		ln -s -- "$_sp_x" "$_sp_t" && chown -h "$_sp_o" "$_sp_t" && mv -fT "$_sp_t" "$_sp_l" || return 1
		;;
	*) return 1 ;;
	esac
	[ "$4" = etc/shadow ] || { [ "$(layer_rec "$3" "$4")" = "$5" ]; return; }
	# etc/shadow, held exactly whatever the layer's root fields: the live file with STAGE's own root fields 2 and 3
	# put back is STAGE's file, whose sha256 NEWMAN records (layer_rec's X, masked, is dropped)
	_sp_r=$(layer_rec "$3" "$4") && _sp_c=$(_sw_keep "$_sp_l" "$_sp_s" && echo .) &&
		_sp_x=$(printf '%s' "${_sp_c%.}" | sha256sum) || return 1
	[ "${_sp_r% *} ${_sp_x%% *}" = "$5" ]
}

# _sw_skel LIVE SKEL [MP]: lib.sh's tw_skel of the state-skel file SKEL into LIVE (at or under MP only, when given),
# as tower-state's at boot; none when SKEL is no file. A dir it cannot make is said ("switch: cannot make /D" on
# stderr, logged: _sw_nomk) and the rest still made. rc 0; else the last failed install's
_sw_nomk() { _sw_err "cannot make $1"; }
_sw_skel() {
	[ -f "$2" ] || return 0
	tw_skel "$1" "$2" _sw_nomk ${3+"$3"}
}

sw_apply() (
	[ $# -eq 4 ] || { echo "switch: usage: sw_apply PLAN STAGE NEWMAN LIVE" >&2; exit 2; }
	plan=$1 st=${2%/} newman=$3 l=${4%/}
	lm=etc/toweros/layer.manifest sk=usr/share/toweros/state-skel
	_sw_file "$plan" > /dev/null && _sw_file "$newman" > /dev/null && _sw_file "$st/$lm" > /dev/null || exit 2
	# fail closed: without the state mounts no write can be told from a dataset's, so nothing is written (refused)
	mps=$(_sw_mps "$l") || { _sw_err "cannot read the state mounts"; exit 2; }
	n=0
	while IFS= read -r w; do
		_sw_write "$w" || continue
		if _sw_under "$_sw_wp" "$mps"; then
			_sw_say "/$_sw_wp is the state dataset's: kept"
			continue
		fi
		_sw_put "$_sw_wt" "$st" "$l" "$_sw_wp" "$(layer_recs "$newman" "$_sw_wp")" < /dev/null || {
			rm -f "$_sp_t" 2> /dev/null
			_sw_err "cannot write /$_sw_wp"
			exit 1
		}
		n=$((n + 1))
	done < "$plan"
	# the live layer manifest, last
	t=$l/$lm.tower-switch.tmp
	rm -f "$t" 2> /dev/null
	{ cp -p "$st/$lm" "$t" && mv -fT "$t" "$l/$lm" && cmp -s "$st/$lm" "$l/$lm"; } < /dev/null || {
		rm -f "$t" 2> /dev/null
		_sw_err "cannot write /$lm"
		exit 1
	}
	# the skel: a dir it cannot make is said, as at boot, and is no failure of the apply
	if [ -f "$st/$sk" ]; then f=$st/$sk; else f=$l/$sk; fi
	_sw_skel "$l" "$f" || :
	tw_log "${TW_TAG:-switch}" "wrote $n paths and /$lm into the running root"
	exit 0
)

# _sw_done ACTION RC: "switch: ACTION: ok" (RC 0, rc 0) or "switch: ACTION: FAILED (rc RC)" (rc 1)
_sw_done() {
	if [ "$2" -eq 0 ]; then
		_sw_say "$1: ok"
	else
		_sw_say "$1: FAILED (rc $2)"
		return 1
	fi
}
# _sw_run ACTION CMD…: CMD run (stdin and stdout /dev/null), then _sw_done
_sw_run() {
	_sr_a=$1
	shift
	"$@" < /dev/null > /dev/null
	_sw_done "$_sr_a" $?
}
# _sw_started SVC: rc-service SVC status says it is started
_sw_started() { rc-service "$1" status < /dev/null > /dev/null 2>&1; }
# _sw_reloads INITD: the init script INITD's extra_commands or extra_started_commands names reload
_sw_reloads() {
	LC_ALL=C awk '{
		l = $0
		sub(/^[ \t]+/, "", l)
		if (l !~ /^extra_(started_)?commands=/) next
		sub(/^[^=]*=/, "", l)
		gsub(/["\047]/, " ", l)
		n = split(l, w, /[ \t]+/)
		for (i = 1; i <= n; i++) if (w[i] == "reload") f = 1
	} END { exit !f }' "$1" 2> /dev/null
}
# _sw_restart KIND SVC LIVE: sw_effects' restart of a started SVC, said as "reload SVC" or "restart SVC": KIND restart,
# rc-service SVC reload when LIVE/etc/init.d/SVC offers a reload (_sw_reloads), else rc-service SVC restart; KIND
# restart-full, rc-service SVC restart, never a reload. A restart sets sw_effects' restarted (its dependents settle
# after the actions); a reload stops none, and sets nothing
_sw_restart() {
	if [ "$1" = restart ] && _sw_reloads "$3/etc/init.d/$2"; then
		_sw_run "reload $2" rc-service "$2" reload
	else
		restarted=1
		_sw_run "restart $2" rc-service "$2" restart
	fi
}
# _sw_sysctl LIVE: the image's /etc/init.d/sysctl, on LIVE's files, in its order: sysctl -q -p of each
# lib/sysctl.d/*.conf, then of each usr/lib/sysctl.d/*.conf, but one whose name etc/sysctl.d/ or run/sysctl.d/ has as a
# file (a failure of these, the vendor files, is none, as the init only warns of one); then each etc/sysctl.d/*.conf
# but one whose name run/sysctl.d/ has as a file; etc/sysctl.conf; each run/sysctl.d/*.conf; each one only when it is
# a file. rc the sum of the others' failed rcs, as the init's eend (at most 255)
_sw_sysctl() (
	set +f
	l=$1 rc=0
	for f in "$l"/lib/sysctl.d/*.conf "$l"/usr/lib/sysctl.d/*.conf; do
		if [ -f "$l/etc/sysctl.d/${f##*/}" ] || [ -f "$l/run/sysctl.d/${f##*/}" ]; then continue; fi
		[ ! -f "$f" ] || sysctl -q -p "$f" || :
	done
	for f in "$l"/etc/sysctl.d/*.conf; do
		[ ! -f "$l/run/sysctl.d/${f##*/}" ] || continue
		[ ! -f "$f" ] || sysctl -q -p "$f" || rc=$((rc + $?))
	done
	[ ! -f "$l/etc/sysctl.conf" ] || sysctl -q -p "$l/etc/sysctl.conf" || rc=$((rc + $?))
	for f in "$l"/run/sysctl.d/*.conf; do
		[ ! -f "$f" ] || sysctl -q -p "$f" || rc=$((rc + $?))
	done
	[ "$rc" -le 255 ] || rc=255
	exit "$rc"
)
# _sw_dataset ACTION LIVE: sw_effects' "dataset DS MP" (ACTION)
_sw_dataset() {
	_sd_r=${1#dataset }
	_sd_ds=${_sd_r%% *} _sd_mp=${_sd_r#* }
	if ! tw_zfs_has nvme/sys; then
		_sw_say "no pools: $_sd_ds is made by tower-init"
		return 0
	fi
	if ! tw_zfs_has "$_sd_ds"; then
		zfs create "$_sd_ds" < /dev/null > /dev/null || { _sw_done "$1" $?; return; }
	fi
	_sd_n=
	if tw_flag noimport; then
		_sd_n=' (noimport: not mounted)'
	elif ! tw_zfs_mounted "$_sd_ds" "$2$_sd_mp"; then
		{ mkdir -p "$2$_sd_mp" && mount -t zfs "$_sd_ds" "$2$_sd_mp"; } < /dev/null > /dev/null ||
			{ _sw_done "$1" $?; return; }
	fi
	_sw_skel "$2" "$2/usr/share/toweros/state-skel" "$_sd_mp" || { _sw_done "$1" $?; return; }
	_sw_say "$1: ok$_sd_n"
}

# _sw_hdd: what import-hdd requires before it starts an hdd service holds (design §3.12d's start-hdd): the zfs list of
# hdd succeeds, and no line has canmount on, a mountpoint other than none and legacy, a key that is not unavailable
# (zfs mount -a skips such a dataset) and mounted other than yes
_sw_hdd() {
	! tw_flag noimport && zpool list -H -o name hdd < /dev/null > /dev/null 2>&1 &&
		_sh_l=$(zfs list -H -r -o canmount,mountpoint,mounted,keystatus hdd < /dev/null 2> /dev/null) &&
		printf '%s\n' "$_sh_l" | LC_ALL=C awk -F '\t' '$1 == "on" && $2 != "none" && $2 != "legacy" &&
			$4 != "unavailable" && $3 != "yes" { b = 1 } END { exit b }'
}
# _sw_sshd_alive: sshd still runs after its reload, design §3.12d's 4 looks 0.5 s apart (reload sshd), the last
# deciding: an earlier one that fails (a slow restart on a loaded host) is no verdict. rc 0 it runs at the last look;
# else that look's rc
_sw_sshd_alive() {
	_ss_n=0 _ss_r=0
	while [ "$_ss_n" -lt 4 ]; do
		sleep 0.5
		rc-service sshd status < /dev/null > /dev/null 2>&1
		_ss_r=$?
		_ss_n=$((_ss_n + 1))
	done
	return "$_ss_r"
}
# _sw_sshd_t LIVE: the test of a stopped sshd's next start, design §3.12d's (reload sshd: what it sources, in its order,
# the host keys, COMMAND -t ARGS), as the init makes it. In a subshell, which inherits the caller's environment less the
# names the init's config sets, unset first (cfgfile, command, command_args, pidfile, SSHD_*, key_types_to_generate,
# rsa_bit_size, ecdsa_bit_size, sshd_disable_keygen; OpenRC hands its own run a filtered environment, not mirrored
# further), its own names _st_-prefixed (as openrc-run.sh's are _-prefixed: a config that sets one of those clobbers
# either), stdin and stdout /dev/null, stderr the caller's (sshd -t's complaint and a config's own lines, an ewarn,
# show there, as under the init). Each file sourced as openrc-run.sh's sourcex does: functions.sh (yesno, the e*
# commands' wrappers, PATH with /usr/libexec/rc/bin) and rc-functions.sh (the image has both) with RC_LIBEXECDIR
# /usr/libexec/rc; the config with RC_SVCNAME sshd and RC_RUNLEVEL RL, the first of sysinit, boot and default whose
# LIVE/etc/runlevels/RL/ holds sshd (the boot starts it there), else default (a start on the running host). Not
# mirrored: what the openrc-run binary sets besides (RC_SVCDIR, RC_SERVICE's own dir…), and rc-cgroup.sh (it sources
# that before the config, and it sets no name sshd's reads). The init's choices: cfgfile (else SSHD_CONFIG, else
# SSHD_CONFDIR, /etc/ssh, /sshd_config); command (SSHD_BINARY, /usr/sbin/sshd; update_command: sshd.krb5 when LIVE has
# it and its -f CFGFILE -G says (Kerberos|GSSAPI)Authentication yes, else sshd.pam when LIVE has it and says UsePAM
# yes); its generate_host_keys unless sshd_disable_keygen (else SSHD_DISABLE_KEYGEN) is yes, true, on or 1 (OpenRC's
# yesno, any case), the types split as the init splits them, a missing key said on stderr, rc 1, no sshd -t; ARGS
# command_args (else SSHD_OPTS), plus -o PidFile=P for a pidfile (SSHD_PIDFILE) other than /run/sshd.pid, plus -f
# CFGFILE for another cfgfile than /etc/ssh/sshd_config, or for another LIVE than / (sshd reads /etc/ssh/sshd_config by
# default), split as the init splits them. The paths the init names are LIVE's (LIVE empty for /). rc its rc
# shellcheck disable=SC1090,SC1091 # the live root's config files, as openrc-run.sh sources them
_sw_sshd_t() (
	_st_l=$1
	unset cfgfile command command_args pidfile SSHD_BINARY SSHD_CONFDIR SSHD_CONFIG SSHD_OPTS SSHD_PIDFILE \
		key_types_to_generate rsa_bit_size ecdsa_bit_size sshd_disable_keygen SSHD_DISABLE_KEYGEN
	# shellcheck disable=SC2034 # what openrc-run.sh sets, for the files it sources
	RC_SVCNAME=sshd RC_SERVICE=/etc/init.d/sshd RC_RUNLEVEL=default RC_LIBEXECDIR=/usr/libexec/rc
	for _st_r in sysinit boot default; do
		if [ -e "$_st_l/etc/runlevels/$_st_r/sshd" ] || [ -L "$_st_l/etc/runlevels/$_st_r/sshd" ]; then
			RC_RUNLEVEL=$_st_r
			break
		fi
	done
	exec < /dev/null > /dev/null
	set +f
	for _st_f in "$_st_l/usr/libexec/rc/sh/functions.sh" "$_st_l/usr/libexec/rc/sh/rc-functions.sh" \
		"$_st_l/etc/rc.conf" "$_st_l"/etc/rc.conf.d/*.conf; do
		[ ! -e "$_st_f" ] || . "$_st_f" || exit
	done
	if [ -e "$_st_l/etc/conf.d/sshd.$RC_RUNLEVEL" ]; then
		. "$_st_l/etc/conf.d/sshd.$RC_RUNLEVEL" || exit
	elif [ -e "$_st_l/etc/conf.d/sshd" ]; then
		. "$_st_l/etc/conf.d/sshd" || exit
	fi
	cfgfile=${cfgfile:-${SSHD_CONFIG:-${SSHD_CONFDIR:-/etc/ssh}/sshd_config}}
	pidfile=${SSHD_PIDFILE:-/run/sshd.pid}
	command=${SSHD_BINARY:-/usr/sbin/sshd}
	command_args=${command_args:-${SSHD_OPTS:-}}
	if [ -x "$_st_l/usr/sbin/sshd.krb5" ] && "$_st_l/usr/sbin/sshd.krb5" -f "$_st_l$cfgfile" -G 2> /dev/null |
		grep -iqxE '(Kerberos|GSSAPI)Authentication yes'; then
		command=${SSHD_BINARY:-/usr/sbin/sshd.krb5}
	elif [ -x "$_st_l/usr/sbin/sshd.pam" ] && "$_st_l/usr/sbin/sshd.pam" -f "$_st_l$cfgfile" -G 2> /dev/null |
		grep -iqxE 'UsePAM yes'; then
		command=${SSHD_BINARY:-/usr/sbin/sshd.pam}
	fi
	case ${sshd_disable_keygen:-${SSHD_DISABLE_KEYGEN:-no}} in
	[Yy][Ee][Ss] | [Tt][Rr][Uu][Ee] | [Oo][Nn] | 1) ;;
	*)
		if [ -n "${key_types_to_generate:-}${rsa_bit_size:-}${ecdsa_bit_size:-}" ]; then
			for _st_k in ${key_types_to_generate:-dsa ecdsa ed25519 rsa}; do
				[ -f "$_st_l/etc/ssh/ssh_host_${_st_k}_key" ] || {
					echo "switch: sshd's start would make its $_st_k host key (key_types_to_generate, rsa_bit_size or ecdsa_bit_size set): $_st_l/etc/ssh/ssh_host_${_st_k}_key is missing" >&2
					exit 1
				}
			done
		fi
		;;
	esac
	[ "$pidfile" = /run/sshd.pid ] || command_args="$command_args -o PidFile=$pidfile"
	[ "$cfgfile" = /etc/ssh/sshd_config ] && [ -z "$_st_l" ] || command_args="$command_args -f $_st_l$cfgfile"
	# shellcheck disable=SC2086 # split as the init splits them
	"$_st_l$command" -t $command_args
)

# _sw_rearm: sw_effects' re-arm of DIR (its dir, SECS its secs) before an action, when given; one that fails, or that
# finds the timer's reboot begun (sw_arm's rc 2), is said once, and the effects go on (the timer then fires at the
# deadline it has, or reboots already)
_sw_rearm() {
	[ -n "$dir" ] || return 0
	sw_arm "$dir" "$secs" 2> /dev/null
	_ra_r=$?
	[ "$_ra_r" -ne 0 ] || return 0
	[ -z "$rearmf" ] || return 0
	rearmf=1
	if [ "$_ra_r" -eq 2 ]; then
		_sw_err "the timer's reboot has begun: the host is rebooting into $(tw_switch_get from "$dir")"
	else
		_sw_err "cannot re-arm the timer of the switch in $dir"
	fi
}
# _sw_settle: up to 600 naps of 0.1 s (60 s) while OpenRC starts or stops a service (its svcdir $TW_RUN/openrc's
# starting/ or stopping/ not empty: the dependents a restart stopped, which OpenRC starts again in the background)
_sw_settle() (
	set +f
	o=$TW_RUN/openrc n=0
	while [ "$n" -lt 600 ]; do
		b=''
		for f in "$o"/starting/* "$o"/stopping/*; do [ ! -e "$f" ] || b=1; done
		[ -n "$b" ] || exit 0
		sleep 0.1
		n=$((n + 1))
	done
)

sw_effects() (
	[ $# -eq 2 ] || [ $# -eq 4 ] || { echo "switch: usage: sw_effects PLAN LIVE [DIR SECS]" >&2; exit 2; }
	plan=$1 l=${2%/} dir=${3:-} secs=${4:-} rearmf=''
	_sw_file "$plan" > /dev/null || exit 2
	# what the effects start runs with the boot's umask, whatever the caller's (OpenRC passes it on)
	umask 022
	# the services started before the effects, one a line (OpenRC's svcdir, $TW_RUN/openrc: started/)
	o=$TW_RUN/openrc
	was=$(set +f && for f in "$o"/started/*; do [ ! -e "$f" ] || echo "${f##*/}"; done)
	rc=0 sysd='' dsf='' sshf='' restarted=''
	while IFS= read -r a; do
		case $a in
		hostname | "sysctl "* | "dataset "* | "start "* | "start-hdd "* | "reload sshd" | "restart "* | "restart-full "*) ;;
		*) continue ;;
		esac
		# every sysctl line is the one action, run at the first
		case $a in "sysctl "*)
			[ -z "$sysd" ] || continue
			sysd=1
			;;
		esac
		_sw_rearm
		# the action's service, its second word (the start and restart lines'; a failed one of sshd's fails the switch)
		sv=${a#* }
		sv=${sv%% *}
		case $a in
		hostname) _sw_run "$a" hostname -F "$l/etc/hostname" ;;
		"sysctl "*) _sw_run sysctl _sw_sysctl "$l" ;;
		"dataset "*)
			# a module's state dataset not made: its start, and the later ones (the plan names no module), not run
			if ! _sw_dataset "$a" "$l"; then
				dsf=1
				false
			fi
			;;
		"start "* | "start-hdd "*)
			# its KIND, what follows the service
			w=${a%% *}
			k=${a#"$w $sv"}
			k=${k# }
			if [ -n "$dsf" ]; then
				_sw_say "$w $sv: skipped (a state dataset was not made)"
			elif [ "$w" = start-hdd ] && ! _sw_hdd; then
				# import-hdd starts it, when it is still to run (it runs once, at boot)
				if ! tw_flag noimport && [ ! -e "$o/started/zfs-import-hdd" ] && [ ! -L "$o/started/zfs-import-hdd" ]; then
					_sw_say "$sv starts with the hdd pool"
				else
					_sw_say "$sv is not started (hdd is not imported and mounted): rc-service $sv start once hdd is imported and mounted"
				fi
			elif [ -n "$k" ] && _sw_started "$sv"; then
				_sw_restart "$k" "$sv" "$l"
			else
				_sw_run "$w $sv" rc-service "$sv" start
			fi
			;;
		"reload sshd")
			if _sw_started sshd; then
				# a reload that succeeded, and sshd gone after it (it could not bind what the new config names): failed
				# as a refused reload is
				rc-service sshd reload < /dev/null > /dev/null
				r=$?
				if [ "$r" -ne 0 ]; then
					_sw_done "$a" "$r"
				elif _sw_sshd_alive; then
					_sw_say "$a: ok"
				else
					r=$?
					_sw_say "$a: FAILED (sshd does not run after it: rc $r)"
					false
				fi
			else
				# stopped: not started here, but tested as its start tests it first (the image's init script's
				# checkconfig, _sw_sshd_t, its host key generation mirrored without the write): a config it refuses,
				# or a key its start would have to make, fails as a reload's would
				_sw_sshd_t "$l"
				r=$?
				if [ "$r" -eq 0 ]; then
					_sw_say "sshd is stopped: it reads the change when it starts"
				else
					_sw_done "sshd -t (sshd is stopped)" "$r"
				fi
			fi
			;;
		"restart "* | "restart-full "*)
			if _sw_started "$sv"; then
				_sw_restart "${a%% *}" "$sv" "$l"
			else
				_sw_say "$sv is stopped: it reads the change when it starts"
			fi
			;;
		esac || {
			rc=1
			[ "$sv" != sshd ] || sshf=1
		}
	done < "$plan"
	# a restart stops what needs the service (OpenRC's dependents), and starts them again in the background, but not
	# when the service fails to start: after one, OpenRC's own starts are let settle, then every service started before
	# the effects that is not now is started
	if [ -n "$restarted" ]; then
		sleep 1
		_sw_settle
	fi
	while IFS= read -r v; do
		if [ -z "$v" ] || [ -e "$o/started/$v" ]; then continue; fi
		_sw_rearm
		rc-service "$v" start < /dev/null > /dev/null
		r=$?
		# one that OpenRC started meanwhile (its start then refuses) is started
		[ ! -e "$o/started/$v" ] || r=0
		_sw_done "start $v (stopped by a restart)" "$r" || {
			rc=1
			[ "$v" != sshd ] || sshf=1
		}
	done << EOF
$was
EOF
	if [ -n "$dsf" ]; then
		rc=3
	elif [ -n "$sshf" ]; then
		rc=4
	fi
	exit "$rc"
)
