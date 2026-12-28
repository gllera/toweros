#!/bin/sh
# tests/modules.test.sh: the module engine (R171), rootfs/usr/lib/toweros/modules.sh. Fake modules alpha and beta
# (tests/fixtures/modules/) and modules written here are applied into a chroot-able fake root. Runs as root (chown,
# chroot, mknod): docker run --rm --network none -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh modules
# Env: TW_MODULES_LIB the file under test (default the repo's).
# shellcheck shell=sh disable=SC2016,SC2034,SC2154,SC2015,SC1090,SC1091
. "$(dirname "$0")/harness.sh"
require_root "the engine chowns to 0:0 and chroots; run it in the rt image"

TW_SYSCONF_AWK=$ROOT/rootfs/usr/lib/toweros/sysconf.awk
export TW_SYSCONF_AWK
. "$ROOT/rootfs/usr/lib/toweros/site.sh"
. "$ROOT/rootfs/usr/lib/toweros/sections.sh"
. "${TW_MODULES_LIB:-$ROOT/rootfs/usr/lib/toweros/modules.sh}"

# the harness stubs setsid (it only logs); render.sh must really lead its own session
TW_SETSID=$(PATH=$REALPATH command -v setsid) || TW_SETSID=setsid
export TW_SETSID
FX=$ROOT/tests/fixtures/modules
TAB=$(printf '\t')
SHA=f8551ca68fac5cc176d66da7e74b102ad6aadf2195052f3015d7c183feff5541 # sha256 of the fixture cache file
W=$T/work

# mkrecs OUT 'EXTRA SECTIONS': an example-shaped system.conf (static ip, br0) plus EXTRA, parsed into OUT
mkrecs() {
	{
		printf '[host]\nname = tower\nip4 = 198.51.100.10/24\n[nic lan0]\nmac = 02:00:00:00:00:01\n[bridge br0]\nports = lan0\n'
		printf '%s\n' "$2"
	} > "$1.conf"
	sc_parse "$1.conf" > "$1"
}
mkroot() { rm -rf "${1:?}"; fx_busybox_root "$1"; }
# site NAME: a site module NAME whose module.conf is stdin; its files are made by the caller under $W/site/NAME/files
site() { mkdir -p "$W/site/$1"; cat > "$W/site/$1/module.conf"; }
MODS="$FX $W/site"
mode() { stat -c '%a %u:%g' "$1"; }

fresh_site() { rm -rf "$W/site" "$W/cache"; mkdir -p "$W/site" "$W/cache"; }

# ------------------------------------------------------------------------------------------- has
t has
cat > "$W/h" <<'EOF2'
# a comment
foo    bar   # trailing
   baz

qux=1
EOF2
check 'has: every ERE matches' has "$W/h" '^foo bar$' '^baz$' '^qux=1$'
check 'has: a miss prints the ERE and returns 1' eq "$(has "$W/h" '^foo bar$' '^nope$'; echo "rc=$?")" '^nope$
rc=1'
check 'has: comments are dropped' not has "$W/h" 'comment' > /dev/null
check 'has: a missing file prints missing, rc 1' eq "$(has "$W/none" x; echo "rc=$?")" 'missing
rc=1'

# ------------------------------------------------------------------------------------------- modprobe_lines, has -k
t modprobe_lines
# each case's lines as kmod 34.2 reads them, measured in the builder image (`modprobe -C FILE -c`, its lines
# with blanks squeezed): a \ at a line's end joins the next (a comment's too), a \ before another character is
# dropped, # is a comment in column 0 only (elsewhere a word kmod passes on), blanks and tabs alone split words, a
# module name's - is a _ outside [ ], and a line kmod refuses (an unknown or upper-case command, a ] outside
# brackets, an open [, a missing argument) is no line
# shellcheck disable=SC2059 # mpl FORMAT: printf FORMAT as one file, read
mpl() { printf "$1" > "$W/mp.conf"; modprobe_lines "$W/mp.conf"; }
check 'a mid-line # is a word' eq "$(mpl 'options softdog nowayout=1 # soft_noboot=1\n')" \
	'options softdog nowayout=1 # soft_noboot=1'
check 'a # in column 0 is a comment, and a \ at its end takes the next line with it' \
	eq "$(mpl '# options softdog x=1\n# x \\\noptions softdog soft_noboot=1\nblacklist a\n')" 'blacklist a'
check 'an indented # is no command' eq "$(mpl '  # options softdog soft_noboot=1\n')" ''
check 'leading and repeated blanks and tabs' eq "$(mpl '\t options\t softdog  soft_noboot=1 \n')" \
	'options softdog soft_noboot=1'
check 'a continued line' eq "$(mpl 'options soft\\\ndog soft_noboot=1\n')" 'options softdog soft_noboot=1'
check 'an escaped character' eq "$(mpl 'options softd\\og soft_noboot=1\n')" 'options softdog soft_noboot=1'
# shellcheck disable=SC1003 # printf's \\, inside the quotes
check 'an escaped \' eq "$(mpl 'options softdog soft_noboot=\\\\1\n')" 'options softdog soft_noboot=\1'
# shellcheck disable=SC1003 # printf's \\, inside the quotes
check 'a \ at the end of the file' eq "$(mpl 'options softdog soft_noboot=1\\')" 'options softdog soft_noboot=1'
check "a name's - is a _ (iTCO-wdt is iTCO_wdt; soft-dog is soft_dog, not softdog)" \
	eq "$(mpl 'options iTCO-wdt nowayout=1\nblacklist iTCO-wdt\noptions soft-dog x=1\n')" 'options iTCO_wdt nowayout=1
blacklist iTCO_wdt
options soft_dog x=1'
check "alias: both names; blacklist and alias: the words kmod reads" \
	eq "$(mpl 'alias soft-dog dum-my extra\nblacklist a-b c\nsoftdep x-y pre: a-b\n')" 'alias soft_dog dum_my
blacklist a_b
softdep x_y pre: a-b'
check 'a - inside [ ] stays, a pattern stays a pattern' eq "$(mpl 'install soft[-]dog /bin/true\ninstall soft* x\n')" \
	'install soft[-]dog /bin/true
install soft* x'
check 'the lines kmod refuses are none' \
	eq "$(mpl 'install soft]dog x\ninstall soft[dog x\ninstall s[[:alpha:]]x y\noptions softdog\nblacklist\nOPTIONS softdog x=1\noptions\rsoftdog x=1\nbogus softdog x\n')" ''
# kmod's strtok_r: one blank or tab ends the name, and whatever follows it, blanks alone too, is the rest (install's
# command, options' string): kmod takes the line, and `modprobe softdog` runs the blank command instead of loading it.
# Printed with no word after the name; a name with nothing or one blank after it is kmod's bad line, none
check 'a rest of blanks alone: kmod takes the line (install: two blanks; blank, tab; tab, blank)' \
	eq "$(mpl 'install softdog  \ninstall softdog \t\ninstall soft-dog\t \n')" 'install softdog
install softdog
install soft_dog'
# shellcheck disable=SC1003 # printf's \\, inside the quotes
check '...a rest of one blank from a continued line' eq "$(mpl 'install softdog \\\n \n')" 'install softdog'
check '...options, remove, softdep and weakdep too' \
	eq "$(mpl 'options softdog  \nremove softdog  \nsoftdep softdog \t\nweakdep softdog\t\t\n')" 'options softdog
remove softdog
softdep softdog
weakdep softdog'
# shellcheck disable=SC1003 # printf's \\, inside the quotes
check '...but no rest at all is a bad line, kmod ignores it' \
	eq "$(mpl 'install softdog\ninstall softdog \ninstall softdog\t\ninstall softdog \\\n\noptions softdog \n')" ''
check '...and blacklist or alias read only their words' eq "$(mpl 'blacklist softdog  \nalias soft* \n')" 'blacklist softdog'
check 'a CR is no blank: it stays in its word' eq "$(mpl 'options softdog x=1\r\n' | tr '\r' R)" 'options softdog x=1R'
# shellcheck disable=SC1003 # printf's \\, inside the quotes
printf 'options a x=1 \\' > "$W/mp1.conf"
printf 'options b y=2\n' > "$W/mp2.conf"
check 'files are read one by one: a \ at the end of one does not join the next' \
	eq "$(modprobe_lines "$W/mp1.conf" "$W/mp2.conf")" 'options a x=1
options b y=2'
printf 'options softdog nowayout=1 soft_panic=1 # soft_noboot=1\nblacklist iTCO-wdt\noptions kvm \\\n  ignore_msrs=1\n' > "$W/mp.conf"
check 'has -k: the lines as kmod reads them' has -k "$W/mp.conf" '^blacklist iTCO_wdt$' '^options kvm ignore_msrs=1$'
check 'has -k: a mid-line # is no comment' eq "$(has -k "$W/mp.conf" '^options softdog nowayout=1 soft_panic=1$'; echo "rc=$?")" \
	'^options softdog nowayout=1 soft_panic=1$
rc=1'
check 'has without -k: the comment dropped, as before' has "$W/mp.conf" '^options softdog nowayout=1 soft_panic=1$'
check 'has -k: a missing file prints missing, rc 1' eq "$(has -k "$W/none" x; echo "rc=$?")" 'missing
rc=1'

# ------------------------------------------------------------------------------------------- layer_put
t layer_put
L=$W/lr
mkroot "$L"
layer_put "$L" a/b/c/f
check 'a normal REL with missing parents: rc 0' [ $? -eq 0 ]
check 'layer_put made the parents, 0755 0:0' eq "$(mode "$L/a/b/c")" '755 0:0'
check 'layer_put wrote nothing at REL' not test -e "$L/a/b/c/f"
layer_put "$L" /abs/f
check 'a leading / is the same as none' test -d "$L/abs"
echo keep > "$W/outside"
ln -s "$W/outside" "$L/lk"
layer_put "$L" lk
check 'an existing symlink at REL: rc 0' [ $? -eq 0 ]
check 'the symlink is removed' not test -L "$L/lk"
check 'what it pointed at is untouched' eq "$(cat "$W/outside")" keep
ln -s /etc "$L/e"
layer_put "$L" e/x 2> "$W/err"
check 'a parent that is a link out: rc 2' [ $? -eq 2 ]
check 'the message' eq "$(cat "$W/err")" 'layer: /e/x is outside the staged root'
layer_put "$L" ../x 2> "$W/err"
check '.. at the start: rc 2' [ $? -eq 2 ]
check '.. message' eq "$(cat "$W/err")" 'layer: /../x is outside the staged root'
layer_put "$L" a/../../x 2> /dev/null
check '.. in the middle: rc 2' [ $? -eq 2 ]
layer_put "$L" a/.. 2> /dev/null
check 'a REL ending in .. : rc 2' [ $? -eq 2 ]
ln -s a "$L/inl"
layer_put "$L" inl/n/new
check 'a relative link that stays inside is followed: rc 0' [ $? -eq 0 ]
check '  and the dir lands in the link target' test -d "$L/a/n"
: > "$L/file"
layer_put "$L" file/x 2> "$W/err"
check 'a parent that is a file: rc 2' [ $? -eq 2 ]
check 'a file parent message' eq "$(cat "$W/err")" 'layer: /file/x: /file is not a directory'
ln -s nowhere "$L/dang"
layer_put "$L" dang/x 2> /dev/null
check 'a dangling link as parent: rc 2' [ $? -eq 2 ]
check 'nothing was created outside' not test -e /x

