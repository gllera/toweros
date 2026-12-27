#!/bin/sh
# tests/backstop.test.sh: the bless backstop (design §3.3, §5.1; R11, R12). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh backstop
# Time is the fixture $TW_PROC/uptime, advanced only by the sleep stub.
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

BACKSTOP=$ROOT/rootfs/usr/libexec/toweros/backstop
R=$TW_RUN/toweros

# setup START: uptime START, a live fake watchdog daemon (comm fixture), stubs that record the time
setup() {
	fx_uptime "$1"
	mkdir -p "$R" "$TW_STICK"
	"$SLEEP_BIN" 60 &
	WD=$!
	echo "$WD" > "$TW_RUN/watchdog.pid"
	mkdir -p "$TW_PROC/$WD"
	echo watchdog > "$TW_PROC/$WD/comm"
	stub reboot 'echo "at $(cut -d. -f1 "$TW_PROC/uptime")" >> "$T/calls"'
	stub sync
	stub flock
	# events: "AT ACTION" lines run by the sleep stub once the uptime reaches AT (after advancing it)
	: > "$T/events"
	stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; s=${1%%.*}
u=$((u + s)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
while read -r at act; do [ "$u" -ge "$at" ] && eval "$act"; done < "$T/events"
[ "$u" -gt 5000 ] && { echo RUNAWAY >> "$T/calls"; exit 1; }
exit 0'
}
event() { echo "$1 $2" >> "$T/events"; }
run_backstop() { sh "$BACKSTOP" > "$T/out" 2>&1; rc=$?; }
cleanup_wd() { kill -KILL "$WD" 2> /dev/null; wait "$WD" 2> /dev/null; }
fired() {
	called 'reboot -n -f' && called "mount -o remount,ro $TW_STICK" && called_like '^setsid sh -c .*sysrq'
}
fired_at() { eq "$(grep '^at ' "$T/calls" | head -n 1)" "at $1"; }
quiet() { # logs only to the kmsg file; never sync, never the stick lock
	[ ! -s "$T/out" ] && not called_like '^sync' && not called_like '^flock' && not called RUNAWAY
}

# ================================================================ phase A: early guard (R12)
t early-guard-fires
setup 10
run_backstop
check 'fired' fired
check 'at start + 300 (first 5 s poll at or past it)' fired_at 310
check 'watchdog daemon SIGKILLed' gone "$WD"
wait "$WD" 2> /dev/null; wrc=$?
check 'by SIGKILL' eq "$wrc" 137
check 'remount ro before reboot' before "mount -o remount,ro $TW_STICK" 'reboot -n -f'
check 'guard before reboot' before_like '^setsid sh -c' '^reboot -n -f'
check 'no reboot without -n' eq "$(ncalls '^reboot')" "$(ncalls '^reboot -n -f$')"
check 'polls every 5 s' eq "$(grep '^sleep' "$T/calls" | sort -u)" 'sleep 5'
check 'reason logged' logged 'toweros-backstop: .*toweros-early hung'
check 'softdog line logged (wd_drop)' logged 'softdog panics'
check 'quiet' quiet
check 'no pid file (nothing reads one)' test ! -e "$R/backstop.pid"
cleanup_wd

t uptime-unreadable
# lib.sh's tw_uptime; unreadable, the seconds the backstop has slept: the deadline comes all the same, never sooner
setup 10
rm -f "$TW_PROC/uptime"
stub sleep ': $((n = $(cat "$T/slept" 2>/dev/null || echo 0) + ${1%%.*})); echo "$n" > "$T/slept"
[ "$n" -gt 5000 ] && { echo RUNAWAY >> "$T/calls"; exit 1; }; exit 0'
run_backstop
check 'fired' fired
check 'after 300 s of its own sleeps' eq "$(cat "$T/slept")" 300
cleanup_wd

t early-present-no-trial
setup 10
echo ok > "$R/early"
run_backstop
check 'rc 0' eq "$rc" 0
check 'no fire' not called_like '^reboot'
check 'watchdog alive' not gone "$WD"
check 'exits silently' not called_like '^mount'
check 'quiet' quiet
cleanup_wd

t early-failed-no-trial
setup 10
echo stick > "$R/early"
run_backstop
check 'an early failure reason also ends the guard' not called_like '^reboot'
cleanup_wd

t early-appears-late
setup 10
event 200 'echo ok > "$TW_RUN/toweros/early"'
run_backstop
check 'no fire' not called_like '^reboot'
check 'quiet' quiet
cleanup_wd

# ================================================================ phase B: trial deadline
t trial-fires
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
run_backstop
check 'fired' fired
check 'at start + 720' fired_at 730
check 'polls every 10 s' eq "$(grep '^sleep' "$T/calls" | sort -u)" 'sleep 10'
check 'watchdog SIGKILLed' gone "$WD"
check 'reason logged' logged 'trial not blessed after 12 min'
check 'quiet' quiet
cleanup_wd

t trial-fires-unrenamed-oneshot
# an unrenamed trial (early's step 7 marker): sd-boot could not count it, so a plain hard reboot would boot it
# again; the backstop writes LoaderEntryOneShot = the newest other blessed entry first (R128)
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
: > "$R/trial.unrenamed"
echo toweros-20261003.2+3.conf > "$R/trial"
fx_entry toweros-20261003.2+3.conf
fx_entry toweros-20261003.1.conf
fx_entry toweros-20260901.1.conf
run_backstop
check 'fired' fired
check 'OneShot = the newest other blessed entry' oneshot_is toweros-20261003.1.conf
check 'logged' logged 'toweros-backstop: .*OneShot toweros-20261003.1.conf'
check 'still no stick lock' not called_like '^flock'
cleanup_wd

t trial-fires-unrenamed-no-other
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
: > "$R/trial.unrenamed"
echo toweros-20261003.2+3.conf > "$R/trial"
fx_entry toweros-20261003.2+3.conf
run_backstop
check 'fired' fired
check 'no OneShot (nothing to name)' test ! -e "$(efivar_path LoaderEntryOneShot)"
cleanup_wd

t trial-fires-counted-no-oneshot
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
echo toweros-20261003.2+2-1.conf > "$R/trial"
fx_entry toweros-20261003.2+2-1.conf
fx_entry toweros-20261003.1.conf
run_backstop
check 'fired' fired
check 'a counted trial: no OneShot (sd-boot counts it)' test ! -e "$(efivar_path LoaderEntryOneShot)"
cleanup_wd

t trial-touched-after-stick-mount
# unrenamed trial: backstop.trial appears while the guard is still polling (early's step 7)
setup 10
event 40 ': > "$TW_RUN/toweros/backstop.trial"'
event 45 'echo ok > "$TW_RUN/toweros/early"'
run_backstop
check 'still honoured: fired' fired
check 'at the first 10 s poll past start + 720 (phase B polls from 45)' fired_at 735
cleanup_wd

t trial-early-failure-reason
# early failed on a trial whose reboot did not happen: the deadline still holds
setup 10
echo modloop-missing > "$R/early"
: > "$R/backstop.trial"
run_backstop
check 'fired' fired
cleanup_wd

for ex in 'bless-done:$TW_RUN/toweros.bless-done' 'hold-file:$TW_RUN/toweros.hold' \
	'noimport-file:$TW_RUN/toweros.noimport' 'disarm:$TW_RUN/toweros/backstop.disarm'; do
	t "trial-exit-${ex%%:*}"
	setup 10
	echo ok > "$R/early"
	: > "$R/backstop.trial"
	event 400 ": > \"${ex#*:}\""
	run_backstop
	check 'rc 0' eq "$rc" 0
	check 'no fire' not called_like '^reboot'
	check 'watchdog alive' not gone "$WD"
	check 'exited at the first poll at or after it' eq "$(uptime_s)" 400
	check 'quiet' quiet
	check 'nothing logged' not logged 'hard reboot'
	cleanup_wd
done

t trial-exit-hold-cmdline
setup 10
fx_cmdline 'BOOT_IMAGE=x toweros.hold'
echo ok > "$R/early"
: > "$R/backstop.trial"
run_backstop
check 'no fire' not called_like '^reboot'
cleanup_wd

t trial-bless-done-at-the-deadline
# bless-done present at the deadline poll wins over the deadline
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
event 730 ': > "$TW_RUN/toweros.bless-done"'
run_backstop
check 'no fire' not called_like '^reboot'
cleanup_wd

t shell-file-ignored
# a /run/toweros.shell file changes nothing
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
: > "$TW_RUN/toweros.shell"
run_backstop
check 'fired' fired_at 730
cleanup_wd

# ---------------------------------------------------------------- the old rig words (R175): inert
t knob-word-inert
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
fx_cmdline 'BOOT_IMAGE=x panic=10 toweros.rig toweros.backstop_s=180'
run_backstop
check 'start + 720, not 180' fired_at 730
check 'no rig line' not logged 'rig mode'
check 'the production reason' logged 'trial not blessed after 12 min'
check 'quiet' quiet
cleanup_wd

t knob-word-inert-early-guard
setup 10
fx_cmdline 'toweros.rig toweros.backstop_s=180'
run_backstop
check 'early guard at start + 300' fired_at 310
check 'its own reason' logged 'toweros-early hung'
cleanup_wd

t phase-a-hold
# ruling: a hold that appears while toweros-early is still running is honoured too
setup 10
event 100 ': > "$TW_RUN/toweros.hold"'
run_backstop
check 'no fire' not called_like '^reboot'
cleanup_wd

# ---------------------------------------------------------------- the early guard's count (R184)
# early hung before it could mark an unrenamed trial (its step 7, after the stick mount), on the trial gen_install
# marked (TowerOSNewTrial): the count toweros-early keeps of its failures before the stick (TowerOSEarlyFails), so
# the third fire in a row names the next entry of LoaderEntries for one boot. Any other boot reboots as before.
N=toweros-20261003.2
P=toweros-20260901.1
EF=$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW
fails_are() { holds "$EF" "$1"; }
mark() { fx_efivar_guid TowerOSNewTrial "$1" "$TW_GUID_TW"; }
next_boot() { # a reboot: /run is fresh, NV efivars stay, sd-boot consumed the OneShot
	cleanup_wd
	rm -rf "$R" "$TW_RUN/watchdog.pid" "$TW_RUN"/toweros.*
	rm -f "$(efivar_path LoaderEntryOneShot)"
	: > "$T/calls"
	: > "$TW_KMSG"
}
# kmsg_before BRE-A BRE-B: the kmsg fixture's first line matching A comes before its first matching B (both there)
kmsg_before() {
	_a=$(grep -n -- "$1" "$TW_KMSG" | head -n 1 | cut -d: -f1)
	_b=$(grep -n -- "$2" "$TW_KMSG" | head -n 1 | cut -d: -f1)
	[ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ]
}

t early-guard-three
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf" auto-reboot-to-firmware-setup
mark "$N"
for i in 1 2 3; do
	setup 10
	run_backstop
	check "fire $i: fired" fired
	check "fire $i: at start + 300" fired_at 310
	check "fire $i: counted for N" fails_are "$i.$N"
	check "fire $i: quiet" quiet
	if [ "$i" -lt 3 ]; then
		check "fire $i: no OneShot (retry)" no_oneshot
	else
		check 'fire 3: OneShot the next entry of LoaderEntries' oneshot_is "$P.conf"
		check 'fire 3: logged' logged "toweros-backstop: .*3 in a row.*OneShot $P.conf"
	fi
	next_boot
done

t early-guard-watchdog-first
# early may hang inside an efivarfs call, holding its lock: the fire drops the watchdog daemon (wd_drop never blocks;
# softdog then bounds what follows) before any efivar is read or written
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
setup 10
stub chattr 'echo "CHATTR $*" >> "$TW_KMSG"'
run_backstop
check 'fired' fired
check 'counted (an existing variable: chattr -i)' fails_are "3.$N"
check 'the watchdog dropped right after the FIRE line' \
	eq "$(grep -A1 'FIRE:' "$TW_KMSG" | sed -n 2p | sed 's/.*SIGKILLed the watchdog daemon.*/wd_drop/')" wd_drop
check '...before any chattr' kmsg_before 'SIGKILLed the watchdog daemon' '^CHATTR'
next_boot

t early-guard-sysrq-first
# with no watchdog daemon (a blessed boot tolerates none, design §3.4) nothing but a sysrq guard bounds a fire's efivar
# calls: one is armed right after wd_drop, with no stand-down, before any efivar is read or written
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
setup 10
rm -f "$TW_RUN/watchdog.pid"
stub setsid 'printf "%s\n" "$@" > "$T/work/guard.$(ls "$T/work" | grep -c "^guard\.")"
grep -q "wd_drop: no watchdog pid" "$TW_KMSG" && echo "setsid-after-wddrop" >> "$T/calls"; exit 0'
run_backstop
check 'fired' fired
check 'counted (an existing variable: chattr -i)' fails_are "3.$N"
check 'a sysrq guard before any chattr' before_like '^setsid sh -c .*sysrq' '^chattr'
check '...after wd_drop' called 'setsid-after-wddrop'
check "...and tw_hard_reboot's after it" eq "$(ncalls '^setsid sh -c .*sysrq')" 2
check 'the first one stands down for nothing' eq "$(sed -n 7p "$T/work/guard.0")" ''
next_boot

for k in deadline unrenamed; do
	t "watchdog-first-$k"
	# so on the trial deadline too, R128's OneShot included
	setup 10
	echo ok > "$R/early"
	: > "$R/backstop.trial"
	[ "$k" = unrenamed ] && : > "$R/trial.unrenamed"
	echo "$N+3.conf" > "$R/trial"
	fx_entry "$N+3.conf"
	fx_entry "$P.conf"
	fx_efivar LoaderEntryOneShot "$N.conf" # a stale one, so that the write chattrs
	stub chattr 'echo "CHATTR $*" >> "$TW_KMSG"'
	run_backstop
	check 'fired' fired
	check 'the watchdog dropped right after the FIRE line' \
		eq "$(grep -A1 'FIRE:' "$TW_KMSG" | sed -n 2p | sed 's/.*SIGKILLed the watchdog daemon.*/wd_drop/')" wd_drop
	if [ "$k" = unrenamed ]; then
		check 'R128: OneShot P' oneshot_is "$P.conf"
		check '...written after the drop' kmsg_before 'SIGKILLed' '^CHATTR -i .*LoaderEntryOneShot'
	fi
	next_boot
done

t early-guard-counts-with-early
# one count: two failures of early before the stick, then a hang, is the third
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
setup 10
run_backstop
check 'fired' fired
check 'OneShot P' oneshot_is "$P.conf"
check 'counted' fails_are "3.$N"
next_boot

t early-guard-other-entry
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$P" "$TW_GUID_TW"
setup 10
run_backstop
check 'a count of another entry starts again at 1' fails_are "1.$N"
check 'no OneShot' no_oneshot
next_boot

for k in blessed other-mark; do
	t "early-guard-unchanged-$k"
	# any boot but the marked trial: a plain reboot as before, at every fire, nothing counted
	fx_efivar LoaderEntrySelected "$N.conf"
	fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
	[ "$k" = other-mark ] && mark "$P"
	for i in 1 2 3 4; do
		setup 10
		run_backstop
		check "fire $i: fired" fired
		check "fire $i: no OneShot" no_oneshot
		check "fire $i: nothing counted" test ! -e "$EF"
		next_boot
	done
done

t early-guard-counted-trial
# sd-boot says it counted this boot, but early hung maybe before the stick could say whether that rename reached it: one
# that never does (the same LoaderBootCountPath at each boot) would boot for ever, so these fires count too, by the id
# of sd-boot's file (no mark needed), with early's own count (R201)
fx_efivar LoaderBootCountPath "\\loader\\entries\\$N+2-1.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
for i in 1 2 3; do
	setup 10
	run_backstop
	check "fire $i: fired" fired
	check "fire $i: counted for N" fails_are "$i.$N"
	if [ "$i" -lt 3 ]; then
		check "fire $i: no OneShot" no_oneshot
	else
		check 'fire 3: OneShot the next entry of LoaderEntries' oneshot_is "$P.conf"
	fi
	next_boot
done

t early-guard-no-next-entry
# nothing after N but sd-boot's firmware-setup entry: early is hung, so no stop can help; the reboot retries N
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" auto-reboot-to-firmware-setup
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
setup 10
run_backstop
check 'fired' fired
check 'no OneShot (never the firmware setup)' no_oneshot
check 'counted' fails_are "3.$N"
check 'logged' logged "toweros-backstop: .*3 in a row.*no other entry"
check 'quiet' quiet
next_boot

t early-guard-no-selected
# no LoaderEntrySelected (no sd-boot): nothing to count, a plain reboot as before
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
setup 10
run_backstop
check 'fired' fired
check 'nothing counted' test ! -e "$EF"
check 'no OneShot' no_oneshot
next_boot

t early-guard-unrenamed-marked
# early hung after it marked an unrenamed trial (step 7): R128's OneShot, the newest other blessed entry; no count
setup 10
: > "$R/trial.unrenamed"
echo "$N+3.conf" > "$R/trial"
fx_entry "$N+3.conf"
fx_entry "$P.conf"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "1.$N" "$TW_GUID_TW"
run_backstop
check 'fired' fired
check 'OneShot the newest other blessed' oneshot_is "$P.conf"
check 'the count untouched' fails_are "1.$N"
next_boot

t trial-deadline-uncounted
# the trial deadline is no early failure: it counts nothing
setup 10
echo ok > "$R/early"
: > "$R/backstop.trial"
fx_efivar LoaderEntrySelected "$N.conf"
fx_efivar_list LoaderEntries "$N.conf" "$P.conf"
mark "$N"
fx_efivar_guid TowerOSEarlyFails "2.$N" "$TW_GUID_TW"
run_backstop
check 'fired' fired_at 730
check 'no OneShot' no_oneshot
check 'the count untouched' fails_are "2.$N"
next_boot

t no-wd-pid
setup 10
rm -f "$TW_RUN/watchdog.pid"
echo ok > "$R/early"
: > "$R/backstop.trial"
run_backstop
check 'still reboots without a watchdog daemon' fired
cleanup_wd

finish
