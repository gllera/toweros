#!/bin/sh
# tests/layer-checks.test.sh: the layer's checks, rootfs/usr/lib/toweros/layer-checks.sh, as layer-build runs them in
# every layer it builds, a host's too (R174): layer_run_checks with a site's checks.sh, layer_checks, its (f)
# layer_refusals and its (g), the base's policy (base_*, which check.sh's classes 3 to 15 run), against
# tests/layerlib.sh's fake base root (busybox, chroot-able). Runs as root in the builder image (zstd, BusyBox cpio):
# docker run --rm --network none -v "$PWD":/w:ro toweros-builder:test sh /w/tests/run.sh layer-checks
# shellcheck shell=sh disable=SC2016,SC2034,SC2154,SC1090,SC1091,SC2015
. "$(dirname "$0")/harness.sh"
require "run it in the builder image" zstd cpio
require_root "the layer builder chowns to 0:0 and chroots"
. "$(dirname "$0")/layerlib.sh"

t site-checks
mkbase; mksite
cat > "$SITE/checks.sh" <<'EOF2'
checks() { has "$R/etc/hostname" '^tower$' || fail "hostname"; fail "always"; }
EOF2
lb > "$T/o" 2> "$T/e"
check 'site checks.sh fails: rc 2' [ $? -eq 2 ]
check 'site checks.sh: label site' grep -qx 'check: FAIL site: always' "$T/o"
check 'site checks.sh: hostname passed' not grep -q 'FAIL site: hostname' "$T/o"
check 'site checks.sh: OUT untouched' noout
cat > "$SITE/checks.sh" <<'EOF2'
checks() { has "$R/etc/hostname" '^tower$' || fail "hostname"; }
EOF2
rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check 'site checks.sh passing: rc 0' [ $? -eq 0 ]
cat > "$SITE/checks.sh" <<'EOF2'
checks() { [ -f "$M/system.conf" ] || fail "M is not the site dir: $M"; [ -f "$R/etc/toweros/site/system.conf" ] || fail "no site copy"; }
EOF2
rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check 'site checks.sh sees M = the site dir: rc 0' [ $? -eq 0 ]

t layer-checks-run
# layer_checks runs in every build (no `if defined`): a base whose sshd_config lacks the hardening fails it
mkbase; mksite
printf 'Port 22\n' > "$B/etc/ssh/sshd_config"
lb > "$T/o" 2> "$T/e"
check 'layer_checks in the build: rc 2' [ $? -eq 2 ]
check 'layer_checks in the build: its line' grep -qxF 'check: FAIL layer: sshd_config lacks: ^PasswordAuthentication no$' "$T/o"
check 'layer_checks in the build: OUT untouched' noout
# its (f) is layer_refusals (the records alone; build.sh's preflight runs it first): a refusal costs no build
mkbase; mksite
printf '[passthrough]\nbdfs = 0000:03:00.0\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check 'a refusal in the build: rc 2' [ $? -eq 2 ]
check 'a refusal in the build: its line' \
	grep -qxF 'check: FAIL layer: [passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it' "$T/o"
check 'a refusal in the build: OUT untouched' noout

t kernel-cmdline-refused
# the words no entry's options carry (lib.sh's opt_refused: gen_install's, check.sh class 11's) are refused by the
# layer build itself, so a host's tower-config boot refuses them as the build box does (R174)
# and a quoted word, which the kernel and kmod read without its quotes
for w in softdog.nowayout=0 root=/dev/sda1 console=ttyS0,115200 '"softdog.soft_noboot=1"' \
	'efi_pstore.pstore_disable="0"' firmware_class.path=/usr/lib/firmware -- module_blacklist=softdog; do
	mkbase; mksite
	printf '[kernel]\ncmdline = intel_iommu=on %s\n' "$w" >> "$SITE/system.conf"
	lb > "$T/o" 2> "$T/e"
	check "[kernel] cmdline $w: rc 2" [ $? -eq 2 ]
	check "[kernel] cmdline $w: its line" grep -qxF "check: FAIL layer: [kernel] cmdline: a word no entry carries: $w" "$T/o"
	check "[kernel] cmdline $w: OUT untouched" noout
done
# a VT between two words: one word to the build's split, two to the kernel's parser and to kmod's (lib.sh's
# opt_refused refuses any byte outside printable ASCII)
w=$(printf 'quiet\013softdog.soft_noboot=1')
mkbase; mksite
printf '[kernel]\ncmdline = intel_iommu=on %s\n' "$w" >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check '[kernel] cmdline quiet<VT>softdog.soft_noboot=1: rc 2' [ $? -eq 2 ]
check '... its line' grep -qxF "check: FAIL layer: [kernel] cmdline: a word no entry carries: $w" "$T/o"
check '... OUT untouched' noout

t base-policy
# the base's policy (layer-checks.sh's base_*, which check.sh's classes 3 to 15 run: one copy, R174) runs in every
# layer build, a host's too: a site whose files trip a check is refused with its line, OUT untouched.
mkbase; mksite
lb > "$T/o" 2> "$T/e"
check 'the fixture base passes every check of the base policy' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
mkbase; mksite; echo 00000000 | site_file etc/hostid
check 'class 3: a site /etc/hostid' refused_with '/etc/hostid is present'
mkbase; mksite; echo x | site_file usr/share/man/man1/x.1
check 'class 3: a site man page' refused_with 'documentation is in the root: /'
mkbase; mksite; echo x | site_file lib/modules/6.18.0/extra/x.ko
check "class 3's bootstrap modules (the modloop's closure, build box only): a layer never changes /lib/modules/" \
	refused_with '/lib/modules/6.18.0'
