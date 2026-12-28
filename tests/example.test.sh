#!/bin/sh
# tests/example.test.sh: the template and the generic layer checks (R170, R171). sites/example/system.conf, the
# adopters' start, passes build/common.sh's site_validate as the build's preflight runs it, builds and passes every
# generic layer check as shipped (a keyless root is a NOTE, not a refusal); its variants off this release's shape fail
# those checks, and layer_refusals refuses them from the records alone, with the same lines. tests/fixtures/sites/full/,
# a made-up site with every section of system.schema and every upstream module, builds clean too, and the generic
# checks bite on copies of its root. sites/README.md names every key of system.schema and every upstream module
# option. A site's own pins are its own checks (sites/<site>/checks.sh) and suite.
# Runs as root under busybox ash (the renderers chown, the modules chroot):
#   docker run --rm --network none -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh example
# shellcheck shell=sh disable=SC2016,SC2034,SC2154,SC2015,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
require_root "the renderers chown to 0:0 and the modules chroot; run it in the rt image"

TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
. "$TW_LIB"
. "$ROOT/rootfs/usr/lib/toweros/site.sh"
. "$ROOT/rootfs/usr/lib/toweros/sections.sh"
. "$ROOT/rootfs/usr/lib/toweros/modules.sh"
. "$ROOT/rootfs/usr/lib/toweros/layer-checks.sh"
# the harness stubs setsid (it only logs); render.sh must really lead its own session
TW_SETSID=$(PATH=$REALPATH command -v setsid) || TW_SETSID=setsid
export TW_SETSID

R=$ROOT/rootfs
W=$T/example-work # not $T/work: t wipes that
EXAMPLE=$ROOT/sites/example
FULL=$ROOT/tests/fixtures/sites/full
TAB=$(printf '\t')
NOTE='layer: NOTE: [user root] has no key: root logs in on the console only'
# the refusal of a site without [host] gw4, as layer-checks.sh words it: what this suite holds is that both
# layer_checks and layer_refusals print it, alone or among others, in its place
GW4=$(sed -n 's/.*_lr_fail "\(\[host\] gw4: [^"]*\)".*/\1/p' "$ROOT/rootfs/usr/lib/toweros/layer-checks.sh")
. "$(dirname "$0")/sitelib.sh"

# sv SITEDIR: build/common.sh's site_validate, the build's preflight judgement; stdout in $W/sv.out, stderr in
# $W/sv.err, rc in $W/sv.rc
sv() {
	(. "$ROOT/build/common.sh" && site_validate "$1" "$ROOT") > "$W/sv.out" 2> "$W/sv.err"
	echo "$?" > "$W/sv.rc"
}

# ------------------------------------------------------------------------------------------- the template
t example
# the template as shipped: it validates with the NOTE (no [user root] key: console logins only) and builds with every
# generic layer check passing, unedited
sv "$EXAMPLE"
check 'the template: site_validate passes (rc 0), silent on stdout' eq "$(cat "$W/sv.rc"):$(cat "$W/sv.out")" '0:'
check 'the template: the keyless NOTE on stderr, alone' eq "$(cat "$W/sv.err")" "$NOTE"
check 'the template has no [user root] key' [ -z "$(site_val "$EXAMPLE/system.conf" user root key)" ]
validate "$EXAMPLE/system.conf" > "$W/val.out"
check 'the template: the schema and its modules validate' eq "$?:$(cat "$W/val.out")" '0:'
cp "$EXAMPLE/system.conf" "$W/example.conf"
build_site "$W/example.conf" "$W/ex" 2> "$W/ex.err"
check 'the template builds (sections, modules)' eq $? 0 || sed 's/^/    /' "$W/ex.err"
TW_FETCH_SKIP=1 layer_checks "$W/ex.recs" "$W/ex" > "$W/lc.out" 2> "$W/lc.err"
check 'the template passes every generic layer check' eq "$?:$(cat "$W/lc.out")" '0:' || sed 's/^/    /' "$W/lc.out"
check 'the template: layer_checks says no NOTE (site_validate, the preflight, says it once a build)' \
	eq "$(cat "$W/lc.err")" ''
# no [user root] at all: root has no key either, and the build says the same NOTE, once
mkdir -p "$W/noroot"
sed '/^\[user root\]$/d' "$EXAMPLE/system.conf" > "$W/noroot/system.conf"
check 'a copy of the template without [user root]' not grep -q '^\[user root\]' "$W/noroot/system.conf"
sv "$W/noroot"
check 'no [user root]: site_validate passes (rc 0), silent on stdout' eq "$(cat "$W/sv.rc"):$(cat "$W/sv.out")" '0:'
check 'no [user root]: the same NOTE on stderr, alone' eq "$(cat "$W/sv.err")" "$NOTE"