# ------------------------------------------------------------------------------------------- resolve
t resolve
fresh_site
mkrecs "$W/r" '[module alpha]
who = bob
[module beta]'
mod_resolve "$W/r" "$MODS" > "$W/out"
check 'mod_resolve rc 0' [ $? -eq 0 ]
check 'two lines in system.conf order, name TAB dir' eq "$(cat "$W/out")" "alpha${TAB}$FX/alpha
beta${TAB}$FX/beta"
site gamma <<'EOF2'
[module]
EOF2
mkrecs "$W/r" '[module gamma]
[module alpha]
who = x'
check 'a site module resolves from the site dir, in order' eq "$(mod_resolve "$W/r" "$MODS" | tr '\t' ' ')" "gamma $W/site/gamma
alpha $FX/alpha"
mkrecs "$W/r" '[module nosuch]'
mod_resolve "$W/r" "$MODS" > "$W/out" 2> "$W/err"
check 'an unknown module: rc 2' [ $? -eq 2 ]
check 'the message' eq "$(cat "$W/err")" 'layer: [module nosuch]: no such module'
check 'and nothing on stdout' test ! -s "$W/out"
mkrecs "$W/r" '[module ../x]'
mod_resolve "$W/r" "$MODS" 2> "$W/err" > /dev/null
check 'a name that is a path: rc 2' [ $? -eq 2 ]
# a name is refused as itself, never glob-expanded: [module *] in a dir holding "alpha" must not resolve to alpha
mkdir -p "$W/globdir" && : > "$W/globdir/alpha"
mkrecs "$W/r" '[module *]'
(cd "$W/globdir" && mod_resolve "$W/r" "$MODS") > "$W/out" 2> "$W/err"
check 'a glob name: rc 2' [ $? -eq 2 ]
check 'a glob name: refused as itself' eq "$(cat "$W/err")" 'layer: [module *]: bad name'
check 'a glob name: nothing on stdout' test ! -s "$W/out"
site alpha <<'EOF2'
[module]
EOF2
mkrecs "$W/r" '[module alpha]
who = x'
mod_resolve "$W/r" "$MODS" 2> "$W/err" > /dev/null
check 'a site module named like an upstream one: rc 2' [ $? -eq 2 ]
check 'the message' eq "$(cat "$W/err")" 'layer: modules/alpha: an upstream module has this name'
mkdir -p "$W/sp ace/site"
check 'a MODS with a newline separator may hold spaces' eq "$(mod_resolve "$W/r" "$FX
$W/sp ace/site" | tr '\t' ' ')" "alpha $FX/alpha"

# ------------------------------------------------------------------------------------------- env
t env
fresh_site
mkrecs "$W/r" "[module alpha]
who = it's b&o\\b \"x\" #1 | / ="
mod_env "$W/r" alpha "$FX/alpha/module.conf" 1234 > "$W/env"
check 'mod_env rc 0' [ $? -eq 0 ]
eval "$(cat "$W/env")"
check 'the value comes back byte for byte after eval' eq "$OPT_who" "it's b&o\\b \"x\" #1 | / ="
check 'the default is filled' eq "$OPT_greeting" hi
check 'a list default is its values joined by newlines' eq "$OPT_tags" 'a
b'
check 'OPT__epoch' eq "$OPT__epoch" 1234
check 'the lines are OPT_<name>=quoted' eq "$(sed -n 's/^OPT_greeting=//p' "$W/env")" "'hi'"
check 'one single quote is written as the 4-char sequence' grep -q "OPT_who='it'\\\\''s " "$W/env"
mkrecs "$W/r" '[module alpha]
who = bob
tags = x
tags = y z'
eval "$(mod_env "$W/r" alpha "$FX/alpha/module.conf" 0)"
check 'a list given by the site replaces the default' eq "$OPT_tags" 'x
y z'
site gamma <<'EOF2'
[option my-opt]
default = d
[option n]
type = uint
required = yes
EOF2
mkrecs "$W/r" '[module gamma]
my-opt = v
n = 3'
eval "$(mod_env "$W/r" gamma "$W/site/gamma/module.conf" 7)"
check 'a - in a name is _' eq "$OPT_my_opt" v
# a module with no options: only the epoch
mod_env "$W/r" beta "$FX/beta/module.conf" 9 > "$W/env"
check 'no options: the epoch alone' eq "$(cat "$W/env")" "OPT__epoch='9'"

# ------------------------------------------------------------------------------------------- packages
t packages
fresh_site
site gamma <<'EOF2'
[packages]
add = zlib curl
add = bash
EOF2
mkrecs "$W/r" '[module gamma]
[module alpha]
who = x
[module beta]'
mod_resolve "$W/r" "$MODS" > "$W/ml"
check 'mod_packages: the sorted union, one per line' eq "$(mod_packages "$W/ml")" 'alpha-pkg
bash
curl
zlib'
mkrecs "$W/r" '[module alpha]
who = x
[module beta]
[module gamma]'
mod_resolve "$W/r" "$MODS" > "$W/ml"
check 'mod_packages: the last module counts too (a bug found 2026-12-05)' \
	eq "$(mod_packages "$W/ml" | tr '\n' ' ')" 'alpha-pkg bash curl zlib '
printf 'beta\t%s\n' "$FX/beta" > "$W/ml"
check 'mod_packages: a module without [packages] adds none' eq "$(mod_packages "$W/ml")" ''
site bad <<'EOF2'
[bogus]
EOF2
printf 'bad\t%s\n' "$W/site/bad" > "$W/ml"
mod_packages "$W/ml" > /dev/null 2> "$W/err"
check 'mod_packages: a module.conf refused: rc 2' [ $? -eq 2 ]

t mod-all
fresh_site
site zeta < /dev/null
site eta < /dev/null
mkdir -p "$W/site/nomodconf"
mod_all "$MODS" > "$W/out" 2> "$W/err"
check 'mod_all: rc 0' [ $? -eq 0 ]
check 'mod_all: every module, enabled or not, upstream first, each dir in name order' eq "$(tr '\t' ' ' < "$W/out")" \
	"alpha $FX/alpha
beta $FX/beta
eta $W/site/eta
zeta $W/site/zeta"
check 'mod_all: a dir without module.conf is no module' not grep -q nomodconf "$W/out"
rm -rf "$W/site"
check 'mod_all: no site modules dir' eq "$(mod_all "$MODS" | cut -f1 | tr '\n' ' ')" 'alpha beta '
fresh_site
site alpha < /dev/null
mod_all "$MODS" > "$W/out" 2> "$W/err"
check 'mod_all: a site module named like an upstream one: rc 2' [ $? -eq 2 ]
check 'mod_all: the message' eq "$(cat "$W/err")" 'layer: modules/alpha: an upstream module has this name'
check 'mod_all: nothing on stdout' test ! -s "$W/out"

# ------------------------------------------------------------------------------------------- records
t records
# each [service]'s restart-on ("restart": a reload when its init script offers one), then the implicit ones, which
# its start reads ("restart-full": never a reload): its files/' etc/init.d/SVC and etc/conf.d/SVC (alpha lays
# init.d/alpha, nolink nothing of its own). Not a [fetch]'s to: the base lays every module's, and no layer differs
# there (mod_pins_check), so only a new base changes it
check 'mod_records alpha' eq "$(mod_records alpha "$FX/alpha")" "service default alpha
restart alpha alpha /etc/alpha.conf
restart alpha alpha /etc/alpha.tags
restart-full alpha alpha /etc/init.d/alpha
restart alpha nolink /etc/alpha.conf
fetch tool 1.0 /usr/local/bin/tool $SHA -"
check 'mod_records beta: none' eq "$(mod_records beta "$FX/beta")" ''
fresh_site
site gamma <<EOF2
[fetch t]
url = https://example.invalid/t.tar
sha256 = $SHA
to = /opt/t
extract = bin/t
extract-sha256 = $SHA
EOF2
check 'a fetch with no version has - and an extract-sha256' eq "$(mod_records gamma "$W/site/gamma")" "fetch t - /opt/t $SHA $SHA"
# each path once per word: a restart-on given twice; a path both a restart-on and implicit gets both words; a
# [fetch]'s to (here also a restart-on) gets no restart-full. A link in files/ counts as laid
fresh_site
site dup <<EOF2
[service dup]
restart-on = /etc/conf.d/dup
restart-on = /etc/dup.conf
restart-on = /etc/dup.conf
restart-on = /opt/dup
[fetch d]
url = https://example.invalid/d
sha256 = $SHA
to = /opt/dup
[fetch e]
url = https://example.invalid/e
sha256 = $SHA
to = /opt/e
[fetch f]
url = https://example.invalid/f
sha256 = $SHA
to = /opt/e
EOF2
mkdir -p "$W/site/dup/files/etc/conf.d" "$W/site/dup/files/etc/init.d"
echo 'X=1' > "$W/site/dup/files/etc/conf.d/dup"
ln -s /usr/lib/dup/init "$W/site/dup/files/etc/init.d/dup"
check 'each path once per word, the restart-on ones first, in their order' \
	eq "$(mod_records dup "$W/site/dup" | grep '^restart')" \
	'restart dup dup /etc/conf.d/dup
restart dup dup /etc/dup.conf
restart dup dup /opt/dup
restart-full dup dup /etc/init.d/dup
restart-full dup dup /etc/conf.d/dup'
# the upstream modules' records: what a live switch restarts (or reloads) each for
check 'mod_records beszel: its conf.d (restart-on); its init script and conf.d in full (its binary: a new base)' \
	eq "$(mod_records beszel "$ROOT/modules/beszel" | grep -v '^fetch ')" 'service default beszel-agent
restart beszel beszel-agent /etc/conf.d/beszel-agent
restart-full beszel beszel-agent /etc/init.d/beszel-agent
restart-full beszel beszel-agent /etc/conf.d/beszel-agent'
check 'mod_records samba: smb.conf (restart-on); its conf.d in full' \
	eq "$(mod_records samba "$ROOT/modules/samba")" 'restart samba samba /etc/samba/smb.conf
restart-full samba samba /etc/conf.d/samba'
check 'mod_records smartd: smartd.conf (restart-on); its conf.d in full' \
	eq "$(mod_records smartd "$ROOT/modules/smartd")" 'service default smartd
restart smartd smartd /etc/smartd.conf
restart-full smartd smartd /etc/conf.d/smartd'
check 'mod_records syslog-remote: its conf.d, a restart-on and laid' \
	eq "$(mod_records syslog-remote "$ROOT/modules/syslog-remote")" 'restart syslog-remote syslog /etc/conf.d/syslog
restart-full syslog-remote syslog /etc/conf.d/syslog'
check 'mod_records nfs, vm-backup: no [service], none' \
	eq "$(mod_records nfs "$ROOT/modules/nfs"; mod_records vm-backup "$ROOT/modules/vm-backup")" ''

t records-never
# a service a live switch never restarts gets no implicit restart record (the switch would refuse it), only the ones
# its module asks for; nor does sshd, which a switch only ever reloads. layer-build does not source switch.sh:
# the SC_NEVER_LIVE modules.sh reads is held to its _SW_NEVER here
# shellcheck disable=SC2086 # one name per word
SWN=$( . "$TW_LIB" && . "$ROOT/rootfs/usr/lib/toweros/gen.sh" && . "$ROOT/rootfs/usr/lib/toweros/switch.sh" &&
	printf '%s\n' $_SW_NEVER | sort)
check "switch.sh's _SW_NEVER read" [ -n "$SWN" ]
# shellcheck disable=SC2086 # one name per word
check "SC_NEVER_LIVE is switch.sh's _SW_NEVER, name for name" eq "$(printf '%s\n' $SC_NEVER_LIVE | sort)" "$SWN"
for s in $SWN; do
	fresh_site
	site nv <<EOF2
[service $s]
restart-on = /etc/nv.conf
[fetch t]
url = https://example.invalid/t
sha256 = $SHA
to = /opt/t
EOF2
	mkdir -p "$W/site/nv/files/etc/init.d" "$W/site/nv/files/etc/conf.d"
	echo x > "$W/site/nv/files/etc/init.d/$s"; echo x > "$W/site/nv/files/etc/conf.d/$s"
	check "[service $s] (never restarted live): its restart-on alone" \
		eq "$(mod_records nv "$W/site/nv" | grep '^restart')" "restart nv $s /etc/nv.conf"
done
fresh_site
site nv <<EOF2
[service sshd]
restart-on = /etc/ssh/sshd_config.d/site.conf
[fetch t]
url = https://example.invalid/t
sha256 = $SHA
to = /opt/t
EOF2
mkdir -p "$W/site/nv/files/etc/init.d" "$W/site/nv/files/etc/conf.d"
echo x > "$W/site/nv/files/etc/init.d/sshd"; echo x > "$W/site/nv/files/etc/conf.d/sshd"
check '[service sshd] (only reloaded): its restart-on alone' \
	eq "$(mod_records nv "$W/site/nv" | grep '^restart')" 'restart nv sshd /etc/ssh/sshd_config.d/site.conf'

t records-staged
# given the staged ROOT (layer-build's: the base with the layer over it), the implicit restart-full also names each
# /etc/init.d/SVC and /etc/conf.d/SVC it holds however it got there (a render.sh's write, the site's rootfs/, the
# base), carried by the layer or not: a switch acts on one only when it writes the path. Not one ROOT lacks; never
# for a never-live service or sshd
fresh_site
site rs <<'EOF2'
[service rs]
restart-on = /etc/rs.conf
[service same]
[service mode]
[service lnk]
[service absent]
[service sshd]
[service watchdog]
EOF2
SR=$W/sr
rm -rf "$SR"; mkdir -p "$SR/etc/conf.d" "$SR/etc/init.d"
echo 'X=2' > "$SR/etc/conf.d/rs"; echo '#!/sbin/openrc-run' > "$SR/etc/init.d/rs"
for f in same mode sshd watchdog; do echo x > "$SR/etc/conf.d/$f"; done
chmod 0600 "$SR/etc/conf.d/mode"
ln -s /etc/conf.d/same "$SR/etc/conf.d/lnk"
check 'mod_records ROOT: what the root holds, in full, equal to the base or not' \
	eq "$(mod_records rs "$W/site/rs" "$SR" | grep '^restart')" 'restart rs rs /etc/rs.conf
