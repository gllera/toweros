#!/bin/sh
# prep-xml.sh IN.xml > OUT.xml — design §3.13.
# Rewrites one `virsh dumpxml` output (one element per line), a definition written for another host, for towerOS: the
# emulator path (any), QXL and virtio video -> VGA (the <address> line under <video> is kept), and VNC on 127.0.0.1
# without a websocket. The image's QEMU has no SPICE, so a SPICE console becomes a VNC one with the same listen (its
# ports and SPICE's own elements go), SPICE's channels, USB redirections and smartcards go, and its audio is `none`.
# Every other byte stays.
# What the image's libvirt would then still not define, or QEMU not start, is refused, the lines and what to write on
# stderr: other SPICE, RDP, USB redirection and smartcards; video of another model, with virtio's driver options, or a
# second one; a second VNC console; a machine type this host's QEMU does not list (run it on towerOS); UEFI files (a
# <loader>, an <nvram template=>) of another distribution, or its Secure Boot keys: the cure costs the guest its saved
# boot entries, or the keys, so that it is the owner's to choose; another distribution's BIOS file. Disks' paths and
# networks are not looked at.
# Consoles stay on loopback (an allow-list, checked on every <graphics> and <listen> tag, each of several on one line,
# whitespace allowed around an attribute's =; the addresses over each such tag's whole line, so that a raw '>' inside
# an attribute's value hides none): a listen address of 0.0.0.0 (VNC) or `localhost` is rewritten to
# 127.0.0.1; what remains is accepted only with no address, with 127.0.0.1, or as <listen type='socket'> / <listen
# type='none'> (a local unix socket, no listener). Any other address (a LAN or IPv6 address, `::`, `::1`), <listen
# type='network'>, a SPICE or other graphics element that listens beyond loopback, or a <graphics>/<listen> tag that
# spans lines is refused: exit 2, the offending line on stderr. A SPICE one is judged as it came, before it becomes VNC.
# busybox sed and grep only, and QEMU's own list of its machines. The result is printed only when every validation
# passes; otherwise stdout stays empty, the reason goes to stderr and the exit status is 1 (2 for the console refusal
# above). Idempotent: prep of prep = prep. The output keeps the input's trailing newlines (or their absence) exactly.
# Environment, tests only: TW_QEMU (default the emulator path) the QEMU asked for its machine types; when it does not
# answer, a NOTE on stderr says that the type was not checked.

EMU=/usr/bin/qemu-system-x86_64

die() {
	printf 'prep-xml: %s\n' "$*" >&2
	exit 1
}

die2() {
	printf 'prep-xml: %s\n' "$*" >&2
	exit 2
}

[ $# -eq 1 ] || die "usage: prep-xml.sh IN.xml > OUT.xml"
in=$1
[ -f "$in" ] && [ -r "$in" ] || die "$in: not a readable file"

vga="<model type='vga' vram='16384' heads='1' primary='yes'/>"
out=$(sed -e "s|<emulator>[^<]*</emulator>|<emulator>$EMU</emulator>|" \
	-e "s|^\([[:space:]]*\)<model type='qxl'[^>]*/>|\1$vga|" \
	-e "/^[[:space:]]*<video>\$/,/<\/video>/s|^\([[:space:]]*\)<model type='virtio'[^>]*/>|\1$vga|" \
	-e "/<graphics type='vnc'/{s| websocket='[^']*'||;s|listen='0\.0\.0\.0'|listen='127.0.0.1'|}" \
	-e "s|<listen type='address' address='0\.0\.0\.0'/>|<listen type='address' address='127.0.0.1'/>|" \
	-e "/<graphics[ >]/s| listen='localhost'| listen='127.0.0.1'|" \
	-e "/<listen /s| address='localhost'| address='127.0.0.1'|" \
	"$in" && echo x) || die "$in: sed failed"
# The x guards the trailing newlines, which $(…) would strip: virsh dumpxml ends its output with an empty line.
out=${out%x}

# count BRE: the number of lines of $out matching BRE (fixed strings use grep -F)
count() { printf '%s' "$out" | grep -c "$@"; }

n=$(count -F '<emulator>')
[ "$n" -eq 1 ] || die "$in: $n <emulator> lines, want exactly 1"
count -q -x "[[:space:]]*<emulator>$EMU</emulator>" > /dev/null ||
	die "$in: the <emulator> line is not '<emulator>$EMU</emulator>' alone on its line"
# the console allow-list: every <graphics> and <listen> start tag, each on its own (a line may hold several: a
# <listen> inside a one-line <graphics>), whitespace allowed around an attribute's =
gl=$(printf '%s' "$out" | grep -E '<(graphics|listen)([[:space:]/>]|$)')
while IFS= read -r l; do
	[ -n "$l" ] || continue
	el=${l#"${l%%[![:space:]]*}"}
	# the addresses over the whole line: a tag cut at a raw '>' inside an attribute's value (legal XML, which virsh
	# escapes) would hide the attributes after it
	rest=$(printf '%s' "$l" | sed -E "s/[[:space:]](listen|address)[[:space:]]*=[[:space:]]*'127\.0\.0\.1'//g")
	printf '%s' "$rest" | grep -Eq "[[:space:]](listen|address)[[:space:]]*=" &&
		die2 "$in: console listens beyond 127.0.0.1 (the console must stay on loopback): $el"
	# each tag to its '>': one with none on its line spans lines
	tags=$(printf '%s\n' "$l" | grep -oE '<(graphics|listen)([[:space:]/>]|$)[^>]*>?')
	while IFS= read -r tg; do
		[ -n "$tg" ] || continue
		case $tg in *'>') ;; *) die2 "$in: a <graphics> or <listen> tag spans lines, refused: $el" ;; esac
		case $tg in
		'<listen'*) printf '%s' "$tg" | grep -Eq "^<listen[[:space:]]+type[[:space:]]*=[[:space:]]*'(address|socket|none)'" ||
			die2 "$in: <listen> of a type other than address, socket or none (a network may bind beyond loopback): $el" ;;
		esac
	done <<TAGS