# variant SEDSCRIPT LINE: the template's copy edited by SEDSCRIPT builds, and its layer_checks fail with LINE
variant() {
	sed "$1" "$W/example.conf" > "$W/var.conf"
	build_site "$W/var.conf" "$W/var" 2> "$W/var.err" || { sed 's/^/    /' "$W/var.err"; return 1; }
	TW_FETCH_SKIP=1 layer_checks "$W/var.recs" "$W/var" > "$W/var.out" 2> /dev/null
	_rc=$?
	[ "$_rc" -eq 1 ] && grep -qxF "check: FAIL layer: $2" "$W/var.out" || { echo "    rc=$_rc, wanted [$2]"; sed 's/^/    /' "$W/var.out"; return 1; }
}
check 'the template with ip4 = dhcp' variant 's|^ip4 = .*|ip4 = dhcp|; /^gw4/d' 'ip4 = dhcp is not in this release: give a static address with its prefix'
check 'the template with [bridge lan]' variant 's|^\[bridge br0\]|[bridge lan]|' 'bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0'
check 'the template with [user admin]' variant 's|^\[pool nvme\]|[user admin]\n[pool nvme]|' '[user admin]: users other than root are not in this release'
check 'the template with [nic eth0] in place of [nic lan0]' variant 's|^\[nic lan0\]|[nic eth0]|' 'bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0, and declare [nic lan0]'
check 'layer-checks.sh has one [host] gw4 refusal' [ "$(printf '%s\n' "$GW4" | grep -c '^\[host\] gw4: .')" = 1 ]
check 'the template without gw4' variant '/^gw4/d' "$GW4"
check 'the template with its bridge port not lan0' variant 's|^ports = lan0|ports = lan9|' 'bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0'
check 'the template with [passthrough] bdfs and no ids' variant 's|^\[pool nvme\]|[passthrough]\nbdfs = 0000:03:00.0 0000:03:00.1\n[pool nvme]|' \
	'[passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it'
# the preflight refuses what the layer would, before any build: site_validate on a variant's own site dir
mkdir -p "$W/vsite"
sed '/^gw4/d' "$EXAMPLE/system.conf" > "$W/vsite/system.conf"
sv "$W/vsite"
check 'site_validate refuses the template without gw4: rc 1' eq "$(cat "$W/sv.rc")" 1
check '...with layer_refusals'"'"' line on stdout' eq "$(cat "$W/sv.out")" "check: FAIL layer: $GW4"

# the build box's preflight refuses Windows line endings in every file the build parses (lib.sh's site_crlf, gen_build's
# rule on a host), naming it; a payload (rootfs/) is not parsed
mkdir -p "$W/csite/rootfs/etc"
cp "$EXAMPLE/system.conf" "$W/csite/"
printf 'a\r\n' > "$W/csite/rootfs/etc/motd"
sv "$W/csite"
check 'a CRLF payload in rootfs/: site_validate passes' eq "$(cat "$W/sv.rc")" 0
# and a file name no stick can hold, before a build that could only fail on it: layer-checks.sh's layer_names
echo x > "$W/csite/rootfs/etc/a:b"
sv "$W/csite"
check 'a file named a:b: rc 1, no NOTE' eq "$(cat "$W/sv.rc")$(cat "$W/sv.err")" 1
check '...naming it' eq "$(cat "$W/sv.out")" \
	"check: FAIL layer: the stick's FAT cannot hold the name rootfs/etc/a:b: it has one of : * ? \" < > | or a control character"
rm "$W/csite/rootfs/etc/a:b"
printf '0644 /etc/motd\r\n' > "$W/csite/perms"
sv "$W/csite"
check 'a CRLF perms: rc 1' eq "$(cat "$W/sv.rc")" 1
check '...naming it' eq "$(cat "$W/sv.err")" "build: $W/csite/perms has Windows line endings: save it with LF"

# the build box's preflight refuses a site file with an exec bit that no perms line keeps: the stick's FAT keeps no
# modes, so the layer lays every site file 0644 and only a perms line makes one executable (R174). Build box only: a
# host sees no mode on the FAT
mkdir -p "$W/xsite/rootfs/etc/local.d"
cp "$EXAMPLE/system.conf" "$W/xsite/"
printf '#!/bin/sh\n' > "$W/xsite/rootfs/etc/local.d/x.start"
chmod 0755 "$W/xsite/rootfs/etc/local.d/x.start"
sv "$W/xsite"
check 'an executable rootfs/ file and no perms line: rc 1' eq "$(cat "$W/sv.rc")" 1
check '...naming the file and the perms line to add' eq "$(cat "$W/sv.err")" \
	"build: $W/xsite/rootfs/etc/local.d/x.start is executable, and no perms line keeps it so (the stick's FAT keeps no modes: the layer lays it 0644): add '0755 /etc/local.d/x.start' to $W/xsite/perms"
printf '# local.d\n0644 /etc/local.d/x.start\n' > "$W/xsite/perms"
sv "$W/xsite"
check 'a perms line without an exec bit: rc 1' eq "$(cat "$W/sv.rc")" 1
printf '0644 /etc/local.d/x.start\n0750 etc/local.d/x.start\n' > "$W/xsite/perms"
sv "$W/xsite"
check 'the last perms line for it keeps an exec bit: rc 0' eq "$(cat "$W/sv.rc"):$(grep -c 'is executable' "$W/sv.err")" '0:0'
# a site module's files/: its own perms, or the site's (layer-build applies the site's after every module)
mkdir -p "$W/xsite/modules/m/files/usr/local/bin"
printf '[module]\n' > "$W/xsite/modules/m/module.conf"
printf '#!/bin/sh\n' > "$W/xsite/modules/m/files/usr/local/bin/m-tool"
chmod 0700 "$W/xsite/modules/m/files/usr/local/bin/m-tool"
sv "$W/xsite"
check "a site module's executable file and no perms line: rc 1" eq "$(cat "$W/sv.rc")" 1
check '...naming both perms files, with its own mode' eq "$(cat "$W/sv.err")" \
	"build: $W/xsite/modules/m/files/usr/local/bin/m-tool is executable, and no perms line keeps it so (the stick's FAT keeps no modes: the layer lays it 0644): add '0700 /usr/local/bin/m-tool' to $W/xsite/modules/m/perms (or $W/xsite/perms)"
