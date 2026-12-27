#!/bin/sh
# tests/reboot.test.sh: rootfs/usr/local/sbin/tower-reboot (R195, design §3.12e): its refusals, nothing done; its
# worker, run in this process (TW_RB_FOREGROUND=1: its rc the run's) but in the detached cases, waiting until no guest
# that does not autostart is active (a running one shut down, a paused one left as it is) and then rebooting, or not;
# --status and --cancel of a worker that waits. Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh reboot
# virsh (TW_RB_VIRSH) and reboot (TW_RB_REBOOT) are stubs, every call a line in $T/calls. The guests are files in $T/vm:
# NAME.state (running, paused, pmsuspended or off), NAME.autostart when it autostarts, NAME.stops the lists after its
# shutdown up to the one that finds it off (never: it ignores the shutdown, ACPI). flock is the real one: the run's lock
# on its pid file, and the stick lock; so is busybox's timeout, a virsh call's bound (a virsh that hangs takes real
# time, TW_RB_VIRSH_S s). The uptime moves by the harness's sleep stub alone, so a worker's wait takes no real time.
# shellcheck shell=sh disable=SC2016,SC1091
. "$(dirname "$0")/harness.sh"

RB=$ROOT/rootfs/usr/local/sbin/tower-reboot
PIDF=$TW_RUN/toweros/reboot.pid
LOG=$TW_VARLOG/toweros/reboot.log
TIME='[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z' # a log line's and an arming's UTC time
TW_RB_VIRSH=$T/bin/virsh TW_RB_REBOOT=$T/bin/reboot
export TW_RB_VIRSH TW_RB_REBOOT
unset TW_RB_POLL_S TW_RB_FOREGROUND

# FAKEVIRSH: list --name --no-autostart prints the active guests (any state but off) without NAME.autostart, a name a
# line, then a blank line, as virsh does, and with --state-running the running ones alone; each list first counts down
# the guests whose shutdown came (NAME.left), one at 0 off. domstate NAME: its state ("shut off" for off), then a blank
# line; rc 1 for no such guest. shutdown NAME: a running one starts its countdown from NAME.stops (once); else rc 1,
# virsh's error. dompmsuspend NAME --target disk: a running one without NAME.nosuspend (a guest agent that refuses) starts
# its hibernation, which ends, as a list or a domstate of it counts it down, after NAME.hstops of them (2; never: it
# does not power off);
# else rc 1. start NAME: a shut off one runs again. An id (NAME.id, of a running guest) or a UUID (NAME.uuid) stands for
# its guest in each of them, and before a guest of that very name, as virsh looks a domain up; domname takes those alone
# (libvirt 12.3's VIRSH_BYID|VIRSH_BYUUID): the guest's name, or rc 1 for a name
FAKEVIRSH='V=$T/vm by=
for f in "$V"/*.id "$V"/*.uuid; do
	[ -f "$f" ] && [ "$(cat "$f")" = "${2-}" ] || continue
	by=${f##*/}
	by=${by%.*}
	case $f in *.id) [ "$(cat "$V/$by.state")" = off ] || break ;; *) break ;; esac
	by=
done
[ -z "$by" ] || { c=$1; shift 2; set -- "$c" "$by" "$@"; }
case $1 in
domname)
	[ -n "$by" ] || { echo "error: failed to get domain $2" >&2; exit 1; }
	printf "%s\n\n" "$by"
	;;
list)
	for f in "$V"/*.state; do
		[ -f "$f" ] || continue
		g=${f##*/}
		g=${g%.state}
		if [ -f "$V/$g.hleft" ]; then
			n=$(cat "$V/$g.hleft")
			case $n in never) ;; *) n=$((n - 1)); echo "$n" > "$V/$g.hleft"; [ "$n" -gt 0 ] || echo off > "$f" ;; esac
		fi
		if [ -f "$V/$g.left" ]; then
			n=$(cat "$V/$g.left")
			case $n in never) ;; *) n=$((n - 1)); echo "$n" > "$V/$g.left"; [ "$n" -gt 0 ] || echo off > "$f" ;; esac
		fi
		s=$(cat "$f")
		[ "$s" != off ] || continue
		case " $* " in *" --state-running "*) [ "$s" = running ] || continue ;; esac
		[ -e "$V/$g.autostart" ] || echo "$g"
	done
	echo
	;;
domstate)
	if [ -f "$V/$2.hleft" ]; then
		n=$(cat "$V/$2.hleft")
		case $n in never) ;; *) n=$((n - 1)); echo "$n" > "$V/$2.hleft"; [ "$n" -gt 0 ] || echo off > "$V/$2.state" ;; esac
	fi
	s=$(cat "$V/$2.state" 2> /dev/null) || { echo "error: failed to get domain $2" >&2; exit 1; }
	[ "$s" != off ] || s="shut off"
	printf "%s\n\n" "$s"
	;;
shutdown)
	[ "$(cat "$V/$2.state" 2> /dev/null)" = running ] ||
		{ echo "error: Requested operation is not valid: domain is not running" >&2; exit 1; }
	[ -f "$V/$2.left" ] || cp "$V/$2.stops" "$V/$2.left"
	echo "Domain $2 is being shutdown"
	;;
dompmsuspend)
	[ "$3 $4" = "--target disk" ] || exit 1
	[ "$(cat "$V/$2.state" 2> /dev/null)" = running ] && [ ! -e "$V/$2.nosuspend" ] ||
		{ echo "error: Guest agent is not responding" >&2; exit 1; }
	[ -f "$V/$2.hleft" ] || { cat "$V/$2.hstops" 2> /dev/null || echo 2; } > "$V/$2.hleft"
	echo "Domain $2 successfully suspended"
	;;
start)
	[ "$(cat "$V/$2.state" 2> /dev/null)" = off ] || { echo "error: domain is already running" >&2; exit 1; }
	rm -f "$V/$2.hleft" "$V/$2.left"
	echo running > "$V/$2.state"
	echo "Domain $2 started"
	;;
*) exit 1 ;;
esac'