restart-full rs rs /etc/init.d/rs
restart-full rs rs /etc/conf.d/rs
restart-full rs same /etc/conf.d/same
restart-full rs mode /etc/conf.d/mode
restart-full rs lnk /etc/conf.d/lnk'
check '... without it, files/ alone (none here)' eq "$(mod_records rs "$W/site/rs" | grep '^restart')" 'restart rs rs /etc/rs.conf'
mkdir -p "$W/site/rs/files/etc/conf.d"; echo x > "$W/site/rs/files/etc/conf.d/absent"
check '... and what files/ lays stays named, the root holding it or not' \
	eq "$(mod_records rs "$W/site/rs" "$SR" | grep '^restart-full rs absent')" 'restart-full rs absent /etc/conf.d/absent'

t records-confd-runlevel
# openrc-run.sh sources conf.d/SVC.RUNLEVEL in place of conf.d/SVC, and for a dotted SVC (a multiplexed B.X)
# conf.d/B.RUNLEVEL or else conf.d/B first: each such file files/ lays or ROOT holds is named in full, any
# runlevel's, after init.d/SVC (B's, then SVC's, each sorted; once each). A name is matched as a word, not a glob
fresh_site
site cv <<'EOF2'
[service samba]
[service net.br9]
[service none]
EOF2
mkdir -p "$W/site/cv/files/etc/conf.d"
echo x > "$W/site/cv/files/etc/conf.d/samba.default"
SR=$W/sr2
rm -rf "$SR"; mkdir -p "$SR/etc/conf.d" "$SR/etc/init.d"
for f in samba.boot net net.default net.br9 net.br9.boot netx samba-x none-x ab; do echo x > "$SR/etc/conf.d/$f"; done
ln -s net.lo "$SR/etc/init.d/net.br9"
check 'mod_records: conf.d/SVC.RUNLEVEL, and a dotted SVC B.X conf.d/B too' \
	eq "$(mod_records cv "$W/site/cv" "$SR" | grep '^restart')" 'restart-full cv samba /etc/conf.d/samba.boot
restart-full cv samba /etc/conf.d/samba.default
restart-full cv net.br9 /etc/init.d/net.br9
restart-full cv net.br9 /etc/conf.d/net
restart-full cv net.br9 /etc/conf.d/net.br9
restart-full cv net.br9 /etc/conf.d/net.br9.boot
restart-full cv net.br9 /etc/conf.d/net.default'
check '... without ROOT, files/ alone' eq "$(mod_records cv "$W/site/cv" | grep '^restart')" \
	'restart-full cv samba /etc/conf.d/samba.default'

# ------------------------------------------------------------------------------------------- module.conf refusals
t module-conf
fresh_site
conf_refused() { # NAME WANT-ERE: module.conf on stdin; mod_records and mod_apply refuse it
	site "$1"
	mod_records "$1" "$W/site/$1" > /dev/null 2> "$W/err"
	_rc=$?
	[ "$_rc" -eq 2 ] && grep -Eq -- "$2" "$W/err" || { echo "    rc=$_rc"; sed 's/^/    err: /' "$W/err"; return 1; }
}
check 'an unknown section' conf_refused c1 'c1/module.conf: \[bogus\]: unknown section' <<'EOF2'
[bogus]
EOF2
check 'an unknown key' conf_refused c2 'c2/module.conf: \[module\] colour: unknown key' <<'EOF2'
[module]
colour = red
EOF2
check 'a key given twice' conf_refused c3 'c3/module.conf: \[module\] description: given twice' <<'EOF2'
[module]
description = a
description = b
EOF2
check 'an unknown option type names module, option and type' conf_refused c4 "c4/module.conf: module c4: \[option o\] type: unknown type 'addrprt'" <<'EOF2'
[option o]
type = addrprt
EOF2
check 'a glob in a service name' conf_refused c3a "c3a/module.conf: \\[service a\\*\\]: bad name 'a\\*'" <<'EOF2'
[service a*]
restart-on = /etc/a
EOF2
check 'a glob in a fetch name' conf_refused c3b "c3b/module.conf: \\[fetch f\\*\\]: bad name 'f\\*'" <<'EOF2'
[fetch f*]
EOF2
check 'a glob in an option name' conf_refused c3c "c3c/module.conf: \\[option o\\*\\]: bad name 'o\\*'" <<'EOF2'
[option o*]
EOF2
check 'a service name starting with a dot' conf_refused c3d "c3d/module.conf: \\[service \\.x\\]: bad name '\\.x'" <<'EOF2'
[service .x]
EOF2
check 'a service name the grammar allows: net.eth0, my_svc-2' sc_name_ok service net.eth0
check '... my_svc-2' sc_name_ok service my_svc-2
check 'a bad runlevel' conf_refused c5 "c5/module.conf: \[service s\] runlevel: 'later' is not enum" <<'EOF2'
[service s]
runlevel = later
EOF2
check 'a dataset with no mount' conf_refused c6 'c6/module.conf: \[dataset nvme/sys/d\] mount: missing' <<'EOF2'
[dataset nvme/sys/d]
EOF2
# only under nvme/sys: gen_datasets and tower-init make nothing else, and tower-state's legacy mount of anything else
# fails, which rolls back every state mount (design §3.12a)
check 'a dataset outside nvme/sys' conf_refused c6b "c6b/module.conf: \\[dataset hdd/x\\]: bad name 'hdd/x'" <<'EOF2'
[dataset hdd/x]
mount = /var/lib/x
EOF2
check 'a dataset with no pool' conf_refused c6c "c6c/module.conf: \\[dataset foo\\]: bad name 'foo'" <<'EOF2'
[dataset foo]
mount = /var/lib/foo
EOF2
# a mountpoint as the mount table has it, canonical: bless's L2, tower-state and the switch match it against
# /proc/self/mounts, which shows /srv/ds for /srv//ds (every trial of the generation would be marked bad)
for m in /srv//ds /srv/./ds /srv/../ds /srv/ds/.. /srv/ds/. /srv/ds/ /srv/ds// //srv/ds /. /..; do
	check "a mountpoint that is not canonical: $m" conf_refused c6d \
		"c6d/module.conf: \\[dataset nvme/sys/d\\] mount: '$m' is not canonical" <<EOF2
[dataset nvme/sys/d]
mount = $m
EOF2
done
# a blank in a mountpoint: state-mounts is space-separated (tower-state, bless's L2, the switch and the layer's (h)
# read its first word: the dataset would mount at /srv/my) and the mount table shows a blank as \040; a tab is the
# parser's refusal before it
check 'a mountpoint that holds a tab' conf_refused c6g 'c6g/module.conf.*a tab in the value' <<EOF2
[dataset nvme/sys/d]
mount = /srv/my$(printf '\t')ds
EOF2
for m in '/srv/my ds' '/srv/my ds/x' '/srv/my  ds'; do
	check "a mountpoint that holds whitespace: $m" conf_refused c6f \
		"c6f/module.conf: \\[dataset nvme/sys/d\\] mount: '$m' holds whitespace \\(state-mounts is space-separated, and the mount table shows a blank as \\\\040\\)" <<EOF2
[dataset nvme/sys/d]
mount = $m
EOF2
done
fresh_site
site c6e <<'EOF2'
[dataset nvme/sys/d]
mount = /srv/d.x/..y/.z
EOF2
check 'a canonical mountpoint (dots inside names): mod_records rc 0' mod_records c6e "$W/site/c6e"
check 'extract with no extract-sha256' conf_refused c7 'c7/module.conf: \[fetch f\] extract-sha256: missing' <<EOF2
[fetch f]
url = u
sha256 = $SHA
to = /x
extract = m
EOF2
check 'a sha256 that is not one' conf_refused c8 "c8/module.conf: \[fetch f\] sha256: 'abc' is not a sha256" <<'EOF2'
[fetch f]
url = u
sha256 = abc
to = /x
EOF2
check 'a syntax error names the file' conf_refused c9 'c9/module.conf:2: ' <<'EOF2'
[module]
this is not a key
EOF2
site c10 < /dev/null
rm -f "$W/site/c10/module.conf"
mod_records c10 "$W/site/c10" 2> "$W/err"
check 'no module.conf: rc 2' [ $? -eq 2 ]

# ------------------------------------------------------------------------------------------- apply alpha
t apply-alpha
fresh_site
R=$W/root
mkroot "$R"
mkrecs "$W/r" '[module alpha]
who = bob'
mod_apply "$W/r" alpha "$FX/alpha" "$R" 1234 > "$W/out" 2> "$W/err"
check 'mod_apply alpha rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check 'the template is rendered' eq "$(cat "$R/etc/alpha.conf")" 'hi bob at 198.51.100.10 on br0'
check 'perms: 0600, owner 0:0' eq "$(mode "$R/etc/alpha.conf")" '600 0:0'
check 'a file with {{ and no final newline: kept so, list joined by spaces, host.name' eq "$(cat "$R/etc/alpha.tags"; echo '|')" 'tags: a b; host tower|'
check 'a plain file is 0644 0:0' eq "$(mode "$R/etc/alpha.tags")" '644 0:0'
check 'the exec bit gives 0755' eq "$(mode "$R/etc/init.d/alpha")" '755 0:0'
check 'the runlevel link' eq "$(readlink "$R/etc/runlevels/default/alpha")" /etc/init.d/alpha
check 'a service with no runlevel gets no link' not test -e "$R/etc/runlevels/default/nolink"
check 'the runlevel dir is 0755 0:0' eq "$(mode "$R/etc/runlevels/default")" '755 0:0'
check 'state-mounts last line' eq "$(tail -n 1 "$R/usr/share/toweros/state-mounts")" 'nvme/sys/alpha /var/lib/alpha'
check 'state-mounts 0644 0:0' eq "$(mode "$R/usr/share/toweros/state-mounts")" '644 0:0'
check 'render.sh ran in the chroot: LAYER is /' eq "$(cat "$R/etc/alpha.layer")" /
check 'render.sh saw its options' grep -qx 'OPT_who=bob' "$R/etc/alpha.env"
check '  and the epoch' grep -qx 'OPT__epoch=1234' "$R/etc/alpha.env"
check '  and the default' grep -qx 'OPT_greeting=hi' "$R/etc/alpha.env"
check '  and PATH' grep -q '^PATH=' "$R/etc/alpha.env"
check 'and nothing else: no TW_TPL, HOME, TMPDIR, TW_*' not grep -E '^(TW_|HOME=|TMPDIR=|USER=|SHELL=)' "$R/etc/alpha.env"
check 'every variable is PATH, LAYER or OPT_* (or a shell-made PWD, SHLVL, _, or a list line)' eq "$(grep -Ev '^(PATH=|LAYER=|OPT_|PWD=|SHLVL=|_=|OLDPWD=|a$|b$)' "$R/etc/alpha.env")" ''
check 'the scratch script is gone' not test -e "$R/tmp/.render.sh"
check 'dev/null made for the run is gone' not test -e "$R/dev/null"
check 'nothing leaked on stdout' test ! -s "$W/out"
mod_checks "$W/r" alpha "$FX/alpha" "$R" > "$W/out"
check 'mod_checks of alpha after apply: rc 0' [ $? -eq 0 ]
check '  and prints nothing' test ! -s "$W/out"