echo '0700 /usr/local/bin/m-tool' > "$W/xsite/modules/m/perms"
sv "$W/xsite"
check "...with the module's perms line: rc 0" eq "$(cat "$W/sv.rc")" 0
echo '0644 /usr/local/bin/m-tool' >> "$W/xsite/perms"
sv "$W/xsite"
check "...but the site's perms, applied last, takes it away: rc 1" eq "$(cat "$W/sv.rc")" 1
# the preflight reads perms as the layer does (modules.sh's _mod_perms): MODE is the first word, PATH the rest of the
# line, a name with a blank included; the last line without its newline, slashes before the path; a # after the path is
# part of it. pfm PERMS: that perms file over an executable "x tool" and "xtool": the preflight's rc, then the modes
# _mod_perms leaves on a staged root ("-" when it refuses)
mkdir -p "$W/psite/rootfs/usr/local/bin"
cp "$EXAMPLE/system.conf" "$W/psite/"
pfm() {
	printf '%b' "$1" > "$W/psite/perms"
	for _x in 'x tool' xtool; do
		echo x > "$W/psite/rootfs/usr/local/bin/$_x"
		chmod 0755 "$W/psite/rootfs/usr/local/bin/$_x"
	done
	sv "$W/psite"
	rm -rf "$W/proot"
	cp -R "$W/psite/rootfs" "$W/proot"
	chmod 0644 "$W/proot/usr/local/bin/"*
	if _mod_perms "$W/psite" "$W/proot" 2> /dev/null; then
		echo "$(cat "$W/sv.rc") $(stat -c %a "$W/proot/usr/local/bin/x tool") $(stat -c %a "$W/proot/usr/local/bin/xtool")"
	else
		echo "$(cat "$W/sv.rc") -"
	fi
}
X='0755 /usr/local/bin/xtool\n'
check 'perms: a name with a blank' eq "$(pfm "${X}0755 /usr/local/bin/x tool\n")" '0 755 755'
check 'perms: the last line without its newline' eq "$(pfm "${X}0755 /usr/local/bin/x tool")" '0 755 755'
check 'perms: no slash, two slashes, blanks and a tab around the words' \
	eq "$(pfm "0755 usr/local/bin/xtool\n \t0755 \t //usr/local/bin/x tool \n")" '0 755 755'
check 'perms: a # line, an indented one and a blank one are skipped' \
	eq "$(pfm "#0644 /usr/local/bin/xtool\n  # 0644 /usr/local/bin/xtool\n\n${X}0755 /usr/local/bin/x tool\n")" '0 755 755'
check 'perms: the last of two lines, not an executable mode' \
	eq "$(pfm "${X}0755 /usr/local/bin/x tool\n0644 /usr/local/bin/x tool")" '1 644 755'
check 'perms: a # after the path is part of it: refused before the build, as the layer would' \
	eq "$(pfm "0755 /usr/local/bin/x tool\n0755 /usr/local/bin/xtool # why\n")" '1 -'
check "...with the line to write" grep -qF "xtool is executable, and no perms line keeps it so (the stick's FAT keeps no modes: the layer lays it 0644): add '0755 /usr/local/bin/xtool' to $W/psite/perms" "$W/sv.err"

# ------------------------------------------------------------------------------------------- the refusals alone
t refusals
# layer_refusals RECS: layer_checks' (f), from the records alone, so build.sh's preflight refuses before any build what
# the layer would refuse at its checks (R171), with the same lines in the same order
sc_parse "$FULL/system.conf" > "$W/full.recs"
layer_refusals "$W/full.recs" > "$W/rf.out" 2>&1
check 'the full site: layer_refusals passes, silent' eq "$?:$(cat "$W/rf.out")" '0:'
layer_notes "$W/full.recs" > "$W/rf.out" 2>&1
check 'the full site: layer_notes silent (it has keys: no NOTE)' eq "$?:$(cat "$W/rf.out")" '0:'
sc_parse "$EXAMPLE/system.conf" > "$W/exs.recs"
layer_refusals "$W/exs.recs" > "$W/exs.out" 2> "$W/exs.err"
check 'the template as shipped: layer_refusals passes (rc 0), silent (the NOTE is layer_notes'"'"')' \
	eq "$?:$(cat "$W/exs.out")$(cat "$W/exs.err")" '0:'
layer_notes "$W/exs.recs" > "$W/exs.out" 2> "$W/exs.err"
check 'the template as shipped: layer_notes rc 0, silent on stdout' eq "$?:$(cat "$W/exs.out")" '0:'
check 'the template as shipped: layer_notes says the keyless NOTE on stderr' eq "$(cat "$W/exs.err")" "$NOTE"
# rf EXTRA: layer_refusals' lines for the template's copy with EXTRA (printf %b) appended; rn EXTRA: layer_notes'
# (stderr) for the same copy
rf() {
	{ cat "$W/example.conf"; printf '%b' "$1"; } > "$W/rf.conf"
	sc_parse "$W/rf.conf" > "$W/rf.recs" && layer_refusals "$W/rf.recs"
}
rn() {
	{ cat "$W/example.conf"; printf '%b' "$1"; } > "$W/rn.conf"
	sc_parse "$W/rn.conf" > "$W/rn.recs" && layer_notes "$W/rn.recs" 2>&1
}
check 'bdfs without ids: one line, naming both keys' eq "$(rf '[passthrough]\nbdfs = 0000:03:00.0\n' 2> /dev/null)" \
	'check: FAIL layer: [passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it'
