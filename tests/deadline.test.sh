#!/bin/sh
# tests/deadline.test.sh: usr/local/sbin/toweros-deadline, etc/inittab, usr/libexec/toweros/serial-getty,
# etc/init.d/watchdog + etc/conf.d/watchdog (design §3.4, §3.5, §5.1, R7, R21, R37). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh deadline
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

DEADLINE=$ROOT/rootfs/usr/local/sbin/toweros-deadline
INITTAB=$ROOT/rootfs/etc/inittab
GETTY=$ROOT/rootfs/usr/libexec/toweros/serial-getty
WDINIT=$ROOT/rootfs/etc/init.d/watchdog
WDCONF=$ROOT/rootfs/etc/conf.d/watchdog

# run CMD… with a real-time bound; rc in $rc
bounded() { timeout 10 "$@"; rc=$?; }

# ================================================================ toweros-deadline
t programs-executable
# build/image.sh takes file modes from the git exec bit; inittab and OpenRC exec these by path
check 'toweros-deadline is executable' test -x "$DEADLINE"
check 'serial-getty is executable' test -x "$GETTY"
check 'init.d/watchdog is executable' test -x "$WDINIT"

t deadline-kills-watchdog
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P" "$TW_SYS/class/watchdog/watchdog0"
echo 360 > "$TW_SYS/class/watchdog/watchdog0/timeout"
echo watchdog > "$TW_PROC/$P/comm"
bounded "$DEADLINE"
check 'exit 0' eq "$rc" 0
check 'daemon gone' gone "$P"
wait "$P" 2> /dev/null
check 'by SIGKILL (no magic close)' eq "$?" 137
check 'logged under its own tag' logged 'toweros-deadline: SIGKILLed the watchdog daemon'
check 'softdog line' logged 'softdog panics ~360 s from now (reset ~370 s)'

t deadline-wrong-comm
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P"
echo sshd > "$TW_PROC/$P/comm"
bounded "$DEADLINE"
check 'exit 0' eq "$rc" 0
check 'not killed' not gone "$P"
kill -TERM "$P"
wait "$P" 2> /dev/null
check 'no softdog line' not logged 'softdog panics'

t deadline-no-pidfile
bounded "$DEADLINE"
check 'exit 0' eq "$rc" 0
check 'no softdog line' not logged 'softdog panics'

t deadline-no-kmsg-no-lib-roots
TW_KMSG=$T/nonexistent/kmsg bounded "$DEADLINE"
check 'exit 0 even with kmsg unwritable' eq "$rc" 0

# the hold flag, which bless and the backstop honour (lib.sh's tw_flag): the shutdown takes down what they judge a trial
# by (its autostart guests first), so from here they judge nothing (R200)
t deadline-holds
check 'no hold before' not eval '(. "$TW_LIB"; tw_flag hold)'
bounded "$DEADLINE"
check 'exit 0' eq "$rc" 0
check 'the hold flag set' eval '(. "$TW_LIB"; tw_flag hold)'
check '...never noimport' not eval '(. "$TW_LIB"; tw_flag noimport)'
check 'said' logged 'toweros-deadline: .*bless and the backstop judge no trial from here'

t deadline-hold-before-the-watchdog
# the hold is there before the daemon goes: no moment of a shutdown with a judge still on
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P"
echo watchdog > "$TW_PROC/$P/comm"
bounded "$DEADLINE"
wait "$P" 2> /dev/null
check 'the hold said first' eq "$(sed -n 's/.*toweros-deadline: .*\(judge no trial\|SIGKILLed the watchdog\).*/\1/p' "$TW_KMSG" | tr '\n' '|')" \
	'judge no trial|SIGKILLed the watchdog|'

t deadline-hold-unwritable
# a hold that cannot be written stops nothing: said, the watchdog dropped, exit 0
mkdir "$TW_RUN/toweros.hold" # the redirection fails, as root too
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P"
echo watchdog > "$TW_PROC/$P/comm"
bounded "$DEADLINE"
check 'exit 0' eq "$rc" 0
check 'daemon gone' gone "$P"
wait "$P" 2> /dev/null
check 'said' logged "toweros-deadline: cannot write $TW_RUN/toweros.hold"

