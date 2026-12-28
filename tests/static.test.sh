#!/bin/sh
# tests/static.test.sh: the static configuration of design §3.15 (the base's rootfs overlay files, config/cmdline,
# config/runlevels, config/order.expect) carries exactly its mandated lines; plus the cross-checks §5.1 names
# (config/bootstrap-modules = the 20 names, config/packages has blkid and !python3-pycache-pyc0). The base is generic
# (R171): rootfs/ and config/ carry no site value; a site's are rendered by its layer from sites/<site>/system.conf
# (tests/sections.test.sh, tests/modules.test.sh), and a site's own pins are its checks.sh (R170). The site these
# checks read is tests/fixtures/sites/full/, a made-up one with every section; the template is tests/example.test.sh's.
# Runs under busybox ash: docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh static
# shellcheck shell=sh disable=SC2016
. "$(dirname "$0")/harness.sh"

R=$ROOT/rootfs
C=$ROOT/config
S=$ROOT/tests/fixtures/sites/full/system.conf # every section, every upstream module, made up
# site_all FILE KIND NAME KEY: every value of KEY in [KIND NAME] ("-" for a singleton) of a system.conf, one per line,
# verbatim, through sysconf.awk's TAB records (harness.sh's site_val gives the first only)
site_all() {
	awk -f "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$1" 2> /dev/null |
		awk -F '\t' -v k="$2" -v n="$3" -v f="$4" '$1 == k && $2 == n && $3 == f { print $4 }'
}

# active FILE: the non-comment, non-blank lines, whitespace collapsed to one space and trimmed
active() {
	[ -f "$1" ] || { echo "MISSING $1"; return; }
	awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); gsub(/[ \t]+/, " ") } /^#/ || $0 == "" { next } { print }' "$1"
}
# exactly FILE: the active lines of FILE equal stdin (in order, normalised the same way)
exactly() {
	_want=$(awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); gsub(/[ \t]+/, " ") } $0 != "" { print }')
	_got=$(active "$1")
	[ "$_got" = "$_want" ] && return 0
	printf -- '--- want %s\n%s\n--- got\n%s\n' "${1#"$ROOT"/}" "$_want" "$_got"
	return 1
}
has() { active "$1" | grep -qxF -- "$2"; } # has FILE LINE (normalised)
line_is() { sed -n "$2p" "$1" | grep -q -- "$3"; } # line_is FILE N BRE

# ------------------------------------------------------------------------------------------- image.sh's root lock
t image-root-lock
# step 7's lock edit and its check, run on made-up shadow files: root's line is held to `root:*::` exactly, as
# layer-checks' base_owners holds it (class 8), so a base whose root is `root:*:19000:...` fails the build there
grep -n "etc/shadow" "$ROOT/build/image.sh" > "$T/img.shadow"
lock_edit() { # lock_edit LINE: image.sh's edit and check on a shadow file holding LINE
	mkdir -p "$T/img/etc"
	printf '%s\nbin:!::0:::::\n' "$1" > "$T/img/etc/shadow"
	_edit=$(sed -n 's/^[0-9]*:\(sed -i .*\)$/\1/p' "$T/img.shadow" | sed 's|\$S|$T/img|g')
	_chk=$(sed -n 's/^[0-9]*:\(grep -q .*\) || die .*$/\1/p' "$T/img.shadow" | sed 's|\$S|$T/img|g')
	[ -n "$_edit" ] && [ -n "$_chk" ] || return 2
	( eval "$_edit" && eval "$_chk" )
}
check 'step 7 has both the edit and its check' [ "$(wc -l < "$T/img.shadow")" -ge 2 ]
check 'an unlocked root:: (no password) is locked by the edit and passes' lock_edit 'root:::0:::::'
check 'the base shadow as Alpine 3.24 ships it (root:*::0:::::) passes as it is' lock_edit 'root:*::0:::::'
check 'root:*:19000: (a changed-password field) fails' not lock_edit 'root:*:19000:0:::::'
check 'root:!:: fails' not lock_edit 'root:!::0:::::'

# ------------------------------------------------------------------------------------------- config/cmdline
t cmdline
# the panic and pstore policy every site keeps; CPU isolation and the IOMMU words are the site's (the site's own checks)
for w in panic=10 watchdog_thresh=30 pstore.kmsg_bytes=4096; do
	check "config/cmdline has $w" sh -c 'printf " %s \n" "$(cat "$1")" | grep -qF " $2 "' _ "$C/cmdline" "$w"
done
check 'config/cmdline is one line' [ "$(wc -l < "$C/cmdline")" -eq 1 ]
check 'config/cmdline has no root= and no console=' not grep -qE '(^| )(root|console)=' "$C/cmdline"
# the CPU isolation and the IOMMU switch are the site's ([kernel] cmdline, which the build puts first, R171)
check 'config/cmdline is the generic line, no site word' eq "$(cat "$C/cmdline")" \
	'iommu=pt cpufreq.default_governor=performance panic=10 watchdog_thresh=30 pstore.kmsg_bytes=4096'

# ------------------------------------------------------------------------------------------- modprobe.d
t modprobe
# what any site keeps; the ids vfio-pci claims and the drivers a site blacklists are its own ([passthrough] ids,
# [kernel] blacklist: modprobe.d/site.conf, rendered by its layer, R171)
check 'modprobe.d/toweros.conf: exactly the generic lines' exactly "$R/etc/modprobe.d/toweros.conf" <<'EOF'
softdep xhci_pci pre: vfio-pci
install br_netfilter /bin/false
options softdog nowayout=1 soft_panic=1
blacklist iTCO_wdt
options tiny_power_button power_signal=12
EOF
check 'modprobe.d/toweros.conf: no vfio-pci ids line (the site'"'"'s [passthrough] ids)' \
	not grep -q 'vfio-pci ids=' "$R/etc/modprobe.d/toweros.conf"
