#!/bin/sh
# tests/bless.test.sh: usr/libexec/toweros/bless and etc/init.d/toweros-bless (design §3.6, §5.1, R15-R18).
# Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh bless
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

BLESS=$ROOT/rootfs/usr/libexec/toweros/bless
INITD=$ROOT/rootfs/etc/init.d/toweros-bless
E=$TW_STICK/loader/entries
TW_SHARE=$T/work/share
export TW_SHARE
OLD=toweros-20261003.1
NEW=toweros-20261003.2
TRIAL=$NEW+2-1.conf
WD=

dead() { # within ~2 s
	_n=0
	while [ "$_n" -lt 20 ]; do
		alive "$1" || return 0
		"$SLEEP_BIN" 0.1
		_n=$((_n + 1))
	done
	return 1
}
done_file() { [ -e "$TW_RUN/toweros.bless-done" ]; }
# the uptime at the (first) mv whose arguments match BRE, from the mv stub's "mv@<uptime> ..." lines
mv_at() { grep -- "$1" "$T/calls" | sed -n 's/^mv@\([0-9]*\) .*/\1/p' | head -n 1; }
renamed_to() { grep -q "^mv@[0-9]* $E/$TRIAL $E/$1\$" "$T/calls"; }
no_mv() { not called_like '^mv@'; }
# exec the path, as init.d/toweros-bless does (setsid PATH): a lost exec bit must fail here
run_bless() { timeout 120 "$BLESS"; rc=$?; }

kill_wd() { [ -n "$WD" ] && kill -KILL "$WD" 2> /dev/null; wait "$WD" 2> /dev/null; WD=; }
# tower-stick-check, as bless starts it: notes that it ran, and whether the stick lock's fd 9 came with it
# ($T/work/sc.ran; the script itself is outside the dirs each case makes afresh)
TW_STICK_CHECK=$T/sc
export TW_STICK_CHECK
printf '#!/bin/sh\nif [ -e /proc/self/fd/9 ]; then echo fd9; else echo no-fd9; fi > "%s/work/sc.ran"\n' "$T" > "$TW_STICK_CHECK"
chmod +x "$TW_STICK_CHECK"
# the fake watchdog daemon (a sleep, WD) is killed at the exit by the harness's EXIT trap (a trap of the suite's own
# would drop its check that finish ran)
# shellcheck disable=SC2034 # read by harness.sh's trap
HARNESS_AT_EXIT=kill_wd

# A trial boot on a healthy host: every L-check and S1 pass. Breakers below fail one check each.
world_ok() {
	kill_wd
	fx_entry "$OLD.conf" "title old"
	fx_entry "$TRIAL" "title trial"
	mkdir -p "$TW_RUN/toweros"
	echo "$TRIAL" > "$TW_RUN/toweros/trial"
	fx_efivar LoaderEntrySelected "$NEW.conf"
	fx_manifest "$NEW"
	mkdir -p "$TW_SHARE"
	printf '%s\n' 'nvme/sys/qemu /etc/libvirt/qemu' 'nvme/sys/libvirt /var/lib/libvirt' 'nvme/sys/log /var/log' \
		> "$TW_SHARE/state-mounts"
	mkdir -p "$TW_PROC/self"
	{
		echo 'none / tmpfs rw,relatime 0 0'
		echo 'nvme/sys/qemu /etc/libvirt/qemu zfs rw,xattr,posixacl 0 0'
		echo 'nvme/sys/libvirt /var/lib/libvirt zfs rw,xattr,posixacl 0 0'
		echo 'nvme/sys/log /var/log zfs rw,xattr,posixacl 0 0'
	} > "$TW_PROC/self/mounts"
	# the image's host.conf: bless has no built-in facts; a test that wants none removes it
	mkdir -p "$TW_ETC/toweros"
	printf '%s\n' 'HOST_IP4=198.51.100.10/24' 'HOST_GW4=198.51.100.1' \
		'VFIO_BDFS="0000:02:00.0 0000:02:00.1 0000:03:00.0 0000:03:00.1"' 'HOST_USB_BDF=0000:04:00.0' \
		> "$TW_ETC/toweros/host.conf"
	for b in 0000:02:00.0 0000:02:00.1 0000:03:00.0 0000:03:00.1; do pci "$b" vfio-pci; done
	pci 0000:04:00.0 xhci_hcd
	mkdir -p "$TW_SYS/class/net/br0" "$TW_SYS/class/net/lan0" "$TW_SYS/class/watchdog/watchdog0"
	echo up > "$TW_SYS/class/net/br0/operstate"
	echo 1 > "$TW_SYS/class/net/lan0/carrier"
	echo 1 > "$TW_SYS/class/watchdog/watchdog0/nowayout"
	comm 1204 sshd
	listeners '198.51.100.10:22 1204/sshd [listener] '
	"$SLEEP_BIN" 600 &
	WD=$!
	echo "$WD" > "$TW_RUN/watchdog.pid"
	mkdir -p "$TW_PROC/$WD/fd"
	echo watchdog > "$TW_PROC/$WD/comm"
	ln -s /dev/null "$TW_PROC/$WD/fd/0"
	ln -s /dev/watchdog "$TW_PROC/$WD/fd/3"
	echo ONLINE > "$T/stub/zpool.out"
	echo '5: br0    inet 198.51.100.10/24 brd 198.51.100.255 scope global br0\       valid_lft forever preferred_lft forever' \
		> "$T/stub/ip.out"
	stub ip
	stub sync
	# virsh: version answers; autostart = vm3 + web.lab.01; both running (overridable through $T/stub/virsh.*)
	stub virsh 'case "$*" in
*" version") exit "$(cat "$T/stub/virsh.version.rc" 2>/dev/null || echo 0)";;
*" list --all --autostart --name") printf "vm3\nweb.lab.01\n\n";;
*" domstate "*) n=${*##* }; cat "$T/stub/virsh.state.$n" 2>/dev/null || echo running;;
*) exit 1;; esac'
	# mv: real, logged with the uptime of the moment
	stub mv 'sed -i "\$d" "$T/calls"; echo "mv@$(cut -d. -f1 "$TW_PROC/uptime") $*" >> "$T/calls"; PATH=$REALPATH exec mv "$@"'
	# reboot: note whether wd_drop happened first (its kmsg line)
	stub reboot 'grep -q "SIGKILLed the watchdog daemon" "$TW_KMSG" && echo "reboot-after-wddrop $*" >> "$T/calls"; exit 0'
}
pci() { # pci BDF DRIVER
	mkdir -p "$TW_SYS/bus/pci/devices/$1" "$TW_SYS/bus/pci/drivers/$2"
	rm -f "$TW_SYS/bus/pci/devices/$1/driver"
	ln -s "../../../bus/pci/drivers/$2" "$TW_SYS/bus/pci/devices/$1/driver"
}
# comm PID NAME: the process's program, as the kernel names it
comm() { mkdir -p "$TW_PROC/$1" && echo "$2" > "$TW_PROC/$1/comm"; }
# listeners 'ADDR:PORT PID/TITLE'…: what listens, as the image's `netstat -ltnp` prints it (busybox: of the process
# title what follows its last /, the whole cut at 20 characters; - for an owner it cannot read)
listeners() {
	{
		echo 'Active Internet connections (only servers)'
		echo 'Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name    '
		printf 'tcp        0      0 %-23s 0.0.0.0:*               LISTEN      %s\n' 127.0.0.1:3306 '1190/other'
		for _l; do printf 'tcp        0      0 %-23s 0.0.0.0:*               LISTEN      %s\n' "${_l%% *}" "${_l#* }"; done
	} > "$T/stub/netstat.out"
	stub netstat
}
# sleep stub: advance the uptime and run $T/stub/at.sh (with $u = the new uptime) if present
sleep_hook() {
	stub sleep 'u=$(cut -d" " -f1 "$TW_PROC/uptime"); u=${u%%.*}; s=${1%%.*}
case $s in ""|*[!0-9]*) s=0;; esac
u=$((u + s)); echo "$u.00 $u.00" > "$TW_PROC/uptime"
[ -f "$T/stub/at.sh" ] && . "$T/stub/at.sh"; exit 0'
}
# break_L N: make local check N fail (from now on)
break_L() {
	case $1 in
	1) echo SUSPENDED > "$T/stub/zpool.out" ;;
	2) sed -i '/nvme\/sys\/libvirt/d' "$TW_PROC/self/mounts" ;;
	3) pci 0000:03:00.0 nvidia ;;
	4) pci 0000:04:00.0 vfio-pci ;;
	5) echo down > "$TW_SYS/class/net/br0/operstate" ;;
	6) echo '5: br0    inet 198.51.100.9/24 brd 198.51.100.255 scope global br0' > "$T/stub/ip.out" ;;
	7) listeners ;;
	8) echo 'shut off' > "$T/stub/virsh.state.web.lab.01" ;;
	9) echo 0 > "$TW_SYS/class/watchdog/watchdog0/nowayout" ;;
	esac
}

# ================================================================ declines
t programs-executable
# build/image.sh takes file modes from the git exec bit; init.d/toweros-bless execs bless by path
check 'bless is executable' test -x "$BLESS"
check 'init.d/toweros-bless is executable' test -x "$INITD"

t decline-not-trial
world_ok
rm -f "$TW_RUN/toweros/trial"
run_bless
check 'rc 0' eq "$rc" 0
check 'bless-done' done_file
check 'no rename' no_mv
check 'no checks run' not called_like '^zpool'
check 'logged' logged 'toweros-bless: .*not a trial'

for how in cmdline-hold cmdline-noimport run-hold run-noimport; do
	t "decline-$how"
	world_ok
	case $how in
	cmdline-*) fx_cmdline "quiet toweros.${how#cmdline-}" ;;
	run-*) : > "$TW_RUN/toweros.${how#run-}" ;;
	esac
	run_bless
	check 'rc 0' eq "$rc" 0
	check 'bless-done' done_file
	check 'no rename' no_mv
	check 'no checks run' not called_like '^zpool'
	check 'no reboot' not called_like '^reboot'
	check 'logged' logged 'toweros-bless: .*hold'
done

t decline-no-other-blessed
world_ok
rm -f "$E/$OLD.conf"
fx_entry "$OLD+0-3.conf"
run_bless
check 'rc 0' eq "$rc" 0
check 'bless-done' done_file
check 'no rename' no_mv
check 'no checks run' not called_like '^zpool'
check 'logged' logged 'toweros-bless: .*no other counter-less'

t trial-file-missing
world_ok
rm -f "$E/$TRIAL"
fx_entry "$NEW+1-2.conf"
run_bless
check 'rc 0' eq "$rc" 0
check 'NO bless-done: the backstop stays armed (R18)' not done_file
check 'no rename' no_mv
check 'no reboot' not called_like '^reboot'
check 'logged' logged "toweros-bless: .*$TRIAL.*not on the stick"

