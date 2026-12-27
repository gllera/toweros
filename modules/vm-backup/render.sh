# modules/vm-backup/render.sh (R147, R150, R171): runs in the chroot (LAYER=/), with OPT_replica (a list, "SRC -> DST"
# per line). Appends to etc/crontabs/root one line at 01:30 daily: /usr/local/sbin/tower-vm-backup SRC DST per
# replica, joined by "; " (one after another), a path single-quoted only when it holds a space. The file is made 0600
# when missing. Exit 0 done, 1 failed.
f=$LAYER/etc/crontabs/root
q() { case $1 in *[[:space:]]*) printf "'%s'" "$1" ;; *) printf '%s' "$1" ;; esac; }
line=
while IFS= read -r r; do
	[ -n "$r" ] || continue
	src=${r%% -> *} dst=${r#* -> }
	c="/usr/local/sbin/tower-vm-backup $(q "$src") $(q "$dst")"
	if [ -z "$line" ]; then line=$c; else line="$line; $c"; fi
done <<EOR
$OPT_replica
EOR
[ -n "$line" ] || exit 1
[ -f "$f" ] || { : > "$f" && chmod 0600 "$f" || exit 1; }
printf '# towerOS (R147, R150): the VM disk replicas, nightly, one after another in one line.\n30\t1\t*\t*\t*\t%s\n' "$line" >> "$f" || exit 1
