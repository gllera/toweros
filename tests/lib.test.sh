#!/bin/sh
# tests/lib.test.sh: rootfs/usr/lib/toweros/lib.sh (design §3.1, §5.1). Runs under busybox ash:
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh lib
. "$(dirname "$0")/harness.sh"
. "$TW_LIB"

E=$TW_STICK/loader/entries

# ================================================================ tw_log
t tw_log
tw_log early "stick found /dev/sdb1"
check 'kmsg line format' eq "$(cat "$TW_KMSG")" '<4>toweros-early: stick found /dev/sdb1'
tw_log bless several words here
check 'MSG… joined' eq "$(tail -n 1 "$TW_KMSG")" '<4>toweros-bless: several words here'
TW_KMSG=$T/nonexistent/kmsg tw_log x y
check 'an unwritable kmsg does not stop the caller' true

# ================================================================ cmdline
t cmdline
fx_cmdline 'BOOT_IMAGE=x toweros.holdx panic=10 quiet toweros.noimport'
check 'has: exact word' tw_cmdline_has quiet
check 'has: last word' tw_cmdline_has toweros.noimport
check 'has: first word' tw_cmdline_has BOOT_IMAGE=x
check 'has: toweros.holdx does not match toweros.hold' not tw_cmdline_has toweros.hold
check 'has: prefix of a word does not match' not tw_cmdline_has panic
rm -f "$TW_PROC/cmdline"
check 'has: no cmdline file → false' not tw_cmdline_has quiet

# ================================================================ tw_flag
t tw_flag-exact-words
fx_cmdline 'quiet toweros.holdx toweros.noimportx toweros.shellx toweros.shell=1'
for f in hold noimport shell; do check "$f off on near-miss words" not tw_flag $f; done

t tw_flag-cmdline-hold
fx_cmdline 'quiet toweros.hold'
check 'hold' tw_flag hold
check 'noimport not implied by hold' not tw_flag noimport

t tw_flag-cmdline-noimport
fx_cmdline 'toweros.noimport'
check 'noimport' tw_flag noimport
check 'noimport ⇒ hold' tw_flag hold

t tw_flag-run-hold
touch "$TW_RUN/toweros.hold"
check 'run file hold' tw_flag hold
check 'run file hold is not noimport' not tw_flag noimport

t tw_flag-run-noimport
touch "$TW_RUN/toweros.noimport"
check 'run file noimport' tw_flag noimport
check 'run file noimport ⇒ hold' tw_flag hold

t tw_flag-run-shell-ignored
touch "$TW_RUN/toweros.shell"
check '/run/toweros.shell file is ignored' not tw_flag shell

t tw_flag-cmdline-shell
fx_cmdline 'toweros.shell'
check 'shell from cmdline' tw_flag shell
check 'unknown flag name → false' not tw_flag bogus

# ================================================================ no rig mode (R175)
t no-rig-mode
fx_cmdline 'quiet toweros.rig toweros.wd_t=60'
tw_flag rig
check 'rig is no flag: rc 2, as any unknown name, with the word on the cmdline' eq "$?" 2
check 'tw_rig_val is not defined' not command -v tw_rig_val
check 'tw_rig_knob is not defined' not command -v tw_rig_knob
check 'tw_cmdline_val is not defined (its last reader was the knobs)' not command -v tw_cmdline_val

# ================================================================ an entry's options (R174: one rule for every writer)
t opt-refused
# efi_pstore.* (its - spelling too, the kernel's same name): toweros-early alone sets its options (R206)
for w in root=/dev/sda1 softdog.soft_noboot=1 softdog.nowayout=0 console=ttyS0,115200n8 console=tty0 \
	efi_pstore.pstore_disable=0 efi-pstore.pstore_disable=0; do
	check "refused: $w" eq "$(opt_refused "$w"; echo "rc $?")" "a word no entry carries: $w
rc 0"
done
# a word with a " in it: the kernel's parser and kmod's both strip the quotes, so "softdog.soft_noboot=1" is
# softdog.soft_noboot=1 to them (and so is softdog.soft_noboot="1", or a quoted span's last word). Any quote refuses
for w in '"softdog.soft_noboot=1"' 'softdog.soft_noboot="1"' '"efi_pstore.pstore_disable=0"' \
	'efi-pstore.pstore_disable="0"' '"root=/dev/sda1"' '"console=ttyS0"' 'console="ttyS0,115200n8"' \
	'dyndbg="file' 'x"' '"' 'quiet"'; do
	check "refused, a quote: $w" eq "$(opt_refused "$w"; echo "rc $?")" "a word no entry carries: $w
rc 0"
done
# firmware_class.path (the kernel's own spelling with a - too) gives the firmware loader a dir of the layer's: the
# layer's boot-only pattern holds lib/firmware/ alone
for w in firmware_class.path=/usr/lib/firmware firmware-class.path=/x firmware_class.path=; do
	check "refused: $w" eq "$(opt_refused "$w"; echo "rc $?")" "a word no entry carries: $w
rc 0"
done
# a bare -- ends the kernel's parse (parse_args: "Stop at --"), and every word after it, the base's included (entry_opts
# puts them last), goes to init as an argument; module_blacklist= (the kernel's - spelling too) makes the kernel refuse
# a module's load, softdog's or efi_pstore's, and initcall_blacklist= its init function's: each can disarm the watchdog
for w in -- module_blacklist=softdog module-blacklist=efi_pstore module_blacklist= initcall_blacklist=softdog_init \
	initcall-blacklist=x; do
	check "refused: $w" eq "$(opt_refused "$w"; echo "rc $?")" "a word no entry carries: $w
rc 0"
done
# a byte outside printable ASCII (0x21-0x7e) in a word: the kernel's parser splits at a VT, an FF and a raw NBSP (its
# ctype's spaces) and kmod's at a VT, an FF and a CR, where the callers' split (IFS: space, tab, newline) does not, so
# quiet<VT>softdog.soft_noboot=1 is one word to them and two to the kernel and kmod. No cmdline needs such a byte:
# any refuses, joined to a refused word or to a harmless one (VT, FF, a raw NBSP, UTF-8's NBSP, é in UTF-8, a raw
# 0xe9, DEL, 0x01)
for e in '\013' '\014' '\240' '\302\240' '\303\251' '\351' '\177' '\001'; do
	# shellcheck disable=SC2059 # the escape is the format
	b=$(printf "$e")
	for w in "quiet${b}softdog.soft_noboot=1" "quiet${b}firmware_class.path=/x" "quiet${b}panic=10" "panic=10$b"; do
		check "refused, a byte $e in: $(printf '%s' "$w" | tr -c '!-~' '?')" eq "$(opt_refused "$w"; echo "rc $?")" \
			"a word no entry carries: $w
rc 0"
	done
done
# the words of the old rig mode mean nothing now (R175): an entry may carry them
for w in toweros.rig toweros.bless_at=60 toweros.wd_t=20 toweros.backstop_s=180 toweros.guests_maxwait=5 quiet \
	panic=10 intel_iommu=on rootdelay=5 xroot=1 xconsole=1 softdog toweros.hold isolcpus=2-7 pstore.backend=efi \
	firmware_class.x=1 xfirmware_class.path=/x "it's" --- --x x-- xmodule_blacklist=softdog \
	xinitcall_blacklist=softdog_init; do
	check "fine: $w (rc 1, nothing said)" eq "$(opt_refused "$w"; echo "rc $?")" 'rc 1'
done

t entry_opts
mkdir -p "$T/work/b" "$T/work/g"
printf 'quiet panic=10\n' > "$T/work/b/cmdline"
check 'a plain version: its cmdline alone' eq "$(entry_opts "$T/work/b")" 'quiet panic=10'
printf '# towerOS layer manifest\nbase x\ncmdline intel_iommu=on iommu=pt\npath f 0644 0:0 - etc/x\n' > "$T/work/g/layer.manifest"
check 'a generation: the layer words, then the base cmdline' eq "$(entry_opts "$T/work/b" "$T/work/g")" \
	'intel_iommu=on iommu=pt quiet panic=10'
printf '# towerOS layer manifest\nbase x\ncmdline \n' > "$T/work/g/layer.manifest"
check 'an empty cmdline record: the base cmdline alone' eq "$(entry_opts "$T/work/b" "$T/work/g")" 'quiet panic=10'
printf '# towerOS layer manifest\nbase x\n' > "$T/work/g/layer.manifest"
check 'no cmdline record: the base cmdline alone' eq "$(entry_opts "$T/work/b" "$T/work/g")" 'quiet panic=10'
printf 'cmdline a\ncmdline b\n' > "$T/work/g/layer.manifest"
check 'two cmdline records: rc 1, why' eq "$(entry_opts "$T/work/b" "$T/work/g"; echo "rc $?")" \
	"the layer's cmdline record or the base's cmdline is not one line: $T/work/g/layer.manifest, $T/work/b/cmdline
rc 1"
printf 'cmdline a\n' > "$T/work/g/layer.manifest"
printf 'quiet\npanic=10\n' > "$T/work/b/cmdline"
check 'a two-line cmdline: rc 1' eq "$(entry_opts "$T/work/b" "$T/work/g" > /dev/null; echo $?)" 1
check '... plain too, naming the file' eq "$(entry_opts "$T/work/b")" "$T/work/b/cmdline is not one line"
: > "$T/work/b/cmdline"
check 'an empty cmdline: rc 1, why' eq "$(entry_opts "$T/work/b"; echo "rc $?")" "$T/work/b/cmdline is empty
rc 1"
rm -f "$T/work/b/cmdline"
check 'no cmdline: rc 1' eq "$(entry_opts "$T/work/b"; echo "rc $?")" "$T/work/b/cmdline is empty
rc 1"
printf 'quiet panic=10\n' > "$T/work/b/cmdline"
rm -f "$T/work/g/layer.manifest"
check 'no layer manifest: rc 1, why' eq "$(entry_opts "$T/work/b" "$T/work/g"; echo "rc $?")" \
	"no $T/work/g/layer.manifest