t trial-file-unparsable
world_ok
echo 'auto-reboot-to-firmware-setup.conf' > "$TW_RUN/toweros/trial"
run_bless
check 'NO bless-done' not done_file
check 'no rename' no_mv

# ================================================================ the soak (R15)
t soak-all-pass-from-60
world_ok
run_bless
check 'rc 0' eq "$rc" 0
check 'renamed counter-less' renamed_to "$NEW.conf"
check 'renamed at 540, the first iteration ≥ 540 (never before)' eq "$(mv_at "$TRIAL")" 540
check 'only one mv' eq "$(ncalls '^mv@')" 1
check 'stick: counter-less entry present' test -f "$E/$NEW.conf"
check 'stick: trial entry gone' not test -e "$E/$TRIAL"
check 'stick: content kept' eq "$(cat "$E/$NEW.conf")" 'title trial'
check 'bless-done' done_file
check 'probe line in bless.log' grep -q "^[0-9-]*T[0-9:]*Z probe $NEW\$" "$TW_VARLOG/toweros/bless.log"
check 'probe synced: sync -f /var/log' called "sync -f $TW_VARLOG"
check 'probe → flock' before "sync -f $TW_VARLOG" 'flock 9'
check 'flock → remount,rw' before 'flock 9' "mount -o remount,rw $TW_STICK"
check 'remount,rw → rename' before_like '^mount -o remount,rw' '^mv@'
check 'rename → sync -f stick' before_like '^mv@' "^sync -f $TW_STICK\$"
check 'sync -f stick → remount,ro' before "sync -f $TW_STICK" "mount -o remount,ro $TW_STICK"
check 'lock file' test -e "$TW_RUN/toweros/stick.lock"
check 'no bare sync' not called 'sync '
check 'no reboot' not called_like '^reboot'
check 'watchdog daemon untouched' alive "$WD"
check 'zpool argv' called 'zpool list -H -o health nvme'
check 'ip argv' called 'ip -4 -o addr show dev br0'
check 'arping argv' called 'arping -q -f -c 3 -w 5 -I br0 198.51.100.1'
check 'virsh version' called 'virsh -c qemu:///system version'
check 'virsh autostart list' called 'virsh -c qemu:///system list --all --autostart --name'
check 'virsh domstate each' called 'virsh -c qemu:///system domstate web.lab.01'
check 'no domstate for the empty line' not called 'virsh -c qemu:///system domstate '
check 'blessed logged' logged "toweros-bless: blessed $NEW"

t bless-deletes-new-trial
# gen_install's mark of this trial (TowerOSNewTrial, R184) goes once the trial is blessed: from then on its failures
# before the stick are a blessed boot's, retried as ever. None there: nothing written
NT=$TW_EFIVARS/TowerOSNewTrial-$TW_GUID_TW
world_ok
fx_efivar_guid TowerOSNewTrial "$NEW" "$TW_GUID_TW"
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'the mark deleted' test ! -e "$NT"
check '...chattr -i first' called "chattr -i $NT"
check '...after the rename' before_like '^mv@' "^chattr -i $NT\$"
t bless-deletes-new-trial-last
world_ok
fx_efivar_guid TowerOSNewTrial "$NEW" "$TW_GUID_TW"
# chattr notes whether bless's record of the bless is there yet: a delete that hangs must not cost it
stub chattr 'grep -q " blessed '"$NEW"' " "$TW_VARLOG/toweros/bless.log" 2>/dev/null &&
grep -q "toweros-bless: blessed '"$NEW"'" "$TW_KMSG" && echo "chattr-after-verdict $*" >> "$T/calls"; exit 0'
run_bless
check '...after the blessed line and the verdict' called "chattr-after-verdict -i $NT"
# TowerOSEarlyFails, the count toweros-early keeps of an unrenamed trial's boots without a verdict (R201)
t bless-deletes-early-fails
world_ok
fx_efivar_guid TowerOSEarlyFails "2.$NEW" "$TW_GUID_TW"
stub chattr 'case "$*" in *TowerOSEarlyFails*) [ -e "$TW_RUN/toweros.bless-done" ] && echo fails-after-done >> "$T/calls" ;; esac; exit 0'
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'the count deleted: the verdict came' test ! -e "$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW"
check '...after bless-done (a delete that hangs costs no disarm)' called fails-after-done

t bless-no-new-trial
world_ok
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'no mark: no efivar written' not called_like '^chattr'

# bless-done before remount,ro would be a bug: the mount stub records it
t soak-done-after-ro
world_ok
stub mount 'case "$*" in *remount,ro*) [ -e "$TW_RUN/toweros.bless-done" ] && echo DONE-BEFORE-RO >> "$T/calls";; esac; exit 0'
fx_uptime 500
run_bless
check 'renamed' renamed_to "$NEW.conf"
check 'bless-done written after remount,ro' not called DONE-BEFORE-RO
check 'bless-done' done_file

t L2-mountpoint-trailing-slash
# a state-mounts line whose mountpoint has trailing slashes is the mountpoint the mount has (tower-state's reading), and
# a comment line is no state mount
world_ok
fx_uptime 500
printf '%s\n' '# the state datasets' 'nvme/sys/qemu /etc/libvirt/qemu/' 'nvme/sys/libvirt /var/lib/libvirt//' \
	'nvme/sys/log /var/log' > "$TW_SHARE/state-mounts"
run_bless
check 'L2 passes: blessed' renamed_to "$NEW.conf"
check 'no local failure logged' not logged 'local check failed'

t streak-reset-400-450
world_ok
sleep_hook
echo 'case $u in 400) echo SUSPENDED > "$T/stub/zpool.out";; 450) echo ONLINE > "$T/stub/zpool.out";; esac' > "$T/stub/at.sh"
run_bless
check 'renamed counter-less' renamed_to "$NEW.conf"
check 'at 540' eq "$(mv_at "$TRIAL")" 540

t streak-reset-400-500
world_ok
sleep_hook
echo 'case $u in 400) echo SUSPENDED > "$T/stub/zpool.out";; 500) echo ONLINE > "$T/stub/zpool.out";; esac' > "$T/stub/at.sh"
run_bless
check 'renamed counter-less' renamed_to "$NEW.conf"
check 'only after 6 passes following the failure (500..550)' eq "$(mv_at "$TRIAL")" 550

t streak-reset-late-failure-at-560
world_ok
fx_uptime 500
sleep_hook
# fails at 500 (whole loop until 560), then passes: 560..610 needed, but the deadline is 600
echo SUSPENDED > "$T/stub/zpool.out"
echo 'case $u in 560) echo ONLINE > "$T/stub/zpool.out";; esac' > "$T/stub/at.sh"
run_bless
check 'no counter-less rename' not renamed_to "$NEW.conf"
check 'soft reboot at the deadline (L passing, streak short)' called 'reboot '
check 'no mark bad' no_mv

# ================================================================ mark bad / soft reboot
for n in 1 2 3 4 5 6 7 8 9; do
	t "L$n-failing-until-600"
	world_ok
	fx_uptime 500
	break_L "$n"
	run_bless
	check "marked bad: $NEW+0-1.conf" renamed_to "$NEW+0-1.conf"
	check 'at the deadline 600' eq "$(mv_at "$TRIAL")" 600
	check 'stick: bad entry present' test -f "$E/$NEW+0-1.conf"
	check 'never counter-less' not test -e "$E/$NEW.conf"
	check 'no OneShot: the +0 name keeps it from booting again' no_oneshot
	check 'locked before remount,rw' before 'flock 9' "mount -o remount,rw $TW_STICK"
	check 'rename → sync -f stick → remount,ro' before "sync -f $TW_STICK" "mount -o remount,ro $TW_STICK"
	check 'no write probe' not called "sync -f $TW_VARLOG"
	check 'no bare sync' not called 'sync '
	check 'logged the failing check' logged "toweros-bless: .*L$n"
	if [ "$n" = 9 ]; then
		check 'L9: tw_hard_reboot (reboot -n -f)' called 'reboot -n -f'
		check 'L9: sysrq guard spawned' called_like '^setsid '
		check 'L9: no graceful reboot' not called 'reboot '
		check 'L9: rc 1 (reboot returned)' eq "$rc" 1
	else
		check 'graceful reboot' called 'reboot '
		check 'wd_drop before reboot' called 'reboot-after-wddrop '
		check 'watchdog daemon SIGKILLed' dead "$WD"
		check 'no reboot -n -f' not called 'reboot -n -f'
		check 'bless-done' done_file
		check 'rc 0' eq "$rc" 0
	fi
done

# ================================================================ the verdict of an L1 or L2 failure outlives the reboot (R190)
# with L1 or L2 failing, /var/log is RAM or a pool that cannot write: bless.log and kmsg go with the reboot. The verdict
# goes to the NV efivar TowerOSBlessVerdict too, before either reboot; the next boot's toweros-early moves it to boots
BV=$TW_EFIVARS/TowerOSBlessVerdict-$TW_GUID_TW
tok() { printf '%s' "$*" | tr -c 'A-Za-z0-9._+-' '_'; }
# bv_reboot: the reboot stub also notes whether the verdict efivar and bless-done were there by then
bv_reboot() {
	stub reboot 'grep -q "SIGKILLed the watchdog daemon" "$TW_KMSG" && echo "reboot-after-wddrop $*" >> "$T/calls"
[ -e "'"$BV"'" ] && echo "reboot-after-verdict $*" >> "$T/calls"; exit 0'
}
t verdict-efivar-L1
world_ok
fx_uptime 500
break_L 1
bv_reboot
fx_efivar_guid TowerOSBlessVerdict stale "$TW_GUID_TW" # an earlier one: its write starts with chattr -i, so the order shows
stub chattr '[ -e "$TW_RUN/toweros.bless-done" ] && echo "chattr-after-done $*" >> "$T/calls"; exit 0'
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'the verdict in TowerOSBlessVerdict' holds "$BV" "$(tok "marked-bad L1: nvme health SUSPENDED; $TRIAL -> $NEW+0-1.conf")"
check '...before the reboot' called 'reboot-after-verdict '
check '...written over the earlier one' called "chattr -i $BV"
check '...before bless-done (the backstop bounds the write)' not called "chattr-after-done -i $BV"
check 'said' logged "toweros-bless: the verdict recorded for the next boot in TowerOSBlessVerdict"
check 'graceful reboot' called 'reboot-after-wddrop '

t verdict-efivar-L2
world_ok
fx_uptime 500
break_L 2
run_bless
check 'the verdict names the state mount missing' holds "$BV" \
	"$(tok "marked-bad L2: nvme/sys/libvirt not on /var/lib/libvirt; $TRIAL -> $NEW+0-1.conf")"

