# shellcheck shell=sh
# /usr/lib/toweros/site.sh: a site's system.conf, parsed and queried (R171). Sourced by the build and the runtime:
#   . "${TW_SITE_LIB:-/usr/lib/toweros/site.sh}"
# POSIX sh (BusyBox ash, dash). Helpers are sc_*, scratch variables _s_*; nothing here writes a file.
# Environment: TW_SYSCONF_AWK the parser (default /usr/lib/toweros/sysconf.awk), TW_AWK its interpreter
# (default awk; may hold a command and a word, "busybox awk").
#
# sc_parse FILE         records on stdout, one per line, TAB-separated: kind, name ("-" for a singleton section),
#                       key ("-" for the section's header record), value (empty on a header). Each section's header
#                       comes first, then its keys in file order. rc 0; rc 2 on a syntax error (or an unreadable
#                       FILE) with nothing on stdout and "sysconf: FILE:LINE: MESSAGE" on stderr.
# sc_get RECS KIND NAME KEY   the values, one per line, in file order (RECS: a file of sc_parse's records)
# sc_one RECS KIND NAME KEY   the first value, or nothing
# sc_names RECS KIND          the instance names, in file order
# sc_has RECS KIND NAME       rc 0 when the section is present (NAME "-" for a singleton)
#
# Declarations and validation (the schema is /usr/share/toweros/system.schema):
# sc_decls_schema FILE        FILE's declarations on stdout, TAB-separated: kind, instance (yes|no), key, need
#                             (required|optional), card (one|list), type, default (empty, or the rest of the line);
#                             a kind's own line has key "-" and the rest empty. rc 2 on a syntax error.
# sc_decls_module MODCONF MODNAME   the declarations of [module MODNAME] from MODCONF's [option NAME] sections
#                             (keys type, default "text"; required = yes; list = yes; default, repeated for a list,
#                             joined by "|"), same format, the kind being "module MODNAME" (instance "no"): append
#                             them to the schema's declarations and sc_validate finds them under [module MODNAME].
# sc_type_ok TYPE VALUE       rc 0 when VALUE is of TYPE (hostname ip4 ip4cidr ip4cidr-or-dhcp addrport mac bdf bdfs
#                             pciids uint bytes day words text path zfsopt authkey pubkey dataset replica tz account
#                             enum:a,b,..); for a bad authkey, pubkey or bytes, or blanks beside a replica's ->, why
#                             on stderr
# sc_name_ok KIND NAME        rc 0 when NAME is a good instance name of KIND (a module.conf's [dataset NAME] too:
#                             nvme/sys/<one name>)
# sc_validate RECS DECLS LABEL   rc 0, or rc 2 and one stderr line per problem, "LABEL: [kind name] key: MESSAGE"
#                             ("LABEL: [kind name]: MESSAGE" for a section): unknown section, unknown key,
#                             missing (required), given twice, 'VALUE' is not TYPE (a key's: and why), bad name
#                             'NAME'. A module that does not exist is not reported here.
#
# SC_NEVER_LIVE               the services a live switch never restarts, by their OpenRC names: the one list of
#                             switch.sh's _SW_NEVER (its header says why) and modules.sh (mod_records
#                             writes no restart-full record of one). Here, as both are sourced after this file, and
#                             modules.sh without lib.sh too (a module's own test sources site.sh, sections.sh and
#                             modules.sh alone)

# shellcheck disable=SC2034 # read by switch.sh and modules.sh
SC_NEVER_LIVE="libvirtd libvirt-guests virtlogd toweros-early toweros-bless watchdog zfs-import zfs-import-hdd \
tower-state networking devfs sysfs cgroups udev udev-trigger udev-settle hwclock modules sysctl hostname killprocs \
mount-ro root fsck localmount procfs bootmisc"

sc_parse() {
	[ -r "$1" ] || { echo "sysconf: $1: cannot read" >&2; return 2; }
	# shellcheck disable=SC2086 # TW_AWK may be a command and a word
	LC_ALL=C ${TW_AWK:-awk} -f "${TW_SYSCONF_AWK:-/usr/lib/toweros/sysconf.awk}" "$1"
}