rc 1"
printf 'cmdline intel_iommu=on toweros.rig toweros.wd_t=20\n' > "$T/work/g/layer.manifest"
check 'the old rig words: carried as any word (R175: they mean nothing)' eq "$(entry_opts "$T/work/b" "$T/work/g")" \
	'intel_iommu=on toweros.rig toweros.wd_t=20 quiet panic=10'
for w in softdog.nowayout=0 root=/dev/sda1 console=tty0 -- module_blacklist=softdog; do
	printf 'cmdline intel_iommu=on %s\n' "$w" > "$T/work/g/layer.manifest"
	check "$w in the layer words: rc 1, opt_refused's line" eq "$(entry_opts "$T/work/b" "$T/work/g"; echo "rc $?")" \
		"$(opt_refused "$w")
rc 1"
	printf 'cmdline \n' > "$T/work/g/layer.manifest"
	printf 'quiet %s\n' "$w" > "$T/work/b/cmdline"
	check "$w in the base cmdline: rc 1, opt_refused's line" eq "$(entry_opts "$T/work/b" "$T/work/g"; echo "rc $?")" \
		"$(opt_refused "$w")
rc 1"
	check "... plain too" eq "$(entry_opts "$T/work/b"; echo "rc $?")" "$(opt_refused "$w")
rc 1"
	printf 'quiet panic=10\n' > "$T/work/b/cmdline"
done
printf 'cmdline a*\n' > "$T/work/g/layer.manifest"
: > "$T/work/g/ab"
check 'a glob in a word stays a word' eq "$(cd "$T/work/g" && entry_opts "$T/work/b" "$T/work/g")" 'a* quiet panic=10'

# ================================================================ layer_sizes (R3's warnings, the build box's and a host's)
t layer_sizes
check 'within both limits: nothing, rc 0' eq "$(layer_sizes 278000000 30000 7000; echo "rc $?")" 'rc 0'
check 'the RAM root at its limit: nothing' eq "$(layer_sizes 375800000 9639 7000)" ''
check 'the RAM root over it: the base and the layer, uncompressed' eq "$(layer_sizes 375800000 9640 7000; echo "rc $?")" \
	"the RAM root (the base and the layer, uncompressed) is 375809640 B > 0.35 GiB
rc 0"
check 'the layer at its limit: nothing' eq "$(layer_sizes 1000 6000000 5000000)" ''
check 'the layer over it' eq "$(layer_sizes 1000 6000000 5000001)" 'layer.cpio.zst is 5000001 B > 5 MB'
check 'both: the RAM root first' eq "$(layer_sizes 370000000 9000000 6000000 | cut -c1-12 | tr '\n' '|')" 'the RAM root|layer.cpio.z|'

# ================================================================ efivars
V=toweros-20261003.1.conf
t efivar_set-new
check 'efivar_set rc 0' efivar_set LoaderEntryOneShot "$V"
check 'bytes = 07 00 00 00 + UTF-16LE + 00 00' eq "$(hexof "$(efivar_path LoaderEntryOneShot)")" "$(want_bytes "$V")"
check 'no chattr for a new variable' not called_like '^chattr'

t efivar_set-existing
fx_efivar LoaderEntryOneShot toweros-20261001.1.conf
check 'efivar_set over an existing var' efivar_set LoaderEntryOneShot "$V"
check 'chattr -i on the existing file' called "chattr -i $(efivar_path LoaderEntryOneShot)"
check 'new bytes written' eq "$(hexof "$(efivar_path LoaderEntryOneShot)")" "$(want_bytes "$V")"

t efivar_set-refused
for bad_v in 'a/b' 'a b' '' 'x\y' 'a;b' "a'b" 'a%s'; do
	check "refused: [$bad_v]" not efivar_set LoaderEntryOneShot "$bad_v"
done
check 'nothing created' not test -e "$(efivar_path LoaderEntryOneShot)"
fx_efivar LoaderEntryOneShot "$V"
cp "$(efivar_path LoaderEntryOneShot)" "$T/work/before"
check 'refused over an existing var' not efivar_set LoaderEntryOneShot 'a b'
check 'existing var untouched' cmp -s "$T/work/before" "$(efivar_path LoaderEntryOneShot)"
check 'no chattr on refusal' not called_like '^chattr'

t efivar_get
fx_efivar LoaderEntrySelected "$V"
check 'decodes' eq "$(efivar_get LoaderEntrySelected)" "$V"
check 'absent → rc 1' not efivar_get LoaderEntryDefault
efivar_set LoaderEntryOneShot toweros-20261004.2.conf
check 'reads back what efivar_set wrote' eq "$(efivar_get LoaderEntryOneShot)" toweros-20261004.2.conf

t efivar_get_list
fx_efivar_list LoaderEntries toweros-20261003.2.conf toweros-20261003.1.conf auto-reboot-to-firmware-setup
check 'three items, one per line' eq "$(efivar_get_list LoaderEntries)" "toweros-20261003.2.conf
toweros-20261003.1.conf
auto-reboot-to-firmware-setup"
check 'absent → rc 1' not efivar_get_list LoaderEntriesX

t efivar_del
passthru rm
fx_efivar LoaderEntryDefault "$V"
F=$(efivar_path LoaderEntryDefault)
check 'efivar_del rc 0' efivar_del LoaderEntryDefault
check 'gone' not test -e "$F"
check 'chattr -i then rm -f' before "chattr -i $F" "rm -f $F"
check 'never a bare rm' eq "$(ncalls '^rm ')" "$(ncalls '^rm -f ')"
: > "$T/calls"
check 'absent → rc 0' efivar_del LoaderEntryDefault
check 'absent → no chattr' not called_like '^chattr'

# ================================================================ entry_parse
ep() { # ep FILE 'ID|LEFT|DONE'
	entry_parse "$1" || { echo "    entry_parse $1 failed"; return 1; }
	eq "$E_ID|$E_LEFT|$E_DONE" "$2"
}
t entry_parse
check '+3' ep toweros-20261003.1+3.conf 'toweros-20261003.1|3|'
check '+2-1' ep toweros-20261003.1+2-1.conf 'toweros-20261003.1|2|1'
check '+0-3' ep toweros-20261003.1+0-3.conf 'toweros-20261003.1|0|3'
check 'counter-less' ep toweros-20261003.12.conf 'toweros-20261003.12||'
check 'toweros-00000000.0' ep toweros-00000000.0.conf 'toweros-00000000.0||'
check 'a path' ep "$E/toweros-20261003.1+2-1.conf" 'toweros-20261003.1|2|1'
for f in auto-reboot-to-firmware-setup.conf Toweros-20261003.1.conf toweros-20261003.1.conf.tmp \
	toweros-20261003.1+x.conf toweros-2026100.1.conf toweros-20261003.conf toweros-20261003.1+.conf \
	toweros-20261003.1+3-.conf arch.conf toweros-20261003.1; do
	check "rc 1: $f" not entry_parse "$f"
done
entry_parse toweros-20261003.1+2-1.conf
entry_parse bogus.conf
check 'a failed parse clears E_*' eq "$E_ID|$E_LEFT|$E_DONE" '||'

# ================================================================ id_cmp
t id_cmp
check '.10 > .9' eq "$(id_cmp toweros-20261003.10 toweros-20261003.9)" '>'
check '.9 < .10' eq "$(id_cmp toweros-20261003.9 toweros-20261003.10)" '<'
check 'date first' eq "$(id_cmp toweros-20261003.10 toweros-20261004.1)" '<'
check 'date first (>)' eq "$(id_cmp toweros-20261101.1 toweros-20261031.9)" '>'
check 'equal' eq "$(id_cmp toweros-20261003.1 toweros-20261003.1)" '='
check 'leading zero is decimal, not octal' eq "$(id_cmp toweros-20261003.010 toweros-20261003.9)" '>'
check 'leading zero equal' eq "$(id_cmp toweros-20261003.010 toweros-20261003.10)" '='
check 'not an id → rc 2' not id_cmp foo toweros-20261003.1

# ================================================================ stick entries
mkentries() {
	for f in toweros-20261001.1.conf toweros-20261003.1+2-1.conf toweros-20261003.10+3.conf \
		toweros-20261003.9.conf toweros-20261002.1+0-3.conf auto-x.conf toweros-20261003.9+1-2.conf \
		toweros-20261004.1.conf.tmp; do
		fx_entry "$f"
	done
}
t entries_list
mkentries
check 'newest first; ties counter-less first; non-versioned skipped' eq "$(entries_list)" "toweros-20261003.10+3.conf
toweros-20261003.9.conf
toweros-20261003.9+1-2.conf
toweros-20261003.1+2-1.conf
toweros-20261002.1+0-3.conf
toweros-20261001.1.conf"
rm -rf "$E"
check 'no entries dir → rc 1' not entries_list

t entry_files
mkentries
check 'duplicates found' eq "$(entry_files toweros-20261003.9)" "toweros-20261003.9.conf
toweros-20261003.9+1-2.conf"
check 'single' eq "$(entry_files toweros-20261001.1)" toweros-20261001.1.conf
check 'none' eq "$(entry_files toweros-20261009.1)" ''

t newest_blessed
mkentries
check 'newest counter-less' eq "$(newest_blessed)" toweros-20261003.9
check 'except one' eq "$(newest_blessed toweros-20261003.9)" toweros-20261001.1
check 'except with .conf' eq "$(newest_blessed toweros-20261003.9.conf)" toweros-20261001.1
check 'except all' eq "$(newest_blessed toweros-20261003.9 toweros-20261001.1)" ''
check 'except all → rc 0' newest_blessed toweros-20261003.9 toweros-20261001.1
entry_parse toweros-20261003.1+2-1.conf
newest_blessed > /dev/null
check 'caller E_* not clobbered' eq "$E_ID|$E_LEFT|$E_DONE" 'toweros-20261003.1|2|1'

t blessed_older_than
mkentries
check 'below a trial' eq "$(blessed_older_than toweros-20261003.10)" toweros-20261003.9
check 'below a blessed one' eq "$(blessed_older_than toweros-20261003.9)" toweros-20261001.1
check 'nothing below' eq "$(blessed_older_than toweros-20261001.1)" ''

# ================================================================ boot efivars
t countpath_file
fx_efivar LoaderBootCountPath '\loader\entries\toweros-20261003.1+2-1.conf'
check 'basename after the last backslash' eq "$(countpath_file)" toweros-20261003.1+2-1.conf
rm -f "$(efivar_path LoaderBootCountPath)"
check 'absent → rc 1' not countpath_file