t verdict-efivar-L1-L9
world_ok
fx_uptime 500
break_L 1
break_L 9
bv_reboot
run_bless
check 'the verdict' holds "$BV" "$(tok "marked-bad L1 L9: nvme health SUSPENDED; $TRIAL -> $NEW+0-1.conf")"
check '...before tw_hard_reboot' called 'reboot-after-verdict -n -f'
check "tw_hard_reboot's reason too" holds "$TW_EFIVARS/TowerOSHardReboot-$TW_GUID_TW" bless__marked_bad__watchdog_not_held

t verdict-efivar-rename-fails
world_ok
fx_uptime 500
break_L 2
stub mv 'exit 1'
run_bless
check 'the verdict names the OneShot' holds "$BV" \
	"$(tok "marked-bad L2: nvme/sys/libvirt not on /var/lib/libvirt; $TRIAL rename-failed oneshot=$OLD.conf")"

t verdict-efivar-probe
world_ok
fx_uptime 500
rm -rf "$TW_VARLOG"
: > "$TW_VARLOG"
run_bless
check 'a failed write probe is L1' holds "$BV" "$(tok "marked-bad L1(probe): $TRIAL -> $NEW+0-1.conf")"

t verdict-efivar-cut
world_ok
fx_uptime 500
break_L 1
break_L 2
mkdir -p "$TW_SHARE"
printf 'nvme/sys/%s /var/lib/%s\n' "$(printf 'x%.0s' $(seq 1 120))" y > "$TW_SHARE/state-mounts"
run_bless
check 'cut to 200 bytes' eq "$(tail -c +5 "$BV" | tr -d '\000' | wc -c | tr -d ' ')" 200

for n in 3 5 9; do
	t "verdict-efivar-none-L$n"
	# bless.log is on the pool then, which keeps the verdict
	world_ok
	fx_uptime 500
	break_L "$n"
	run_bless
	check 'marked bad' renamed_to "$NEW+0-1.conf"
	check 'no TowerOSBlessVerdict' not test -e "$BV"
done

t verdict-efivar-write-fails
world_ok
fx_uptime 500
break_L 1
mkdir -p "$BV" # a directory where the variable goes: the write fails
run_bless
check 'said' logged 'toweros-bless: could not record the verdict in TowerOSBlessVerdict'
check 'graceful reboot all the same' called 'reboot '

t L1-faulted
world_ok
fx_uptime 590
echo FAULTED > "$T/stub/zpool.out"
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"

t L1-degraded-passes
world_ok
fx_uptime 500
echo DEGRADED > "$T/stub/zpool.out"
run_bless
check 'renamed counter-less' renamed_to "$NEW.conf"

t L8-libvirtd-down
world_ok
fx_uptime 590
echo 1 > "$T/stub/virsh.version.rc"
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"

# virsh_doms NAME=STATE…: the autostart domains, in order, and their states. A name virsh does not know, or a word
# past the name, fails as the real virsh does; domstate drains its stdin, as a virsh fed the domain list would.
virsh_doms() {
	: > "$T/stub/virsh.doms"
	for _d; do printf '%s\n' "$_d" >> "$T/stub/virsh.doms"; done
	stub virsh 'case "$3" in
version) exit 0;;
list) sed "s/=.*//" "$T/stub/virsh.doms"; echo;;
domstate) cat > /dev/null; [ $# -eq 4 ] || exit 1
	awk -v n="$4" '"'"'index($0, n "=") == 1 { print substr($0, length(n) + 2); f = 1 } END { exit !f }'"'"' \
		"$T/stub/virsh.doms" || exit 1
	echo;;
*) exit 1;; esac'
}
WIN='virsh -c qemu:///system domstate win 11'

t L8-autostart-name-with-a-space
world_ok
fx_uptime 500
virsh_doms 'vm3=running' 'win 11=running'
run_bless < /dev/null
check 'blessed: every autostart domain runs' renamed_to "$NEW.conf"
check 'domstate asked by the whole name' called "$WIN"

t L8-autostart-name-with-a-space-shut-off
world_ok
fx_uptime 590
virsh_doms 'vm3=running' 'win 11=shut off'
run_bless < /dev/null
check 'not blessed' not renamed_to "$NEW.conf"
check 'marked bad on L8' renamed_to "$NEW+0-1.conf"
check 'logged L8' logged 'toweros-bless: marked bad: .*L8'
check 'domstate asked by the whole name, after the domain before it' called "$WIN"

t L9-no-daemon
world_ok
fx_uptime 590
echo sshd > "$TW_PROC/$WD/comm"
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'hard reboot' called 'reboot -n -f'

t L9-no-fd
world_ok
fx_uptime 590
rm -f "$TW_PROC/$WD/fd/3"
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'hard reboot' called 'reboot -n -f'

