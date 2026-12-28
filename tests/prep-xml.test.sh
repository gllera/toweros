#!/bin/sh
# tests/prep-xml.test.sh: rootfs/usr/local/sbin/prep-xml.sh (design §3.13, §5.1). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh prep-xml
# Fixtures (tests/fixtures/xml/): synthetic libvirt definitions of three domains, vm3, `win 11` and vm2, in the shape
# `virsh dumpxml --inactive` prints (one element per line, a final empty line), as written for another host (its
# emulator path, VNC on 0.0.0.0, vm2's ISO under /mnt/user/); live-*.xml are the same domains' later definitions (vm3
# and vm2 resized since); virt-manager.xml is what virt-manager makes of a Linux guest with nothing changed (SPICE with
# its channel, sound and USB redirection, virtio video). Names, UUIDs, MACs, sizes and passthrough addresses are made up.
. "$(dirname "$0")/harness.sh"

P=$ROOT/rootfs/usr/local/sbin/prep-xml.sh
FX=$ROOT/tests/fixtures/xml
W=$T/work
NEWEMU='<emulator>/usr/bin/qemu-system-x86_64</emulator>'
OLDPATH=/usr/libexec/qemu-kvm # the fixtures' emulator: another host's
OLDEMU="<emulator>$OLDPATH</emulator>"
VGA="<model type='vga' vram='16384' heads='1' primary='yes'/>"

# the QEMU the script asks for its machine types: a few of the image's, as `-machine help` prints them
TW_QEMU=$T/qemu
export TW_QEMU
cat > "$TW_QEMU" <<'EOF'
#!/bin/sh
[ "$*" = '-machine help' ] || exit 1
cat <<'LIST'
Supported machines are:
pc                   Standard PC (i440FX + PIIX, 1996) (alias of pc-i440fx-11.0)
pc-i440fx-11.0       Standard PC (i440FX + PIIX, 1996) (default)
pc-i440fx-9.1        Standard PC (i440FX + PIIX, 1996)
q35                  Standard PC (Q35 + ICH9, 2009) (alias of pc-q35-11.0)
pc-q35-10.0          Standard PC (Q35 + ICH9, 2009)
pc-q35-9.2           Standard PC (Q35 + ICH9, 2009)
pc-q35-5.1           Standard PC (Q35 + ICH9, 2009) (deprecated)
LIST
EOF
chmod +x "$TW_QEMU"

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

# ================================================================ a virt-manager Linux guest: SPICE and virtio video
t virt-manager
in=$FX/virt-manager.xml
prep "$in"
check 'passes' ok_run
diff "$in" "$W/out" | grep '^[-+][^-+]' > "$W/diff"
cat > "$W/want" <<EOF
-    <channel type='spicevmc'>
-      <target type='virtio' name='com.redhat.spice.0'/>
-      <address type='virtio-serial' controller='0' bus='0' port='2'/>
-    </channel>
-    <graphics type='spice' autoport='yes'>
+    <graphics type='vnc' port='-1' autoport='yes'>
-      <image compression='off'/>
-    <audio id='1' type='spice'/>
+    <audio id='1' type='none'/>
-      <model type='virtio' heads='1' primary='yes'/>
+      $VGA
-    <redirdev bus='usb' type='spicevmc'>
-      <address type='usb' bus='0' port='2'/>
-    </redirdev>
-    <redirdev bus='usb' type='spicevmc'>
-      <address type='usb' bus='0' port='3'/>
-    </redirdev>
EOF
check 'SPICE is VNC, its channel and USB redirection are gone, its audio is none, virtio video is VGA; no other line' \
	cmp -s "$W/want" "$W/diff" || diff "$W/want" "$W/diff"
