# modules/beszel/render.sh (R183): runs in the chroot of the staged root (LAYER=/), with OPT__epoch (the build's
# SOURCE_DATE_EPOCH). Writes, through $LAYER only, the account the agent runs as, each line once (one already there is
# left alone): the group line beszel:x:870:, the passwd line beszel:x:870:870:beszel-agent:/dev/null:/sbin/nologin and
# the shadow line beszel:!:<epoch / 86400>:0:99999:7:::. BusyBox ash. Exit 0 done, 1 failed.
# shellcheck disable=SC2154 # OPT__epoch comes from the environment
GID=870
UID_=870

for f in group passwd shadow; do
	[ -f "$LAYER/etc/$f" ] || { echo "beszel render.sh: no $LAYER/etc/$f" >&2; exit 1; }
done
grep -q '^beszel:' "$LAYER/etc/group" || echo "beszel:x:$GID:" >> "$LAYER/etc/group" || exit 1
grep -q '^beszel:' "$LAYER/etc/passwd" ||
	echo "beszel:x:$UID_:$GID:beszel-agent:/dev/null:/sbin/nologin" >> "$LAYER/etc/passwd" || exit 1
grep -q '^beszel:' "$LAYER/etc/shadow" ||
	echo "beszel:!:$((OPT__epoch / 86400)):0:99999:7:::" >> "$LAYER/etc/shadow" || exit 1
