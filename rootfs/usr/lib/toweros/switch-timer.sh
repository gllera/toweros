# shellcheck shell=sh
# /usr/lib/toweros/switch-timer.sh: the pending live switch and its timer (R177), switch.sh's part that needs lib.sh
# alone: the timer, which reverts an unconfirmed switch, sources lib.sh and this file and nothing else. design.md
# §3.12d ("The pending switch", sw_confirm, sw_timer) is the one full description: the state dir's files, every step,
# line and signal. switch.sh sources it (from beside lib.sh: TW_LIB's dir); the timer's sh sources it after lib.sh:
#   . /usr/lib/toweros/lib.sh && . /usr/lib/toweros/switch-timer.sh
# busybox ash. Each public function but sw_pending, sw_arm and sw_drop runs in a subshell and sets nothing in the
# caller; neither do sw_pending, a test, and sw_drop; sw_arm sets _sa_up, _sa_now, _sa_at and _sa_d there, and lib.sh's
# tw_switch_rebooting's (_st_p, _st_s, _st_l, PS_PID, PS_STATE, PS_START, _ps_l, _ps_p, _ps_s), tw_uptime's and
# tw_switch_deadline's (_tw_u, _tw_x, _tw_n). Its commands are PATH's. DIR is the state dir, lib.sh's tw_switch_dir.
#
# sw_next_boot            the id sd-boot boots next (FROM) on stdout, rc 0; 1 none.
# sw_pending              rc 0 when a switch is pending (the state dir exists), else 1.
# sw_arm DIR SECS         DIR's deadline SECS from now (and 1 s): rc 0; 2 nothing written, the timer's reboot has
#                         begun; 1 the uptime or the time does not read, or a write failed.
# sw_drop DIR WORD [-T]   DIR renamed to DIR.WORD.PID, then removed: rc 0; 2 the rename failed, DIR stays; 1 the
#                         removal failed, DIR.WORD.PID is left.
# sw_confirm [ID [NONCE]] keeps the pending switch (ID's, NONCE's): its generation written by gen_install as the next
#                         boot's +3 trial. rc 0 kept; 2 refused, nothing written; 1 kept but DIR stays; else
#                         gen_install's rc (1 failed after writing; 130, 131, 143 a signal before its entry), DIR kept.
# sw_timer DIR NONCE      the timer of the switch in DIR whose nonce is NONCE: at the deadline, unless confirmed or
#                         re-armed, it reboots into FROM. rc 0 DIR gone or not its switch's, nothing done; 1 it ended
#                         without its reboot (DIR/timer-ended says why); 130, 143 an INT, a TERM; 2 usage.
#
# Knobs: TW_SW_INSTALL (gen_install) sw_confirm's writer, a function of lib.sh and gen.sh or a command; TW_LIB
# (/usr/lib/toweros/lib.sh) the libraries its sh sources (gen.sh beside it); lib.sh's TW_RUN (the state dir), TW_STICK
# and TW_EFIVARS (sw_next_boot), TW_PROC (the uptime, the timer's self/stat and PID/stat), TW_KMSG (tw_log, the timer's
# line), TW_SYSRQ_GUARD_S (tw_hard_reboot's guard, which the timer waits for) and TW_TAG (switch).

# _sw_say MSG…: "switch: MSG" on stdout, and logged; _sw_err the same on stderr
_sw_say() { printf 'switch: %s\n' "$*"; tw_log "${TW_TAG:-switch}" "$*"; }
_sw_err() { printf 'switch: %s\n' "$*" >&2; tw_log "${TW_TAG:-switch}" "$*"; }

sw_next_boot() (
	l=$(entries_list) || exit 1
	for v in LoaderEntryOneShot LoaderEntryPreferred LoaderEntryDefault; do
		p=$(efivar_get "$v" 2> /dev/null) || continue
		for f in $l; do
			entry_parse "$f"
			[ "$E_ID.conf" = "$p" ] || continue
			[ "$v" != LoaderEntryPreferred ] || [ -z "$E_LEFT" ] || [ "$E_LEFT" -ge 1 ] || continue
			echo "$E_ID"
			exit 0
		done
	done
	for f in $l; do
		entry_parse "$f"
		[ -z "$E_LEFT" ] || [ "$E_LEFT" -ge 1 ] || continue
		echo "$E_ID"
		exit 0
	done
	exit 1
)

