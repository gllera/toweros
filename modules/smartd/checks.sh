# modules/smartd/checks.sh (R171): smartd.conf has no DEVICESCAN, every device option is in it, and smartd can read it
# (R211): one word it does not know, and smartd, which `-q never` keeps up, watches no disk at all and says so in the
# log alone. smartd's own parser judges the file, in the root. It must not reach a disk, and a smartd that has read a
# whole file goes on to the disks: a last line no smartd can read follows the file, which is good when that line is
# where smartd stops. DEVICESCAN, which ends the file for smartd wherever it is, is refused before.
checks() {
	_f=$R/etc/smartd.conf
	if sed 's/#.*//' "$_f" 2> /dev/null | grep -q DEVICESCAN; then
		fail "smartd.conf has DEVICESCAN"
		return
	fi
	printf '%s\n' "$OPT_device" | while IFS= read -r _l; do
		[ -n "$_l" ] || continue
		grep -qxF -- "$_l" "$_f" 2> /dev/null || fail "smartd.conf lacks: $_l"
	done
	# the empty line ends a last line that a \ continues
	_o=$({ cat "$_f"; printf '\n\n/end -toweros-end\n'; } |
		env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$R" /usr/sbin/smartd -q onecheck -c - 2>&1)
	case $_o in *'(drive /end): unknown Directive: -toweros-end'*) return ;; esac
	# the error is the last of its lines that names one: remarks on the lines before may precede it
	_e=$(printf '%s\n' "$_o" | sed -n -e 's/<stdin>/smartd.conf/' -e '/ line [0-9]/h' -e '$x' -e '$p')
	_n=${_e#* line }
	_n=${_n%%[!0-9]*}
	if [ -n "$_n" ]; then
		fail "smartd cannot read smartd.conf, and would watch no disk at all: $_e (line $_n: $(sed -n "${_n}p" "$_f"))"
	else
		fail "smartd did not judge smartd.conf: $(printf '%s\n' "$_o" | tail -n 1)"
	fi
}