check 'bdfs with ids: no line' eq "$(rf '[passthrough]\nids = ffff:0001\nbdfs = 0000:03:00.0\n' 2> /dev/null)" ''
check 'ids alone, or usb-bdf alone: no line' \
	eq "$(rf '[passthrough]\nids = ffff:0001\n' 2> /dev/null)/$(rf '[passthrough]\nusb-bdf = 0000:04:00.0\n' 2> /dev/null)" '/'
rf '[passthrough]\nbdfs = 0000:03:00.0\n' > /dev/null 2>&1
check 'bdfs without ids: rc 1' eq "$?" 1
# [kernel] cmdline: the words an entry's options may not carry (lib.sh's opt_refused, gen_install's and check.sh class
# 11's rule, R174), refused from the records, so a host's layer build refuses what the build box refuses
for w in softdog.nowayout=0 root=/dev/sda1 console=ttyS0,115200; do
	check "[kernel] cmdline with $w: one line, opt_refused's" \
		eq "$(rf "[kernel]\ncmdline = intel_iommu=on $w\n" 2> /dev/null; echo "rc $?")" \
		"check: FAIL layer: [kernel] cmdline: $(opt_refused "$w")
rc 1"
done
check '[kernel] cmdline without a refused word: no line' eq "$(rf '[kernel]\ncmdline = intel_iommu=on iommu=pt\n' 2>&1)" ''
check '[kernel] cmdline with an old rig word: no line (R175: it means nothing)' \
	eq "$(rf '[kernel]\ncmdline = intel_iommu=on toweros.rig toweros.wd_t=20\n' 2>&1)" ''
AKEY='key = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAdopterKeyAdopterKeyAdopterKeyAdopterKeyAdo me@adopter\n'
check 'a real key in [user root]: no line, no NOTE' eq "$(rf "$AKEY" 2>&1)$(rn "$AKEY")" ''
# [pool NAME] import: the base imports nvme and hdd, and another pool only where its section says so (R209)
pnote() { echo "layer: NOTE: [pool $1] has no import: the base does not import it. Write import = yes if it should, or import = no if a module or a guest of yours uses it"; }
check 'a pool without import: no refusal' eq "$(rf '[pool tank]\nscrub-day = 3\n' 2>&1; echo "rc $?")" 'rc 0'
check '... a NOTE for each' eq "$(rn "${AKEY}[pool tank]\nscrub-day = 3\n[pool old.1]\n")" "$(pnote tank)
$(pnote old.1)"
check 'import = yes, import = no: no line, no NOTE' \
	eq "$(rf '[pool tank]\nimport = yes\n[pool old]\nimport = no\n' 2>&1)$(rn "${AKEY}[pool tank]\nimport = yes\n[pool old]\nimport = no\n")" ''
for p in nvme hdd; do
	for v in yes no; do
		check "import = $v on $p: refused" variant "s|^\\[pool $p\\]|&\\nimport = $v|" \
			"[pool $p] import: the base imports nvme and hdd at every boot: leave it out"
	done
done
mkdir -p "$W/psite2"
{ cat "$EXAMPLE/system.conf"; printf '[pool tank]\nimport = maybe\n'; } > "$W/psite2/system.conf"
sv "$W/psite2"
check 'import takes yes or no' eq "$(cat "$W/sv.rc"):$(cat "$W/sv.err")" "1:system.conf: [pool tank] import: 'maybe' is not enum:yes,no"
check 'no key in [user root]: the NOTE, from layer_notes alone' eq "$(rf '' 2>&1)/$(rn '')" "/$NOTE"
sed '/^\[user root\]$/d' "$EXAMPLE/system.conf" > "$W/noroot.conf"
sc_parse "$W/noroot.conf" > "$W/noroot.recs"
check 'no [user root] at all: the same NOTE' eq "$(layer_notes "$W/noroot.recs" 2>&1)" "$NOTE"
check 'no [user root] at all: layer_refusals passes, silent' eq "$(layer_refusals "$W/noroot.recs" 2>&1; echo "rc $?")" 'rc 0'
# the VM replicas: a pair that tower-vm-backup refuses every night (seen on real ZFS: rc 2, "no bk- snapshot in common")
VB='[module vm-backup]\nreplica = nvme/vms/a/disk0 -> hdd/b/a\n'
check 'replicas: two sources, two targets, one under the other: no line, no NOTE' \
	eq "$(rf "${VB}replica = nvme/vms/a -> hdd/b\nreplica = nvme/vms/b 1/disk0 -> hdd/b/a b\n" 2>&1)$(rn "$AKEY${VB}replica = nvme/vms/a -> hdd/b\n")" ''
check 'replicas: one DST for two SRCs: refused, saying why' eq "$(rf "${VB}replica = nvme/vms/b b/disk0 -> hdd/b/a\n" 2>&1; echo "rc $?")" \
	"check: FAIL layer: [module vm-backup] replica 'nvme/vms/b b/disk0 -> hdd/b/a': hdd/b/a is the replica of nvme/vms/a/disk0 already, and takes no other source's: give each its own
rc 1"
check 'replicas: SRC = DST: refused, saying why' eq "$(rf '[module vm-backup]\nreplica = nvme/vms/a -> nvme/vms/a\n' 2>&1)" \
	"check: FAIL layer: [module vm-backup] replica 'nvme/vms/a -> nvme/vms/a': a dataset cannot be its own replica"