t apply-plain
# plain: a site's own module (layer-build's): files/ ignore their modes (a stick's FAT keeps none): every file 0644,
# and perms sets the rest
fresh_site
R=$W/root
mkroot "$R"
mkrecs "$W/r" '[module alpha]
who = bob'
mod_apply "$W/r" alpha "$FX/alpha" "$R" 1 plain > /dev/null 2> "$W/err"
check 'plain: an init script whose exec bit perms does not set: rc 2' [ $? -eq 2 ]
check 'plain: the service line' grep -qx 'layer: module alpha: \[service alpha\]: /etc/init.d/alpha is not an executable file' "$W/err"
site pl <<'EOF2'
[module]
[service pl]
runlevel = default
EOF2
mkdir -p "$W/site/pl/files/etc/init.d"
printf '#!/bin/sh\n' > "$W/site/pl/files/etc/init.d/pl"
echo c > "$W/site/pl/files/etc/pl.conf"
echo '0755 etc/init.d/pl' > "$W/site/pl/perms"
chmod 0600 "$W/site/pl/files/etc/init.d/pl"
chmod 0755 "$W/site/pl/files/etc/pl.conf"
mkroot "$R"
mkrecs "$W/r" '[module pl]'
mod_apply "$W/r" pl "$W/site/pl" "$R" 1 plain > /dev/null 2> "$W/err"
check 'plain: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check 'plain: a file at 0755 with no perms line is 0644' eq "$(mode "$R/etc/pl.conf")" '644 0:0'
check "plain: a file at 0600 with a perms line has perms' mode" eq "$(mode "$R/etc/init.d/pl")" '755 0:0'
check 'plain: the runlevel link' eq "$(readlink "$R/etc/runlevels/default/pl")" /etc/init.d/pl
# a perms file whose last line has no newline: that line sets its mode too
printf '0755 etc/init.d/pl\n0600 /etc/pl.conf' > "$W/site/pl/perms"
mkroot "$R"
mod_apply "$W/r" pl "$W/site/pl" "$R" 1 plain > /dev/null 2> "$W/err"
check 'perms without a final newline: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check '... its last line sets the mode' eq "$(mode "$R/etc/pl.conf")" '600 0:0'
echo '0755 etc/init.d/pl' > "$W/site/pl/perms"
mkroot "$R"
mod_apply "$W/r" pl "$W/site/pl" "$R" 1 > /dev/null 2> "$W/err"
check 'without plain the exec bit still counts: 0755' eq "$(mode "$R/etc/pl.conf")" '755 0:0'

t apply-weird-value
fresh_site
R=$W/root
mkroot "$R"
mkrecs "$W/r" "[module alpha]
who = b&o\\b \"x\" #1 | / = it's \\1 \\n &"
mod_apply "$W/r" alpha "$FX/alpha" "$R" 1 2> "$W/err"
check 'rc 0' [ $? -eq 0 ]
printf '%s\n' "hi b&o\\b \"x\" #1 | / = it's \\1 \\n & at 198.51.100.10 on br0" > "$W/want"
check 'the rendered file is byte exact' cmp -s "$R/etc/alpha.conf" "$W/want" || { od -c "$R/etc/alpha.conf" | head -5; }
check 'render.sh got the same value in its environment' eq "$(sed -n 's/^OPT_who=//p' "$R/etc/alpha.env")" "b&o\\b \"x\" #1 | / = it's \\1 \\n &"

t apply-does-not-fetch
# a module's [fetch]es come with the base (mod_fetch_all, image.sh): mod_apply lays none
fresh_site
R=$W/root
mkroot "$R"
mkrecs "$W/r" '[module alpha]
who = bob'
mod_apply "$W/r" alpha "$FX/alpha" "$R" 1 2> "$W/err"
check 'a module with a [fetch]: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check 'no file at its to' not test -e "$R/usr/local/bin/tool"

t apply-dhcp-site
fresh_site
R=$W/root
mkroot "$R"
printf '[host]\nname = h\nip4 = dhcp\n[nic eth0]\nmac = 02:00:00:00:00:01\n[module alpha]\nwho = w\n' > "$W/d.conf"
sc_parse "$W/d.conf" > "$W/r"
mod_apply "$W/r" alpha "$FX/alpha" "$R" 1 2> "$W/err"
check 'no address, the first nic: rc 0' [ $? -eq 0 ]
check 'host.addr is empty, host.iface the nic' eq "$(cat "$R/etc/alpha.conf")" 'hi w at  on eth0'

# ------------------------------------------------------------------------------------------- apply refusals
t refusals
fresh_site
R=$W/root
refuse() { # WANT-ERE NAME: apply module NAME (site) into a fresh root; rc 2 and WANT on stderr
	mkroot "$R"
	mkrecs "$W/r" "[module $2]"
	mod_apply "$W/r" "$2" "$W/site/$2" "$R" 1 > /dev/null 2> "$W/err"
	_rc=$?
	[ "$_rc" -eq 2 ] && grep -Eq -- "$1" "$W/err" || { echo "    rc=$_rc"; sed 's/^/    err: /' "$W/err"; return 1; }
}
site p1 < /dev/null
mkdir -p "$W/site/p1/files/etc"
printf 'x {{nope}} y\n' > "$W/site/p1/files/etc/a b.conf"
printf '[module]\n' > "$W/site/p1/module.conf"
check 'an unknown placeholder names the file and the placeholder' refuse 'layer: files/etc/a b\.conf: unknown placeholder \{\{nope\}\}' p1
check '  and writes no half file' not test -e "$R/etc/a b.conf"
site p3 <<'EOF2'
[service ghost]
runlevel = default
EOF2
check 'a service with no init script' refuse 'layer: module p3: \[service ghost\]: /etc/init\.d/ghost is not an executable file' p3
mkdir -p "$W/site/p4/files/etc/init.d"
printf '[service s]\nrunlevel = boot\n' > "$W/site/p4/module.conf"
printf '#!/bin/sh\n' > "$W/site/p4/files/etc/init.d/s"
check 'an init script without the exec bit' refuse 'is not an executable file' p4
site p5 <<'EOF2'
[module]
EOF2
printf 'echo failing >&2\nexit 3\n' > "$W/site/p5/render.sh"
check 'a failing render.sh: rc 2 naming the module' refuse 'layer: module p5: render\.sh failed \(rc 3\)' p5
check '  the scratch script is gone' not test -e "$R/tmp/.render.sh"
check '  the dev/null it made is gone' not test -e "$R/dev/null"
mkroot "$R"
mknod "$R/dev/null" c 1 3
mkrecs "$W/r" '[module p5]'
mod_apply "$W/r" p5 "$W/site/p5" "$R" 1 > /dev/null 2>&1
check 'a dev/null the root had stays' test -c "$R/dev/null"
site p6 <<'EOF2'
[module]
EOF2
mkdir -p "$W/site/p6/files/etc"
printf 'x\n' > "$W/site/p6/files/etc/x"
printf '0600 etc/nothere\n' > "$W/site/p6/perms"
check 'a perms path that is not there' refuse 'perms: /etc/nothere is not in the staged root' p6
printf '0999 etc/x\n' > "$W/site/p6/perms"
check 'a perms mode that is not octal' refuse "perms: '0999' is not an octal mode" p6
rm "$W/site/p6/perms"
mkdir -p "$W/site/p7/files"
ln -s /etc "$W/site/p7/files/lnk"
printf '[module]\n' > "$W/site/p7/module.conf"
mkroot "$R"
mkrecs "$W/r" '[module p7]'
mod_apply "$W/r" p7 "$W/site/p7" "$R" 1 2> "$W/err"
check 'a symlink in files/ is copied as a link' eq "$(readlink "$R/lnk")" /etc

# ------------------------------------------------------------------------------------------- the base's fetches
# fetchfx: $W/cache holds alpha's pin and e1's tarball; site module e1 extracts one member of it (mode 0750)
fetchfx() {
	fresh_site
	R=$W/root
	mkroot "$R"
	cp "$FX/cache/$SHA" "$W/cache/$SHA"
	rm -rf "$W/tarsrc" && mkdir -p "$W/tarsrc/bin"
	printf 'the tool\n' > "$W/tarsrc/bin/t"
	tar -cf "$W/t.tar" -C "$W/tarsrc" bin/t
	TS=$(sha256sum "$W/t.tar" | cut -d' ' -f1)
	XS=$(sha256sum "$W/tarsrc/bin/t" | cut -d' ' -f1)
	cp "$W/t.tar" "$W/cache/$TS"
	site e1 <<EOF2
[fetch t]
url = https://example.invalid/t.tar
sha256 = $TS
to = /opt/bin/t
mode = 0750
extract = bin/t
extract-sha256 = $XS
EOF2
}

t fetch-all
fetchfx
mkdir -p "$R/usr/local/bin"
ln -s /etc/passwd "$R/usr/local/bin/tool"
mod_fetch_all "$R" "$MODS" "$W/cache" > "$W/out" 2> "$W/err"
check 'every module, enabled or not: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check 'nothing on stdout or stderr' test ! -s "$W/out" -a ! -s "$W/err"
check "an upstream module's pin is laid" eq "$(cat "$R/usr/local/bin/tool")" 'tool-v1'
check '  with its mode, owned 0:0' eq "$(mode "$R/usr/local/bin/tool")" '755 0:0'
check '  replacing a link there, not following it' not test -L "$R/usr/local/bin/tool"
check "  and the link's target is untouched" not grep -q 'tool-v1' /etc/passwd
check "a site module's extracted member is laid" eq "$(cat "$R/opt/bin/t")" 'the tool'
check '  with its mode, owned 0:0' eq "$(mode "$R/opt/bin/t")" '750 0:0'
check 'a parent it made is 0755 0:0' eq "$(mode "$R/opt/bin")" '755 0:0'

t fetch-all-miss
fetchfx
rm -f "$W/cache/$SHA"
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'a cache miss: rc 1' [ $? -eq 1 ]
check '  the cache-miss line' eq "$(cat "$W/err")" 'layer: module alpha: fetch tool: https://example.invalid/tool-1.0 is not in the cache'
check '  and nothing laid at its to' not test -e "$R/usr/local/bin/tool"
fetchfx
printf 'tampered\n' > "$W/cache/$SHA"
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'a cache file that is not its sha: rc 1' [ $? -eq 1 ]
check '  the message' eq "$(cat "$W/err")" "layer: module alpha: fetch tool: $W/cache/$SHA does not match sha256 $SHA"
check '  and nothing laid at its to' not test -e "$R/usr/local/bin/tool"
fetchfx
sed "s/^extract-sha256 = .*/extract-sha256 = $SHA/" "$W/site/e1/module.conf" > "$W/mc" && cat "$W/mc" > "$W/site/e1/module.conf"
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'an extract-sha256 mismatch: rc 1' [ $? -eq 1 ]
check '  the message' grep -qx 'layer: module e1: fetch t: bin/t does not match extract-sha256 .*' "$W/err"
check '  and nothing laid at its to' not test -e "$R/opt/bin/t"
sed "s/^extract = .*/extract = bin\/none/" "$W/site/e1/module.conf" > "$W/mc" && cat "$W/mc" > "$W/site/e1/module.conf"
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'a member that is not in the tar: rc 1' [ $? -eq 1 ]
check '  the message' grep -qx "layer: module e1: fetch t: bin/none is not in $W/cache/$TS" "$W/err"

t fetch-all-refused
fetchfx
site bad <<'EOF2'
[bogus]
EOF2
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'a module.conf refused: rc 2' [ $? -eq 2 ]
check '  naming it' grep -q 'bad/module.conf: \[bogus\]: unknown section' "$W/err"
check '  before any file is laid (alpha sorts before it)' not test -e "$R/usr/local/bin/tool"
fetchfx
site alpha < /dev/null
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'a site module named like an upstream one: rc 2' [ $? -eq 2 ]
check '  the message' eq "$(cat "$W/err")" 'layer: modules/alpha: an upstream module has this name'
check '  and nothing laid' not test -e "$R/usr/local/bin/tool"
fetchfx
mod_fetch_all / "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'the root /: rc 2' [ $? -eq 2 ]
check '  nothing laid on the container' not test -e /usr/local/bin/tool

t fetch-all-dup
# every module's [fetch] is laid, so a `to` is unique across every module, upstream's and the site's own
fetchfx
site e2 <<'EOF2'
[fetch other]
url = https://example.invalid/other
sha256 = 0000000000000000000000000000000000000000000000000000000000000000
to = /usr/local/bin/tool
EOF2
mod_fetch_all "$R" "$MODS" "$W/cache" > "$W/out" 2> "$W/err"
check 'two modules fetch to one path: rc 2' [ $? -eq 2 ]
check '  the line names both and the path' eq "$(cat "$W/err")" 'layer: modules alpha and e2 both fetch to /usr/local/bin/tool'
check '  nothing laid, not even the pins that do not clash' test ! -e "$R/usr/local/bin/tool" -a ! -e "$R/opt/bin/t"
fetchfx
cat >> "$W/site/e1/module.conf" <<EOF2
[fetch t2]
url = https://example.invalid/t2
sha256 = $TS
to = /opt/bin/t
EOF2
mod_fetch_all "$R" "$MODS" "$W/cache" > /dev/null 2> "$W/err"
check 'one module fetches to one path twice: rc 2' [ $? -eq 2 ]
check '  the line' eq "$(cat "$W/err")" 'layer: module e1 fetches to /opt/bin/t twice'
check '  nothing laid' test ! -e "$R/usr/local/bin/tool" -a ! -e "$R/opt/bin/t"

