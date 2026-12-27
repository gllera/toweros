# modules/smartd/render.sh (R171): runs in the chroot (LAYER=/), with OPT_device (a list, one smartd.conf line per
# value). Writes etc/smartd.conf through $LAYER: the comment lines of the file the base ships, then the devices.
# Exit 0 done, 1 failed.
f=$LAYER/etc/smartd.conf
{
	[ ! -f "$f" ] || grep '^#' "$f" || :
	printf '%s\n' "$OPT_device"
} > "$f.new" && cat "$f.new" > "$f" && rm -f "$f.new" || exit 1
