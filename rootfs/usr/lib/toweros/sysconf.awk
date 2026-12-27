# /usr/lib/toweros/sysconf.awk: the system.conf parser (R171). POSIX awk (BusyBox, gawk, mawk).
#   LC_ALL=C awk -f sysconf.awk FILE        (site.sh's sc_parse runs it)
# Grammar: one leading UTF-8 BOM and every trailing CR are stripped; a blank line or one whose first non-blank
# character is # is skipped; "[kind]" or "[kind name]" opens a section (kind [a-z][a-z0-9-]*, name
# [A-Za-z0-9._@:/*-]+, nothing else on the line); "key = value" (key [a-z][a-z0-9-]*) adds a key, the value being
# everything after the first =, trimmed of blanks, non-empty, without a tab. No trailing comments.
# Writes, on stdout, one record per line, TAB-separated: kind, name ("-" for a singleton), key ("-" for the
# section's header record, which comes first), value (empty on a header). Exit 0.
# On a syntax error writes nothing on stdout, "sysconf: FILE:LINE: MESSAGE" on stderr, exits 2.
function fail(msg) {
	printf "sysconf: %s:%d: %s\n", FILENAME, FNR, msg > "/dev/stderr"
	bad = 1
	exit 2
}
function trim(s) {
	sub(/^[ \t]+/, "", s)
	sub(/[ \t]+$/, "", s)
	return s
}
BEGIN {
	hdr = "^\\[[a-z][a-z0-9-]*([ \t]+[A-Za-z0-9._@:/*-]+)?\\]$"
	keyre = "^[a-z][a-z0-9-]*$"
	n = 0
}
{
	if (FNR == 1 && substr($0, 1, 3) == "\357\273\277")
		$0 = substr($0, 4)
	sub(/\r+$/, "")
	line = trim($0)
	if (line == "" || substr(line, 1, 1) == "#")
		next
	if (substr(line, 1, 1) == "[") {
		if (line !~ hdr)
			fail("bad section header")
		inner = substr(line, 2, length(line) - 2)
		kind = inner
		name = "-"
		if (match(inner, /[ \t]/)) {
			kind = substr(inner, 1, RSTART - 1)
			name = trim(substr(inner, RSTART))
		}
		id = kind SUBSEP name
		if (id in first)
			fail("section [" (name == "-" ? kind : kind " " name) "] repeated (first at line " first[id] ")")
		first[id] = FNR
		rec[++n] = kind "\t" name "\t-\t"
		have = 1
		next
	}
	eq = index(line, "=")
	if (eq == 0)
		fail("not 'key = value'")
	key = trim(substr(line, 1, eq - 1))
	if (key !~ keyre)
		fail("not 'key = value'")
	if (!have)
		fail("a key outside a section")
	val = trim(substr(line, eq + 1))
	if (val == "")
		fail("empty value")
	if (index(val, "\t") > 0)
		fail("a tab in the value")
	rec[++n] = kind "\t" name "\t" key "\t" val
}
END {
	if (bad)
		exit 2
	for (i = 1; i <= n; i++)
		print rec[i]
}