check 'modprobe.d/toweros.conf: modprobe directives only' not sh -c 'awk '"'"'{ sub(/^[ \t]+/, "") } /^#/ || $0 == "" { next } { print $1 }'"'"' "$1" | grep -vxE "options|softdep|blacklist|install|alias|remove"' _ "$R/etc/modprobe.d/toweros.conf"
check 'tiny_power_button sends SIGUSR2, busybox init'"'"'s poweroff (R152)' [ "$(kill -l USR2)" = 12 ]
check 'no efi_pstore option (toweros-early alone sets its options, R206)' \
	not grep -rqE '^[[:space:]]*options[[:space:]]+efi_pstore' "$R/etc/modprobe.d"
check 'no modprobe.d/zfs.conf in the base (the ARC is the site'"'"'s [zfs])' [ ! -e "$R/etc/modprobe.d/zfs.conf" ]
check 'no modprobe.d/site.conf in the base (its layer renders it)' [ ! -e "$R/etc/modprobe.d/site.conf" ]
check 'modprobe.d/kvm.conf' exactly "$R/etc/modprobe.d/kvm.conf" <<'EOF'
options kvm ignore_msrs=1 halt_poll_ns=0
options kvm_intel nested=1
EOF
check 'no vfio-pci.allow_unsafe_interrupts anywhere' \
	not grep -rq 'allow_unsafe_interrupts' "$R/etc/modprobe.d" "$C/cmdline"
check '/etc/modules: tun vhost_net button evdev tiny_power_button' exactly "$R/etc/modules" <<'EOF'
tun
vhost_net
button
evdev
tiny_power_button
EOF
check "the base's policy asserts the fixed power button driver (R152; check.sh class 10, layer_checks)" \
	grep -qF "'^options tiny_power_button power_signal=12\$'" "$ROOT/rootfs/usr/lib/toweros/layer-checks.sh"

# ------------------------------------------------------------------------------------------- sysctl, udev, network
t network
# kernel.panic: Alpine's /usr/lib/sysctl.d/00-alpine.conf sets 120, and the sysctl service applies it after the
# cmdline's panic=10 (a booted image read 120, 2026-10-04); /etc/sysctl.d is applied after /usr/lib/sysctl.d
# the kernel log and kernel addresses kept from unprivileged readers, and no user namespaces (R187)
check 'sysctl.d/90-toweros.conf disables IPv6, restates the panic timeout and hardens the kernel' \
	exactly "$R/etc/sysctl.d/90-toweros.conf" <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
kernel.panic = 10
kernel.dmesg_restrict = 1
kernel.kptr_restrict = 2
user.max_user_namespaces = 0
EOF
check 'kernel.panic in 90-toweros.conf = config/cmdline panic=' [ \
	"$(active "$R/etc/sysctl.d/90-toweros.conf" | sed -n 's/^kernel\.panic = //p')" = "$(tr ' ' '\n' < "$C/cmdline" | sed -n 's/^panic=//p')" ]
check 'conf.d/sysctl rc_before networking (R19)' exactly "$R/etc/conf.d/sysctl" <<'EOF'
rc_before="networking"
EOF
# the NICs, the bridge, the address, the name and the resolvers are the site's: its layer renders them from [nic],
# [bridge] and [host] (sections.sh's render_own, R171); the base keeps only the loopback and a placeholder name
check 'no udev 70-toweros-net.rules in the base (the site'"'"'s [nic]s)' [ ! -e "$R/etc/udev/rules.d/70-toweros-net.rules" ]
check 'network/interfaces: the loopback only' exactly "$R/etc/network/interfaces" <<'EOF'
auto lo
iface lo inet loopback
EOF
check 'hostname: the base'"'"'s placeholder, toweros' eq "$(cat "$R/etc/hostname")" toweros
check 'hosts: localhost only' eq "$(cat "$R/etc/hosts")" "$(printf '127.0.0.1\tlocalhost')"
check 'no resolv.conf in the base (the site'"'"'s [host] dns)' [ ! -e "$R/etc/resolv.conf" ]

# ------------------------------------------------------------------------------------------- ssh
t ssh
# the base locks root out: the site's [user root] keys add ListenAddress, AllowUsers root and PermitRootLogin
# prohibit-password (sections.sh's render_edits, R171)
check 'sshd_config written fresh with exactly the §3.15 lines a site does not choose' exactly "$R/etc/ssh/sshd_config" <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowTcpForwarding local
Subsystem sftp internal-sftp
AuthorizedKeysFile .ssh/authorized_keys
X11Forwarding no
EOF
check 'sshd_config: no ListenAddress and no AllowUsers in the base' not grep -qiE '^[[:space:]]*(ListenAddress|AllowUsers)' "$R/etc/ssh/sshd_config"
check 'conf.d/sshd: rc_need networking, no oom setting (R20, R21)' exactly "$R/etc/conf.d/sshd" <<'EOF'
rc_need="networking"
EOF
check 'no root/ in the base (alpine-baselayout makes /root 0700, the layer root/.ssh)' [ ! -e "$R/root" ]
# the keys are the site's [user root] key values (R171), which the layer writes one per line into
# root/.ssh/authorized_keys: any site's (R170) are one public key each; which keys, and from where, is the site's own
# (its checks.sh)
site_all "$S" user root key > "$T/keys"
KN=$(wc -l < "$T/keys")
check '[user root] has a key' [ "$KN" -ge 1 ]
check '[user root]: no key value is blank or a comment' [ "$(active "$T/keys" | wc -l)" -eq "$KN" ]
check '[user root]: every key value is a single public key' [ "$(grep -o ' AAAA' "$T/keys" | wc -l)" -eq "$KN" ]

