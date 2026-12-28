# tests/sitelib.sh: what a suite needs to build a site's root into a scratch copy of the base, sourced after
# harness.sh by its sourcing suites. The caller has sourced site.sh, sections.sh, modules.sh and layer-checks.sh,
# and set R (rootfs/), W (a scratch directory of its own), TAB and TW_SETSID. It needs root: the renderers chown to
# 0:0 and the modules chroot.
# shellcheck shell=sh disable=SC2034,SC2154,SC2015

# mkbase DIR: a chroot-able copy of rootfs/, the repo's modules/ as the base's upstream modules (fx_modules), a UTC
# zoneinfo (a suite adds its own zones through base_extra DIR, when it defines one), the made-up samba init script
# fx_modules pins and fx_base_files
mkbase() {
	rm -rf "${1:?}"
	fx_busybox_root "$1" || return 1
	cp -a "$R/." "$1/" || return 1
	# /root is alpine-baselayout's (0700); rootfs/ has none since R171
	mkdir -p "$1/root" && chmod 0700 "$1/root"
	chown -R 0:0 "$1/etc" "$1/root" "$1/usr" "$1/mnt"
	# what the apk packages bring and the modules need: smartd and its init script, nfs-utils' daemons
	mkdir -p "$1/usr/sbin"
	for _x in etc/init.d/smartd usr/sbin/rpc.nfsd usr/sbin/rpc.mountd usr/sbin/exportfs; do
		: > "$1/$_x"
		chmod 0755 "$1/$_x"
	done
	fx_smartd "$1" || return 1
	mkdir -p "$1/usr/share/zoneinfo" "$1/usr/share/toweros" "$1/etc/init.d"
	echo utc > "$1/usr/share/zoneinfo/UTC"
	fx_modules "$1/usr/share/toweros/modules" || return 1
	cp "$ROOT/tests/fixtures/samba/init.d-samba" "$1/etc/init.d/samba"
	chmod 0755 "$1/etc/init.d/samba"
	# what the packages and image.sh make that the base's policy reads (layer-checks.sh's base_*)
	fx_base_files "$1" || return 1
	! command -v base_extra > /dev/null 2>&1 || base_extra "$1"
}

# build_site CONF DIR: DIR = mkbase, the sections of CONF rendered into it, then its modules applied (their [fetch]es
# are the base's, which mkbase does not lay); CONF's records are in DIR.recs
build_site() {
	mkbase "$2" || return 1
	sc_parse "$1" > "$2.recs" || return 1
	render_sections "$2.recs" "$2" || return 1
	mod_resolve "$2.recs" "$2/usr/share/toweros/modules $W/nosite" > "$2.mods" || return 1
	while IFS="$TAB" read -r _n _d; do
		[ -n "$_n" ] || continue
		mod_apply "$2.recs" "$_n" "$_d" "$2" 1700000000 || return 1
	done < "$2.mods"
}
mkdir -p "$W/nosite"
# validate CONF: the schema and every enabled module's options; the validator's lines on stdout
validate() {
	sc_parse "$1" > "$W/v.recs" || return 1
	mod_resolve "$W/v.recs" "$ROOT/modules $W/nosite" > "$W/v.mods" || return 1
	mod_decls "$ROOT/rootfs/usr/share/toweros/system.schema" "$W/v.mods" > "$W/v.decls" || return 1
	sc_validate "$W/v.recs" "$W/v.decls" system.conf 2>&1
}