# what works, but not as one may think: a NOTE each, no refusal
check 'replicas: one SRC to two DSTs: no refusal' eq "$(rf "${VB}replica = nvme/vms/a/disk0 -> usb/b/a\n" 2>&1; echo "rc $?")" 'rc 0'
check '... a NOTE, saying why' eq "$(rn "$AKEY${VB}replica = nvme/vms/a/disk0 -> usb/b/a\n")" \
	"layer: NOTE: [module vm-backup] nvme/vms/a/disk0 has more than one replica: tower-health reports a source once, so the last one's ok hides another's failure"
check 'replicas: three DSTs: the NOTE once' eq "$(rn "$AKEY${VB}replica = nvme/vms/a/disk0 -> usb/b/a\nreplica = nvme/vms/a/disk0 -> usb/c/a\n" | wc -l | tr -d ' ')" 1
check 'replicas: one line twice: no refusal' eq "$(rf "${VB}replica = nvme/vms/a/disk0 -> hdd/b/a\n" 2>&1; echo "rc $?")" 'rc 0'
check '... a NOTE' eq "$(rn "$AKEY${VB}replica = nvme/vms/a/disk0 -> hdd/b/a\n")" \
	"layer: NOTE: [module vm-backup] replica 'nvme/vms/a/disk0 -> hdd/b/a' is given twice: once is enough"
check 'replicas: DST under SRC: no refusal' eq "$(rf '[module vm-backup]\nreplica = nvme/vms/a -> nvme/vms/a/r\n' 2>&1; echo "rc $?")" 'rc 0'
check '... a NOTE, saying why' eq "$(rn "$AKEY"'[module vm-backup]\nreplica = nvme/vms/a -> nvme/vms/a/r\n')" \
	'layer: NOTE: [module vm-backup] nvme/vms/a/r is under its source nvme/vms/a: it is lost with it (and a zvol takes none)'
check 'replicas: a DST whose name only starts as SRC does: no NOTE' eq "$(rn "$AKEY"'[module vm-backup]\nreplica = nvme/vms/a -> nvme/vms/ab\n')" ''
# several at once: (f)'s order, as layer_checks reports them, and layer_checks prints the same lines
sed -e '/^gw4 = /d' -e 's|^\[pool nvme\]|[user admin]\n[passthrough]\nbdfs = 0000:03:00.0\n[pool nvme]|' "$EXAMPLE/system.conf" > "$W/many.conf"
sc_parse "$W/many.conf" > "$W/many.recs"
layer_refusals "$W/many.recs" > "$W/many.out" 2> /dev/null
check 'several: rc 1' eq "$?" 1
check 'several: no gw4, then the user, then bdfs' eq "$(cat "$W/many.out")" "check: FAIL layer: $GW4
check: FAIL layer: [user admin]: users other than root are not in this release
check: FAIL layer: [passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it"
build_site "$W/many.conf" "$W/many" 2> /dev/null
TW_FETCH_SKIP=1 layer_checks "$W/many.recs" "$W/many" > "$W/many.lc" 2> /dev/null
check 'several: layer_checks rc 1' eq "$?" 1
check 'several: layer_checks prints the same lines, in the same order' eq "$(cat "$W/many.lc")" "$(cat "$W/many.out")"

# ------------------------------------------------------------------------------------------- the full site builds
t full
# every section of system.schema declared, every upstream module enabled
awk '/^\[/ { s = $1; sub(/^\[/, "", s); sub(/\]$/, "", s); print s }' "$R/usr/share/toweros/system.schema" | sort -u > "$W/kinds.want"
cut -f1 "$W/full.recs" | sort -u > "$W/kinds.got"
check 'the full site declares every section of system.schema' eq "$(comm -23 "$W/kinds.want" "$W/kinds.got" | tr '\n' ' ')" ''
for _d in "$ROOT"/modules/*/; do _d=${_d%/}; echo "${_d##*/}"; done | sort > "$W/mods.want"
sc_names "$W/full.recs" module | sort > "$W/mods.got"
check 'the full site enables every upstream module' cmp -s "$W/mods.want" "$W/mods.got"
check 'the full site: five [user root] keys' eq "$(sc_get "$W/full.recs" user root key | wc -l | tr -d ' ')" 5
sv "$FULL"
check 'the full site: site_validate passes, silent' eq "$(cat "$W/sv.rc"):$(cat "$W/sv.out")$(cat "$W/sv.err")" '0:'
build_site "$FULL/system.conf" "$W/full" 2> "$W/full.err"
check 'the full site builds (sections, then the six modules)' eq $? 0 || sed 's/^/    /' "$W/full.err"
RF=$W/full
TW_FETCH_SKIP=1 layer_checks "$W/full.recs" "$RF" > "$W/lc.out"
check 'the full site passes every generic layer check (TW_FETCH_SKIP=1)' eq "$?" 0 || sed 's/^/    /' "$W/lc.out"
for m in $(sc_names "$W/full.recs" module); do
	mod_checks "$W/full.recs" "$m" "$ROOT/modules/$m" "$RF" > "$W/mc.$m"
	check "the full site: module $m's checks pass" eq "$?" 0 || sed 's/^/    /' "$W/mc.$m"
done

