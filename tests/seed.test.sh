#!/bin/sh
# tests/seed.test.sh: build/seed.sh, the seed a site makes for build/provision.sh (R170). ssh-keygen and openssl are
# stubs (the runtime image has neither): the stub keys open with -----BEGIN as ssh-keygen's do, and the stub hash is
# `$6$s$` + the sha256 of the password line, so a check can tell which password it was made from. Each run gets a
# PATH of $T/bin plus links to the few real tools seed.sh uses, so a case can take a tool away even on a host that
# has the real one.
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2 sh /w/tests/run.sh seed
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

SEED=$ROOT/build/seed.sh
PW=correct-horse-battery
FILES='root.hash ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key ssh_host_ed25519_key.pub ssh_host_rsa_key ssh_host_rsa_key.pub'

# minbin: $T/minbin, links to the real tools seed.sh needs besides the two it is checked with
minbin() {
	rm -rf "$T/minbin"
	mkdir -p "$T/minbin"
	for c in sh dirname mkdir chmod head grep sed rm cat stty; do
		p=$(PATH=$REALPATH command -v "$c") && ln -s "$p" "$T/minbin/$c"
	done
}
tools() { # the two stubs, healthy
	stub ssh-keygen 'f= l=0 t=
while [ $# -gt 0 ]; do case $1 in -f) f=$2; shift 2 ;; -t) t=$2; shift 2 ;; -b | -N | -C) shift 2 ;; -l) l=1; shift ;; *) shift ;; esac; done
[ -e "'"$T"'/stub/keygen.fail.$t" ] && exit 1
if [ "$l" = 1 ]; then echo "256 SHA256:fake toweros-seed (${f##*_host_})"; exit 0; fi
printf -- "-----BEGIN OPENSSH PRIVATE KEY-----\nfake %s\n-----END OPENSSH PRIVATE KEY-----\n" "$t" > "$f"
echo "ssh-$t AAAAfake toweros-seed" > "$f.pub"'
	stub openssl '[ "$1 $2 $3" = "passwd -6 -stdin" ] || exit 1
[ -e "'"$T"'/stub/openssl.no6" ] && exit 1
IFS= read -r p || [ -n "$p" ] || exit 1
[ -e "'"$T"'/stub/openssl.bad" ] && { echo "\$1\$s\$x"; exit 0; }
printf "\$6\$s\$%s\n" "$(printf "%s" "$p" | PATH=$REALPATH sha256sum | PATH=$REALPATH cut -c1-64)"'
}
want_hash() { printf '$6$s$%s' "$(printf '%s' "$1" | sha256sum | cut -c1-64)"; }
# seed DIR [STDIN-TEXT]: run seed.sh with stdin from a pipe (not a terminal); rc in $rc, output in $T/out
seed() {
	minbin
	printf '%s' "${2-$PW
}" | PATH="$T/bin:$T/minbin" sh "$SEED" "$1" > "$T/out" 2>&1
	rc=$?
}
out_has() { grep -qF -- "$1" "$T/out"; }
mode() { stat -c %a "$1"; }
D=$T/work/s

t writes
tools
seed "$D"
check 'exit 0' eq "$rc" 0
check 'exactly the seven seed files (provision.sh SEED_FILES)' eq "$(ls -A "$D" | LC_ALL=C sort | tr '\n' ' ')" "$FILES "
check 'DIR is mode 700' eq "$(mode "$D")" 700
for f in $FILES; do check "$f is mode 600" eq "$(mode "$D/$f")" 600; done
check 'root.hash is one line' eq "$(grep -c '' "$D/root.hash")" 1
check "root.hash passes early step 10's test" grep -q '^\$[0-9a-z][0-9a-z]*\$[^:]*$' "$D/root.hash"
check 'root.hash is the hash of the stdin line' eq "$(cat "$D/root.hash")" "$(want_hash "$PW")"
for k in rsa ecdsa ed25519; do
	check "ssh_host_${k}_key opens with -----BEGIN (early skips any other)" eq "$(head -c 10 "$D/ssh_host_${k}_key")" '-----BEGIN'