# ------------------------------------------------------------------------------------------- logging, libvirt
t services-conf
# -R HOST:PORT, a remote log store, is the site's (modules/syslog-remote); the rest is every site's
check 'conf.d/syslog: 4096 KiB x 9 rotations, after tower-state, no remote log store' exactly "$R/etc/conf.d/syslog" <<'EOF'
SYSLOGD_OPTS="-t -s 4096 -b 9"
rc_after="tower-state"
EOF
check 'conf.d/klogd' exactly "$R/etc/conf.d/klogd" <<'EOF'
KLOGD_OPTS=""
rc_after="tower-state"
EOF
check 'conf.d/virtlogd' exactly "$R/etc/conf.d/virtlogd" <<'EOF'
rc_after="tower-state"
EOF
check 'conf.d/libvirtd keeps the stock rc_need, no oom setting (R21)' exactly "$R/etc/conf.d/libvirtd" <<'EOF'
rc_need="net"
rc_after="tower-state"
EOF
check 'conf.d/libvirt-guests: shutdown, 180 s, no start, after nfs and samba; nothing else (R175: no lib.sh, no cmdline read)' \
	exactly "$R/etc/conf.d/libvirt-guests" <<'EOF'
LIBVIRT_SHUTDOWN="shutdown"
LIBVIRT_MAXWAIT="180"
LIBVIRT_START="no"
rc_after="nfs samba"
EOF
check 'libvirt/libvirtd.conf written fresh' exactly "$R/etc/libvirt/libvirtd.conf" <<'EOF'
log_outputs="3:syslog:libvirtd"
EOF
check 'libvirt/virtlogd.conf written fresh' exactly "$R/etc/libvirt/virtlogd.conf" <<'EOF'
log_outputs="3:syslog:virtlogd"
EOF
check 'libvirt/qemu.conf: QEMU and swtpm as qemu:kvm, not root (R187)' exactly "$R/etc/libvirt/qemu.conf" <<'EOF'
user = "qemu"
group = "kvm"
swtpm_user = "qemu"
swtpm_group = "kvm"
EOF
check 'no NAT network in the overlay' [ ! -e "$R/etc/libvirt/qemu" ]
check 'no libvirt hook in the overlay' [ ! -e "$R/etc/libvirt/hooks" ]

t libvirt-guests-word-inert
# the old rig word (R175) means nothing: the conf's own values on any cmdline
mw() { (. "$R/etc/conf.d/libvirt-guests"; printf '%s|%s|%s\n' "$LIBVIRT_SHUTDOWN" "$LIBVIRT_MAXWAIT" "$LIBVIRT_START"); }
fx_cmdline 'BOOT_IMAGE=/x panic=10 toweros.rig toweros.guests_maxwait=5'
check 'LIBVIRT_MAXWAIT="180" with toweros.guests_maxwait=5 on the cmdline' eq "$(mw)" 'shutdown|180|no'

# ------------------------------------------------------------------------------------------- check.sh class 14 (sizes)
# the build's own two size warnings (the compressed base, the version dir; R176): each line of check.sh run with a size
t check_sizes
szw() { # szw VAR BYTES: the warning of the check.sh line testing $VAR, run with VAR=BYTES
	_l=$(grep "^\[ \"\$$1\" -le " "$ROOT/build/check.sh")
	(warn() { echo "$*"; }; cz=0 vd=0; eval "$1=$2"; eval "$_l")
}
check 'the compressed base at 110 MB: silent' eq "$(szw cz 110000000)" ''
check 'the compressed base over it: warns' eq "$(szw cz 110000001)" '14 rootfs.cpio.zst is 110000001 B > 110 MB'
check 'the version dir at 0.30 GB: silent' eq "$(szw vd 300000000)" ''
check 'the version dir over it: warns' eq "$(szw vd 300000001)" '14 the version dir is 300000001 B > 0.30 GB'