t first_entry
fx_efivar_list LoaderEntries toweros-20261003.2.conf toweros-20261003.1.conf auto-reboot-to-firmware-setup
check 'first id minus .conf' eq "$(first_entry)" toweros-20261003.2
rm -f "$(efivar_path LoaderEntries)"
check 'absent → rc 1' not first_entry

t entry_after
fx_efivar_list LoaderEntries toweros-20261003.2.conf toweros-20261003.2.conf auto-reboot-to-firmware-setup \
	toweros-20260901.1.conf toweros-20260801.1.conf
check 'the next towerOS entry: not ID again, not an auto entry' eq "$(entry_after toweros-20261003.2)" toweros-20260901.1
check 'the one below ID' eq "$(entry_after toweros-20260901.1)" toweros-20260801.1
check 'none after the last' eq "$(entry_after toweros-20260801.1; echo "rc $?")" 'rc 0'
check 'ID not listed: none' eq "$(entry_after toweros-20250101.1; echo "rc $?")" 'rc 0'
fx_efivar_list LoaderEntries 'toweros-20261003.2.conf' '* x' toweros-20260901.1.conf
check 'an item with a blank or a glob is one item, and no entry' eq "$(entry_after toweros-20261003.2)" toweros-20260901.1
# sd-boot lists the bad (+0) entries last, newest first (boot §1.2): after ID, a newer id is a bad one, never a fallback
fx_efivar_list LoaderEntries toweros-20260901.1.conf toweros-20261003.2.conf auto-reboot-to-firmware-setup
check 'a newer id after ID (a bad trial): none' eq "$(entry_after toweros-20260901.1; echo "rc $?")" 'rc 0'
fx_efivar_list LoaderEntries toweros-20261003.2.conf toweros-20261004.1.conf toweros-20260901.1.conf
check '...skipped for an older one after it' eq "$(entry_after toweros-20261003.2)" toweros-20260901.1
rm -f "$(efivar_path LoaderEntries)"
check 'no LoaderEntries → rc 1' not entry_after toweros-20261003.2

t tw_new_trial
check 'none: rc 1' eq "$(tw_new_trial; echo "rc $?")" 'rc 1'
fx_efivar_guid TowerOSNewTrial toweros-20261003.2 "$TW_GUID_TW"
check 'the id gen_install marked' eq "$(tw_new_trial)" toweros-20261003.2
fx_efivar_guid TowerOSNewTrial toweros-20261003.2+3 "$TW_GUID_TW"
check 'one that is no id: rc 1' eq "$(tw_new_trial; echo "rc $?")" 'rc 1'
check 'under the towerOS GUID only' test ! -e "$(efivar_path TowerOSNewTrial)"

t tw_early_count
EF=$TW_EFIVARS/TowerOSEarlyFails-$TW_GUID_TW
check 'TW_EARLY_FAILS is 3' eq "$TW_EARLY_FAILS" 3
check 'none yet: 1' eq "$(tw_early_count toweros-20261003.2)" 1
check '...as COUNT.ID under the towerOS GUID' holds "$EF" 1.toweros-20261003.2
check '...not under the loader GUID' test ! -e "$(efivar_path TowerOSEarlyFails)"
check 'then 2' eq "$(tw_early_count toweros-20261003.2)" 2
check 'then 3' eq "$(tw_early_count toweros-20261003.2)" 3
: > "$T/calls"
check 'it stays at TW_EARLY_FAILS' eq "$(tw_early_count toweros-20261003.2)" 3
check '...unwritten when it stays' not called_like '^chattr'
check '...the value kept' holds "$EF" 3.toweros-20261003.2
check 'another id: 1 again' eq "$(tw_early_count toweros-20260901.1)" 1
check '...for that id' holds "$EF" 1.toweros-20260901.1
for v in x.toweros-20260901.1 0.toweros-20260901.1 03.toweros-20260901.1 toweros-20260901.1 -1.toweros-20260901.1 \
	99999999999999999999.toweros-20260901.1; do
	fx_efivar_guid TowerOSEarlyFails "$v" "$TW_GUID_TW"
	check "a value that does not read [$v]: 1" eq "$(tw_early_count toweros-20260901.1)" 1
done
check 'no ID → rc 2, nothing printed' eq "$(tw_early_count ''; echo "rc $?")" 'rc 2'
rm -f "$EF"
check 'an ID efivar_set refuses: still counted' eq "$(tw_early_count 'a b')" 1
check '...the failed write logged' logged 'TowerOSEarlyFails'
check '...nothing written' test ! -e "$EF"

t booted_id
fx_manifest toweros-20261001.1
fx_efivar LoaderEntrySelected toweros-20261003.1.conf
check 'from LoaderEntrySelected' eq "$(booted_id)" toweros-20261003.1
rm -f "$(efivar_path LoaderEntrySelected)"
check 'absent → manifest' eq "$(booted_id)" toweros-20261001.1
fx_efivar LoaderEntrySelected auto-reboot-to-firmware-setup
check 'non-versioned → manifest' eq "$(booted_id)" toweros-20261001.1
fx_efivar LoaderEntrySelected toweros-20261003.1+3.conf
check 'counter in Selected → manifest' eq "$(booted_id)" toweros-20261001.1
rm -f "$TW_ETC/toweros-manifest" "$(efivar_path LoaderEntrySelected)"
check 'neither → rc 1' not booted_id

# ================================================================ manifest_get
t manifest_get
fx_manifest toweros-20261003.1 'TOWEROS_FEATURES=' 'TOWEROS_KVER="6.18.54-0-lts"' "TOWEROS_ALPINE='3.24.2'"
check 'value' eq "$(manifest_get TOWEROS_ID)" toweros-20261003.1
check 'double quotes stripped' eq "$(manifest_get TOWEROS_KVER)" 6.18.54-0-lts
check 'single quotes stripped' eq "$(manifest_get TOWEROS_ALPINE)" 3.24.2
v=$(manifest_get TOWEROS_FEATURES); rc=$?
check 'empty value, rc 0' eq "[$v] rc=$rc" '[] rc=0'
check 'absent key → rc 1' not manifest_get TOWEROS_NOPE
check 'a prefix is not the key' not manifest_get TOWEROS
printf 'TOWEROS_ID=toweros-20261005.3\n# TOWEROS_KVER=bogus\n' > "$T/work/m"
check 'FILE argument' eq "$(manifest_get TOWEROS_ID "$T/work/m")" toweros-20261005.3
check 'body lines are not header lines' not manifest_get TOWEROS_KVER "$T/work/m"
check 'missing file → rc 1' not manifest_get TOWEROS_ID "$T/work/none"

# ================================================================ entry_conf
t entry_conf
cat > "$T/work/golden" << 'EOF'
title towerOS toweros-20261003.1
linux /toweros/toweros-20261003.1/vmlinuz
initrd /toweros/toweros-20261003.1/intel-ucode.img
initrd /toweros/toweros-20261003.1/rootfs.cpio.zst
options quiet panic=10 intel_iommu=on iommu=pt
EOF
entry_conf toweros-20261003.1 'quiet panic=10 intel_iommu=on iommu=pt' > "$T/work/out"
check 'golden' cmp "$T/work/golden" "$T/work/out"

t entry_conf_plain
entry_conf toweros-20261003.1 'a b' > "$T/work/out"
check 'plain: five lines, no gen initrd' eq "$(wc -l < "$T/work/out" | tr -d ' ')$(grep -c /gen/ "$T/work/out")" 50

t entry_conf_gen
cat > "$T/work/golden" << 'EOF'
title towerOS toweros-20261207.2
linux /toweros/toweros-20261003.1/vmlinuz
initrd /toweros/toweros-20261003.1/intel-ucode.img
initrd /toweros/toweros-20261003.1/rootfs.cpio.zst
initrd /gen/toweros-20261207.2/layer.cpio.zst
options quiet toweros.x=1
EOF
entry_conf toweros-20261207.2 'quiet toweros.x=1' toweros-20261003.1 > "$T/work/out"
check 'golden' cmp "$T/work/golden" "$T/work/out"

t gen_base
mkdir -p "$TW_STICK/gen/toweros-20261207.2"
check 'gen-base-none: the id itself' eq "$(gen_base toweros-20261207.2)" toweros-20261207.2
echo toweros-20261003.1 > "$TW_STICK/gen/toweros-20261207.2/base"
check 'gen-base-file: its content' eq "$(gen_base toweros-20261207.2)" toweros-20261003.1
check 'no dir: the id itself' eq "$(gen_base toweros-20261208.1)" toweros-20261208.1
rm -r "$TW_STICK/gen"

t gen_mint
mkentries
check 'gen-mint-candidate: a free newest one is taken' eq "$(gen_mint toweros-20261005.1)" toweros-20261005.1
check 'candidate below the newest entry is not taken' eq "$(TW_TODAY=20261004 gen_mint toweros-20261001.9)" toweros-20261004.1
mkdir -p "$TW_STICK/gen/toweros-20261005.1"
check 'gen-mint-candidate-taken: a gen dir → minted' eq "$(TW_TODAY=20261004 gen_mint toweros-20261005.1)" toweros-20261004.1
rm -r "$TW_STICK/gen"
check 'candidate equal to an entry → minted' eq "$(TW_TODAY=20261003 gen_mint toweros-20261003.9)" toweros-20261003.11
check 'candidate not an id → minted' eq "$(TW_TODAY=20261004 gen_mint junk)" toweros-20261004.1
mkdir -p "$TW_STICK/gen/toweros-20261003.12" "$TW_STICK/gen/toweros-20261003.20.tmp"
check 'gen dirs count, a .tmp one does not' eq "$(TW_TODAY=20261003 gen_mint)" toweros-20261003.13
rm -r "$TW_STICK/gen" "$E"
check 'empty stick' eq "$(TW_TODAY=20261208 gen_mint)" toweros-20261208.1
mkdir -p "$E"
fx_entry toweros-20261207.3.conf
check 'gen-mint-clock-behind' eq "$(TW_TODAY=20260101 gen_mint)" toweros-20261207.4
check 'gen-mint-new-day' eq "$(TW_TODAY=20261208 gen_mint)" toweros-20261208.1

