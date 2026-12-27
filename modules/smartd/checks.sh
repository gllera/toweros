# modules/smartd/checks.sh (R171): smartd.conf has no DEVICESCAN and every device option is in it.
checks() {
	! grep -q '^DEVICESCAN' "$R/etc/smartd.conf" 2> /dev/null || fail "smartd.conf has DEVICESCAN"
	printf '%s\n' "$OPT_device" | while IFS= read -r _l; do
		[ -n "$_l" ] || continue
		grep -qxF -- "$_l" "$R/etc/smartd.conf" 2> /dev/null || fail "smartd.conf lacks: $_l"
	done
}