# gen.sh's gen_no_pool takes nvme/sys/log for the sign that tower-init made them all: it makes them in this order (R208)
check "nvme/sys/log is the last of the base's state datasets" \
	[ "$(sed -n 's/^[[:space:]]*echo "\(nvme\/sys\/[^ ]*\) .*/\1/p' "$ROOT/build/image.sh" | tail -n 1)" = nvme/sys/log ]

# ------------------------------------------------------------------------------------------- check.sh class 15
# build/check-timers.sh: the production timer values, each set once and never again (R175: no knob), and the armed
# watchdog (R124)
CKT=$ROOT/build/check-timers.sh
mini() { # a copy of the files class 15 reads (no lib.sh: the conf.d files source nothing)
	rm -rf "$T/work/r"
	for _m in usr/libexec/toweros/backstop usr/libexec/toweros/bless etc/conf.d/watchdog etc/conf.d/libvirt-guests \
		etc/modprobe.d/toweros.conf; do
		mkdir -p "$T/work/r/${_m%/*}"
		cp "$R/$_m" "$T/work/r/$_m"
	done
}
ckt() { sh "$CKT" "$T/work/r" "$C/cmdline" > "$T/work/ckt" 2>&1; rc=$?; }
said() { grep -q -- "$1" "$T/work/ckt"; }

t check-timers-pass
mini
ckt
check 'the repo overlay passes class 15, with no lib.sh in the root' eq "$rc" 0
check '… silently' not test -s "$T/work/ckt"
check 'conf.d/watchdog sources with status 0 on a production cmdline' sh -c '. "$1"' sh "$R/etc/conf.d/watchdog"
check 'conf.d/libvirt-guests sources with status 0 on a production cmdline' sh -c '. "$1"' sh "$R/etc/conf.d/libvirt-guests"
check 'check.sh runs it as class 15' grep -q 'check-timers.sh' "$ROOT/build/check.sh"

for tamper in 'etc/conf.d/watchdog@s/-T 360/-T 60/@conf.d/watchdog gives' \
	'etc/conf.d/watchdog@s/-T 360/-T 180/@conf.d/watchdog gives' \
	'etc/conf.d/watchdog@s/-T 360/-T 20/@conf.d/watchdog gives' \
	'etc/modprobe.d/toweros.conf@s/^options softdog nowayout=1 soft_panic=1$/options softdog nowayout=1/@softdog options' \
	'etc/modprobe.d/toweros.conf@s/^options softdog nowayout=1 soft_panic=1$/options softdog soft_panic=1/@softdog options' \
	'etc/modprobe.d/toweros.conf@$a options softdog soft_noboot=1@softdog options' \
	'etc/modprobe.d/toweros.conf@$a options softdog soft_margin=20@softdog options' \
	'etc/modprobe.d/toweros.conf@$a install softdog /bin/false@softdog options' \
	'etc/modprobe.d/toweros.conf@/^blacklist iTCO_wdt$/d@blacklist iTCO_wdt' \
	'etc/modprobe.d/toweros.conf@$a options iTCO_wdt nowayout=1@iTCO_wdt' \
	'etc/conf.d/libvirt-guests@s/MAXWAIT="180"/MAXWAIT="60"/@conf.d/libvirt-guests gives' \
	'usr/libexec/toweros/backstop@s/^BACKSTOP_S=720$/BACKSTOP_S=240/@does not set BACKSTOP_S=720' \
	'usr/libexec/toweros/backstop@s/^EARLY_GUARD_S=300$/EARLY_GUARD_S=60/@does not set EARLY_GUARD_S=300' \
	'usr/libexec/toweros/bless@s/^BLESS_AT_S=540$/BLESS_AT_S=120/@does not set BLESS_AT_S=540' \
	'usr/libexec/toweros/bless@s/^BLESS_DEADLINE_S=600$/BLESS_DEADLINE_S=180/@does not set BLESS_DEADLINE_S=600' \
	'usr/libexec/toweros/backstop@$a BACKSTOP_S=60@assigns BACKSTOP_S again' \
	'usr/libexec/toweros/backstop@/^EARLY_GUARD_S=300$/a EARLY_GUARD_S=30; x=1@assigns EARLY_GUARD_S again' \
	'usr/libexec/toweros/bless@/^POLL_S=10$/a POLL_S=1@assigns POLL_S again' \
	'usr/libexec/toweros/bless@$a : ${BLESS_STREAK:=1}@assigns BLESS_STREAK again' \
	'usr/libexec/toweros/bless@$a export BLESS_DEADLINE_S=99@assigns BLESS_DEADLINE_S again' \
	'usr/libexec/toweros/bless@$a read -r BLESS_AT_S < /dev/null@assigns BLESS_AT_S again' \
	'usr/libexec/toweros/bless@/^BLESS_AT_S=540$/a BLESS_AT_S=540@does not set BLESS_AT_S=540 (exactly once)'; do
	f=${tamper%%@*} rest=${tamper#*@}
	t "check-timers-tampered[$f ${rest%%@*}]"
	mini
	sed "${rest%%@*}" "$R/$f" > "$T/work/r/$f"
	check 'the tamper took' not cmp -s "$R/$f" "$T/work/r/$f"
	ckt
	check 'class 15 fails' eq "$rc" 1
	check "naming it: ${rest#*@}" said "${rest#*@}"
done

t check-timers-conf-guarded
# a cmdline-keyed second assignment in a conf.d file: the sourced value on the production cmdline is still right, so
# only the constant rule sees it (a site's rootfs/ may lay its own conf.d file: base_timers is its one guard)
mini
printf '%s\n' 'case " $(cat "${TW_PROC:-/proc}/cmdline") " in *" toweros.wd_t=20 "*) WATCHDOG_OPTS="-T 20" ;; esac' \
	>> "$T/work/r/etc/conf.d/watchdog"
ckt
check 'conf.d/watchdog: class 15 fails' eq "$rc" 1
check '... naming it' said 'etc/conf.d/watchdog assigns WATCHDOG_OPTS again'
mini
printf '%s\n' 'case " $(cat "${TW_PROC:-/proc}/cmdline") " in *" toweros.guests_maxwait=5 "*) LIBVIRT_MAXWAIT=5 ;; esac' \
	>> "$T/work/r/etc/conf.d/libvirt-guests"
ckt
check 'conf.d/libvirt-guests: class 15 fails' eq "$rc" 1
check '... naming it' said 'etc/conf.d/libvirt-guests assigns LIBVIRT_MAXWAIT again'

t check-timers-old-knob-lines
# the old rig knob lines, each under its guard, are second assignments now: any is a miss (R175)
mini
printf '%s\n' 'if n=$(tw_rig_val toweros.backstop_s 180 720); then' '	BACKSTOP_S=$n' 'fi' >> "$T/work/r/usr/libexec/toweros/backstop"
printf '%s\n' 'if n=$(tw_rig_val toweros.bless_at 60 540); then' '	BLESS_AT_S=$n BLESS_DEADLINE_S=$((n + 60))' 'fi' >> "$T/work/r/usr/libexec/toweros/bless"
ckt
check 'class 15 fails' eq "$rc" 1
check 'naming the backstop line' said "assigns BACKSTOP_S again: 'BACKSTOP_S=\$n'"
check 'naming the bless line, for each constant' said "assigns BLESS_AT_S again: 'BLESS_AT_S=\$n BLESS_DEADLINE_S="
check '… and BLESS_DEADLINE_S' said 'assigns BLESS_DEADLINE_S again'

t check-timers-kmod
# modprobe.d as kmod 34 reads it (modules.sh's modprobe_lines, which check-timers.sh sources) and applies it: a
# continued line, an install whose name (a pattern) matches softdog, iTCO-wdt for iTCO_wdt; OpenRC's
# conf.d/NAME.RUNLEVEL, read in place of conf.d/NAME
for v in 'options soft\\\ndog soft_noboot=1@softdog options' 'install soft* /bin/true@softdog options' \
	'options iTCO-wdt nowayout=1@sets an iTCO_wdt option'; do
	mini
	# shellcheck disable=SC2059 # the case is the format: its \\ and \n
	printf "${v%@*}\n" > "$T/work/r/etc/modprobe.d/site.conf"
	ckt
	check "class 15 fails: ${v%@*}" eq "$rc" 1
	check "... naming it: ${v#*@}" said "${v#*@}"
done
for f in watchdog.sysinit libvirt-guests.shutdown; do
	mini
	printf 'WATCHDOG_OPTS="-T 60"\nLIBVIRT_MAXWAIT="10"\n' > "$T/work/r/etc/conf.d/$f"
	ckt
	check "class 15 fails: conf.d/$f" eq "$rc" 1
	check '... naming it' said "/etc/conf.d/$f is present"
done
# only what kmod 34 reads counts towards class 15's requirements: a top-level *.conf (no dot file, no other name, no
# subdir), the first of a name in kmod's order of the dirs (etc/, run/, usr/local/lib/, usr/lib/, lib/; measured):
# the softdog line or the iTCO_wdt blacklist moved to a file kmod skips is missing (class 10 refuses the layout too)
for v in 'etc/modprobe.d/softdog.txt@softdog options are' 'etc/modprobe.d/sub/softdog.conf@softdog options are' \
	'etc/modprobe.d/.softdog.conf@softdog options are' 'usr/lib/modprobe.d/toweros.conf@softdog options are'; do
	mini
	f=${v%@*}
	mkdir -p "$T/work/r/${f%/*}"
	grep -v '^options softdog ' "$T/work/r/etc/modprobe.d/toweros.conf" > "$T/work/tc"
	if [ "$f" = usr/lib/modprobe.d/toweros.conf ]; then
		# the same name in a later dir: etc/'s copy shadows it
		cp "$T/work/r/etc/modprobe.d/toweros.conf" "$T/work/r/$f"
	else
		printf 'options softdog nowayout=1 soft_panic=1\n' > "$T/work/r/$f"
	fi
	cp "$T/work/tc" "$T/work/r/etc/modprobe.d/toweros.conf"
	ckt
	check "class 15 fails: the softdog line only in $f" eq "$rc" 1
	check "... naming it: ${v#*@} ''" said "${v#*@} ''"
done
mini
sed -i '/^blacklist iTCO_wdt$/d' "$T/work/r/etc/modprobe.d/toweros.conf"
printf 'blacklist iTCO_wdt\n' > "$T/work/r/etc/modprobe.d/itco.conf.bak"
ckt
check 'class 15 fails: the iTCO_wdt blacklist only in a file kmod skips' eq "$rc" 1
check "... naming it" said "has no 'blacklist iTCO_wdt'"
# and what kmod skips sets nothing: a shadowed copy, a non-.conf file, a subdir's
for f in usr/lib/modprobe.d/toweros.conf lib/modprobe.d/x.conf usr/local/lib/modprobe.d/x.conf \
	etc/modprobe.d/soft.txt etc/modprobe.d/sub/x.conf; do
	mini
	mkdir -p "$T/work/r/${f%/*}"
	printf 'options softdog soft_noboot=1\noptions iTCO_wdt nowayout=1\n' > "$T/work/r/$f"
	# a later dir's x.conf, shadowed by an earlier dir's
	case $f in lib/* | usr/local/*)
		case $f in lib/*) d=usr/lib/modprobe.d ;; *) d=run/modprobe.d ;; esac
		mkdir -p "$T/work/r/$d"
		printf '# shadows /%s\n' "$f" > "$T/work/r/$d/x.conf"
		;;
	esac
	ckt
	check "class 15 passes: what kmod skips sets nothing ($f)" eq "$rc" 0 || sed 's/^/    /' "$T/work/ckt"
done
# ...and what kmod reads where it reads it (measured): usr/local/lib/'s q.conf comes before usr/lib/'s, and a
# directory named zz.conf in etc/ is skipped ("Directories inside directories are not supported"), hiding no zz.conf
# of a later dir: soft_noboot=1 there is applied
for v in 'usr/local/lib/modprobe.d/q.conf@usr/lib/modprobe.d/q.conf' 'usr/lib/modprobe.d/zz.conf@etc/modprobe.d/zz.conf/'; do
	mini
	f=${v%@*} g=${v#*@}
	mkdir -p "$T/work/r/${f%/*}" "$T/work/r/${g%/*}"
	printf 'options softdog soft_noboot=1\n' > "$T/work/r/$f"
	case $g in */) mkdir -p "$T/work/r/$g" ;; *) : > "$T/work/r/$g" ;; esac
	ckt
	check "class 15 fails: soft_noboot=1 in $f, beside /$g" eq "$rc" 1
	check '... naming it' said "softdog options are 'options softdog nowayout=1 soft_panic=1 options softdog soft_noboot=1'"