has() { grep -q -- "$2" "$1"; }
# logs BRE: the log has a line "<UTC time> BRE…"
logs() { grep -q -- "^$TIME $1" "$LOG" 2> /dev/null || { echo "    log: $(cat "$LOG" 2> /dev/null)"; return 1; }; }
# guest NAME autostart|manual [STOPS]: a running guest; STOPS (default 1) the lists after its shutdown up to the one
# that finds it off, never: it ignores the shutdown
guest() {
	echo running > "$T/vm/$1.state"
	[ "$2" != autostart ] || : > "$T/vm/$1.autostart"
	echo "${3:-1}" > "$T/vm/$1.stops"
}
# world: no guest; virsh the fake, logger a stub, flock the real one; $TW_PROC/self the real /proc/self (proc_stat's
# own stat, the worker's announcement)
world() {
	mkdir -p "$T/vm" "$TW_RUN/toweros"
	rm -f "$T/vm/"*
	ln -sfn /proc/self "$TW_PROC/self"
	stub virsh "$FAKEVIRSH"
	stub logger
	passthru flock
}
# rb ARGS…: tower-reboot ARGS…, its worker in this process (TW_RB_FOREGROUND=1); rc in $rc, its stdout and stderr in
# $T/work/out and err
rb() {
	TW_RB_FOREGROUND=1 sh "$RB" "$@" > "$T/work/out" 2> "$T/work/err"
	rc=$?
}
# refused BRE: rc 2, "tower-reboot: …BRE" on stderr and logged ("refused: …BRE", logger and the log), no virsh, no
# reboot, the pid file empty: nothing done
refused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "^tower-reboot: .*$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	called_like "^logger -t tower-reboot refused: .*$1" || { echo "    logger: $(grep '^logger' "$T/calls")"; _ok=1; }
	logs "refused: .*$1" || _ok=1
	not called_like '^virsh' || { echo '    virsh ran'; _ok=1; }
	not called_like '^reboot' || { echo '    rebooted'; _ok=1; }
	[ ! -s "$PIDF" ] || { echo "    pid file: $(cat "$PIDF")"; _ok=1; }
	return $_ok
}
# usage_refused BRE: rc 2, "tower-reboot: …BRE" or the usage on stderr, nothing run, nothing logged
usage_refused() {
	_ok=0
	eq "$rc" 2 || _ok=1
	has "$T/work/err" "$1" || { echo "    stderr: $(cat "$T/work/err")"; _ok=1; }
	not called_like '^logger' || { echo '    logged'; _ok=1; }
	[ ! -e "$LOG" ] || { echo "    log: $(cat "$LOG")"; _ok=1; }
	not called_like '^virsh' || { echo '    virsh ran'; _ok=1; }
	not called_like '^reboot' || { echo '    rebooted'; _ok=1; }
	return $_ok
}
# rebooted: the worker's reboot came, after its log line, its pid file marked; then its wait of the shutdown, 420 s,
# which this reboot (a stub) never ends: logged. rc 0 (its rc, in the foreground)
rebooted() {
	_ok=0
	eq "$rc" 0 || _ok=1
	in_order '^reboot -n$' '^sleep 420$' || { echo "    calls: $(tr '\n' '|' < "$T/calls")"; _ok=1; }
	logs 'rebooting$' || _ok=1
	logs 'the reboot did not happen within 420 s: the guests it stopped stay off$' || _ok=1
	has "$PIDF" ' rebooting$' || { echo "    pid file: $(cat "$PIDF")"; _ok=1; }
	return $_ok
}
# not_rebooted BRE: rc 1, no reboot, the log's line "not rebooting: …BRE", the pid file left with no mark
not_rebooted() {
	_ok=0
	eq "$rc" 1 || _ok=1
	not called_like '^reboot' || { echo '    rebooted'; _ok=1; }
	logs "not rebooting: $1" || _ok=1
	not has "$PIDF" ' rebooting$' || { echo "    pid file: $(cat "$PIDF")"; _ok=1; }
	return $_ok
}
no_destroy() { not called_like '^virsh destroy' || { echo "    calls: $(grep '^virsh' "$T/calls" | tr '\n' '|')"; return 1; }; }

# waiting: a worker armed in the background (TW_RB_FOREGROUND=1, &) whose guest g2 ignores its shutdown: every sleep a
# real 0.2 s, the uptime still, so it waits until it is canceled or killed. W its pid, its /proc dir in $TW_PROC (as on
# the host), once its pid file names it and g2 has its shutdown; rc 1 when that does not come within 5 s
W=
# shellcheck disable=SC2034 # read by harness.sh's trap
HARNESS_AT_EXIT='[ -z "$W" ] || kill -9 "$W" 2> /dev/null'
waiting() {
	guest g2 manual never
	stub sleep "exec '$SLEEP_BIN' 0.2"
	TW_RB_FOREGROUND=1 sh "$RB" "$@" > "$T/work/bg.out" 2> "$T/work/bg.err" &
	W=$!
	procpid "$W"
	_n=0
	until [ "$(cut -d' ' -f1 "$PIDF" 2> /dev/null)" = "$W" ] && called 'virsh shutdown g2'; do
		[ "$_n" -lt 50 ] || { echo "    no worker armed: $(cat "$T/work/bg.err")"; return 1; }
		"$SLEEP_BIN" 0.1
		_n=$((_n + 1))
	done
}
# end_bg: the background worker killed (if still alive) and reaped; its rc in $wrc
end_bg() {
	kill -9 "$W" 2> /dev/null
	wait "$W" 2> /dev/null
	wrc=$?
	W=
}

# ================================================================ the worker
t rb_no_guests_reboots
world
guest g3 manual
echo off > "$T/vm/g3.state" # defined, not running: none of its business
rb
check 'rebooted at once' rebooted
check '...one line on stdout, armed, naming the log' eq "$(cat "$T/work/out")" \
	"armed (pid $(cut -d' ' -f1 "$PIDF")): stopping the guests without autostart (at most 600 s), then rebooting; log: $LOG"
check '...nothing on stderr' eq "$(cat "$T/work/err")" ''
check '...the guests listed once, active and without autostart' eq "$(grep -c '^virsh' "$T/calls")" 1
check '...as virsh list --name --no-autostart' called 'virsh list --name --no-autostart'
check '...no shutdown' not called_like '^virsh shutdown'
check '...logged: armed, none runs, rebooting, the wait in that order' \
	eq "$(sed "s/^$TIME //" "$LOG" | sed 's/(pid [0-9]*)/(pid P)/')" "armed (pid P): stopping the guests without autostart (at most 600 s), then rebooting; log: $LOG