sw_pending() { [ -d "$(tw_switch_dir)" ]; }

# _sw_set DIR NAME VALUE: VALUE into DIR/NAME through DIR/NAME.tmp, renamed (DIR empty: the working dir's), so that a
# reader of DIR/NAME at any moment finds a whole line. rc 0 written; else the failed step's
_sw_set() { echo "$3" > "${1:+$1/}$2.tmp" && mv -f "${1:+$1/}$2.tmp" "${1:+$1/}$2"; }
# sw_arm DIR SECS: design §3.12d. at is written first when the new deadline is earlier than DIR's (lib.sh's
# tw_switch_deadline, the timer's reading; tower-config switch's last arm shortens the effects' window + 300 s to the
# window), the deadline first otherwise (later, the same, or none that reads). Once the timer's reboot has begun no
# deadline moves: a later one would not stop it, and the lines would promise a time
# shellcheck disable=SC2154 # _tw_n is lib.sh's tw_int's
sw_arm() {
	! tw_switch_rebooting "$1" || return 2
	tw_uptime > /dev/null && _sa_up=$_tw_n && _sa_now=$(date +%s) &&
		_sa_at=$(date -d "@$((_sa_now + $2))" +%H:%M:%S) || return 1
	_sa_d=$((_sa_up + $2 + 1))
	if tw_switch_deadline "$1" > /dev/null && [ "$_sa_d" -lt "$_tw_n" ]; then
		_sw_set "$1" at "$_sa_at" && _sw_set "$1" deadline "$_sa_d"
	else
		_sw_set "$1" deadline "$_sa_d" && _sw_set "$1" at "$_sa_at"
	fi
}
# sw_drop DIR WORD [-T]: design §3.12d
sw_drop() {
	mv ${3:+"$3"} "$1" "$1.$2.$$" || return 2
	rm -rf "$1.$2.$$" 2> /dev/null || { sleep 1 && rm -rf "$1.$2.$$"; } || return 1
}