t pins
fetchfx
mod_pins "$MODS" > "$W/out" 2> "$W/err"
check 'mod_pins: rc 0, silent' eq "$?:$(cat "$W/err")" '0:'
check "  every module's pin: MODULE FETCH TO SHA256 MODE, the member's sha256 when it extracts one" eq "$(cat "$W/out")" "$(printf 'alpha\ttool\t/usr/local/bin/tool\t%s\t755\ne1\tt\t/opt/bin/t\t%s\t750' "$SHA" "$XS")"
site e3 <<'EOF2'
[fetch d]
url = https://example.invalid/d
sha256 = 1111111111111111111111111111111111111111111111111111111111111111
to = /opt/d
EOF2
check '  a fetch without mode: 644' eq "$(mod_pins "$MODS" | tail -n 1)" "$(printf 'e3\td\t/opt/d\t%s\t644' 1111111111111111111111111111111111111111111111111111111111111111)"
site e3 <<'EOF2'
[fetch d]
url = https://example.invalid/d
sha256 = 1111111111111111111111111111111111111111111111111111111111111111
to = /usr/local/bin/tool
EOF2
mod_pins "$MODS" > "$W/out" 2> "$W/err"
check '  two fetches to one path: rc 2, the line, nothing on stdout' eq "$?:$(cat "$W/err"):$(cat "$W/out")" '2:layer: modules alpha and e3 both fetch to /usr/local/bin/tool:'

t pins-check
# mod_pins_check ROOT MODS: what mod_fetch_all lays, judged (check.sh class 3, layer_checks (e))
fetchfx
mod_fetch_all "$R" "$MODS" "$W/cache" 2> "$W/err"
check 'fixture: the pins are laid' [ $? -eq 0 ]
mod_pins_check "$R" "$MODS" > "$W/out" 2> "$W/err"
check 'every pin in place: rc 0, silent' eq "$?:$(cat "$W/out")$(cat "$W/err")" '0:'
cp -a "$R" "$W/r0"
pcn() { # pcn: mod_pins_check on $R, its rc and stdout as "RC:LINES"
	mod_pins_check "$R" "$MODS" > "$W/out" 2> "$W/err"
	echo "$?:$(cat "$W/out")"
}
echo other > "$R/usr/local/bin/tool"
check 'a replaced file: rc 1 and its line' eq "$(pcn)" "1:module alpha: fetch tool: /usr/local/bin/tool is not the pinned $SHA"
rm -rf "$R" && cp -a "$W/r0" "$R"
chmod 0700 "$R/opt/bin/t"; chown 1:1 "$R/opt/bin/t"
check 'another mode and owner: the line' eq "$(pcn)" '1:module e1: fetch t: /opt/bin/t is 1:1:700, not 0:0:750'
rm -rf "$R" && cp -a "$W/r0" "$R"
rm -f "$R/opt/bin/t"
check 'a missing file: the line' eq "$(pcn)" '1:module e1: fetch t: /opt/bin/t is missing'
rm -rf "$R" && cp -a "$W/r0" "$R"
cp "$R/opt/bin/t" "$W/t.host"
rm -f "$R/opt/bin/t" && ln -s "$W/t.host" "$R/opt/bin/t"
check 'a link to a file with the right bytes: the line' eq "$(pcn)" '1:module e1: fetch t: /opt/bin/t is a link'
rm -rf "$R" && cp -a "$W/r0" "$R"
mkdir -p "$W/hostopt/bin" && cp -a "$R/opt/bin/t" "$W/hostopt/bin/t"
rm -rf "$R/opt" && ln -s "$W/hostopt" "$R/opt"
check 'a parent that leads out of the root: the line' eq "$(pcn)" '1:module e1: fetch t: /opt/bin/t sits under a link out of the root'
rm -rf "$R" && cp -a "$W/r0" "$R"
mkdir -p "$R/m/up" "$W/hostmods"
cp -a "$FX/alpha" "$R/m/up/alpha"
ln -s "$W/hostmods" "$R/m/site"
mod_pins_check "$R" "$R/m/up
$R/m/site" > "$W/out" 2> "$W/err"
check 'a modules dir in the root that leads out of it: rc 1' [ $? -eq 1 ]
check '  the line' eq "$(cat "$W/out")" "modules: /m/site is a link or sits under one out of the root"
rm -f "$R/m/site" && mkdir -p "$R/m/site/x"
ln -s "$FX/alpha/module.conf" "$R/m/site/x/module.conf"
mod_pins_check "$R" "$R/m/up
$R/m/site" > "$W/out" 2> "$W/err"
check 'a module.conf that is a link: rc 1' [ $? -eq 1 ]
check '  the line' eq "$(cat "$W/out")" "module x: /m/site/x/module.conf is a link"
rm -rf "$R" && cp -a "$W/r0" "$R"
site e2 <<'EOF2'
[fetch other]
url = https://example.invalid/other
sha256 = 0000000000000000000000000000000000000000000000000000000000000000
to = /opt/bin/t
EOF2
mod_pins_check "$R" "$MODS" > "$W/out" 2> "$W/err"
check 'two fetches to one path: rc 2, the line on stderr' eq "$?:$(cat "$W/err")" '2:layer: modules e1 and e2 both fetch to /opt/bin/t'

# ------------------------------------------------------------------------------------------- beta: the escapes
t beta-escape
fresh_site
R=$W/root
mkroot "$R"
mkrecs "$W/r" '[module beta]'
mod_apply "$W/r" beta "$FX/beta" "$R" 1 > "$W/out" 2> "$W/err"
check 'the first apply (files, then render.sh) ends rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check "render.sh's /escape landed inside the staged root" test -f "$R/escape"
check '  and not on the container' not test -e /escape
check 'the staged etc is now a link out' test -L "$R/etc"
check 'dev/null is not a regular file after the run' not test -f "$R/dev/null"
check 'the scratch script is gone' not test -e "$R/tmp/.render.sh"
mod_apply "$W/r" beta "$FX/beta" "$R" 1 > "$W/out" 2> "$W/err"
check 'a second apply, writing through the planted link: rc 2' [ $? -eq 2 ]
check '  the message' eq "$(cat "$W/err")" 'layer: /etc/beta.conf is outside the staged root'
check "the container's /etc/beta.conf does not exist" not test -e /etc/beta.conf
check "the container's /escape does not exist" not test -e /escape
check 'the staged escape file holds what render.sh wrote' eq "$(cat "$R/escape")" escaped

# ------------------------------------------------------------------------------------------- checks
t checks
fresh_site
R=$W/root
mkroot "$R"
printf 'k = v\n' > "$R/etc/k.conf"
site ck <<'EOF2'
[option o]
default = dv
EOF2
cat > "$W/site/ck/checks.sh" <<'EOF2'
checks() {
	has "$R/etc/k.conf" '^k = v$' || fail "k.conf lacks k"
	has "$R/etc/k.conf" '^nope$' > /dev/null || fail "no nope, o=$OPT_o, M=${M##*/}"
	printf 'z\ny\n' | while read -r l; do fail "from a pipeline: $l"; done
}
EOF2
mkrecs "$W/r" '[module ck]'
mod_checks "$W/r" ck "$W/site/ck" "$R" > "$W/out"
check 'a fail: rc 1' [ $? -eq 1 ]
check 'the line carries the module label' grep -qx 'check: FAIL module ck: no nope, o=dv, M=ck' "$W/out"
check 'a fail in a pipeline still counts' grep -qx 'check: FAIL module ck: from a pipeline: y' "$W/out"
check 'a passing has prints nothing' not grep -q 'k.conf' "$W/out"
mod_checks "$W/r" ck "$W/site/ck" "$R" site > "$W/out"
check 'with LABEL site: rc 1' [ $? -eq 1 ]
check 'the line carries the label' grep -qx 'check: FAIL site: no nope, o=dv, M=ck' "$W/out"
check 'the default label is gone' not grep -q 'module ck' "$W/out"
printf 'checks() { :; }\n' > "$W/site/ck/checks.sh"
mod_checks "$W/r" ck "$W/site/ck" "$R" > "$W/out"
check 'checks with no fail: rc 0' [ $? -eq 0 ]
rm "$W/site/ck/checks.sh"
mod_checks "$W/r" ck "$W/site/ck" "$R" > "$W/out"
check 'no checks.sh: rc 0' [ $? -eq 0 ]
printf 'x=1\n' > "$W/site/ck/checks.sh"
mod_checks "$W/r" ck "$W/site/ck" "$R" > "$W/out"
check 'a checks.sh without a checks function: rc 1' [ $? -eq 1 ]
# the site's own dir (its checks.sh), with no module.conf: run with M=the dir and no options
mkdir -p "$W/sitedir"
rm -f "$W/sitedir/module.conf"
printf 'checks() { [ -z "${OPT_o+x}" ] || fail "an option"; [ "$OPT__epoch" = 0 ] || fail "no epoch"; [ "${M##*/}" = sitedir ] || fail "M=$M"; fail "ran"; }\n' > "$W/sitedir/checks.sh"
mod_checks "$W/r" site "$W/sitedir" "$R" site > "$W/out"
check 'a dir without module.conf: rc 1 from its own fail' [ $? -eq 1 ]
check 'a dir without module.conf: runs with M=the dir, no options, OPT__epoch' eq "$(cat "$W/out")" 'check: FAIL site: ran'

# ------------------------------------------------------------------------------------------- fix round 1
t render-leftovers
fresh_site
R=$W/root
mkroot "$R"
site bg <<'EOF2'
[module]
EOF2
printf '( sleep 2; echo late > /late ) > /dev/null 2>&1 < /dev/null &\n' > "$W/site/bg/render.sh"
mkrecs "$W/r" '[module bg]'
mod_apply "$W/r" bg "$W/site/bg" "$R" 1 > /dev/null 2> "$W/err"
check 'a render.sh that leaves a child running: rc 2' [ $? -eq 2 ]
check '  naming the module' grep -q 'layer: module bg: render.sh left processes running' "$W/err"
"$SLEEP_BIN" 3
check 'the child never wrote after the return' not test -e "$R/late"
check 'no process keeps the staged root' eq "$(for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2> /dev/null)" = "$R" ] && echo "$p"; done)" ''

t render-nested-chroot
fresh_site
R=$W/root
mkroot "$R"
site nc <<'EOF2'
[module]
EOF2
cat > "$W/site/nc/render.sh" <<'EOF2'
mkdir -p /usr/lib; cp /bin/busybox /usr/busybox; cp /lib/ld-musl-*.so.1 /usr/lib/
chroot /usr /busybox sh -c '/busybox sleep 2; echo late > /late' > /dev/null 2>&1 < /dev/null &
sleep 0.3
EOF2
mkrecs "$W/r" '[module nc]'
mod_apply "$W/r" nc "$W/site/nc" "$R" 1 > /dev/null 2> "$W/err"
check 'a child that chroots again into a subdir: rc 2' [ $? -eq 2 ]
check '  naming the module' grep -q 'layer: module nc: render.sh left processes running' "$W/err"
"$SLEEP_BIN" 3
check 'it never wrote after the return' not test -e "$R/usr/late"

t render-chain
fresh_site
R=$W/root
mkroot "$R"
site ch <<'EOF2'
[module]
EOF2
cat > "$W/site/ch/render.sh" <<'EOF2'
cat > /hop.sh <<'EOH'
echo x >> /hops
[ "$1" -lt 6000 ] && sh /hop.sh $(($1 + 1)) > /dev/null 2>&1 < /dev/null &
EOH
sh /hop.sh 0 > /dev/null 2>&1 < /dev/null &
sleep 0.3
EOF2
mkrecs "$W/r" '[module ch]'
mod_apply "$W/r" ch "$W/site/ch" "$R" 1 > /dev/null 2> "$W/err"
check 'a chain of short-lived processes: rc 2' [ $? -eq 2 ]
a=$(wc -l < "$R/hops")
"$SLEEP_BIN" 1
check 'the chain stopped: no new hop after the return' eq "$(wc -l < "$R/hops")" "$a"

t render-root-slash
fresh_site
mkrecs "$W/r" '[module alpha]
who = bob'
mod_apply "$W/r" alpha "$FX/alpha" / 1 > /dev/null 2> "$W/err"
check 'a ROOT that is /: rc 2' [ $? -eq 2 ]
check '  refused' grep -q 'the staged root is /, refused' "$W/err"
check '  nothing written' not test -e /etc/alpha.conf
mod_apply "$W/r" alpha "$FX/alpha" "/./" 1 > /dev/null 2>&1
check 'the same through a spelling of /' [ $? -eq 2 ]