$tags
TAGS
done <<EOF
$gl
EOF
n=$(count -F '0.0.0.0')
[ "$n" -eq 0 ] || die "$in: $n line(s) still carry 0.0.0.0"
# /mnt/user/ is a compatibility path (the image links /mnt/user to hdd) that a definition written for another host may
# name: refused, so that what this prints names its disks and ISOs by towerOS's own paths
n=$(count -F '/mnt/user/')
[ "$n" -eq 0 ] || die "$in: $n line(s) name the compatibility path /mnt/user/ (move the file under /mnt/nvme or /mnt/hdd, or eject the ISO: virsh change-media <vm> <dev> --eject --config)"
n=$(count -F 'websocket=')
[ "$n" -eq 0 ] || die "$in: $n line(s) still carry websocket="

# SPICE: its console, listening where the allow-list lets one, becomes VNC when its tag holds only what is known here
# (a password is not: VNC's is 8 characters at most) and stands alone on its line; the elements that need SPICE go
# whole, each only when its tags stand alone on their lines, so that nothing else goes with it
sa="( (port|tlsPort|autoport|defaultMode|listen|keymap|connected)='[^']*')*"
sc="image|jpeg|zlib|playback|streaming|clipboard|mouse|filetransfer|gl|channel"
out=$(printf '%s' "$out" | sed -E \
	-e "/^[[:space:]]*<graphics type='spice'$sa>\$/,/<\/graphics>/{" -e "/^[[:space:]]*<($sc) [^>]*\/>\$/d" -e '}' \
	-e "/^[[:space:]]*<graphics type='spice'$sa\/?>\$/{" -e "s/ (port|tlsPort|autoport|defaultMode)='[^']*'//g" \
	-e "s/type='spice'/type='vnc' port='-1' autoport='yes'/" -e '}' \
	-e "s/^([[:space:]]*<audio [^>]*)type='spice'/\1type='none'/" \
	-e "/^[[:space:]]*<(channel|redirdev|smartcard) ([^>]* )?type='spice(vmc|port)'[^>]*>\$/{" -e '/\/>$/d' -e ':n' \
	-e '/\n[[:space:]]*<\/(channel|redirdev|smartcard)>$/d' -e '/<\/(channel|redirdev|smartcard)>/b' -e '$b' -e N -e bn -e '}' &&
	echo x) || die "$in: sed failed"
out=${out%x}
nl='
'
# left LINES WHY: refused with WHY and LINES, unless LINES is empty
left() {
	[ -z "$1" ] || die "$in: $2:$nl$1"
}
left "$(printf '%s' "$out" | grep -E "type[[:space:]]*=[[:space:]]*['\"](spice|rdp['\"])|<(redirdev|smartcard)([[:space:]/>]|$)")" \
	"the image's QEMU has no SPICE, RDP, USB redirection or smartcards: remove it (make a console <graphics type='vnc' listen='127.0.0.1'/>, a serial port type='pty')"
