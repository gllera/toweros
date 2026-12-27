#!/bin/sh
# tests/mkstick.test.sh: build/mkstick.sh, the stick image writer (design §2.8). Runs in toweros-builder
# (BT mkstick): needs sfdisk, mkfs.vfat and mtools; no loop device, no privileges.
. "$(dirname "$0")/harness.sh"

MK=$ROOT/build/mkstick.sh
require "run it in toweros-builder: BT mkstick" sfdisk mkfs.vfat mcopy mdir truncate
export MTOOLS_SKIP_CHECK=1
A=toweros-20261003.1 B=toweros-20261002.4
FIXED_LABEL=6B3A2D51-0000-4000-8000-000000000001 FIXED_PART=6B3A2D51-0000-4000-8000-000000000002

# mkver DIR ID [CMDLINE]: a version dir as image.sh writes it, plus the NOT-MIRRORED marker of a pre-R175 build (mkstick never copies it)
mkver() {
	mkdir -p "$1"
	head -c 70000 /dev/urandom > "$1/vmlinuz"
	head -c 30000 /dev/urandom > "$1/intel-ucode.img"
	head -c 90000 /dev/urandom > "$1/rootfs.cpio.zst"
	head -c 50000 /dev/urandom > "$1/modloop.squashfs"
	printf 'TOWEROS_ID=%s\n# pkg x\n' "$2" > "$1/manifest"
	printf '%s\n' "${3:-isolcpus=2-7 intel_iommu=on panic=10}" > "$1/cmdline"
	(cd "$1" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
	: > "$1/NOT-MIRRORED"
}
setup() {
	V=$T/work/v
	mkver "$V/$A" "$A"
	mkver "$V/$B" "$B" "panic=10 oops=panic"
	head -c 111104 /dev/urandom > "$T/work/efi"
	IMG=$T/work/stick.img
}
mk() { sh "$MK" "$@" > "$T/out" 2>&1; echo $? > "$T/rc"; }
rc() { cat "$T/rc"; }
I() { printf '%s@@1048576' "$IMG"; }
mt() { mtype -i "$(I)" "::$1"; }
mget() { rm -f "$T/work/got"; mcopy -n -i "$(I)" "::$1" "$T/work/got" 2> /dev/null; }
mls() { mdir -b -i "$(I)" "::$1" 2> /dev/null | sed 's|^::||; s|^/||; s|/$||' | sort; }
entry_ok() { # entry_ok FILE DIR OPTIONS: the entry equals lib.sh's entry_conf
	(. "$TW_LIB" && entry_conf "$2" "$3") > "$T/work/want"
	mget "/loader/entries/$1" && cmp -s "$T/work/got" "$T/work/want"
}

t basic
setup
mk -o "$IMG" --efi "$T/work/efi" "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "image is 2 GiB by default" [ "$(wc -c < "$IMG")" = 2147483648 ]
sfdisk -d "$IMG" > "$T/work/sf" 2> /dev/null
check "GPT" grep -q '^label: gpt$' "$T/work/sf"
check "the fixed label-id" grep -q "^label-id: $FIXED_LABEL\$" "$T/work/sf"
check "exactly one partition" [ "$(grep -c '^/' "$T/work/sf")" = 1 ]
check "type uefi (ESP)" grep -q 'type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B' "$T/work/sf"
check "name TOWEROS" grep -q 'name="TOWEROS"' "$T/work/sf"
check "the fixed partition uuid" grep -q "uuid=$FIXED_PART" "$T/work/sf"
check "starts at sector 2048" grep -q 'start= *2048,' "$T/work/sf"
check "FAT label TOWEROS" sh -c "mlabel -s -i '$(I)' :: | grep -q TOWEROS"
mget /EFI/BOOT/BOOTX64.EFI
check "BOOTX64.EFI = --efi" cmp -s "$T/work/got" "$T/work/efi"
check "loader.conf = timeout 3 + reboot-on-error yes, no default" [ "$(mt /loader/loader.conf)" = "$(printf 'timeout 3\nreboot-on-error yes')" ]
check "toweros-bootx64.sha256 = the efi's sha256" [ "$(mt /loader/toweros-bootx64.sha256)" = "$(sha256sum < "$T/work/efi" | cut -d' ' -f1)" ]
check "one counter-less entry <id>.conf" [ "$(mls /loader/entries | tr '\n' ' ')" = "loader/entries/$A.conf " ]
check "entry = entry_conf with the dir's cmdline" entry_ok "$A.conf" "$A" "isolcpus=2-7 intel_iommu=on panic=10"
check "version dir = the SHA256SUMS files + SHA256SUMS (never NOT-MIRRORED)" [ "$(mls "/toweros/$A" | sed 's|.*/||' | tr '\n' ' ')" = "SHA256SUMS cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz " ]
mget "/toweros/$A/rootfs.cpio.zst"
check "artifact bytes copied" cmp -s "$T/work/got" "$V/$A/rootfs.cpio.zst"
check "no loader/random-seed" not mget /loader/random-seed
check "no seed/ without --seed" [ -z "$(mls /seed)" ]
check "top level is EFI loader toweros" [ "$(mdir -b -i "$(I)" :: | sed 's|^::/||; s|/$||' | sort | tr '\n' ' ')" = "EFI loader toweros " ]

t deterministic
setup
SOURCE_DATE_EPOCH=1790000000 mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A"
h1=$(sha256sum < "$IMG")
PATH=$REALPATH sleep 1 # (sleep is the uptime stub) let the wall clock move
SOURCE_DATE_EPOCH=1790000000 mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "two runs with the same SOURCE_DATE_EPOCH give identical bytes" [ "$(sha256sum < "$IMG")" = "$h1" ]
check "-s sets the size" [ "$(wc -c < "$IMG")" = 67108864 ]

t part-uuid
setup
U=0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9
mk -o "$IMG" --efi "$T/work/efi" -s 64M --part-uuid "$U" "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "--part-uuid sets the partition uuid" sh -c "sfdisk -d '$IMG' 2>/dev/null | grep -q 'uuid=$U'"
check "the label-id stays fixed" sh -c "sfdisk -d '$IMG' 2>/dev/null | grep -q '^label-id: $FIXED_LABEL\$'"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --part-uuid 0f1e2d3c-4b5a-4978-8695-a4b3c2d1e0f9 "$V/$A"
check "a lower-case uuid is accepted" [ "$(rc)" = 0 ]
mk -o "$IMG" --efi "$T/work/efi" -s 64M --part-uuid not-a-uuid "$V/$A"
check "a malformed uuid is refused" not [ "$(rc)" = 0 ]

t trial-entry
setup
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A=$A+3" "$V/$B"
check "rc 0" [ "$(rc)" = 0 ]
check "=ENTRY names the entry file" [ "$(mls /loader/entries | tr '\n' ' ')" = "loader/entries/$B.conf loader/entries/$A+3.conf " ]
check "the +3 entry points at the counter-less dir" entry_ok "$A+3.conf" "$A" "isolcpus=2-7 intel_iommu=on panic=10"
check "each entry carries its own dir's cmdline" entry_ok "$B.conf" "$B" "panic=10 oops=panic"
check "both version dirs" [ "$(mls /toweros | tr '\n' ' ')" = "toweros/$B toweros/$A " ]

t relabel
setup
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A=$A+3" "$V/$A=toweros-00000000.0"
check "rc 0" [ "$(rc)" = 0 ]
check "relabel copies the dir under the new name" [ "$(mls /toweros | tr '\n' ' ')" = "toweros/toweros-00000000.0 toweros/$A " ]
mget /toweros/toweros-00000000.0/manifest
check "the relabelled dir holds the same bytes" cmp -s "$T/work/got" "$V/$A/manifest"
check "the relabelled entry points at the relabelled dir" entry_ok toweros-00000000.0.conf toweros-00000000.0 "isolcpus=2-7 intel_iommu=on panic=10"
check "the trial entry carries the dir's cmdline alone" entry_ok "$A+3.conf" "$A" "isolcpus=2-7 intel_iommu=on panic=10"

t seed
setup
# the seed's files, in the environment as provision.sh hands them over (its SEED_FILES: the one list)
SEED_FILES="ssh_host_rsa_key ssh_host_rsa_key.pub ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub root.hash"
export SEED_FILES
mkseed() {
	rm -rf "$T/work/seed"
	mkdir -p "$T/work/seed"
	for k in rsa ecdsa ed25519; do
		printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\n%s\n' "$k" > "$T/work/seed/ssh_host_${k}_key"
		echo "ssh-$k AAAA" > "$T/work/seed/ssh_host_${k}_key.pub"
	done
	echo '$6$salt$hash' > "$T/work/seed/root.hash"
}
mkseed
mk -o "$IMG" --efi "$T/work/efi" -s 64M --seed "$T/work/seed" "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "--seed lands in seed/" [ "$(mls /seed | sed 's|.*/||' | tr '\n' ' ')" = "root.hash ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub ssh_host_rsa_key ssh_host_rsa_key.pub " ]
mget /seed/ssh_host_ed25519_key
check "seed bytes equal" cmp -s "$T/work/got" "$T/work/seed/ssh_host_ed25519_key"
check "seed contents are never printed" not grep -q 'BEGIN OPENSSH' "$T/out"
# anything else in the seed dir stays off the stick: an old key, an editor's backup, a note
echo old > "$T/work/seed/ssh_host_ed25519_key.old"
echo '$6$old$hash' > "$T/work/seed/root.hash~"
echo note > "$T/work/seed/.notes"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --seed "$T/work/seed" "$V/$A"
check "a seed dir with other files: rc 0" [ "$(rc)" = 0 ]
check "seed/ holds exactly SEED_FILES" [ "$(mls /seed | sed 's|.*/||' | tr '\n' ' ')" = "root.hash ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub ssh_host_rsa_key ssh_host_rsa_key.pub " ]
mkseed
rm "$T/work/seed/ssh_host_ecdsa_key.pub" "$IMG"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --seed "$T/work/seed" "$V/$A"
check "a seed lacking one of SEED_FILES is refused" [ "$(rc)" = 1 ]
check "the message names it" grep -q 'ssh_host_ecdsa_key.pub' "$T/out"
check "no image" not [ -e "$IMG" ]
mkseed
(unset SEED_FILES; sh "$MK" -o "$IMG" --efi "$T/work/efi" -s 64M --seed "$T/work/seed" "$V/$A") > "$T/out" 2>&1
check "--seed without SEED_FILES: rc 2 (the list is the caller's)" [ "$?" = 2 ]
check "the message names SEED_FILES" grep -q 'SEED_FILES' "$T/out"
check "nothing written" not [ -e "$IMG" ]
SEED_FILES='root.hash ../etc/passwd' mk -o "$IMG" --efi "$T/work/efi" -s 64M --seed "$T/work/seed" "$V/$A"
check "a SEED_FILES name with a slash: rc 2" [ "$(rc)" = 2 ]
unset SEED_FILES

t bad-sums
setup
sed -i "1s/^[0-9a-f]*/$(printf '%064d' 0)/" "$V/$A/SHA256SUMS"
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A"
check "a wrong SHA256SUMS line fails the read-back" not [ "$(rc)" = 0 ]
check "no image is left" not [ -e "$IMG" ]

t bad-entry
setup
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A=auto-reboot"
check "an entry name that is not a versioned id is refused" not [ "$(rc)" = 0 ]
check "no image is left" not [ -e "$IMG" ]

t duplicate-dir
setup
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A" "$V/$A=$A+3"
check "two entries for one dir name are refused" not [ "$(rc)" = 0 ]

t missing-file
setup
rm "$V/$A/modloop.squashfs"
mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A"
check "a file named by SHA256SUMS but missing is refused" not [ "$(rc)" = 0 ]
check "no image is left" not [ -e "$IMG" ]

# ---------------------------------------------------------------- site/ and generations (host config)
G=toweros-20261005.2
# mkgen DIR BASE [LAYERCMD]: a gen dir as layer-build leaves it (base holds exactly "<id>\n")
mkgen() {
	mkdir -p "$1"
	head -c 40000 /dev/urandom > "$1/layer.cpio.zst"
	printf 'base %s\ncmdline %s\n' "$2" "${3-isolcpus=2-7}" > "$1/layer.manifest"
	printf '%s\n' "$2" > "$1/base"
	(cd "$1" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
}
# basewords DIR WORDS: the version dir's cmdline as Task 5 builds it for a host build (the base's words alone)
basewords() {
	printf '%s\n' "$2" > "$1/cmdline"
	(cd "$1" && sha256sum vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline > SHA256SUMS)
}
mksite() {
	mkdir -p "$1/hosts"
	printf '[host]\nname = x\n' > "$1/system.conf"
	echo x > "$1/hosts/a.conf"
	echo y > "$1/.hidden"
}

t gen-basic
setup
basewords "$V/$A" "intel_iommu=on panic=10"
mkgen "$T/work/g/$G" "$A" "isolcpus=2-7 nohz_full=2-7"
mksite "$T/work/site"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --site "$T/work/site" --gen "$T/work/g/$G" "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "the top level is exactly EFI gen loader site toweros" [ "$(mdir -b -i "$(I)" :: | sed 's|^::/||; s|/$||' | sort | tr '\n' ' ')" = "EFI gen loader site toweros " ]
check "one entry: the generation's, none for the base dir" [ "$(mls /loader/entries | tr '\n' ' ')" = "loader/entries/$G.conf " ]
(. "$TW_LIB" && entry_conf "$G" "isolcpus=2-7 nohz_full=2-7 intel_iommu=on panic=10" "$A") > "$T/work/want"
mget "/loader/entries/$G.conf"
check "entry = entry_conf ID '<layer words> <base cmdline>' BASE" cmp -s "$T/work/got" "$T/work/want"
check "gen/<id> = the SHA256SUMS files + SHA256SUMS" [ "$(mls "/gen/$G" | sed 's|.*/||' | tr '\n' ' ')" = "SHA256SUMS base layer.cpio.zst layer.manifest " ]
mget "/gen/$G/layer.cpio.zst"
check "layer bytes copied" cmp -s "$T/work/got" "$T/work/g/$G/layer.cpio.zst"
check "the base dir is on the stick" [ "$(mls /toweros | tr '\n' ' ')" = "toweros/$A " ]
mget /site/hosts/a.conf
check "site/ is a copy of --site" cmp -s "$T/work/got" "$T/work/site/hosts/a.conf"
mget /site/.hidden
check "site/ keeps dotfiles" cmp -s "$T/work/got" "$T/work/site/.hidden"

t gen-trial
setup
basewords "$V/$A" "intel_iommu=on panic=10"
mkgen "$T/work/g/$G" "$A"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G=$G+3" "$V/$A"
check "rc 0" [ "$(rc)" = 0 ]
check "=<id>+3 names the entry" [ "$(mls /loader/entries | tr '\n' ' ')" = "loader/entries/$G+3.conf " ]
(. "$TW_LIB" && entry_conf "$G" "isolcpus=2-7 intel_iommu=on panic=10" "$A") > "$T/work/want"
mget "/loader/entries/$G+3.conf"
check "the trial entry still loads gen/<id>" cmp -s "$T/work/got" "$T/work/want"
check "no site/ without --site" [ -z "$(mls /site)" ]

t gen-base-missing
setup
mkgen "$T/work/g/$G" "$B"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
check "a base that is no VERSIONDIR: exit 1" [ "$(rc)" = 1 ]
check "the message names the base" grep -q "$B" "$T/out"
check "no image is left" not [ -e "$IMG" ]

t site-link-refused
setup
mksite "$T/work/site"
ln -s system.conf "$T/work/site/link"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --site "$T/work/site" "$V/$A"
check "a link in --site: exit 1" [ "$(rc)" = 1 ]
check "the message says link" grep -q link "$T/out"
check "no image is left" not [ -e "$IMG" ]
rm "$T/work/site/link"
ln -s site "$T/work/sitelink"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --site "$T/work/sitelink" "$V/$A"
check "--site itself a link: exit 1" [ "$(rc)" = 1 ]

t site-name-refused
# a name the builder's mtools cannot write, or writes as another: the failure names the file (what no FAT holds, the
# layer's checks refuse first)
setup
for n in con é 'a:b' x.; do
	rm -rf "$T/work/site"; mksite "$T/work/site"
	echo x > "$T/work/site/hosts/$n"
	mk -o "$IMG" --efi "$T/work/efi" -s 64M --site "$T/work/site" "$V/$A"
	check "a site file named $n: exit 1" [ "$(rc)" = 1 ]
	check "... naming it" grep -qF "site/hosts/$n: " "$T/out"
	check "... and no image is left" not [ -e "$IMG" ]
done
# an image too small for it all lacks site/ too, and that is no name's fault; with no --site there is no name to give
rm -rf "$T/work/site"; mksite "$T/work/site"
for s in "--site $T/work/site" ''; do
	# shellcheck disable=SC2086 # no $s, no argument
	mk -o "$IMG" --efi "$T/work/efi" -s 1300K $s "$V/$A"
	check "an image too small (${s%% *}): exit 1" [ "$(rc)" = 1 ]
	check "... its last line" [ "$(tail -n 1 "$T/out")" = "mkstick: ERROR: mcopy failed: is 1300K too small for it all? Give a larger -s" ]
done

t gen-manifest-unlisted
setup
mkgen "$T/work/g/$G" "$A"
(cd "$T/work/g/$G" && sha256sum layer.cpio.zst base > SHA256SUMS)
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
check "a SHA256SUMS without layer.manifest: exit 1" [ "$(rc)" = 1 ]
check "the message names layer.manifest" grep -q layer.manifest "$T/out"
check "no image is left" not [ -e "$IMG" ]

t gen-manifest-unreadable
setup
mkgen "$T/work/g/$G" "$A"
rm "$T/work/g/$G/layer.manifest"
ln -s nowhere "$T/work/g/$G/layer.manifest"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
check "an unreadable layer.manifest: exit 1" [ "$(rc)" = 1 ]
check "no image is left" not [ -e "$IMG" ]

t gen-no-cmdline-record
setup
basewords "$V/$A" "intel_iommu=on panic=10"
mkgen "$T/work/g/$G" "$A"
printf 'base %s\n' "$A" > "$T/work/g/$G/layer.manifest"
(cd "$T/work/g/$G" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
check "a manifest with no cmdline record is legal" [ "$(rc)" = 0 ]
(. "$TW_LIB" && entry_conf "$G" "intel_iommu=on panic=10" "$A") > "$T/work/want"
mget "/loader/entries/$G.conf"
check "the entry holds the base words alone" cmp -s "$T/work/got" "$T/work/want"

# lib.sh's entry_opts, gen_install's and check.sh class 11's rule (R174): the options are one line each, no refused word
for w in softdog.nowayout=0 root=/dev/sda1 console=tty0; do
	t "gen-refused-word[$w]"
	setup
	mkgen "$T/work/g/$G" "$A" "isolcpus=2-7 $w"
	mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
	check "a layer word $w: exit 1" [ "$(rc)" = 1 ]
	check "... naming it" grep -q -- "a word no entry carries: $w" "$T/out"
	check "no image is left" not [ -e "$IMG" ]
	t "plain-refused-word[$w]"
	setup
	basewords "$V/$A" "panic=10 $w"
	mk -o "$IMG" --efi "$T/work/efi" -s 64M "$V/$A"
	check "a version cmdline word $w: exit 1" [ "$(rc)" = 1 ]
	check "... naming it" grep -q -- "a word no entry carries: $w" "$T/out"
done
t gen-two-cmdline-records
setup
mkgen "$T/work/g/$G" "$A"
printf 'base %s\ncmdline a\ncmdline b\n' "$A" > "$T/work/g/$G/layer.manifest"
(cd "$T/work/g/$G" && sha256sum layer.cpio.zst layer.manifest base > SHA256SUMS)
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" "$V/$A"
check "two cmdline records: exit 1" [ "$(rc)" = 1 ]
check "... not one line" grep -q 'not one line' "$T/out"

t gen-two
setup
basewords "$V/$A" "intel_iommu=on panic=10"
mkgen "$T/work/g/$G" "$A" "isolcpus=2-7"
G2=toweros-20261004.1
mkgen "$T/work/g/$G2" "$B" "isolcpus=2-7"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G" --gen "$T/work/g/$G2" "$V/$A" "$V/$B"
check "rc 0" [ "$(rc)" = 0 ]
check "one entry per generation, none for the version dirs" [ "$(mls /loader/entries | tr '\n' ' ')" = "loader/entries/$G2.conf loader/entries/$G.conf " ]
(. "$TW_LIB" && entry_conf "$G2" "isolcpus=2-7 panic=10 oops=panic" "$B") > "$T/work/want"
mget "/loader/entries/$G2.conf"
check "each entry points at its own base" cmp -s "$T/work/got" "$T/work/want"

t gen-name-mismatch
setup
mkgen "$T/work/g/$G" "$A"
mk -o "$IMG" --efi "$T/work/efi" -s 64M --gen "$T/work/g/$G=toweros-20261005.3" "$V/$A"
check "an entry whose id is not the gen dir's name: exit 1" [ "$(rc)" = 1 ]
check "no image is left" not [ -e "$IMG" ]

t usage
setup
mk -o "$IMG" "$V/$A"
check "no --efi → refused" not [ "$(rc)" = 0 ]
mk --efi "$T/work/efi" "$V/$A"
check "no -o → refused" not [ "$(rc)" = 0 ]
mk -o "$IMG" --efi "$T/work/efi"
check "no version dir → refused" not [ "$(rc)" = 0 ]

t no-append
# no --append (R175): an entry's options are entry_opts exactly
setup
mk -o "$IMG" --efi "$T/work/efi" -s 64M --append x "$V/$A"
check "--append x: exit 2" [ "$(rc)" = 2 ]
check "... the usage line" grep -q '^usage: mkstick.sh ' "$T/out"
check "... no --append in it" not grep -q -- '--append' "$T/out"
check "no image is left" not [ -e "$IMG" ]

finish
