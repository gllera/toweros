# modules/smartd/checks.sh (R171): smartd.conf has no DEVICESCAN, every device option is in it, it names a disk, and
# smartd can read it (R211): one word it does not know, and smartd, which `-q never` keeps up, watches no disk at all
# and says so in the log alone. smartd's own parser judges the file, in the root. It must not reach a disk, and a
# smartd that has read a whole file goes on to the disks: a last line no smartd can read follows the file, which is good
# when smartd comes to that line, and it names the line's word then. DEVICESCAN, which ends the file for smartd wherever
# it is, is refused before.

# _reads: rc 0 when smartd reads the lines on stdin and comes to the last one; what it said in _o. The empty line ends a
# line that a \ continues
_reads() {
	_o=$({ cat; printf '\n\n/end -toweros-end\n'; } |
		env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$R" /usr/sbin/smartd -q onecheck -c - 2>&1)
	case $_o in *-toweros-end*) return 0 ;; esac
	return 1
}
checks() {
	_f=$R/etc/smartd.conf
	if sed 's/#.*//' "$_f" 2> /dev/null | grep -q DEVICESCAN; then
		fail "smartd.conf has DEVICESCAN"
		return
	fi
	! grep -q -e -toweros-end "$_f" || { fail "smartd.conf has -toweros-end, which marks its end in this check"; return; }
	printf '%s\n' "$OPT_device" | while IFS= read -r _l; do
		[ -n "$_l" ] || continue
		grep -qxF -- "$_l" "$_f" 2> /dev/null || fail "smartd.conf lacks: $_l"
	done
	sed 's/#.*//' "$_f" 2> /dev/null | grep -Evq '^[[:space:]]*(DEFAULT([[:space:]]|$)|$)' ||
		{ fail "smartd.conf names no disk"; return; }
	[ -x "$R/usr/sbin/smartd" ] || { fail "no /usr/sbin/smartd"; return; }
	# a smartd to come may say nothing of the last line, or go on after an error: a file with nothing else in it and one
	# with a wrong word show whether this one can judge
	if ! _reads < /dev/null || echo '/x -toweros-bad' | _reads; then
		echo "layer: NOTE: module smartd: this smartd does not show where it stops reading, so smartd.conf is not judged: see its lines in the log" >&2
		return
	fi
	! _reads < "$_f" || return 0
	# the error is the last of its lines that names one: remarks on the lines before may precede it
	_e=$(printf '%s\n' "$_o" | sed -n -e 's/<stdin>/smartd.conf/' -e '/ line [0-9]/h' -e '$x' -e '$p')
	_n=${_e#* line }
	_n=${_n%%[!0-9]*}
	if [ -n "$_n" ]; then
		_e="$_e (line $_n: $(sed -n "${_n}p" "$_f"))"
	else
		_e=$(printf '%s\n' "$_o" | tail -n 4 | tr '\n' ' ')
	fi
	fail "smartd cannot read smartd.conf, and would watch no disk at all: $_e"
}
