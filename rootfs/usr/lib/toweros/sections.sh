# shellcheck shell=sh
# /usr/lib/toweros/sections.sh: the built-in sections of a system.conf rendered into a root (R171). Sourced after
# site.sh (the caller sources both, as lib.sh is sourced); needs its sc_* queries. POSIX sh (BusyBox ash, dash).
# RECS is a file of sc_parse's records; ROOT is the directory the files land under (the base is trusted: plain
# paths, no layer_put gate). Created dirs are 0755 0:0; the whole files are 0644 0:0.
#
# host_addr RECS        [host] ip4 without its prefix; empty for dhcp
# host_iface RECS       the [bridge]'s name, else the first [nic]'s; empty with neither. rc 2 with two [bridge]s
# render_own RECS ROOT  the files system.conf alone decides: etc/hostname, hosts, resolv.conf (with dns),
#                       udev/rules.d/70-toweros-net.rules, network/interfaces, modprobe.d/site.conf (when it has
#                       a line) and zfs.conf (with [zfs]), toweros/host.conf, toweros/pools, toweros/import-pools
#                       (when a [pool] says import = yes), toweros-features
# render_edits RECS ROOT  edits of the base's own files, each keeping the file's mode and owner: etc/localtime,
#                       etc/crontabs/root (the scrub lines), root/.ssh/authorized_keys, etc/ssh/sshd_config
# render_sections RECS ROOT  render_own, then render_edits
# rc 0 done; 2 refused with nothing written ("sections: MESSAGE" on stderr): two [bridge]s, or a timezone ROOT has
# no zoneinfo for; 1 a write failed.

_sec_bridges() {
	[ "$(sc_names "$1" bridge | wc -l)" -le 1 ] || { echo "sections: one [bridge] at most in this release" >&2; return 2; }
}

# _sec_tz RECS: the timezone, default UTC
_sec_tz() {
	_sec_z=$(sc_one "$1" host - timezone)
	echo "${_sec_z:-UTC}"
}

# _sec_scrub RECS POOL: POOL's scrub cron line (03:00 on its scrub-day); nothing without a scrub-day
_sec_scrub() {
	_sec_day=$(sc_one "$1" pool "$2" scrub-day)
	[ -z "$_sec_day" ] || printf '0\t3\t%s\t*\t*\t/usr/sbin/zpool scrub %s\n' "$_sec_day" "$2"
}

_sec_pre() { # RECS ROOT WHICH(own|edits|all)
	case $3 in own | all) _sec_bridges "$1" || return 2 ;; esac
	case $3 in edits | all)
		_sec_z=$(_sec_tz "$1")
		[ -f "$2/usr/share/zoneinfo/$_sec_z" ] || { echo "sections: [host] timezone: no zoneinfo for $_sec_z" >&2; return 2; }
		;;
	esac
}