done

# a softdog.* word in an entry's options is lib.sh's opt_refused's (tests/lib.test.sh), check.sh class 11's

# ------------------------------------------------------------------------------------------- time, disks, cron
t chrony-smartd-cron
check 'chrony.conf: NTS servers (no pool), the first update trusting the RTC, cookies in RAM' exactly "$R/etc/chrony/chrony.conf" <<'EOF'
server time.cloudflare.com iburst nts
server nts.netnod.se iburst nts
server ptbtime1.ptb.de iburst nts
nocerttimecheck 1
ntsdumpdir /var/lib/chrony
driftfile /var/lib/chrony/chrony.drift
makestep 1.0 3
rtcsync
cmdport 0
EOF
# the devices smartd tests, and when, are the site's (modules/smartd renders them after the base's comment lines)
check 'smartd.conf: comment lines only (no device, no DEVICESCAN)' [ -z "$(active "$R/etc/smartd.conf")" ]
check 'smartd.conf: it has its comment lines (the smartd module keeps them)' grep -q '^#' "$R/etc/smartd.conf"
check 'no conf.d/smartd in the base (the smartd module'"'"'s)' [ ! -e "$R/etc/conf.d/smartd" ]
# -d removable only covers one missing disk: with no listed disk present (a pool pulled, say)
# smartd 7.5 exits 17 "Unable to monitor any SMART enabled devices" and the service shows crashed; `-q errors`
# exits 17 too (measured); `-q never` keeps it running with 0 devices (seen in a booted image)
check 'modules/smartd conf.d/smartd: smartd stays up with no device present' \
	exactly "$ROOT/modules/smartd/files/etc/conf.d/smartd" <<'EOF'
