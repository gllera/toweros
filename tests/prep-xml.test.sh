#!/bin/sh
# tests/prep-xml.test.sh: rootfs/usr/local/sbin/prep-xml.sh (design §3.13, §5.1). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh prep-xml
# Fixtures (tests/fixtures/xml/): synthetic libvirt definitions of three domains, vm3, `win 11` and vm2, in the shape
# `virsh dumpxml --inactive` prints (one element per line, a final empty line), as written for another host (its
# emulator path, VNC on 0.0.0.0, vm2's ISO under /mnt/user/); live-*.xml are the same domains' later definitions (vm3
# and vm2 resized since). Names, UUIDs, MACs, sizes and passthrough addresses are made up.
. "$(dirname "$0")/harness.sh"

P=$ROOT/rootfs/usr/local/sbin/prep-xml.sh
FX=$ROOT/tests/fixtures/xml
W=$T/work
NEWEMU='<emulator>/usr/bin/qemu-system-x86_64</emulator>'
OLDPATH=/usr/libexec/qemu-kvm # the fixtures' emulator: another host's
OLDEMU="<emulator>$OLDPATH</emulator>"
VGA="<model type='vga' vram='16384' heads='1' primary='yes'/>"

# prep IN: runs the script; stdout -> $W/out, stderr -> $W/err, status -> $W/rc
prep() {
	sh "$P" "$@" > "$W/out" 2> "$W/err"
	echo $? > "$W/rc"
}
rc() { cat "$W/rc"; }
ok_run() { [ "$(rc)" = 0 ] && [ -s "$W/out" ] && [ ! -s "$W/err" ] || { echo "    rc=$(rc)"; sed 's/^/    err: /' "$W/err"; return 1; }; }
refused_run() { [ "$(rc)" = 2 ] && [ ! -s "$W/out" ] && [ -s "$W/err" ] || { echo "    rc=$(rc) out=$(wc -c < "$W/out") err=$(wc -c < "$W/err")"; return 1; }; }
fail_run() { [ "$(rc)" = 1 ] && [ ! -s "$W/out" ] && [ -s "$W/err" ] || { echo "    rc=$(rc) out=$(wc -c < "$W/out") err=$(wc -c < "$W/err")"; return 1; }; }
# changed IN OUT: the line numbers whose text differs, space-separated (both files must have the same length)
changed() { awk 'NR == FNR { a[FNR] = $0; n = FNR; next } { if (a[FNR] != $0) printf "%d ", FNR; m = FNR }
	END { if (n != m) printf "LEN %d!=%d", n, m }' "$1" "$2"; }
# lineno BRE FILE: line numbers matching BRE, space-separated
lineno() { grep -n -- "$1" "$2" | cut -d: -f1 | tr '\n' ' '; }
# want_changed IN: the lines prep must change, in order: emulator, graphics vnc, listen 0.0.0.0, qxl model
want_changed() {
	{ lineno '<emulator>' "$1"; lineno "<graphics type='vnc'" "$1"; lineno "<listen type='address' address='0\.0\.0\.0'/>" "$1"
	  lineno "<model type='qxl'" "$1"; } | tr ' ' '\n' | grep . | sort -n | tr '\n' ' '
}
line() { sed -n "$1p" "$2"; }

# ================================================================ interface
t interface
check 'script exists and is executable' test -x "$P"
prep
check 'no argument -> rc 1, empty stdout, message' fail_run
prep "$FX/vm3.xml" "$FX/win_11.xml"
check 'two arguments -> rc 1, empty stdout' fail_run
prep "$W/nonexistent.xml"
check 'missing file -> rc 1, empty stdout' fail_run
: > "$W/empty.xml"
prep "$W/empty.xml"
check 'empty input -> rc 1 (no emulator)' fail_run
grep -v '^[[:space:]]*#' "$P" > "$W/code"
check 'uses only sed and grep (no awk/perl/xml tools)' \
	not grep -Eq '(^|[^a-z])(awk|perl|python|xmllint|xmlstarlet|tr|cut|head|tail)[[:space:]]' "$W/code"

# ================================================================ the QXL + VNC domains
for vm in vm3 live-vm3; do
	t "qxl-vnc $vm"
	in=$FX/$vm.xml
	check "$vm: input carries the patterns" grep -q "websocket='-1' listen='0.0.0.0'" "$in"
	prep "$in"
	check "$vm: passes" ok_run
	exp=$(want_changed "$in")
	check "$vm: exactly 4 lines to change" eq "$(echo "$exp" | wc -w)" 4
	check "$vm: only emulator, graphics, listen and video model lines differ" eq "$(changed "$in" "$W/out")" "$exp"
	check "$vm: diff agrees (4 removed, 4 added)" eq "$(diff "$in" "$W/out" | grep -c '^[-+][^-+]')" 8
	n=$(lineno '<emulator>' "$in"); n=${n% }
	check "$vm: emulator line" eq "$(line "$n" "$W/out")" "    $NEWEMU"
	n=$(lineno "<model type='qxl'" "$in"); n=${n% }
	check "$vm: video model is vga, indentation kept" eq "$(line "$n" "$W/out")" "      $VGA"
	check "$vm: <address> under <video> survives" eq "$(line $((n + 1)) "$W/out")" "$(line $((n + 1)) "$in")"
	line $((n + 1)) "$W/out" > "$W/addr"
	check "$vm: ... and it is the pci <address> line" grep -q "^ *<address type='pci'" "$W/addr"
	n=$(lineno "<graphics type='vnc'" "$in"); n=${n% }
	check "$vm: graphics line" eq "$(line "$n" "$W/out")" \
		"    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1' sharePolicy='ignore'>"
	check "$vm: listen line" eq "$(line $((n + 1)) "$W/out")" "      <listen type='address' address='127.0.0.1'/>"
	check "$vm: no 0.0.0.0, websocket or qxl left" not grep -Eq "0\.0\.0\.0|websocket=|type='qxl'" "$W/out"
	cp "$W/out" "$W/once.xml"
	prep "$W/once.xml"
	check "$vm: idempotent (prep of prep = prep)" cmp -s "$W/out" "$W/once.xml"
done

# ================================================================ emulator-only domains
for vm in win_11 live-win_11; do
	t "emulator-only $vm"
	in=$FX/$vm.xml
	prep "$in"
	check "$vm: passes" ok_run
	n=$(lineno '<emulator>' "$in")
	check "$vm: only the emulator line differs" eq "$(changed "$in" "$W/out")" "$n"
	n=${n% }
	check "$vm: emulator line" eq "$(line "$n" "$W/out")" "    $NEWEMU"
	check "$vm: tpm <backend type='emulator'> untouched" eq "$(grep -c "type='emulator'" "$W/out")" \
		"$(grep -c "type='emulator'" "$in")"
	cp "$W/out" "$W/once.xml"
	prep "$W/once.xml"
	check "$vm: idempotent" cmp -s "$W/out" "$W/once.xml"
done

# ================================================================ ISO-attached domains
for vm in vm2 live-vm2; do
	t "iso $vm"
	in=$FX/$vm.xml
	check "$vm: input carries /mnt/user/" grep -q '/mnt/user/iso/' "$in"
	prep "$in"
	check "$vm: as defined -> rc 1, empty stdout, message" fail_run
	check "$vm: message names /mnt/user/" grep -q '/mnt/user/' "$W/err"
	# what `virsh change-media <vm> hda --eject --config` leaves: the cdrom <disk> without its <source>
	grep -v "<source file='/mnt/user/" "$in" > "$W/ejected.xml"
	check "$vm: exactly one line removed by the eject" eq "$(($(wc -l < "$in") - $(wc -l < "$W/ejected.xml")))" 1
	prep "$W/ejected.xml"
	check "$vm: ejected -> passes" ok_run
	check "$vm: ejected -> only the emulator line differs" eq "$(changed "$W/ejected.xml" "$W/out")" \
		"$(lineno '<emulator>' "$W/ejected.xml")"
	cp "$W/out" "$W/once.xml"
	prep "$W/once.xml"
	check "$vm: idempotent" cmp -s "$W/out" "$W/once.xml"
done

# ================================================================ validations on synthetic edits
base=$FX/vm3.xml
t 'two emulators'
sed "s|<emulator>.*|&\n    $OLDEMU|" "$base" > "$W/x.xml"
check 'fixture has 2 emulators' eq "$(grep -c '<emulator>' "$W/x.xml")" 2
prep "$W/x.xml"
check 'two <emulator> lines -> rc 1, empty stdout' fail_run

t 'no emulator'
grep -v '<emulator>' "$base" > "$W/x.xml"
prep "$W/x.xml"
check 'no <emulator> line -> rc 1, empty stdout' fail_run

t 'emulator split over lines'
sed "s|$OLDEMU|<emulator>\n$OLDPATH</emulator>|" "$base" > "$W/x.xml"
prep "$W/x.xml"
check 'an <emulator> not on one line -> rc 1' fail_run

t 'qxl not self-closing'
sed "s|<model type='qxl' \(.*\)/>|<model type='qxl' \1>\n        <acceleration accel3d='no'/>\n      </model>|" "$base" > "$W/x.xml"
check 'fixture has the long form' grep -q '<acceleration' "$W/x.xml"
prep "$W/x.xml"
check "a qxl <model> with children -> rc 1 (no type='qxl' left)" fail_run

t 'spice listen'
sed "s|</graphics>|&\n    <graphics type='spice' autoport='yes' listen='0.0.0.0'/>|" "$base" > "$W/x.xml"
prep "$W/x.xml"
check 'a 0.0.0.0 outside the VNC lines -> rc 2, empty stdout' refused_run
check 'message names 0.0.0.0' grep -q '0\.0\.0\.0' "$W/err"

# ================================================================ the console allow-list (loopback only)
# gfx LINE...: vm3 with its <graphics> element replaced by the given lines
gfx() {
	sed '/<graphics type=.vnc./,/<\/graphics>/d' "$base" > "$W/nog.xml"
	n=$(lineno "<audio id='1'" "$W/nog.xml"); n=${n% }
	{ sed -n "1,$((n - 1))p" "$W/nog.xml"; printf '%s\n' "$@"; sed -n "$n,\$p" "$W/nog.xml"; } > "$W/x.xml"
	prep "$W/x.xml"
}
refused() { # NAME LINE...: the console is refused (rc 2) and the message names the offending line's address
	nm=$1; shift
	gfx "$@"
	check "$nm -> rc 2, empty stdout" refused_run
}
accepted() { # NAME LINE...: passes with the graphics lines unchanged
	nm=$1; shift
	gfx "$@"
	check "$nm -> passes" ok_run
	printf '%s\n' "$@" > "$W/want.gfx"
	check "$nm -> kept as is" grep -qxF -f "$W/want.gfx" "$W/out"
}
t 'console allow-list: refused'
refused 'vnc listen=LAN address' "    <graphics type='vnc' port='-1' autoport='yes' listen='192.0.2.10'/>"
check 'message names the address' grep -q '192\.0\.2\.10' "$W/err"
refused 'vnc listen=::' "    <graphics type='vnc' port='-1' autoport='yes' listen='::'/>"
refused 'vnc listen=::1 (strict: IPv6 loopback is refused)' "    <graphics type='vnc' port='-1' autoport='yes' listen='::1'/>"
refused 'vnc listen=2001:db8::1' "    <graphics type='vnc' port='-1' autoport='yes' listen='2001:db8::1'/>"
refused 'spice listen=LAN address' "    <graphics type='spice' autoport='yes' listen='192.0.2.10'/>"
refused 'spice listen=::' "    <graphics type='spice' autoport='yes' listen='::'/>"
refused 'vnc child <listen address=LAN>' "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='address' address='192.0.2.10'/>" "    </graphics>"
refused 'spice child <listen address=LAN>' "    <graphics type='spice' autoport='yes'>" "      <listen type='address' address='192.0.2.10'/>" "    </graphics>"
refused 'child <listen address=::>' "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='address' address='::'/>" "    </graphics>"
refused 'child <listen address=2001:db8::1>' "    <graphics type='spice' autoport='yes'>" "      <listen type='address' address='2001:db8::1'/>" "    </graphics>"
check 'message names the element' grep -q '<listen' "$W/err"
refused "child <listen type='network'>" "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='network' network='br0'/>" "    </graphics>"
check "message names the network type" grep -q "type='network'" "$W/err"
refused "spice child <listen type='network'>" "    <graphics type='spice' autoport='yes'>" "      <listen type='network' network='br0'/>" "    </graphics>"
refused 'loopback attribute but a LAN child' "    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1'>" "      <listen type='address' address='192.0.2.10'/>" "    </graphics>"
refused 'second graphics element on the LAN' "    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1'/>" "    <graphics type='spice' autoport='yes' listen='192.0.2.10'/>"
refused 'a graphics tag over several lines' "    <graphics type='vnc' port='-1' autoport='yes'" "      listen='192.0.2.10'/>"
refused 'a <listen> without a type' "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen address='127.0.0.1'/>" "    </graphics>"
refused 'a double-quoted LAN address' '    <graphics type="vnc" port="-1" autoport="yes" listen="192.0.2.10"/>'
refused 'a double-quoted 127.0.0.1 (virsh writes single quotes)' '    <graphics type="vnc" port="-1" autoport="yes" listen="127.0.0.1"/>'
# a line may hold several tags (libvirt accepts a one-line <graphics>, which virsh never prints): each is checked
refused "one-line graphics with a <listen type='network'>" \
	"    <graphics type='vnc' port='-1' autoport='yes'><listen type='network' network='br0'/></graphics>"
check "...the network type named" grep -q "type='network'" "$W/err"
refused 'one-line graphics with a LAN <listen>' \
	"    <graphics type='spice' autoport='yes'><listen type='address' address='192.0.2.10'/></graphics>"
refused 'a loopback <listen> then a LAN one on one line' \
	"    <graphics type='vnc' autoport='yes'><listen type='address' address='127.0.0.1'/><listen type='address' address='192.0.2.10'/></graphics>"
refused 'a one-line graphics whose second tag spans lines' "    <graphics type='vnc' autoport='yes'><listen type='address'" \
	"        address='192.0.2.10'/></graphics>"
# a raw '>' inside an attribute's value is XML (virsh escapes it): the addresses after it are checked all the same
refused "a raw '>' in a graphics attribute, then a LAN listen" \
	"    <graphics type='vnc' port='-1' autoport='yes' passwd='a>b' listen='192.0.2.10'/>"
refused "a raw '>' in a <listen> attribute, then a LAN address" "    <graphics type='vnc' port='-1' autoport='yes'>" \
	"      <listen type='address' x='>' address='192.0.2.10'/>" "    </graphics>"
# whitespace around an attribute's = is XML
refused 'listen = LAN address (blanks around =)' "    <graphics type='vnc' port='-1' autoport='yes' listen ='192.0.2.10'/>"
refused 'listen= LAN address' "    <graphics type='vnc' port='-1' autoport='yes' listen= '192.0.2.10'/>"
refused 'child address = LAN' "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='address' address = '192.0.2.10'/>" "    </graphics>"
refused "child <listen type = 'network'>" "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type = 'network' network='br0'/>" "    </graphics>"

t 'console allow-list: accepted'
accepted 'vnc without a listen' "    <graphics type='vnc' port='-1' autoport='yes'/>"
accepted 'spice without a listen' "    <graphics type='spice' autoport='yes'/>"
accepted 'vnc listen=127.0.0.1' "    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1'/>"
accepted 'spice listen=127.0.0.1 with a child' "    <graphics type='spice' autoport='yes' listen='127.0.0.1'>" "      <listen type='address' address='127.0.0.1'/>" "    </graphics>"
accepted "child <listen type='address'> without an address" "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='address'/>" "    </graphics>"
accepted "child <listen type='socket'>" "    <graphics type='vnc' socket='/run/libvirt/qemu/vnc.sock'>" "      <listen type='socket' socket='/run/libvirt/qemu/vnc.sock'/>" "    </graphics>"
accepted "child <listen type='none'>" "    <graphics type='spice'>" "      <listen type='none'/>" "    </graphics>"
accepted 'one-line graphics with a loopback <listen>' \
	"    <graphics type='vnc' port='-1' autoport='yes'><listen type='address' address='127.0.0.1'/></graphics>"
accepted 'listen = 127.0.0.1 (blanks around =)' "    <graphics type='vnc' port='-1' autoport='yes' listen = '127.0.0.1'/>"
accepted "child <listen type = 'address' address = '127.0.0.1'>" "    <graphics type='vnc' port='-1' autoport='yes'>" \
	"      <listen type = 'address' address = '127.0.0.1'/>" "    </graphics>"
gfx "    <graphics type='vnc' port='-1' autoport='yes' listen='localhost'>" "      <listen type='address' address='localhost'/>" "    </graphics>"
check 'localhost -> passes' ok_run
check 'localhost is rewritten to 127.0.0.1 (both forms)' eq "$(grep -c "127\.0\.0\.1" "$W/out")" 2
check 'no localhost left' not grep -q localhost "$W/out"
grep -v '<graphics\|<listen\|</graphics>' "$W/nog.xml" > "$W/x.xml"
prep "$W/x.xml"
check 'a domain without any <graphics> passes' ok_run
t 'websocket elsewhere'
sed "s|</graphics>|&\n    <graphics type='spice' autoport='yes' websocket='-1' listen='127.0.0.1'/>|" "$base" > "$W/x.xml"
prep "$W/x.xml"
check 'a websocket= outside the VNC line -> rc 1' fail_run

t 'mnt user disk'
sed "s|/mnt/nvme/vms/vm3/vdisk1.img|/mnt/user/domains/vm3/vdisk1.img|" "$base" > "$W/x.xml"
check 'fixture has /mnt/user/' grep -q '/mnt/user/domains' "$W/x.xml"
prep "$W/x.xml"
check 'a /mnt/user/ vdisk -> rc 1' fail_run

t 'trailing newlines kept'
check 'the definition ends with an empty line (as virsh dumpxml prints it)' eq "$(tail -c 2 "$FX/win_11.xml" | od -An -tx1 | tr -d ' ')" 0a0a
prep "$FX/win_11.xml"
check 'byte length = input + the emulator growth' eq "$(wc -c < "$W/out")" "$(($(wc -c < "$FX/win_11.xml") + ${#NEWEMU} - ${#OLDEMU}))"
check 'output ends with the same empty line' eq "$(tail -c 3 "$W/out" | od -An -tx1 | tr -d ' ')" 3e0a0a
check 'byte-identical apart from the emulator line' cmp -s "$W/out" "$(sed "s|$OLDEMU|$NEWEMU|" "$FX/win_11.xml" > "$W/want.xml"; echo "$W/want.xml")"

t 'no trailing newline'
printf '%s' "$(cat "$FX/win_11.xml")" > "$W/x.xml"
prep "$W/x.xml"
check 'input without final newline passes' ok_run
check 'byte length = input + the emulator growth (no newline added)' eq "$(wc -c < "$W/out")" \
	"$(($(wc -c < "$W/x.xml") + ${#NEWEMU} - ${#OLDEMU}))"

finish