# Fields and -v values are compared as strings ("" x): awk would match 1 with 1.0 or 1e0 numerically.
# sc_get RECS KIND NAME KEY: the matching values (a header, KEY "-", yields an empty line)
sc_get() {
	# shellcheck disable=SC2086,SC2016
	LC_ALL=C ${TW_AWK:-awk} -F '\t' -v k="$2" -v n="$3" -v y="$4" '("" $1) == ("" k) && ("" $2) == ("" n) && ("" $3) == ("" y) { print $4 }' "$1"
}

sc_one() { sc_get "$@" | head -n 1; }

sc_names() {
	# shellcheck disable=SC2086,SC2016
	LC_ALL=C ${TW_AWK:-awk} -F '\t' -v k="$2" '("" $1) == ("" k) && $3 == "-" { print $2 }' "$1"
}

sc_has() {
	[ "$(sc_get "$1" "$2" "$3" - | wc -l)" -gt 0 ]
}

_s_tab=$(printf '\t')

sc_decls_schema() {
	_s_r=$(sc_parse "$1") || return 2
	# shellcheck disable=SC2086,SC2016
	printf '%s\n' "$_s_r" | LC_ALL=C ${TW_AWK:-awk} -F '\t' '
	function out(k, i, key, a, b, c, d) { printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", k, i, key, a, b, c, d }
	{
		if (("" $3) == "-") {
			ins[$1] = (("" $2) == "*") ? "yes" : "no"
			out($1, ins[$1], "-", "", "", "", "")
			next
		}
		n = split($4, w, " ")
		if (n < 3 || !(w[1] == "required" || w[1] == "optional") || !(w[2] == "one" || w[2] == "list")) {
			printf "sysconf: schema: [%s] %s: want NEED CARD TYPE\n", $1, $3 > "/dev/stderr"
			bad = 1
			exit 2
		}
		d = ""
		for (i = 4; i <= n; i++)
			d = d (i > 4 ? " " : "") w[i]
		out($1, ins[$1], $3, w[1], w[2], w[3], d)
	}
	END { if (bad) exit 2 }'
}

sc_decls_module() {
	_s_r=$(sc_parse "$1") || return 2
	# shellcheck disable=SC2086,SC2016
	printf '%s\n' "$_s_r" | LC_ALL=C ${TW_AWK:-awk} -F '\t' -v m="$2" '
	("" $1) == "option" && ("" $3) == "-" { o[++n] = $2; t[$2] = "text"; next }
	("" $1) == "option" {
		if (("" $3) == "type") t[$2] = $4
		else if (("" $3) == "required" && ("" $4) == "yes") rq[$2] = 1
		else if (("" $3) == "list" && ("" $4) == "yes") ls[$2] = 1
		else if (("" $3) == "default") { v = $4; df[$2] = (nd[$2]++ > 0) ? df[$2] "|" v : v }
	}
	END {
		for (i = 1; i <= n; i++) {
			k = o[i]
			d = df[k]
			if (!(k in ls) && index(d, "|") > 0)
				d = substr(d, 1, index(d, "|") - 1)
			printf "module %s\tno\t%s\t%s\t%s\t%s\t%s\n", m, k, (k in rq) ? "required" : "optional", (k in ls) ? "list" : "one", t[k], d
		}
	}'
}

# sc_name_ok KIND NAME
sc_name_ok() {
	case $1 in
	nic | bridge) _s_re='[a-z][a-z0-9]{0,14}' ;;
	pool) _s_re='[a-z][a-z0-9_.-]*' ;;
	user) _s_re='[a-z_][a-z0-9_-]{0,31}' ;;
	module | option | fetch) _s_re='[a-z][a-z0-9-]*' ;;
	# a module.conf's [service NAME]: an OpenRC service name (net.eth0 is one); never a glob character
	service) _s_re='[a-z0-9][a-z0-9._-]*' ;;
	# a module.conf's [dataset NAME]: one level under nvme/sys, the parent gen_datasets and tower-init make it in
	# (mountpoint=legacy inherited, which tower-state's mount -t zfs needs; design §3.12a)
	dataset) _s_re='nvme/sys/[a-z0-9][a-z0-9_.-]*' ;;
	*) _s_re='.+' ;;
	esac
	printf '%s\n' "$2" | LC_ALL=C grep -Eqx -e "$_s_re"
}