done
check 'rsa is 4096 bits' called_like '^ssh-keygen -q -t rsa -b 4096 -N  -C toweros-seed -f '
check 'ed25519 and ecdsa take their default size' called_like '^ssh-keygen -q -t ed25519 -N  -C toweros-seed -f '
check 'the fingerprints are printed' out_has 'SHA256:fake'
check 'the password is never printed' not out_has "$PW"
check 'the password is in no file' not grep -rqF "$PW" "$D"

t no-trailing-newline
tools
seed "$D" "$PW"
check 'a password without its newline: exit 0' eq "$rc" 0
check 'the same hash' eq "$(cat "$D/root.hash")" "$(want_hash "$PW")"

# ---------------------------------------------------------------- refusals: exit 2, nothing written
refused() { # refused MESSAGE: exit 2 with MESSAGE, DIR absent
	eq "$rc" 2 && out_has "$1" && [ ! -e "$D" ] && return 0
	echo "    rc $rc, out: $(cat "$T/out")"
	return 1
}
t usage
tools
minbin
PATH="$T/bin:$T/minbin" sh "$SEED" < /dev/null > "$T/out" 2>&1
rc=$?
check 'no DIR: refused with the usage' refused 'usage: build/seed.sh DIR'
PATH="$T/bin:$T/minbin" sh "$SEED" "$D" "$D.2" < /dev/null > "$T/out" 2>&1
rc=$?
check 'two DIRs: refused with the usage' refused 'usage: build/seed.sh DIR'

t dir-exists
tools
mkdir -p "$D"
echo keep > "$D/old"
seed "$D"
check 'an existing DIR: exit 2' eq "$rc" 2
check 'says it is never overwritten' out_has 'never overwritten'
check 'what was there is untouched' eq "$(ls -A "$D")" old
check 'no ssh-keygen ran' not called_like '^ssh-keygen'

t dir-is-a-dangling-link
tools
mkdir -p "$T/work"
ln -s "$T/work/nowhere" "$D"
seed "$D"
check 'a dangling symlink at DIR: exit 2' eq "$rc" 2
check 'nothing made at its target' not [ -e "$T/work/nowhere" ]
rm -f "$D"

t no-parent
tools
D=$T/work/missing/s
seed "$D"
check 'no parent dir: refused' refused 'no directory'
D=$T/work/s

t no-ssh-keygen
tools
rm -f "$T/bin/ssh-keygen"
seed "$D"
check 'no ssh-keygen: refused' refused 'no ssh-keygen on PATH'

t no-openssl
tools
rm -f "$T/bin/openssl"
seed "$D"
check 'no openssl: refused' refused 'no openssl on PATH'

t openssl-without-6
tools
: > "$T/stub/openssl.no6"
seed "$D"
check "an openssl without passwd -6: refused" refused "no 'passwd -6'"

t empty-password
tools
seed "$D" ''
check 'an empty stdin: refused' refused 'an empty password'
seed "$D" '
'
check 'an empty line: refused' refused 'an empty password'

t tab-in-password
tools
seed "$D" "$(printf 'a\tb')"
check 'a tab in the password: refused' refused 'a tab or carriage return'

# ---------------------------------------------------------------- failures after writing: exit 1, DIR removed
t keygen-fails
tools
: > "$T/stub/keygen.fail.ecdsa"
seed "$D"
check 'ssh-keygen failing: exit 1' eq "$rc" 1
check 'names the key type' out_has 'ssh-keygen -t ecdsa failed'
check 'the half-made DIR is removed' not [ -e "$D" ]

t openssl-bad-hash
tools
: > "$T/stub/openssl.bad"
seed "$D"
check 'a hash other than $6$: exit 1' eq "$rc" 1
check 'says so' out_has 'no $6$ crypt hash'
check 'the half-made DIR is removed' not [ -e "$D" ]

finish
