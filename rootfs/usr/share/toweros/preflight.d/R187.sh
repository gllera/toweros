# shellcheck shell=sh
# usr/share/toweros/preflight.d/R187.sh: a preflight check (R194; usr/libexec/toweros/preflight runs it). QEMU and
# swtpm run as qemu, never as root (R187), so a guest's paths must be qemu's to reach: R187 item 2's rule, for each
# definition in $PF_ROOT/etc/libvirt/qemu/*.xml, the guest its <name>:
# - one that turns DAC relabelling off gets none of libvirt's chowns: a <seclabel> of model dac, or naming no model,
#   with relabel='no' or type='none' is "FAIL R187: <guest>: its definition turns relabelling off (…): remove it, so
#   that libvirt gives qemu its paths". A label of another model (none, the no-op driver's an old dumpxml carries;
#   selinux) is not judged, whatever its attributes: DAC's labels are model dac's.
# - each path it names: an absolute file=, path=, dev= or dir= attribute, an <nvram>'s, the files under a disk's image
#   (its backing chain, below), and its vTPM's state dir, /var/lib/libvirt/swtpm/<uuid>/tpm2, when there is one. Every
#   dir above a path must let qemu search it, each said once per guest, a parent first, by the bits that apply to qemu
#   (ls -ldnL): a dir qemu owns, its owner's x ("FAIL R187: <guest>: <dir> blocks qemu, its owner (<mode> <owner>
#   <group>): chmod u+x <dir>"); else one of group kvm, its group's x ("…, in its group (…): chmod g+x <dir>"); else
#   others' x or t ("… blocks qemu (…): chmod o+x <dir> (or give it to qemu with u+x, or to group kvm with g+x; an ACL
#   is not read)"): BusyBox's ls shows no ACL, so a dir qemu reaches by an ACL alone, or by another group of its, is a
#   FAIL, and the line says how to pass.
#   qemu is uid 36 and kvm gid 34, the new base's own: its build refuses a base whose etc/passwd and etc/group say
#   otherwise (build/image.sh), while the running host's records are the old base's. A path whose parent exists is
#   checked, made yet or not (a serial log, an nvram file before the first start); one absent with its parent (a zvol
#   of an encrypted dataset not unlocked) cannot be: "WARN R187: <guest>: <path> is absent (a locked dataset?): not
#   checked", never a FAIL, so that no update waits for a passphrase.
# A backing chain is read by qemu-img as root, so never from what a guest wrote: a raw image is all its guest's, which
# can put another format's header there, naming any path, FIFO or network address. An image is asked for its backing
# file only as the format its definition gives (the disk's <driver>, a <backingStore>'s or <mirror>'s <format>), and
# only when the definition does not say itself what is under it; that file, in turn, only as the format the header above
# it names. No format, or one but qcow2, qcow and qed (raw has no header, vmdk's names files qemu-img opens): not asked.
# One layer a call, qemu-img info -U -f FORMAT, which opens that file alone, and a regular one only. A backing name that
# is no path (nbd:…) ends the chain; a json:… one, which may hold a path that libvirt opens, is said: "WARN R187:
# <guest>: <image>: its backing file is json:…: not followed, the dirs above it are not checked". A call not ended in
# PF_PROBE_SECS is stopped: "WARN R187: <guest>: <image>: qemu-img did not end in N s: the files under it are not
# checked". No qemu-img on the host: no chain is read.
# What libvirt never labels must be qemu's to use too (a 9p share's own dir, which qemu must search, read and maybe
# write; a <rom file=…>; a <qemu:commandline> argument): the owner's choice, not judged here, only the dirs above it.
# Reads only; every host path under $PF_ROOT. Test hooks: PF_QEMU_UID (36), PF_QEMU_GID (34), PF_PROBE_SECS (30: a disk
# that spins up first takes some 15).
qu=${PF_QEMU_UID:-36}
qg=${PF_QEMU_GID:-34}
lim=${PF_PROBE_SECS:-30}

