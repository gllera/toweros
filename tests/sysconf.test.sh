#!/bin/sh
# tests/sysconf.test.sh: the system.conf parser (rootfs/usr/lib/toweros/sysconf.awk) and its queries (site.sh, R171):
# every fixture under tests/fixtures/sysconf parses to its .out or is refused with its .err, under
# each awk this host has; the sc_get / sc_one / sc_names / sc_has queries; the schema, the module declarations,
# sc_type_ok / sc_name_ok and sc_validate (fixtures under tests/fixtures/sysconf/validate: NAME.conf with the stderr
# lines it must give in NAME.err, or valid.conf, which must pass).
# Runs under busybox ash: docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh sysconf
# shellcheck shell=sh disable=SC2016
. "$(dirname "$0")/harness.sh"

FX=$ROOT/tests/fixtures/sysconf
TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
# shellcheck source=../rootfs/usr/lib/toweros/site.sh
. "$ROOT/rootfs/usr/lib/toweros/site.sh"

t parse-fixtures
for AWK in 'busybox awk' mawk gawk original-awk awk; do
	command -v "${AWK%% *}" > /dev/null 2>&1 || continue
	TW_AWK=$AWK
	export TW_AWK
	for f in "$FX"/*.conf; do
		b=${f%.conf}
		if [ -f "$b.out" ]; then
			check "$AWK ${b##*/}: records" eq "$(sc_parse "$f")" "$(cat "$b.out")"
		else
			sc_parse "$f" > "$T/o" 2> "$T/e"
			rc=$?
			check "$AWK ${b##*/}: rc 2" eq "$rc" 2
			check "$AWK ${b##*/}: message" eq "$(cat "$T/e")" "sysconf: $f:$(cat "$b.err")"
			check "$AWK ${b##*/}: no records" [ ! -s "$T/o" ]
		fi
	done
done
unset TW_AWK

t queries
sc_parse "$FX/values.conf" > "$T/r"
check 'sc_get lists in order' eq "$(sc_get "$T/r" user root key | wc -l)" 2
# the first two comma fields, not a width: the public copy's address map changes the address's length
check 'sc_one' eq "$(sc_one "$T/r" user root key | cut -d, -f1-2)" 'from="198.51.100.23",restrict'
sc_parse "$FX/basic.conf" > "$T/r"
check 'sc_names' eq "$(sc_names "$T/r" nic)" lan0
check 'sc_has singleton' sc_has "$T/r" host -
check 'sc_has absent' not sc_has "$T/r" nic lan1

t numeric-looking names
printf '[disk 1]\nsize = a\n[disk 1.0]\nsize = b\n[disk 01]\nsize = c\n' > "$T/n.conf"
sc_parse "$T/n.conf" > "$T/r"
check 'sc_get 1' eq "$(sc_get "$T/r" disk 1 size)" a
check 'sc_get 1.0' eq "$(sc_get "$T/r" disk 1.0 size)" b
check 'sc_get 01' eq "$(sc_get "$T/r" disk 01 size)" c
check 'sc_one 1.0' eq "$(sc_one "$T/r" disk 1.0 size)" b
check 'sc_get 1e0' eq "$(sc_get "$T/r" disk 1e0 size)" ''
check 'sc_get 1.00' eq "$(sc_get "$T/r" disk 1.00 size)" ''
check 'sc_has 1.0' sc_has "$T/r" disk 1.0
check 'sc_has 1e0' not sc_has "$T/r" disk 1e0
check 'sc_has 1.00' not sc_has "$T/r" disk 1.00
check 'sc_names in order' eq "$(sc_names "$T/r" disk | tr '\n' ' ')" '1 1.0 01 '

SCHEMA=$ROOT/rootfs/usr/share/toweros/system.schema
VF=$FX/validate