command_args="-q never"
EOF
# every site: the stock periodic lines and the stick check; the scrubs ([pool] scrub-day) and the VM replicas
# (modules/vm-backup) are the site's, appended by its layer
check 'crontabs/root: exactly the periodic lines and the stick check' exactly "$R/etc/crontabs/root" <<'EOF'
*/15 * * * * run-parts /etc/periodic/15min
0 * * * * run-parts /etc/periodic/hourly
0 2 * * * run-parts /etc/periodic/daily
0 3 * * 6 run-parts /etc/periodic/weekly
0 5 1 * * run-parts /etc/periodic/monthly
0 4 1 * * /usr/local/sbin/tower-stick-check
EOF
check 'every crontab line has 6+ fields' \
	[ "$(active "$R/etc/crontabs/root" | awk 'NF < 6' | wc -l)" -eq 0 ]

# ------------------------------------------------------------------------------------------- paths
t paths
check 'mnt/user is a symlink' [ -L "$R/mnt/user" ]
check 'mnt/user points at the relative hdd' [ "$(readlink "$R/mnt/user")" = hdd ]
# the VMs' firmware is the ovmf apk's /usr/share/OVMF (R148): nothing vendored, no pin to keep
check 'no vendored firmware in the overlay (R148)' [ ! -e "$R/usr/share/qemu" ]
check 'no firmware pin in config/ (R148)' not sh -c 'ls "$1"/*ovmf* >/dev/null 2>&1' _ "$C"
check "the ovmf package is in the image (its /usr/share/OVMF is every definition's firmware, R148)" grep -qx 'ovmf' "$C/packages"
check 'acpi PWRF not overlaid (stock poweroff)' [ ! -e "$R/etc/acpi" ]
check 'no /etc/hostid in the overlay' [ ! -e "$R/etc/hostid" ]
check 'no private key material under rootfs/, modules/ or sites/' not grep -rlqs 'PRIVATE KEY' "$R" "$ROOT/modules" "$ROOT/sites"
check 'no root.hash / seed under rootfs/, modules/ or sites/' \
	[ -z "$(find "$R" "$ROOT/modules" "$ROOT/sites" \( -name 'root.hash' -o -name 'seed' \) 2> /dev/null)" ]
check 'nothing in the static config binds 0.0.0.0' \
	not grep -rqF '0.0.0.0' "$R/etc/ssh" "$R/etc/conf.d" "$R/etc/network" "$R/etc/libvirt"
check 'no rootfs/etc/toweros/: host.conf, pools and the site copy are the layer'"'"'s' [ ! -e "$R/etc/toweros" ]
check 'no etc/toweros-features in the base (the layer renders it from the enabled modules)' [ ! -e "$R/etc/toweros-features" ]
check 'no rootfs-*/ overlay dirs: samba and nfs are modules (R171)' [ -z "$(cd "$ROOT" && ls -d rootfs-* 2> /dev/null)" ]

# ------------------------------------------------------------------------------------------- the base is generic (R171)
t no-site-values
# a site's system.conf is the one place its facts are declared: none of the full site's addresses, MACs, PCI functions
# or PCI ids may be written anywhere in the base (rootfs/etc/, config/) or an upstream module (modules/)
check 'the full site'"'"'s system.conf exists' [ -f "$S" ]
LC_ALL=C awk -f "$ROOT/rootfs/usr/lib/toweros/sysconf.awk" "$S" | cut -f4 > "$T/values"
{
	grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$T/values"            # ip4, gw4, dns, the keys' from=, listen, to
	grep -oE '([0-9a-f]{2}:){5}[0-9a-f]{2}' "$T/values"           # the NICs
	grep -oE '[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]' "$T/values" # [passthrough] bdfs, usb-bdf
	tr ' ,="' '\n\n\n\n' < "$T/values" | grep -xE '[0-9a-f]{4}:[0-9a-f]{4}' # [passthrough] ids
} | LC_ALL=C sort -u > "$T/site-values"
check 'the values were read (ip4, gw4, both MACs, three PCI functions, two ids at least)' [ "$(wc -l < "$T/site-values")" -ge 12 ]
for v in 198.51.100.10 198.51.100.1 02:00:00:00:00:10 0000:03:00.0 1af4:10f0; do
	check "the list has $v" grep -qxF "$v" "$T/site-values"
