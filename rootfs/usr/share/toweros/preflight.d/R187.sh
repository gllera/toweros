# shellcheck shell=sh
# usr/share/toweros/preflight.d/R187.sh: a preflight check (R194; usr/libexec/toweros/preflight runs it). QEMU and
# swtpm run as qemu, never as root (R187), so a guest's paths must be qemu's to reach: R187 item 2's rule, for each
# definition in $PF_ROOT/etc/libvirt/qemu/*.xml, the guest its <name>:
# - one that turns DAC relabelling off gets none of libvirt's chowns: a <seclabel> of model dac, or naming no model,
#   with relabel='no' or type='none' is "FAIL R187: <guest>: its definition turns relabelling off (…): remove it, so
#   that libvirt gives qemu its paths". A label of another model (none, the no-op driver's an old dumpxml carries;
#   selinux) is not judged, whatever its attributes: DAC's labels are model dac's.
# - each path it names: an absolute file=, path=, dev= or dir= attribute, an <nvram>'s, the absolute image names of a
#   regular file's backing chain (qemu-img info -U --backing-chain, when the host has qemu-img), and its vTPM's state
#   dir, /var/lib/libvirt/swtpm/<uuid>/tpm2, when there is one. Every dir above a path must let qemu search it, each
#   said once per guest, a parent first, by the bits that apply to qemu (ls -ldnL): a dir qemu owns, its owner's x
#   ("FAIL R187: <guest>: <dir> blocks qemu, its owner (<mode> <owner> <group>): chmod u+x <dir>"); else one of
#   group kvm, its group's x ("…, in its group (…): chmod g+x <dir>"); else others' x or t ("… blocks qemu (…): chmod
#   o+x <dir> (or give it to qemu with u+x, or to group kvm with g+x; an ACL is not read)"): BusyBox's ls shows no ACL,
#   so a dir qemu reaches by an ACL alone, or by another group of its, is a FAIL, and the line says how to pass.
#   qemu is uid 36 and kvm gid 34, the new base's own: its build refuses a base whose etc/passwd and etc/group say
#   otherwise (build/image.sh), while the running host's records are the old base's. A path whose parent exists is
#   checked, made yet or not (a serial log, an nvram file before the first start); one absent with its parent (a zvol
#   of an encrypted dataset not unlocked) cannot be: "WARN R187: <guest>: <path> is absent (a locked dataset?): not
#   checked", never a FAIL, so that no update waits for a passphrase.
# What libvirt never labels must be qemu's to use too (a 9p share's own dir, which qemu must search, read and maybe
# write; a <rom file=…>; a <qemu:commandline> argument): the owner's choice, not judged here, only the dirs above it.
# Reads only; every host path under $PF_ROOT. Test hooks: PF_QEMU_UID (36), PF_QEMU_GID (34).
qu=${PF_QEMU_UID:-36}
qg=${PF_QEMU_GID:-34}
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
	# the paths, as R187 item 2's command reads them, but a dir= value as itself: the dirs above it are judged
	{
		sed -n -E -e "s/.*[[:space:]](file|path|dev|dir)='(\/[^']*)'.*/\2/p" -e 's/.*<nvram[^>]*>(\/[^<]*)<.*/\1/p' "$x"
		[ -z "$u" ] || [ ! -d "$PF_ROOT/var/lib/libvirt/swtpm/$u/tpm2" ] || echo "/var/lib/libvirt/swtpm/$u/tpm2"
	} | while IFS= read -r p; do
		echo "$p"
		if [ -f "$PF_ROOT$p" ] && command -v qemu-img > /dev/null 2>&1; then
			qemu-img info -U --backing-chain "$PF_ROOT$p" < /dev/null 2> /dev/null | sed -n 's/^image: //p' |
				while IFS= read -r b; do
					b=${b#"$PF_ROOT"}
					case $b in /*) echo "$b" ;; esac
				done
		fi
	done | sort -u | while IFS= read -r p; do
		# "d DIR" for each dir above a path that can be checked, "w PATH" for one that cannot; sorted, a parent first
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