t deadline-shape
check 'shebang /bin/sh' eq "$(head -n 1 "$DEADLINE")" '#!/bin/sh'
check 'sources lib.sh through TW_LIB' grep -q '^\. "${TW_LIB:-/usr/lib/toweros/lib.sh}"' "$DEADLINE"
check 'calls wd_drop' grep -q '^wd_drop' "$DEADLINE"
check 'never sync' not grep -qw sync "$DEADLINE"

# ================================================================ inittab (static)
t inittab
check 'line 1' eq "$(sed -n 1p "$INITTAB")" '::sysinit:/sbin/openrc sysinit'
check 'line 2' eq "$(sed -n 2p "$INITTAB")" '::sysinit:/sbin/openrc boot'
check 'line 3 is ::once: openrc default' eq "$(sed -n 3p "$INITTAB")" '::once:/sbin/openrc default'
check 'first ::shutdown: is toweros-deadline' \
	eq "$(grep '^::shutdown:' "$INITTAB" | head -n 1)" '::shutdown:/usr/local/sbin/toweros-deadline'
check 'then openrc shutdown' eq "$(grep '^::shutdown:' "$INITTAB" | sed -n 2p)" '::shutdown:/sbin/openrc shutdown'
check 'exactly two ::shutdown: lines' eq "$(grep -c '^[^#]*:shutdown:' "$INITTAB")" 2
check 'no ::wait:' not grep -q '^[^#]*:wait:' "$INITTAB"
check 'no ::reboot: (R37)' not grep -q '^[^#]*:reboot:' "$INITTAB"
check 'tty1 getty' grep -qxF 'tty1::respawn:/sbin/getty 38400 tty1' "$INITTAB"
check 'ttyS0 serial-getty' grep -qxF 'ttyS0::respawn:/usr/libexec/toweros/serial-getty' "$INITTAB"
check 'ctrlaltdel' grep -qxF '::ctrlaltdel:/sbin/reboot' "$INITTAB"
check 'the baked file is complete: the 8 lines of §3.5 and nothing else' \
	eq "$(grep -v '^#' "$INITTAB" | grep -v '^$')" "$(printf '%s\n' \
		'::sysinit:/sbin/openrc sysinit' \
		'::sysinit:/sbin/openrc boot' \
		'::once:/sbin/openrc default' \
		'tty1::respawn:/sbin/getty 38400 tty1' \
		'ttyS0::respawn:/usr/libexec/toweros/serial-getty' \
		'::ctrlaltdel:/sbin/reboot' \
		'::shutdown:/usr/local/sbin/toweros-deadline' \
		'::shutdown:/sbin/openrc shutdown')"

# ================================================================ serial-getty
t serial-getty-console-ttyS0
fx_cmdline 'BOOT_IMAGE=/x console=tty0 console=ttyS0,115200n8'
stub getty
stub sleep
bounded "$GETTY"
check 'getty on ttyS0' called 'getty -L 115200 ttyS0 vt100'
check 'no sleep' not called_like '^sleep'

t serial-getty-no-serial-console
fx_cmdline 'BOOT_IMAGE=/x console=tty0 xconsole=ttyS0'
stub getty
stub sleep
bounded "$GETTY"
check 'sleeps' called 'sleep 2147483647'
check 'no getty' not called_like '^getty'

t serial-getty-first-word
fx_cmdline 'console=ttyS0'
stub getty
bounded "$GETTY"
check 'getty on ttyS0' called 'getty -L 115200 ttyS0 vt100'

# ================================================================ watchdog service
wd_source() { # wd_source: source conf.d + init.d with openrc's helpers stubbed, in the current (sub)shell
	after() { echo "after $*" >> "$T/calls"; }
	before() { echo "before $*" >> "$T/calls"; }
	need() { echo "need $*" >> "$T/calls"; }
	eerror() { echo "eerror $*" >> "$T/calls"; }
	ewarn() { echo "ewarn $*" >> "$T/calls"; }
	. "$WDCONF"
	. "$WDINIT"
}