# ------------------------------------------------------------------------------------------- the generic checks bite
t layer-checks-once
# build/check.sh class 16 runs layer_run_checks on the built root again: the NOTEs are layer-build's, once a build
rm -rf "$W/once"; mkdir -p "$W/once"; cp -R "$FULL" "$W/once/site"; : > "$W/once/mods"
mkdir -p "$W/once/site/rootfs/var/log"; echo x > "$W/once/site/rootfs/var/log/x"
cp -a "$RF" "$W/once/root"; echo 'nvme/sys/log /var/log' > "$W/once/root/usr/share/toweros/state-mounts"
fx_manifest toweros-20261209.1
TW_FETCH_SKIP=1 layer_run_checks "$W/full.recs" "$W/once/root" "$W/once/mods" "$W/once/site" > "$W/once/out" 2> "$W/once/err"
check 'layer_run_checks: rc 0, no line' eq "$?:$(cat "$W/once/out" "$W/once/err")" 0:
rm -f "$TW_ETC/toweros-manifest"

t layer-checks-neg
# lcn LINE: layer_checks (no fetch check) on $W/neg fails, rc 1, with "check: FAIL layer: LINE"
lcn() {
	TW_FETCH_SKIP=1 layer_checks "$W/full.recs" "$W/neg" > "$W/neg.out"
	_rc=$?
	[ "$_rc" -eq 1 ] && grep -qF "check: FAIL layer: $1" "$W/neg.out" || { echo "    rc=$_rc, wanted [$1]"; sed 's/^/    /' "$W/neg.out"; return 1; }
}
fresh_neg() { rm -rf "$W/neg"; cp -a "$RF" "$W/neg"; }
fresh_neg; echo other > "$W/neg/etc/hostname"
check '(a) a rendered file that differs' lcn '/etc/hostname is not what system.conf renders'
fresh_neg; sed '/^PasswordAuthentication/d' "$W/neg/etc/ssh/sshd_config" > "$W/x"; cat "$W/x" > "$W/neg/etc/ssh/sshd_config"
check '(b) sshd_config without PasswordAuthentication no' lcn 'sshd_config lacks: ^PasswordAuthentication no$'
fresh_neg; echo 'PermitRootLogin yes' >> "$W/neg/etc/ssh/sshd_config"
check '(b) a second PermitRootLogin' lcn 'sshd_config has 4 ListenAddress/AllowUsers/PermitRootLogin lines, system.conf makes 3'
fresh_neg; chmod 0644 "$W/neg/root/.ssh/authorized_keys"
check '(c) authorized_keys not 0600' lcn 'root/.ssh/authorized_keys is not 0600 0:0'
fresh_neg; echo 'ssh-ed25519 AAAAx extra' >> "$W/neg/root/.ssh/authorized_keys"
check '(c) an extra key' lcn "root/.ssh/authorized_keys is not [user root]'s keys"
fresh_neg; chmod 0755 "$W/neg/root/.ssh"
check '(c) root/.ssh not 0700' lcn 'root/.ssh is not 0700 0:0'
fresh_neg; grep -v 'scrub hdd' "$W/neg/etc/crontabs/root" > "$W/x"; cat "$W/x" > "$W/neg/etc/crontabs/root"
check '(d) a missing scrub line' lcn 'etc/crontabs/root lacks the scrub line of pool hdd'
# a site's own crontab: the line as sites/README.md prints it, whatever its blanks, as crond reads it
for l in '0 3 19 * * /usr/sbin/zpool scrub hdd' ' 0  3\t19 *  *\t /usr/sbin/zpool  scrub hdd ' '0 3 19 * * /usr/sbin/zpool scrub hdd # monthly'; do
	fresh_neg; { cat "$W/x"; printf "$l\\n"; } > "$W/neg/etc/crontabs/root"
	TW_FETCH_SKIP=1 layer_checks "$W/full.recs" "$W/neg" > "$W/neg.out"
	check "(d) the scrub line written '$l'" eq "$?:$(cat "$W/neg.out")" '0:'
done
# (crond's blanks are a space and a tab: a CR at the line's end is part of the pool's name to it)
for l in '0 3 19 * * /usr/sbin/zpool scrub hdd\r' '0\t3\t19\t*\t*\t/usr/sbin/zpool scrub hdd\r' '0\v3 19 * * /usr/sbin/zpool scrub hdd' \
	'0 3 18 * * /usr/sbin/zpool scrub hdd' '#0 3 19 * * /usr/sbin/zpool scrub hdd' '0 3 19 * * /usr/sbin/zpool scrub hdd2' \
	'0 3 19 * * /usr/sbin/zpool scrub -s hdd' '10 3 19 * * /usr/sbin/zpool scrub hdd'; do
	fresh_neg; { cat "$W/x"; printf "$l\\n"; } > "$W/neg/etc/crontabs/root"
	check "(d) '$l' is not the scrub line" lcn 'etc/crontabs/root lacks the scrub line of pool hdd'
