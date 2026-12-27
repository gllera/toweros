# modules/samba/render.sh (R151, R163, R171): runs in the chroot of the staged root (LAYER=/), with OPT_account (a
# list, one NAME:UID per line) and OPT__epoch (the build's SOURCE_DATE_EPOCH). Writes, through $LAYER only: for each
# account NAME:UID, the passwd line NAME:x:UID:100:NAME:/dev/null:/sbin/nologin and the shadow line
# NAME:!:<epoch / 86400>:0:99999:7::: (each once: an account already there is left alone); then edits the stock
# /etc/init.d/samba with samba_guard. An account is refused (R181, nothing written) when its uid is below 1000 or above
# 4294967294 (the highest: -1 is no user, and musl wraps a larger one to another's), is already another user's in the
# staged /etc/passwd, or when a name or a uid, as a number (01001 is 1001), repeats among the accounts. BusyBox ash.
# Exit 0 done, 1 failed (a message on stderr).
# Test hook: SAMBA_RENDER_LIB=1 defines samba_guard and runs nothing (tests/samba.test.sh calls it with its own pin).

SAMBA_STOCK_SHA256=64383d96f9bb8ad895ba69e76ac61322ac0ff7000b79f3403b3e718476b08601

die() { echo "samba render.sh: $*" >&2; exit 1; }

# samba_guard FILE [PIN]: Samba refuses to start without the hdd pool, "not even on a manual start" (design
# §3.11, R151), as a build edit of the stock script (R163). FILE must be samba-server-openrc's /etc/init.d/samba byte
# for byte as pinned (PIN, default SAMBA_STOCK_SHA256: the 4.23.8-r0 script), so any upstream change to it fails the
# build until someone re-checks the guard against the new script and moves the pin. Its one start_pre line
# `checkpath --directory "$piddir"` then gains `&& mountpoint -q /mnt/hdd || { eerror …; return 1; }`. Dies unless
# exactly one line matched and the guard is there once after; FILE keeps its inode, mode and owner (apk's 0755 0:0).
# shellcheck disable=SC2016 # "$piddir" is the script's text, never expanded here
samba_guard() {
	_g_f=$1 _g_pin=${2:-$SAMBA_STOCK_SHA256}
	[ -f "$_g_f" ] || die "samba_guard: no $_g_f"
	_g_sha=$(sha256sum < "$_g_f" | cut -d' ' -f1)
	[ "$_g_sha" = "$_g_pin" ] || die "samba_guard: $_g_f is not the pinned stock script (sha256 $_g_sha, pin $_g_pin):" \
		"re-check the guard against it, then move SAMBA_STOCK_SHA256 in modules/samba/render.sh (R163)"
	_g_n=$(grep -c '^[[:blank:]]*checkpath --directory "\$piddir"$' "$_g_f" || :) # grep -c exits 1 on 0
	[ "$_g_n" = 1 ] || die "samba_guard: $_g_f has $_g_n start_pre lines 'checkpath --directory \"\$piddir\"', not 1"
	sed 's#^\([[:blank:]]*checkpath --directory "\$piddir"\)$#\1 \&\& mountpoint -q /mnt/hdd || { eerror "/mnt/hdd not mounted"; return 1; }#' \
		"$_g_f" > "$_g_f.guard" || die "samba_guard: sed failed on $_g_f"
	_g_n=$(grep -cF 'checkpath --directory "$piddir" && mountpoint -q /mnt/hdd || { eerror "/mnt/hdd not mounted"; return 1; }' "$_g_f.guard" || :)
	[ "$_g_n" = 1 ] || die "samba_guard: the edit of $_g_f left $_g_n guard lines, not 1"
	cat "$_g_f.guard" > "$_g_f" || die "samba_guard: cannot rewrite $_g_f"
	rm -f "$_g_f.guard"
}

# samba_accounts_ok: every account's uid is 1000 to 4294967294 and no other user's in $LAYER/etc/passwd, and no name or
# uid repeats in OPT_account; dies naming the first that is not (before anything is written).
samba_accounts_ok() {
	_a_seen=
	for _a_e in $OPT_account; do
		_a_n=${_a_e%%:*} _a_u=${_a_e#*:}
		[ "$_a_u" -le 4294967294 ] 2> /dev/null || die "account $_a_e: uid $_a_u is above 4294967294, the highest"
		[ "$_a_u" -ge 1000 ] || die "account $_a_e: uid $_a_u is below 1000 (a system uid)"
		_a_c=$_a_u # the uid without its leading zeros, what is compared
		while [ "${_a_c#0}" != "$_a_c" ]; do _a_c=${_a_c#0}; done
		case " $_a_seen " in *" $_a_n:"*) die "account $_a_e: the name $_a_n is declared twice" ;; esac
		case " $_a_seen " in *":$_a_c "*) die "account $_a_e: uid $_a_u is declared twice" ;; esac
		_a_pw=$(awk -F: -v u="$_a_c" '$3 == u { print $1; exit }' "$LAYER/etc/passwd" 2> /dev/null)
		[ -z "$_a_pw" ] || [ "$_a_pw" = "$_a_n" ] || die "account $_a_e: uid $_a_u is already $_a_pw's in /etc/passwd"
		_a_pu=$(awk -F: -v n="$_a_n" '$1 == n { print $3; exit }' "$LAYER/etc/passwd" 2> /dev/null)
		[ -z "$_a_pu" ] || [ "$_a_pu" = "$_a_c" ] || die "account $_a_e: $_a_n is already uid $_a_pu in /etc/passwd"
		_a_seen="$_a_seen $_a_n:$_a_c "
	done
}

samba_render() {
	samba_accounts_ok
	printf '%s\n' "$OPT_account" | while IFS=: read -r _s_n _s_u; do
		[ -n "$_s_n" ] || continue
		grep -q "^$_s_n:" "$LAYER/etc/passwd" 2> /dev/null ||
			echo "$_s_n:x:$_s_u:100:$_s_n:/dev/null:/sbin/nologin" >> "$LAYER/etc/passwd" || exit 1
		grep -q "^$_s_n:" "$LAYER/etc/shadow" 2> /dev/null ||
			echo "$_s_n:!:$((OPT__epoch / 86400)):0:99999:7:::" >> "$LAYER/etc/shadow" || exit 1
	done || exit 1
	samba_guard "$LAYER/etc/init.d/samba"
}

[ "${SAMBA_RENDER_LIB:-}" = 1 ] || samba_render
