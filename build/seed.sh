#!/bin/sh
# build/seed.sh DIR: a new seed for build/provision.sh (R170), the stick's seed/ that early step 10 installs at every
# boot: DIR/ssh_host_{rsa,ecdsa,ed25519}_key and their .pub (the host's ssh identity, so it stays the same across
# boots and versions) and DIR/root.hash (one SHA-512 crypt hash, `$6$…`, which BusyBox `chpasswd -e` takes: the root
# console password). The password is read twice from the terminal, or once from stdin when that is not one.
# DIR is created mode 700 and every file in it is mode 600: it holds private keys. Keep it out of git and back it up;
# a stick provisioned from another seed gives the host new host keys and another console password.
#   sh build/seed.sh ~/toweros-seed && sh build/provision.sh --seed ~/toweros-seed -o stick.img <id>
# Writes DIR and nothing else. Every check runs before the first write: DIR must not exist (a seed is never
# overwritten), its parent must, ssh-keygen and openssl (1.1.1+, for `passwd -6`) must be on PATH, and the password
# must be non-empty and, from a terminal, typed the same twice.
# Exit: 0 written; 2 refused, nothing written (usage included); 1 failed after writing (DIR removed).
# Environment: none.
umask 077

refuse() {
	echo "seed: $*" >&2
	exit 2
}
fail() {
	echo "seed: ERROR: $*" >&2
	[ -z "${made:-}" ] || rm -rf "$DIR"
	exit 1
}

[ $# -eq 1 ] && [ -n "$1" ] || refuse "usage: build/seed.sh DIR"
DIR=$1
[ ! -e "$DIR" ] && [ ! -L "$DIR" ] || refuse "$DIR exists: a seed is never overwritten (move it away first)"
parent=$(dirname "$DIR")
[ -d "$parent" ] || refuse "no directory $parent"
for c in ssh-keygen openssl; do command -v "$c" > /dev/null 2>&1 || refuse "no $c on PATH"; done
printf 'x\n' | openssl passwd -6 -stdin > /dev/null 2>&1 || refuse "this openssl has no 'passwd -6' (needs 1.1.1 or later)"

# the password: from a terminal, twice and unechoed; otherwise the first line of stdin
if [ -t 0 ]; then
	stty_was=$(stty -g) || refuse "cannot read the terminal's settings"
	trap 'stty "$stty_was" 2> /dev/null' EXIT
	trap 'exit 130' INT
	stty -echo
	printf 'root console password: ' >&2
	IFS= read -r pw1 || pw1=
	printf '\nagain: ' >&2
	IFS= read -r pw2 || pw2=
	printf '\n' >&2
	stty "$stty_was"
	[ "$pw1" = "$pw2" ] || refuse "the two passwords differ"
else
	IFS= read -r pw1 || [ -n "$pw1" ] || pw1=
fi
[ -n "$pw1" ] || refuse "an empty password"
case $pw1 in *"$(printf '\t')"* | *"$(printf '\r')"*) refuse "a password with a tab or carriage return" ;; esac

# writes
mkdir -m 700 "$DIR" || refuse "cannot create $DIR"
made=1
for k in rsa ecdsa ed25519; do
	case $k in rsa) bits='-b 4096' ;; *) bits= ;; esac
	# shellcheck disable=SC2086 # bits is one option or none
	ssh-keygen -q -t "$k" $bits -N '' -C "toweros-seed" -f "$DIR/ssh_host_${k}_key" < /dev/null > /dev/null ||
		fail "ssh-keygen -t $k failed"
done
h=$(printf '%s\n' "$pw1" | openssl passwd -6 -stdin) || fail "openssl passwd -6 failed"
pw1= pw2=
# early's test (step 10): one line, a crypt hash
printf '%s\n' "$h" | grep -q '^\$6\$[^:]*$' || fail "openssl gave no \$6\$ crypt hash"
printf '%s\n' "$h" > "$DIR/root.hash" || fail "cannot write $DIR/root.hash"
for f in ssh_host_rsa_key ssh_host_rsa_key.pub ssh_host_ecdsa_key ssh_host_ecdsa_key.pub ssh_host_ed25519_key \
	ssh_host_ed25519_key.pub root.hash; do
	[ -s "$DIR/$f" ] || fail "$DIR/$f is missing or empty"
	chmod 600 "$DIR/$f" || fail "chmod 600 $DIR/$f failed"
done
[ "$(head -c 10 "$DIR/ssh_host_ed25519_key")" = '-----BEGIN' ] || fail "ssh-keygen wrote no PEM-style private key"
echo "seed: $DIR written (mode 700: three host keys and root.hash); keep it out of git and back it up"
for k in rsa ecdsa ed25519; do ssh-keygen -l -f "$DIR/ssh_host_${k}_key.pub" | sed 's/^/seed:   /'; done
exit 0