t watchdog-conf
(. "$WDCONF"; printf '%s\n%s\n' "$WATCHDOG_OPTS" "$WATCHDOG_DEV") > "$T/work/conf"
check 'WATCHDOG_OPTS' eq "$(sed -n 1p "$T/work/conf")" '-T 360'
check 'WATCHDOG_DEV' eq "$(sed -n 2p "$T/work/conf")" /dev/watchdog
check 'the two settings and nothing else: no lib.sh, no cmdline read (R175)' \
	eq "$(grep -v '^#' "$WDCONF" | grep .)" 'WATCHDOG_OPTS="-T 360"
WATCHDOG_DEV=/dev/watchdog'

# the old rig words (R175): inert
t wd-word-inert
fx_cmdline 'BOOT_IMAGE=/x panic=10 toweros.rig toweros.wd_t=20'
check 'WATCHDOG_OPTS="-T 360"' eq "$( (. "$WDCONF"; printf '%s' "$WATCHDOG_OPTS") )" '-T 360'
(
	wd_source
	WATCHDOG_DEV=/dev/null
	start_pre
	echo "rc $?" >> "$T/calls"
	echo "$command_args" > "$T/work/args"
)
check 'start_pre rc 0' called 'rc 0'
check 'command_args carry -T 360' eq "$(cat "$T/work/args")" '-T 360 -F /dev/watchdog'
check 'no knob line at start_pre' not logged 'rig mode\|wd_t'
check 'nothing in the kernel log at all' not test -s "$TW_KMSG"

t watchdog-shape
(
	wd_source
	depend
	printf '%s\n' "$command" "$command_args" "$pidfile" "$command_background" "$start_stop_daemon_args" > "$T/work/vars"
)
v() { sed -n "${1}p" "$T/work/vars"; }
check 'shebang' eq "$(head -n 1 "$WDINIT")" '#!/sbin/openrc-run'
check 'command' eq "$(v 1)" /sbin/watchdog
check 'command_args' eq "$(v 2)" '-T 360 -F /dev/watchdog'
check 'pidfile' eq "$(v 3)" /run/watchdog.pid
check 'backgrounded by ssd' eq "$(v 4)" true
check 'oom -1000 (R21)' eq "$(v 5)" '--oom-score-adj -1000'
check 'depend: after devfs sysfs' called 'after devfs sysfs'
check 'depend: before toweros-early udev (R7)' called 'before toweros-early udev'
check 'depend: no need (not need dev)' not called_like '^need'

t watchdog-start-pre-ok
(
	wd_source
	WATCHDOG_DEV=/dev/null # a character device that exists
	start_pre
	echo "rc $?" >> "$T/calls"
)
check 'modprobe softdog (R124)' called 'modprobe softdog'
check 'rc 0' called 'rc 0'
check 'no wait' not called_like '^sleep'
check 'no eerror' not called_like '^eerror'

t watchdog-start-pre-device-never-appears
(
	wd_source
	WATCHDOG_DEV=$T/dev/watchdog
	start_pre
	echo "rc $?" >> "$T/calls"
)
check 'modprobe softdog (R124)' called 'modprobe softdog'
check 'fails' called 'rc 1'
check 'waited 10 × 1 s' eq "$(ncalls '^sleep 1$')" 10
check 'loud on the console' called_like '^eerror .*watchdog is NOT armed'
check 'loud in the kernel log' grep -q '^<3>toweros-watchdog: watchdog not armed' "$TW_KMSG"

t watchdog-start-pre-modprobe-fails-device-there
echo 1 > "$T/stub/modprobe.rc"
(
	wd_source
	WATCHDOG_DEV=/dev/null
	start_pre
	echo "rc $?" >> "$T/calls"
)
check 'eerror for modprobe' called_like '^eerror modprobe of softdog failed'
check 'still rc 0 (the device decides)' called 'rc 0'

t watchdog-start-pre-dev-unset
(
	wd_source
	WATCHDOG_DEV=
	start_pre
	echo "rc $?" >> "$T/calls"
)
check 'fails' called 'rc 1'
check 'WATCHDOG_DEV check kept' called_like '^eerror WATCHDOG_DEV is not set'
check 'no modprobe' not called_like '^modprobe'

t watchdog-stop-pre-warns
(
	wd_source
	stop_pre
)
check 'nowayout warning' called_like '^ewarn nowayout: .*board reset'

finish