# _sw_writer ARG…: sw_confirm's writer, ${TW_SW_INSTALL:-gen_install} ARG…, run by a new sh (design §3.12d's
# sw_confirm). HUP ignored as it starts: an sh started with a signal ignored cannot trap it, so gen_install's own HUP
# trap is void there (a confirm the operator answered, cut, would cost the reboot). INT, QUIT and TERM at their defaults
# as it starts (a Ctrl-C, a Ctrl-\ or a kill still cancels the writer), then ignored by that sh itself (trap '', which a
# subshell may trap again); a writer that is a function (gen_install, a subshell that traps them) runs in that sh, one
# that is a command in a child that resets them first and execs it. Neither is the -c string's last command (exit is): a
# command there is exec'd in place of the sh, and inherits the QUIT busybox ash ignores for itself. TW_TAG passes
# (exported); its stdio is the caller's. rc the writer's
_sw_writer() (
	trap - INT QUIT TERM
	trap '' HUP
	export TW_TAG
	# shellcheck disable=SC2016 # the new sh expands them
	exec sh -c 'trap "" INT QUIT TERM
. "$1" && . "${1%/*}/gen.sh" && shift || exit
case $(command -v "$1") in
/*) (trap - INT QUIT TERM; exec "$@") ;;
*) "$@" ;;
esac
exit' sh "${TW_LIB:-/usr/lib/toweros/lib.sh}" "${TW_SW_INSTALL:-gen_install}" "$@"
)

sw_confirm() (
	d=$(tw_switch_dir)
	[ -d "$d" ] || { _sw_err "no switch is pending"; exit 2; }
	id=$(tw_switch_get id)
	if [ -n "${1:-}" ] && [ "$id" != "$1" ]; then
		_sw_err "the pending switch is ${id:-?}, not $1"
		exit 2
	fi
	# no stop either, from before the lock (a Ctrl-Z; a background job's tty access): a stopped confirm would hold the
	# lock, and the timer's reboot with it, for as long as it stays stopped. Its writer inherits them ignored
	trap '' TSTP TTIN TTOU
	# the lock, from before the write until the dir is gone: a timer at its deadline waits for it, then finds no dir.
	# The block always exits: the right side runs when the lock does not open (shellcheck cannot tell), because the
	# dir went meanwhile (another confirm kept it), or /run takes no file.
	# shellcheck disable=SC2317
	{
		flock -n 8
		f=$?
		if [ "$f" -ge 126 ]; then
			_sw_err "cannot take $d/lock: flock cannot run (rc $f)"
			exit 2
		fi
		# the timer's reboot begun: too late, nothing written. The timer takes the lock before it marks its reboot, so
		# with the lock not taken the mark is looked for up to 1 s (10 naps of 0.1 s), and a confirm in that instant
		# says what is true; with it taken, once (the timer marks it without the lock when it cannot open or take it)
		if [ "$f" -ne 0 ]; then
			n=0
			until tw_switch_rebooting "$d" || [ "$n" -ge 10 ]; do
				sleep 0.1
				n=$((n + 1))
			done
		fi
		if tw_switch_rebooting "$d"; then
			_sw_err "too late: the host is rebooting into $(tw_switch_get from)"
			exit 2
		fi
		if [ "$f" -ne 0 ]; then
			_sw_err "another session holds the switch (a confirm, or the timer's reboot)"
			exit 2
		fi
		# no signal ends the confirm between a kept write and the dir's rename (its writer's are _sw_writer's: INT, QUIT
		# and TERM its own until its entry, HUP ignored)
		tw_sig_ignore
		# DIR/id again, under the lock: the dir it holds may be another switch's by now (a confirm stalled before the
		# lock while another kept this one and a newer one was made), or gone (another confirm renamed it after this one
		# opened its lock)
		x=$(tw_switch_get id)
		if [ "$x" != "$id" ]; then
			if [ -d "$d" ]; then
				_sw_err "the pending switch is ${x:-?}, not $id"
			else
				_sw_err "no switch is pending"
			fi
			exit 2
		fi
		# and DIR/nonce, given NONCE: the very switch its caller made, never another of the same id made since
		if [ -n "${2:-}" ] && [ "$(tw_switch_get nonce)" != "$2" ]; then
			_sw_err "the pending switch is $id, another switch of that id (made since by another session)"
			exit 2
		fi
		# its state, under the lock too: what the lines name is this switch's, never a newer one's
		case $(tw_switch_state "$d") in
		applied) ;;
		failed)
			# a reboot promised only while the timer runs (lib.sh's tw_switch_reboots)
			w=$(tw_switch_reboots "$(tw_switch_get from)" "$d")
			_sw_err "the switch to $id did not apply: it is not kept; $w"
			exit 2
			;;
		*)
			# unfinished, or no state read (its reader cut short): nothing kept
			_sw_err "the switch to $id is still applying, or was cut short (tower-config status): it cannot be kept yet"
			exit 2
			;;
		esac
		_sw_writer --replace --switch "$(tw_switch_get base)" "$d/gen" "$id"
		rc=$?
		# what reached the stick decides: the switch's own +3 entry there is a kept switch, whatever the writer's rc (one
		# cut short after it wrote it; a confirm's that found it already installed)
		if [ "$rc" -ne 0 ] && [ ! -e "$TW_STICK/loader/entries/$id+3.conf" ]; then
			# the reboot's id read again: the write's prune may have taken FROM away. DIR/from follows (status's and the
			# timer's lines)
			from=$(tw_switch_get from)
			if x=$(sw_next_boot) && [ "$x" != "$from" ]; then
				from=$x
				_sw_set "$d" from "$from" 2> /dev/null ||
					tw_log "${TW_TAG:-switch}" "cannot write $d/from ($from)"
			fi
			if tw_switch_timer "$d"; then
				_sw_err "not kept: the host reboots into $from at $(tw_switch_get at) unless tower-config confirm" \
					"succeeds first"
			else
				_sw_err "not kept: no timer: reboot to end it (tower-config confirm still keeps it)"
			fi
			exit "$rc"
		fi
		[ "$rc" -eq 0 ] || tw_log "${TW_TAG:-switch}" "the write ended rc $rc, but $id+3.conf is on the stick: kept"
		# the dir goes whole, the lock inside it (sw_drop), as DIR.kept.PID
		sw_drop "$d" kept
		case $? in
		2)
			# what boots next is the kept trial: DIR/from says so (the timer's and status's lines)
			_sw_set "$d" from "$id" 2> /dev/null ||
				tw_log "${TW_TAG:-switch}" "cannot write $d/from ($id)"
			_sw_err "kept as the next boot's trial, but $d stays: $(tw_switch_reboots "$id" "$d" '')"
			exit 1
			;;
		1) tw_log "${TW_TAG:-switch}" "cannot remove $d.kept.$$ (no switch is pending)" ;;
		esac
		tw_log "${TW_TAG:-switch}" "kept $id: the next boot's trial"
		exit 0
	} 8>> "$d/lock" || {
		[ -d "$d" ] || { _sw_err "no switch is pending"; exit 2; }
		_sw_err "cannot open $d/lock"
		exit 2
	}
)

# _sw_sync DIR: sync, run apart and waited on for 60 s at most (600 naps of 0.1 s, until its mark DIR/synced is
# there), so that a sync that blocks on a suspended pool (lib.sh's stick_sync) cannot hold the reboot: "the sync did not
# end within 60 s: rebooting without it" logged then. The sync holds no fd 8: one stuck for good would hold the lock
_sw_sync() {
	(
		exec 8>&-
		sync
		echo > "$1/synced"
	) &
	_sy_n=0
	while [ ! -e "$1/synced" ]; do
		[ "$_sy_n" -lt 600 ] || {
			tw_log config 'the sync did not end within 60 s: rebooting without it'
			return 0
		}
		sleep 0.1
		_sy_n=$((_sy_n + 1))
	done
}

# _SW_FORCE_S: the timer's wait between its graceful reboot and a forced one, past the watchdog's ~360 s bound on the
# shutdown (design §3.12d's sw_timer; R124): a shutdown that never ran drops no watchdog, and nothing else bounds it
_SW_FORCE_S=420
# _SW_UNREAD_N: the looks in a row at the deadline that give no nonce or id before the timer reboots all the same
# (design §3.12d's sw_timer): 30, at least 30 s. A shortage of fds or memory lasts seconds; one that lasts 30 s is the
# host's state, and the reboot both ends the unconfirmed switch and clears it. No tool makes a nonce or an id that does
# not read: each switch's are written whole, into DIR.tmp before its rename, so a dir made since by another switch reads
# as another's from its first instant. And 30 s is small against the shutdown's own ~360 s bound
_SW_UNREAD_N=30

# _sw_crit MSG…: MSG as one kernel-log record at KERN_CRIT, tag config: the console prints it under the default console
# level (7) and under quiet (3). The shell itself writes it (no fork); a missing or unwritable kmsg never stops the
# caller
_sw_crit() {
	{ printf '<2>toweros-config: %s\n' "$*" >> "$TW_KMSG"; } 2> /dev/null
	return 0
}

# _sw_reboot DIR ID: the timer's reboot, design §3.12d's sw_timer (ID its id, sw_timer's; the lock its caller's fd 8,
# when taken). rc 1 when none of the reboots happened: logged and said by _sw_end
_sw_reboot() {
	# the reboot of a switch whose nonce or id never read (_sw_unread) logged first, naming the one the last look could
	# not read (_sw_mine's _sw_u)
	[ "$un" -lt "$_SW_UNREAD_N" ] ||
		tw_log config "cannot read $1/${_sw_u:-nonce} at the deadline for $_SW_UNREAD_N looks in a row, 1 s apart: \
rebooting all the same, as an unconfirmed switch never stays"
	# then the mark of a reboot begun (the shell itself writes it, under the lock when sw_timer could take it, and
	# without it on its fallbacks: the lock not opened, or not taken): a confirm that cannot take the lock says too
	# late, and no re-arm moves the deadline past it
	{ echo > "$1/rebooting"; } 2> /dev/null
	_sw_id "$1"
	_sb_id=${_sw_x:-${2:-?}} _sb_from=$(tw_switch_get from "$1") _sb_at=$(tw_switch_get at "$1")
	_sw_crit "switch $_sb_id not confirmed by $_sb_at: rebooting into $_sb_from"
	_sw_sync "$1"
	if reboot -n; then
		rebooted=1
		sleep "$_SW_FORCE_S"
		_sb_why="the reboot did not happen within $_SW_FORCE_S s"
	else
		# init not signalled: no shutdown runs, nothing to wait for
		_sb_why="the reboot failed (rc $?)"
	fi
	# forced, guarded, by the timer itself (no fork but the guard's)
	tw_log config "$_sb_why: $_sb_id: a forced reboot"
	_sb_tag=${TW_TAG:-}
	TW_TAG=config
	tw_hard_reboot "switch $_sb_id: $_sb_why"
	TW_TAG=$_sb_tag
	# reboot -n -f returned: the guard tw_hard_reboot armed first resets the host by sysrq. Until then the lock is held
	# and DIR/timer kept: no confirm remounts the stick rw and writes it just before that reset
	tw_log config "the forced reboot did not happen: $_sb_id: a reboot by sysrq follows within $TW_SYSRQ_GUARD_S s"
	sleep "$((TW_SYSRQ_GUARD_S + 5))"
	tw_log config "neither the forced reboot nor the sysrq one happened: $_sb_id stays live until the next reboot"
	_sw_end "$1" "$2" "$_sb_why; neither the forced reboot nor the sysrq one happened" || :
	return 1
}

# _sw_end DIR ID WHY [LOG]: the timer's end without its reboot, design §3.12d's sw_timer: while DIR is still its
# switch's (_sw_mine: its nonce, and DIR/id ID; any id, when ID is empty), WHY into DIR/timer-ended, LOG (when given)
# logged (tw_log config), then DIR/timer and DIR/rebooting taken away; rc 0. All of it from within DIR (cd, the timer's
# last act): a dir dropped and made again by another switch after the check gets none of it. Once only (sw_timer's
# ended), and DIR not its own, or no verdict: rc 1, nothing written
_sw_end() {
	[ -z "$ended" ] || return 1
	ended=1
	if ! cd "$1" 2> /dev/null || ! _sw_mine . "$2"; then return 1; fi
	{ echo "$3" > timer-ended; } 2> /dev/null
	[ -z "${4:-}" ] || tw_log config "$4"
	rm -f timer rebooting 2> /dev/null
	return 0
}

# _sw_exit DIR ID RC: sw_timer's EXIT trap. An end that neither rebooted (sw_timer's rebooted) nor said why (a signal;
# an error, such as a fork that failed) is said (_sw_end) and logged, with its rc
_sw_exit() {
	[ -z "$rebooted" ] || return 0
	_sw_end "$1" "$2" "the timer ended (rc $3)" \
		"the timer of switch ${2:-?} ended (rc $3): it stays live until the next reboot" || :
}

# _sw_mine DIR ID: DIR is there, holds sw_timer's nonce (_sw_ours) and, once the timer has an ID (sw_timer's), that ID.
# rc 0 so; 2 no verdict (§3.12d's sw_timer), DIR there but its nonce, or then its id, there (a stat: no fd) and not
# read, the one not read in _sw_u (nonce, id); 1 else (DIR gone, another nonce or none, another id or none)
_sw_mine() {
	[ -d "$1" ] || return 1
	_sw_u=nonce
	_sw_ours "$1" || return
	[ -n "$2" ] || return 0
	_sw_u=id
	_sw_id "$1"
	if [ -n "$_sw_x" ]; then
		[ "$_sw_x" = "$2" ]
		return
	fi
	[ -e "$1/id" ] || [ -L "$1/id" ] || return 1
	return 2
}
# _sw_ours DIR: DIR/nonce reads as sw_timer's nonce, read by the shell itself (no fork: a read that fails for want of
# one is no other switch's). rc 0 it does; 1 it reads as another, or there is none (no DIR/nonce: the tools write it
# whole, into DIR.tmp before its rename); 2 DIR/nonce is there (a stat: no fd) but gave nothing (design
# §3.12d's sw_timer): no verdict, which the caller tells from another switch's
_sw_ours() {
	_sw_n=''
	{ IFS= read -r _sw_n < "$1/nonce"; } 2> /dev/null
	if [ -n "$_sw_n" ]; then
		[ "$_sw_n" = "$nonce" ]
		return
	fi
	[ -e "$1/nonce" ] || [ -L "$1/nonce" ] || return 1
	return 2
}
# _sw_id DIR: DIR/id into _sw_x, read by the shell itself: no fork, so that a read that fails for want of one (the uid's
# processes at their limit) cannot pass for another id or none; rc 0 (empty when it does not read)
_sw_id() {
	_sw_x=''
	{ read -r _sw_x < "$1/id"; } 2> /dev/null
	return 0
}
# _sw_clock DIR: sw_timer's now and dl read again, by the shell itself (no fork, each pass): now the uptime (lib.sh's
# tw_uptime; unreadable: the last now plus nap, the sleep since, which this reading consumes: a sleep is counted once),
# dl DIR/deadline (lib.sh's tw_switch_deadline; one that does not read as a number: the last)
# shellcheck disable=SC2154 # _tw_n is lib.sh's tw_int's
_sw_clock() {
	if tw_uptime > /dev/null; then now=$_tw_n; else now=$((now + nap)); fi
	nap=0
	if tw_switch_deadline "$1" > /dev/null; then dl=$_tw_n; fi
}
# _sw_unread: one more look at the deadline that could not read DIR/nonce or DIR/id (sw_timer's un, counted from 0
# again whenever the deadline is ahead). rc 0 once it is the _SW_UNREAD_N-th in a row: the timer then reboots all the
# same (_sw_reboot says so); 1 before
_sw_unread() {
	un=$((un + 1))
	[ "$un" -ge "$_SW_UNREAD_N" ]
}
# _sw_look DIR ID: sw_timer's look at DIR at the deadline (_sw_mine's verdict): its own, on; no verdict, one more unread
# look (_sw_unread), sw_timer's unread set before the _SW_UNREAD_N-th in a row (at it, the reboot all the same); else
# the timer ends, rc 0 (exit 0)
_sw_look() {
	_sw_mine "$1" "$2"
	case $? in
	0) ;;
	2) _sw_unread || unread=1 ;;
	*) exit 0 ;;
	esac
}

sw_timer() (
	if [ $# -ne 2 ] || [ -z "$2" ]; then
		echo "switch: usage: sw_timer DIR NONCE" >&2
		exit 2
	fi
	d=${1%/} nonce=$2
	case $d in /*) ;; *) d=$PWD/$d ;; esac
	exec < /dev/null > /dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
	id='' now=0 nap=0 dl=0 ended='' rebooted='' un=0
	trap '' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	trap '_sw_exit "$d" "$id" "$?"' EXIT
	# its own switch's dir only (the nonce: a late timer of a dropped switch must not announce itself in the dir of a
	# switch made since, which may have the same id), checked and announced from within it (cd): a dir dropped and
	# made again in between keeps no announcement of this one. DIR gone, or another's: nothing written, rc 0
	if ! cd "$d" 2> /dev/null || ! _sw_ours .; then exit 0; fi
	# waiting now, with no fd of its caller: announced. Its own pid and start time, from the stat the shell itself
	# reads ($$ is the shell that started it); none: nothing could tell it from a pid given again
	if ! proc_stat "$TW_PROC/self/stat"; then
		tw_log config "the timer cannot read its own start time in $TW_PROC/self/stat: it does not start"
		_sw_end "$d" '' "cannot read its own start time in $TW_PROC/self/stat" || :
		exit 1
	fi
	_sw_set '' timer "$PS_PID $PS_START"
	cd /
	while :; do
		while :; do
			# the switch's id, the first that reads
			[ -n "$id" ] || { _sw_id "$d" && id=$_sw_x; }
			# DIR its own, or no verdict (its nonce not read: the wait goes on); else it ends
			_sw_mine "$d" "$id" || [ $? -eq 2 ] || exit 0
			_sw_clock "$d"
			[ "$now" -lt "$dl" ] || break
			# the deadline ahead (a re-arm): the unread looks at the deadline counted again from 0
			un=0
			nap=$((dl - now))
			[ "$nap" -le 5 ] || nap=5
			sleep "$nap"
		done
		# the deadline: the lock, waited for (a confirm that holds it ends first), then all of it read again. The
		# right side runs when the lock does not open: the dir went (a confirm kept it), or else an unconfirmed switch
		# still ends in the reboot. No verdict on DIR (its nonce not read): no reboot, the lock let go, and a look
		# again after a nap of 1 s, until _SW_UNREAD_N such looks in a row (_sw_unread): then the reboot all the same
		unread=''
		{
			flock 8 || tw_log config "cannot take $d/lock: the reboot goes on without it"
			_sw_look "$d" "$id"
			if [ -z "$unread" ]; then
				_sw_clock "$d"
				# re-armed while it waited: the lock let go, and the wait again
				[ "$now" -lt "$dl" ] || { _sw_reboot "$d" "$id"; exit; }
			fi
		} 8>> "$d/lock" || {
			_sw_look "$d" "$id"
			if [ -z "$unread" ]; then
				tw_log config "cannot open $d/lock: the reboot goes on without it"
				_sw_reboot "$d" "$id"
				exit
			fi
		}
		[ -z "$unread" ] || { sleep 1; nap=1; }
	done
)