# L7: sshd itself listens on the host's address, at whatever port its configuration names and however it was started:
# netstat's name is the tail of its title, which holds its arguments (a cfgfile, a PidFile, -E), so the name is comm's
for l in 'sshd 198.51.100.10:2222 1204/sshd [listener] ' 'sshd 198.51.100.10:2300 54/sshd -p 2300 [li' \
	'sshd 198.51.100.10:22 64/site.conf [liste' 'sshd 198.51.100.10:22 79/other.pid [liste' \
	'sshd 198.51.100.10:22 94/sshd.log [listen' 'sshd.pam 198.51.100.10:22 111/sshd.pam [liste' \
	'sshd.krb5 198.51.100.10:22 112/sshd.krb5 [list' 'sshd.pam 198.51.100.10:22 113/site.conf [liste'; do
	t "L7-sshd[$l]"
	world_ok
	rm -r "$TW_PROC/1204"
	_o=${l#* * }
	comm "${_o%%/*}" "${l%% *}"
	listeners "${l#* }"
	run_bless
	check 'blessed' renamed_to "$NEW.conf"
	check 'at 540' eq "$(mv_at "$TRIAL")" 540
done

t L7-one-port-of-two
# sshd runs on the port it could bind, the other one another service's: the host is reached
world_ok
comm 25 nc
listeners '198.51.100.10:2222 25/nc' '198.51.100.10:22 1204/sshd [listener] '
run_bless
check 'blessed' renamed_to "$NEW.conf"

# no sshd on the host's address: nobody reaches the host, whatever else listens there. COMM - for a PID that is gone
for l in 'nc 198.51.100.10:22 25/nc' 'busybox 198.51.100.10:2222 25/busybox' 'nc 198.51.100.10:22 25/sshd [listener] ' \
	'sshd 127.0.0.1:22 1204/sshd [listener] ' 'sshd 198.51.100.100:22 1204/sshd [listener] ' 'nc 0.0.0.0:22 25/nc' \
	'sshd-session 198.51.100.10:8022 1310/sshd-session: ro' 'sshdog 198.51.100.10:22 25/sshdog' \
	'- 198.51.100.10:22 1204/sshd [listener] ' '- 198.51.100.10:22 -'; do
	t "L7-no-sshd[$l]"
	world_ok
	rm -r "$TW_PROC/1204"
	_o=${l#* * }
	[ "${l%% *}" = - ] || comm "${_o%%/*}" "${l%% *}"
	listeners "${l#* }"
	fx_uptime 500
	run_bless
	check 'marked bad' renamed_to "$NEW+0-1.conf"
	check '...on L7 alone' logged 'toweros-bless: marked bad: .*(failing: L7)'
done

t L7-pid-gone-for-one-poll
# sshd restarted between netstat's reading and comm's: that iteration fails, and the streak begins again
world_ok
sleep_hook
echo 'case $u in 500) rm -r "$TW_PROC/1204";; 510) mkdir "$TW_PROC/1204"; echo sshd > "$TW_PROC/1204/comm";; esac' > "$T/stub/at.sh"
run_bless
check 'blessed' renamed_to "$NEW.conf"
check '6 passes after the failure at 500 (510..560)' eq "$(mv_at "$TRIAL")" 560

t L7-netstat-bounded
# a netstat that hangs (a process whose command line cannot be read) ends after 30 s, a failure of that iteration
world_ok
stub timeout 'exec "$(PATH=$REALPATH command -v timeout)" "$@"'
run_bless
check 'under timeout 30' called 'timeout 30 netstat -ltnp'

t unrenamed-trial-marked-bad
world_ok
rm -f "$E/$TRIAL"
TRIAL=$NEW+3.conf
fx_entry "$TRIAL" "title trial"
echo "$TRIAL" > "$TW_RUN/toweros/trial"
fx_uptime 590
break_L 5
fx_efivar_guid TowerOSNewTrial "$NEW" "$TW_GUID_TW"
run_bless
check 'an unrenamed +3 file has no done count → +0-0' renamed_to "$NEW+0-0.conf"
check 'a trial marked bad keeps its TowerOSNewTrial mark' test -e "$TW_EFIVARS/TowerOSNewTrial-$TW_GUID_TW"
TRIAL=$NEW+2-1.conf

t only-arping-failing
world_ok
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
run_bless
check 'no rename' no_mv
check 'bless-done' done_file
check 'graceful reboot' called 'reboot '
check 'wd_drop before reboot' called 'reboot-after-wddrop '
check 'not a hard reboot' not called 'reboot -n -f'
check 'no lock taken' not called 'flock 9'
check 'rc 0' eq "$rc" 0
check 'soft reboot logged' logged 'toweros-bless: .*S1'

t L-flapping-soft-reboot
world_ok
fx_uptime 500
sleep_hook
# L5 fails on every other iteration: never 6 in a row, but passing at 600
echo 'case $(( (u / 10) % 2 )) in 1) echo down;; *) echo up;; esac > "$TW_SYS/class/net/br0/operstate"' > "$T/stub/at.sh"
echo down > "$TW_SYS/class/net/br0/operstate"
run_bless
check 'no rename' no_mv
check 'soft reboot' called 'reboot '

# ================================================================ unrenamed trial: bless does sd-boot's missed countdown (R128)
unrenamed() { # unrenamed FILE: the trial is FILE, which sd-boot could not rename (early's step 7 marker)
	rm -f "$E/$TRIAL"
	TRIAL=$1
	fx_entry "$TRIAL" "title trial"
	echo "$TRIAL" > "$TW_RUN/toweros/trial"
	: > "$TW_RUN/toweros/trial.unrenamed"
}

t unrenamed-trial-soft-reboot-counts-down
world_ok
unrenamed "$NEW+3.conf"
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
fx_efivar_guid TowerOSEarlyFails "1.$NEW" "$TW_GUID_TW"
run_bless
check 'the +3 file is renamed +2-1 (what sd-boot would have done)' renamed_to "$NEW+2-1.conf"
# a stick that drops its writes keeps +3, and a count that began again at each boot would let it boot itself for ever;
# on one that keeps them both counts reach their end at the third boot
check "toweros-early's count of its boots left (R201)" holds "$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW" "1.$NEW"
check 'under the stick lock' called 'flock 9'
check 'no OneShot: the trial boots again, counted' no_oneshot
check 'graceful reboot' called 'reboot '
check 'logged' logged 'toweros-bless: unrenamed trial .*+3.conf -> .*+2-1.conf'
TRIAL=$NEW+2-1.conf

t unrenamed-trial-soft-reboot-last-try
world_ok
unrenamed "$NEW+1-2.conf"
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
run_bless
check 'the last try: +1-2 becomes +0-3 (sd-boot never boots it again)' renamed_to "$NEW+0-3.conf"
check 'no OneShot needed' no_oneshot
check 'graceful reboot' called 'reboot '
TRIAL=$NEW+2-1.conf

t unrenamed-trial-soft-reboot-rename-fails
world_ok
unrenamed "$NEW+3.conf"
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
stub mv 'exit 1'
run_bless
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check 'graceful reboot' called 'reboot '
check 'logged' logged 'toweros-bless: .*OneShot'
TRIAL=$NEW+2-1.conf

t counted-trial-soft-reboot-unchanged
world_ok
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
run_bless
check 'a counted trial is not renamed by bless' no_mv
check 'no OneShot' no_oneshot

# ================================================================ mark bad, the rename failing: OneShot instead
# A trial whose +0 rename fails keeps a name sd-boot boots again (an unrenamed one is not even counted): before either
# reboot, LoaderEntryOneShot names the newest other blessed entry, an efivar write that needs no stick.
# oneshot_reboot: the reboot stub also notes whether the OneShot was written by then
oneshot_reboot() {
	stub reboot 'grep -q "SIGKILLed the watchdog daemon" "$TW_KMSG" && echo "reboot-after-wddrop $*" >> "$T/calls"
[ -e "'"$(efivar_path LoaderEntryOneShot)"'" ] && echo "reboot-after-oneshot $*" >> "$T/calls"; exit 0'
}

# default_is FILE: LoaderEntryDefault holds FILE (bless's pin of the fallback); no_default: it is absent
default_is() { holds "$(efivar_path LoaderEntryDefault)" "$1"; }
no_default() { [ ! -e "$(efivar_path LoaderEntryDefault)" ]; }
# MARK, bless's mark of a trial it did not bless (twin_pin's, under towerOS's GUID); mark_is ID: it holds ID
MARK=$TW_EFIVARS/TowerOSFailedTrial-$TW_GUID_TW
mark_is() { holds "$MARK" "$1"; }
# pin_is FILE: LoaderEntryDefault's value is FILE, whoever wrote it (a fixture's attributes are not efivar_set's)
pin_is() { eq "$(tail -c +5 "$(efivar_path LoaderEntryDefault)" 2> /dev/null | tr -d '\000')" "$1"; }
# sc_ran: tower-stick-check was started (real time, up to ~2 s), without the stick lock's fd 9
sc_ran() {
	_n=0
	while [ ! -e "$T/work/sc.ran" ] && [ "$_n" -lt 20 ]; do "$SLEEP_BIN" 0.1; _n=$((_n + 1)); done
	eq "$(cat "$T/work/sc.ran" 2> /dev/null)" no-fd9
}

t mark-bad-rename-fails-oneshot
world_ok
fx_uptime 590
break_L 5
stub mv 'exit 1'
oneshot_reboot
run_bless
check 'no +0 entry' not test -e "$E/$NEW+0-1.conf"
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check 'no twin: no Default pin (the trial counts down, or OneShot keeps it off once)' no_default
check '...and no tower-stick-check' not test -e "$T/work/sc.ran"
check '… written before the graceful reboot' called 'reboot-after-oneshot '
check 'wd_drop before the reboot' called 'reboot-after-wddrop '
check 'bless-done' done_file
check 'rc 0' eq "$rc" 0
check 'logged' logged "toweros-bless: marking $TRIAL bad failed (failing: L5); rebooting, OneShot $OLD.conf"
check 'bless.log: the verdict names the OneShot' \
	grep -q " marked-bad $NEW $TRIAL rename-failed oneshot=$OLD.conf failing=L5\$" "$TW_VARLOG/toweros/bless.log"

t mark-bad-rename-fails-oneshot-L9
world_ok
fx_uptime 590
break_L 9
stub mv 'exit 1'
oneshot_reboot
run_bless
check 'no +0 entry' not test -e "$E/$NEW+0-1.conf"
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check '… written before tw_hard_reboot' called 'reboot-after-oneshot -n -f'
check 'no graceful reboot' not called 'reboot '
check 'logged' logged "toweros-bless: marking $TRIAL bad failed (failing: L9); rebooting, OneShot $OLD.conf"

t mark-bad-remount-rw-fails-oneshot
world_ok
fx_uptime 590
break_L 5
stub mount 'case "$*" in *remount,rw*) exit 1;; esac; exit 0'
run_bless
check 'no rename without a rw stick' no_mv
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check 'graceful reboot' called 'reboot '

t mark-bad-unrenamed-rename-fails-oneshot
world_ok
unrenamed "$NEW+3.conf"
fx_uptime 590
break_L 5
stub mv 'exit 1'
run_bless
check 'still +3: sd-boot would boot it again, uncounted' test -f "$E/$NEW+3.conf"
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check 'graceful reboot' called 'reboot '
TRIAL=$NEW+2-1.conf

t mark-bad-rename-fails-oneshot-write-fails
world_ok
fx_uptime 590
break_L 5
stub mv 'exit 1'
mkdir -p "$(efivar_path LoaderEntryOneShot)" # a directory where the variable goes: the write fails
run_bless
check 'logged: no OneShot' logged "toweros-bless: marking $TRIAL bad failed (failing: L5); rebooting and no OneShot written"
check 'bless.log: oneshot=none' grep -q " marked-bad $NEW $TRIAL rename-failed oneshot=none failing=L5\$" \
	"$TW_VARLOG/toweros/bless.log"
check 'graceful reboot anyway' called 'reboot '
check 'rc 0' eq "$rc" 0

# ================================================================ /etc/toweros/host.conf: the site facts (R130)
t host-conf-overrides-the-defaults
world_ok
mkdir -p "$TW_ETC/toweros"
printf '%s\n' '# a different box' 'HOST_IP4=10.9.8.7/16' 'HOST_GW4=10.9.0.1' 'VFIO_BDFS="0000:05:00.0 0000:05:00.1"' \
	'HOST_USB_BDF=0000:07:00.0' > "$TW_ETC/toweros/host.conf"
pci 0000:05:00.0 vfio-pci
pci 0000:05:00.1 vfio-pci
pci 0000:07:00.0 xhci_hcd
pci 0000:03:00.0 nvidia # the default BDFs are not looked at
pci 0000:04:00.0 vfio-pci
echo '5: br0    inet 10.9.8.7/16 brd 10.9.255.255 scope global br0' > "$T/stub/ip.out"
listeners '10.9.8.7:22 1204/sshd [listener] '
run_bless
check 'blessed on the configured facts' renamed_to "$NEW.conf"
check 'S1 arpings the configured gateway' called_like '^arping .* 10\.9\.0\.1$'
check 'the file is logged' logged 'toweros-bless: host facts from .*host.conf'

t host-conf-no-passthrough
world_ok
mkdir -p "$TW_ETC/toweros"
printf '%s\n' '# a box with no passthrough (R170)' 'HOST_IP4=198.51.100.10/24' 'HOST_GW4=198.51.100.1' 'VFIO_BDFS=""' \
	'HOST_USB_BDF=""' > "$TW_ETC/toweros/host.conf"
pci 0000:03:00.0 nvidia # the default BDFs are not looked at
pci 0000:04:00.0 vfio-pci
run_bless
check 'blessed with no VFIO_BDFS and no HOST_USB_BDF' renamed_to "$NEW.conf"
check 'L3 logged as judging nothing' logged 'toweros-bless: no VFIO_BDFS: L3 judges nothing'
check 'L4 logged as judging nothing' logged 'toweros-bless: no HOST_USB_BDF: L4 judges nothing'

# L4: HOST_USB_BDF on the host's own driver, whichever kind of controller it is (R206: the stick may be on any). The
# names are what each PCI driver registers in sysfs (linux 6.18's struct pci_driver .name), not the modules'
for d in xhci_hcd xhci-pci-renesas ehci-pci uhci_hcd ohci-pci; do
	t "l4-usb-driver-$d"
	world_ok
	pci 0000:04:00.0 "$d"
	run_bless
	check "HOST_USB_BDF on $d: blessed" renamed_to "$NEW.conf"
done
# vfio-pci (a guest's), another driver, a module's name that no driver registers: marked bad; so is no driver at all
for d in vfio-pci ahci xhci_pci uhci-hcd none; do
	t "l4-usb-driver-$d"
	world_ok
	pci 0000:04:00.0 "$d"
	[ "$d" != none ] || rm -f "$TW_SYS/bus/pci/devices/0000:04:00.0/driver"
	run_bless
	check "HOST_USB_BDF on $d: marked bad, L4 alone failing" logged 'toweros-bless: marked bad: .*(failing: L4)'
	check '... not blessed' not renamed_to "$NEW.conf"
done

t bless-no-hostconf
# no built-in facts: with host.conf unreadable L3, L4, L6, L7 and S1 fail, naming the missing file
world_ok
rm -f "$TW_ETC/toweros/host.conf"
fx_uptime 590
run_bless
check 'no host.conf: marked bad, not blessed' renamed_to "$NEW+0-1.conf"
check 'L3 L4 L6 L7 fail' logged 'toweros-bless: marked bad: .*L3 L4 .*L6 L7'
check 'the detail says no host.conf' logged 'toweros-bless: .*L6.*no host.conf'
check 'S1 is named in the detail' logged 'toweros-bless: .*S1.*no host.conf'
check 'S1 does not arping a gateway it has none of' not called_like '^arping'
check 'no host address in the output' not grep -q '198\.51' "$TW_KMSG"

t host-conf-wrong-ip-marks-bad
world_ok
mkdir -p "$TW_ETC/toweros"
printf 'HOST_IP4=198.51.100.9/24\n' > "$TW_ETC/toweros/host.conf"
fx_uptime 590
run_bless
check 'L6 and L7 fail against the configured address' renamed_to "$NEW+0-1.conf"
check 'both named' logged 'toweros-bless: marked bad: .*L6 L7'

# ================================================================ bless.log verdicts, remount results
t verdict-logged-blessed
world_ok
run_bless
check 'bless.log: the probe' grep -q " probe $NEW\$" "$TW_VARLOG/toweros/bless.log"
check 'bless.log: the verdict' grep -q " blessed $NEW " "$TW_VARLOG/toweros/bless.log"

t verdict-logged-marked-bad
world_ok
fx_uptime 590
break_L 5
run_bless
check 'bless.log: marked bad, with the failing checks' grep -q " marked-bad $NEW .*L5" "$TW_VARLOG/toweros/bless.log"

t verdict-logged-soft-reboot
world_ok
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
run_bless
check 'bless.log: soft reboot' grep -q " soft-reboot $NEW " "$TW_VARLOG/toweros/bless.log"

t verdict-never-holds-bless
# bless.log is on the pool: with the pool suspended (L1 failing) the verdict's writer blocks in D state for good, and
# a bless that wrote the line itself would block too, before wd_drop and the reboot, until the backstop's 12 min. A
# FIFO nobody reads blocks a writer the same way. The verdict waits ≤ 2 s for its line and moves on.
world_ok
fx_uptime 590
break_L 5
mkdir -p "$TW_VARLOG/toweros"
rm -f "$TW_VARLOG/toweros/bless.log"
mkfifo "$TW_VARLOG/toweros/bless.log"
t0=$(date +%s)
timeout 20 "$BLESS"; rc=$?
check 'bless exits 0: the blocked verdict held nothing' eq "$rc" 0
check '… within 5 s' [ $(( $(date +%s) - t0 )) -le 5 ]
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'wd_drop before the graceful reboot' called 'reboot-after-wddrop '
timeout 2 cat "$TW_VARLOG/toweros/bless.log" > /dev/null 2>&1 # releases the writer still blocked on the FIFO
rm -f "$TW_VARLOG/toweros/bless.log"

t remount-ro-fails-logged
world_ok
stub mount 'case "$*" in *remount,ro*) exit 1;; esac; exit 0'
run_bless
check 'blessed anyway' renamed_to "$NEW.conf"
check 'the failed remount ro is logged' logged 'toweros-bless: .*remount.*ro.*failed'

# A trial that passed on a stick that refuses bless's write stays up, unblessed: sd-boot, which writes to that stick to
# count the trial down and then reads it, may boot nothing from it. stays_up WHY: all of that; its chattr stub, set by
# up_world, notes a stick lock still held when bless goes on to the efivars
up_world() {
	world_ok
	fx_efivar_guid TowerOSNewTrial "$NEW" "$TW_GUID_TW"
	fx_efivar_guid TowerOSEarlyFails "2.$NEW" "$TW_GUID_TW"
	stub chattr '[ ! -e /proc/self/fd/9 ] || echo locked-at-chattr >> "$T/calls"
[ -e "$TW_RUN/toweros.bless-done" ] || echo chattr-before-done >> "$T/calls"; exit 0'
	fx_uptime 500
}
OPS=operations.md # named in a message alone: no input of this suite (the lint of tests/stage-inputs.test.sh)
stays_up() {
	check 'rc 0' eq "$rc" 0
	check 'not blessed: said, with the reason and the way out' logged "toweros-bless: $NEW not blessed: the stick refuses writes ($1): replace it before the next reboot, which may not boot (docs/$OPS, \"A dead stick\"); this boot runs on unblessed, with no reboot"
	check 'never said blessed' not logged 'toweros-bless: blessed'
	check 'one verdict' eq "$(cut -d' ' -f2 "$TW_VARLOG/toweros/bless.log" | tr '\n' ' ')" 'probe stick-refused '
	check '...with the reason' grep -q "^[0-9-]*T[0-9:]*Z stick-refused $NEW $TRIAL uptime=[0-9]* streak=6: $1\$" "$TW_VARLOG/toweros/bless.log"
	check 'bless-done: the backstop disarmed' done_file
	check 'no reboot' not called_like '^reboot'
	check 'watchdog daemon untouched' alive "$WD"
	check 'no OneShot, no pin' eval 'no_oneshot && no_default'
	check 'stick back to ro' called "mount -o remount,ro $TW_STICK"
	check 'the stick lock let go' not called locked-at-chattr
	check "early's count deleted: the boot passed" test ! -e "$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW"
	check '...after bless-done' not called chattr-before-done
	check 'the mark of a new trial kept: it is one still' test -e "$TW_EFIVARS/TowerOSNewTrial-$TW_GUID_TW"
	check 'tower-stick-check started, for tower-health, without the stick lock fd' sc_ran
	rm -f "$T/work/sc.ran"
}

t remount-rw-fails
up_world
stub mount 'case "$*" in *remount,rw*) exit 1;; esac; exit 0'
run_bless
check 'no rename without a rw stick' no_mv
check 'logged' logged 'toweros-bless: .*remount.*rw.*failed'
stays_up 'it does not remount rw'

t passed-disarms-the-backstop-before-the-stick
# a stick that takes minutes to fail each write holds bless past the backstop's 720 s: a trial that passed is not its
# to end, so it is disarmed before the first of those writes, and only then
world_ok
DISARM=$TW_RUN/toweros/backstop.disarm
stub mount '[ -e "$TW_RUN/toweros/backstop.disarm" ] || echo "armed at $*" >> "$T/calls"
grep -q "toweros-bless: trial .* passed: writing the stick, the backstop disarmed" "$TW_KMSG" || echo "unsaid at $*" >> "$T/calls"; exit 0'
sleep_hook
echo '[ "$u" -ge 540 ] || [ ! -e "$TW_RUN/toweros/backstop.disarm" ] || echo disarmed-in-the-soak >> "$T/calls"' > "$T/stub/at.sh"
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'disarmed' test -e "$DISARM"
check '...before the remount rw' not called_like '^armed at .*remount,rw'
check '...and said by then: a write that hangs says nothing more' not called_like '^unsaid at .*remount,rw'
check '...not in the soak' not called disarmed-in-the-soak

t failed-leaves-the-backstop-armed
world_ok
fx_uptime 590
break_L 5
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'not disarmed: a hang here is its to end' test ! -e "$TW_RUN/toweros/backstop.disarm"

t disarm-fails
# the disarm that cannot be written is said, and the bless goes on
world_ok
mkdir -p "$TW_RUN/toweros/backstop.disarm"
run_bless
check 'said' logged "toweros-bless: trial $TRIAL passed: writing the stick, the backstop still armed (cannot write "
check 'blessed' renamed_to "$NEW.conf"

# ================================================================ hold mid-trial
t hold-created-after-k-iterations
world_ok
sleep_hook
echo '[ "$u" -ge 300 ] && : > "$TW_RUN/toweros.hold"' > "$T/stub/at.sh"
run_bless
check 'rc 0' eq "$rc" 0
check 'no mv' no_mv
check 'no reboot' not called_like '^reboot'
check 'no wd_drop' not logged 'SIGKILLed'
check 'watchdog daemon alive' alive "$WD"
check 'bless-done' done_file
check 'stopped at 300' eq "$(uptime_s)" 300

t hold-created-mid-trial-would-mark-bad
world_ok
fx_uptime 500
break_L 3
sleep_hook
echo '[ "$u" -ge 590 ] && : > "$TW_RUN/toweros.hold"' > "$T/stub/at.sh"
run_bless
check 'no mv' no_mv
check 'no reboot' not called_like '^reboot'
check 'no wd_drop' not logged 'SIGKILLed'
check 'bless-done' done_file

t hold-between-probe-and-lock
world_ok
fx_uptime 530
stub sync 'case "$*" in "-f $TW_VARLOG") : > "$TW_RUN/toweros.hold";; esac; exit 0'
run_bless
check 'rc 0' eq "$rc" 0
check 'probe ran' called "sync -f $TW_VARLOG"
check 'lock taken' called 'flock 9'
check 'no remount,rw' not called "mount -o remount,rw $TW_STICK"
check 'no rename' no_mv
check 'bless-done' done_file
check 'no reboot' not called_like '^reboot'

# a lock file that cannot be opened (here a directory of that name; busybox ash's `exec 9> DIR` ends the shell, and
# `command exec` does not): lock() returns non-zero. Nothing is renamed under a lock bless does not hold, and the
# backstop stays armed; a verdict that is a reboot anyway (mark_bad, the countdown) goes on and says so.
# nolock_soft_reboot: the bless rename tried at each poll from 580 s (the streak), never with the lock, then at the
# deadline the graceful reboot of a trial not blessed, never the backstop's hard one
nolock_soft_reboot() {
	check 'rc 0: the shell was not ended' eq "$rc" 0
	check 'logged, with where, at each poll: 580, 590, 600 s' \
		eq "$(grep -c 'toweros-bless: stick lock cannot be taken (before the rename)' "$TW_KMSG")" 3
	check '...and that it tries again' logged "toweros-bless: cannot bless $NEW without the stick lock: trying again at the next poll"
	check 'no rename' no_mv
	check 'no remount,rw' not called "mount -o remount,rw $TW_STICK"
	check 'the deadline ran' eq "$(uptime_s)" 600
	check 'logged: no stick lock' logged 'toweros-bless: deadline: not blessed (no stick lock to bless it)'
	check 'the backstop still armed: nothing was written' test ! -e "$TW_RUN/toweros/backstop.disarm"
	check '...nor said disarmed' not logged 'the backstop disarmed'
	check 'bless.log: soft-reboot' grep -q " soft-reboot $NEW no stick lock to bless it\$" "$TW_VARLOG/toweros/bless.log"
	check 'bless-done' done_file
	check 'the graceful reboot, after wd_drop' called 'reboot-after-wddrop '
	check 'not a hard reboot' not called 'reboot -n -f'
}
t lock-unopenable-before-the-rename
world_ok
fx_uptime 530
mkdir -p "$TW_RUN/toweros/stick.lock"
run_bless
nolock_soft_reboot

t lock-unopenable-before-marking-bad
world_ok
fx_uptime 590
echo FAULTED > "$T/stub/zpool.out"
mkdir -p "$TW_RUN/toweros/stick.lock"
run_bless
check 'logged, with where' logged 'toweros-bless: stick lock cannot be taken (before marking bad)'
check '...and that it goes on without it' \
	logged "toweros-bless: marking $TRIAL bad without the lock: the reboot is due all the same"
check 'the failing trial is marked bad all the same' renamed_to "$NEW+0-1.conf"
check '...then the reboot' called_like '^reboot'
check '...after wd_drop' called 'reboot-after-wddrop '
t lock-unopenable-hold-in-deadline-iteration
# the lock cannot be taken, and the hold is set inside the deadline iteration (by L1's zpool, after the iteration's
# own check): the hold is read on the failure branch too, so a failing trial is not marked bad
world_ok
fx_uptime 590
stub zpool 'u=$(cut -d. -f1 "$TW_PROC/uptime"); [ "$u" -lt 600 ] || : > "$TW_RUN/toweros.hold"; echo FAULTED'
mkdir -p "$TW_RUN/toweros/stick.lock"
run_bless
check 'rc 0' eq "$rc" 0
check 'deadline iteration ran' eq "$(uptime_s)" 600
check 'no rename' no_mv
check 'no reboot' not called_like '^reboot'
check 'no wd_drop' not logged 'SIGKILLed'
check 'bless-done' done_file
check 'logged the hold' logged 'toweros-bless: hold flag set (before marking bad)'
t lock-unopenable-before-the-countdown
# an unrenamed trial's countdown, the lock not taken: the rename all the same (a reboot is due), said
world_ok
unrenamed "$NEW+3.conf"
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
mkdir -p "$TW_RUN/toweros/stick.lock"
run_bless
check 'logged, with where' logged 'toweros-bless: stick lock cannot be taken (before the countdown)'
check '...and that it goes on without it' \
	logged "toweros-bless: counting $TRIAL down without the lock: the reboot is due all the same"
check 'counted down all the same' renamed_to "$NEW+2-1.conf"
check '...then the graceful reboot' called 'reboot-after-wddrop '
TRIAL=$NEW+2-1.conf
t flock-fails-before-the-rename
# a lock file that opens, and a flock that fails: the lock is not taken either, tried again at each poll
world_ok
fx_uptime 530
echo 1 > "$T/stub/flock.rc"
run_bless
nolock_soft_reboot
check 'flock tried twice an attempt (a signal may interrupt the first)' eq "$(grep -cx 'flock 9' "$T/calls")" 6
t flock-fails-one-poll
# both flocks of one poll fail (a blocking flock fails only when a signal interrupts it, EINTR, or on ENOLCK; a writer's
# lock held is waited for): the next poll takes it
world_ok
fx_uptime 530
stub flock 'n=$(($(cat "$T/work/nflock" 2> /dev/null || echo 0) + 1)); echo "$n" > "$T/work/nflock"; [ "$n" -gt 2 ]'
run_bless
check 'rc 0' eq "$rc" 0
check 'logged once' eq "$(grep -c 'toweros-bless: stick lock cannot be taken (before the rename)' "$TW_KMSG")" 1
check 'blessed under the lock at the next poll' renamed_to "$NEW.conf"
check '...at 590 s' eq "$(mv_at "$NEW.conf")" 590
check 'bless-done' done_file
check 'no reboot' not called_like '^reboot'
t flock-fails-once
# a flock that fails once (EINTR: a signal while it waits) is tried again: the lock taken, the rename made under it
world_ok
fx_uptime 530
stub flock 'n=$(($(cat "$T/work/nflock" 2> /dev/null || echo 0) + 1)); echo "$n" > "$T/work/nflock"; [ "$n" -gt 1 ]'
run_bless
check 'rc 0' eq "$rc" 0
check 'flock twice' eq "$(grep -cx 'flock 9' "$T/calls")" 2
check 'not logged as not taken' not logged 'stick lock cannot be taken'
check 'blessed under the lock' renamed_to "$NEW.conf"
check 'bless-done' done_file
t bless-done-unwritable
# bless-done cannot be made (a directory of that name: a failed redirection of :, a special builtin, would end the
# shell): logged, and the verdict goes on: a trial marked bad still reboots
world_ok
fx_uptime 590
echo FAULTED > "$T/stub/zpool.out"
mkdir -p "$TW_RUN/toweros.bless-done"
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'the reboot all the same, after wd_drop' called 'reboot-after-wddrop '
check 'logged' logged "toweros-bless: cannot write $TW_RUN/toweros.bless-done"
rm -f "$E/$NEW+0-1.conf" # the marked-bad entry has the trial's very bytes: no entry of a fresh world
world_ok
fx_uptime 530
mkdir -p "$TW_RUN/toweros.bless-done"
run_bless
check 'blessed: rc 0' eq "$rc" 0
check '...its line logged after it' logged "toweros-bless: blessed $NEW"

t hold-between-lock-and-mark-bad
world_ok
fx_uptime 590
break_L 2
stub flock ': > "$TW_RUN/toweros.hold"; exit 0'
run_bless
check 'lock taken' called 'flock 9'
check 'no rename' no_mv
check 'no reboot' not called_like '^reboot'
check 'bless-done' done_file

t hold-during-deadline-iteration-before-soft-reboot
# S1 fails, no L failure: the deadline iteration is a soft reboot. The hold appears inside that iteration
# (after the per-iteration check), so only the re-check just before the soft reboot can catch it.
world_ok
fx_uptime 590
stub arping 'u=$(cut -d. -f1 "$TW_PROC/uptime"); [ "$u" -ge 600 ] && : > "$TW_RUN/toweros.hold"; exit 1'
run_bless
check 'rc 0' eq "$rc" 0
check 'deadline iteration ran' eq "$(uptime_s)" 600
check 'no rename' no_mv
check 'no reboot' not called_like '^reboot'
check 'no wd_drop' not logged 'SIGKILLed'
check 'watchdog daemon alive' alive "$WD"
check 'bless-done' done_file
check 'logged the hold' logged 'toweros-bless: hold flag set (before the soft reboot)'

# ================================================================ the old rig words (R175): inert
t knob-word-inert
world_ok
fx_cmdline 'quiet toweros.rig toweros.bless_at=60'
run_bless
check 'renamed counter-less' renamed_to "$NEW.conf"
check 'at 540, not 110' eq "$(mv_at "$TRIAL")" 540
check 'the production soak and deadline' logged "toweros-bless: trial $TRIAL: soak until 540 s (streak 6), deadline 600 s"
check 'S1 ran' called_like '^arping'
check 'no rig mode line' not logged 'rig mode'
check 'no word of the knob logged' not logged 'bless_at'

t knob-word-inert-L3-L4-run
world_ok
fx_cmdline 'quiet toweros.rig toweros.bless_at=60'
fx_uptime 490
break_L 3
break_L 4
run_bless
check 'marked bad' renamed_to "$NEW+0-1.conf"
check 'at the deadline 600, not 120' eq "$(mv_at "$TRIAL")" 600
check 'L3 and L4 ran and failed' logged 'toweros-bless: marked bad: .*L3 L4'

t knob-word-inert-S1-runs
world_ok
fx_cmdline 'quiet toweros.rig toweros.bless_at=60'
fx_uptime 490
echo 1 > "$T/stub/arping.rc"
run_bless
check 'no rename' no_mv
check 'S1 failing: the deadline soft-reboots' called 'reboot-after-wddrop '
check 'at 600' eq "$(uptime_s)" 600

# ================================================================ names
t last-try-passing
world_ok
rm -f "$E/$TRIAL"
TRIAL=$NEW+0-3.conf
fx_entry "$TRIAL" "title trial"
echo "$TRIAL" > "$TW_RUN/toweros/trial"
fx_uptime 500
run_bless
check '+0-3 → counter-less' renamed_to "$NEW.conf"
check 'stick' test -f "$E/$NEW.conf"
TRIAL=$NEW+2-1.conf

t mark-bad-at-plus0
# a counted trial on its last try is +0-D already, mark_bad's name: nothing to rename, no repair said
world_ok
rm -f "$E/$TRIAL"
TRIAL=$NEW+0-3.conf
fx_entry "$TRIAL" "title trial"
echo "$TRIAL" > "$TW_RUN/toweros/trial"
fx_uptime 590
break_L 5
run_bless
check 'no mv' no_mv
check 'the entry kept' test -f "$E/$TRIAL"
check 'no repair said' not logged 'repaired'
check 'marked bad, said' logged "toweros-bless: marked bad: $TRIAL -> $TRIAL (failing: L5)"
check 'no OneShot: +0 boots no more' no_oneshot
check 'graceful reboot' called 'reboot-after-wddrop '
TRIAL=$NEW+2-1.conf

t duplicate-target-repaired
world_ok
# mv: noted when onto an existing name (a vfat rename onto a twin would free the clusters the other name uses)
stub mv 'eval "last=\${$#}"; [ ! -e "$last" ] || echo "MV-ONTO-EXISTING $last" >> "$T/calls"
PATH=$REALPATH exec mv "$@"'
fx_entry "$NEW.conf" "title stale half-rename"
fx_uptime 500
run_bless
check 'counter-less present' test -f "$E/$NEW.conf"
check 'with the trial file content' eq "$(cat "$E/$NEW.conf")" 'title trial'
check 'trial file gone' not test -e "$E/$TRIAL"
check 'no .tmp left' not test -e "$E/$NEW.conf.tmp"
check 'the trial file renamed onto the freed name' called "mv $E/$TRIAL $E/$NEW.conf"
check 'never mv onto an existing name' not called_like '^MV-ONTO-EXISTING'
check 'repair logged' logged 'repaired duplicate entries'
check 'bless-done' done_file

for u in counted unrenamed; do
	t "rename-fails-stays-up[$u]"
	# the rename fails for no twin (an I/O error); on an unrenamed trial too: nothing to count down, it passed
	up_world
	[ "$u" = counted ] || unrenamed "$NEW+3.conf"
	stub mv 'exit 1'
	run_bless
	stays_up "the rename of $TRIAL to $NEW.conf failed"
	check 'the trial file as it was' test -f "$E/$TRIAL"
	TRIAL=$NEW+2-1.conf

	t "rename-sync-fails-stays-up[$u]"
	# the rename is in the page cache, and its sync fails: the next boot may find the counted name again
	up_world
	[ "$u" = counted ] || unrenamed "$NEW+3.conf"
	stub sync 'case "$*" in "-f $TW_STICK") exit 1 ;; esac; exit 0'
	run_bless
	check 'the rename made' renamed_to "$NEW.conf"
	stays_up "the sync of the rename of $TRIAL to $NEW.conf failed"
	check 'the renamed entry not touched again' test -f "$E/$NEW.conf"
	TRIAL=$NEW+2-1.conf
done

for tw in "$NEW.conf:a cut bless" "$NEW.conf.tmp:an older image's cut repair"; do
	t "twin-not-blessed[${tw#*:}]"
	# the trial's id has a twin (a cut rename's two names on one chain [E30]): entry_rename refuses it, nothing renamed.
	# Neither a reboot of bless's own nor the backstop's: the host runs on unblessed (bless-done written), the trial
	# keeps its counter, the twin said with its way out, and tower-stick-check started at once, so that tower-health
	# reports the fault (its stick_check line) without waiting for the monthly run; detached, the stick lock's fd closed
	world_ok
	fx_entry "${tw%%:*}" "title trial"
	# the older repair copied FILE to NEWNAME.tmp, then replaced NEWNAME: a NEWNAME.tmp alone is never touched (the
	# rename onto a free NEWNAME frees no cluster; gen_install and tower-stick-check name it), a NEWNAME is repaired
	case $tw in *.tmp:*) fx_entry "$NEW.conf" "title stale" ;; esac
	fx_uptime 500
	run_bless
	check 'rc 0' eq "$rc" 0
	check 'nothing renamed' no_mv
	check 'both names kept' test -f "$E/$TRIAL" -a -f "$E/${tw%%:*}"
	check 'the twin said, with its way out' \
		logged "toweros-bless: entry_rename: refused, nothing renamed: loader/entries/.* holds the very bytes of .*On the pulled stick, run fsck\.vfat -r"
	check '...said once, whole (a record over 1024 bytes is dropped by /dev/kmsg)' \
		eq "$(grep -o 'holds the very bytes' "$TW_KMSG" | grep -c .)" 1
	check '...every record whole' whole
	check 'not blessed, said' logged "toweros-bless: $NEW not blessed: a twin on the stick (entry_rename's refusal above says the way out); the trial keeps its counter, and this boot runs on unblessed, with no reboot"
	check '...right after the refusal, its way out in full' eval \
		'grep -B 1 "toweros-bless: $NEW not blessed" "$TW_KMSG" | head -n 1 | grep -q "toweros-bless: entry_rename: refused, nothing renamed: .*so the stick is refused until it is gone\$"'
	check 'verdict line' grep -q "^[0-9-]*T[0-9:]*Z twin $NEW $TRIAL uptime=" "$TW_VARLOG/toweros/bless.log"
	check 'bless-done: the backstop disarmed' done_file
	check 'no reboot' not called_like '^reboot'
	check 'watchdog daemon untouched' alive "$WD"
	check 'stick back to ro' called "mount -o remount,ro $TW_STICK"
	_n=0
	while [ ! -e "$T/work/sc.ran" ] && [ "$_n" -lt 20 ]; do "$SLEEP_BIN" 0.1; _n=$((_n + 1)); done
	check 'tower-stick-check started' test -e "$T/work/sc.ran"
	check '...without the stick lock fd' eq "$(cat "$T/work/sc.ran" 2> /dev/null)" 'no-fd9'
	rm -f "$T/work/sc.ran" "$E/${tw%%:*}" "$E/$NEW.conf"
done

t twin-unrenamed-passes
# the two counted names a cut counting rename of sd-boot's leaves, the checks passing: the boot has its verdict, so
# early's count of the boots without one goes, and a healthy host never falls back on it
world_ok
unrenamed "$NEW+3.conf"
fx_entry "$NEW+2-1.conf" "title trial"
fx_efivar_guid TowerOSEarlyFails "3.$NEW" "$TW_GUID_TW"
stub chattr '[ -e "$TW_RUN/toweros.bless-done" ] || echo chattr-before-done >> "$T/calls"; exit 0'
fx_uptime 500
run_bless
check 'the verdict: twin' grep -q " twin $NEW $TRIAL uptime=" "$TW_VARLOG/toweros/bless.log"
check 'both names kept' test -f "$E/$NEW+3.conf" -a -f "$E/$NEW+2-1.conf"
check 'no reboot' not called_like '^reboot'
check 'no OneShot, no pin' eval 'no_oneshot && no_default'
check "early's count deleted" test ! -e "$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW"
check '...after bless-done' not called chattr-before-done
check 'tower-stick-check started' sc_ran
rm -f "$T/work/sc.ran"
TRIAL=$NEW+2-1.conf

t twin-count-not-deleted
world_ok
fx_entry "$NEW.conf" "title trial"
fx_efivar_guid TowerOSEarlyFails "2.$NEW" "$TW_GUID_TW"
stub chattr 'exit 0'
stub rm 'case "$*" in *TowerOSEarlyFails*) exit 1 ;; esac; PATH=$REALPATH exec rm "$@"'
fx_uptime 500
run_bless
check 'said' logged 'toweros-bless: could not delete TowerOSEarlyFails: '
check 'up all the same' not called_like '^reboot'
for tw in "$NEW+0-1.conf:L5:a cut mark_bad" "$NEW.conf:L5:a cut bless" "$NEW+0-1.conf:L9:a cut mark_bad, watchdog not held"; do
	t "twin-mark-bad-still-reboots[${tw##*:}]"
	# a trial that fails its checks with a twin of its id: mark_bad's rename is refused (nothing renamed), and the trial
	# still leaves as on any failed mark_bad rename: OneShot to the newest other blessed entry, then the reboot (the
	# graceful one, or the hard one when the watchdog is not held). Only a trial that passes stays up unblessed
	world_ok
	fx_entry "${tw%%:*}" "title trial"
	x=${tw#*:} x=${x%%:*}
	fx_uptime 590
	break_L "${x#L}"
	oneshot_reboot
	run_bless
	check 'rc as on any failed mark_bad rename' eq "$rc" "$([ "$x" = L9 ] && echo 1 || echo 0)"
	check 'nothing renamed' no_mv
	check 'both names kept' test -f "$E/$TRIAL" -a -f "$E/${tw%%:*}"
	check 'the twin said, with its way out' \
		logged "toweros-bless: entry_rename: refused, nothing renamed: loader/entries/.* holds the very bytes of .*On the pulled stick, run fsck\.vfat -r"
	check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
	check 'bless.log: the verdict names the OneShot' \
		grep -q " marked-bad $NEW $TRIAL rename-failed oneshot=$OLD.conf failing=$x\$" "$TW_VARLOG/toweros/bless.log"
	case $x in
	L9)
		check '...written before tw_hard_reboot' called 'reboot-after-oneshot -n -f'
		check 'no graceful reboot' not called 'reboot '
		;;
	*)
		check '...written before the graceful reboot' called 'reboot-after-oneshot '
		check 'wd_drop before the reboot' called 'reboot-after-wddrop '
		;;
	esac
	check 'no twin verdict' not grep -q ' twin ' "$TW_VARLOG/toweros/bless.log"
	check 'not logged as left up' not logged 'not blessed: a twin on the stick'
	check 'LoaderEntryDefault pins the fallback until the stick is repaired' default_is "$OLD.conf"
	check '...said' logged "toweros-bless: $TRIAL: its rename refused for a twin (the records above say the way out): LoaderEntryDefault $OLD\.conf pins the fallback at every boot until the stick is repaired and an install clears it"
	check 'TowerOSFailedTrial marks the id' mark_is "$NEW"
	check '...said' logged "; TowerOSFailedTrial $NEW marks the trial for the twin lines of gen_install and tower-stick-check, and the next install, once no twin is left, prunes $NEW and clears the pin and the mark"
	check 'tower-stick-check started, for tower-health, without the stick lock fd' sc_ran
	rm -f "$T/work/sc.ran"
