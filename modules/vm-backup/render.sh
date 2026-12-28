# modules/vm-backup/render.sh (R147, R150, R171): runs in the chroot (LAYER=/), with OPT_replica (a list, "SRC -> DST"
# per line). Appends to etc/crontabs/root one line at 01:30 daily: /usr/local/sbin/tower-vm-backup SRC DST per
# replica, joined by "; " (one after another), a path single-quoted only when it holds a space. They run in the order
# given, but each after those whose DST is above its own (R213): the run of the one below makes the dataset above it, a
# plain one, and the stream meant for that one is then refused. The file is made 0600 when missing. Exit 0 done, 1
# failed.
f=$LAYER/etc/crontabs/root
q() { case $1 in *[[:space:]]*) printf "'%s'" "$1" ;; *) printf '%s' "$1" ;; esac; }
above() { # the replicas, each after those whose DST is above its own
	printf '%s\n' "$OPT_replica" | awk '
		function put(i, j) {
			if (seen[i]++) return
			for (j = 1; j <= NR; j++) if (d[j] != d[i] && index(d[i], d[j]) == 1) put(j)
			print r[i]
		}
		{ r[NR] = $0; d[NR] = substr($0, index($0, " -> ") + 4) "/" }
		END { for (i = 1; i <= NR; i++) put(i) }'
}
line=
while IFS= read -r r; do
	[ -n "$r" ] || continue
	src=${r%% -> *} dst=${r#* -> }
	c="/usr/local/sbin/tower-vm-backup $(q "$src") $(q "$dst")"
	if [ -z "$line" ]; then line=$c; else line="$line; $c"; fi
done <<EOR
$(above)
EOR
[ -n "$line" ] || exit 1
[ -f "$f" ] || { : > "$f" && chmod 0600 "$f" || exit 1; }
printf '# towerOS (R147, R150): the VM disk replicas, nightly, one after another in one line.\n30\t1\t*\t*\t*\t%s\n' "$line" >> "$f" || exit 1