# ================================================================ no-smoke-ok
t no-smoke-ok
check 'smoke_ok is not defined (R175)' not command -v smoke_ok

# ================================================================ release_ok (a dev build is never shippable)
t release_ok
S=$TW_HDDSRC/toweros-20261003.1
mkdir -p "$S"
printf 'TOWEROS_ID=toweros-20261003.1\nTOWEROS_PROFILE=release\n' > "$S/manifest"
check 'release' release_ok "$S"
printf 'TOWEROS_ID=toweros-20261003.1\n' > "$S/manifest"
check 'no TOWEROS_PROFILE (a build from before profiles) is a release' release_ok "$S"
rm -f "$S/manifest"
check 'no manifest: not refused here (the file-set checks refuse it)' release_ok "$S"
printf 'TOWEROS_ID=toweros-20261003.1\nTOWEROS_PROFILE=dev\n' > "$S/manifest"
check 'dev' not release_ok "$S"
printf 'TOWEROS_ID=toweros-20261003.1\nTOWEROS_PROFILE="dev"\n' > "$S/manifest"
check 'quoted dev' not release_ok "$S"
printf 'TOWEROS_ID=toweros-20261003.1\nTOWEROS_PROFILE=fast\n' > "$S/manifest"
check 'any other profile' not release_ok "$S"

# ================================================================ stick_find
PU=8A6E2C5B-1F0D-4E7A-9B3C-0123456789AB pu=8a6e2c5b-1f0d-4e7a-9b3c-0123456789ab
t stick_find-one
fx_efivar LoaderDevicePartUUID "$PU"
echo /dev/sdb1 > "$T/stub/blkid.out"
check 'one device → rc 0' eval 'stick_find > /dev/null'
check 'prints it' eq "$(stick_find)" /dev/sdb1
check 'upper-case efivar lower-cased in -t' called "blkid -c /dev/null -t PARTUUID=$pu -o device"

t stick_find-none
fx_efivar LoaderDevicePartUUID "$PU"
echo 2 > "$T/stub/blkid.rc"
stick_find > "$T/work/out"; rc=$?
check 'none → rc 1' eq "$rc" 1
check 'none → prints nothing' not test -s "$T/work/out"

t stick_find-two
fx_efivar LoaderDevicePartUUID "$PU"
printf '/dev/sdb1\n/dev/sdc1\n' > "$T/stub/blkid.out"
stick_find > /dev/null; rc=$?
check 'two → rc 2' eq "$rc" 2

t stick_find-label
echo /dev/sdb1 > "$T/stub/blkid.out"
check 'no LoaderDevicePartUUID → rc 0' eval 'stick_find > /dev/null'
check 'LABEL=TOWEROS' called "blkid -c /dev/null -t LABEL=TOWEROS -o device"
check 'no PARTUUID lookup' not called_like 'PARTUUID'

# ================================================================ stick_rw / stick_ro / stick_sync
t stick-mount-sync
stub sync
stick_rw; stick_sync; stick_ro
check 'rw' called "mount -o remount,rw $TW_STICK"
check 'sync -f stick' called "sync -f $TW_STICK"
check 'ro' called "mount -o remount,ro $TW_STICK"
check 'never a bare sync' eq "$(ncalls '^sync')" "$(ncalls "^sync -f ")"

# ================================================================ stick_ordered / stick_mv / stick_gone_ro
stickmnt() { mkdir -p "$TW_PROC/self" && echo "/dev/sdb1 $TW_STICK vfat $1,nosuid 0 0" > "$TW_PROC/self/mounts"; }
t stick_gone_ro
check 'no mounts: no' not stick_gone_ro
stickmnt rw
check 'rw: no' not stick_gone_ro
stickmnt ro
check 'ro: yes' stick_gone_ro
echo "/dev/sdc1 $TW_STICK-2 vfat ro 0 0" > "$TW_PROC/self/mounts"
check 'another mount ro: no' not stick_gone_ro

t stick_ordered
# CMD runs with the stick mounted sync, the kernel's own order of a name and its clusters; then async again
stickmnt rw
stub cmd 'exit "$2"'
check 'rc 0' stick_ordered cmd a 0
check 'sync, CMD, async' eq "$(cat "$T/calls")" "mount -o remount,rw,sync $TW_STICK
cmd a 0
mount -o remount,rw,async $TW_STICK"
: > "$T/calls"
stick_ordered cmd b 7
check "CMD's rc" eq $? 7
check '...async again all the same' eq "$(tail -n 1 "$T/calls")" "mount -o remount,rw,async $TW_STICK"
stub mount 'case $* in *,sync*) exit 1 ;; esac'
: > "$T/calls"
check 'no sync mount: rc 1' not stick_ordered cmd c 0
check '...CMD not run' not called_like '^cmd'
t stick_ordered-signal
# a signal amid CMD waits for the end: the stick never stays mounted sync
stickmnt rw
stub cmd 'kill -TERM $PPID; echo on >> "$T/calls"'
check 'rc 0' stick_ordered cmd
check 'CMD went on, then async' in_order '^cmd' '^on$' "^mount -o remount,rw,async $TW_STICK\$"
t stick_ordered-gone-ro
# a FAT error amid CMD: the kernel sets the stick read-only, whatever CMD's rc. It is never made writable again, and
# nothing more is written
stickmnt rw
stub cmd 'sed -i "s/ rw,/ ro,/" "$TW_PROC/self/mounts"'
check 'rc 1' not stick_ordered cmd a
check 'never rw again' not called_like 'async'
: > "$T/calls"
check 'the next one: rc 1' not stick_ordered cmd b
check '...nothing run, nothing remounted' eq "$(cat "$T/calls")" ''

t stick_mv
# FILE's old clusters are freed at its last close: held open until the rename is synced, so that a cut never leaves FILE
# on free clusters. The stubs log what the shell holds on fd 8 as they run
stickmnt rw
held='echo "held $(readlink "/proc/$PPID/fd/8")" >> "$T/calls"'
stub mv "PATH=\$REALPATH mv \"\$@\"; $held"
stub sync "$held"
echo old > "$TW_STICK/f"
echo new > "$TW_STICK/f.tmp"
check 'rc 0' stick_mv "$TW_STICK/f.tmp" "$TW_STICK/f"
check 'the new bytes' eq "$(cat "$TW_STICK/f")" new
check 'the old FILE held over the rename and its sync, then freed, then synced' eq "$(cat "$T/calls")" \
	"mv -f $TW_STICK/f.tmp $TW_STICK/f
held $TW_STICK/f (deleted)
sync -f $TW_STICK
held $TW_STICK/f (deleted)
sync -f $TW_STICK
held "
check 'the caller holds nothing' not test -e "/proc/$$/fd/8"
echo x > "$TW_STICK/n.tmp"
check 'a new FILE: rc 0' stick_mv "$TW_STICK/n.tmp" "$TW_STICK/n"
check '...written' eq "$(cat "$TW_STICK/n")" x
echo x > "$TW_STICK/n.tmp"
stub mv 'exit 1'
check 'the rename fails: rc 1' not stick_mv "$TW_STICK/n.tmp" "$TW_STICK/n"
stub mv 'PATH=$REALPATH mv "$@"; sed -i "s/ rw,/ ro,/" "$TW_PROC/self/mounts"'
check 'the stick gone read-only: rc 1' not stick_mv "$TW_STICK/n.tmp" "$TW_STICK/n"

# ================================================================ entry_rename
mvstub() { # logs, flags any mv onto an existing name, then really moves
	stub mv 'eval "last=\${$#}"; [ -e "$last" ] && echo "MV-ONTO-EXISTING $last" >> "$T/calls"
PATH="$REALPATH" exec mv "$@"'
}
t entry_rename-plain
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
check 'rc 0' entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'plain mv' called "mv $E/toweros-20261003.1+2-1.conf $E/toweros-20261003.1.conf"
check 'renamed' eq "$(ls "$E")" toweros-20261003.1.conf
check 'content kept' eq "$(cat "$E/toweros-20261003.1.conf")" trial
check 'no repair (no rm, no sync)' not called_like '^\(rm\|sync\) '

t entry_rename-target-exists
# the repair renames FILE itself, once every other name is gone: no copy (a copy cut short of the removals would be a
# second name with FILE's very bytes, which the next run could not tell from a twin)
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1.conf 'stale'
check 'rc 0' entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'one file left' eq "$(ls "$E")" toweros-20261003.1.conf
check 'it has FILE content' eq "$(cat "$E/toweros-20261003.1.conf")" trial
check 'never mv onto an existing name' not called_like '^MV-ONTO-EXISTING'
check 'stale target removed' called "rm -f $E/toweros-20261003.1.conf"
check 'FILE never removed' not called "rm -f $E/toweros-20261003.1+2-1.conf"
check 'the removal in the kernel'"'"'s own order (stick_ordered)' in_order "^mount -o remount,rw,sync $TW_STICK\$" \
	"^rm -f $E/toweros-20261003.1.conf\$" "^mount -o remount,rw,async $TW_STICK\$" '^mv '
check 'the removals synced before the rename' in_order "^rm -f $E/toweros-20261003.1.conf\$" "^sync -f $TW_STICK\$" \
	"^mv $E/toweros-20261003.1+2-1.conf $E/toweros-20261003.1.conf\$"
check 'no .tmp' not called_like 'conf\.tmp'
check 'two syncs' eq "$(ncalls "^sync -f $TW_STICK\$")" 2
check 'last call is the second sync' eq "$(tail -n 1 "$T/calls")" "sync -f $TW_STICK"
check 'repair logged' logged 'toweros-.*repair'

t entry_rename-duplicates
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1+3.conf 'twin'
fx_entry toweros-20261001.1.conf 'other'
check 'rc 0' entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'dupes gone, other id kept' eq "$(ls "$E" | sort)" "toweros-20261001.1.conf
toweros-20261003.1.conf"
check 'content from FILE' eq "$(cat "$E/toweros-20261003.1.conf")" trial
check 'twin removed with rm -f' called "rm -f $E/toweros-20261003.1+3.conf"
check 'two syncs' eq "$(ncalls "^sync -f $TW_STICK\$")" 2
check 'never mv onto an existing name' not called_like '^MV-ONTO-EXISTING'