done
t twin-unrenamed-countdown-still-reboots
# an unrenamed trial that does not pass by the deadline, with a twin of its id: the countdown's rename is refused, and
# the trial still leaves as on any failed countdown: OneShot, then the graceful reboot
world_ok
unrenamed "$NEW+3.conf"
fx_entry "$NEW+2-1.conf" "title trial" # a cut countdown of an earlier boot
fx_uptime 500
echo 1 > "$T/stub/arping.rc"
oneshot_reboot
run_bless
check 'nothing renamed' no_mv
check 'both names kept' test -f "$E/$NEW+3.conf" -a -f "$E/$NEW+2-1.conf"
check 'the twin said' logged "toweros-bless: entry_rename: refused, nothing renamed: loader/entries/$NEW+3\.conf holds the very bytes of loader/entries/$NEW+2-1\.conf"
check 'OneShot names the newest other blessed entry' oneshot_is "$OLD.conf"
check '...written before the graceful reboot' called 'reboot-after-oneshot '
check 'LoaderEntryDefault pins the fallback: an uncounted trial would else boot at every plain reboot' \
	default_is "$OLD.conf"
check 'TowerOSFailedTrial marks the id' mark_is "$NEW"
check 'tower-stick-check started' sc_ran
rm -f "$T/work/sc.ran"
TRIAL=$NEW+2-1.conf