done
fresh_neg; echo elsewhere > "$W/neg/etc/localtime"
check '(d) a wrong localtime' lcn 'etc/localtime is not zoneinfo/UTC'
fresh_neg; mkdir -p "$W/neg/usr/share/man/man1"; : > "$W/neg/usr/share/man/man1/x.1"
check '(g) a man page' lcn 'documentation is in the root:'
fresh_neg; mkdir -p "$W/neg/usr/share/doc/foo"; : > "$W/neg/usr/share/doc/foo/README"
check '(g) a share/doc file' lcn 'documentation is in the root:'
# (g) the base's policy, check.sh's classes 3 to 15 (layer-checks.sh's base_*; tests/layer-checks.test.sh holds each
# through layer-build)
fresh_neg; echo '::reboot:/sbin/reboot' >> "$W/neg/etc/inittab"
check '(g) an inittab with ::reboot:' lcn 'inittab has a ::wait: or ::reboot: line'
fresh_neg; chown 0:0 "$W/neg/var/lib/chrony"
check '(g) the chrony dir at 0:0' lcn '/var/lib/chrony is not 101:102'
# a module's package whose user comes first in the install order moves chrony's ids: the root's own passwd and group say
# them
chrony_ids() { # UID GID: chrony's account in $W/neg
	sed "s/^chrony:x:[0-9]*:[0-9]*:/chrony:x:$1:$2:/" "$RF/etc/passwd" > "$W/neg/etc/passwd"
	sed "s/^chrony:x:[0-9]*:/chrony:x:$2:/" "$RF/etc/group" > "$W/neg/etc/group"
}
fresh_neg; chrony_ids 102 103; chown 102:103 "$W/neg/var/lib/chrony"
base_owners "$W/neg" > "$W/neg.out"
check "(g) chrony at 102:103 in passwd and group, and its dir theirs: passes" eq "$?$(cat "$W/neg.out")" 0
chown 101:102 "$W/neg/var/lib/chrony"
check "(g) ...the dir at another's ids" lcn '/var/lib/chrony is not 102:103'
chown 102:102 "$W/neg/var/lib/chrony"
check "(g) ...the dir at another's gid" lcn '/var/lib/chrony is not 102:103'
fresh_neg; sed '/^chrony:/d' "$RF/etc/passwd" > "$W/neg/etc/passwd"
check '(g) a passwd without chrony, which chronyd runs as' lcn '/etc/passwd or /etc/group has no chrony'
fresh_neg; rm -f "$W/neg/etc/group"; ln -s /etc/group "$W/neg/etc/group"
check "(g) a group that is a link (the build host's would be read)" lcn '/etc/group is a link'
fresh_neg; chown 0:0 "$W/neg/var/lib/swtpm-localca"
check "(g) swtpm's CA dir at 0:0 (swtpm_setup, run as qemu, could not make a new vTPM's certificates)" \
	lcn '/var/lib/swtpm-localca is not 36:34 750'
fresh_neg; chmod 0755 "$W/neg/var/lib/swtpm-localca"
check "(g) swtpm's CA dir at 0755" lcn '/var/lib/swtpm-localca is not 36:34 750'
fresh_neg; sed '/^user\.max_user_namespaces/d' "$W/neg/etc/sysctl.d/90-toweros.conf" > "$W/x"
cat "$W/x" > "$W/neg/etc/sysctl.d/90-toweros.conf"
check '(g) 90-toweros.conf without user.max_user_namespaces = 0' \
	lcn 'sysctl.d/90-toweros.conf lacks: ^user\.max_user_namespaces ?= ?0$'
fresh_neg; rm -f "$W/neg/etc/ssh/sshd_config"; ln -s /etc/ssh/sshd_config "$W/neg/etc/ssh/sshd_config"
check "(g) a link where the policy reads a file (the build host's would be judged)" \
	lcn "/etc/ssh/sshd_config is a link: the base's policy reads a file there"

t layer-checks-fetch
# (e), TW_FETCH_SKIP unset: the full site's root has beszel enabled and no /usr/local/bin/beszel-agent
fresh_neg
unset TW_FETCH_SKIP
layer_checks "$W/full.recs" "$W/neg" > "$W/neg.out"
check '(e) a fetch whose file is missing: rc 1' eq "$?" 1
check '(e) the line names the fetch and the path' \
	grep -qxF 'check: FAIL layer: module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is missing' "$W/neg.out"
TW_FETCH_SKIP=1 layer_checks "$W/full.recs" "$W/neg" > "$W/neg.out"
check '(e) under TW_FETCH_SKIP=1 the same root passes' eq "$?" 0
layer_checks "$W/ex.recs" "$W/ex" > "$W/ex.lc"
check "(e) the example enables no module, and beszel's pin is judged all the same (the base carries every module's)" \
	grep -qxF 'check: FAIL layer: module beszel: fetch beszel-agent: /usr/local/bin/beszel-agent is missing' "$W/ex.lc"
# a pinned file: a site module with a fetch, its pin the file's own sha256
mkdir -p "$W/neg/etc/toweros/site/modules/pin" "$W/neg/opt"
echo payload > "$W/neg/opt/p"
PSHA=$(sha256sum < "$W/neg/opt/p" | cut -d' ' -f1)
printf '[module]\n[fetch pin]\nurl = https://example.invalid/p\nsha256 = %s\nto = /opt/p\n' "$PSHA" > "$W/neg/etc/toweros/site/modules/pin/module.conf"
printf '[module pin]\n' > "$W/pin.conf"
sc_parse "$W/pin.conf" > "$W/pin.recs"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) a pinned file with its sha256: no fetch line' not grep -q 'fetch pin' "$W/neg.out"
echo tampered > "$W/neg/opt/p"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) ...and the line names the pin' grep -qxF "check: FAIL layer: module pin: fetch pin: /opt/p is not the pinned $PSHA" "$W/neg.out"
printf '[module nosuchmod]\n' > "$W/pin.conf"
sc_parse "$W/pin.conf" > "$W/pin.recs"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) an enabled module with no module.conf in the root' grep -q 'check: FAIL layer: module nosuchmod: no module.conf in the root' "$W/neg.out"