no guest without autostart runs
rebooting
the reboot did not happen within 420 s: the guests it stopped stay off"
check '...each line through logger -t tower-reboot too' eq "$(grep -c '^logger -t tower-reboot ' "$T/calls")" 4
check '...the pid file: PID START SINCE rebooting' grep -q "^[0-9][0-9]* [0-9][0-9]* $TIME rebooting\$" "$PIDF"
check '...no time passed before the reboot: only its wait' eq "$(uptime_s)" 480

t rb_stops_non_autostart_then_reboots
world
guest g2 manual 2
rb
check 'rebooted' rebooted
check '...g2 got its shutdown, once' eq "$(ncalls '^virsh shutdown')" 1
check '...as virsh shutdown g2' called 'virsh shutdown g2'
check '...its state read, then the polls until it was off, then the reboot' \
	in_order '^virsh list ' '^virsh domstate g2$' '^virsh shutdown g2$' '^sleep 5$' '^virsh list ' '^sleep 5$' '^virsh list ' '^reboot -n$' \
	'^sleep 420$'
check '...three lists' eq "$(ncalls '^virsh list ')" 3
check '...10 s passed (two polls of 5 s), then the 420 s wait' eq "$(uptime_s)" 490
check '...logged: its shutdown' logs 'shutdown sent to g2 (no autostart)$'
check '...logged: every guest off' logs 'every guest without autostart is off$'
check '...no destroy' no_destroy

t rb_autostart_left_alone
# an autostart guest, which the reboot's libvirt-guests stops as before, gets nothing from tower-reboot
world
guest g1 autostart
guest g2 manual
rb
check 'rebooted' rebooted
check '...g2 got its shutdown' called 'virsh shutdown g2'
check '...g1, autostart, none' not called_like '^virsh .*g1'
check '...no destroy' no_destroy

t rb_guest_ignores_acpi
# a guest that never stops: no reboot at the timeout, and never a destroy
world
guest g1 autostart
guest g2 manual never
rb
check 'not rebooted' not_rebooted 'g2 still runs after 600 s$'
check '...one shutdown, never sent again' eq "$(ncalls '^virsh shutdown')" 1
check '...no destroy' no_destroy
check '...600 s passed on the uptime' eq "$(uptime_s)" 660
check '...polled every 5 s: 121 lists' eq "$(ncalls '^virsh list ')" 121
check '...nothing on stderr' eq "$(cat "$T/work/err")" ''

t rb_two_stop_one_stays
# two guests without autostart: each gets its shutdown; one stays, and no reboot comes; its line names it alone
world
guest g2 manual 1
guest g3 manual never
rb
check 'not rebooted' not_rebooted 'g3 still runs after 600 s$'
check '...both got a shutdown' in_order '^virsh shutdown g2$'
check '...g3 too' called 'virsh shutdown g3'
check '...g2 is not named' not grep -q 'not rebooting: g2' "$LOG"

t rb_paused_guest_blocks
# a paused or pmsuspended guest without autostart is active: the reboot's libvirt-guests would shut it down and destroy
# it 180 s on. tower-reboot neither shuts it down nor wakes it: it holds the reboot, said at once and at the timeout,
# with its state (virsh domstate's word)
world
guest g1 autostart
guest g2 manual 1
guest g3 manual
echo paused > "$T/vm/g3.state"
guest g4 manual
echo pmsuspended > "$T/vm/g4.state"
rb
check 'not rebooted' not_rebooted 'g3 is paused after 600 s$'
check '...g4 named too, with its state' logs 'not rebooting: g4 is pmsuspended after 600 s$'
check '...no shutdown sent to either' not called_like '^virsh shutdown g[34]'
check '...nothing that would wake or stop one' not called_like '^virsh \(resume\|dompmwakeup\|start\|suspend\|destroy\) '
check '...no destroy' no_destroy
check '...said at once, once each' eq "$(grep -c ' is paused: no shutdown sent' "$LOG") $(grep -c ' is pmsuspended: no shutdown sent' "$LOG")" '1 1'
check '...in its words' logs 'g3 is paused: no shutdown sent (tower-reboot neither stops nor wakes a guest); the reboot waits for it$'
check '...g2, running, got its shutdown and is not named' eq "$(ncalls '^virsh shutdown g2$') $(grep -c 'not rebooting: g2' "$LOG")" '1 0'
check '...the whole 600 s waited (it may be resumed meanwhile)' eq "$(uptime_s)" 660
check '...nothing on stderr' eq "$(cat "$T/work/err")" ''

t rb_paused_resumed_meanwhile
# a paused guest resumed while the worker waits is running: it gets its shutdown, and the reboot comes once it is off
world
guest g3 manual
echo paused > "$T/vm/g3.state"
stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + $1)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
[ -e "$T/work/resumed" ] || { : > "$T/work/resumed"; echo running > "$T/vm/g3.state"; }'
rb
check 'rebooted' rebooted
check '...said paused first' logs 'g3 is paused: no shutdown sent'
check '...then its shutdown, once' eq "$(ncalls '^virsh shutdown g3$')" 1
check '...after the poll that found it running' in_order '^sleep 5$' '^virsh domstate g3$' '^virsh shutdown g3$' '^reboot -n$'
check '...two polls of 5 s, then the 420 s wait' eq "$(uptime_s)" 490
check '...no destroy' no_destroy

t rb_started_meanwhile
# a guest without autostart started while the worker waits gets its shutdown too, and the reboot waits for it
world
guest g2 manual 2
stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + $1)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
[ -e "$T/vm/g4.state" ] || { echo running > "$T/vm/g4.state"; echo 1 > "$T/vm/g4.stops"; }'
rb
check 'rebooted' rebooted
check '...g4, started meanwhile, got its shutdown after g2' in_order '^virsh shutdown g2$' '^virsh shutdown g4$' '^reboot -n$'

t rb_restarted_meanwhile
# a guest that went off and is started again while the worker waits for another one gets its shutdown again: only one
# still going down is left alone
world
guest g2 manual 1
guest g3 manual 5
stub virsh 'if [ "$1" = list ]; then
	echo x >> "$T/work/lists"
	[ "$(wc -l < "$T/work/lists")" -ne 3 ] || { rm "$T/vm/g2.left"; echo running > "$T/vm/g2.state"; }