# A cut bless leaves the trial's counted name and the counter-less one on one chain [E30]; the next boot's trial (the
# counted name, renamed by sd-boot meanwhile) then fails, and its rename to +0 is refused for that twin. The
# counter-less twin holds a trial that was not blessed: the way out empties it, never keeps it, and renames the counted
# one +0 or removes it; and LoaderEntryDefault pins the fallback, so that neither name boots as the default until the
# stick is repaired and an install clears the pin. TowerOSFailedTrial marks the id, so that the twin lines of
# gen_install and tower-stick-check say the same, and the next install prunes the id and clears the pin and the mark.
# The countdown of an unrenamed trial, refused so, the same
for tw in "$NEW+1-2.conf:L5:$NEW+0-2.conf:a bless cut, then a failing trial" \
	"$NEW+2-1.conf:S1:$NEW+0-1.conf:a bless cut, then a countdown"; do
	t "twin-counterless-not-kept[${tw##*:}]"
	world_ok
	x=${tw#*:} c=${x%%:*} x=${x#*:} z=${x%%:*}
	rm -f "$E/$TRIAL"
	TRIAL=${tw%%:*}
	fx_entry "$TRIAL" "title trial"
	echo "$TRIAL" > "$TW_RUN/toweros/trial"
	fx_entry "$NEW.conf" "title trial"
	case $c in
	S1) : > "$TW_RUN/toweros/trial.unrenamed"; fx_uptime 500; echo 1 > "$T/stub/arping.rc" ;;
	*) fx_uptime 590; break_L 5 ;;
	esac
	stub reboot '[ -e "'"$(efivar_path LoaderEntryDefault)"'" ] && echo "reboot-after-default $*" >> "$T/calls"; exit 0'
	run_bless
	check 'nothing renamed' no_mv
	check 'both names kept' test -f "$E/$TRIAL" -a -f "$E/$NEW.conf"
	check 'the counter-less twin is the name to empty, never kept' \
		logged "toweros-bless: entry_rename: refused, nothing renamed: loader/entries/$NEW\.conf holds the very bytes of loader/entries/$TRIAL, maybe a cut rename's second name for its clusters \[E30\], and the trial of its id was not blessed: never keep loader/entries/$NEW\.conf, which would boot it as blessed\. On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering loader/entries/$NEW\.conf whenever it asks which to truncate; then remove loader/entries/$NEW\.conf by hand, whatever fsck left in it, and remove loader/entries/$TRIAL too or rename it loader/entries/$z "
	check '...and what the next install does' logged "rename it loader/entries/$z (a +0 name: sd-boot boots it only when no other entry can)\. The next install, once no twin is left, prunes $NEW and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept\$"
	check '...said once, whole' eq "$(grep -c 'holds the very bytes' "$TW_KMSG")" 1
	check '...every record whole' whole
	check 'OneShot names the fallback' oneshot_is "$OLD.conf"
	check 'LoaderEntryDefault pins it' default_is "$OLD.conf"
	check '...before the reboot' called 'reboot-after-default '
	check 'TowerOSFailedTrial marks the id' mark_is "$NEW"
	check 'said, with the mark and the counter-less name never to keep' \
		logged "toweros-bless: $TRIAL: its rename refused for a twin (the records above say the way out): LoaderEntryDefault $OLD\.conf pins the fallback at every boot until the stick is repaired and an install clears it; TowerOSFailedTrial $NEW marks the trial for the twin lines of gen_install and tower-stick-check, and the next install, once no twin is left, prunes $NEW and clears the pin and the mark; $NEW\.conf holds a trial that was not blessed: empty it, never keep it\$"
	check 'tower-stick-check started, without the stick lock fd' sc_ran
	rm -f "$T/work/sc.ran"
	TRIAL=$NEW+2-1.conf