# layers XML: "FORMAT IMAGE" for each image file of a <disk> whose format the definition XML gives, but not what is
# under it. One record a tag; n is the depth of the elements that hold an image
layers() {
	awk -v RS='<' -v q="'" '
	function at(k,  s) { # attribute k of the tag, "" when it has none
		s = $0
		return sub("^[^>]*[[:space:]]" k "=" q, "", s) ? substr(s, 1, index(s, q) - 1) : ""
	}
	{
		t = match($0, /^\/?[A-Za-z]+/) ? substr($0, 1, RLENGTH) : ""
		if (t == "backingStore") own[n] = 1 # the definition says what is under the image it is in
		if (t ~ /^(disk|backingStore|mirror|dataStore)$/ && $0 !~ /\/>[[:space:]]*$/) {
			n++
			fmt[n] = img[n] = own[n] = ""
		} else if (t ~ /^\/(disk|backingStore|mirror|dataStore)$/) {
			if (fmt[n] != "" && img[n] != "" && !own[n]) print fmt[n], img[n]
			n--
		} else if (n && (t == "driver" || t == "format")) fmt[n] = at("type")
		else if (n && t == "source" && at("file") != "") img[n] = at("file")
	}' "$1"
}
# chain FORMAT IMAGE: the path of each file under IMAGE, a line each; "t FILE" for one whose qemu-img was stopped, "j
# FILE: TEXT" for one whose backing file has a json: name. 200 layers at most, so that a loop ends
chain() {
	k=$1 f=$2 n=0
	while [ "$n" -lt 200 ] && [ -f "$PF_ROOT$f" ]; do
		case $k in qcow2 | qcow | qed) ;; *) return ;; esac
		o=$(timeout -s KILL "$lim" qemu-img info -U -f "$k" "$PF_ROOT$f" < /dev/null 2> /dev/null)
		[ $? -ne 137 ] || { echo "t $f"; return; }
		j=$(printf '%s\n' "$o" | sed -n 's/^backing file: json:/json:/p')
		[ -z "$j" ] || { echo "j $f: its backing file is $j"; return; }
		k=$(printf '%s\n' "$o" | sed -n 's/^backing file format: //p')
		# "backing file: NAME", and " (actual path: PATH)" after a relative NAME
		f=$(printf '%s\n' "$o" | sed -n -e 's/^backing file: \(\/.*\)/\1/p' \
			-e 's/^backing file: .* (actual path: \(\/.*\))$/\1/p')
		f=${f#"$PF_ROOT"}
		[ -n "$f" ] || return
		echo "$f"
		n=$((n + 1))
	done
}

for x in "$PF_ROOT"/etc/libvirt/qemu/*.xml; do
	[ -f "$x" ] || continue
	g=$(sed -n 's|.*<name>\(.*\)</name>.*|\1|p' "$x" | head -n 1)
	[ -n "$g" ] || { g=${x##*/}; g=${g%.xml}; }
	# each <seclabel …> opening tag: of model dac or none named, relabel='no' or type='none' turns relabelling off
	off=$(grep -o '<seclabel[^>]*>' "$x" | while IFS= read -r l; do
		case $l in *" model='"*) case $l in *" model='dac'"*) ;; *) continue ;; esac ;; esac
		case $l in *" relabel='no'"* | *" type='none'"*) echo off && break ;; esac
	done)
	[ -z "$off" ] ||
		echo "FAIL R187: $g: its definition turns relabelling off (a dac or model-less <seclabel> with relabel='no' or" \
			"type='none'): remove it, so that libvirt gives qemu its paths"
	u=$(sed -n 's|.*<uuid>\(.*\)</uuid>.*|\1|p' "$x" | head -n 1)
	# the paths, as R187 item 2's command reads them, but a dir= value as itself: the dirs above it are judged; then the
	# files under its images
	{
		sed -n -E -e "s/.*[[:space:]](file|path|dev|dir)='(\/[^']*)'.*/\2/p" -e 's/.*<nvram[^>]*>(\/[^<]*)<.*/\1/p' "$x"
		[ -z "$u" ] || [ ! -d "$PF_ROOT/var/lib/libvirt/swtpm/$u/tpm2" ] || echo "/var/lib/libvirt/swtpm/$u/tpm2"
		layers "$x" | while IFS= read -r l; do chain "${l%% *}" "${l#* }"; done
	} | sort -u | while IFS= read -r p; do
		# "d DIR" for each dir above a path that can be checked, "w PATH" for one that cannot; sorted, a parent first
		case $p in [jt]' '*) echo "$p" && continue ;; esac
		if [ -e "$PF_ROOT$p" ] || [ -e "$PF_ROOT${p%/*}" ]; then
			d=${p%/*}
			while [ -n "$d" ]; do
				echo "d $d"
				d=${d%/*}
			done
		else
			echo "w $p"
		fi
	done | sort -u | while IFS= read -r l; do
		p=$PF_ROOT${l#? }
		case $l in
		w*) echo "WARN R187: $g: $p is absent (a locked dataset?): not checked" ;;
		j*) echo "WARN R187: $g: $p: not followed, the dirs above it are not checked" ;;
		t*) echo "WARN R187: $g: $p: qemu-img did not end in $lim s: the files under it are not checked" ;;
		*)
			# shellcheck disable=SC2046 # ls's words: mode, links, uid, gid, …
			set -- $(ls -ldnL "$p" 2> /dev/null) x x x x
			if [ "$3" = "$qu" ]; then
				case $1 in ???[xs]*) continue ;; esac
				how=", its owner" fix="chmod u+x $p"
			elif [ "$4" = "$qg" ]; then
				case $1 in ??????[xs]*) continue ;; esac
				how=", in its group" fix="chmod g+x $p"
			else
				case $1 in ?????????[xt]*) continue ;; esac
				how='' fix="chmod o+x $p (or give it to qemu with u+x, or to group kvm with g+x; an ACL is not read)"
			fi
			m=$(ls -ldL "$p" 2> /dev/null)
			echo "FAIL R187: $g: $p blocks qemu$how ($(printf '%s\n' "$m" | awk '{ print $1, $3, $4 }')): $fix"
			;;
		esac
	done
done
exit 0