t render-proc-unreadable
fresh_site
R=$W/root
mkroot "$R"
site bg2 <<'EOF2'
[module]
EOF2
printf 'echo hi > /etc/ran
' > "$W/site/bg2/render.sh"
mkrecs "$W/r" '[module bg2]'
TW_PROCFS=$W/noproc mod_apply "$W/r" bg2 "$W/site/bg2" "$R" 1 > /dev/null 2> "$W/err"
check 'an unreadable proc dir fails closed: rc 2' [ $? -eq 2 ]
check '  and render.sh did not run' not test -e "$R/etc/ran"

t binary-file
fresh_site
R=$W/root
mkroot "$R"
mkdir -p "$W/site/bin/files/usr/lib"
printf '[module]\n' > "$W/site/bin/module.conf"
printf '\177ELF\000\001{{x}}\002\000\377x\n\000tail' > "$W/site/bin/files/usr/lib/blob"
mkrecs "$W/r" '[module bin]'
mod_apply "$W/r" bin "$W/site/bin" "$R" 1 2> "$W/err"
check 'a binary with {{x}} and NULs: rc 0' [ $? -eq 0 ]
check 'it is copied byte for byte' cmp -s "$W/site/bin/files/usr/lib/blob" "$R/usr/lib/blob"

t stdin-kept
fresh_site
mkdir -p "$W/site/rd"
printf '[module]\n' > "$W/site/rd/module.conf"
printf 'cat > /dev/null\n' > "$W/site/rd/render.sh"
printf 'checks() { cat > /dev/null; }\n' > "$W/site/rd/checks.sh"
mkrecs "$W/r" '[module rd]'
n=0 c=0
printf 'one\ntwo\nthree\n' | {
	while read -r x; do
		mkroot "$W/rr$n"
		mod_apply "$W/r" rd "$W/site/rd" "$W/rr$n" 1 && mod_checks "$W/r" rd "$W/site/rd" "$W/rr$n" && echo "$x" >> "$W/done"
		n=$((n + 1))
	done
}
check 'render.sh and checks.sh do not eat the caller stdin: all 3 lines looped' eq "$(wc -l < "$W/done")" 3

t checks-abort
fresh_site
R=$W/root
mkroot "$R"
mkdir -p "$W/site/ca"
printf '[module]\n' > "$W/site/ca/module.conf"
mkrecs "$W/r" '[module ca]'
abort_case() { # DESC BODY-of-checks.sh
	printf '%s\n' "$2" > "$W/site/ca/checks.sh"
	mod_checks "$W/r" ca "$W/site/ca" "$R" > "$W/out" 2>/dev/null
	_rc=$?
	[ "$_rc" -eq 1 ] && grep -Eq '^check: FAIL module ca: (checks.sh exited [0-9]+|checks.sh defines no checks function)$' "$W/out" || { echo "    rc=$_rc"; cat "$W/out"; return 1; }
}
check 'a syntax error in checks.sh' abort_case x 'checks() {
	if [ 1 = 1 ]; then fail x
}'
check 'a checks that aborts on set -u' abort_case x 'checks() { set -u; : "$nosuchvar"; fail never; }'
check 'a checks that exits 1' abort_case x 'checks() { exit 1; }'
# shellcheck disable=SC2317
checks() { :; }
check 'a checks function of the caller is not run in place of the module one' abort_case x 'x=1'
unset -f checks
printf '#!/bin/sh\nexit 0\n' > "$T/bin/checks"; chmod +x "$T/bin/checks"; hash -r
check 'a checks binary on PATH does not count' abort_case x 'x=1'
rm "$T/bin/checks"; hash -r

t defaults
fresh_site
site df <<'EOF2'
[option p]
default = a|b
[option q]
list = yes
default = c|d
default = e
[option r]
EOF2
mkrecs "$W/r" '[module df]'
eval "$(mod_env "$W/r" df "$W/site/df/module.conf" 0)"
check 'a non-list default keeps its |' eq "$OPT_p" 'a|b'
check 'a list default keeps a | inside a value' eq "$OPT_q" 'c|d
e'
check 'an option without default is empty' eq "$OPT_r" ''
site df2 <<'EOF2'
[option p]
default = a
default = b
EOF2
mod_records df2 "$W/site/df2" > /dev/null 2> "$W/err"
check 'two defaults on a non-list option: rc 2' [ $? -eq 2 ]
check '  naming the module.conf, option and key' grep -q 'df2/module.conf: module df2: \[option p\] default: given twice' "$W/err"

t fetch-whitespace
fresh_site
for k in to version; do
	{
		printf '[fetch f]\nurl = u\nsha256 = %s\n' "$SHA"
		[ "$k" = to ] && printf 'to = /opt/a b\n' || printf 'to = /opt/a\nversion = 1 2\n'
	} > "$W/mc"
	site "ws$k" < "$W/mc"
	mod_records "ws$k" "$W/site/ws$k" > /dev/null 2> "$W/err"
	check "a space in $k: rc 2" [ $? -eq 2 ]
	check "  naming the file, fetch and key ($k)" grep -q "ws$k/module.conf: \[fetch f\] $k: '.*' holds whitespace" "$W/err"
done


# ------------------------------------------------------------------------------------------- the upstream modules
# samba, nfs, beszel, smartd, syslog-remote, vm-backup (modules/), applied with an example site's options (R171): the active
# lines the image had before they were modules.
t upstream
UM=$T/um
fx_modules "$UM"
EP=1760000000
KEYPUB='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFullSiteKeyOneFullSiteKeyOneFullSiteKeyOneF'
D1='/dev/disk/by-id/ata-EXAMPLE_DISK_SERIAL1 -d removable -n standby,48,q -s L/../10/./02'
D2='/dev/disk/by-id/ata-EXAMPLE_DISK_SERIAL2 -d removable -n standby,48,q -s L/../24/./02'
CRON_WANT=$(printf '30\t1\t*\t*\t*\t/usr/local/sbin/tower-vm-backup nvme/vms/vm1/disk0 hdd/backups/vms/vm1/disk0; /usr/local/sbin/tower-vm-backup nvme/vms/vm3/disk0 hdd/backups/vms/vm3/disk0; /usr/local/sbin/tower-vm-backup '"'"'nvme/vms/win 11/disk0'"'"' '"'"'hdd/backups/vms/win 11/disk0'"'"'')
# active FILE: the non-comment, non-blank lines, whitespace collapsed to one space and trimmed
active() { awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); gsub(/[ \t]+/, " ") } /^#/ || $0 == "" { next } { print }' "$1"; }
fresh_site
UR=$W/up
UMODS="$UM $W/site"
mkroot "$UR"
printf 'root:x:0:\nusers:x:100:\n' > "$UR/etc/group"
mkdir -p "$UR/etc/init.d" "$UR/etc/crontabs"
cp "$ROOT/tests/fixtures/samba/init.d-samba" "$UR/etc/init.d/samba"
touch "$UR/etc/init.d/smartd"
fx_smartd "$UR"
chmod 0755 "$UR/etc/init.d/samba" "$UR/etc/init.d/smartd"
printf '# the base smartd.conf: comments only\n# a second comment\n' > "$UR/etc/smartd.conf"
printf '0 4 1 * * /usr/local/sbin/tower-stick-check\n' > "$UR/etc/crontabs/root"
chmod 0600 "$UR/etc/crontabs/root"
mkrecs "$W/ur" "[module samba]
account = smbuser:1002
[module nfs]
[module beszel]
listen = 198.51.100.10:45876
key = $KEYPUB
[module smartd]
device = $D1
device = $D2
[module syslog-remote]
to = 198.51.100.23:514
[module vm-backup]
replica = nvme/vms/vm1/disk0 -> hdd/backups/vms/vm1/disk0
replica = nvme/vms/vm3/disk0 -> hdd/backups/vms/vm3/disk0
replica = nvme/vms/win 11/disk0 -> hdd/backups/vms/win 11/disk0"
for m in samba nfs beszel smartd syslog-remote vm-backup; do
	mod_apply "$W/ur" "$m" "$UM/$m" "$UR" "$EP" > "$W/out" 2> "$W/err"
	check "mod_apply $m with an example site's options: rc 0" [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
done
check 'every module resolves from the upstream dir' eq "$(mod_resolve "$W/ur" "$UMODS" | cut -f1 | tr '\n' ' ')" 'samba nfs beszel smartd syslog-remote vm-backup '
mod_resolve "$W/ur" "$UMODS" > "$W/uml"
check 'the packages the modules add' eq "$(mod_packages "$W/uml" | tr '\n' ' ')" 'nfs-utils samba-common-tools samba-server samba-server-openrc '

# samba
check 'smb.conf: interfaces = br0 198.51.100.10' has "$UR/etc/samba/smb.conf" '^interfaces = br0 198\.51\.100\.10$'
check 'smb.conf: no placeholder left' not grep -q '{{' "$UR/etc/samba/smb.conf"
check 'smb.conf: its comments name no host' not grep -Ew 'hv1|br0|smbuser|198\.51\.100\.10' "$UM/samba/files/etc/samba/smb.conf"
check 'passwd has the smbuser line' eq "$(grep '^smbuser:' "$UR/etc/passwd")" 'smbuser:x:1002:100:smbuser:/dev/null:/sbin/nologin'
check 'shadow has the smbuser line (epoch / 86400)' eq "$(grep '^smbuser:' "$UR/etc/shadow")" "smbuser:!:$((EP / 86400)):0:99999:7:::"
check 'init.d/samba carries the guard' grep -q 'mountpoint -q /mnt/hdd ' "$UR/etc/init.d/samba"
check 'samba is in no runlevel' eq "$(find "$UR/etc/runlevels" -name samba | wc -l)" 0
# nfs
check 'conf.d/nfs: -H the host address' eq "$(grep '^OPTS_RPC_NFSD=' "$UR/etc/conf.d/nfs")" 'OPTS_RPC_NFSD="8 -N 3 -H 198.51.100.10"'
check 'conf.d/nfs: mountd v2/v3 off' eq "$(grep '^OPTS_RPC_MOUNTD=' "$UR/etc/conf.d/nfs")" 'OPTS_RPC_MOUNTD="-N 2 -N 3"'
check 'init.d/nfs keeps its mode' eq "$(mode "$UR/etc/init.d/nfs")" '755 0:0'
# beszel
check 'conf.d/beszel-agent: KEY and LISTEN only (hub-initiated SSH)' eq "$(active "$UR/etc/conf.d/beszel-agent")" "KEY=\"$KEYPUB\"
LISTEN=\"198.51.100.10:45876\""
check 'init.d/beszel-agent parses' sh -n "$UR/etc/init.d/beszel-agent"
check 'init.d/beszel-agent is an openrc-run script' eq "$(sed -n 1p "$UR/etc/init.d/beszel-agent")" '#!/sbin/openrc-run'
check 'beszel-agent is in the default runlevel' eq "$(readlink "$UR/etc/runlevels/default/beszel-agent")" /etc/init.d/beszel-agent
check 'the fetch record is the pin (version, target, tarball sha, binary sha)' eq "$(mod_records beszel "$UM/beszel" | grep '^fetch ')" \
	'fetch beszel-agent 0.21.2 /usr/local/bin/beszel-agent 0359a4c3b9d800ba865b2be4081c7f0df8ba29a8c5c0ac76e72f490f28496909 1f6533d1251d5073c52a34749418eadcbd033db0d7945b73b6c4fa2a54f10ff2'
check 'the fetch keeps the checksums URL beside the pin' grep -q '^checksums = https://github.com/henrygd/beszel/releases/download/v0.21.2/beszel_0.21.2_checksums.txt$' "$UM/beszel/module.conf"
# source conf.d + init.d the way openrc-run does (conf.d first), with stubbed OpenRC helpers
(
	need() { echo "need $*"; }
	after() { echo "after $*"; }
	use() { echo "use $*"; }
	before() { echo "before $*"; }
	want() { echo "want $*"; }
	provide() { echo "provide $*"; }
	keyword() { :; }
	checkpath() { echo "checkpath $*"; }
	ebegin() { :; }; eend() { :; }; einfo() { :; }; ewarn() { :; }; eerror() { :; }
	RC_SVCNAME=beszel-agent
	unset KEY LISTEN
	. "$UR/etc/conf.d/beszel-agent"
	. "$UR/etc/init.d/beszel-agent"
	{
		echo "command=$command"
		echo "command_background=${command_background:-}"
		echo "supervisor=$supervisor"
		echo "command_user=$command_user"
		echo "output_logger=$output_logger"
		echo "error_logger=$error_logger"
		echo "respawn=$respawn_delay/$respawn_max/$respawn_period"
		depend
		type start_pre > /dev/null 2>&1 && start_pre
		env | grep -E '^(KEY|LISTEN|SMART_DEVICES)=' | sed 's/^KEY=.*/KEY=set/' | sort
		echo "rc: start_pre"
		for L in 127.0.0.1:0080 127.0.0.1:1023 127.0.0.1:80 127.0.0.1:x 127.0.0.1:1024; do
			(LISTEN=$L; start_pre > /dev/null 2>&1; echo "port $L rc $?")
		done
		(KEY=; start_pre > /dev/null 2>&1; echo "nokey rc $?")
	} > "$W/beszel.out"
)
check 'command=/usr/local/bin/beszel-agent' grep -qxF 'command=/usr/local/bin/beszel-agent' "$W/beszel.out"
check 'supervised by supervise-daemon, no command_background' grep -qxF 'supervisor=supervise-daemon' "$W/beszel.out"
check '...not backgrounded by the script' grep -qxF 'command_background=' "$W/beszel.out"
check 'runs as the unprivileged account' grep -qxF 'command_user=beszel:beszel' "$W/beszel.out"
check 'output and errors go to syslog under the tag beszel-agent' eq "$(grep -c '^\(output\|error\)_logger=logger -t beszel-agent ' "$W/beszel.out")" 2
# the agent writes every line to stderr, its level in it: none is a syslog error
check '...both at daemon.info' eq "$(grep -c '^\(output\|error\)_logger=logger -t beszel-agent -p daemon\.info$' "$W/beszel.out")" 2
check 'respawn: 5 s delay, 10 in 300 s' grep -qxF 'respawn=5/10/300' "$W/beszel.out"
check 'depend: use logger' grep -qxF 'use logger' "$W/beszel.out"
check 'checkpath: the data dir owned by beszel, 0700' grep -qxF 'checkpath --directory --owner beszel:beszel --mode 0700 /var/lib/beszel-agent' "$W/beszel.out"
check 'SMART is off (SMART_DEVICES set, empty)' grep -qxF 'SMART_DEVICES=' "$W/beszel.out"
check 'a port below 1024 is refused' eq "$(grep -c '^port 127.0.0.1:\(0080\|1023\|80\|x\) rc 1$' "$W/beszel.out")" 4
check 'port 1024 is accepted' grep -qxF 'port 127.0.0.1:1024 rc 0' "$W/beszel.out"
check 'no KEY is refused' grep -qxF 'nokey rc 1' "$W/beszel.out"
check 'depend: need net' grep -qxF 'need net' "$W/beszel.out"
check 'depend: after tower-state' grep -qxF 'after tower-state' "$W/beszel.out"
check 'KEY reaches the daemon environment' grep -qxF 'KEY=set' "$W/beszel.out"
check 'LISTEN reaches the daemon environment' grep -qxF 'LISTEN=198.51.100.10:45876' "$W/beszel.out"
# the build-time check on the rendered conf.d: the root as built passes, a port below 1024 or with a leading zero fails
mod_checks "$W/ur" beszel "$UM/beszel" "$UR" > "$W/bc.out"
bc_rc=$?
check 'checks.sh passes the example site (port 45876): rc 0, silent' eq "$bc_rc:$(cat "$W/bc.out")" '0:'
for P in 1023 80 0080 x 1024; do
	rm -rf "$W/bsz_root" && mkroot "$W/bsz_root" && cp -a "$UR/etc/." "$W/bsz_root/etc/" && cp -a "$UR/usr/." "$W/bsz_root/usr/" 2> /dev/null
	sed -i "s|^LISTEN=.*|LISTEN=\"198.51.100.10:$P\"|" "$W/bsz_root/etc/conf.d/beszel-agent"
	mod_checks "$W/ur" beszel "$UM/beszel" "$W/bsz_root" > "$W/bc.out"
	bc_rc=$?
	case $P in 1024) _want=0 ;; *) _want=1 ;; esac
	check "checks.sh: LISTEN port $P: rc $_want" eq "$bc_rc" "$_want"
	[ "$_want" = 0 ] || check "checks.sh: LISTEN port $P: says why" grep -q 'conf.d/beszel-agent: LISTEN' "$W/bc.out"