check '... saying why' grep -qF 'a layer never changes /lib/modules/ (the bootstrap modules are the base'"'"'s)' "$T/o"
mkbase; mksite; { cat "$ROOT/rootfs/etc/inittab"; echo '::wait:/bin/true'; } | site_file etc/inittab
check 'class 4: a site inittab with ::wait:' refused_with 'inittab has a ::wait: or ::reboot: line'
mkbase; mksite; grep -v '^X11Forwarding' "$ROOT/rootfs/etc/ssh/sshd_config" | site_file etc/ssh/sshd_config
check 'class 5: a site sshd_config without X11Forwarding no' refused_with 'sshd_config lacks: ^X11Forwarding no$'
mkbase; mksite; site_file usr/local/sbin/tower-update < "$ROOT/rootfs/usr/local/sbin/tower-update"
check 'class 6: a site tower-update (0644: no perms line makes it executable)' \
	refused_with '/usr/local/sbin/tower-update is missing or not executable'
mkbase; mksite; printf 'root:*::0:::::\n' | site_file etc/shadow
check 'class 8: a site shadow (0:0)' refused_with '/etc/shadow is not 0:42'
# root's fields 2 and 3 exactly * and empty: every record masks them so (layer.sh's layer_rec), toweros-early
# setting root's hash at every boot. A site module's render.sh that rewrites the file in place (its 0:42 kept)
rootline() { # SED: a site module whose render.sh edits root's line of etc/shadow with SED
	mkdir -p "$SITE/modules/rootline"
	printf '[module]\n' > "$SITE/modules/rootline/module.conf"
	printf 's=$(sed %s "$LAYER/etc/shadow") && printf %s "$s" > "$LAYER/etc/shadow"\n' "'$1'" "'%s\n'" \
		> "$SITE/modules/rootline/render.sh"
	printf '[module rootline]\n' >> "$SITE/system.conf"
}
mkbase; mksite; rootline 's/^root:\*::/root:*:19000:/'
check 'class 8: root with a last-change date (root:*:19000:)' refused_with 'root is not locked as root:*:: (fields 2 and 3)'
mkbase; mksite; rootline 's/^root:\*:/root:!:/'
check 'class 8: root not locked by * (root:!::)' refused_with 'root is not locked as root:*:: (fields 2 and 3)'
mkbase; mksite; rootline 's/^root:\*::0:.*/root:*::0:99999:7:::/'
lb > "$T/o" 2> "$T/e"
check 'class 8: root:*:: with other fields after: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... the render ran (the shadow is in the layer)' grep -q ' etc/shadow$' "$OUTD/layer.manifest"
mkbase; mksite; echo 'kernel.panic = 0' | site_file etc/sysctl.d/99-site.conf
check 'class 10: a site sysctl file with kernel.panic = 0' refused_with "sysctl kernel.panic ends as '0', not 10"
# modprobe.d, as the image's kmod (34) reads it (modules.sh's modprobe_lines, each rule measured with kmod 34.2):
# every dir it reads, each line as it reads it, and the lines it applies to a module as it applies them
EFI='modprobe.d has an efi_pstore line'
mkbase; mksite; echo 'options efi_pstore pstore_disable=0' | site_file etc/modprobe.d/site.conf
check 'class 10: a site efi_pstore option' refused_with "$EFI (/etc/modprobe.d: 'options efi_pstore pstore_disable=0')"
# and in lib/, usr/lib/ and usr/local/lib/modprobe.d, which the image's kmod (34) reads too; blanks before it
for d in lib/modprobe.d usr/lib/modprobe.d usr/local/lib/modprobe.d; do
	mkbase; mksite; printf '\t options  efi_pstore pstore_disable=0\n' | site_file "$d/site.conf"
	check "class 10: a site efi_pstore option in /$d" refused_with "$EFI (/$d:"
done
# as the image's kmod reads it: a - in the name is a _, a line that ends in \ goes on on the next, and a \ before
# another character is dropped (each measured: modprobe -C DIR -c prints "options efi_pstore …")
for v in 'options efi-pstore pstore_disable=0' 'options \\\nefi_pstore pstore_disable=0' \
	'options efi_\\\npstore pstore_disable=0' 'options efi\\_pstore pstore_disable=0'; do
	mkbase; mksite
	# shellcheck disable=SC2059 # the case is the format: its \\ and \n
	printf "$v\n" | site_file etc/modprobe.d/site.conf
	check "class 10: a site efi_pstore option, as kmod reads it: $v" refused_with "$EFI"
done
# an install, remove, softdep or alias of it changes how `modprobe efi_pstore` (toweros-early's) loads it: each
# measured to apply (an install's or alias's name is a pattern, kmod's fnmatch; an install's command of blanks alone
# is one); a blacklist does not (it filters an alias's modules only)
for v in 'install efi_pstore /sbin/modprobe --ignore-install efi_pstore pstore_disable=0' \
	'install efi* /sbin/modprobe --ignore-install efi_pstore pstore_disable=0' 'remove efi_pstore /bin/true' \
	'softdep efi-pstore pre: dummy' 'alias efi_pstore dummy' 'install efi_pstore  ' "install efi-pstore $(printf '\t')"; do
	mkbase; mksite; printf '%s\n' "$v" | site_file etc/modprobe.d/site.conf
	check "class 10: a site efi_pstore line: $v" refused_with "$EFI (/etc/modprobe.d: '"
done
mkbase; mksite; printf 'blacklist efi_pstore\noptions efi* pstore_disable=0\n' | site_file etc/modprobe.d/site.conf
lb > "$T/o" 2> "$T/e"
check "a blacklist of efi_pstore, an options line of a pattern (kmod's options name a module): rc 0" [ $? -eq 0 ] ||
	sed 's/^/    /' "$T/o" "$T/e"
mkbase; mksite; printf '# options efi-pstore pstore_disable=0 \\\noptions efi_pstore pstore_disable=0\n' |
	site_file etc/modprobe.d/site.conf
lb > "$T/o" 2> "$T/e"
check 'a comment, continued: no option (kmod joins the lines first): rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
# a link in a modprobe.d dir is refused, not read: the image's kmod reads a *.conf one at its target (measured), and
# the base ships none. linkmod REL TARGET: a site module whose render.sh lays REL as a link to TARGET (a site's
# rootfs/ cannot carry a link), here to an option kept outside the dir
linkmod() {
	mkdir -p "$SITE/modules/linkmod"
	printf '[module]\n' > "$SITE/modules/linkmod/module.conf"
	printf 'mkdir -p "$LAYER/%s" && ln -s %s "$LAYER/%s"\n' "${1%/*}" "$2" "$1" > "$SITE/modules/linkmod/render.sh"
	printf '[module linkmod]\n' >> "$SITE/system.conf"
}
mkbase; mksite; echo 'options efi_pstore pstore_disable=0' | site_file etc/pstore.opts
linkmod etc/modprobe.d/pstore.conf /etc/pstore.opts
check 'class 10: a link in /etc/modprobe.d (kmod reads it at its target)' \
	refused_with "/etc/modprobe.d/pstore.conf is a link: the base's policy reads a file there"