fi
'"$FAKEVIRSH"
rb
check 'rebooted' rebooted
check '...g2, started again, got a second shutdown' eq "$(ncalls '^virsh shutdown g2$')" 2
check '...g3, still going down, one alone' eq "$(ncalls '^virsh shutdown g3$')" 1
check '...logged: every guest off' logs 'every guest without autostart is off$'

t rb_shutdown_fails_retried
# a shutdown virsh refuses is said, and sent again at the next poll
world
guest g2 manual 1
stub virsh '[ "$1" != shutdown ] || [ -e "$T/work/once" ] || { : > "$T/work/once"; echo "error: a transient one" >&2; exit 1; }
'"$FAKEVIRSH"
rb
check 'rebooted' rebooted
check '...two shutdowns: the failed one, then again' eq "$(ncalls '^virsh shutdown g2$')" 2
check '...the failure logged with its rc and its error' logs 'virsh shutdown g2 failed (rc 1): error: a transient one$'

t rb_list_fails
# a list that fails tells nothing: no reboot at the timeout, said
world
stub virsh 'exit 3'
rb --stop-timeout 10
check 'not rebooted' not_rebooted 'cannot list the guests (virsh list rc 3) after 10 s$'

# a virsh call that hangs (a stuck libvirtd) is ended at its bound, TW_RB_VIRSH_S (30 s; 1 here), by busybox's timeout:
# rc 143, its TERM
TW_RB_VIRSH_S=1
export TW_RB_VIRSH_S

t rb_list_hangs
# a list that hangs is a list that failed, and the time it hung counts toward the deadline: one that held the uptime
# 30 s ends the worker at once, past its 10 s, with no nap
world
stub virsh 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + 30)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
exec "'"$SLEEP_BIN"'" 5'
rb --stop-timeout 10
check 'not rebooted' not_rebooted 'cannot list the guests (virsh list rc 143) after 10 s$'
check '...one list, the hung one' eq "$(ncalls '^virsh list ')" 1
check '...no nap after it' not called_like '^sleep 5$'

t rb_domstate_hangs
# a domstate that hangs is a state not known: no shutdown, and it holds the reboot as one it cannot read
world
guest g2 manual
stub virsh '[ "$1" != domstate ] || exec "'"$SLEEP_BIN"'" 5
'"$FAKEVIRSH"
rb --stop-timeout 10
check 'not rebooted' not_rebooted 'g2 is unknown (virsh domstate rc 143) after 10 s$'
check '...said at once' logs 'g2 is unknown (virsh domstate rc 143): no shutdown sent'
check '...no shutdown' not called_like '^virsh shutdown'

t rb_shutdown_hangs
# a shutdown that hangs is one that failed, logged: the guest stays listed, its shutdown is sent again at each poll,
# and the wait goes on to its deadline
world
guest g2 manual never
stub virsh '[ "$1" != shutdown ] || exec "'"$SLEEP_BIN"'" 5
'"$FAKEVIRSH"
rb --stop-timeout 10
check 'not rebooted' not_rebooted 'g2 still runs after 10 s$'
check '...each failure logged' logs 'virsh shutdown g2 failed (rc 143)'
check '...sent at each of the three polls' eq "$(ncalls '^virsh shutdown g2$')" 3
check '...the wait ran to its deadline' eq "$(uptime_s)" 70
t rb_hibernate_restart_bounded_after_the_trap
# the reboot fails once the worker ignores its signals (and holds the stick lock): the hibernated guest's start, a virsh
# call that hangs, ends at its bound all the same, 1 s here, not when it ends by itself (5 s)
world
guest g1 manual
echo 1 > "$T/vm/g1.hstops"
stub reboot 'exit 1'
stub virsh '[ "$1" != start ] || exec "'"$SLEEP_BIN"'" 5
'"$FAKEVIRSH"
t0=$(date +%s)
rb --hibernate g1
t1=$(date +%s)
check 'the reboot failed: rc 1' eq "$rc" 1
check '...logged' logs 'not rebooting: the reboot failed (rc 1)$'
check '...the start failed at its bound' logs 'virsh start g1 failed (rc 143)'
check '...within 3 s' [ $((t1 - t0)) -lt 3 ]

unset TW_RB_VIRSH_S

t rb_switch_while_waiting
# a live switch made while the worker waits: under the stick lock, just before the reboot, it is checked again
world
guest g2 manual 1
stub virsh '[ "$1" != shutdown ] || { mkdir -p "$TW_RUN/toweros/switch"; echo toweros-20261208.1 > "$TW_RUN/toweros/switch/id"; }
'"$FAKEVIRSH"
rb
check 'not rebooted' not_rebooted 'an unfinished switch is pending (toweros-20261208.1)'

t rb_reboot_fails
world
stub reboot 'exit 4'
rb
check 'a reboot that fails: rc 1' eq "$rc" 1
check '...it was tried' called 'reboot -n'
check '...said' logs 'not rebooting: the reboot failed (rc 4)$'

t rb_reboot_holds_the_stick_lock
# the reboot comes with the stick lock held (fd 9): no stick writer begins between the checks and the reboot, nor
# while the worker waits the shutdown out (its sleep of 420 s), and no other tower-reboot (the run's lock)
world
HELD='flock -n "$TW_RUN/toweros/stick.lock" true && echo free || echo held
flock -n "$TW_RUN/toweros/reboot.pid" true && echo free || echo held'
stub reboot "{ $HELD; } > \"\$T/work/lock\""
stub sleep "{ $HELD; } > \"\$T/work/lock.\$1\""
rb
check 'rebooted' rebooted
check '...the stick lock and the run'"'"'s held over it' eq "$(tr '\n' ' ' < "$T/work/lock")" 'held held '
check '...and while the worker waits the shutdown out' eq "$(tr '\n' ' ' < "$T/work/lock.420")" 'held held '