done
t twin-pin-write-fails
# a pin that cannot be written is said; the reboot comes all the same
world_ok
fx_entry "$NEW+0-1.conf" "title trial"
fx_uptime 590
break_L 5
mkdir -p "$(efivar_path LoaderEntryDefault)" # a directory where the variable goes: the write fails
run_bless
check 'said: no pin' logged "toweros-bless: $TRIAL: its rename refused for a twin (the records above say the way out), and no LoaderEntryDefault written (no other blessed entry, or the write failed): the trial may boot again at a plain reboot"
check 'graceful reboot anyway' called 'reboot '
check 'tower-stick-check started all the same' sc_ran
t twin-mark-write-fails
# a mark that cannot be written is said. A counted pair alone is then not pinned: without the mark, a name a repair
# leaves with tries would be a pending trial the pin never boots, and every install would refuse it; the trial counts
# down at plain reboots as before. With a counter-less twin (the name a plain reboot would boot as blessed) the pin
# comes all the same, and the line says the twin lines keep that name, which must be emptied. The reboot either way
world_ok
fx_entry "$NEW+0-1.conf" "title trial"
fx_uptime 590
break_L 5
mkdir -p "$MARK" # a directory where the variable goes: the write fails
run_bless
check 'a counted pair: no pin' no_default
check '...said' logged "toweros-bless: $TRIAL: its rename refused for a twin (the records above say the way out), and no LoaderEntryDefault written: without the mark, a name of $NEW a repair leaves with tries would be a pending trial the pin never boots, and every install would refuse it; the trial may boot again at a plain reboot, counting down; TowerOSFailedTrial not written\$"
check '...graceful reboot anyway' called 'reboot '
t twin-mark-write-fails-counterless
world_ok
fx_entry "$NEW.conf" "title trial"
fx_uptime 590
break_L 5
mkdir -p "$MARK"
run_bless
check 'a counter-less twin: the pin all the same' default_is "$OLD.conf"
check '...said' logged "toweros-bless: $TRIAL: its rename refused for a twin (the records above say the way out): LoaderEntryDefault $OLD\.conf pins the fallback at every boot until the stick is repaired and an install clears it; TowerOSFailedTrial not written: the twin lines of gen_install and tower-stick-check keep a counter-less twin of $NEW, which must be emptied all the same; $NEW\.conf holds a trial that was not blessed: empty it, never keep it\$"
check '...graceful reboot anyway' called 'reboot '
for m in "$NEW:its own id" "$OLD:another id"; do
	t "bless-mark[${m#*:}]"
	# a trial that passes, its id marked by an earlier boot of it (twin_pin's): the mark goes before the rename, so that
	# a counter-less twin of it, a cut rename's, is bless's to keep, and then the pin twin_pin wrote with it (the
	# fallback, OLD), whose one purpose is gone; a mark of another id, and its pin, are left as they are
	world_ok
	fx_efivar_guid TowerOSFailedTrial "${m%%:*}" "$TW_GUID_TW"
	fx_efivar LoaderEntryDefault "$OLD.conf"
	stub mv 'sed -i "\$d" "$T/calls"; [ ! -e "'"$MARK"'" ] || echo mark-at-mv >> "$T/calls"