t decls
sc_decls_schema "$SCHEMA" > "$T/d"
check 'schema: a singleton kind line' eq "$(grep -c '^host	no	-	' "$T/d")" 1
check 'schema: an instance kind line' eq "$(grep -c '^nic	yes	-	' "$T/d")" 1
check 'schema: module has no keys' eq "$(grep -c '^module	' "$T/d")" 1
check 'schema: required one' eq "$(grep '^host	no	ip4	' "$T/d")" 'host	no	ip4	required	one	ip4cidr-or-dhcp	'
check 'schema: optional list' eq "$(grep '^host	no	dns	' "$T/d")" 'host	no	dns	optional	list	ip4	'
check 'schema: arc-max and arc-min are bytes' eq "$(grep '^zfs	no	arc-' "$T/d" | cut -f3-6 | tr '\t\n' ' /')" 'arc-max optional one bytes/arc-min optional one bytes/'
check 'schema: instance key' eq "$(grep '^nic	yes	mac	' "$T/d" | cut -f4-6 | tr '\t' ' ')" 'required one mac'
printf '[host]\nname = optional one\n' > "$T/bad.schema"
check 'schema: a short declaration is refused' not sc_decls_schema "$T/bad.schema" > /dev/null 2>&1
check 'schema: an unreadable file is refused' not sc_decls_schema "$T/none" > /dev/null 2>&1
sc_decls_module "$VF/beszel.module.conf" beszel > "$T/m"
check 'module decls: required' eq "$(sed -n 1p "$T/m")" 'module beszel	no	listen	required	one	addrport	'
check 'module decls: defaults' eq "$(sed -n 2p "$T/m")" 'module beszel	no	note	optional	one	text	a'
printf '[option a]\nlist = yes\ndefault = x\ndefault = y\n[option b]\ndefault = p\ndefault = q\n' > "$T/l.conf"
sc_decls_module "$T/l.conf" m > "$T/m"
check 'module decls: list defaults joined' eq "$(sed -n 1p "$T/m")" 'module m	no	a	optional	list	text	x|y'
check 'module decls: a non-list keeps the first' eq "$(sed -n 2p "$T/m")" 'module m	no	b	optional	one	text	p'
check 'module decls: none' eq "$(sc_decls_module "$FX/basic.conf" m)" ''

ok() { check "type $1 ok '$2'" sc_type_ok "$1" "$2"; }
no() { check "type $1 not '$2'" not sc_type_ok "$1" "$2"; }
t types
ok hostname hv1; ok hostname a; ok hostname a-b1; no hostname HV1; no hostname -a; no hostname a-; no hostname ''
no hostname "$(printf 'a%.0s' $(seq 64))"; ok hostname "$(printf 'a%.0s' $(seq 63))"
ok ip4 0.0.0.0; ok ip4 255.255.255.255; ok ip4 198.51.100.4; no ip4 256.1.1.1; no ip4 1.2.3; no ip4 1.2.3.4.5; no ip4 01.2.3.4; no ip4 1.2.3.4/24
ok ip4cidr 10.0.0.1/0; ok ip4cidr 10.0.0.1/32; no ip4cidr 10.0.0.1/33; no ip4cidr 10.0.0.1; no ip4cidr 10.0.0.300/24
ok ip4cidr-or-dhcp dhcp; ok ip4cidr-or-dhcp 10.0.0.1/24; no ip4cidr-or-dhcp DHCP; no ip4cidr-or-dhcp 10.0.0.1; no ip4cidr-or-dhcp 'dhcp x'
ok addrport 127.0.0.1:1; ok addrport 127.0.0.1:65535; ok addrport 0.0.0.0:8090; no addrport 127.0.0.1:0; no addrport 127.0.0.1:65536; no addrport 127.0.0.1; no addrport :80
ok mac 02:00:00:aa:bb:cc; no mac 02:00:00:AA:BB:CC; no mac 02:00:00:aa:bb; no mac 02-00-00-aa-bb-cc
ok bdf 0000:03:00.0; ok bdf 00af:ff:1f.7; no bdf 0000:01:00.8; no bdf 000:01:00.0; no bdf 0000:01:00:0
ok bdfs '0000:03:00.0'; ok bdfs '0000:03:00.0 0000:03:00.1'; no bdfs '0000:03:00.0  0000:03:00.1'; no bdfs '0000:03:00.0 x'; no bdfs ''
ok pciids '10de:2705'; ok pciids '10de:2705 10de:22bb'; no pciids '10de:27'; no pciids '10de:2705,10de:22bb'
ok uint 0; ok uint 8589934592; no uint -1; no uint 1.5; no uint ''; no uint 1k; ok uint 007
ok bytes 0; ok bytes 8589934592; ok bytes 18446744073709551615; no bytes '' 2> /dev/null
ok day 1; ok day 28; ok day 15; no day 0; no day 29; no day 01; no day 100
ok words a; ok words 'a b c'; no words 'a  b'
no words ''; no words ' a'; no words 'a '
ok text x; ok text 'x y'; no text ''
ok path /; ok path /a/b; no path a/b; no path ''
ok zfsopt zfs_arc_max=5; ok zfsopt zfs_vdev_x_1=0; no zfsopt zfs_arc_max=; no zfsopt arc_max=5; no zfsopt zfs_arc_max=x; no zfsopt 'zfs_a=1 zfs_b=2'
# authkey and pubkey: a key sshd reads. $FX/pubkeys holds one of each type the image's sshd takes, each accepted by its
# ssh-keygen -lf too: made up of words, but for the ecdsa ones, which it takes only when they are points of the curve
# (generated, their private half thrown away)
why() { # why TYPE VALUE TEXT: refused, and stderr says TEXT
	sc_type_ok "$1" "$2" 2> "$T/e"
	rc=$?
	check "type $1 not '$2'" [ "$rc" -ne 0 ]
	check "  saying '$3'" grep -qF -e "$3" "$T/e"
}
# bytes, [zfs] arc-max's and arc-min's: a number the zfs module takes at its load, as the site wrote it. Measured on the
# image's: 08589934592 and anything above 2^64 - 1 fail the load (no pool then), 010 loads as octal, 8
for v in 08589934592 010 0100000000000 -1 1.5 8G 0x10 ' 1' 18446744073709551616 28446744073709551615 100000000000000000000 99999999999999999999999999; do
	why bytes "$v" 'write the number of bytes in digits, no 0 before it, at most 18446744073709551615'