done
check 'passwd has the beszel line' eq "$(grep '^beszel:' "$UR/etc/passwd")" 'beszel:x:870:870:beszel-agent:/dev/null:/sbin/nologin'
check 'shadow has the locked beszel line' eq "$(grep '^beszel:' "$UR/etc/shadow")" "beszel:!:$((EP / 86400)):0:99999:7:::"
check 'group has beszel' eq "$(grep '^beszel:' "$UR/etc/group")" 'beszel:x:870:'
# smartd
check 'smartd.conf: the two device lines, after the base comments' eq "$(active "$UR/etc/smartd.conf")" "$D1
$D2"
check 'smartd.conf: the base comment lines are kept' eq "$(grep -c '^#' "$UR/etc/smartd.conf")" 2
check 'smartd.conf: no DEVICESCAN, devices by /dev/disk/by-id' eq "$(active "$UR/etc/smartd.conf" | grep -vc '^/dev/disk/by-id/')" 0
check 'smartd.conf: every device line has -d removable (a missing disk must not stop smartd)' eq "$(active "$UR/etc/smartd.conf" | grep -vc -- ' -d removable ')" 0
check 'conf.d/smartd: smartd stays up with no device present' eq "$(active "$UR/etc/conf.d/smartd")" 'command_args="-q never"'
check 'smartd is in the default runlevel' eq "$(readlink "$UR/etc/runlevels/default/smartd")" /etc/init.d/smartd
# syslog-remote
check 'conf.d/syslog: 4096 KiB x 9 rotations, -R the log store, the local file kept (-L), after tower-state' eq "$(active "$UR/etc/conf.d/syslog")" 'SYSLOGD_OPTS="-t -s 4096 -b 9 -R 198.51.100.23:514 -L"
rc_after="tower-state"'
check 'syslog gets no runlevel link from the module' not test -e "$UR/etc/runlevels/default/syslog"
# vm-backup
check "crontab: today's tower-vm-backup line, byte for byte (a path with a space single-quoted)" eq "$(grep 'tower-vm-backup' "$UR/etc/crontabs/root" | grep -v '^#')" "$CRON_WANT"
check 'crontab: the file keeps its mode' eq "$(mode "$UR/etc/crontabs/root")" '600 0:0'
check 'crontab: the stick check line is still there' grep -qF 'tower-stick-check' "$UR/etc/crontabs/root"
# a filesystem's replica before the replicas under it, whatever the order given: one of those makes the dataset above its
# own, plain, and the filesystem's stream is then refused there; the rest keep their order
# vborder REPLICA…: the DSTs of the line render.sh writes for them, in its order
vborder() { (
	rm -rf "$W/vbo"; mkdir -p "$W/vbo/etc/crontabs"
	LAYER=$W/vbo OPT_replica=$(printf '%s\n' "$@") sh "$UM/vm-backup/render.sh" || exit
	sed -n 's/^30\t1\t\*\t\*\t\*\t//p' "$W/vbo/etc/crontabs/root" | tr ';' '\n' | sed "s/^.*tower-vm-backup [^ ]* //" | tr '\n' ' '
); }
check 'crontab: a DST after the DSTs above it' eq \
	"$(vborder 'p/z -> h/z' 'p/b/x/y -> h/b/x/y' 'p/a -> h/a' 'p/b/x -> h/b/x' 'p/b -> h/b' 'p/b/w -> h/b/w')" 'h/z h/b h/b/x h/b/x/y h/a h/b/w '
check 'crontab: given that way already: as given' eq "$(vborder 'p/b -> h/b' 'p/b/x -> h/b/x' 'p/a -> h/a')" 'h/b h/b/x h/a '
check 'crontab: a name that only begins like another is not above it' eq "$(vborder 'p/bb -> h/bb' 'p/b.x/y -> h/b.x/y' 'p/b -> h/b')" 'h/bb h/b.x/y h/b '
# vm_backups_paired FILE: every tower-vm-backup call copies nvme/vms/<vm>/disk0 to hdd/backups/vms/<vm>/disk0, the
# same <vm> (quotes dropped: a name may hold a space); a BRE, for its back-reference
vm_backups_paired() {
	! grep -o 'tower-vm-backup [^;]*' "$1" | tr -d "'" |
		grep -v '^tower-vm-backup nvme/vms/\([^/]*\)/disk0 hdd/backups/vms/\1/disk0 *$'
}
check 'crontab: every tower-vm-backup copies nvme/vms/<vm>/disk0 to hdd/backups/vms/<vm>/disk0' vm_backups_paired "$UR/etc/crontabs/root"
check 'crontab: every line has 6+ fields' eq "$(active "$UR/etc/crontabs/root" | awk 'NF < 6' | wc -l)" 0
mkdir -p "$UR/usr/sbin"
for b in rpc.nfsd rpc.mountd exportfs; do : > "$UR/usr/sbin/$b"; chmod 0755 "$UR/usr/sbin/$b"; done
for m in samba nfs beszel smartd syslog-remote vm-backup; do
	mod_checks "$W/ur" "$m" "$UM/$m" "$UR" > "$W/out"
	check "mod_checks $m on the applied root: rc 0" [ $? -eq 0 ]
	check "  and silent" test ! -s "$W/out"
done
# smartd's: smartd itself reads the rendered file, in the root, and never gets as far as a disk (smartd.disks). It
# reads no file with DEVICESCAN. smck CONF-LINES: mod_checks smartd on a root whose smartd.conf is the base's two
# comment lines and the lines (printf %b), with the options D1 and D2; its rc, its lines in $W/out
SR=$W/smartroot
mkroot "$SR" && fx_smartd "$SR"
smck() {
	rm -f "$SR/smartd.ran" "$SR/smartd.disks"
	printf '# one\n# two\n%b' "$1" > "$SR/etc/smartd.conf"
	mod_checks "$W/ur" smartd "$UM/smartd" "$SR" > "$W/out"
	echo $?
}
smbad() { echo "check: FAIL module smartd: smartd cannot read smartd.conf, and would watch no disk at all: $1"; }
check "smartd's checks: lines smartd reads: rc 0" eq "$(smck "$D1\n$D2\n"):$(cat "$W/out")" 0:
check '  smartd read them' eq "$(cat "$SR/smartd.ran")" '-q onecheck -c -'
check '  and went to no disk' test ! -e "$SR/smartd.disks"
check '  the root is as it was but for the stand-in' eq "$(cd "$SR" && ls -d smartd.* etc/smartd*)" "$(printf 'etc/smartd.conf\nsmartd.ran')"
check '  no final newline: rc 0' eq "$(smck "$D1\n$D2")" 0
check '  a last line that ends in a \, with a newline or none: rc 0' \
	eq "$(smck "$D1\n$D2\n/dev/x -a \\\\\n")$(smck "$D1\n$D2\n/dev/x -a \\\\")" 00
check '  a comment after a line, a DEFAULT line: rc 0' eq "$(smck "DEFAULT -a\n$D1\n$D2\n/dev/x -a # DEVICESCAN\n")" 0
check 'one wrong word in the second line: rc 1' eq "$(smck "$D1\n$D2\n$D2 -Z\n")" 1
check "  the line and smartd's reason, alone" eq "$(cat "$W/out")" \
	"$(smbad "File smartd.conf line 5 (drive ${D2%% *}): unknown Directive: -Z (line 5: $D2 -Z)")"
check '  no disk' test ! -e "$SR/smartd.disks"
check 'the last word missing: rc 1' eq "$(smck "$D1\n$D2\n/dev/x\n/dev/y -a -n\n")" 1
check "  the line at fault, not the one smartd only remarks on" eq "$(cat "$W/out")" \
	"$(smbad 'File smartd.conf line 6 (drive /dev/y): Missing argument to -n Directive (line 6: /dev/y -a -n)')"
for l in 'DEVICESCAN' '\t DEVICESCAN -a' '/dev/x -a\nDEVICESCAN -m root' '\\\nDEVICESCAN'; do
	check "DEVICESCAN as '$l': rc 1" eq "$(smck "$D1\n$D2\n$l\n")" 1
	check '  its line' eq "$(cat "$W/out")" 'check: FAIL module smartd: smartd.conf has DEVICESCAN'
	check '  and smartd is not run' test ! -e "$SR/smartd.ran"
