# modules/beszel/checks.sh (R171, R183): the binary runs and is the pinned version, read from this module's module.conf;
# the account it runs as (uid and gid 870, no login, locked) is in passwd, shadow and group, and its init script
# names it and the supervisor.
# That it is the pinned binary (its sha256) is the generic fetch check.
checks() {
	_v=$(sed -n 's/^version[[:space:]]*=[[:space:]]*//p' "$M/module.conf" | head -n 1)
	[ -n "$_v" ] || fail "no version in the module.conf"
	[ ! -x "$R/usr/local/bin/beszel-agent" ] || [ "$("$R/usr/local/bin/beszel-agent" --version 2>&1)" = "beszel-agent $_v" ] ||
		fail "beszel-agent --version is not $_v"
	[ "$(grep '^beszel:' "$R/etc/passwd" 2> /dev/null)" = "beszel:x:870:870:beszel-agent:/dev/null:/sbin/nologin" ] ||
		fail "passwd lacks the beszel account (870:870, /sbin/nologin)"
	grep -q '^beszel:!:' "$R/etc/shadow" 2> /dev/null || fail "shadow lacks the locked beszel account"
	[ "$(grep '^beszel:' "$R/etc/group" 2> /dev/null)" = "beszel:x:870:" ] || fail "group lacks beszel (870)"
	_l=$(sed -n 's/^LISTEN="\(.*\)"$/\1/p' "$R/etc/conf.d/beszel-agent" 2> /dev/null)
	case "${_l##*:}" in
	'' | 0* | *[!0-9]*) fail "conf.d/beszel-agent: LISTEN has no plain numeric port (no leading zero): $_l" ;;
	[0-9] | [0-9][0-9] | [0-9][0-9][0-9] | 10[01][0-9] | 102[0-3])
		fail "conf.d/beszel-agent: LISTEN's port is below 1024, which the unprivileged agent cannot bind: $_l" ;;
	esac
	grep -qx 'supervisor=supervise-daemon' "$R/etc/init.d/beszel-agent" 2> /dev/null ||
		fail "init.d/beszel-agent is not supervised by supervise-daemon"
	grep -qx 'command_user="beszel:beszel"' "$R/etc/init.d/beszel-agent" 2> /dev/null ||
		fail "init.d/beszel-agent does not run as beszel"
}