_sec_mkdir() {
	[ -d "$1" ] && return 0
	case $1 in */*) ;; *) return 1 ;; esac
	_sec_mkdir "${1%/*}" && mkdir "$1" && chmod 0755 "$1" && chown 0:0 "$1"
}

# _sec_put DEST MODE: stdin becomes DEST, mode MODE, owner 0:0
_sec_put() {
	_sec_mkdir "${1%/*}" || return 1
	rm -f "$1" && cat > "$1" && chmod "$2" "$1" && chown 0:0 "$1"
}

# _sec_edit DEST MODE: stdin replaces DEST's content in place (mode and owner kept); a new file gets MODE, 0:0
_sec_edit() {
	if [ -f "$1" ] && [ ! -L "$1" ]; then
		cat > "$1"
	else
		_sec_put "$@"
	fi
}

host_addr() {
	_sec_a=$(sc_one "$1" host - ip4)
	[ "$_sec_a" = dhcp ] && return 0
	echo "${_sec_a%%/*}"
}

host_iface() {
	_sec_bridges "$1" || return 2
	_sec_i=$(sc_names "$1" bridge)
	[ -n "$_sec_i" ] || _sec_i=$(sc_names "$1" nic | head -n 1)
	echo "$_sec_i"
}

_sec_hosts() {
	_sec_n=$(sc_one "$1" host - name)
	_sec_a=$(host_addr "$1")
	printf '127.0.0.1\tlocalhost\n%s\t%s\n' "${_sec_a:-127.0.1.1}" "$_sec_n"
}

_sec_udev() {
	sc_names "$1" nic | while read -r _sec_nic; do
		printf 'SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="%s", NAME="%s"\n' \
			"$(sc_one "$1" nic "$_sec_nic" mac)" "$_sec_nic"
	done
}

_sec_interfaces() {
	printf 'auto lo\niface lo inet loopback\n'
	_sec_if=$(host_iface "$1")
	[ -n "$_sec_if" ] || return 0
	_sec_ip=$(sc_one "$1" host - ip4)
	_sec_gw=$(sc_one "$1" host - gw4)
	printf '\nauto %s\n' "$_sec_if"
	if [ "$_sec_ip" = dhcp ]; then printf 'iface %s inet dhcp\n' "$_sec_if"; else printf 'iface %s inet static\n' "$_sec_if"; fi
	if sc_has "$1" bridge "$_sec_if"; then
		printf '\tbridge-ports %s\n' "$(sc_one "$1" bridge "$_sec_if" ports)"
	fi
	[ "$_sec_ip" = dhcp ] && return 0
	printf '\taddress %s\n' "$_sec_ip"
	[ -z "$_sec_gw" ] || printf '\tgateway %s\n' "$_sec_gw"
}

_sec_site_conf() {
	_sec_ids=$(sc_one "$1" passthrough - ids | tr -s ' ' ',')
	[ -z "$_sec_ids" ] || printf 'options vfio-pci ids=%s\n' "$_sec_ids"
	_sec_bl=$(sc_one "$1" kernel - blacklist)
	set -f
	for _sec_w in $_sec_bl; do printf 'blacklist %s\n' "$_sec_w"; done
	set +f
}

_sec_zfs() {
	_sec_l=
	for _sec_k in arc-max arc-min; do
		_sec_v=$(sc_one "$1" zfs - "$_sec_k")
		[ -z "$_sec_v" ] || _sec_l="$_sec_l zfs_${_sec_k%%-*}_${_sec_k#*-}=$_sec_v"
	done
	_sec_l="$_sec_l$(sc_get "$1" zfs - option | while read -r _sec_o; do printf ' %s' "$_sec_o"; done)"
	[ -z "$_sec_l" ] || printf 'options zfs%s\n' "$_sec_l"
}

_sec_host_conf() {
	printf '# /etc/toweros/host.conf: rendered at build from the site'"'"'s system.conf (R171). Sourced by ash: NAME=value lines only.\n'
	printf '# The site facts bless judges a trial boot by (design 3.6; R130), as system.conf declares them.\n'
	printf 'HOST_IP4="%s"\n' "$(sc_one "$1" host - ip4)"
	printf 'HOST_GW4="%s"\n' "$(sc_one "$1" host - gw4)"
	printf 'VFIO_BDFS="%s"\n' "$(sc_one "$1" passthrough - bdfs)"
	printf 'HOST_USB_BDF="%s"\n' "$(sc_one "$1" passthrough - usb-bdf)"
}

_sec_pools() {
	sc_names "$1" pool | while read -r _sec_p; do
		_sec_v=$(sc_one "$1" pool "$_sec_p" vdevs)
		printf '%s\t%s\n' "$_sec_p" "${_sec_v:--}"
	done
}

# _sec_import RECS: the pools whose section says import = yes, a name a line: import-hdd imports those, and no other
# pool but hdd (R209)
_sec_import() {
	sc_names "$1" pool | while read -r _sec_p; do
		[ "$(sc_one "$1" pool "$_sec_p" import)" != yes ] || echo "$_sec_p"
	done
}

_sec_features() {
	_sec_f=0
	sc_has "$1" module samba && _sec_f=1
	printf 'samba=%s\n' "$_sec_f"
	_sec_f=0
	sc_has "$1" module nfs && _sec_f=1
	printf 'nfs=%s\n' "$_sec_f"
}

render_own() {
	_sec_pre "$1" "$2" own || return 2
	_sec_put "$2/etc/hostname" 0644 <<EOT || return 1
$(sc_one "$1" host - name)
EOT
	_sec_hosts "$1" | _sec_put "$2/etc/hosts" 0644 || return 1
	if [ -n "$(sc_get "$1" host - dns)" ]; then
		sc_get "$1" host - dns | while read -r _sec_d; do printf 'nameserver %s\n' "$_sec_d"; done |
			_sec_put "$2/etc/resolv.conf" 0644 || return 1
	fi
	_sec_udev "$1" | _sec_put "$2/etc/udev/rules.d/70-toweros-net.rules" 0644 || return 1
	_sec_interfaces "$1" | _sec_put "$2/etc/network/interfaces" 0644 || return 1
	_sec_s=$(_sec_site_conf "$1")
	[ -z "$_sec_s" ] || printf '%s\n' "$_sec_s" | _sec_put "$2/etc/modprobe.d/site.conf" 0644 || return 1
	if sc_has "$1" zfs -; then
		_sec_s=$(_sec_zfs "$1")
		[ -z "$_sec_s" ] || printf '%s\n' "$_sec_s" | _sec_put "$2/etc/modprobe.d/zfs.conf" 0644 || return 1
	fi
	_sec_host_conf "$1" | _sec_put "$2/etc/toweros/host.conf" 0644 || return 1
	_sec_pools "$1" | _sec_put "$2/etc/toweros/pools" 0644 || return 1
	_sec_s=$(_sec_import "$1")
	[ -z "$_sec_s" ] || printf '%s\n' "$_sec_s" | _sec_put "$2/etc/toweros/import-pools" 0644 || return 1
	_sec_features "$1" | _sec_put "$2/etc/toweros-features" 0644 || return 1
}

_sec_sshd() { # RECS BASEFILE: the new sshd_config on stdout
	_sec_key=$(sc_get "$1" user root key)
	_sec_a=$(host_addr "$1")
	[ -z "$_sec_a" ] || printf 'ListenAddress %s\n' "$_sec_a"
	if [ -n "$_sec_key" ]; then
		printf 'AllowUsers root\nPermitRootLogin prohibit-password\n'
	else
		printf 'PermitRootLogin no\n'
	fi
	[ ! -f "$2" ] || awk '{ k = tolower($1) } k != "listenaddress" && k != "allowusers" && k != "permitrootlogin"' "$2"
}

render_edits() {
	_sec_pre "$1" "$2" edits || return 2
	_sec_z=$(_sec_tz "$1")
	_sec_put "$2/etc/localtime" 0644 < "$2/usr/share/zoneinfo/$_sec_z" || return 1
	_sec_cron=$(sc_names "$1" pool | while read -r _sec_p; do _sec_scrub "$1" "$_sec_p"; done)
	if [ -n "$_sec_cron" ]; then
		_sec_base=
		[ ! -f "$2/etc/crontabs/root" ] || _sec_base=$(cat "$2/etc/crontabs/root"
			echo x)
		{ printf '%s' "${_sec_base%x}"; printf '%s\n' "$_sec_cron"; } | _sec_edit "$2/etc/crontabs/root" 0600 || return 1
	fi
	if [ -n "$(sc_get "$1" user root key)" ]; then
		_sec_mkdir "$2/root/.ssh" && chmod 0700 "$2/root/.ssh" || return 1
		sc_get "$1" user root key | _sec_put "$2/root/.ssh/authorized_keys" 0600 || return 1
	fi
	_sec_ssh=$(_sec_sshd "$1" "$2/etc/ssh/sshd_config") || return 1
	printf '%s\n' "$_sec_ssh" | _sec_edit "$2/etc/ssh/sshd_config" 0644
}

render_sections() {
	_sec_pre "$1" "$2" all || return 2
	render_own "$1" "$2" && render_edits "$1" "$2"
}