# ...whatever its name or depth, relative or not
mkbase; mksite; echo 'options efi_pstore pstore_disable=0' | site_file etc/pstore.opts
linkmod usr/lib/modprobe.d/sub/x ../../../../etc/pstore.opts
check 'class 10: a link in a dir under /usr/lib/modprobe.d' \
	refused_with "/usr/lib/modprobe.d/sub/x is a link: the base's policy reads a file there"
# a fifo, a device or a socket there is refused too: kmod reads a *.conf fifo (measured). rendermod SCRIPT: a site
# module whose render.sh is SCRIPT
rendermod() {
	mkdir -p "$SITE/modules/rendermod"
	printf '[module]\n' > "$SITE/modules/rendermod/module.conf"
	printf '%s\n' "$1" > "$SITE/modules/rendermod/render.sh"
	printf '[module rendermod]\n' >> "$SITE/system.conf"
}
mkbase; mksite; rendermod 'mkfifo "$LAYER/etc/modprobe.d/f.conf"'
check 'class 10: a fifo in /etc/modprobe.d' refused_with '/etc/modprobe.d/f.conf is neither a file nor a directory: kmod reads it'
check '... class 15 too' grep -qF 'check: FAIL layer: production timers: /etc/modprobe.d/f.conf is neither a file nor a directory' "$T/o"
# a file at a dir's own path: kmod reads it as a file (measured: a file /usr/lib/modprobe.d's options apply)
mkbase; mksite; echo 'options softdog soft_noboot=1' | site_file usr/lib/modprobe.d
check 'class 10: a file at /usr/lib/modprobe.d' refused_with '/usr/lib/modprobe.d is not a directory: kmod reads it as a file'
check '... class 15 too' grep -qF 'check: FAIL layer: production timers: /usr/lib/modprobe.d is not a directory: kmod reads it as a file' "$T/o"
mkbase; mksite; echo 'options efi_pstore pstore_disable=0' | site_file lib/modprobe.d
check 'class 10: a file at /lib/modprobe.d' refused_with '/lib/modprobe.d is not a directory: kmod reads it as a file'
# a find or an awk that fails reads nothing: the check fails, never passes. Here PATH's awk fails on the kmod
# reader's program (and runs any other), then PATH's find on a modprobe.d dir
mkbase; mksite
stub awk 'case $* in *"function kname("*) exit 2 ;; esac
PATH=$REALPATH exec awk "$@"'
check 'class 10: an awk that fails on a modprobe.d dir' \
	refused_with '/etc/modprobe.d cannot be read (find or awk failed): nothing in it is ruled out'
check '... class 15 too' grep -qF 'check: FAIL layer: production timers: /etc/modprobe.d cannot be read' "$T/o"
rm -f "$T/bin/awk"
mkbase; mksite
stub find 'case $1 in */modprobe.d) exit 1 ;; esac
PATH=$REALPATH exec find "$@"'
check 'class 10: a find that fails on a modprobe.d dir' \
	refused_with '/etc/modprobe.d cannot be read (find or awk failed): nothing in it is ruled out'
rm -f "$T/bin/find"
hash -r
mkbase; mksite; echo tun | site_file etc/modules
check 'class 10: a site /etc/modules' refused_with '/etc/modules lacks: ^vhost_net$'
mkbase; mksite; echo 'options softdog soft_noboot=1' | site_file etc/modprobe.d/site.conf
check 'class 15: a site softdog option' refused_with 'production timers: modprobe.d softdog options are'
# and in lib/, usr/lib/ and usr/local/lib/modprobe.d, which the image's kmod (34) reads too
for d in lib/modprobe.d usr/lib/modprobe.d usr/local/lib/modprobe.d; do
	mkbase; mksite; echo 'options softdog soft_noboot=1' | site_file "$d/site.conf"
	check "class 15: a site softdog option in /$d" refused_with 'production timers: modprobe.d softdog options are'
done
# as kmod reads a line (a continued one, an escaped character) and applies it: an install, softdep or alias whose
# name, a pattern, matches softdog replaces or redirects `modprobe softdog` (init.d/watchdog's), each measured
# An install whose command is blanks alone (two blanks after the name; blank and tab; a continued blank) is kmod's
# too: `modprobe softdog` runs it and never loads softdog (measured)
for v in 'options soft\\\ndog soft_noboot=1' 'options softd\\og nowayout=0' 'install soft* /bin/true' \
	'install softdo[g] /bin/true' 'softdep soft[!x]og pre: dummy' 'remove softdog /bin/true' 'alias softdog dummy' \
	'alias soft* dummy' 'blacklist softdog' 'install softdog  ' 'install softdog \t' 'install softdog \\\n '; do
	mkbase; mksite
	# shellcheck disable=SC2059 # the case is the format: its \\ and \n
	printf "$v\n" | site_file etc/modprobe.d/site.conf
	check "class 15: a softdog line as kmod reads and applies it: $v" refused_with 'production timers: modprobe.d softdog options are'
done
# a site's copy of toweros.conf: a mid-line # is no comment to kmod, which passes `# soft_noboot=1` on as two
# options, and the kernel ignores the unknown # and applies soft_noboot=1
mkbase; mksite
sed 's/^options softdog nowayout=1 soft_panic=1$/& # soft_noboot=1/' "$ROOT/rootfs/etc/modprobe.d/toweros.conf" |
	site_file etc/modprobe.d/toweros.conf
check "class 10: toweros.conf's softdog line with a mid-line #" \
	refused_with 'modprobe.d/toweros.conf lacks: ^options softdog nowayout=1 soft_panic=1$'