done
: > "$T/hits"
while read -r v; do
	# the value as a whole token: not inside a longer number, address or id
	e=$(printf '%s' "$v" | sed 's/[.]/\\./g')
	grep -rlE "(^|[^0-9A-Fa-f.:])$e([^0-9A-Fa-f.]|\$)" "$R/etc" "$C" "$ROOT/modules" 2> /dev/null | sed "s|^$ROOT/|$v in |" >> "$T/hits"
done < "$T/site-values"
check "none of them occurs under rootfs/etc/, config/ or modules/ ($(head -n 3 "$T/hits" | tr '\n' ' '))" [ ! -s "$T/hits" ]

# ------------------------------------------------------------------------------------------- runlevels
t runlevels
# smartd and beszel-agent are their modules' [service] runlevels (R171): the base's list is every site's
check 'config/runlevels = the base list less the modules'"'"' services, watchdog before toweros-early (R7)' exactly "$C/runlevels" <<'EOF'
sysinit devfs
sysinit sysfs
sysinit watchdog
sysinit toweros-early
sysinit cgroups
sysinit udev
sysinit udev-trigger
sysinit udev-settle
boot hwclock
boot modules
boot sysctl
boot hostname
boot networking
boot sshd
boot toweros-bless
default zfs-import
default tower-state
default syslog
default klogd
default pstore-archive
default chronyd
default acpid
default zfs-zed
default crond
default virtlogd
default libvirtd
default libvirt-guests
default zfs-import-hdd
shutdown killprocs
shutdown mount-ro
EOF
for m in smartd beszel; do
	check "modules/$m puts its service in the default runlevel" grep -qx 'runlevel = default' "$ROOT/modules/$m/module.conf"
done
# what a live switch does to them (R177): smartd and samba are reloaded when the file they read changes (their init
# scripts' reload, a HUP, re-reads it); nfs has none, as its reload re-exports only and a restart drops the clients
check 'modules/smartd: restart-on its smartd.conf' \
	grep -qx 'restart-on = /etc/smartd.conf' "$ROOT/modules/smartd/module.conf"
check 'modules/samba: restart-on its smb.conf' \
	grep -qx 'restart-on = /etc/samba/smb.conf' "$ROOT/modules/samba/module.conf"
check 'modules/samba: its [service] has no runlevel' not grep -q '^runlevel' "$ROOT/modules/samba/module.conf"
check 'modules/nfs: no [service]' not grep -q '^\[service' "$ROOT/modules/nfs/module.conf"
check 'every runlevels line is <runlevel> <service>' \
	[ "$(active "$C/runlevels" | awk 'NF != 2 || $1 !~ /^(sysinit|boot|default|shutdown)$/' | wc -l)" -eq 0 ]
check 'no service in two runlevels' [ -z "$(active "$C/runlevels" | awk '{print $2}' | sort | uniq -d)" ]
check 'samba is in no runlevel' not grep -q ' samba$' "$C/runlevels"
check 'nfs is in no runlevel (import-hdd starts it, R149)' not grep -q ' nfs$' "$C/runlevels"
check 'zfs-mount (upstream) is in no runlevel' not grep -q ' zfs-mount$' "$C/runlevels"
for s in watchdog toweros-early toweros-bless zfs-import tower-state pstore-archive zfs-import-hdd zfs-zed; do
	check "baked init script for $s exists" [ -f "$R/etc/init.d/$s" ]
done
# zfs-openrc's zfs-zed: status() → zfs_daemon_status → `command -v status` finds status() again → busybox stack
# overflow (seen in a booted image: openrc-run.sh segfault on `rc-service zfs-zed status`)
ZZ=$(active "$R/etc/init.d/zfs-zed")
check 'baked zfs-zed: not zfs-functions based, no status() of its own' \
	not sh -c 'printf "%s\n" "$1" | grep -Eq "zfs-functions|zfs_daemon_|^status ?\(\)"' _ "$ZZ"
check 'baked zfs-zed runs /usr/sbin/zed with pidfile /run/zed.pid, -p the same' \
	sh -c 'printf "%s\n" "$1" | grep -qx "command=/usr/sbin/zed" && printf "%s\n" "$1" | grep -qx "pidfile=/run/zed.pid" &&
		printf "%s\n" "$1" | grep -q -- "-p \$pidfile"' _ "$ZZ"
check 'baked zfs-zed offers no reload (zed exits on SIGHUP, measured)' not sh -c 'printf "%s\n" "$1" | grep -q reload' _ "$ZZ"
check 'baked zfs-zed is executable' [ -x "$R/etc/init.d/zfs-zed" ]