# the stick lock taken by another writer while the guests stop (by g2's shutdown, on fd 7, an open of the lock that this
# shell, the worker and virsh share): a brief holder (the monthly tower-stick-check, a bless rename) is waited out, a
# try each second, up to 10 s
t rb_stick_lock_brief_holder
world
guest g2 manual 1
exec 7> "$TW_RUN/toweros/stick.lock"
stub virsh '[ "$1" != shutdown ] || flock -n 7
'"$FAKEVIRSH"
stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; u=$((u + $1)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
[ "$1" != 1 ] || { echo x >> "$T/work/naps"; [ "$(wc -l < "$T/work/naps")" -lt 2 ] || flock -u 7; }'
rb
exec 7>&-
check 'a holder that lets go after 2 s: rebooted' rebooted
check '...after two tries a second apart' eq "$(ncalls '^sleep 1$')" 2
check '...the lock taken, then the reboot' in_order '^flock -n 7$' '^sleep 1$' '^reboot -n$'

t rb_stick_lock_held_past_bound
world
guest g2 manual 1
exec 7> "$TW_RUN/toweros/stick.lock"
stub virsh '[ "$1" != shutdown ] || flock -n 7
'"$FAKEVIRSH"
rb
exec 7>&-
check 'a holder past 10 s: not rebooted' not_rebooted 'another stick writer is running$'
check '...after 10 waits of 1 s' eq "$(ncalls '^sleep 1$')" 10

t rb_poll_knob
world
guest g2 manual 2
TW_RB_POLL_S=7
export TW_RB_POLL_S
rb
unset TW_RB_POLL_S
check 'rebooted' rebooted
check '...TW_RB_POLL_S: polls of 7 s' eq "$(ncalls '^sleep 7$')" 2

t rb_hibernate_then_reboot
# a hibernated guest gets dompmsuspend, never a shutdown, autostart or not (hibernated beside the stop of a guest
# without autostart): the reboot waits until it is shut off, and then comes, and nothing is destroyed
world
guest g1 autostart
guest 'g 4' manual
guest g3 manual 2
rb --hibernate g1 --hibernate 'g 4'
check 'rebooted' rebooted
check '...g1 and "g 4" hibernated to disk, once each' eq "$(ncalls '^virsh dompmsuspend')" 2
check '...as virsh dompmsuspend g1 --target disk' called 'virsh dompmsuspend g1 --target disk'
check '...the name with a space whole' called 'virsh dompmsuspend g 4 --target disk'
check '...neither got a shutdown' not called_like '^virsh shutdown g1\|^virsh shutdown g 4'
check '...g3, a plain guest without autostart, did' called 'virsh shutdown g3'
check '...the hibernations came before the reboot' in_order '^virsh dompmsuspend g1 ' '^reboot -n$'
check '...logged' logs 'hibernation sent to g1'
check '...and that every one is off' logs 'every hibernated guest is off$'
check '...no destroy' no_destroy

t rb_hibernate_refused_falls_back
# a guest whose suspend-to-disk fails at once (no guest agent, or one that refuses) takes the plain path: an autostart
# guest is left to the reboot's libvirt-guests, one without gets its shutdown
world
guest g1 autostart
guest g2 manual
: > "$T/vm/g1.nosuspend"
: > "$T/vm/g2.nosuspend"
rb --hibernate g1 --hibernate g2
check 'rebooted' rebooted
check '...both tried' eq "$(ncalls '^virsh dompmsuspend')" 2
check '...the failure logged, with the error virsh gave' logs 'virsh dompmsuspend g1 failed (rc 1): .*Guest agent'
check '...g1, autostart: nothing more' not called_like '^virsh shutdown g1'
check '...g2 shut down' called 'virsh shutdown g2'
check '...no destroy' no_destroy

t rb_hibernate_timeout_no_reboot
# a guest not shut off 300 s after its dompmsuspend: no reboot, said; it is still running, so nothing is started
world
guest g1 autostart
echo never > "$T/vm/g1.hstops"
rb --hibernate g1
check 'not rebooted' not_rebooted 'g1 did not hibernate within 300 s$'
check '...300 s passed on the uptime' eq "$(uptime_s)" 360
check '...no start of a guest still up' not called_like '^virsh start'
check '...no shutdown, no destroy' not called_like '^virsh shutdown\|^virsh destroy'

t rb_hibernate_not_running
# a named guest that is not running has nothing to hibernate: said, and the plain rules apply to it
world
guest g1 manual
echo off > "$T/vm/g1.state"
rb --hibernate g1
check 'rebooted' rebooted
check '...said' logs 'g1 is shut off: nothing to hibernate'
check '...no dompmsuspend' not called_like '^virsh dompmsuspend'

t rb_hibernate_unknown_refused
# a guest that is not a defined domain: refused at the arming, nothing done
world
guest g1 manual
rb --hibernate g1 --hibernate nosuch
check 'refused: rc 2' eq "$rc" 2
check '...said' has "$T/work/err" '^tower-reboot: --hibernate nosuch: not a defined domain'
check '...logged' logs 'refused: --hibernate nosuch: not a defined domain'
check '...nothing hibernated, stopped or rebooted' not called_like '^virsh dompmsuspend\|^virsh shutdown\|^reboot'
check '...the pid file empty' not test -s "$PIDF"

# virsh takes a guest's id or UUID for its name, the worker matches names alone: a guest hibernated by its id would never
# be started again on a give-up (and its id ends with its run, so that it never reads as off)
for a in 3 5f0c1d2e-0000-4000-8000-000000000001; do
	t "rb_hibernate_by_id_refused[$a]"
	world
	guest 'win 11' autostart
	echo 3 > "$T/vm/win 11.id"
	echo 5f0c1d2e-0000-4000-8000-000000000001 > "$T/vm/win 11.uuid"
	rb --hibernate "$a"
	check 'refused: rc 2' eq "$rc" 2
	check '...said, with the name to give' has "$T/work/err" \
		"^tower-reboot: --hibernate $a: an id or UUID of the guest 'win 11': give its name (--hibernate 'win 11')\$"
	check '...logged' logs "refused: --hibernate $a: an id or UUID"
	check '...nothing hibernated, stopped or rebooted' not called_like '^virsh dompmsuspend\|^virsh shutdown\|^reboot'
	check '...the pid file empty' not test -s "$PIDF"
done

t rb_hibernate_name_of_digits
# a guest may be named with digits: its name is a name, whether its own id is that number, another or none
for i in 3 8 ''; do
	world
	guest 3 autostart
	[ -z "$i" ] || echo "$i" > "$T/vm/3.id"
	: > "$T/calls"
	rm -f "$LOG"
	rb --hibernate 3
	check "[id ${i:-none}] rebooted" rebooted
	check "[id ${i:-none}] hibernated" called 'virsh dompmsuspend 3 --target disk'
	check "[id ${i:-none}] seen off" logs 'every hibernated guest is off$'
done
# ...but not while it is another guest's id, which virsh would act on
world
guest 3 autostart
guest g1 autostart
echo 3 > "$T/vm/g1.id"
: > "$T/calls"
rb --hibernate 3
check "another guest's id: refused" eq "$rc" 2
check '...said' has "$T/work/err" "an id or UUID of the guest 'g1'"
check '...nothing hibernated' not called_like '^virsh dompmsuspend'

t rb_hibernate_name_check_hangs
# the name's check is bounded as every virsh call, and one that does not answer is no pass
world
guest g1 autostart
stub virsh '[ "$1" != domname ] || exec "'"$SLEEP_BIN"'" 5
'"$FAKEVIRSH"
TW_RB_VIRSH_S=1
export TW_RB_VIRSH_S
rb --hibernate g1
unset TW_RB_VIRSH_S
check 'refused: rc 2' eq "$rc" 2
check '...said with the rc' has "$T/work/err" '--hibernate g1: cannot tell whether it is a name (virsh domname rc 143)'

t rb_hibernate_giveup_restarts
# the worker gives up after it hibernated a guest (g2 ignores its shutdown): the hibernated guest, shut off by then, is
# started again, so that it resumes instead of staying down; one that was stopped stays off
world
guest g1 manual
guest g2 manual never
guest g3 manual
rb --hibernate g1 --stop-timeout 10
check 'not rebooted' not_rebooted 'g2 still runs after 10 s$'
check '...g1 started again' called 'virsh start g1'
check '...logged' logs 'started g1 (hibernated'
check '...g3, stopped, left off' not called_like '^virsh start g3'
check '...no destroy' no_destroy

t rb_hibernate_cancel_restarts
# --cancel, before the reboot: the hibernated guest is started before the worker ends
world
guest g1 manual
echo 1 > "$T/vm/g1.hstops"
waiting --hibernate g1 || bad 'the worker did not arm'
rb --cancel
check 'canceled: rc 0' eq "$rc" 0
end_bg
check '...ended by its TERM (143)' eq "$wrc" 143
check '...g1 started again' called 'virsh start g1'
check '...logged' logs 'started g1 (hibernated'

t rb_hibernate_usage
world
rb --hibernate
check 'a flag without its guest: the usage' usage_refused '^usage: tower-reboot'
rb --hibernate ''
check '...an empty name too' usage_refused '^usage: tower-reboot'

t rb_hibernate_giveup_waits
# a give-up while a guest is still going down: it is waited for (to its 300 s), then started again
world
guest g1 manual
echo 6 > "$T/vm/g1.hstops"
guest g2 manual never
rb --hibernate g1 --stop-timeout 10
check 'not rebooted' not_rebooted 'g2 still runs after 10 s$'
check '...g1 started again once off' in_order '^virsh domstate g1$' '^virsh start g1$'
check '...logged' logs 'started g1 (hibernated'

t rb_hibernate_cancel_names_left
# --cancel does not wait for a guest still going down: it is named as left hibernating, in the log and on stdout
world
guest g1 manual
echo never > "$T/vm/g1.hstops"
waiting --hibernate g1 || bad 'the worker did not arm'
w1=$W
rb --cancel
check 'canceled: rc 0' eq "$rc" 0
end_bg
check '...the first line, as ever' eq "$(sed -n 1p "$T/work/out")" "canceled: pid $w1 ended before its reboot"
check '...then g1, left hibernating' grep -q '^g1 is running: left hibernating' "$T/work/out"
check '...logged' logs 'g1 is running: left hibernating'
check '...not started' not called_like '^virsh start'

t rb_hibernate_stops_again
# a guest without autostart started while the hibernation went on gets its shutdown before the reboot
world
guest g1 manual
stub virsh '[ "$1" != domstate ] || [ "$2" != g1 ] || [ ! -f "$T/vm/g1.hleft" ] || [ -e "$T/vm/g3.state" ] || {
	echo running > "$T/vm/g3.state"; echo 1 > "$T/vm/g3.stops"; }
