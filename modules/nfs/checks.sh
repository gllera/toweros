# modules/nfs/checks.sh (R149, R171): class 6's nfs checks, on the staged root $R.
checks() {
	[ -x "$R/etc/init.d/nfs" ] && grep -q 'towerOS.s NFSv4-only server' "$R/etc/init.d/nfs" 2> /dev/null || fail "/etc/init.d/nfs is not towerOS's v4-only script"
	grep -qF '{statefs:=nvme/sys/nfs}' "$R/etc/init.d/nfs" 2> /dev/null || fail "/etc/init.d/nfs does not keep its state on nvme/sys/nfs (R149)"
	[ -z "$(find "$R/etc/runlevels" -name nfs 2> /dev/null)" ] || fail "nfs is in a runlevel"
	[ -x "$R/usr/sbin/rpc.nfsd" ] && [ -x "$R/usr/sbin/rpc.mountd" ] && [ -x "$R/usr/sbin/exportfs" ] || fail "nfs-utils daemons missing"
	grep -Eq '^OPTS_RPC_NFSD="8 -N 3( -H [0-9.]+)?"$' "$R/etc/conf.d/nfs" 2> /dev/null || fail "/etc/conf.d/nfs does not disable NFSv2/v3"
	grep -q '^OPTS_RPC_MOUNTD="-N 2 -N 3"$' "$R/etc/conf.d/nfs" 2> /dev/null || fail "/etc/conf.d/nfs: mountd must disable v2/v3 (or it registers with rpcbind)"
}