echo "mv@$(cut -d. -f1 "$TW_PROC/uptime") $*" >> "$T/calls"; PATH=$REALPATH exec mv "$@"'
	run_bless
	check 'blessed' renamed_to "$NEW.conf"
	case ${m%%:*} in
	"$NEW")
		check 'the mark gone' not test -e "$MARK"
		check '...before the rename' not called 'mark-at-mv'
		check 'the pin gone' no_default
		check '...said' logged "toweros-bless: cleared TowerOSFailedTrial ($NEW) and LoaderEntryDefault ($OLD\.conf), the mark and the pin of an earlier boot of this trial: it passed\$"
		;;
	*)
		check 'the mark left' mark_is "$OLD"
		check '...the pin left' pin_is "$OLD.conf"
		;;
	esac
done
t bless-mark-other-pin
# its mark cleared, but LoaderEntryDefault names another entry than the fallback twin_pin pins: no pin of twin_pin's
# (a menu key's, the operator's), left for gen_install's step 9
world_ok
fx_entry memtest.conf 'title memtest'
fx_efivar_guid TowerOSFailedTrial "$NEW" "$TW_GUID_TW"
fx_efivar LoaderEntryDefault memtest.conf
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'the mark gone' not test -e "$MARK"
check 'the other pin left' pin_is memtest.conf
check 'said' logged "toweros-bless: cleared TowerOSFailedTrial ($NEW), the mark of an earlier boot of this trial: it passed (no pin of its own to clear)\$"
t bless-pin-not-cleared
# its pin that cannot be cleared: logged with the way to clear it by hand; the bless goes on
world_ok
fx_efivar_guid TowerOSFailedTrial "$NEW" "$TW_GUID_TW"
fx_efivar LoaderEntryDefault "$OLD.conf"
stub chattr 'exit 0'
stub rm 'case "$*" in *LoaderEntryDefault*) exit 1 ;; esac; PATH=$REALPATH exec rm "$@"'
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'the mark gone' not test -e "$MARK"
check 'logged, with the way' logged "toweros-bless: could not clear LoaderEntryDefault ($OLD\.conf), the pin of an earlier boot of this trial: clear it by hand: chattr -i $(efivar_path LoaderEntryDefault), then rm it\$"
t bless-mark-twin
# its id marked, and the bless rename refused for a twin (a counter-less twin, the cut rename of an earlier boot's
# bless): the trial passed, so the mark goes all the same, and the lines keep the counter-less name
world_ok
fx_entry "$NEW.conf" "title trial"
fx_efivar_guid TowerOSFailedTrial "$NEW" "$TW_GUID_TW"
fx_uptime 500
run_bless
check 'nothing renamed' no_mv
check 'the mark gone' not test -e "$MARK"
check 'the counter-less name kept' logged "toweros-bless: entry_rename: refused, nothing renamed: loader/entries/$TRIAL holds the very bytes of loader/entries/$NEW\.conf"
t bless-mark-not-cleared
# a mark of its id that cannot be cleared is logged, and the bless goes on; the pin twin_pin wrote with it stays (the
# mark left makes the twin lines say to empty a counter-less twin, which the pin keeps from booting)
world_ok
fx_efivar_guid TowerOSFailedTrial "$NEW" "$TW_GUID_TW"
fx_efivar LoaderEntryDefault "$OLD.conf"
stub chattr 'exit 0'
stub rm 'case "$*" in *TowerOSFailedTrial*) exit 1 ;; esac; PATH=$REALPATH exec rm "$@"'
run_bless
check 'blessed' renamed_to "$NEW.conf"
check 'logged, with the way' logged "toweros-bless: could not clear TowerOSFailedTrial ($NEW), the mark of an earlier boot of this trial: clear it by hand: chattr -i $MARK, then rm it\$"
check 'the mark left' mark_is "$NEW"
check '...and the pin with it' pin_is "$OLD.conf"

t trial-file-vanishes-before-rename
# a failed rename like any other (R18's backstop is for a trial file gone before the soak, when bless never acts). No
# write was refused: the line sends to the stick, not to a new one
world_ok
fx_uptime 530
stub flock 'rm -f "$TW_STICK/loader/entries/'"$TRIAL"'"; exit 0'
run_bless
check 'no rename' no_mv
check 'stick back to ro' called "mount -o remount,ro $TW_STICK"
check 'bless-done' done_file
check 'no reboot' not called_like '^reboot'
check 'not blessed, said' logged "toweros-bless: $NEW not blessed: $TRIAL is no longer on the stick (unplugged?): look at the stick before the next reboot, which may not boot"
check 'tells nobody to replace it' not logged 'replace it'
check 'the verdict' grep -q " not-renamed $NEW $TRIAL uptime=[0-9]* streak=6: $TRIAL is no longer on the stick\$" "$TW_VARLOG/toweros/bless.log"

t twin-check-cut-short
# entry_rename's rc 2 (a fork that failed: a host short of memory): nothing was written, and the stick is not at fault
up_world
_l=$TW_LIB
printf '. "%s"\nentry_rename() { return 2; }\n' "$_l" > "$T/work/lib.sh"
TW_LIB=$T/work/lib.sh
run_bless
TW_LIB=$_l
check 'rc 0' eq "$rc" 0
check 'no rename' no_mv
check 'no reboot' not called_like '^reboot'
check 'bless-done' done_file
check 'stick back to ro' called "mount -o remount,ro $TW_STICK"
check 'not blessed, said' logged "toweros-bless: $NEW not blessed: the check for twins before its rename was cut short, with no write tried: the next boot judges the trial again;"
check 'tells nobody to replace the stick' not logged 'replace it'
check 'the verdict' grep -q " not-renamed $NEW $TRIAL uptime=[0-9]* streak=6: the check for twins was cut short\$" "$TW_VARLOG/toweros/bless.log"

t write-probe-fails
world_ok
fx_uptime 500
rm -rf "$TW_VARLOG"
: > "$TW_VARLOG"
run_bless
check 'never counter-less' not renamed_to "$NEW.conf"
check 'probe failure is a local (L1) failure → marked bad at 600' renamed_to "$NEW+0-1.conf"
check 'logged' logged 'toweros-bless: .*write probe'

# ================================================================ init script
t initd
stub setsid
(
	after() { echo "after $*" >> "$T/calls"; }
	. "$INITD"
	depend
	start
	echo "start rc $?" >> "$T/calls"
)
"$SLEEP_BIN" 0.2
check 'depend: after sshd' called 'after sshd'
check 'start: setsid bless in the background' called 'setsid /usr/libexec/toweros/bless'
check 'start: rc 0' called 'start rc 0'
check 'shebang' eq "$(head -n 1 "$INITD")" '#!/sbin/openrc-run'

finish