'"$FAKEVIRSH"
rb --hibernate g1
check 'rebooted' rebooted
check '...g3 got its shutdown before it' in_order '^virsh shutdown g3$' '^reboot -n$'

t rb_hibernate_undefined_unreadable
# a libvirtd that does not answer is no "not a defined domain"
world
stub virsh 'exit 3'
rb --hibernate g1
check 'refused: rc 2' eq "$rc" 2
check '...said with the rc' has "$T/work/err" 'cannot tell whether it is a defined domain (virsh domstate rc 3)'

# ================================================================ the refusals: nothing done
t rb_stick_lock_refuses
world
exec 7> "$TW_RUN/toweros/stick.lock"
flock -n 7
rb
exec 7>&-
check 'the stick lock held: refused' refused 'another stick writer is running$'

t rb_switch_pending_refuses
world
mkdir -p "$TW_RUN/toweros/switch"
echo toweros-20261208.1 > "$TW_RUN/toweros/switch/id"
: > "$TW_RUN/toweros/switch/applied"
rb
check 'a switch pending: refused with its line' \
	refused 'a switch is pending (toweros-20261208.1): tower-config confirm keeps it; no timer: reboot to end it$'

t rb_twin_refuses
world
fx_entry toweros-20261201.1.conf 'title x'
fx_entry toweros-20261201.1.conf.tmp 'title x'
rb
check 'refused: rc 2' eq "$rc" 2
check '...the twin said, as gen_twins_said says it' has "$T/work/err" \
	'^tower-reboot: a twin on the stick, nothing written: loader/entries/toweros-20261201\.1\.conf\.tmp holds the very bytes'
check '...logged' logs 'refused: a twin on the stick'
check '...no virsh' not called_like '^virsh'
check '...no reboot' not called_like '^reboot'

# a trial boot that bless has not judged yet (its trial file, no bless-done, no hold): the guests' stop may outlast
# bless's deadline (600 s), and a hibernated autostart guest is off at once: bless would mark the trial bad for it, and
# reboot under a guest tower-reboot never forces off (R200)
T_N=toweros-20261208.2+2-1.conf
t rb_trial_unjudged_refuses
world
guest g1 autostart
guest g2 manual
echo "$T_N" > "$TW_RUN/toweros/trial"
rb
check 'refused, with why, when to run it again and the way out' refused \
	"this boot is a trial ($T_N) that bless has not judged yet: it does within about ten minutes of the boot; run tower-reboot again then (a plain reboot works now, and costs the trial one of its tries)\$"
