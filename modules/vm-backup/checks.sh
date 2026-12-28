# modules/vm-backup/checks.sh (R171): every replica's command is in a line of etc/crontabs/root that cron runs, whatever
# its hour, so that a site's own rootfs/etc/crontabs/root, which replaces the file, keeps them. `has` reads the file as
# BusyBox crond does (a # ends the line) with each run of blanks one. The program is named with its directory, which
# cron's PATH does not have. The carriage return of a CRLF file is a blank to `has`, but part of the command to cron.
# _w PATH: an ERE of PATH as one word of the line: in quotes, single or double, or bare when it holds no blank
_w() {
	_e=$(printf '%s\n' "$1" | sed -e 's/\./\\./g' -e 's/  */ /g')
	case $1 in *' '*) printf '%s' "('$_e'|\"$_e\")" ;; *) printf '%s' "('$_e'|\"$_e\"|$_e)" ;; esac
}
# _q PATH: PATH as render.sh writes it
_q() { case $1 in *' '*) printf "'%s'" "$1" ;; *) printf '%s' "$1" ;; esac; }
checks() {
	! sed 's/#.*//' "$R/etc/crontabs/root" 2> /dev/null | grep -q "/usr/local/sbin/tower-vm-backup .*$(printf '\r')" ||
		fail "etc/crontabs/root: a line that runs /usr/local/sbin/tower-vm-backup ends in a carriage return (Windows line endings), which cron makes part of the command: save the file with LF line endings"
	printf '%s\n' "$OPT_replica" | while IFS= read -r _r; do
		[ -n "$_r" ] || continue
		_s=${_r%% -> *} _d=${_r#* -> }
		has "$R/etc/crontabs/root" "[ ;&|(]/usr/local/sbin/tower-vm-backup $(_w "$_s") $(_w "$_d")([ ;&|)>]|\$)" > /dev/null ||
			fail "etc/crontabs/root does not run /usr/local/sbin/tower-vm-backup $(_q "$_s") $(_q "$_d") (a site's own crontab replaces the module's line: copy it there)"
	done
}