# _sc_key authkey|pubkey VALUE: rc 0 when VALUE is written as the image's sshd reads one public key (R205), or rc 1 and
# why on stderr. An authkey's options may have commas to spare, as sshd takes them; their names and values are not
# checked, and sshd refuses a key with one it does not know. The type is one sshd takes, and the body decodes to that
# type's fields (each a 4-byte length and its bytes, the first the type's name) and nothing more. One key a line, so one
# ` AAAA`, which every body starts with. A pubkey has no options, and a comment free of " $ ` \: a module may insert the
# value verbatim between double quotes in a file the shell sources (beszel's KEY="{{key}}"). awk decodes it: the same on
# the host, in the builder and on the build box, whose base64 and od differ.
_sc_key() {
	# shellcheck disable=SC2086,SC2016
	_s_why=$(printf '%s\n' "$2" | LC_ALL=C ${TW_AWK:-awk} -v want="$1" '
	function no(t) { print t; exit 1 }
	BEGIN {
		# the sizes of the fields after the name; an ecdsa type'"'"'s first one is its curve
		size["ssh-ed25519"] = "32"
		size["ssh-rsa"] = "[0-9]+ [0-9]+"
		size["ecdsa-sha2-nistp256"] = "8 65"
		size["ecdsa-sha2-nistp384"] = "8 97"
		size["ecdsa-sha2-nistp521"] = "8 133"
		size["sk-ssh-ed25519@openssh.com"] = "32 [0-9]+"
		size["sk-ecdsa-sha2-nistp256@openssh.com"] = "8 65 [0-9]+"
	}
	{
		if (length($0) > 16384)
			no("longer than any key, paste the whole line of the .pub file")
		if ($0 ~ /^["\047]/)
			no("it is in quotes, write it without them")
		n = split($0, part, / AAAA/)
		if (n < 2)
			no("no public key in it, paste the whole line of the .pub file")
		if (n > 2)
			no("more than one key in it, write each on a line of its own")
		opts = part[1]
		sub(/ +$/, "", opts)
		match(opts, /[^ ]*$/)
		type = substr(opts, RSTART)
		opts = substr(opts, 1, RSTART - 1)
		if (!(type in size)) {
			all = "ssh-ed25519, ssh-rsa, ecdsa-sha2-nistp256, ecdsa-sha2-nistp384, ecdsa-sha2-nistp521"
			all = all ", sk-ssh-ed25519@openssh.com or sk-ecdsa-sha2-nistp256@openssh.com"
			no("\047" type "\047 is not a key type: " all)
		}
		if (want == "pubkey" && opts != "")
			no("no options may stand before its key type")
		gsub(/^ +| +$/, "", opts)
		if ((opts ",") !~ /^,*([A-Za-z0-9-]+(="([^"\\]|\\+[^\\])*")?,+)*$/)
			no("its options must be NAME or NAME=\"VALUE\", joined by commas with no blank between them")
		body = "AAAA" part[2]
		sub(/ .*/, "", body)
		if (want == "pubkey" && substr(part[2], length(body) - 3) ~ /["$`\\]/)
			no("its comment may not hold \", $, ` or \\")

		cut = "the key after " type " is cut short, altered or of another type, paste the whole line of the .pub file"
		if (length(body) % 4 || body !~ /^[A-Za-z0-9+\/]+=?=?$/)
			no(cut)
		len = 0
		for (i = 1; i <= length(body); i += 4) {
			x = 0
			for (j = 0; j < 4; j++) {
				c = index("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", substr(body, i + j, 1))
				x = x * 64 + (c ? c - 1 : 0)
			}
			b[++len] = int(x / 65536)
			b[++len] = int(x / 256) % 256
			b[++len] = x % 256
		}
		# each = drops a byte, whose spare bits are 0
		for (i = gsub(/=/, "", body); i > 0; i--)
			if (b[len--])
				no(cut)
		nf = 0
		sizes = ""
		for (i = 1; i <= len; i += 4 + l) {
			l = ((b[i] * 256 + b[i + 1]) * 256 + b[i + 2]) * 256 + b[i + 3]
			if (i + 3 + l > len)
				no(cut)
			name = ""
			if (++nf < 3)
				for (j = 0; j < l; j++)
					name = name sprintf("%c", b[i + 4 + j])
			if (nf == 1 && name != type || nf == 2 && type ~ /ecdsa/ && !index(type, "-" name))
				no(cut)
			if (nf > 1)
				sizes = sizes (nf > 2 ? " " : "") l
		}
		if (sizes !~ ("^" size[type] "$"))
			no(cut)
	}') && return
	printf '%s\n' "$_s_why" >&2
	return 1
}

# sc_type_ok TYPE VALUE
sc_type_ok() {
	_s_o='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
	_s_ip="$_s_o\\.$_s_o\\.$_s_o\\.$_s_o"
	_s_bdf='[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]'
	_s_ds='[A-Za-z0-9_.:-]+(/[A-Za-z0-9_.: -]+)+'
	case $1 in
	hostname) _s_re='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?' ;;
	ip4) _s_re=$_s_ip ;;
	ip4cidr) _s_re="$_s_ip/(3[0-2]|[12]?[0-9])" ;;
	ip4cidr-or-dhcp) _s_re="dhcp|$_s_ip/(3[0-2]|[12]?[0-9])" ;;
	addrport) _s_re="$_s_ip:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])" ;;
	mac) _s_re='[0-9a-f]{2}(:[0-9a-f]{2}){5}' ;;
	bdf) _s_re=$_s_bdf ;;
	bdfs) _s_re="$_s_bdf( $_s_bdf)*" ;;
	pciids) _s_re='[0-9a-f]{4}:[0-9a-f]{4}( [0-9a-f]{4}:[0-9a-f]{4})*' ;;
	uint) _s_re='[0-9]+' ;;
	bytes)
		# as the zfs module reads it at its load (measured): a 0 before it makes it octal, or with an 8 or a 9 in it
		# fails the load, as a number above 2^64 - 1 does
		case $2 in
		'' | *[!0-9]* | 0?* | ?????????????????????*) ;;
		????????????????????) expr "x$2" '>' x18446744073709551615 > /dev/null || return 0 ;;
		*) return 0 ;;
		esac
		echo 'write the number of bytes in digits, no 0 before it, at most 18446744073709551615' >&2
		return 1
		;;
	day) _s_re='([1-9]|1[0-9]|2[0-8])' ;;
	words) _s_re='[^ ]+( [^ ]+)*' ;;
	text) _s_re='.+' ;;
	path) _s_re='/.*' ;;
	zfsopt) _s_re='zfs_[a-z0-9_]+=[0-9]+' ;;
	dataset) _s_re=$_s_ds ;;
	replica)
		case $2 in
		*'  -> '* | *' ->  '*) echo 'one blank on each side of the ->: a second would be part of a name' >&2; return 1 ;;
		esac
		_s_re="$_s_ds -> $_s_ds"
		;;
	tz) _s_re='[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*' ;;
	account) _s_re='[a-z_][a-z0-9_-]{0,31}:[0-9]+' ;;
	authkey | pubkey) _sc_key "$1" "$2"; return ;;
	enum:*)
		case $2 in *,*) return 1 ;; esac
		case ",${1#enum:}," in *",$2,"*) [ -n "$2" ]; return ;; esac
		return 1
		;;
	*) echo "site.sh: sc_type_ok: unknown type '$1'" >&2; return 1 ;;
	esac
	printf '%s\n' "$2" | LC_ALL=C grep -Eqx -e "$_s_re"
}