# ------------------------------------------------------------------------------------------- order.expect
t order
check 'config/order.expect = the §5.2 check 9 pairs' exactly "$C/order.expect" <<'EOF'
sysinit devfs watchdog
sysinit sysfs watchdog
sysinit watchdog toweros-early
sysinit toweros-early udev
sysinit udev udev-trigger
sysinit udev-trigger udev-settle
boot sysctl networking
boot networking sshd
boot sshd toweros-bless
default zfs-import tower-state
default tower-state syslog
default tower-state klogd
default tower-state pstore-archive
default tower-state virtlogd
default tower-state libvirtd
default syslog zfs-import-hdd
default klogd zfs-import-hdd
default pstore-archive zfs-import-hdd
default virtlogd zfs-import-hdd
default libvirtd zfs-import-hdd
EOF
# every pair names two services of that runlevel, and agrees with the list order of config/runlevels
active "$C/order.expect" > "$T/pairs"
ok=0
while read -r lv a b; do
	na=$(awk -v l="$lv" -v s="$a" '$1 == l && $2 == s { print NR }' "$C/runlevels")
	nb=$(awk -v l="$lv" -v s="$b" '$1 == l && $2 == s { print NR }' "$C/runlevels")
	if [ -z "$na" ] || [ -z "$nb" ] || [ "$na" -ge "$nb" ]; then echo "bad pair: $lv $a $b"; ok=1; fi
done < "$T/pairs"
check 'every pair is within one runlevel and in list order' [ "$ok" -eq 0 ]

# ------------------------------------------------------------------------------------------- build inputs
t build-config
# the 15 base names + softdog (R7, R124) + the other USB host controllers' (R206); kmod treats - and _ alike, so compare
# normalised
printf '%s\n' efivarfs vfio_pci vfio_iommu_type1 xhci_pci xhci_pci_renesas ehci_pci uhci_hcd ohci_pci usb_storage uas \
	sd_mod vfat nls_cp437 nls_utf8 squashfs loop efi_pstore usbhid hid_generic softdog | sort > "$T/mods.want"
active "$C/bootstrap-modules" | tr '-' '_' | sort > "$T/mods.got"
check 'config/bootstrap-modules = the 20 names' cmp -s "$T/mods.want" "$T/mods.got"
check 'config/packages has blkid' has "$C/packages" blkid
check 'config/packages has wipefs (tower-init tells the operator to run it)' has "$C/packages" wipefs
check 'config/packages has !python3-pycache-pyc0' has "$C/packages" '!python3-pycache-pyc0'
# chrony.conf's servers are NTS ones (R182), and Alpine's plain chrony is built without NTS
check 'config/packages has chrony-nts (chronyd with NTS)' has "$C/packages" chrony-nts
check 'config/packages has no plain chrony (built without NTS)' not has "$C/packages" chrony
# a layer is packed (layer_cpio) and unpacked with the base's zstd (R171); a module's packages come with the base, so no
# apk runs on the target and the base carries neither apk-tools nor alpine-keys
check 'config/packages has zstd' has "$C/packages" zstd
for p in apk-tools alpine-keys; do check "config/packages has no $p" not has "$C/packages" "$p"; done
check 'config/: no site file, no feature switch, no package list or pin of a module (R171)' \
	[ -z "$(cd "$C" && ls site.conf site-checks.sh features beszel.pin packages.* 2> /dev/null)" ]
check 'config/perms names nothing under root/ (the base has none)' not grep -qE '^[0-7]+[[:space:]]+root(/|$)' "$C/perms"

# ------------------------------------------------------------------------------------------- the login message
t motd
# the base's own, over alpine-baselayout's, which sends the reader to setup-alpine, a command the image lacks; a site's
# rootfs/etc/motd replaces it, as any file of the base
M=$R/etc/motd
check 'rootfs/etc/motd names the two commands to start with, and the guide' \
	sh -c 'for w in tower-init tower-config README; do grep -q "$w" "$1" || exit 1; done' _ "$M"
grep -oE 'tower-[a-z]+' "$M" 2> /dev/null | LC_ALL=C sort -u > "$T/motd.cmds"
check 'each tower-* command it names is one of the base' \
	sh -c 'while read -r c; do ls "$1"/usr/local/*bin/"$c" > /dev/null 2>&1 || exit 1; done < "$2"; [ -s "$2" ]' _ "$R" "$T/motd.cmds"
check 'its lines fit an 80-column console' not grep -qE '.{80}' "$M"

# ------------------------------------------------------------------------------------------- the suites' checks
t test-checks
# `check DESC CMD... && MORE` asserts only CMD: the shell runs MORE after check returns, and its result is dropped
# (harness.sh). A quote-aware scan: `&&` outside quotes and outside $(…)/(…) on a line that starts with `check`.
# Found 2026-10-13: 96 such lines, 81 of them in one suite. A diagnostic after `||` is fine (check returns 1).
top_and() { # top_and FILE: prints "FILE:LINE" for every check line with a top-level &&
	awk -v f="$1" '
	/^[ \t]*check / {
		n = length($0); st = ""; i = 1
		while (i <= n) {
			c = substr($0, i, 1); top = substr(st, length(st), 1)
			if (top == "S") { if (c == "\047") st = substr(st, 1, length(st) - 1) }
			else if (c == "\\") i++
			else if (top == "D") {
				if (c == "\"") st = substr(st, 1, length(st) - 1)
				else if (c == "$" && substr($0, i + 1, 1) == "(") { st = st "P"; i++ }
			}
			else {
				if (c == "\047") st = st "S"
				else if (c == "\"") st = st "D"
				else if (c == "(") st = st "P"
				else if (c == ")") { if (top == "P") st = substr(st, 1, length(st) - 1) }
				else if (st == "" && c == "&" && substr($0, i + 1, 1) == "&") { print f ":" NR; next }
			}
			i++
		}
	}' "$1"
}
: > "$T/top-and"
for f in "$ROOT"/tests/*.test.sh; do top_and "$f" >> "$T/top-and"; done
check "no check line chains a second assertion with a top-level && ($(wc -l < "$T/top-and") found: $(head -n 3 "$T/top-and" | tr '\n' ' '))" \
	[ ! -s "$T/top-and" ]

finish
