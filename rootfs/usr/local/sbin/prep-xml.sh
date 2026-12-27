#!/bin/sh
# prep-xml.sh IN.xml > OUT.xml — design §3.13.
# Rewrites one `virsh dumpxml` output (one element per line), a definition written for another host, for towerOS: the
# emulator path (any), QXL and virtio video -> VGA (the <address> line under <video> is kept), and VNC on 127.0.0.1
# without a websocket. The image's QEMU has no SPICE, so a SPICE console becomes a VNC one with the same listen (its
# ports and SPICE's own elements go), SPICE's channels, USB redirections and smartcards go, and its audio is `none`.
# Every other byte stays.
# What the image's libvirt would then still not define, or QEMU not start, is refused, the line on stderr: other SPICE,
# USB redirection and smartcards; video of another model, with virtio's driver options, or a second one; a second VNC
# console; another distribution's machine type. The rest is not looked at: firmware, disks' paths, networks.
# Consoles stay on loopback (an allow-list, checked on every <graphics> and <listen> tag, each of several on one line,
# whitespace allowed around an attribute's =; the addresses over each such tag's whole line, so that a raw '>' inside
# an attribute's value hides none): a listen address of 0.0.0.0 (VNC) or `localhost` is rewritten to
# 127.0.0.1; what remains is accepted only with no address, with 127.0.0.1, or as <listen type='socket'> / <listen
# type='none'> (a local unix socket, no listener). Any other address (a LAN or IPv6 address, `::`, `::1`), <listen
# type='network'>, a SPICE or other graphics element that listens beyond loopback, or a <graphics>/<listen> tag that
# spans lines is refused: exit 2, the offending line on stderr. A SPICE one is judged as it came, before it becomes VNC.
# busybox sed and grep only. The result is printed only when every validation passes; otherwise stdout stays empty,
# the reason goes to stderr and the exit status is 1 (2 for the console refusal above). Idempotent: prep of prep =
# prep. The output keeps the input's trailing newlines (or their absence) exactly.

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
# left LINES WHY: refused with the first of LINES, none when LINES is empty
left() {
	[ -n "$1" ] || return 0
	el=${1%%"$nl"*}
	die "$in: $2: ${el#"${el%%[![:space:]]*}"}"
}
left "$(printf '%s' "$out" | grep -E "type[[:space:]]*=[[:space:]]*['\"]spice|<(redirdev|smartcard)([[:space:]/>]|$)")" \
	"the image's QEMU has no SPICE, USB redirection or smartcards: remove it (make a console <graphics type='vnc' listen='127.0.0.1'/>, a serial port type='pty')"
n=$(count "<graphics type='vnc'")
[ "$n" -le 1 ] || die "$in: $n VNC consoles (a SPICE one becomes VNC), of which QEMU takes one: remove the others"
# each <video> element's lines, one that is on a single line too
vid=$(printf '%s' "$out" | sed -n -e '/<video[[:space:]>]/{' -e ':v' -e '/<\/video>/!{' -e '$!{' -e N -e bv -e '}' -e '}' -e p -e '}')
left "$(printf '%s' "$vid" | grep -oE '<(model|driver)([[:space:]][^>]*)?(>|$)' |
	grep -Ev "^<model[[:space:]](.*[[:space:]])?type[[:space:]]*=[[:space:]]*['\"](vga|cirrus|vmvga|bochs|ramfb|none)['\"]|^<driver name='qemu'/>")" \
	"video the image's QEMU does not have: make it <video><model type='vga'/></video>"
n=$(printf '%s' "$vid" | grep -cE '<video[[:space:]>]')
[ "$n" -le 1 ] || die "$in: $n <video> devices: the image's QEMU has no model for a second one, remove it"
left "$(printf '%s' "$out" | grep -E "<type [^>]*machine='pc-(q35|i440fx)-[^0-9']")" \
	"another distribution's machine type: write machine='q35', or machine='pc' when it is an i440fx one"

printf '%s' "$out"