check 'the interface keeps its virtio model' grep -qx "      <model type='virtio'/>" "$W/out"
cp "$W/out" "$W/once.xml"
prep "$W/once.xml"
check 'idempotent' cmp -s "$W/out" "$W/once.xml"
# edit NAME SED: the guest with SED applied; stopped NAME SED MESSAGE: ... is refused, rc 1, with MESSAGE
edit() { sed -E "$2" "$in" > "$W/x.xml"; check "$1: the fixture is edited" not cmp -s "$in" "$W/x.xml"; prep "$W/x.xml"; }
stopped() {
	edit "$1" "$2"
	check "$1 -> rc 1, empty stdout" fail_run
	check "$1: the message says what to change" grep -qF -- "$3" "$W/err"
}
edit 'a SPICE smartcard, a SPICE port' "s|^    <input type='tablet'.*|    <smartcard mode='passthrough' type='spicevmc'>\n      <address type='ccid' controller='0' slot='0'/>\n    </smartcard>\n    <channel type='spiceport'>\n      <source channel='org.example.port.0'/>\n      <target type='virtio' name='org.example.port.0'/>\n    </channel>\n    <redirdev bus='usb' type='spicevmc'/>\n&|"
check 'a SPICE smartcard, a SPICE port, a one-line redirdev: passes' ok_run
check '...and they are gone' cmp -s "$W/out" "$W/once.xml"
stopped 'a serial port over SPICE' "s|<serial type='pty'>|<serial type='spiceport'>|" "<serial type='spiceport'>"
stopped 'USB redirection over TCP' "s|(<redirdev bus='usb' type=)'spicevmc'|\1'tcp'|" "<redirdev bus='usb' type='tcp'>"
stopped 'a smartcard of the host' "s|^    <input type='tablet'.*|    <smartcard mode='host'/>\n&|" "<smartcard mode='host'/>"
stopped 'a SPICE channel closed on a line that holds more: never cut' \
	"s|^      <target type='virtio' name='com.redhat.spice.0'/>|&</channel><disk type='file'/>|" "<channel type='spicevmc'>"
stopped 'a SPICE console with a password' "s|<graphics type='spice'|& passwd='x'|" "<graphics type='spice' passwd='x'"
stopped 'a VNC console beside the SPICE one' "s|^    <graphics type='spice'|    <graphics type='vnc' port='-1' autoport='yes'/>\n&|" '2 VNC consoles'
stopped 'virtio video with 3D' "s|<model type='virtio' heads(.*)/>|<model type='virtio' heads\1>\n        <acceleration accel3d='yes'/>\n      </model>|" \
	"<model type='virtio' heads='1' primary='yes'>"
stopped 'virtio video on one line with its <video>' "s|^    <video>|    <video><model type='virtio'/></video>\n&|" "<model type='virtio'/>"
stopped 'a driver of virtio video' "s|^    <video>|&\n      <driver iommu='on'/>|" "<driver iommu='on'/>"
stopped 'video of another hypervisor' "s|<model type='virtio' heads|<model type='xen' heads|" "<model type='xen'"
stopped 'a second video device' "s|^    </video>|&\n    <video>\n      <model type='virtio' heads='1'/>\n    </video>|" '2 <video> devices'
stopped 'an RDP console' "s|<graphics type='spice'.*|<graphics type='rdp' autoport='yes'>|" "<graphics type='rdp'"
stopped 'ramfb with an address' "s|<model type='virtio' heads.*|<model type='ramfb'/>|" "delete the <address> line"
edit 'ramfb without one' "s|<model type='virtio' heads.*|<model type='ramfb'/>|; /slot='0x01' function='0x0'/d"
check 'ramfb without one: passes' ok_run

# ================================================================ machine types: what the image's QEMU lists
t machine
for m in pc-q35-noble pc-i440fx-rhel7.6.0 pc-q35-4.2 pc-q35-9.0+pve1 pc-q35-10 q35-10.0; do
	stopped "machine $m" "s|pc-q35-10.0|$m|" "no machine type '$m': write machine='q35'"
done
for m in q35 pc pc-q35-5.1; do
	edit "machine $m" "s|pc-q35-10.0|$m|"
	check "machine $m: passes" ok_run
