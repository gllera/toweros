# shellcheck shell=sh
# usr/share/toweros/preflight.d/ovmf.sh: a preflight check (R194; usr/libexec/toweros/preflight runs it). The guests'
# UEFI firmware is the ovmf package's: a base with another version gives every UEFI guest new firmware at its next
# start, and a guest whose disk encryption seals its key to the TPM's measurement of the firmware (BitLocker's) then
# asks for its recovery key. One line when the "# pkg ovmf-" line of the running root's manifest
# ($PF_ROOT/etc/toweros-manifest) and the base's ($PF_BASE/etc/toweros-manifest) name two versions: "WARN ovmf: ovmf
# <running> -> <base's>: a guest with a TPM may ask for its BitLocker recovery key". Either without one: nothing. Reads
# only.
ver() { sed -n 's/^# pkg ovmf-\([0-9][^ ]*\) .*/\1/p' "$1" 2> /dev/null | head -n 1; }
o=$(ver "$PF_ROOT/etc/toweros-manifest")
n=$(ver "$PF_BASE/etc/toweros-manifest")
[ -z "$o" ] || [ -z "$n" ] || [ "$o" = "$n" ] ||
	echo "WARN ovmf: ovmf $o -> $n: a guest with a TPM may ask for its BitLocker recovery key"
exit 0