check '... class 15 too' grep -qF "check: FAIL layer: production timers: modprobe.d softdog options are 'options softdog nowayout=1 soft_panic=1 # soft_noboot=1'" "$T/o"
# the softdog line moved to a file kmod skips (not a *.conf): kmod applies no option, class 10 misses it in
# toweros.conf and class 15 in what kmod reads
mkbase; mksite
grep -v '^options softdog ' "$ROOT/rootfs/etc/modprobe.d/toweros.conf" | site_file etc/modprobe.d/toweros.conf
echo 'options softdog nowayout=1 soft_panic=1' | site_file etc/modprobe.d/softdog.txt
check 'class 10: the softdog line only in a file kmod skips' \
	refused_with 'modprobe.d/toweros.conf lacks: ^options softdog nowayout=1 soft_panic=1$'
check "... class 15 too" grep -qF "check: FAIL layer: production timers: modprobe.d softdog options are ''" "$T/o"
# ...and what kmod reads the same is the same: the line continued, iTCO-wdt for iTCO_wdt; a name kmod does not map
# to softdog (soft-dog is soft_dog) is another module's
mkbase; mksite
sed -e 's/^options softdog nowayout=1 soft_panic=1$/options softdog \\\n  nowayout=1 soft_panic=1/' \
	-e 's/^blacklist iTCO_wdt$/blacklist iTCO-wdt/' "$ROOT/rootfs/etc/modprobe.d/toweros.conf" |
	site_file etc/modprobe.d/toweros.conf
echo 'options soft-dog soft_noboot=1' | site_file etc/modprobe.d/site.conf
lb > "$T/o" 2> "$T/e"
check "toweros.conf's lines as kmod reads them, and soft-dog's option: rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
# kvm.conf too is read as kmod reads it (has -k): its options line continued passes; a comment ending in \ takes the
# line after it, so that line sets nothing
mkbase; mksite
sed 's/^options kvm ignore_msrs=1 halt_poll_ns=0$/options kvm \\\n  ignore_msrs=1 halt_poll_ns=0/' \
	"$ROOT/rootfs/etc/modprobe.d/kvm.conf" | site_file etc/modprobe.d/kvm.conf
lb > "$T/o" 2> "$T/e"
check "kvm.conf's options line continued: rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
mkbase; mksite
sed 's/^options kvm ignore_msrs=1 halt_poll_ns=0$/# the defaults were \\\n&/' "$ROOT/rootfs/etc/modprobe.d/kvm.conf" |
	site_file etc/modprobe.d/kvm.conf
check "class 10: kvm.conf's options line under a continued comment" \
	refused_with 'modprobe.d/kvm.conf lacks: ^options kvm .*ignore_msrs=1'
mkbase; mksite; echo 'options iTCO-wdt nowayout=1' | site_file etc/modprobe.d/site.conf
check 'class 15: an iTCO-wdt option (iTCO_wdt to kmod)' refused_with "production timers: modprobe.d sets an iTCO_wdt option ('options iTCO_wdt nowayout=1')"
mkbase; mksite; sed 's/-T 360/-T 60/' "$ROOT/rootfs/etc/conf.d/watchdog" | site_file etc/conf.d/watchdog
check 'class 15: a site conf.d/watchdog' refused_with 'production timers: conf.d/watchdog gives'
# OpenRC reads a conf.d/NAME.RUNLEVEL in place of conf.d/NAME (openrc-run.sh; measured: watchdog in sysinit,
# libvirt-guests' stop in shutdown): the base needs no variant of either file
for f in watchdog.sysinit libvirt-guests.shutdown watchdog.default libvirt-guests.x; do
	mkbase; mksite; printf 'WATCHDOG_OPTS="-T 60"\nLIBVIRT_MAXWAIT="10"\n' | site_file "etc/conf.d/$f"
	check "class 15: a site conf.d/$f" refused_with "production timers: /etc/conf.d/$f is present"
done

t sshd-first
# sshd_config as the image's sshd (OpenSSH 10.3) reads it, each rule measured with its `sshd -G`: the first line of a
# keyword is the one that counts, in any case, with or without a =, quotes and a comment; a Match block's lines win over
# the ones before it; an Include is read in its place. The rule on a root of sshd files alone, then through a build.
# sd BEFORE [AFTER]: base_sshd's rc and its lines on S, the base's sshd_config between the two (printf %b's); its files
# under sshd_config.d are drop NAME LINES
S=$T/sshd
sdroot() { rm -rf "$S"; mkdir -p "$S/etc/ssh"; }
drop() { mkdir -p "$S/etc/ssh/sshd_config.d"; printf '%b' "$2" > "$S/etc/ssh/sshd_config.d/$1.conf"; }
sd() {
	{ printf '%b' "$1"; cat "$ROOT/rootfs/etc/ssh/sshd_config"; printf '%b' "${2-}"; } > "$S/etc/ssh/sshd_config"
	( . "$ROOT/rootfs/usr/lib/toweros/modules.sh"; . "$ROOT/rootfs/usr/lib/toweros/layer-checks.sh"; base_sshd "$S"; echo "rc $?" ) 2>&1
}
first() { echo "sshd_config: '$1' is the one sshd takes (the first before any Match), not '$2'"; }
sdroot
check "the base's own: rc 0" eq "$(sd '')" 'rc 0'
for v in 'PasswordAuthentication yes' 'PasswordAuthentication=yes' 'passwordauthentication\tYES\r' \
	'\t PasswordAuthentication = yes  # for now' '"PasswordAuthentication" "yes"' "PasswordAuthentication 'yes'"; do
	check "above the required line: $v" eq "$(sd "$v\n")" "$(first 'PasswordAuthentication yes' 'PasswordAuthentication no')
rc 1"
done
# ChallengeResponseAuthentication and SkeyAuthentication are sshd's other names for it
for v in KbdInteractiveAuthentication ChallengeResponseAuthentication SkeyAuthentication; do
	check "above the required line: $v yes" eq "$(sd "$v yes\n")" \
		"$(first 'KbdInteractiveAuthentication yes' 'KbdInteractiveAuthentication no')