n=$(count "<graphics type='vnc'")
[ "$n" -le 1 ] || die "$in: $n VNC consoles (a SPICE one becomes VNC), of which QEMU takes one: remove the others"
# each <video> element's lines, one that is on a single line too
vid=$(printf '%s' "$out" | sed -n -e '/<video[[:space:]>]/{' -e ':v' -e '/<\/video>/!{' -e '$!{' -e N -e bv -e '}' -e '}' -e p -e '}')
left "$(printf '%s' "$vid" | grep -oE '<(model|driver)([[:space:]][^>]*)?(>|$)' |
	grep -Ev "^<model[[:space:]](.*[[:space:]])?type[[:space:]]*=[[:space:]]*['\"](vga|cirrus|vmvga|bochs|ramfb|none)['\"]|^<driver name='qemu'/>")" \
	"video the image's QEMU does not have: make it <video><model type='vga'/></video>"
n=$(printf '%s' "$vid" | grep -cE '<video[[:space:]>]')
[ "$n" -le 1 ] || die "$in: $n <video> devices: the image's QEMU has no model for a second one, remove it"
case $vid in *ramfb*'<address '*) die "$in: ramfb video takes no address: delete the <address> line of <video>" ;; esac
m=$(printf '%s' "$out" | sed -n "s/.*<type [^>]*machine='\([^']*\)'.*/\1/p")
ms=$("${TW_QEMU:-$EMU}" -machine help 2> /dev/null)
if [ -n "$m" ] && [ -z "$ms" ]; then
	echo "prep-xml: NOTE: no QEMU at $EMU to ask: machine type '$m' is not checked (run this on the host)" >&2
elif [ -n "$m" ]; then
	case "$nl$ms" in *"$nl$m "*) ;; *)
		die "$in: this host's QEMU has no machine type '$m': write machine='q35' (machine='pc' for an i440fx one), or the nearest that $EMU -machine help lists" ;;
	esac
fi
# firmware: with <os firmware=> libvirt takes only a file its own list has, QEMU's for UEFI; without, any the image
# has or the owner's own, outside /usr
own='/usr/share/qemu/edk2-(x86_64-code|x86_64-secure-code|i386-vars)\.fd'
fw=$(printf '%s' "$out" | grep -oE "<loader[^>]*>[^<]+|<nvram[^>]* template='[^']*'")
osfw=
if ! printf '%s' "$out" | grep -qE '<os[[:space:]][^>]*firmware='; then
	own="$own|/usr/share/OVMF/OVMF(_CODE|_VARS)?\.fd|/usr/share/qemu/(bios[^/]*\.bin|qboot\.rom)"
	fw=$(printf '%s' "$fw" | grep -E "(>|template=')/usr/")
	osfw=", write <os firmware='efi'>"
fi
fw=$(printf '%s' "$fw" | grep -Ev "(>|template=')($own)'?\$")
# a BIOS guest's: SeaBIOS keeps nothing, so its cure costs nothing, and UEFI would not boot its disk
left "$(printf '%s' "$out" | grep -oE "<os[[:space:]][^>]*firmware=['\"]bios['\"][^>]*>"
	printf '%s' "$fw" | grep '^<loader' | grep -Eiv 'pflash|ovmf|edk2|\.fd$')" \
	"BIOS firmware that is not in this image: delete the <loader> line, and firmware='bios' if <os> has it, and QEMU starts the guest on its own BIOS"
cure=
[ -z "$fw" ] || cure="delete the <loader> and <nvram> elements (a <varstore> too)$osfw, and libvirt picks the image's own; the guest loses its saved boot entries: if it does not start by itself, pick its loader once in the firmware's setup"
keys=$(printf '%s' "$out" | grep -oE '<feature[[:space:]][^>]*>' | grep enrolled-keys | grep "enabled=['\"]yes")
[ -z "$keys" ] || cure="$cure${cure:+; }delete the $keys line: the image has no firmware with Secure Boot keys enrolled, and Secure Boot lets everything start until you enroll keys in the firmware's setup"
[ -z "$cure" ] || left "$fw${fw:+$nl}$keys" "UEFI firmware that is not in this image: $cure"

printf '%s' "$out"