t entry_rename-file-as-a-path
# FILE given as a path, spelled otherwise than the entries dir's names: never removed (the rename is all it has)
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1+3.conf 'twin'
check 'rc 0' entry_rename "$TW_STICK/loader/../loader/entries/toweros-20261003.1+2-1.conf" toweros-20261003.1.conf
check 'one file left, FILE content' eq "$(ls "$E"; cat "$E/toweros-20261003.1.conf")" 'toweros-20261003.1.conf
trial'

t entry_rename-no-copy-at-any-cut
# at every point the repair could be cut (each sync, the rename's eve), no two names hold the same non-empty bytes:
# nothing a later run must refuse as a possible twin
eqpairs="(cd '$E' && for a in *; do for b in *; do [ \"\$a\" != \"\$b\" ] && [ -s \"\$a\" ] && cmp -s \"\$a\" \"\$b\" && echo \"EQUAL \$a \$b\" >> \"\$T/work/eq\"; done; done)"
stub sync "$eqpairs; :"
stub mv "$eqpairs; PATH=\"\$REALPATH\" exec mv \"\$@\""
passthru rm
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1+3.conf 'twin'
fx_entry toweros-20261003.1.conf 'stale'
fx_entry toweros-20261003.1.conf.tmp 'cut copy'
check 'rc 0' entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'never two names with the same bytes' not test -s "$T/work/eq"
check 'one file left, FILE content' eq "$(ls "$E"; cat "$E/toweros-20261003.1.conf")" 'toweros-20261003.1.conf
trial'

t entry_rename-missing
mvstub; stub sync
check 'missing FILE → rc 1' not entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'nothing moved' not called_like '^mv'

t entry_rename-same-name
# FILE is NEWNAME already (mark_bad of a trial at +0-D) and the id's only entry file: nothing to rename, nothing said
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+0-3.conf 'trial'
fx_entry toweros-20261001.1.conf 'other'
check 'rc 0' entry_rename toweros-20261003.1+0-3.conf toweros-20261003.1+0-3.conf
check 'nothing moved, removed or synced' not called_like '^\(mv\|rm\|sync\) '
check 'both files kept' eq "$(ls "$E" | sort)" "toweros-20261001.1.conf
toweros-20261003.1+0-3.conf"
check 'no repair said' not logged 'repaired'
: > "$T/calls"
check 'FILE as a path, the same file' entry_rename "$E/toweros-20261003.1+0-3.conf" toweros-20261003.1+0-3.conf
check '...nothing done' not called_like '^\(mv\|rm\|sync\) '
fx_entry toweros-20261003.1+3.conf 'other bytes'
check 'another file of the id: rc 0' entry_rename toweros-20261003.1+0-3.conf toweros-20261003.1+0-3.conf
check '...which the repair removes, as before' eq "$(ls "$E" | sort)" "toweros-20261001.1.conf
toweros-20261003.1+0-3.conf"
check '...and says' logged 'repaired duplicate entries'

# A cut vfat rename can leave two names on one cluster chain [E30]: names with the very same bytes may be such twins,
# and removing (or truncating) either frees the clusters the other still uses. The repair refuses then, nothing changed
# (lib.sh's twin_said: fsck.vfat -r on the pulled stick); names with other bytes are files of their own, repaired.
# twinsnap: the entries dir, names and bytes
twinsnap() { (cd "$E" && for f in *; do echo "$f $(cksum < "$f")"; done); }
# Each twin is said as entry_twins says it (TMP the name to empty, KEPT the other): a .tmp emptied, else the name a
# rename made last kept, the counter-less one, else the one with fewer tries left; FILE may be either
for tw in 'a duplicate:+3:+3:+2-1' 'NEWNAME::+2-1:' 'NEWNAME.tmp:.conf.tmp:.conf.tmp:+2-1'; do
	t "entry_rename-twin-refused[${tw%%:*}]"
	x=${tw#*:} tn=toweros-20261003.1${x%%:*}
	x=${x#*:} te=toweros-20261003.1${x%%:*}
	tk=toweros-20261003.1${x#*:}
	case $tn in *.tmp) ;; *) tn=${tn%.conf}.conf ;; esac
	case $te in *.tmp) ;; *) te=${te%.conf}.conf ;; esac
	tk=${tk%.conf}.conf
	mvstub; passthru rm; stub sync
	fx_entry toweros-20261003.1+2-1.conf 'trial'
	fx_entry toweros-20261003.1.conf 'stale'                 # NEWNAME exists: the repair path
	fx_entry "$tn" 'trial'                                    # the twin: FILE's very bytes
	twinsnap > "$T/work/twins.before"
	check 'rc 3' eq "$(entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf; echo $?)" 3
	check 'nothing removed, renamed or written' eq "$(twinsnap)" "$(cat "$T/work/twins.before")"
	check 'no rm, mv or sync' not called_like '^\(rm\|mv\|sync\) '
	check 'logged: the twin, the name to empty and the name kept' \
		logged "entry_rename: refused, nothing renamed: loader/entries/$te holds the very bytes of loader/entries/$tk,"
	check '...said once (NEWNAME is one of the id'"'"'s entry files: never compared twice)' \
		eq "$(grep -o 'holds the very bytes' "$TW_KMSG" | grep -c .)" 1
	check '...the way out: fsck.vfat -r truncating the name to empty, a KEPT emptied put back, then TMP removed' \
		logged "On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering loader/entries/$te whenever it asks which to truncate (never loader/entries/$tk) and Delete to an orphaned long name; if loader/entries/$tk is then empty or gone (an fsck\.vfat -a truncates either name), copy loader/entries/$te onto it; then remove loader/entries/$te by hand if it is still there: once no clusters are shared it is empty or a copy of its own, which bytes alone cannot tell from a twin, so the stick is refused until it is gone\$"