# links out of the root: each check must refuse a link, not judge the file it points at (outside, on the build host)
t layer-checks-links
HOSTSIDE=$T/hostside
mkdir -p "$HOSTSIDE"
lnk() { # lnk REL TARGET: REL in a fresh copy of the full site's root becomes a link to TARGET
	fresh_neg
	rm -rf "${W:?}/neg/$1"
	ln -s "$2" "$W/neg/$1"
}
echo hv1 > "$HOSTSIDE/hostname"
lnk etc/hostname "$HOSTSIDE/hostname"
check '(a) etc/hostname a link to a file with the right content' lcn '/etc/hostname is a link; system.conf renders a file'
cp "$RF/usr/share/zoneinfo/UTC" "$HOSTSIDE/UTC"
lnk etc/localtime "$HOSTSIDE/UTC"
check '(d) etc/localtime a link to the right zoneinfo' lcn '/etc/localtime is a link; system.conf renders a file'
cp "$RF/etc/ssh/sshd_config" "$HOSTSIDE/sshd_config"
lnk etc/ssh/sshd_config "$HOSTSIDE/sshd_config"
check '(b) sshd_config a link to a good file' lcn '/etc/ssh/sshd_config is a link; system.conf renders a file'
cp "$RF/root/.ssh/authorized_keys" "$HOSTSIDE/authorized_keys"
chmod 0600 "$HOSTSIDE/authorized_keys"
lnk root/.ssh/authorized_keys "$HOSTSIDE/authorized_keys"
check '(c) authorized_keys a link to the right keys' lcn '/root/.ssh/authorized_keys is a link; system.conf renders a file'
fresh_neg
mv "$W/neg/etc/ssh" "$HOSTSIDE/ssh"
ln -s "$HOSTSIDE/ssh" "$W/neg/etc/ssh"
check '(b) a parent directory that is a link out of the root' lcn '/etc/ssh/sshd_config is outside the root (a parent directory is a link)'
fresh_neg
mkdir -p "$W/neg/etc/toweros/site/modules/pin" "$W/neg/opt"
echo payload > "$HOSTSIDE/p"
PSHA=$(sha256sum < "$HOSTSIDE/p" | cut -d' ' -f1)
ln -s "$HOSTSIDE/p" "$W/neg/opt/p"
printf '[module]\n[fetch pin]\nurl = https://example.invalid/p\nsha256 = %s\nto = /opt/p\n' "$PSHA" > "$W/neg/etc/toweros/site/modules/pin/module.conf"
printf '[module pin]\n' > "$W/pin.conf"
sc_parse "$W/pin.conf" > "$W/pin.recs"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) a fetch target that is a link to the pinned content' grep -qxF 'check: FAIL layer: module pin: fetch pin: /opt/p is a link' "$W/neg.out"
# (e): a parent of `to` that is a link out of the root, the pinned file behind it; and the same for module.conf
fresh_neg
mkdir -p "$W/neg/etc/toweros/site/modules/pin" "$HOSTSIDE/opt/sub"
echo payload > "$HOSTSIDE/opt/sub/p"
PSHA=$(sha256sum < "$HOSTSIDE/opt/sub/p" | cut -d' ' -f1)
ln -s "$HOSTSIDE/opt" "$W/neg/opt"
printf '[module]\n[fetch pin]\nurl = https://example.invalid/p\nsha256 = %s\nto = /opt/sub/p\n' "$PSHA" > "$W/neg/etc/toweros/site/modules/pin/module.conf"
printf '[module pin]\n' > "$W/pin.conf"
sc_parse "$W/pin.conf" > "$W/pin.recs"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) a fetch target under a link out of the root' grep -qxF 'check: FAIL layer: module pin: fetch pin: /opt/sub/p sits under a link out of the root' "$W/neg.out"
fresh_neg
mkdir -p "$HOSTSIDE/mods/pin" "$W/neg/etc/toweros/site"
printf '[module]\n[fetch pin]\nurl = https://example.invalid/p\nsha256 = %s\nto = /opt/sub/p\n' "$PSHA" > "$HOSTSIDE/mods/pin/module.conf"
ln -s "$HOSTSIDE/mods" "$W/neg/etc/toweros/site/modules"
layer_checks "$W/pin.recs" "$W/neg" > "$W/neg.out"
check '(e) a module.conf under a link out of the root' grep -qxF 'check: FAIL layer: module pin: /etc/toweros/site/modules/pin/module.conf is a link or sits under one out of the root' "$W/neg.out"

# ------------------------------------------------------------------------------------------- the adopters' reference
t readme
# sites/README.md is the only reference an adopter has (docs/ is not in the public copy): it must name every section
# and key of system.schema and every option of every upstream module
README=$ROOT/sites/README.md
awk '/^\[/ { s = $0; sub(/^\[/, "", s); sub(/\].*/, "", s); sub(/ .*/, "", s); print s; next }
	/^[a-z]/ { k = $0; sub(/[ \t]*=.*/, "", k); print k }' "$R/usr/share/toweros/system.schema" > "$W/names"
for _m in "$ROOT"/modules/*/module.conf; do
	awk '/^\[option / { s = $2; sub(/\]$/, "", s); print s }' "$_m" >> "$W/names"
done
sort -u "$W/names" > "$W/names.u"
check 'the names were read (the schema and the modules)' [ "$(wc -l < "$W/names.u")" -gt 20 ]
: > "$W/missing"
while IFS= read -r _n; do
	[ -n "$_n" ] || continue
	# named as `name` (a key or an option) or opened as [name (a section header), so `to` is not found in "to the"
	grep -qF -e "\`$_n\`" -e "[$_n" "$README" 2> /dev/null || echo "$_n" >> "$W/missing"
done < "$W/names.u"
check 'sites/README.md names every section, key and module option' eq "$(tr '\n' ' ' < "$W/missing")" ''

finish