done
for AWK in 'busybox awk' mawk gawk original-awk awk; do
	command -v "${AWK%% *}" > /dev/null 2>&1 || continue
	TW_AWK=$AWK
	export TW_AWK
	n=0
	while read -r kt kb kc; do
		n=$((n + 1))
		for k in "$kt $kb" "$kt $kb $kc" "$kt $kb a b # c" "$kt  $kb  $kc"; do ok authkey "$k"; ok pubkey "$k"; done
		for o in 'restrict' 'from="198.51.100.23"' 'from="198.51.100.*,192.0.2.0/24",no-pty,command="/bin/x \"a b\" c\d"' 'restrict ' \
			'restrict,' ',restrict' 'no-pty,,restrict' ',,from="198.51.100.23",,no-pty,,' 'no-pty, ' ','; do
			ok authkey "$o $kt $kb $kc"
			why pubkey "$o $kt $kb" 'options'
		done
		# cut in the middle, by a character, by a whole group of four; a group too many; a character that is no base64
		h=$(printf '%s\n' "$kb" | cut -c "1-$((${#kb} / 8 * 4))")
		for b in "$h" "${kb%?}" "${kb%????}" "${kb%%=*}AAAA" "$kb\"" "$kb,x" "$kb=" AAAA; do
			why authkey "$kt $b $kc" "the key after $kt is cut short"
			why pubkey "$kt $b" "the key after $kt is cut short"
		done
		# the body of another type
		while read -r ot ob _; do
			[ "$ot" = "$kt" ] || why authkey "$kt $ob" "the key after $kt is cut short, altered or of another type"
		done < "$FX/pubkeys"
		for q in \" \'; do why authkey "$q$kt $kb $kc$q" 'in quotes'; why pubkey "$q$kt $kb$q" 'in quotes'; done
		why authkey "from=\"198.51.100.23\", no-pty $kt $kb" 'no blank'
		why authkey "from=\"198.51.100.23\" restrict $kt $kb" 'no blank'
		why authkey "from=\"198.51.100.23 $kt $kb" 'no blank'
		why authkey "command=\"x\\\" $kt $kb" 'no blank'
		why authkey "from=198.51.100.23 $kt $kb" 'no blank'
		why authkey "$kt $kb c $kt $kb" 'more than one key'
		why authkey "x$kt $kb" "'x$kt' is not a key type"
	done < "$FX/pubkeys"
	check "$AWK: seven types" eq "$n" 7
	read -r kt kb kc < "$FX/pubkeys"
	for v in ssh-ed2551 ssh-dss SSH-ED25519 rsa-sha2-256 ssh-ed25519-cert-v01@openssh.com foo; do
		why authkey "$v $kb $kc" "'$v' is not a key type"
		why pubkey "$v $kb" "'$v' is not a key type"
	done
	# a value no key is as long as is refused before its body is decoded, which takes a minute a megabyte
	x=$(head -c 1000000 /dev/zero | tr '\0' A)
	for y in authkey pubkey; do why "$y" "$kt $x" 'longer than any key' > "$T/long" || cut -c 1-200 "$T/long"; done
	for v in "$kb" "$kt" "$kt notakey" /root/key.pub '-----BEGIN OPENSSH PRIVATE KEY-----' ''; do
		why authkey "$v" 'no public key in it'
		why pubkey "$v" 'no public key in it'
	done
	# pubkey: one public key alone, which a module may insert verbatim between double quotes in a file the shell
	# sources (beszel's KEY="{{key}}"): no options, and none of " $ ` \ in its comment
	for v in 'a"b' '$(reboot)' '`reboot`' 'a\b'; do why pubkey "$kt $kb $v" 'comment'; ok authkey "$kt $kb $v"; done
	why pubkey " $kt $kb" 'options'