done
t entry_rename-twins-each-a-line
# three names of one id with the very bytes, long names: each pair its own record, whole: /dev/kmsg takes at most 1024
# bytes a write, and drops a longer record whole (tw_log's printf is one write)
mvstub; passthru rm; stub sync
fx_entry toweros-20261231.999+2-1.conf 'trial'
fx_entry toweros-20261231.999+3.conf 'trial'
fx_entry toweros-20261231.999.conf.tmp 'trial'
check 'rc 3' eq "$(entry_rename toweros-20261231.999+2-1.conf toweros-20261231.999.conf; echo $?)" 3
check 'each pair a record of its own' eq "$(grep -c '^<4>toweros-lib: entry_rename: refused, nothing renamed: loader/entries/[^ ]* holds the very bytes of ' "$TW_KMSG")" 3
check 'every record at most 1024 bytes, newline included' whole
# A rename to a counted name (mark_bad's +0-D, the countdown's) keeps the id unblessed: a counter-less twin of a counted
# name is then the one to empty, never kept (it would boot as blessed a trial that was not), and the counted one is
# renamed to its +0 name or removed. Every other pair keeps twin_order's order (above: bless's rename, NEWNAME
# counter-less)
for tw in 'mark_bad:+1-2:+0-2:+1-2:+0-2' 'countdown:+2-1:+1-2:+2-1:+0-1' 'a +0 trial:+0-3:+0-4:+0-3:+0-3'; do
	t "entry_rename-twin-unblessed[${tw%%:*}]"
	x=${tw#*:} tf=toweros-20261003.1${x%%:*}.conf
	x=${x#*:} tn=toweros-20261003.1${x%%:*}.conf
	x=${x#*:} tk=toweros-20261003.1${x%%:*}.conf
	tz=toweros-20261003.1${x#*:}.conf
	mvstub; passthru rm; stub sync
	fx_entry "$tf" 'trial'
	fx_entry toweros-20261003.1.conf 'trial'                 # a cut bless of an earlier boot: the counter-less twin
	twinsnap > "$T/work/twins.before"
	check 'rc 3' eq "$(entry_rename "$tf" "$tn"; echo $?)" 3
	check 'nothing removed, renamed or written' eq "$(twinsnap)" "$(cat "$T/work/twins.before")"
	check 'the counter-less name is the one to empty, never kept' \
		logged "entry_rename: refused, nothing renamed: loader/entries/toweros-20261003\.1\.conf holds the very bytes of loader/entries/$tk, maybe a cut rename's second name for its clusters \[E30\], and the trial of its id was not blessed: never keep loader/entries/toweros-20261003\.1\.conf, which would boot it as blessed\. "
	case $tk in
	"$tz") w="remove loader/entries/$tk too or leave it" ;;
	*) w="remove loader/entries/$tk too or rename it loader/entries/$tz" ;;
	esac
	check '...the way out: fsck.vfat -r emptying it, then it removed by hand, the survivor renamed +0 or removed' \
		logged "On the pulled stick, run fsck\.vfat -r until fsck\.vfat -n names neither of the two, answering loader/entries/toweros-20261003\.1\.conf whenever it asks which to truncate; then remove loader/entries/toweros-20261003\.1\.conf by hand, whatever fsck left in it, and $w (a +0 name: sd-boot boots it only when no other entry can)\. "
	check '...and what the next install does' \
		logged "\. The next install, once no twin is left, prunes toweros-20261003\.1 and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept\$"
	check '...said once' eq "$(grep -c 'holds the very bytes' "$TW_KMSG")" 1
done
t entry_rename-twin-unblessed-counted-pair
# two counted names (a cut countdown of an earlier boot), a rename to a counted name: twin_order's order, the one with
# fewer tries left kept
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+3.conf 'trial'
fx_entry toweros-20261003.1+2-1.conf 'trial'
check 'rc 3' eq "$(entry_rename toweros-20261003.1+3.conf toweros-20261003.1+2-1.conf; echo $?)" 3
check 'the kept-name rule' logged "entry_rename: refused, nothing renamed: loader/entries/toweros-20261003\.1+3\.conf holds the very bytes of loader/entries/toweros-20261003\.1+2-1\.conf, maybe a cut rename's second name for its clusters \[E30\]\. On the pulled stick"
t entry_rename-twin-unread
# a comparison that cannot read (cmp's rc 2: an I/O error) fails closed: a twin, refused, said so
mvstub; passthru rm; stub sync
stub cmp 'exit 2'
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1+3.conf 'other'
twinsnap > "$T/work/twins.before"
check 'rc 3' eq "$(entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf; echo $?)" 3
check 'nothing removed, renamed or written' eq "$(twinsnap)" "$(cat "$T/work/twins.before")"
check 'said: the read failed, so a twin' logged "entry_rename: refused, nothing renamed: loader/entries/toweros-20261003\.1+3\.conf could not be compared with loader/entries/toweros-20261003\.1+2-1\.conf (a read failed): counted as a twin, maybe a cut rename's second name for its clusters \[E30\] or a failing stick\. On the pulled stick, run fsck\.vfat -r"
t entry_rename-twin-check-fails
# the twin check cut short before it says a pair (a fork that failed in its loop; here _twin_pairs itself fails): no
# twin is ruled out, so nothing is removed or renamed, rc 2, both names kept
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
fx_entry toweros-20261003.1+3.conf 'trial'
twinsnap > "$T/work/twins.before"
# shellcheck disable=SC2317 # entry_rename calls it
check 'rc 2' eq "$(_twin_pairs() { return 2; }
	entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
	echo $?)" 2
check 'nothing removed, renamed or written' eq "$(twinsnap)" "$(cat "$T/work/twins.before")"
check 'no removal, no rename' not called_like '^\(rm\|mv\) '
t entry_rename-twin-records-whole
# the longest records: long ids, a read that failed, the unblessed way out: each at most 1024 bytes, newline included
mvstub; passthru rm; stub sync
fx_entry toweros-20261231.99999+1-22.conf 'trial'
fx_entry toweros-20261231.99999.conf 'trial'
fx_entry toweros-20261231.99999+0-22.conf.tmp 'trial'                # an older image's NEWNAME.tmp: three pairs
TW_TAG=stick-check entry_rename toweros-20261231.99999+1-22.conf toweros-20261231.99999+0-22.conf
stub cmp 'exit 2'
TW_TAG=stick-check entry_rename toweros-20261231.99999+1-22.conf toweros-20261231.99999+0-22.conf
check 'six records' eq "$(grep -c 'refused, nothing renamed: ' "$TW_KMSG")" 6
# shellcheck disable=SC2016 # awk's own $0
check 'every record at most 1024 bytes, newline included' awk 'length($0) > 1023 { print length($0); exit 1 }' "$TW_KMSG"
# entry_rename logs every failure itself (rc 1): FILE missing or not an entry, the rename, a removal, the repair's
# rename
t entry_rename-failures-logged
stub sync
stub mv 'exit 1'
fx_entry toweros-20261003.1+2-1.conf 'trial'
check 'the plain rename fails: rc 1' eq "$(entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf; echo $?)" 1
check '...logged' logged "toweros-lib: entry_rename: cannot rename toweros-20261003\.1+2-1\.conf to toweros-20261003\.1\.conf"
fx_entry toweros-20261003.1.conf 'stale'
check 'the repair'"'"'s rename fails: rc 1' eq "$(entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf; echo $?)" 1
check '...logged' logged "toweros-lib: entry_rename: cannot rename toweros-20261003\.1+2-1\.conf to toweros-20261003\.1\.conf in the repair"
fx_entry toweros-20261003.1.conf 'stale'
stub rm 'exit 1'
check 'a removal fails: rc 1' eq "$(entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf; echo $?)" 1
check '...logged' logged "toweros-lib: entry_rename: cannot remove toweros-20261003\.1\.conf in the repair"
t entry_rename-empty-names-repaired
# empty names have no cluster chain (start cluster 0): equal, but no twins. Repaired
mvstub; passthru rm; stub sync
fx_entry toweros-20261003.1+2-1.conf 'trial'
: > "$E/toweros-20261003.1.conf"
: > "$E/toweros-20261003.1+3.conf"
check 'rc 0' entry_rename toweros-20261003.1+2-1.conf toweros-20261003.1.conf
check 'one file left, FILE content' eq "$(ls "$E"; cat "$E/toweros-20261003.1.conf")" 'toweros-20261003.1.conf
trial'

# ================================================================ dir_twins
t dir_twins
# a *.tmp dir with the whole tree of the dir beside it: _gen_copy's `mv X.tmp X` cut between its two writes
for x in gen/toweros-20261003.1 toweros/toweros-20261001.1 gen/toweros-20261002.1 gen/toweros-20261004.1 gen/toweros-20261005.1; do
	mkdir -p "$TW_STICK/$x/sub"
	echo "$x layer" > "$TW_STICK/$x/layer.cpio.zst"
	echo sums > "$TW_STICK/$x/sub/SHA256SUMS"
done
cp -r "$TW_STICK/gen/toweros-20261003.1" "$TW_STICK/gen/toweros-20261003.1.tmp"       # a twin
cp -r "$TW_STICK/toweros/toweros-20261001.1" "$TW_STICK/toweros/toweros-20261001.1.tmp" # a twin, in toweros/
cp -r "$TW_STICK/gen/toweros-20261002.1" "$TW_STICK/gen/toweros-20261002.1.tmp"
rm "$TW_STICK/gen/toweros-20261002.1.tmp/sub/SHA256SUMS"                               # a copy cut short: a file missing
cp -r "$TW_STICK/gen/toweros-20261004.1" "$TW_STICK/gen/toweros-20261004.1.tmp"
echo 'cut' > "$TW_STICK/gen/toweros-20261004.1.tmp/layer.cpio.zst"                    # ...a file short
mkdir -p "$TW_STICK/gen/toweros-20261007.1.tmp"                                        # no dir beside it
mkdir -p "$TW_STICK/gen/a b.tmp" "$TW_STICK/gen/a b"                                   # not an id
mkdir -p "$TW_STICK/gen/toweros-20261008.1.tmp" "$TW_STICK/gen/toweros-20261008.1"     # two empty dirs: a dir has clusters
check 'the twins: TMP DIR a line, relative to the stick' eq "$(dir_twins)" 'gen/toweros-20261003.1.tmp gen/toweros-20261003.1
gen/toweros-20261008.1.tmp gen/toweros-20261008.1
toweros/toweros-20261001.1.tmp toweros/toweros-20261001.1'
rm -r "$TW_STICK/gen" "$TW_STICK/toweros"
check 'none, no gen/ or toweros/: nothing, rc 0' eq "$(dir_twins; echo "rc $?")" 'rc 0'

t dir_twins-unread
# a comparison that cannot read fails closed: a twin, "TMP DIR unread". busybox diff says a file it cannot open on
# stderr and still exits 0 (measured, 1.37), so a line on stderr counts as well as its rc 2
mkdir -p "$TW_STICK/gen/toweros-20261003.1" "$TW_STICK/gen/toweros-20261003.1.tmp" "$TW_STICK/gen/toweros-20261004.1" \
	"$TW_STICK/gen/toweros-20261004.1.tmp"
# the stub matches its path arguments (dir_twins runs diff -r X P): 20261003's pair a line on stderr and rc 0 (the
# stderr rule alone catches it), 20261004's rc 2
# shellcheck disable=SC2016 # the stub's own $*
stub diff 'case "$*" in *20261003*) : > "$T/work/diff-stderr"; echo "diff: can'"'"'t open '"'"'x'"'"': Permission denied" >&2; exit 0 ;; esac; exit 2'
check 'each, unread' eq "$(dir_twins)" 'gen/toweros-20261003.1.tmp gen/toweros-20261003.1 unread
gen/toweros-20261004.1.tmp gen/toweros-20261004.1 unread'
check '...the stderr case reached (rc 0 from diff)' test -e "$T/work/diff-stderr"

stub diff 'echo "Only in x: y"; exit 1'
check 'trees that differ, read whole: none' eq "$(dir_twins)" ''

# ================================================================ entry_twins
t entry_twins-versioned
# two entry files of one id with the same bytes: a cut rename of bless (+L-D to counter-less), mark_bad (to +0-D) or the
# countdown (to +(L-1)-(D+1)). The name said first is the one to empty: the counter-less one is kept (bless decided),
# else the one with fewer tries left; other bytes, or empty, are no twins
fx_entry toweros-20261003.1.conf 'a'
fx_entry toweros-20261003.1+2-1.conf 'a'                  # a cut bless
fx_entry toweros-20261002.1+2-1.conf 'b'
fx_entry toweros-20261002.1+0-1.conf 'b'                  # a cut mark_bad
fx_entry toweros-20261001.1+2-1.conf 'c'
fx_entry toweros-20261001.1+1-2.conf 'd'                  # other bytes: none
: > "$E/toweros-20260901.1+2-1.conf"
: > "$E/toweros-20260901.1+1-2.conf"                      # empty: none
check 'each twin, the name to empty first' eq "$(entry_twins)" 'toweros-20261003.1+2-1.conf toweros-20261003.1.conf
toweros-20261002.1+2-1.conf toweros-20261002.1+0-1.conf'

t entry_twins
# a *.conf.tmp is the name of a write through .tmp: gen_install's GENID.conf.tmp, entry_rename's NEWNAME.tmp. Its id is
# its name's without .tmp (entry_parse)
fx_entry toweros-20261003.1+3.conf 'trial'
fx_entry toweros-20261003.1.conf.tmp 'trial'              # gen_install's, a twin of the +3 entry
fx_entry toweros-20260801.1.conf 'old'
fx_entry toweros-20260801.1+0-3.conf.tmp 'old'            # entry_rename's, a twin of the id's blessed entry
fx_entry toweros-20261001.1.conf 'blessed'
fx_entry toweros-20261001.1.conf.tmp 'cut copy'           # other bytes: a file of its own
fx_entry toweros-20260901.1.conf.tmp 'blessed'            # no entry of its id: none
fx_entry 'a b.conf.tmp' 'trial'                           # not an entry's name: none
fx_entry toweros-20261003.1+3.conf.x.tmp 'trial'          # not *.conf.tmp: none
: > "$E/toweros-20260701.1.conf"
: > "$E/toweros-20260701.1.conf.tmp"                      # empty, as its entry: no cluster chain to share, none
check 'two twins: TMP ENTRY a line' eq "$(entry_twins)" 'toweros-20260801.1+0-3.conf.tmp toweros-20260801.1.conf
toweros-20261003.1.conf.tmp toweros-20261003.1+3.conf'
rm -f "$E/toweros-20261003.1.conf.tmp" "$E/toweros-20260801.1+0-3.conf.tmp"
check 'none: nothing printed' eq "$(entry_twins)" ''
check '...rc 0' entry_twins
rm -rf "$E"
check 'no entries dir: nothing, rc 0' eq "$(entry_twins; echo "rc $?")" 'rc 0'

t entry_twins-unread
# a comparison that cannot read (cmp's rc 2: an I/O error) fails closed: a twin, "TMP KEPT unread"
fx_entry toweros-20261003.1.conf 'a'
fx_entry toweros-20261003.1+2-1.conf 'b'
fx_entry toweros-20261002.1+3.conf 'c'
fx_entry toweros-20261002.1.conf.tmp 'd'
stub cmp 'exit 2'
check 'each, unread' eq "$(entry_twins)" 'toweros-20261002.1.conf.tmp toweros-20261002.1+3.conf unread
toweros-20261003.1+2-1.conf toweros-20261003.1.conf unread'

t entry_twins-failed-trial
# the id bless marked (tw_failed_trial, the efivar TowerOSFailedTrial: a trial it did not bless): a counter-less entry
# and a counted one of it are said counter-less first (twin_unblessed: the name to empty), read or not, as bless's own
# refusal said them; a .conf.tmp, two counted names and another id's pair as ever
fx_entry toweros-20261003.1.conf 'a'
fx_entry toweros-20261003.1+1-2.conf 'a'                  # a cut bless, then a failed trial: marked
fx_entry toweros-20261002.1.conf 'b'
fx_entry toweros-20261002.1+2-1.conf 'b'                  # another id: the counter-less name kept
fx_entry toweros-20261004.1+0-3.conf 'c'
fx_entry toweros-20261004.1+1-2.conf 'c'                  # two counted names
fx_entry toweros-20261003.1+0-2.conf.tmp 'a'              # a .tmp: the name to empty, as ever
fx_efivar_guid TowerOSFailedTrial toweros-20261003.1 "$TW_GUID_TW"
check 'the marked id: counter-less first' eq "$(entry_twins | grep -v 20261004)" 'toweros-20261003.1+0-2.conf.tmp toweros-20261003.1.conf
toweros-20261003.1+0-2.conf.tmp toweros-20261003.1+1-2.conf
toweros-20261003.1.conf toweros-20261003.1+1-2.conf
toweros-20261002.1+2-1.conf toweros-20261002.1.conf'
fx_efivar_guid TowerOSFailedTrial toweros-20261004.1 "$TW_GUID_TW"
check 'two counted names marked: the one with fewer tries left kept' eq "$(entry_twins | grep 20261004)" \
	'toweros-20261004.1+1-2.conf toweros-20261004.1+0-3.conf'
check '...the counter-less name of an unmarked id kept' eq "$(entry_twins | grep -c '^toweros-20261003.1.conf ')" 0
fx_efivar_guid TowerOSFailedTrial 'not-an-id' "$TW_GUID_TW"
check 'a mark that is no id: none' eq "$(tw_failed_trial; echo "rc $?")" 'rc 1'
fx_efivar_guid TowerOSFailedTrial toweros-20261003.1 "$TW_GUID_TW"
check 'tw_failed_trial: the id' eq "$(tw_failed_trial)" toweros-20261003.1
stub cmp 'exit 2'
check 'unread: counter-less first all the same' eq "$(entry_twins | grep '^toweros-20261003.1.conf ')" \
	'toweros-20261003.1.conf toweros-20261003.1+1-2.conf unread'
t twin_said-unblessed
# a counter-less TMP and a counted KEPT of its id (twin_unblessed's order, and only its): the unblessed way out, KEPT's
# +0 name, and what the next install does; any other pair the kept-name rule's
X=loader/entries/toweros-20261003.1
check 'counter-less first: the trial was not blessed' eq "$(twin_said "$X.conf" "$X+1-2.conf")" \
	"$X.conf holds the very bytes of $X+1-2.conf, maybe a cut rename's second name for its clusters [E30], and the trial of its id was not blessed: never keep $X.conf, which would boot it as blessed. On the pulled stick, run fsck.vfat -r until fsck.vfat -n names neither of the two, answering $X.conf whenever it asks which to truncate; then remove $X.conf by hand, whatever fsck left in it, and remove $X+1-2.conf too or rename it $X+0-2.conf (a +0 name: sd-boot boots it only when no other entry can). The next install, once no twin is left, prunes toweros-20261003.1 and clears bless's pin LoaderEntryDefault and mark TowerOSFailedTrial: never kept"
check 'never booted (+3): its +0-0 name' eq "$(twin_said "$X.conf" "$X+3.conf" | grep -c "or rename it $X+0-0.conf ")" 1
check 'counted first: the kept-name rule' eq "$(twin_said "$X+1-2.conf" "$X.conf" | grep -c 'not blessed')" 0
check 'two ids: the kept-name rule' eq "$(twin_said "$X.conf" loader/entries/toweros-20261002.1+1-2.conf | grep -c 'not blessed')" 0
check 'twin_unblessed: swapped' eq "$(twin_unblessed toweros-20261003.1+1-2.conf toweros-20261003.1.conf)" \
	'toweros-20261003.1.conf toweros-20261003.1+1-2.conf'
check '...a .tmp as it is' eq "$(twin_unblessed toweros-20261003.1.conf.tmp toweros-20261003.1.conf)" \
	'toweros-20261003.1.conf.tmp toweros-20261003.1.conf'
check '...two counted as they are' eq "$(twin_unblessed toweros-20261003.1+1-2.conf toweros-20261003.1+0-3.conf)" \
	'toweros-20261003.1+1-2.conf toweros-20261003.1+0-3.conf'

# ================================================================ wd_drop
t wd_drop-watchdog
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P"; echo watchdog > "$TW_PROC/$P/comm"
check 'rc 0' wd_drop
check 'the daemon is killed' gone "$P"
wait "$P" 2> /dev/null; rc=$?
check 'by SIGKILL' eq "$rc" 137
check 'no sysfs timeout: logged without a number' logged 'softdog panics one timeout from now (reset 10 s later) unless reboot(2) comes first'

# softdog panics one timeout after the last ping (SIGKILL's close is that ping), panic=10 resets 10 s later (R124)
for tt in 360:370 60:70; do
	t "wd_drop-timeout-${tt%:*}"
	"$SLEEP_BIN" 30 &
	P=$!
	echo "$P" > "$TW_RUN/watchdog.pid"
	mkdir -p "$TW_PROC/$P" "$TW_SYS/class/watchdog/watchdog0"; echo watchdog > "$TW_PROC/$P/comm"
	echo "${tt%:*}" > "$TW_SYS/class/watchdog/watchdog0/timeout"
	check 'rc 0' wd_drop
	wait "$P" 2> /dev/null
	check "timeout ${tt%:*} → panic ~${tt%:*} s, reset ~${tt#*:} s" logged "softdog panics ~${tt%:*} s from now (reset ~${tt#*:} s) unless reboot(2) comes first"
done

t wd_drop-wrong-comm
"$SLEEP_BIN" 30 &
P=$!
echo "$P" > "$TW_RUN/watchdog.pid"
mkdir -p "$TW_PROC/$P"; echo sshd > "$TW_PROC/$P/comm"
check 'rc 0' wd_drop
check 'not killed' not gone "$P"
kill -TERM "$P"; wait "$P" 2> /dev/null
check 'logged, no softdog line' not logged 'softdog panics'
check 'something logged' test -s "$TW_KMSG"

t wd_drop-no-pidfile
check 'rc 0' wd_drop
check 'no softdog line' not logged 'softdog panics'

# ================================================================ tw_hard_reboot
t tw_hard_reboot
stub sync
stub setsid '[ "$1" = -c ] && shift; exec "$@"'
stub sleep '[ -e "$TW_PROC/sysrq-trigger" ] && echo SYSRQ-BEFORE-SLEEP >> "$T/calls"; exit 0'
# reboot waits (real time) for the guard's setsid line, so "spawned before reboot" is not a race: the caller
# is blocked in reboot, so a guard spawned after it could not appear in the meantime
# (mount likewise, for the guard-before-remount ruling)
for c in reboot mount; do
	cat > "$T/bin/$c" << EOF
#!/bin/sh
i=0
while ! grep -q '^setsid ' "$T/calls" && [ \$i -lt 30 ]; do "$SLEEP_BIN" 0.1; i=\$((i + 1)); done
echo "$c \$*" >> "$T/calls"
EOF
	chmod +x "$T/bin/$c"
done
hash -r
fx_efivar_guid TowerOSHardReboot stale "$TW_GUID_TW" # a stale record: overwritten (chattr -i first, so the order shows)
tw_hard_reboot "test reason"
check 'guard spawned before reboot -n -f' before_like '^setsid ' '^reboot -n -f$'
check 'guard writes b to sysrq-trigger' wait_for "$TW_PROC/sysrq-trigger"
check 'b' eq "$(cat "$TW_PROC/sysrq-trigger")" b
check 'guard sleeps TW_SYSRQ_GUARD_S first' called 'sleep 30'
check 'b only after the sleep' not called SYSRQ-BEFORE-SLEEP
check 'stick remounted ro' called "mount -o remount,ro $TW_STICK"
check 'guard armed before the remount (ruling)' before_like '^setsid ' '^mount -o remount,ro'
check 'remount before reboot' before_like '^mount -o remount,ro' '^reboot'
check 'no sync' not called_like '^sync'
check 'no reboot without -n' eq "$(ncalls '^reboot')" "$(ncalls '^reboot -n -f$')"
check 'reason logged' logged 'test reason'
# the reason survives the reboot as a towerOS NV efivar (lib's own GUID, never sd-boot's), written after the guard is
# armed and before the remount; tower-state moves it into boots (R129, 2026-10-13)
HR=$TW_EFIVARS/TowerOSHardReboot-$TW_GUID_TW
check 'reason recorded in an efivar of the towerOS GUID' [ -e "$HR" ]
check 'its value is the reason as a token' eq "$(hexof "$HR")" "$(want_bytes test_reason)"
check 'written after the guard was armed' before_like '^setsid ' '^chattr -i .*TowerOSHardReboot'
check 'and before the remount' before_like '^chattr -i .*TowerOSHardReboot' '^mount -o remount,ro'

t tw_hard_reboot-reason-token
stub sync; stub setsid; stub reboot; stub mount; stub sleep
tw_hard_reboot "backstop: trial not blessed after 12 min (toweros-20261003.2+2-1.conf)" > /dev/null 2>&1
check 'blanks and punctuation become _, the charset efivar_set accepts' \
	eq "$(hexof "$HR")" "$(want_bytes backstop__trial_not_blessed_after_12_min__toweros-20261003.2+2-1.conf_)"

t tw_hard_reboot-reason-long
stub sync; stub setsid; stub reboot; stub mount; stub sleep
tw_hard_reboot "$(printf 'x%.0s' $(seq 1 200))" > /dev/null 2>&1
check 'cut to 120 chars' eq "$(efivar_get TowerOSHardReboot "$TW_GUID_TW" | wc -c | tr -d ' ')" 120

# ================================================================ tw_sysrq_guard
# sysrq_setsid: setsid runs its command (in the foreground of the background job tw_sysrq_guard spawns), so that a
# `wait` waits for the guard's end
sysrq_setsid() { stub setsid '[ "$1" = -c ] && shift; exec "$@"'; }
t tw_sysrq_guard
sysrq_setsid
stub sleep '[ -e "$TW_PROC/sysrq-trigger" ] && echo SYSRQ-BEFORE-SLEEP >> "$T/calls"; exit 0'
tw_sysrq_guard
wait
check 'spawned through setsid' called_like '^setsid sh -c .*sysrq'
check 'b written to the trigger' eq "$(cat "$TW_PROC/sysrq-trigger" 2> /dev/null)" b
check '...after TW_SYSRQ_GUARD_S' called 'sleep 30'
check '...never before the sleep' not called SYSRQ-BEFORE-SLEEP

t tw_sysrq_guard-stand-down
sysrq_setsid
: > "$TW_RUN/toweros.noimport"
tw_sysrq_guard "$TW_RUN/toweros.noimport"
wait
check 'FILE there at the end of the sleep: no b' not test -e "$TW_PROC/sysrq-trigger"
check '...after the sleep all the same' called 'sleep 30'
rm -f "$TW_RUN/toweros.noimport"
tw_sysrq_guard "$TW_RUN/toweros.noimport"
wait
check 'FILE absent: b' eq "$(cat "$TW_PROC/sysrq-trigger" 2> /dev/null)" b

t tw_hard_reboot-guard-unconditional
# tw_hard_reboot's guard has no stand-down: a noimport (a stop's) never holds it
sysrq_setsid; stub sync; stub reboot; stub mount
: > "$TW_RUN/toweros.noimport"
tw_hard_reboot "test" > /dev/null 2>&1
wait
check 'b all the same' eq "$(cat "$TW_PROC/sysrq-trigger" 2> /dev/null)" b

# ================================================================ tw_token
t tw_token
check 'the charset efivar_set takes, the rest _' eq "$(tw_token 200 'marked-bad L1 L2: nvme SUSPENDED; a+0-1.conf')" \
	'marked-bad_L1_L2__nvme_SUSPENDED__a+0-1.conf'
check 'TEXT… joined by a blank' eq "$(tw_token 200 a b)" a_b
check 'cut to MAX bytes' eq "$(tw_token 5 abcdefgh)" abcde
check 'a byte outside ASCII is one _ each' eq "$(tw_token 200 "$(printf 'a\303\251b')")" a__b
check 'nothing: unknown' eq "$(tw_token 200 '')" unknown
check 'efivar_set takes what it prints' efivar_set TowerOSBlessVerdict "$(tw_token 200 'x: y/z (w)')" "$TW_GUID_TW"

# ================================================================ tw_try
t tw_try
tw_try sh -c 'echo out; echo first >&2; echo >&2; echo "second	line" >&2; echo "  third  " >&2; exit 3' > "$T/work/out"
check 'its rc' eq $? 3
check 'stdout as it is' eq "$(cat "$T/work/out")" out
check 'TW_ERR: the last two lines of stderr with text, blanks squeezed, joined by " | "' eq "$TW_ERR" \
	'second line | third'
tw_try sh -c 'echo only >&2; exit 1'
check 'one line' eq "$TW_ERR" only
tw_try true
check 'rc 0' eq $? 0
check 'no stderr: empty' eq "$TW_ERR" ''
tw_try sh -c 'printf "a\033[1mb\r\n" >&2; exit 1'
check 'a control byte a blank' eq "$TW_ERR" 'a [1mb'
tw_try sh -c 'i=0; while [ $i -lt 300 ]; do printf x; i=$((i + 1)); done >&2; exit 1'
check 'cut to 200 bytes' eq "${#TW_ERR}" 200
check 'no file left' test ! -e "$TW_RUN/toweros/stderr.$$"
t0=$(date +%s)
tw_try sh -c '"$1" 3 & echo started >&2; exit 1' x "$SLEEP_BIN"
check 'a child that keeps stderr open holds nothing (a file, not a pipe)' [ $(($(date +%s) - t0)) -le 1 ]
check '...its line read' eq "$TW_ERR" started

t tw_try-no-run-dir
rm -rf "$TW_RUN"
: > "$TW_RUN" # a file where the dir goes: no stderr file can be made
tw_try sh -c 'echo ran > "$1"; echo err >&2; exit 4' x "$T/work/ran" 2> /dev/null
rc=$?
check 'the command runs all the same' eq "$(cat "$T/work/ran")" ran
check '...its rc' eq "$rc" 4
check '...TW_ERR empty' eq "$TW_ERR" ''
rm -f "$TW_RUN"; mkdir -p "$TW_RUN"

t efivar-own-guid
check 'efivar_set with the towerOS GUID lands under it' efivar_set TowerOSHardReboot abc "$TW_GUID_TW"
check '...the file' [ -e "$HR" ]
check '...not under the loader GUID' [ ! -e "$(efivar_path TowerOSHardReboot)" ]
check 'efivar_get with the GUID reads it' eq "$(efivar_get TowerOSHardReboot "$TW_GUID_TW")" abc
check 'efivar_get without the GUID does not' not efivar_get TowerOSHardReboot
check 'efivar_del with the GUID removes it' efivar_del TowerOSHardReboot "$TW_GUID_TW"
check '...gone' [ ! -e "$HR" ]

# ================================================================ cold_verify
t cold_verify
D=$T/work/v
mkdir -p "$D"
echo kernel > "$D/vmlinuz"; echo root > "$D/rootfs.cpio.zst"
(cd "$D" && sha256sum vmlinuz rootfs.cpio.zst > SHA256SUMS)
stub sha256sum 'echo "drop=$(cat "$TW_PROC/sys/vm/drop_caches" 2>/dev/null)" >> "$T/calls"
PATH="$REALPATH" exec sha256sum "$@"'
cold_verify "$D" > "$T/work/out"; rc=$?
check 'good dir → rc 0' eq "$rc" 0
check 'quiet' not test -s "$T/work/out"
check 'drop_caches was 1 when sha256sum ran' called 'drop=1'
check 'sha256sum -c SHA256SUMS' called 'sha256sum -c SHA256SUMS'
rm -f "$TW_PROC/sys/vm/drop_caches"; : > "$T/calls"
echo kernel2 > "$D/vmlinuz"
check 'flipped content → rc 1' not cold_verify "$D" 2> /dev/null
check 'drop_caches written again' called 'drop=1'
: > "$D/SHA256SUMS"
check 'empty SHA256SUMS → rc 1 (ruling)' not cold_verify "$D" 2> /dev/null
rm -f "$D/SHA256SUMS"
check 'missing SHA256SUMS → rc 1' not cold_verify "$D" 2> /dev/null
t cold_verify-damaged-line
# a rotten SHA256SUMS line hides its file's rot from GNU sha256sum -c (the image's), which skips a line it cannot parse
# and exits 0 with any other verified; busybox's fails: the stub gives busybox's GNU's reading
D=$T/work/v
mkdir -p "$D"
echo kernel > "$D/vmlinuz"; echo root > "$D/rootfs.cpio.zst"
stub sha256sum 'case $1 in
-c) grep "^[0-9a-f]\{64\} [ *]" "$2" > "$T/work/parsed" && PATH="$REALPATH" exec sha256sum -c "$T/work/parsed" ;;
*) PATH="$REALPATH" exec sha256sum "$@" ;;
esac'
(cd "$D" && sha256sum vmlinuz rootfs.cpio.zst > SHA256SUMS)
check 'the whole file verifies' cold_verify "$D"
cp "$D/SHA256SUMS" "$T/work/good"
echo rot > "$D/rootfs.cpio.zst"
check 'the rot found while its line is whole' not cold_verify "$D" 2> /dev/null
for e in '2s/^./g/' '2s/^.//' '2s/  / /' '2s/^/#/'; do
	sed "$e" "$T/work/good" > "$D/SHA256SUMS"
	check "...and with its line damaged ($e)" not cold_verify "$D" 2> /dev/null
done

# ================================================================ hdd_services
t hdd-services
check 'the services the hdd import starts' eq "$(hdd_services)" 'samba nfs'

# ================================================================ tw_switch_dir, tw_switch_get
t switch-dir
check 'in RAM, under TW_RUN' eq "$(tw_switch_dir)" "$TW_RUN/toweros/switch"
mkdir -p "$TW_RUN/toweros/switch" "$T/work/other"
echo toweros-20261208.1 > "$TW_RUN/toweros/switch/id"
echo toweros-20261005.1 > "$T/work/other/id"
check 'a file of the pending switch' eq "$(tw_switch_get id)" toweros-20261208.1
check '...of another dir' eq "$(tw_switch_get id "$T/work/other")" toweros-20261005.1
out=$(tw_switch_get at)
check 'unreadable: rc 1' eq $? 1
check '...nothing printed' eq "$out" ''

finish
