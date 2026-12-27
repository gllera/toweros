#!/bin/sh
# build/check-timers.sh ROOT CMDLINE: check.sh class 15 (design §5.2, R124, R175). The production timer values in an
# unpacked image root:
#   - conf.d/watchdog and conf.d/libvirt-guests, sourced in a clean environment against CMDLINE (the build's production
#     options), give -T 360 and LIBVIRT_MAXWAIT 180;
#   - the constants: backstop EARLY_GUARD_S=300 BACKSTOP_S=720; bless BLESS_AT_S=540 BLESS_DEADLINE_S=600
#     BLESS_STREAK=6 POLL_S=10; conf.d/watchdog WATCHDOG_OPTS="-T 360"; conf.d/libvirt-guests LIBVIRT_MAXWAIT="180";
#     each set exactly once and never assigned again, guarded or not, so no word of the cmdline shortens a timer;
#   - no conf.d/watchdog.* or conf.d/libvirt-guests.* (OpenRC reads a conf.d/NAME.RUNLEVEL in place of conf.d/NAME);
#   - the armed watchdog (R124): modprobe.d (the files kmod 34 reads of every dir it reads: each top-level *.conf,
#     the first of a name; read and applied as kmod 34 does) applies exactly `options softdog nowayout=1
#     soft_panic=1` to softdog (nowayout: a killed daemon cannot stop it; soft_panic: expiry panics, so panic=10
#     resets with a pstore record), no install, remove, softdep, alias or blacklist of it (a pattern's included),
#     blacklists iTCO_wdt (a locked TCO never resets: R124) and sets no iTCO_wdt option. (A softdog.* word in the
#     options is lib.sh's opt_refused's, class 11.)
# The rule is the tree's rootfs/usr/lib/toweros/layer-checks.sh's base_timers, which layer_checks runs on every layer
# build too, a host's included (R174): this runs it on its own, after modules.sh (its kmod reader). Each file it reads
# must be no link out of ROOT.
# One "<reason>" line per miss on stdout; exit 1 if any, 0 if none, 2 usage.
HERE=$(cd "$(dirname "$0")" && pwd) || exit 2
[ $# -eq 2 ] && [ -d "$1" ] && [ -f "$2" ] || { echo "usage: check-timers.sh ROOT CMDLINE"; exit 2; }
# shellcheck source=../rootfs/usr/lib/toweros/modules.sh
. "$HERE/../rootfs/usr/lib/toweros/modules.sh" || exit 2
# shellcheck source=../rootfs/usr/lib/toweros/layer-checks.sh
. "$HERE/../rootfs/usr/lib/toweros/layer-checks.sh" || exit 2
base_timers "$1" "$2"