: > "$T/calls"
rm "$LOG"
rb --hibernate g1 --stop-timeout 10
check '...and with its options, before any guest is asked for' refused 'this boot is a trial'
rb --status
check '...--status as ever' eq "$rc $(sed -n 1p "$T/work/out")" '0 idle'
rb --cancel
check '...--cancel too' eq "$rc $(cat "$T/work/err")" '2 tower-reboot: nothing is armed'

for k in bless-done hold cmdline-hold; do
	t "rb_trial_judged_$k"
	# judged (blessed, or left up unblessed: bless-done), or held, which no judge acts on: armed as on any boot
	world
	echo "$T_N" > "$TW_RUN/toweros/trial"
	case $k in cmdline-hold) fx_cmdline 'quiet toweros.hold' ;; *) : > "$TW_RUN/toweros.$k" ;; esac
	rb
	check 'rebooted' rebooted
done

t rb_second_refuses
world
waiting || bad 'the worker did not arm'
p1=$(cat "$PIDF")
rb
check 'a second: rc 2' eq "$rc" 2
check '...said, naming the first and how to end it' has "$T/work/err" \
	"^tower-reboot: another tower-reboot is armed (pid $W since $TIME): tower-reboot --cancel ends it\$"
check '...logged' logs "refused: another tower-reboot is armed (pid $W since "
check '...the first one still waits' alive "$W"
check '...its pid file as it was' eq "$(cat "$PIDF")" "$p1"
check '...no reboot' not called_like '^reboot'
end_bg

t rb_timeout_bounds
for s in 5 9 3601 4000 '' x10 10s -1 0010x; do
	world
	rb --stop-timeout "$s"
	check "--stop-timeout '$s' refused" usage_refused "^tower-reboot: --stop-timeout $s: give whole seconds from 10 to 3600\$"
done
for a in '--stop-timeout' '--stop-timeout 10 x' '--status x' '--cancel x' '--bogus' 'x' '--worker 600'; do
	world
	# shellcheck disable=SC2086 # the words
	rb $a
	check "'$a': the usage" usage_refused '^usage: tower-reboot \[--hibernate GUEST\]… \[--stop-timeout SECS\] | --status | --cancel$'
done

t rb_timeout_least
world
guest g2 manual never
rb --stop-timeout 10
check '10 s, the least, taken' not_rebooted 'g2 still runs after 10 s$'
check '...10 s passed' eq "$(uptime_s)" 70

t rb_timeout_most
world
rb --stop-timeout 3600
check '3600 s, the most, taken' rebooted
check '...said' has "$T/work/out" '(at most 3600 s)'

# ================================================================ --status, --cancel
t rb_status_idle_and_armed
world
rb --status
check 'idle: rc 0' eq "$rc" 0
check '...one line, idle (no log yet)' eq "$(cat "$T/work/out")" idle
mkdir -p "$TW_VARLOG/toweros"
for i in 1 2 3 4 5 6; do echo "2026-12-01T00:00:0${i}Z old line $i" >> "$LOG"; done
waiting || bad 'the worker did not arm'
rb --status
check 'armed: rc 0' eq "$rc" 0
check '...armed PID since TIME' grep -qx "armed $W since $TIME" "$T/work/out"
check '...first' grep -q "^armed $W since " "$T/work/out"
check '...then the log'"'"'s last 5 lines' eq "$(sed 1d "$T/work/out")" "$(tail -n 5 "$LOG")"
check '...which hold the worker'"'"'s' has "$T/work/out" 'shutdown sent to g2 (no autostart)$'
check '...and no older than the last 5' not has "$T/work/out" 'old line [12]$'
end_bg
rb --status
check 'a worker killed (its line left): idle' eq "$(sed -n 1p "$T/work/out")" idle
echo "$$ 1 2026-12-01T00:00:00Z" > "$PIDF"
procpid $$
rb --status
check 'a live pid of another start time: idle' eq "$(sed -n 1p "$T/work/out")" idle

t rb_cancel_while_waiting
world
waiting || bad 'the worker did not arm'
w1=$W
rb --cancel
check 'canceled: rc 0' eq "$rc" 0
check '...said' eq "$(cat "$T/work/out")" "canceled: pid $W ended before its reboot"
check '...the worker gone' gone "$W"
end_bg
check '...ended by its TERM (143)' eq "$wrc" 143
check '...no reboot' not called_like '^reboot'
check '...logged by the worker' logs 'canceled by SIGTERM: not rebooting$'
check '...its pid file left with no mark' grep -q "^$w1 [0-9]* $TIME\$" "$PIDF"
check '...no destroy' no_destroy
rb --status
check '...then idle' eq "$(sed -n 1p "$T/work/out")" idle
echo off > "$T/vm/g2.state"
rb
check '...and a new one may arm' rebooted

t rb_cancel_while_virsh_hangs
# a worker that waits on a virsh call that hangs heeds its TERM once that call ends, at its bound (TW_RB_VIRSH_S, 3 s
# here): in this process group (no detach) the call is not ended with it
world
stub virsh 'echo x > "$T/work/hung"; exec "'"$SLEEP_BIN"'" 60'
stub sleep "exec '$SLEEP_BIN' 0.2"
TW_RB_VIRSH_S=3 TW_RB_FOREGROUND=1 sh "$RB" > "$T/work/bg.out" 2> "$T/work/bg.err" &
W=$!
procpid "$W"
wait_for "$T/work/hung"
rb --cancel
check 'canceled: rc 0' eq "$rc" 0
check '...said' eq "$(cat "$T/work/out")" "canceled: pid $W ended before its reboot"
end_bg
check '...ended by its TERM (143)' eq "$wrc" 143
check '...logged by the worker' logs 'canceled by SIGTERM: not rebooting$'
check '...no reboot' not called_like '^reboot'

t rb_cancel_idle
world
rb --cancel
check 'nothing armed: rc 2' eq "$rc" 2
check '...said' eq "$(cat "$T/work/err")" 'tower-reboot: nothing is armed'

