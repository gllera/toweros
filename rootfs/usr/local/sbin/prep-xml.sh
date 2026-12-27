#!/bin/sh
# prep-xml.sh IN.xml > OUT.xml — design §3.13.
# Rewrites one `virsh dumpxml` output (one element per line), a definition written for another host, for towerOS: the
# emulator path (any), QXL video -> VGA (the <address> line under <video> is kept), and VNC on 127.0.0.1 without a
# websocket. Every other byte stays.
# Consoles stay on loopback (an allow-list, checked on every <graphics> and <listen> tag, each of several on one line,
# whitespace allowed around an attribute's =; the addresses over each such tag's whole line, so that a raw '>' inside
# an attribute's value hides none): a listen address of 0.0.0.0 (VNC) or `localhost` is rewritten to
# 127.0.0.1; what remains is accepted only with no address, with 127.0.0.1, or as <listen type='socket'> / <listen
# type='none'> (a local unix socket, no listener). Any other address (a LAN or IPv6 address, `::`, `::1`), <listen
# type='network'>, a SPICE or other graphics element that listens beyond loopback, or a <graphics>/<listen> tag that
# spans lines is refused: exit 2, the offending line on stderr.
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

out=$(sed -e "s|<emulator>[^<]*</emulator>|<emulator>$EMU</emulator>|" \
	-e "s|^\([[:space:]]*\)<model type='qxl'[^>]*/>|\1<model type='vga' vram='16384' heads='1' primary='yes'/>|" \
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
n=$(count -F "type='qxl'")
[ "$n" -eq 0 ] || die "$in: $n line(s) still carry type='qxl'"
n=$(count -F 'websocket=')
[ "$n" -eq 0 ] || die "$in: $n line(s) still carry websocket="

printf '%s' "$out"