done
# the check's own last word in the file: smartd's message for a line that holds it would read as the end
check 'a line that holds the last word of the check: rc 1' eq "$(smck "$D1\n$D2\n/dev/x-toweros-end -Z\n")" 1
check '  its line' eq "$(cat "$W/out")" 'check: FAIL module smartd: smartd.conf has -toweros-end, which marks its end in this check'
check 'a device option that is not in the file (a site'"'"'s own smartd.conf): rc 1' eq "$(smck "$D1\n")" 1
check '  its line' eq "$(cat "$W/out")" "check: FAIL module smartd: smartd.conf lacks: $D2"
# a list that names no disk, which smartd would read and then watch nothing
mkrecs "$W/nodisk" '[module smartd]
device = DEFAULT -a -m root
device = #/dev/sda -a'
printf '# one\n  DEFAULT -a -m root\nDEFAULT\n\t#/dev/sda -a\nDEFAULT -a -m root\n#/dev/sda -a\n' > "$SR/etc/smartd.conf"
mod_checks "$W/nodisk" smartd "$UM/smartd" "$SR" > "$W/out"
check 'only DEFAULT lines and comments: rc 1' [ $? -eq 1 ]
check '  its line' eq "$(cat "$W/out")" 'check: FAIL module smartd: smartd.conf names no disk'
# another smartd's words: what decides is where it stops, which two files of the check's own must show first. When they
# cannot, the file is not judged, and the build goes on
SD=$SR/usr/sbin/smartd
cp "$SD" "$W/smartd.sh"
sed -i -e 's/unknown Directive:/no such word,/' -e 's/File <stdin> line/<stdin>:/' -e 's/has fatal syntax errors/is bad/' "$SD"
check 'reworded: good lines: rc 0, silent' eq "$(smck "$D1\n$D2\n" 2>&1):$(cat "$W/out")" 0:
check 'reworded: a wrong word: rc 1' eq "$(smck "$D1\n$D2\n/dev/x -Z\n")" 1
check '  with what smartd said' grep -q '^check: FAIL module smartd: .*: 5 (drive /dev/x): no such word, -Z' "$W/out"
SMNOTE='layer: NOTE: module smartd: this smartd does not show where it stops reading, so smartd.conf is not judged: see its lines in the log'
for w in 'exits without a word:1a\exit 2' 'keeps the word to itself:s/ Directive: $1"/ Directive"/' 'goes on after an error:s/; exit 2; }$/; }/'; do
	cp "$W/smartd.sh" "$SD"
	sed -i "${w#*:}" "$SD"
	check "a smartd that ${w%%:*}: the stand-in is edited" not cmp -s "$W/smartd.sh" "$SD"
	check '  good lines: rc 0 with the NOTE' eq "$(smck "$D1\n$D2\n" 2>&1)$(cat "$W/out")" "$SMNOTE
0"
	check '  a wrong word: the same' eq "$(smck "$D1\n$D2 -Z\n$D2\n" 2>&1)$(cat "$W/out")" "$SMNOTE
0"
done
rm -f "$SD"
check 'no smartd: rc 1' eq "$(smck "$D1\n$D2\n" 2>&1):$(cat "$W/out")" '1:check: FAIL module smartd: no /usr/sbin/smartd'
# vm-backup's: every replica's command is in a line cron runs, wherever a site's own rootfs/etc/crontabs/root puts it.
# cronck LINES: mod_checks vm-backup on a root whose crontab is LINES (printf %b); its rc, its lines in $W/out
CV=$W/cronroot
mkdir -p "$CV/etc/crontabs"
cronck() { printf '%b' "$1" > "$CV/etc/crontabs/root"; mod_checks "$W/ur" vm-backup "$UM/vm-backup" "$CV" > "$W/out"; echo $?; }
TVB=/usr/local/sbin/tower-vm-backup
V1="$TVB nvme/vms/vm1/disk0 hdd/backups/vms/vm1/disk0" V3="$TVB nvme/vms/vm3/disk0 hdd/backups/vms/vm3/disk0"
V11="$TVB 'nvme/vms/win 11/disk0' 'hdd/backups/vms/win 11/disk0'"
lacks() { echo "check: FAIL module vm-backup: etc/crontabs/root does not run $TVB $1 (a site's own crontab replaces the module's line: copy it there)"; }
check "vm-backup's checks: another hour, one line each: rc 0" \
	eq "$(cronck "0 4 * * * $V1\n15 4 * * *\t$V3 && $V11\n")$(cat "$W/out")" 0
check '... a path quoted that needs no quote, or in double quotes; two blanks between: rc 0' \
	eq "$(cronck "0 4 * * * $TVB 'nvme/vms/vm1/disk0'  \"hdd/backups/vms/vm1/disk0\"; $V3; $(echo "$V11" | tr "'" '"')")$(cat "$W/out")" 0
check "... a site's crontab without the module's line: rc 1" eq "$(cronck '17 4 * * * /usr/local/sbin/my-job\n')" 1
check '... one line for each replica' eq "$(cat "$W/out")" "$(lacks 'nvme/vms/vm1/disk0 hdd/backups/vms/vm1/disk0'
	lacks 'nvme/vms/vm3/disk0 hdd/backups/vms/vm3/disk0'
	lacks "'nvme/vms/win 11/disk0' 'hdd/backups/vms/win 11/disk0'")"
check '... one of the three missing' eq "$(cronck "0 4 * * * $V1; $V11\n")$(cat "$W/out")" \
	"1$(lacks 'nvme/vms/vm3/disk0 hdd/backups/vms/vm3/disk0')"
check '... commented out, or after a # (cron ends the command there): rc 1' \
	eq "$(cronck "# 0 4 * * * $V1\n0 4 * * * $V3; $V11 # $V1\n")$(cat "$W/out")" \
	"1$(lacks 'nvme/vms/vm1/disk0 hdd/backups/vms/vm1/disk0')"
# cron's PATH has no /usr/local/sbin (measured on the image: "tower-vm-backup: not found")
check '... the program without its directory' eq "$(cronck "0 4 * * * ${V1##*/sbin/}; $V3; $V11\n")$(cat "$W/out")" \
	"1$(lacks 'nvme/vms/vm1/disk0 hdd/backups/vms/vm1/disk0')"
check '... a name with a space, not quoted' eq "$(cronck "0 4 * * * $V1; $V3; $(echo "$V11" | tr -d "'")\n")$(cat "$W/out")" \
	"1$(lacks "'nvme/vms/win 11/disk0' 'hdd/backups/vms/win 11/disk0'")"
check '... another DST, a longer SRC' eq "$(cronck "0 4 * * * ${V1}0; $TVB nvme/vms/vm3/disk01 hdd/backups/vms/vm3/disk0; $V11\n" > "$W/rc"; cat "$W/rc" "$W/out" | cut -c1-60)" \
	"1
$(lacks nvme/vms/vm1/disk0 | cut -c1-60)
$(lacks nvme/vms/vm3/disk0 | cut -c1-60)"
# crond hands sh the carriage return of a CRLF line (measured on BusyBox): it ends the last DST of the line, or is an
# argument of its own, and in `SHELL=/bin/sh` no line runs at all
CRLF="check: FAIL module vm-backup: etc/crontabs/root: a line ends in a carriage return (Windows line endings), which cron makes part of its last command, or of the variable it sets: save the file with LF line endings"
check '... Windows line endings: rc 1' eq "$(cronck "0 4 * * * $V1; $V3\r\n15 4 * * * $V11 \r\n")$(cat "$W/out")" "1$CRLF"
check '... a variable, and no line ending after the replicas' eq "$(cronck "SHELL=/bin/sh\r\n0 4 * * * $V1; $V3; $V11")$(cat "$W/out")" "1$CRLF"
check '... a tab after the program' eq "$(cronck "0 4 * * * $V1; $V3; $(echo "$V11" | sed 's/ /\\t/')\r\n")$(cat "$W/out")" "1$CRLF"
check '... on a line of another job' eq "$(cronck "0 4 * * * $V1; $V3; $V11\n0 5 * * * /usr/local/sbin/my-job\r\n")$(cat "$W/out")" "1$CRLF"
check '... in a comment, which cron cuts, or on an empty line: rc 0' \
	eq "$(cronck "# $V1\r\n\r\n0 4 * * * $V1; $V3; $V11 # a note\r\n")$(cat "$W/out")" 0
rm "$CV/etc/crontabs/root"
mod_checks "$W/ur" vm-backup "$UM/vm-backup" "$CV" > "$W/out"
check '... no crontab at all: rc 1' eq "$?:$(wc -l < "$W/out")" 1:3
# two blanks in a name are two
mkrecs "$W/ur2" '[module vm-backup]
replica = nvme/vms/win  11/disk0 -> hdd/backups/vms/w.11/disk0'
printf "0 4 * * * $TVB 'nvme/vms/win  11/disk0' hdd/backups/vms/w.11/disk0\n" > "$CV/etc/crontabs/root"
mod_checks "$W/ur2" vm-backup "$UM/vm-backup" "$CV" > "$W/out"
check '... a name with two blanks: rc 0' eq "$?$(cat "$W/out")" 0
# the checks catch a bad root
mkroot "$W/bad"
mod_checks "$W/ur" samba "$UM/samba" "$W/bad" > "$W/out"
check 'mod_checks samba on a root without the guard or the account: rc 1' [ $? -eq 1 ]
check '  it says what is missing' grep -q 'check: FAIL module samba: /etc/init.d/samba has no guarded start_pre' "$W/out"
check '  and that the account is missing' grep -q 'check: FAIL module samba: no smbuser 1002:100 in passwd' "$W/out"
mod_checks "$W/ur" nfs "$UM/nfs" "$W/bad" > "$W/out"
check 'mod_checks nfs on a bare root: rc 1' [ $? -eq 1 ]
mkdir -p "$UR/usr/local/bin"
printf '#!/bin/sh\necho "beszel-agent 0.19.0"\n' > "$UR/usr/local/bin/beszel-agent"
chmod 0755 "$UR/usr/local/bin/beszel-agent"
mod_checks "$W/ur" beszel "$UM/beszel" "$UR" > "$W/out"
check 'mod_checks beszel: a binary of another version: rc 1' [ $? -eq 1 ]
check '  naming the pinned version' grep -q 'beszel-agent --version is not 0.21.2' "$W/out"
printf '#!/bin/sh\necho "beszel-agent 0.21.2"\n' > "$UR/usr/local/bin/beszel-agent"
mod_checks "$W/ur" beszel "$UM/beszel" "$UR" > "$W/out"
check 'mod_checks beszel: the pinned version: rc 0' [ $? -eq 0 ]
# beszel's key lands verbatim inside KEY="..." in conf.d/beszel-agent, which OpenRC sources as shell at boot: its type
# admits one public key and nothing the shell would read inside double quotes
check 'beszel declares key as pubkey' eq "$(sc_decls_module "$UM/beszel/module.conf" beszel | awk -F '\t' '$3 == "key" { print $6 }')" pubkey
sc_decls_schema "$ROOT/rootfs/usr/share/toweros/system.schema" > "$W/bz.decls"
sc_decls_module "$UM/beszel/module.conf" beszel >> "$W/bz.decls"
mkrecs "$W/bz" "[module beszel]
listen = 198.51.100.10:45876
key = $KEYPUB"
check "beszel: the site's key validates" sc_validate "$W/bz" "$W/bz.decls" system.conf
for v in "$KEYPUB \$(touch /x)" "$KEYPUB a\"b" "$KEYPUB \`id\`" "$KEYPUB a\\b" "from=\"10.0.0.1\" $KEYPUB"; do
	case $v in from=*) why='no options may stand before its key type' ;; *) why='its comment may not hold ", $, ` or \' ;; esac
	mkrecs "$W/bz" "[module beszel]
listen = 198.51.100.10:45876
key = $v"
	sc_validate "$W/bz" "$W/bz.decls" system.conf 2> "$W/err"
	check "beszel: key '$v' is refused" eq "$?:$(cat "$W/err")" "2:system.conf: [module beszel] key: '$v' is not pubkey: $why"
done

t upstream-dhcp
# a DHCP host has no address: nfsd gets no -H
printf '[host]\nname = tower\nip4 = dhcp\n[nic lan0]\nmac = 02:00:00:00:00:01\n[bridge br0]\nports = lan0\n[module nfs]\n' > "$W/dhcp.conf"
sc_parse "$W/dhcp.conf" > "$W/dhcp"
mkroot "$W/dr"
mod_apply "$W/dhcp" nfs "$UM/nfs" "$W/dr" "$EP" 2> "$W/err"
check 'mod_apply nfs on a DHCP host: rc 0' [ $? -eq 0 ] || sed 's/^/    err: /' "$W/err"
check 'conf.d/nfs: no -H without an address' eq "$(grep '^OPTS_RPC_NFSD=' "$W/dr/etc/conf.d/nfs")" 'OPTS_RPC_NFSD="8 -N 3"'
check 'conf.d/nfs: the scratch file is gone' not test -e "$W/dr/etc/conf.d/nfs.new"

finish