rc 1"
done
check 'above the required line: the four others' \
	eq "$(sd 'X11Forwarding yes\nAllowTcpForwarding yes\nSubsystem sftp /bin/false\nAuthorizedKeysFile /mnt/hdd/%u  .ssh/authorized_keys\n')" \
	"$(first 'AllowTcpForwarding yes' 'AllowTcpForwarding local'
	first 'X11Forwarding yes' 'X11Forwarding no'
	first 'AuthorizedKeysFile /mnt/hdd/%u .ssh/authorized_keys' 'AuthorizedKeysFile .ssh/authorized_keys'
	first 'Subsystem sftp /bin/false' 'Subsystem sftp internal-sftp')
rc 1"
# a Match block
nopw() { echo "sshd_config: a Match block sets '$1': no password login, for anyone"; }
check 'a Match block with a password login' eq "$(sd '' 'Match all\nPasswordAuthentication yes\n')" "$(nopw 'PasswordAuthentication yes')
rc 1"
check '... with = and a tab' eq "$(sd '' 'match=user root\n\tkbdinteractiveauthentication=yes')" \
	"$(nopw 'KbdInteractiveAuthentication yes')
rc 1"
check 'the required lines under a Match' eq "$(sd 'Match User guest\n' | sed -n '1p;$p')" \
	"sshd_config: 'PasswordAuthentication no' is under a Match block: sshd takes it for that block alone
rc 1"
# an Include, read in its place
drop 1 'PasswordAuthentication yes\n'
for v in 'Include /etc/ssh/sshd_config.d/*.conf' 'include=sshd_config.d/[0-9].conf # mine' 'Include /etc/ssh/no.conf sshd_config.d/1.conf'; do
	check "$v, a file of it with a password login" eq "$(sd "$v\n")" "$(first 'PasswordAuthentication yes' 'PasswordAuthentication no')
rc 1"
	check '... below the required lines: rc 0' eq "$(sd '' "$v\n")" 'rc 0'
done
check '... under a Match' eq "$(sd '' 'Match User guest\nInclude sshd_config.d/1.conf\n')" "$(nopw 'PasswordAuthentication yes')
rc 1"
drop 1 'Match User nobody\nX11Forwarding no\n'
check 'a Match ends with the file that is included: rc 0' eq "$(sd 'Include sshd_config.d/*.conf\n')" 'rc 0'
drop 1 'Include /etc/ssh/sshd_config.d/2.conf\n'; drop 2 'Match all\nPasswordAuthentication yes'
check "an Include's Include" eq "$(sd '' 'Include sshd_config.d/1.conf\n')" "$(nopw 'PasswordAuthentication yes')
rc 1"
drop 1 'Include sshd_config.d/*.conf\n'; drop 2 'Include sshd_config.d/*.conf\n'
check 'an Include of itself (sshd refuses it)' eq "$(sd '' 'Include sshd_config.d/1.conf\n')" \
	'sshd_config: Includes nested more than 16 deep
rc 1'
# what the check cannot read
sdroot
for v in /var/lib/libvirt/sshd.conf /etc/ssh/../../mnt/sshd.conf '/mnt/*.conf'; do
	check "an Include of a file the image lacks: $v" eq "$(sd "Include $v\n")" \
		"sshd_config: Include $v: no such file in the image, so nothing says what it sets
rc 1"
done
check 'an Include in quotes' eq "$(sd 'Include "/etc/ssh/a b.conf"\n')" \
	'sshd_config: Include "/etc/ssh/a b.conf": write the path without quotes or a backslash
rc 1'
drop 1 ''; ln -s /var/log/x "$S/etc/ssh/sshd_config.d/l.conf"
check 'an Include of a link' eq "$(sd 'Include sshd_config.d/*.conf\n')" \
	"/etc/ssh/sshd_config.d/l.conf is a link: the base's policy reads a file there
rc 1"
# and what sshd takes as the same policy, or a stricter one, passes
sdroot
check 'an Include under /etc that no file matches: rc 0' eq "$(sd 'Include /etc/ssh/sshd_config.d/*.conf\n')" 'rc 0'
mkdir -p "$S/usr/share/x"; echo 'MaxAuthTries 3' > "$S/usr/share/x/sshd.conf"
check 'an Include of a file of the image elsewhere: rc 0' eq "$(sd 'Include /usr/share/x/sshd.conf\n')" 'rc 0'
check "a site's own keywords, stricter ones, a later line sshd ignores, a Match block with no password login: rc 0" \
	eq "$(sd '# PasswordAuthentication yes\nMaxAuthTries 3\nAllowTcpForwarding no\nX11Forwarding NO\nSubsystem sftp internal-sftp -l INFO\nSubsystem x /bin/true\n' \
		'PasswordAuthentication yes\nX11Forwarding yes\nMatch User guest\nAllowTcpForwarding yes\nPasswordAuthentication no\n')" 'rc 0'
# through a build, with (b)'s three keywords. sshdsite BEFORE [AFTER]: a site's sshd_config, what the layer makes of
# mksite's site between the two
sshdsite() {
	mkbase; mksite
	{
		printf '%bListenAddress 198.51.100.10\nAllowUsers root\nPermitRootLogin prohibit-password\n' "$1"
		grep -v '^PermitRootLogin' "$ROOT/rootfs/etc/ssh/sshd_config"
		printf '%b' "${2-}"
	} | site_file etc/ssh/sshd_config
}
sshdsite 'Include /etc/ssh/sshd_config.d/*.conf\n'
lb > "$T/o" 2> "$T/e"
check "a site's sshd_config with what the layer makes: rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
sshdsite 'PasswordAuthentication=yes\n'
check '... a password login above it' refused_with "$(first 'PasswordAuthentication yes' 'PasswordAuthentication no')"
for v in '"PermitRootLogin" = yes' 'allowusers=guest'; do
	sshdsite "$v\n"
	check "... one more of system.conf's: $v" \
		refused_with 'sshd_config has 4 ListenAddress/AllowUsers/PermitRootLogin lines, system.conf makes 3'