done
unset TW_AWK
for AWK in false nonesuch-awk; do
	TW_AWK=$AWK
	no authkey "$kt $kb" 2> /dev/null
	no pubkey "$kt $kb" 2> /dev/null
done
unset TW_AWK
ok dataset nvme/vms; ok dataset 'nvme/vms/win 11/disk0'; ok dataset hdd/backups/a.b:c-d_e; no dataset nvme; no dataset 'nvme /x'; no dataset /nvme/x; no dataset 'nvme//x'
ok replica 'nvme/vms/vm1 -> hdd/backups/vms/vm1'; ok replica 'nvme/vms/win 11/disk0 -> hdd/backups/vms/win 11/disk0'; no replica 'nvme/vms/vm1'; no replica 'nvme/vms/vm1 -> hdd'; no replica 'nvme/vms/vm1->hdd/b'
# a second blank beside the -> would be the last of SRC's name, a dataset there is none of
for v in 'nvme/vms/vm1  -> hdd/b/vm1' 'nvme/vms/vm1 ->  hdd/b/vm1'; do why replica "$v" 'one blank on each side of the ->'; done
ok replica 'nvme/vms/win  11/disk0 -> hdd/b/win  11'
ok tz America/New_York; ok tz UTC; ok tz Etc/GMT+1; ok tz America/Argentina/Buenos_Aires; no tz /UTC; no tz 'America/ New_York'; no tz America/; no tz ''
ok account share:1002; ok account _x-y:0; no account Share:1; no account share; no account share:; no account share:x
ok enum:smoke,none smoke; ok enum:smoke,none none; no enum:smoke,none smok; no enum:smoke,none 'smoke,none'; no enum:smoke,none ''; no enum:smoke,none None
check "unknown type" not sc_type_ok nonesuch x 2> /dev/null

t names
check 'nic eth0' sc_name_ok nic eth0
check 'nic 15 chars' sc_name_ok nic abcdefghijklmno
check 'nic 16 chars' not sc_name_ok nic abcdefghijklmnop
check 'nic upper' not sc_name_ok nic LAN0
check 'bridge dash' not sc_name_ok bridge br-0
check 'pool' sc_name_ok pool nvme-1.x_y
check 'pool digit first' not sc_name_ok pool 1nvme
check 'user' sc_name_ok user _svc-1
check 'user upper' not sc_name_ok user Bob
check 'module' sc_name_ok module beszel-agent
check 'module underscore' not sc_name_ok module a_b
# a module.conf's [dataset NAME]: one level under nvme/sys, which gen_datasets and tower-init make (design §3.12a)
check 'dataset' sc_name_ok dataset nvme/sys/demo
check 'dataset dots, digits, _ and -' sc_name_ok dataset nvme/sys/a.b_c-1
check 'dataset outside nvme/sys' not sc_name_ok dataset hdd/x
check 'dataset with no pool' not sc_name_ok dataset foo
check 'dataset nvme/sys itself' not sc_name_ok dataset nvme/sys
check 'dataset nested' not sc_name_ok dataset nvme/sys/a/b
check 'dataset upper' not sc_name_ok dataset nvme/sys/Data
check 'dataset dot first' not sc_name_ok dataset nvme/sys/.x
check 'dataset space' not sc_name_ok dataset 'nvme/sys/a b'