# sc_validate RECS DECLS LABEL: the awk checks the structure and writes "E<TAB>text" for a problem, "N<TAB>section
# <TAB>kind<TAB>name" and "C<TAB>section<TAB>key<TAB>type<TAB>value" for what the shell then checks.
sc_validate() {
	[ -r "$1" ] || { echo "$3: $1: cannot read" >&2; return 2; }
	[ -r "$2" ] || { echo "$3: $2: cannot read" >&2; return 2; }
	# shellcheck disable=SC2086,SC2016
	_s_out=$({
		sed "s/^/D$_s_tab/" "$2"
		sed "s/^/R$_s_tab/" "$1"
	} | LC_ALL=C ${TW_AWK:-awk} -F '\t' '
	function same(a, b) { return ("" a) == ("" b) }
	function sect(k, n) { return "[" k (same(n, "-") ? "" : " " n) "]" }
	function err(t) { print "E\t" t }
	same($1, "D") {
		k = $2
		known[k] = 1
		if (same($4, "-")) { ins[k] = $3; next }
		nd++
		dkind[nd] = k; dkey[nd] = $4; dneed[nd] = $5; dcard[nd] = $6; dtype[nd] = $7
		at[k SUBSEP $4] = nd
		next
	}
	{
		kind = $2; name = $3; key = $4; val = $5
		id = kind SUBSEP name
		s = sect(kind, name)
		if (same(key, "-")) {
			if (!(kind in known) || (!same(ins[kind], "yes") && !same(name, "-"))) {
				err(s ": unknown section")
				badsec[id] = 1
				next
			}
			ns++; sk[ns] = kind; sn[ns] = name; seen[id] = 1
			if (same(ins[kind], "yes")) {
				if (same(name, "-")) err(s ": bad name \047\047")
				else print "N\t" s "\t" kind "\t" name
			}
			next
		}
		if (id in badsec)
			next
		if ((kind SUBSEP key) in at) d = at[kind SUBSEP key]
		else if (((kind " " name) SUBSEP key) in at) d = at[(kind " " name) SUBSEP key]
		else { err(s " " key ": unknown key"); next }
		c = ++cnt[id SUBSEP key]
		if (c == 2 && same(dcard[d], "one"))
			err(s " " key ": given twice")
		print "C\t" s "\t" key "\t" dtype[d] "\t" val
	}
	END {
		for (i = 1; i <= ns; i++)
			for (d = 1; d <= nd; d++)
				if (same(dneed[d], "required") && (same(dkind[d], sk[i]) || same(dkind[d], sk[i] " " sn[i])) &&
				    !((sk[i] SUBSEP sn[i] SUBSEP dkey[d]) in cnt))
					err(sect(sk[i], sn[i]) " " dkey[d] ": missing (required)")
		for (d = 1; d <= nd; d++)
			if (same(dneed[d], "required") && index(dkind[d], " ") == 0 && !same(ins[dkind[d]], "yes") &&
			    !((dkind[d] SUBSEP "-") in seen))
				err(sect(dkind[d], "-") " " dkey[d] ": missing (required)")
		print "Z"
	}' | while IFS=$_s_tab read -r _s_t _s_a _s_b _s_c _s_d; do
		case $_s_t in
		Z) printf '\tend\n' ;;
		E) printf '%s: %s\n' "$3" "$_s_a" ;;
		N) sc_name_ok "$_s_b" "$_s_c" || printf "%s: %s: bad name '%s'\\n" "$3" "$_s_a" "$_s_c" ;;
		C)
			_s_why=$(sc_type_ok "$_s_c" "$_s_d" 2>&1) ||
				printf "%s: %s %s: '%s' is not %s%s\\n" "$3" "$_s_a" "$_s_b" "$_s_d" "$_s_c" "${_s_why:+: $_s_why}"
			;;
		esac
	done)
	# the awk's closing record must have come through, or its failure would read as "valid"
	case $_s_out in
	"$_s_tab"end) return 0 ;;
	*"$_s_tab"end) _s_out=${_s_out%"$_s_tab"end}; _s_out=${_s_out%?} ;;
	*) _s_out="$_s_out${_s_out:+
}$3: validation did not run (the awk failed)" ;;
	esac
	printf '%s\n' "$_s_out" >&2
	return 2
}