done
edit 'no machine' "s| machine='pc-q35-10.0'||"
check 'no machine: passes (libvirt picks one)' ok_run
TW_QEMU=$T/no-qemu
edit 'no QEMU to ask' 's|pc-q35-10.0|pc-q35-noble|'
check 'no QEMU to ask: rc 0, the definition printed' eq "$(rc):$(grep -c "machine='pc-q35-noble'" "$W/out")" 0:1
check '  and stderr says that the machine type was not checked' eq "$(cat "$W/err")" \
	"prep-xml: NOTE: no QEMU at /usr/bin/qemu-system-x86_64 to ask: machine type 'pc-q35-noble' is not checked (run this on the host)"
edit 'no QEMU, no machine' "s| machine='pc-q35-10.0'||"
check 'no QEMU to ask and no machine type: silent' ok_run
TW_QEMU=$T/qemu

# ================================================================ UEFI: the image's own files, or libvirt's pick
t uefi
VARS=/var/lib/libvirt/qemu/nvram/vm4_VARS.fd # the guest's own
QCODE=/usr/share/qemu/edk2-x86_64-code.fd QVARS=/usr/share/qemu/edk2-i386-vars.fd
OCODE=/usr/share/OVMF/OVMF_CODE.fd OVARS=/usr/share/OVMF/OVMF_VARS.fd
# uefi ATTR LINE...: the guest with <os ATTR> and the lines after its <type>
uefi() {
	at=$1; shift
	printf '    %s\n' "$@" > "$W/fw"
	sed -e "s|<os>|<os$at>|" -e "/<type arch=/r $W/fw" "$in" > "$W/x.xml"
	prep "$W/x.xml"
}
loader() { echo "<loader readonly='yes' type='pflash' format='raw'>$1</loader>"; }
nvram() { echo "<nvram template='$1' templateFormat='raw' format='raw'>$VARS</nvram>"; }
E=" firmware='efi'"
fwbad() { # NAME ATTR LINE...: refused, each of the lines named, and what to do
	nm=$1; shift
	uefi "$@"
	check "$nm -> rc 1, empty stdout" fail_run
	check "$nm: says to delete both, and what goes" grep -q 'delete the <loader> and <nvram> elements (a <varstore> too).*boot entries' "$W/err"
	shift
	for l; do check "$nm: names ${l%% *}" grep -qF -- "${l%%.fd*}.fd" "$W/err"; done
}
fwok() { nm=$1; shift; uefi "$@"; check "$nm -> passes" ok_run; check "$nm -> kept as it is" eq "$(grep -cxF -f "$W/fw" "$W/out")" "$(($# - 1))"; }
fwbad 'firmware=efi with the files of Debian' "$E" "$(loader /usr/share/OVMF/OVMF_CODE_4M.fd)" "$(nvram /usr/share/OVMF/OVMF_VARS_4M.fd)"
check '  no word on <os> then' not grep -q 'write <os firmware' "$W/err"
fwbad 'the same files, no firmware=' '' "$(loader /usr/share/OVMF/OVMF_CODE_4M.fd)" "$(nvram /usr/share/OVMF/OVMF_VARS_4M.fd)"
check '  <os firmware> named, or the guest would start on BIOS' grep -q "write <os firmware='efi'>" "$W/err"
fwbad 'no firmware=, no template' '' "$(loader /usr/share/edk2/ovmf/OVMF_CODE.fd)"
fwbad 'a foreign template beside a loader of the image' '' "$(nvram /usr/share/OVMF/OVMF_VARS.ms.fd)"
fwbad 'firmware=efi, a template alone' "$E" "$(nvram /usr/share/OVMF/OVMF_VARS_4M.fd)"
fwbad 'firmware=efi with OVMF of the image, which libvirt does not know by that' "$E" "$(loader $OCODE)" "$(nvram $OVARS)"
# Secure Boot with the keys enrolled: no firmware of the image has them, whatever the loader
KEYS="<feature enabled='yes' name='enrolled-keys'/>"
keysbad() { # NAME LINE...: refused, the keys' line named, and which one to delete
	nm=$1; shift
	uefi "$E" "$@"
	check "$nm -> rc 1, empty stdout" fail_run
	check "$nm: names the line" grep -qF "$KEYS" "$W/err"
	check "$nm: says to delete it, and why" \
		grep -q "delete the <feature enabled='yes' name='enrolled-keys'/> line: .* no firmware with Secure Boot keys enrolled" "$W/err"
}
SB="<feature enabled='yes' name='secure-boot'/>"
keysbad 'enrolled keys, no file named' '<firmware>' "$KEYS" "$SB" '</firmware>'
check '  nothing said of files' not grep -q '<loader>' "$W/err"
keysbad "enrolled keys with the secure one" '<firmware>' "$KEYS" "$SB" '</firmware>' "$(loader /usr/share/qemu/edk2-x86_64-secure-code.fd)"
keysbad 'enrolled keys and the files of Debian' '<firmware>' "$KEYS" "$SB" '</firmware>' "$(loader /usr/share/OVMF/OVMF_CODE_4M.ms.fd)" "$(nvram /usr/share/OVMF/OVMF_VARS_4M.ms.fd)"
check '  one message: the files and their cure too' eq "$(grep -c 'delete the <loader> and <nvram> elements.*delete the <feature' "$W/err"):$(grep -c 'OVMF_CODE_4M.ms.fd\|OVMF_VARS_4M.ms.fd' "$W/err")" 1:2
fwok 'Secure Boot, no enrolled keys' "$E" '<firmware>' "<feature enabled='no' name='enrolled-keys'/>" "$SB" '</firmware>'
fwok 'Secure Boot, the keys not named' "$E" '<firmware>' "$SB" '</firmware>'
fwok 'the files of the image' '' "$(loader $OCODE)" "$(nvram $OVARS)"
fwok 'the files of the image, no template' '' "$(loader $OCODE)" "<nvram>$VARS</nvram>"
fwok "QEMU's of the image" '' "$(loader $QCODE)" "$(nvram $QVARS)"
fwok "firmware=efi with QEMU's of the image" "$E" "$(loader $QCODE)" "$(nvram $QVARS)"
fwok 'firmware=efi with the secure one' "$E" "$(loader /usr/share/qemu/edk2-x86_64-secure-code.fd)" "$(nvram $QVARS)"
fwok 'firmware=efi, nothing named' "$E" "<loader secure='no'/>" "<nvram>$VARS</nvram>"
fwok "a loader of the owner's, outside /usr" '' "$(loader /mnt/nvme/fw/code.fd)" "$(nvram /mnt/nvme/fw/vars.fd)"
fwok 'BIOS by its file' '' "<loader type='rom'>/usr/share/qemu/bios-256k.bin</loader>"
fwok 'the qboot of the image' '' "<loader type='rom'>/usr/share/qemu/qboot.rom</loader>"
fwbad "a rom that is another distribution's UEFI" '' "<loader type='rom'>/usr/share/ovmf/OVMF.fd</loader>"
biosbad() { # NAME ATTR [LINE]: a BIOS guest, refused with its own cure, never UEFI's
	nm=$1 at=$2; shift 2
	uefi "$at" "$@"
	check "$nm -> rc 1, empty stdout" fail_run
	check "$nm: its own cure" grep -q "delete the <loader> line, and firmware='bios' if <os> has it" "$W/err"
	check "$nm: no word of UEFI" not grep -q 'efi\|nvram' "$W/err"
}
biosbad 'a BIOS by the file of another distribution' '' "<loader type='rom'>/usr/share/seabios/bios-256k.bin</loader>"
check '  the line named' grep -qF "<loader type='rom'>/usr/share/seabios/bios-256k.bin" "$W/err"
biosbad 'the same, no type' '' '<loader>/usr/share/seabios/bios.bin</loader>'
biosbad 'firmware=bios, for which libvirt finds no file' " firmware='bios'"
check '  the line named' grep -qF "<os firmware='bios'>" "$W/err"
biosbad 'firmware=bios with a file of the image' " firmware='bios'" "<loader type='rom'>/usr/share/qemu/bios-256k.bin</loader>"
edit 'one-line VGA video' "/<video>/,/<\/video>/d; s|^    <disk type='file' device='disk'>|    <video><model type='vga'/></video>\n&|"
check 'one-line VGA video, a virtio interface after it: passes' ok_run
check '...both kept' eq "$(grep -c "^    <video><model type='vga'/></video>\$\|^      <model type='virtio'/>\$" "$W/out")" 2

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
rewritten() { # NAME LINE... -- LINE...: a SPICE console passes as the lines after --
	nm=$1; shift
	n=$(printf '%s\n' "$@" | grep -n -x -e -- | sed 's/:.*//')
	printf '%s\n' "$@" | sed "1,${n}d" > "$W/want.gfx"
	printf '%s\n' "$@" | sed "$n,\$d" > "$W/in.gfx"
	gfx "$(cat "$W/in.gfx")"
	check "$nm -> passes" ok_run
	sed -n '/<graphics/,/<audio/p' "$W/out" | grep -v '<audio' > "$W/got.gfx"
	check "$nm -> VNC" eq "$(cat "$W/got.gfx")" "$(cat "$W/want.gfx")"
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
accepted 'vnc listen=127.0.0.1' "    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1'/>"
accepted "child <listen type='address'> without an address" "    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='address'/>" "    </graphics>"
accepted "child <listen type='socket'>" "    <graphics type='vnc' socket='/run/libvirt/qemu/vnc.sock'>" "      <listen type='socket' socket='/run/libvirt/qemu/vnc.sock'/>" "    </graphics>"
accepted "child <listen type='none'>" "    <graphics type='vnc'>" "      <listen type='none'/>" "    </graphics>"
accepted 'one-line graphics with a loopback <listen>' \
	"    <graphics type='vnc' port='-1' autoport='yes'><listen type='address' address='127.0.0.1'/></graphics>"
accepted 'listen = 127.0.0.1 (blanks around =)' "    <graphics type='vnc' port='-1' autoport='yes' listen = '127.0.0.1'/>"
accepted "child <listen type = 'address' address = '127.0.0.1'>" "    <graphics type='vnc' port='-1' autoport='yes'>" \
	"      <listen type = 'address' address = '127.0.0.1'/>" "    </graphics>"
# SPICE, which the image's QEMU does not have, listening where VNC may: VNC in its place, with the same listen
rewritten 'spice without a listen' "    <graphics type='spice' autoport='yes'/>" -- "    <graphics type='vnc' port='-1' autoport='yes'/>"
rewritten 'spice alone' "    <graphics type='spice'/>" -- "    <graphics type='vnc' port='-1' autoport='yes'/>"
rewritten 'spice listen=127.0.0.1 with a child' "    <graphics type='spice' autoport='yes' listen='127.0.0.1'>" \
	"      <listen type='address' address='127.0.0.1'/>" "    </graphics>" -- \
	"    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1'>" "      <listen type='address' address='127.0.0.1'/>" "    </graphics>"
rewritten "spice child <listen type='none'>" "    <graphics type='spice'>" "      <listen type='none'/>" "    </graphics>" -- \
	"    <graphics type='vnc' port='-1' autoport='yes'>" "      <listen type='none'/>" "    </graphics>"
rewritten 'spice with its ports and its own elements' \
	"    <graphics type='spice' port='5930' tlsPort='5931' autoport='no' listen='localhost' keymap='es' defaultMode='secure'>" \
	"      <listen type='address' address='localhost'/>" "      <channel name='main' mode='secure'/>" "      <image compression='off'/>" \
	"      <jpeg compression='never'/>" "      <zlib compression='never'/>" "      <playback compression='on'/>" "      <streaming mode='off'/>" \
	"      <clipboard copypaste='no'/>" "      <mouse mode='client'/>" "      <filetransfer enable='no'/>" "      <gl enable='no'/>" "    </graphics>" -- \
	"    <graphics type='vnc' port='-1' autoport='yes' listen='127.0.0.1' keymap='es'>" "      <listen type='address' address='127.0.0.1'/>" "    </graphics>"
gfx "    <graphics type='spice' autoport='yes'><listen type='address' address='127.0.0.1'/></graphics>"
check 'a one-line spice with its child -> rc 1' fail_run
check '...the message names VNC' grep -q "<graphics type='vnc' listen='127.0.0.1'/>" "$W/err"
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