done
sshdsite '' 'Include sshd_config.d/1.conf\n'; echo 'PermitRootLogin yes' | site_file etc/ssh/sshd_config.d/1.conf
check '... one more in an Include' refused_with 'sshd_config has 4 ListenAddress/AllowUsers/PermitRootLogin lines, system.conf makes 3'
sshdsite 'Match all\n'
check "... system.conf's under a Match block" \
	refused_with "sshd_config: system.conf's ListenAddress, AllowUsers and PermitRootLogin lines are under a Match block: write them before it"

t lvm-filter
# the base's global_filter line stays as it is, lvm.conf's first line but for comments and blank ones (inside another
# section LVM ignores it), and nothing else in etc/lvm/*.conf names global_filter: LVM reads lvmlocal.conf and an
# lvm_TAG.conf over lvm.conf, and an "a" pattern anywhere lets a zvol in by another of its names. lv: base_lvm's lines
# and its rc on L, a root of LVM's files alone; lvroot [FILE LINE]: L with the base's lvm.conf, LINE added to
# etc/lvm/FILE; OWN the base's line
L=$T/lvm OWN='devices { global_filter = [ "r|^/dev/zd|", "r|^/dev/zvol/|" ] }'
lvroot() {
	rm -rf "$L"; mkdir -p "$L/etc/lvm" "$L/sbin"; : > "$L/sbin/lvm"
	cp "$ROOT/rootfs/etc/lvm/lvm.conf" "$L/etc/lvm/"
	[ $# -eq 0 ] || printf '%s\n' "$2" >> "$L/etc/lvm/$1"
}
lv() { ( . "$ROOT/rootfs/usr/lib/toweros/modules.sh"; . "$ROOT/rootfs/usr/lib/toweros/layer-checks.sh"; base_lvm "$L"; echo "rc $?" ) 2>&1; }
lvbad() { # FILE: base_lvm's one line on it
	echo "/etc/lvm/$1: LVM would activate the volume groups inside the VMs' disks: lvm.conf's first line stays the base's, $OWN, and nothing else sets global_filter (a site's own patterns go in devices/filter, best in /etc/lvm/lvmlocal.conf)"
}
lvroot
check "the base's own: rc 0" eq "$(lv)" 'rc 0'
for v in '/^devices /d' 's/^devices /# &/' 's/^devices .*"r|^.dev.zd|", /devices { global_filter = [ /' 's/ \] }$/, "a|.*|" ] }/'; do
	lvroot; sed -i "$v" "$L/etc/lvm/lvm.conf"
	check "the base's line gone, commented out or changed: $v" eq "$(lv)" "$(lvbad lvm.conf)
rc 1"
done
for v in "devices {\n$OWN\n}" "# a site's\n\n\tdevices {\n$OWN\n}" "global { use_lvmpolld = 0 }\n$OWN"; do
	lvroot; printf '%b\n' "$v" > "$L/etc/lvm/lvm.conf"
	check "the base's line, but not the first: $v" eq "$(lv)" "$(lvbad lvm.conf)
rc 1"
done
lvroot; printf '%b\n' "# a site's\n\n \t# its own\n$OWN\nglobal { use_lvmpolld = 0 }" > "$L/etc/lvm/lvm.conf"
check "the base's line first, after comments and blank lines: rc 0" eq "$(lv)" 'rc 0'
lvroot; rm "$L/etc/lvm/lvm.conf"
check 'no lvm.conf' eq "$(lv)" "$(lvbad lvm.conf)
rc 1"
rm "$L/sbin/lvm"
check 'a root without LVM: rc 0' eq "$(lv)" 'rc 0'
for f in lvm.conf lvmlocal.conf lvm_site.conf; do
	lvroot "$f" 'devices { global_filter = [ "a|.*|" ] }'
	check "a second global_filter, in $f" eq "$(lv)" "$(lvbad "$f")
rc 1"
done
lvroot lvmlocal.conf 'devices { filter = [ "a|^/dev/disk/by-id/ata-|", "r|.*|" ] }'
printf '\t# global_filter is the base'"'"'s\n' >> "$L/etc/lvm/lvmlocal.conf"
check "a site's devices/filter in lvmlocal.conf, a comment naming global_filter: rc 0" eq "$(lv)" 'rc 0'
lvroot; ln -s /run/x "$L/etc/lvm/lvmlocal.conf"
check 'a link' eq "$(lv)" "/etc/lvm/lvmlocal.conf is a link: the base's policy reads a file there
rc 1"
lvroot; mkfifo "$L/etc/lvm/lvmlocal.conf"
check 'a fifo' eq "$(lv)" "$(lvbad lvmlocal.conf)
rc 1"
# through a build
lvsite() { mkbase; mksite; : > "$B/sbin/lvm"; mkdir -p "$B/etc/lvm"; cp "$ROOT/rootfs/etc/lvm/lvm.conf" "$B/etc/lvm/"; }
lvsite; echo 'devices { scan_lvs = 1 }' | site_file etc/lvm/lvm.conf
check "class 10: a site's lvm.conf without the base's line" refused_with "$(lvbad lvm.conf)"
lvsite; echo 'devices { filter = [ "a|^/dev/disk/by-id/ata-|", "r|.*|" ] }' | site_file etc/lvm/lvmlocal.conf
lb > "$T/o" 2> "$T/e"
check "a site's lvmlocal.conf with its own filter: rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"

t base-policy-runlevels
# class 9: the base's lists come from layer-build's TW_SHARE (the base root's on a host, where no site file reaches)
# and the root's own rc-depend orders them. Here a stub rc-depend prints a runlevel's services in the order of the
# root's etc/rc-order (a real root's init scripts' depend() decides it, a site's among them)
rlbase() {
	mkbase
	mkdir -p "$B/run" "$B/etc/init.d" "$B/etc/runlevels/default" "$B/usr/libexec/rc/bin"
	printf 'default sa\ndefault sb\n' > "$SH_/runlevels"
	printf '# A before B\ndefault sa sb\n' > "$SH_/order.expect"
	cp "$SH_/runlevels" "$SH_/order.expect" "$B/usr/share/toweros/"
	for _s in sa sb; do
		printf '#!/sbin/openrc-run\n' > "$B/etc/init.d/$_s"; chmod 0755 "$B/etc/init.d/$_s"
		ln -s "/etc/init.d/$_s" "$B/etc/runlevels/default/$_s"
	done
	cat > "$B/usr/libexec/rc/bin/rc-depend" <<'EOF2'
#!/bin/sh
mkdir -p /run/openrc && : > /run/openrc/deptree
[ "$1" = -u ] && exit 0
shift 4
if [ -f /etc/rc-order ]; then
	for s in $(cat /etc/rc-order); do for a; do [ "$a" != "$s" ] || echo "$s"; done; done
else
	for a; do echo "$a"; done
fi
EOF2
	chmod 0755 "$B/usr/libexec/rc/bin/rc-depend"
}
rlbase 2> "$T/rl"; mksite
check 'the base holds the init scripts its links name' test -x "$B/etc/init.d/sa" -a -x "$B/etc/init.d/sb"
check '... laid without an error' [ ! -s "$T/rl" ] || sed 's/^/    /' "$T/rl"
lb > "$T/o" 2> "$T/e"
check 'the lists, the links and the order hold: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
zstd -dc "$OUTD/layer.cpio.zst" | cpio -it 2> /dev/null > "$T/names"
check "rc-depend's run/openrc/ is not in the layer" not grep -q '^run/' "$T/names"
rlbase; mksite; printf 'sb sa\n' | site_file etc/rc-order
check 'class 9: a site that reorders the start' refused_with 'start order violates '
check '... naming the pair' grep -qF 'default:sa<sb' "$T/o"
rlbase; mksite; printf 'default sa\n' | site_file usr/share/toweros/runlevels
check "class 9: a site's copy of the lists" refused_with '/usr/share/toweros/runlevels is not the base'"'"'s'
# a site module's service is the layer's: in the set, from the root's copy of its module.conf
rlbase; mksite
printf '[module svc]\n' >> "$SITE/system.conf"
mkdir -p "$SITE/modules/svc/files/etc/init.d"
printf '[module]\n[service svc]\nrunlevel = default\n' > "$SITE/modules/svc/module.conf"
printf '#!/bin/sh\n' > "$SITE/modules/svc/files/etc/init.d/svc"
echo '0755 /etc/init.d/svc' > "$SITE/modules/svc/perms"
lb > "$T/o" 2> "$T/e"
check "a site module's service: in the set, rc 0" [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
# a service that is in its runlevel already: the line names the module, the service and who has it there
twice() { # MODULE SERVICE: a site module that links SERVICE into default, its init script the base's or its own
	printf '[module %s]\n' "$1" >> "$SITE/system.conf"
	mkdir -p "$SITE/modules/$1/files/etc/init.d"
	printf '[module]\n[service %s]\nrunlevel = default\n' "$2" > "$SITE/modules/$1/module.conf"
	printf '#!/bin/sh\n' > "$SITE/modules/$1/files/etc/init.d/$2"
	echo "0755 /etc/init.d/$2" > "$SITE/modules/$1/perms"
}
rlbase; mksite; twice again sa
check "a module that links a service of the base's" \
	refused_with 'module again: [service sa]: the base has sa in runlevel default already: leave the runlevel out'
check '... that line alone' eq "$(cat "$T/o")" \
	'check: FAIL layer: module again: [service sa]: the base has sa in runlevel default already: leave the runlevel out'
rlbase; mksite; twice one svc; twice two svc
check 'two modules that link one service' \
	refused_with 'module two: [service svc]: module one has svc in runlevel default already: leave the runlevel out'
rm -f "$SH_/runlevels" "$SH_/order.expect"

t site-names
# the site is copied to the stick, whose FAT holds no such name (the image's kernel and the builder's mtools, tried
# with each): refused, naming the file, before a stick or a host's edit fails on it
name_refused() { # NAME WHY: rootfs/etc/n/NAME
	mkbase; mksite; mkdir -p "$SITE/rootfs/etc/n"
	echo x > "$SITE/rootfs/etc/n/$1"
	refused_with "the stick's FAT cannot hold the name rootfs/etc/n/$1: $2"
}
for n in 'a:b' 'a*b' 'a?b' 'a"b' 'a<b' 'a>b' 'a|b' "$(printf 'a\001b')" "$(printf 'a\033b')"; do
	check "a file named $n" name_refused "$n" 'it has one of : * ? " < > | or a control character'
done
for n in x. x.. 'x ' ' ' ...; do check "a file named '$n'" name_refused "$n" 'it ends in a dot or a blank'; done
# two names that differ in their case alone: mtools writes no such pair, so no stick is made of the site. A host's stick
# may hold one (the kernel's vfat keeps both, but for two that fit 8.3), so a host's layer build takes it
for n in 'Foo foo' '50-Lab.local.conf 50-lab.local.conf'; do
	mkbase; mksite; mkdir -p "$SITE/rootfs/etc/n"
	echo 1 > "$SITE/rootfs/etc/n/${n% *}"; echo 2 > "$SITE/rootfs/etc/n/${n#* }"
	check "$n on the build box: refused, saying why" refused_with \
		"rootfs/etc/n/${n#* } and rootfs/etc/n/${n% *} differ in their case alone: the build's FAT tools cannot write both to a stick: rename or remove one"
	fx_manifest toweros-20261209.1
	lb > "$T/o" 2> "$T/e"
	check '... on a host: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
	check '... both in the layer' [ "$(grep -c ' etc/n/' "$OUTD/layer.manifest")" -eq 2 ]
	rm -f "$TW_ETC/toweros-manifest"
done
mkbase; mksite; mkdir -p "$SITE/modules/m:x"; echo x > "$SITE/modules/m:x/notes"
check 'anywhere in the site, a directory too' refused_with "the stick's FAT cannot hold the name modules/m:x: it has one of"
mkbase; mksite; mkdir -p "$SITE/rootfs/etc/n/Foo" "$SITE/rootfs/etc/N2/foo"
# names it holds, on a host at least, where a site may have them already: con and é mtools alone cannot write
for n in "it's" 'a b' ' x' .hid ..x 'a,b;c[d]e=f+g~h' 'a%b&c$d`e@f#g!h^i{j}(k)' -x con aux.conf é naïve.cfg 日本 "$(printf 'a\177b')" Foo/x Foo/X2; do
	echo x > "$SITE/rootfs/etc/n/$n"
done
lb > "$T/o" 2> "$T/e"
check 'every other name builds: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"

t site-notes
# what the layer takes but says, once it is built: a site's file under a state dataset's mountpoint
NOTE='layer: NOTE: [user root] has no key: root logs in on the console only'
hidden() { echo "layer: NOTE: $1 will not be seen: the state dataset $2 is mounted over $3 at boot. Put the file there on the running machine"; }
smbase() { mkbase; printf 'nvme/sys/qemu /etc/libvirt/qemu\nnvme/sys/log /var/log\n' > "$B/usr/share/toweros/state-mounts"; }
smbase; mksite
echo x | site_file etc/libvirt/qemu/web.xml
echo x | site_file 'etc/libvirt/qemu/a dir/b c.xml'
echo x | site_file etc/libvirt/qemu.conf
echo x | site_file var/logs
lb > "$T/o" 2> "$T/e"
check 'files under a mountpoint: rc 0' [ $? -eq 0 ] || sed 's/^/    /' "$T/o" "$T/e"
check '... a NOTE each on stderr, no other line' eq "$(LC_ALL=C sort "$T/e")" "$(hidden '/etc/libvirt/qemu/a dir/b c.xml' nvme/sys/qemu /etc/libvirt/qemu
hidden /etc/libvirt/qemu/web.xml nvme/sys/qemu /etc/libvirt/qemu)"
check '... in the layer all the same' grep -q ' etc/libvirt/qemu/web.xml$' "$OUTD/layer.manifest"
echo '00000000' | site_file etc/hostid; rm -rf "$OUTD"
check 'a refused layer' refused_with '/etc/hostid is present'
check '... has no NOTE' not grep -q NOTE "$T/e"
# a site module's own file under its own [dataset]
smbase; mksite
mkdir -p "$SITE/modules/foo/files/var/lib/foo" "$SITE/modules/off/files/var/lib/foo"
printf '[module]\n[dataset nvme/sys/foo]\nmount = /var/lib/foo\n' > "$SITE/modules/foo/module.conf"
printf '[module]\n' > "$SITE/modules/off/module.conf"
echo x > "$SITE/modules/foo/files/var/lib/foo/conf"
echo x > "$SITE/modules/off/files/var/lib/foo/off"
printf '[module foo]\n' >> "$SITE/system.conf"
lb > "$T/o" 2> "$T/e"
check "a site module's file under its own dataset, no module that is off: rc 0, its NOTE alone" \
	eq "$?:$(cat "$T/e")" "0:$(hidden /var/lib/foo/conf nvme/sys/foo /var/lib/foo)"
# an empty file: a module's way to have its directory on the dataset (git keeps no empty one, and tower-state makes the
# layer's directories there), so no NOTE
mkdir -p "$SITE/modules/foo/files/var/lib/foo/conf.d"
: > "$SITE/modules/foo/files/var/lib/foo/conf.d/.keep"
rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check '... an empty file beside it: no other NOTE' eq "$?:$(cat "$T/e")" "0:$(hidden /var/lib/foo/conf nvme/sys/foo /var/lib/foo)"
# a mountpoint under another: the deepest dataset's file, one NOTE
smbase; mksite
mkdir -p "$SITE/modules/foo"
printf '[module]\n[dataset nvme/sys/foo]\nmount = /var/log/foo\n' > "$SITE/modules/foo/module.conf"
printf '[module foo]\n' >> "$SITE/system.conf"
echo x | site_file var/log/foo/seed.log
echo x | site_file var/log/foobar
lb > "$T/o" 2> "$T/e"
check 'under two mountpoints: one NOTE, the deepest' eq "$?:$(LC_ALL=C sort "$T/e")" "0:$(hidden /var/log/foo/seed.log nvme/sys/foo /var/log/foo
hidden /var/log/foobar nvme/sys/log /var/log)"
# a site's own state-mounts may end a mountpoint in a slash, which mount takes
smbase; mksite
printf 'nvme/sys/log /var/log/\n' > "$B/usr/share/toweros/state-mounts"
echo x | site_file var/log/seed.log
lb > "$T/o" 2> "$T/e"
check 'a mountpoint written with a slash at its end: the NOTE' eq "$?:$(cat "$T/e")" "0:$(hidden /var/log/seed.log nvme/sys/log /var/log)"
# nfs mounts its own, which is in no state-mounts
smbase; mksite
echo x | site_file var/lib/nfs/shares.exports
lb > "$T/o" 2> "$T/e"
check 'a file under /var/lib/nfs, nfs off: no NOTE' eq "$?:$(cat "$T/e")" 0:
mkdir -p "$SITE/modules/nfs"; printf '[module]\n' > "$SITE/modules/nfs/module.conf"
printf '[module nfs]\n' >> "$SITE/system.conf"
rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check '... nfs on: the NOTE' eq "$?:$(cat "$T/e")" "0:$(hidden /var/lib/nfs/shares.exports nvme/sys/nfs /var/lib/nfs)"
# the records' NOTEs: the build box's preflight says them, once a build; a host has no preflight, so its layer build does
mkbase; mksite ''
lb > "$T/o" 2> "$T/e"
check 'a keyless root on the build box: rc 0, no NOTE here' eq "$?:$(cat "$T/e")" 0:
rm -rf "$OUTD"
fx_manifest toweros-20261209.1
lb > "$T/o" 2> "$T/e"
check 'a keyless root on a host: rc 0, the NOTE' eq "$?:$(cat "$T/e")" "0:$NOTE"
# what fails after the checks (here layer_diff's refusal) says none either
echo x | site_file "$(printf 'etc/a\tb')"; rm -rf "$OUTD"
lb > "$T/o" 2> "$T/e"
check '... and none when the layer is refused after its checks' eq "$?:$(grep -c NOTE "$T/e")" 2:0
rm -f "$TW_ETC/toweros-manifest"

finish