t rb_cancel_too_late
# a worker whose reboot has begun (its pid file marked, alive): too late, and no TERM sent to it
world
procpid $$
echo "$$ $(startof $$) 2026-12-01T00:00:00Z rebooting" > "$PIDF"
rb --cancel
check 'too late: rc 1' eq "$rc" 1
check '...said' eq "$(cat "$T/work/err")" "tower-reboot: too late: pid $$ has begun the reboot"

# ================================================================ detached
t rb_detached
# the worker in a session of its own (the real setsid), stdio /dev/null, the run's lock on fd 8, the stick lock on fd 9
# when it reboots; the caller says armed once its worker announced itself, and returns at once. sleep: a fraction (the
# caller's wait for the announcement) a real nap, after which $TW_PROC/PID names the pid file's pid, as /proc does on
# the host; whole seconds as the harness's
world
stub setsid 'exec "$(PATH=$REALPATH command -v setsid)" "$@"'
stub sleep "case \$1 in *.*) p=\$(cut -d' ' -f1 '$PIDF' 2> /dev/null); [ -z \"\$p\" ] || ln -sfn \"/proc/\$p\" \"\$TW_PROC/\$p\"; exec '$SLEEP_BIN' \"\$1\" ;; esac
u=\$(cut -d' ' -f1 \"\$TW_PROC/uptime\"); u=\${u%%.*}; u=\$((u + \$1)); echo \"\$u.00 \$u.00\" > \"\$TW_PROC/uptime\""
stub reboot 'cut -d" " -f6 "/proc/$PPID/stat" > "$T/work/rb.sid"
for fd in 0 1 2 8 9; do echo "$fd $(readlink "/proc/$PPID/fd/$fd")"; done > "$T/work/rb.fds"'
guest g2 manual 1
sh "$RB" > "$T/work/out" 2> "$T/work/err"
rc=$?
check 'armed: rc 0' eq "$rc" 0
check '...one line, naming its worker and the log' grep -qx \
	"armed (pid [0-9]*): stopping the guests without autostart (at most 600 s), then rebooting; log: $LOG" "$T/work/out"
check '...nothing on stderr' eq "$(cat "$T/work/err")" ''
check '...through a second setsid' called_like "^setsid setsid sh $RB --worker 600\$"
wait_for "$T/work/rb.fds"
check 'the worker rebooted' called 'reboot -n'
check '...after g2 stopped' in_order '^virsh shutdown g2$' '^reboot -n$'
check '...the pid the caller named' eq "$(cut -d' ' -f1 "$PIDF")" "$(sed 's/^armed (pid \([0-9]*\)).*/\1/' "$T/work/out")"
check '...in a session of its own' [ "$(cat "$T/work/rb.sid")" != "$(cut -d' ' -f6 "/proc/$$/stat")" ]
check '...stdin, stdout and stderr /dev/null' eq "$(sed -n '1,3s/^[0-9] //p' "$T/work/rb.fds" | sort -u)" /dev/null
check '...the run'"'"'s lock on fd 8, its pid file' grep -qx "8 $PIDF" "$T/work/rb.fds"
check '...the stick lock on fd 9' grep -qx "9 $TW_RUN/toweros/stick.lock" "$T/work/rb.fds"

t rb_detached_hibernate
# the detached worker is handed the guests to hibernate, a name with a space whole, and hibernates them
world
stub setsid 'exec "$(PATH=$REALPATH command -v setsid)" "$@"'
stub sleep "case \$1 in *.*) p=\$(cut -d' ' -f1 '$PIDF' 2> /dev/null); [ -z \"\$p\" ] || ln -sfn \"/proc/\$p\" \"\$TW_PROC/\$p\"; exec '$SLEEP_BIN' \"\$1\" ;; esac
u=\$(cut -d' ' -f1 \"\$TW_PROC/uptime\"); u=\${u%%.*}; u=\$((u + \$1)); echo \"\$u.00 \$u.00\" > \"\$TW_PROC/uptime\""
stub reboot 'echo done > "$T/work/rb.done"'
guest 'g 4' autostart
sh "$RB" --hibernate 'g 4' --stop-timeout 30 > "$T/work/out" 2> "$T/work/err"
check 'armed: rc 0' eq "$?" 0
check '...the worker run with its guests' called_like "^setsid setsid sh $RB --worker 30 --hibernate g 4\$"
wait_for "$T/work/rb.done"
check 'the worker hibernated it, then rebooted' in_order '^virsh dompmsuspend g 4 --target disk$' '^reboot -n$'

t rb_cancel_detached_virsh_hangs
# detached, the worker leads a process group of its own: --cancel's TERM goes to that group, so a virsh call it waits on
# (one that hangs, its bound 60 s here) ends with it, at once
world
stub setsid 'exec "$(PATH=$REALPATH command -v setsid)" "$@"'
stub sleep "case \$1 in *.*) p=\$(cut -d' ' -f1 '$PIDF' 2> /dev/null); [ -z \"\$p\" ] || ln -sfn \"/proc/\$p\" \"\$TW_PROC/\$p\"; exec '$SLEEP_BIN' \"\$1\" ;; esac"
stub virsh 'echo "$$" > "$T/work/hung"; exec "'"$SLEEP_BIN"'" 60'
TW_RB_VIRSH_S=60 sh "$RB" > "$T/work/out" 2> "$T/work/err"
rc=$?
check 'armed: rc 0' eq "$rc" 0
W=$(cut -d' ' -f1 "$PIDF")
procpid "$W"
wait_for "$T/work/hung"
v=$(cat "$T/work/hung")
rb --cancel
check 'canceled: rc 0' eq "$rc" 0
check '...said' eq "$(cat "$T/work/out")" "canceled: pid $W ended before its reboot"
check '...the worker gone' gone "$W"
check '...the virsh call it waited on gone too' gone "$v"
check '...logged by the worker' logs 'canceled by SIGTERM: not rebooting$'
check '...no reboot' not called_like '^reboot'
kill -9 "$v" 2> /dev/null
W=

t rb_detached_silent_worker
# a worker that never announces itself (setsid starts nothing): failed after 5 s, said
world
stub setsid 'exit 0'
sh "$RB" > "$T/work/out" 2> "$T/work/err"
rc=$?
check 'rc 1' eq "$rc" 1
check '...said' eq "$(cat "$T/work/err")" \
	'tower-reboot: its worker did not announce itself within 5 s: tower-reboot --status says whether it runs'
check '...50 naps of 0.1 s' eq "$(ncalls '^sleep 0\.1$')" 50

finish
