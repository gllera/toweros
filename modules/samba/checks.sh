# modules/samba/checks.sh (R171): class 6's samba checks, on the staged root $R with the module's options.
checks() {
	grep -q 'mountpoint -q /mnt/hdd ' "$R/etc/init.d/samba" 2> /dev/null || fail "/etc/init.d/samba has no guarded start_pre"
	[ -z "$(find "$R/etc/runlevels" -name samba 2> /dev/null)" ] || fail "samba is in a runlevel"
	printf '%s\n' "$OPT_account" | while IFS=: read -r _n _u; do
		[ -n "$_n" ] || continue
		grep -q "^$_n:x:$_u:100:" "$R/etc/passwd" 2> /dev/null || fail "no $_n $_u:100 in passwd"
		grep -q "^$_n:" "$R/etc/shadow" 2> /dev/null || fail "no $_n in shadow"
	done
}