t validate
sc_parse "$VF/valid.conf" > "$T/r"
check 'valid.conf parses' eq "$?" 0
sc_decls_schema "$SCHEMA" > "$T/d"
sc_decls_module "$VF/beszel.module.conf" beszel >> "$T/d"
sc_validate "$T/r" "$T/d" system.conf 2> "$T/e"
check 'valid.conf: rc 0' eq "$?" 0
check 'valid.conf: silent' [ ! -s "$T/e" ]
for AWK in 'busybox awk' mawk gawk original-awk awk; do
	command -v "${AWK%% *}" > /dev/null 2>&1 || continue
	TW_AWK=$AWK
	export TW_AWK
	for f in "$VF"/*.conf; do
		b=${f%.conf}
		[ -f "$b.err" ] || continue
		sc_parse "$f" > "$T/r"
		sc_validate "$T/r" "$T/d" system.conf 2> "$T/e"
		check "$AWK ${b##*/}: rc 2" eq "$?" 2
		check "$AWK ${b##*/}: messages" eq "$(cat "$T/e")" "$(cat "$b.err")"
	done
	sc_parse "$VF/valid.conf" > "$T/r"
	check "$AWK valid.conf" sc_validate "$T/r" "$T/d" system.conf
done
unset TW_AWK

t fail closed
sc_parse "$VF/valid.conf" > "$T/r"
for AWK in false nonesuch-awk; do
	TW_AWK=$AWK sc_validate "$T/r" "$T/d" system.conf 2> "$T/e"
	check "sc_validate with awk $AWK: rc 2" eq "$?" 2
	check "sc_validate with awk $AWK: names the label" eq "$(grep -c '^system.conf: ' "$T/e")" 1
	TW_AWK=$AWK sc_decls_schema "$SCHEMA" > "$T/o" 2> /dev/null
	rc=$?; check "sc_decls_schema with awk $AWK: refused" [ "$rc" -ne 0 ]
	check "sc_decls_schema with awk $AWK: nothing written" [ ! -s "$T/o" ]
	TW_AWK=$AWK sc_decls_module "$VF/beszel.module.conf" beszel > "$T/o" 2> /dev/null
	rc=$?; check "sc_decls_module with awk $AWK: refused" [ "$rc" -ne 0 ]
	check "sc_decls_module with awk $AWK: nothing written" [ ! -s "$T/o" ]
done
sc_validate "$T/none" "$T/d" system.conf 2> "$T/e"
check 'sc_validate: unreadable records: rc 2' eq "$?" 2
check 'sc_validate: unreadable records: message' eq "$(cat "$T/e")" "system.conf: $T/none: cannot read"
sc_validate "$T/r" "$T/none" system.conf 2> "$T/e"
check 'sc_validate: unreadable decls: rc 2' eq "$?" 2
check 'sc_validate: unreadable decls: message' eq "$(cat "$T/e")" "system.conf: $T/none: cannot read"
: > "$T/empty"
sc_validate "$T/empty" "$T/none" system.conf 2> "$T/e"
check 'sc_validate: unreadable decls, empty records: rc 2' eq "$?" 2
sc_parse "$VF/twice.conf" > "$T/r2"
sc_validate "$T/r2" "$T/d" system.conf 2> "$T/e"
check 'exact stderr: one line' eq "$(cat "$T/e")" 'system.conf: [host] ip4: given twice'
check 'exact stderr: no blank last line' eq "$(tail -n 1 "$T/e")" 'system.conf: [host] ip4: given twice'
check 'exact stderr: bytes' eq "$(wc -c < "$T/e" | tr -d ' ')" "$(printf 'system.conf: [host] ip4: given twice\n' | wc -c | tr -d ' ')"

t update-gate-unknown
# the key left the schema (R175): a site that still carries it is refused with the unknown-key line
{ sed -n '1p' "$VF/valid.conf"; echo 'update-gate = none'; sed '1d' "$VF/valid.conf" | grep -v '^update-gate'; } > "$T/gate.conf"
sc_parse "$T/gate.conf" > "$T/r"
sc_validate "$T/r" "$T/d" system.conf 2> "$T/e"
check 'update-gate-unknown: rc 2' eq "$?" 2
check 'update-gate-unknown: the unknown-key line' eq "$(cat "$T/e")" 'system.conf: [host] update-gate: unknown key'

finish
