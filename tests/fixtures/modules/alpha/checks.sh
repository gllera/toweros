checks() {
	has "$R/etc/alpha.conf" '^hi .* at 198\.51\.100\.10 on br0$' || fail "alpha.conf"
	[ -f "$M/module.conf" ] || fail "M is not the module dir"
	[ "$OPT_greeting" = hi ] || fail "greeting is $OPT_greeting"
}
