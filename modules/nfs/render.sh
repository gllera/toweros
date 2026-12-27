# modules/nfs/render.sh (R149, R171): runs in the chroot (LAYER=/). etc/conf.d/nfs came from files/ with
# `-H {{host.addr}}`; a DHCP host has no address, so the template left `-H ` with nothing after it: drop it
# (nfsd then listens on every address). Writes only etc/conf.d/nfs through $LAYER. Exit 0 done, 1 failed.
f=$LAYER/etc/conf.d/nfs
sed 's/^\(OPTS_RPC_NFSD="8 -N 3\) -H *"$/\1"/' "$f" > "$f.new" && cat "$f.new" > "$f" && rm -f "$f.new" || exit 1
