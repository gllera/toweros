# Facts: package set and inputs

> Measured on Alpine 3.24.2 with linux 6.18.54 (2026-10-03). Later builds record Alpine 3.24.4 with linux 6.18.67; these figures are not re-measured.

Fact-check run 2026-10-03 on the build host (x86_64, Docker 29.8.2) in throwaway containers, all without
`--privileged`. `alpine:3.24` and `alpine:3.24.2` are the same image (`docker images`: both `294b683cb724`,
created 2026-09-17), so "3.24.2" and "the current 3.24 index" below are the same container after `apk update`.
"The plan" is the project's original plan (the maintainer's, kept private). Sizes: MiB = 2^20 bytes; "B" = bytes.

Environment as measured (`cat /etc/alpine-release; apk --version; apk update`):

```
3.24.2
apk-tools 3.0.8-r0, compiled for x86_64.
v3.24.2-74-gfb51f7a895b [https://dl-cdn.alpinelinux.org/alpine/v3.24/main]
v3.24.2-73-gcd8baf48ef5 [https://dl-cdn.alpinelinux.org/alpine/v3.24/community]
```

Alpine 3.24 releases (`curl https://alpinelinux.org/releases.json`): 3.24.0 2026-06-09, 3.24.1 2026-06-13,
3.24.2 2026-09-17; `v3.24 eol_date 2028-06-01`.

---

## 1. Package names, versions, repos

Command (per name): `apk search -x <name>` + `apk policy <name>` (first repo line).

| Package | Version | Repo |
|---|---|---|
| alpine-baselayout | 3.7.2-r1 | main |
| busybox / busybox-openrc | 1.37.0-r31 | main |
| openrc | 0.63.2-r0 | main |
| eudev | 3.2.14-r6 (`apk info -R eudev`: `so:libkmod.so.2`) | main |
| kmod | 34.2-r1 | main |
| ifupdown-ng | 0.13.0-r0 | main |
| iproute2 | 7.0.0-r0 | main |
| openssh-server / openssh-keygen | 10.3_p1-r1 | main |
| chrony (built without NTS: `chronyd -v` → `… +SIGND -NTS -SECHASH +IPV6 -DEBUG)`) | 4.8-r7 | main |
| chrony-nts (the image's since R182: `+NTS +SECHASH`; provides `chrony=4.8-r7`, `cmd:chronyd`, `cmd:chronyc`; depends `chrony-common=4.8-r7`, `so:libgnutls.so.30`, `so:libnettle.so.8`, as chrony's on libcap and libseccomp; `/var/lib/chrony` and the `chrony` user are chrony-common's, `chrony-openrc` still installs; measured 2026-12-13 in `alpine:3.24`) | 4.8-r7 | main |
| zfs / zfs-openrc / zfs-udev / zfs-scripts | 2.4.4-r0 | main |
| zfs-lts | 6.18.54-r0 | main |
| linux-lts | 6.18.54-r0 | main |
| systemd-boot | 260.2-r0 | main |
| intel-ucode | 20260812-r0 | main |
| blkid / wipefs (util-linux's, separate packages; wipefs 30 KiB installed, needs libsmartcols) | 2.42.3-r1 | main |
| smartmontools | 7.5-r0 | main |
| coreutils | 9.11-r0 | main |
| tzdata | 2026d-r0 | main |
| samba-server / samba-server-openrc / samba-common-tools | 4.23.8-r0 | main |
| nfs-utils (nfs=1, R149; pulls rpcbind 1.2.9-r0, libtirpc 1.3.5-r1, libevent 2.1.13-r0, libnfsidmap, keyutils-libs, device-mapper-libs, krb5-libs…) | 2.6.4-r6 | main |
| qemu-system-x86_64 / qemu-img | 11.0.3-r0 | community |
| libvirt-daemon / -qemu / -client / -daemon-openrc | 12.3.0-r0 | community |
| swtpm | 0.10.2-r0 | community |
| libtpms | 0.10.2-r0 | community |
| ovmf | 0.0.202605-r0 | community |
| tailscale / tailscale-openrc | 1.98.10-r0 | community |
| beszel-agent (Alpine's; not used) | 0.18.7-r0 | community |
| `edk2-ovmf` | **does not exist** (`apk search -x` empty) | — |
| `libvirt-guests` | **not a package**: `/etc/init.d/libvirt-guests is owned by libvirt-daemon-openrc-12.3.0-r0` | — |

The tailscale rows here and in the size tables below measure a package the base does not ship: they are kept as the
plan's record, and nothing in the image reads a `tailscale` feature flag.

`alpine:edge` (`apk update; apk search -x beszel-agent` → `beszel-agent-0.21.0-r0`, release `3.25.0_alpha20260805`).

## 2. Staging install (`apk add --root <staging> --initdb`), unprivileged

Recipe that works (in `docker run --rm alpine:3.24.2`, no `--privileged`, no loop devices):

```sh
mkdir -p $S/etc/apk; cp -a /etc/apk/keys $S/etc/apk/; cp /etc/apk/repositories $S/etc/apk/
apk add --root $S --initdb --arch x86_64 --update-cache $SET
```

`SET` = the plan's set: alpine-baselayout busybox busybox-openrc openrc eudev kmod ifupdown-ng iproute2
openssh-server openssh-keygen chrony qemu-system-x86_64 qemu-img libvirt-daemon libvirt-qemu libvirt-client
libvirt-daemon-openrc swtpm zfs zfs-openrc zfs-udev smartmontools coreutils tzdata ovmf (kernel, zfs-lts,
intel-ucode, systemd-boot, zfs-scripts are fetched, not installed; beszel-agent comes from upstream).

| Variant | Packages | apk's `OK:` (sum of installed sizes) | `du -sm` of staging (incl. 3 MiB `var/cache/apk`) |
|---|---|---|---|
| base (the plan's set, incl. ovmf) | 181 | **220.1 MiB** | 236 |
| base without `ovmf` | 180 | 212.1 MiB | — |
| base + world `!python3-pycache-pyc0` | 178 | 209.0 MiB | — |
| base + samba-server, -openrc, samba-common-tools | 206 (+25) | 260.3 MiB (+40.2) | 276 |
| base + tailscale, tailscale-openrc | 184 (+3) | 259.5 MiB (+39.4) | 275 |
| base + samba + tailscale | 209 (+28) | 299.7 MiB (+79.6) | 316 |
| + nfs-utils (R149; measured 2026-10-19 in an alpine:3.24.2 container with python3 present, as the base has it via libnbd; not the staging measure above) | +17 | — | ≈ +5 MiB (`du`) |

Each variant ran in 3–9 s (`secs=` in the script) with `rc=0` and no `error|warn|fail` line in its log.

- **Install scripts run, but only with CAP_SYS_CHROOT.** The container's `CapEff: 00000000a80425fb` (Docker's
  default set, includes CAP_SYS_CHROOT). The same install with `--cap-drop SYS_CHROOT`:
  `ERROR: lib/apk/exec/qemu-11.0.3-r0.pre-install: exited with error 127` … `5 errors; 84.6 MiB in 57 packages`
  and no users created (`no-users`). The build therefore needs Docker's default capabilities (not just
  "unprivileged"); apk must be checked for a non-zero rc.
- **Users and groups created** (base; `/etc/passwd`, `/etc/group` of staging): `qemu` uid 36, primary group
  `kvm` (34), group `qemu` 36; `klogd` 100:101; `chrony` 101:102; `dnsmasq` 102:104; group `libvirt` 103
  (**no `libvirt` user**); `sshd` 22 (baselayout). **No `tss` user**, although `/etc/libvirt/qemu.conf` documents
  `#swtpm_user = "tss"` / `#swtpm_group = "tss"` (line 1108–1109); without one libvirt 12.3 runs swtpm as root
  (`src/qemu/qemu_conf.c` of v12.3.0, read 2026-12-12: no `tss` user or group → uid or gid 0). With tailscale:
  `tailscale` uid 103, gid 105.
  Scripts that create them (from `lib/apk/db/scripts.tar.gz`): qemu pre-install `addgroup -S -g 34 kvm;
  addgroup -S -g 36 qemu; adduser -S -H -h /dev/null -u 36 -G kvm …`; busybox post-install (klogd),
  chrony-common, dnsmasq pre-install (`addgroup -S` without `-g`), libvirt post-install `addgroup -S libvirt`.
  Only kvm/qemu (34/36) and shadow (42) have fixed IDs; the rest are allocated in install order.
- **python3: yes, unavoidable.** Chain (`apk info -R`): `libvirt-12.3.0-r0 depends on: lvm2 … librados19
  librbd19 … so:libparted.so.2 …` → `librbd19 … so:libnbd.so.0` → `libnbd-1.24.1-r1 depends on: python3~3.14`.
  `apk add … '!python3'` → `ERROR: unable to select packages: python3-3.14.8-r0: breaks: world[!python3]
  satisfies: libnbd-1.24.1-r1[python3~3.14]`. The bytecode cache *is* avoidable: world `!python3-pycache-pyc0`
  drops `pyc`, `python3-pyc`, `python3-pycache-pyc0` (−11.1 MiB, rc 0).
- **No ssh client**: `openssh-keygen openssh-server openssh-server-common openssh-server-common-openrc` are the
  only openssh packages; `/usr/bin/ssh`, `scp`, `sftp` absent. Also absent in every variant: `smbclient`,
  `xmllint`, `xmlstarlet`. `/sbin/init -> /bin/busybox`; `/init` absent; `/sbin/hotplug` absent.
- **Biggest packages** (installed MiB, base): qemu-system-x86_64 33.47, python3 22.46, qemu 16.62,
  python3-pycache-pyc0 11.12, librados19 9.97, qemu-img 9.30, libvirt 8.69, ovmf 8.00, capstone 6.98,
  librbd19 6.06, glib 5.14, libcrypto3 4.98, libvirt-libs 4.03, zfs-libs 4.02, kbd-misc 3.19. The Ceph/NBD/
  Python chain (librados19 + librbd19 + python3 + pycache) alone is ≈49.6 MiB. Samba adds samba-libs 18.46,
  samba-server 5.17, icu-libs 4.63; tailscale itself is 39.27 MiB.
- **Notable dependencies pulled in** (base list, `apk list --installed`): dnsmasq + dnsmasq-openrc
  (`dnsmasq <- libvirt-daemon`), iptables + iptables-openrc, lvm2 + lvm2-openrc + lvm2-udev +
  device-mapper-udev, parted, bash, kbd, pm-utils, xen-libs, netcat-openbsd, gnutls-utils, qemu-bridge-helper,
  qemu-edk2-i386-vars, ssl_client. Samba adds (25): acl avahi-libs cups-libs dbus-libs icu-data-en icu-libs
  jansson ldb libauth-samba libldap libwbclient linux-pam lmdb popt samba-client-libs samba-common
  samba-common-server-libs samba-common-tools samba-libs samba-server samba-server-openrc samba-util-libs
  talloc tdb-libs tevent. Tailscale adds `openresolv-3.17.4-r0`.
- No `linux-*`, `mkinitfs` or `zfs-lts` lands in the root (`apk list --installed | grep -E '^(linux-|mkinitfs|zfs-lts)'`
  → none). Note `zfs-lts` has `install_if = zfs linux-lts=6.18.54-r0`, and linux-lts `depend =
  initramfs-generator`, `depend = linux-firmware-any`: installing linux-lts into the root would auto-pull zfs-lts,
  an initramfs generator and firmware.
- **libvirt package files the design touches**: `/etc/libvirt/qemu/networks/default.xml` and
  `networks/autostart/default.xml` exist (`owned by libvirt-qemu-12.3.0-r0`). `/etc/init.d/libvirt-guests`
  defaults: line 15 `*) LIBVIRT_SHUTDOWN="managedsave"`, line 19 `LIBVIRT_MAXWAIT=500`, line 184 starts guests
  unless `LIBVIRT_START = "no"`; `/etc/conf.d/libvirt-guests` has no active setting.
- **Man/doc pages**: `find $S -path '*/man/*' -type f`, `-path '*/share/doc/*'` → nothing; docs live in
  uninstalled `-doc` packages, so "strip man/doc pages" has nothing to remove.
- **tzdata**: `apk info -s tzdata` 441 KiB; `usr/share/zoneinfo` 1552 KiB (du); one zone's file about 3 KB.
- **Tailscale files** (`apk info -L`): `usr/sbin/tailscaled`, `usr/bin/tailscale`, `usr/libexec/tailscale/resolvconf`,
  `usr/lib/modules-load.d/tailscale.conf`, `etc/doas.d/tailscale.conf`, `etc/logrotate.d/tailscale`;
  tailscale-openrc: `etc/init.d/tailscale`, `etc/conf.d/tailscale`.

## 3. zfs-lts vs linux-lts

From the fetched apks (`tar -xzOf zfs-lts-6.18.54-r0.apk .PKGINFO`, `tar -tzf`, `modinfo` from kmod 34.2
`+ZSTD +XZ +ZLIB +OPENSSL`, which reads `.ko.gz` directly):

- zfs-lts `.PKGINFO`: `depend = linux-lts=6.18.54-r0`, `provides = spl-vanilla=6.18.54-r0`,
  `install_if = zfs linux-lts=6.18.54-r0`, `size = 35068329` (33.44 MiB installed). **No dependency on a
  `zfs` userland version** — userland/module agreement is checkable only via modinfo.
- Kernel release string: linux-lts ships `lib/modules/6.18.54-0-lts/`; zfs-lts ships
  `lib/modules/6.18.54-0-lts/extra/zfs.ko.gz` and `extra/spl.ko.gz`; `file vmlinuz-lts` → `version
  6.18.54-0-lts (buildozer@build-3-24-x86_64) #1-Alpine SMP PREEMPT_DYNAMIC 2026-09-28 09:04:39`.
- `modinfo -F version zfs.ko.gz` → `2.4.4-1` (spl.ko.gz too); `modinfo -F vermagic` → `6.18.54-0-lts SMP preempt
  mod_unload modversions`. `zfs` apk = `2.4.4-r0` → upstream parts agree (2.4.4).
- Sizes: zfs.ko.gz 33530195 B (31.98 MiB); zfs-lts `lib/modules` du 33.5 MiB. linux-lts: `size = 159837279`
  (152.43 MiB installed); `lib/modules` 3774 `.ko*` files, 131.2 MiB by tar sizes, **143 MiB by du**;
  `boot/` holds `vmlinuz-lts` (14590976 B = 13.92 MiB; no version in the file name),
  `config-6.18.54-0-lts`, `System.map-6.18.54-0-lts`; no `lib/firmware`.

## 4. Paths inside the pinned apks

- **systemd-boot 260.2-r0**: the package's only payload is `usr/lib/systemd/boot/efi/systemd-bootx64.efi`
  (111104 B; `PE32+ executable for EFI (application), x86-64`; contains `#### LoaderInfo: systemd-boot
  260.2-0 ####`). No `bootctl`, no `depend` lines in `.PKGINFO`.
- **ovmf 0.0.202605-r0**: `usr/share/OVMF/OVMF.fd` (4194304 B), `usr/share/OVMF/OVMF_CODE.fd` (3653632 B),
  `usr/share/OVMF/OVMF_VARS.fd` (540672 B), `usr/share/ovmf/bios.bin -> ../OVMF/OVMF.fd`. No secure-boot
  variant and **no firmware descriptor JSON**. Separately, **qemu-system-x86_64 itself** ships
  `/usr/share/qemu/firmware/50-edk2-x86_64-secure.json` and `60-edk2-x86_64.json` pointing at
  `/usr/share/qemu/edk2-x86_64-secure-code.fd`, `edk2-x86_64-code.fd` (3653632 B each) and
  `edk2-i386-vars.fd` (540672 B, package `qemu-edk2-i386-vars`), all present in the staging root.
- **intel-ucode 20260812-r0**: `boot/intel-ucode.img` (15265040 B = 14.56 MiB; `ASCII cpio archive (SVR4 with no
  CRC)`, i.e. already an early-microcode cpio) + `usr/share/licenses/intel-ucode/LICENSE`.
- **zfs-scripts**: see section 7.

Fetched apk sizes: linux-lts 146280188 B (139.50 MiB), zfs-lts 34643627 B (33.04 MiB), zfs-scripts
29190468 B (27.84 MiB), intel-ucode 15073509 B (14.38 MiB), ovmf 2835808 B (2.70 MiB), systemd-boot 54947 B
(0.05 MiB). sha256 on 2026-10-03:

```
1d02a1b74a8a09c476a3c01782c0b8613ae2935988e65d4d31e6bef44dfb8b64 linux-lts-6.18.54-r0.apk
e0d47e132a0be2305843ec0b1e8c76998a46ad5abd8cfca8eb61ab814b4b7566 zfs-lts-6.18.54-r0.apk
45ab56a58e9df40dede697bbe5de138db461edbd1446e0b723b56f60e5a599bd intel-ucode-20260812-r0.apk
eeef3a0919785d1993dc699f2ca455ad1a84dded86050d7ddfdabdaf954406ce systemd-boot-260.2-r0.apk
e1072302b36a5e43c600b8ae06e901cc8c8cf184980673167eed377a9519c9d0 zfs-scripts-2.4.4-r0.apk
abbfe6ee4a2b2d19a3a7c140c253015deed098d9731a0326db6465740d747846 ovmf-0.0.202605-r0.apk
```

## 5. Signatures, pinning, and what happens when a version leaves the mirror

**Signatures.**
- All six apks are v2-format (first bytes `1f 8b 08 00`, gzip) even under apk-tools 3.0.8, each signed by
  `.SIGN.RSA.alpine-devel@lists.alpinelinux.org-6165ee59.rsa.pub`.
- `apk verify <file>` → `…: OK`, rc 0 for all six. With one byte flipped mid-file → `file format is invalid or
  inconsistent`, rc 1. With an empty `--keys-dir` → `UNTRUSTED signature`, rc 3.
- `apk fetch` itself verifies: from a local repo whose `chrony-4.8-r7.apk` was tampered,
  `ERROR: chrony-4.8-r7: file format is invalid or inconsistent` and no file is left in `-o`.
  `apk add` of the tampered package → rc 1 **but leaves a partial root** (`1 error; 1661 KiB in 6 packages`),
  so the build must stop on any non-zero rc.
- A tampered `APKINDEX.tar.gz` is only a **WARNING** (`opening …/APKINDEX.tar.gz: file format is invalid or
  inconsistent`); its packages just become unavailable (here → `unable to select packages`).

**Pinning.**
- `apk add name=ver` works and is recorded in `/etc/apk/world` as `busybox=1.37.0-r31` (`/etc/apk/arch` =
  `x86_64` from `--arch`).
- A version the index no longer has fails hard: `apk add -s linux-lts=6.18.53-r0` → `ERROR: unable to select
  packages: linux-lts-6.18.54-r0: breaks: world[linux-lts=6.18.53-r0]`.

**dl-cdn keeps only the current version of each package on a branch.**
- The directory listing has exactly as many `.apk` links as the index has `P:` entries (main 5961/5961,
  community 22688/22688), and exactly one file for each of linux-lts, zfs-lts, zfs, systemd-boot, intel-ucode,
  zfs-scripts, qemu-system-x86_64, libvirt-daemon, swtpm, ovmf, tailscale, beszel-agent.
- The image's own packages superseded since 2026-09-17 (libcrypto3/libssl3 3.5.8-r0 → 3.5.9-r0):
  `libssl3-3.5.8-r0.apk` → `HTTP/2 404`, `x-cache: MISS, MISS`. `libcrypto3-3.5.8-r0.apk` → `HTTP/2 200` only from
  a stale CDN copy (`x-cache: HIT, HIT`, `age: 1617118`, absent from the listing).
- So a pinned version disappears from dl-cdn when that package is next rebuilt on the branch; there is no
  snapshot service to fall back on (no Alpine archive was found or checked; see Unverified).

**A frozen partial mirror reproduces the install offline, with Alpine's signatures intact.**
- Save both `APKINDEX.tar.gz` (main 528370 B, community 2517416 B as of `v3.24.2-74`/`-73`) plus the closure from
  `apk fetch -R --url -o DIR $SET` (181 files, 79 MiB; 158 from main, 23 from community), laid out as
  `<repo>/x86_64/`.
- `docker run --network none …` with `$S/etc/apk/repositories` = the two local dirs → `OK: 220.1 MiB in 181
  packages`, and `apk list --installed` is **identical** to the online install (`diff` empty).
- A package named by the frozen index whose file is missing fails cleanly (`nano-9.2-r0: package mentioned in
  index not found`).
- The base closure plus indexes is 82 MiB (du), before the five fetched inputs (214.8 MiB of apks: 139.50 + 33.04 + 27.84 + 14.38 + 0.05).

**Resolving without downloading, fetching by name, reusing unchanged apks** (2026-12-12, apk-tools 3.0.8-r0 in
`toweros-builder`, the v3.24 indexes `v3.24.4-314` main and `v3.24.4-313` community; R191).
- `apk fetch --simulate -R --url -o DIR htop` prints the closure's five URLs (`…/main/x86_64/htop-3.5.3-r0.apk`,
  `libncursesw`, `lsof`, `musl`, `ncurses-terminfo-base`), rc 0, and leaves DIR empty.
- `apk fetch` takes package names only: `htop=3.5.3-r0`, `htop~3.5.3` and `htop>=3.5.3-r0` each give `htop: unable
  to select package (or its dependencies)`, rc 1, though that version is the index's. A file already in `-o` with
  its size is skipped: a second `apk fetch --url -o DIR htop` prints no URL, rc 0.
- An index's members carry the time Alpine made it: main's `APKINDEX` member 2026-12-12 16:49 (its `DESCRIPTION`
  and `.SIGN` member too), community's 2026-12-11 13:43, while the fetch's `inputs.date` was 2026-12-12T22:38:31Z.
  Two fetches of one snapshot freeze the same index bytes and different `inputs.date`s.
- The example site's fetch, from the previous inputs of the same snapshot hard-linked in as `prev/`: `221 apks, 221
  unchanged since the previous inputs (hard links), 0 downloaded`, the whole fetch 5 s. With three apks removed from
  `prev/` and busybox's `C:` changed in its main index: `217 unchanged …, 4 downloaded`, the four the same bytes as
  before; both runs' `inputs.list` name the same 221 apks with the same sha256s, and the previous inputs still pass
  theirs.

**BusyBox 1.37's `cpio -o -H newc --ignore-devno` zeroes a device node's own number too** (2026-12-13, in
`toweros-builder`; R191). A tree of `.`, `dev/null` (`mknod c 1 3`) and a file: plain, `dev 0 80 rdev 1 3` on
`dev/null`; `--renumber-inodes`, inodes 1 to 4 in the list's order, `rdev 1 3` kept; `--ignore-devno`, `dev 0 0 rdev
0 0`. The base's `dev/console`, `null`, `random`, `urandom` and `zero` then unpacked as char 0:0, and a host's layer
build failed in a module's render.sh: `/tmp/.render.sh: line 42: can't create /dev/null: No such device or address`.

**A builder whose locked versions are gone** (2026-12-12; R191). The builder built on 2026-12-05 from the same tool
list, before the lock, differs from the lock taken on 2026-12-12 in seven of its 64 packages (`lock_check` in it, rc
1): `libffi: locked 3.8.3-r0, installed 3.8.2-r0`, `pyc`, `python3`, `python3-ndbm`, `python3-pyc` and
`python3-pycache-pyc0` (3.14.11-r0 locked, 3.14.10 installed) and `sqlite-libs` (3.54.1-r0, 3.53.4-r0): Alpine rebuilt
them in that week. A lock line the mirror no longer serves (`curl=8.0.0-r0`) makes the locked `apk add` fail with
`breaks: world[curl=8.0.0-r0]`; the Dockerfile then installs the tools at their newest, and `lock_check` names the one
line that differs (`curl: locked 8.0.0-r0, installed 8.23.0-r0`). Three builds of one recipe with `--provenance=false
--sbom=false` gave one image id.

**What writes the image, and a bump** (2026-12-13, in `toweros-builder`; R191). `lock_image` (`LOCK_IMAGE`'s ten roots
and their `D:` closure in `/lib/apk/db/installed`) is 36 of the builder's 64 packages: `acl-libs apk-tools busybox
busybox-binsh ca-certificates-bundle coreutils coreutils-env coreutils-fmt coreutils-sha512sum dosfstools kmod libapk
libattr libblkid libcrypto3 libeconf libfdisk libgcc libncursesw libsmartcols libssl3 libstdc++ libuuid lz4-libs lzo
mtools musl ncurses-terminfo-base sfdisk skalibs-libs squashfs-tools utmps-libs xz-libs zlib zstd zstd-libs`, the same
set a Python walk of the db gave; the seven packages of the week's drift above are all outside it. `sh
build/bump-lock.sh` the same day: `build/builder.lock is what Alpine serves now: nothing to bump` (the unlocked
`toweros-builder:bump` lists the lock's 64 lines exactly). In the builder, a lock with busybox's and curl's `-r`
changed refuses (`!busybox:1.37.0-r99>1.37.0-r31,curl:8.23.0-r99>8.23.0-r0`, rc 1), curl's alone warns, rc 0.

**overlayfs refuses a char 0:0** (2026-12-13, Docker 29, the container's `/tmp`): `mknod dev/null c 0 0` gives
`Operation not permitted` though the container has CAP_MKNOD (a char 0:0 is overlayfs's whiteout). check-neg's 0:0
case therefore patches the node's header in the repacked cpio instead.

**Two image stages of one inputs at two commits** (2026-12-13): `compare-roots.sh` with `tools/reproduce.allow` names
only the manifest's `TOWEROS_GIT_REV` line; `--strict` names 1363 entries more, each `(mtime 1797127198 -> 1797128748;)`,
the two commits' times: every file the build wrote, clamped to its own commit.

## 6. beszel-agent upstream (GitHub release v0.20.0)

From `curl https://api.github.com/repos/henrygd/beszel/releases/tags/v0.20.0` and
`curl -LO https://github.com/henrygd/beszel/releases/download/v0.20.0/<asset>` on the build host:

- Release `v0.20.0`, published `2026-09-19T15:33:25Z`, not prerelease. Latest is `v0.21.0`
  (`2026-10-02T17:34:33Z`). A 0.20.0 hub (image `henrygd/beszel:0.20.0`) reports `/beszel --version` →
  `beszel version 0.20.0`; its agent image is `henrygd/beszel-agent:0.20.0`.
- Static amd64 asset: **`beszel-agent_linux_amd64.tar.gz`** (4307176 B; no version in the name), sha256
  `f03b8ec7349a8133a0329ef50619bc3a97a7bb0a0e423866416ecc818cebc43c`. The glibc build is the separate
  `beszel-agent_linux_amd64_glibc.tar.gz`. The .debs are versioned (`beszel-agent_0.20.0_linux_amd64.deb`).
- Checksums: **`beszel_0.20.0_checksums.txt`** (3681 B, 37 lines). It uses sha256sum format
  (`<64 hex><two spaces><asset name>`, LF line endings) and covers every asset. Line 15:
  `f03b8ec7…c43c  beszel-agent_linux_amd64.tar.gz`. `sha256sum -c --ignore-missing` →
  `beszel-agent_linux_amd64.tar.gz: OK`. The API's per-asset `digest: sha256:…` matches. The release has
  **no signature asset** (no .sig/.asc/.pem in the asset list).
- Tarball contents: `LICENSE`, `readme.md`, `beszel-agent` (10215584 B = 9.74 MiB, sha256
  `7a028120c4c647a46c9df75871c27a83f330e1644e9e49de32be6eaeb86e4094`). `file`: `ELF 64-bit LSB executable,
  x86-64, … statically linked, Go BuildID=…, stripped`; no PT_INTERP.
- **Version command is `beszel-agent -v` or `beszel-agent --version`** → `beszel-agent 0.20.0`, rc 0 (help:
  `-v, --version  Show version information`; the subcommands are only `fingerprint`, `health`, `update`).
  **`beszel-agent version` is not a version command.** Without a key it exits 1 with `Failed to load public
  keys:no key provided: must set -key flag, KEY env var, or KEY_FILE env var`. With `KEY` set it **starts the
  agent**: `INFO Starting SSH server addr=:45876`, running until killed (`timeout 4`).

## 7. zfs-scripts: compatibility.d

- Path in the apk: **`usr/share/zfs/compatibility.d/`**. It holds 25 regular files + 30 symlinks, 9034 B of
  content. `openzfs-2.3` is a regular file (`openzfs-2.3-linux -> openzfs-2.3`, `openzfs-2.3-freebsd ->
  openzfs-2.3`); `openzfs-2.4` exists likewise.
- Extract only that dir: `tar -xzf zfs-scripts-2.4.4-r0.apk -C <root> usr/share/zfs/compatibility.d`. With
  busybox tar in alpine:3.24.2 → rc 0; it extracts files and symlinks and nothing else (`find /tmp/x` shows only
  `usr/share/zfs/compatibility.d/…`).
- `openzfs-2.3` lists 44 features (`allocation_classes` … `zstd_compress`, incl. `block_cloning`, `fast_dedup`,
  `raidz_expansion`, `longname`, `large_microzap`).
- zpool/libzfs look in both `/etc/zfs/compatibility.d` and `/usr/share/zfs/compatibility.d`
  (`grep -ao` over `/usr/sbin/zpool`, `libzfs.so.7`). The `zfs` and `zfs-libs` apks contain no `compatibility.d`.
- zfs-scripts unpacks to 33.8 MiB, of which `usr/share/zfs/zfs-tests` is 33.54 MiB.

---

## Cross-check against the plan

**Confirmed**
- The plan's versions: linux-lts 6.18.54-r0 / `6.18.54-0-lts`, zfs-lts 6.18.54-r0, zfs 2.4.4-r0, modinfo `2.4.4-1`,
  systemd-boot 260.2-r0, qemu 11.0.3, libvirt 12.3.0, swtpm 0.10.2, ovmf 0.0.202605, no edk2-ovmf,
  intel-ucode 20260812, eudev 3.2.14 (libkmod), kmod 34.2, beszel-agent 0.18.7 (edge 0.21.0), samba 4.23.8.
- The plan's repos: qemu, libvirt, swtpm, libtpms, ovmf, beszel-agent in community; kernel, ZFS, Samba,
  OpenSSH in main; v3.24 EOL 2028-06-01.
- The plan's root: `--initdb` gives `/sbin/init` (busybox) and no `/init`.
- The plan's sizes: Samba +40 MiB / 25 packages; python3 via libnbd; no ssh/scp/sftp, smbclient, xmllint,
  xmlstarlet; zfs has no compatibility.d, zfs-scripts 29 MB apk / 34 MiB / compat 9 KB; vmlinuz 14.6 MB;
  intel-ucode 15 MB; zfs.ko 33.5 MB; zfs 35 MB.
- The plan's package list: every named package exists under that exact name; `apk fetch` of the five checks signatures;
  `--root --initdb` runs install scripts in an unprivileged container; compatibility.d path and extraction;
  zfs-lts → same linux-lts; the `cut -d- -f1` comparison holds; asset name `beszel-agent_linux_amd64.tar.gz`
  (non-glibc, static) and `beszel_<ver>_checksums.txt`.
- The plan's beszel version: 0.20.0, a published release (section 6).

**Contradicted / imprecise**
- The plan's "`beszel-agent version` disagrees with the pin" → wrong command; use `beszel-agent --version`
  (section 6). As written, the check fails (rc 1) or, with KEY set, starts the agent and hangs the build.
- The plan's "the package set installs 233 MiB" → apk reports **220.1 MiB** (sum of installed sizes); 233 MiB
  matches `du` of the root minus the 3 MiB apk cache. State which measure the footprint gate uses.
- The plan's "modules 142 MB" → 131.2 MiB by file sizes, 143 MiB by du (3774 `.ko*` files).
- The plan's "python3 (via libnbd)" → the full chain is `libvirt` → `librbd19` → `libnbd` → `python3~3.14`, which
  cannot be excluded; but 11.1 MiB of `.pyc` can be (`!python3-pycache-pyc0`).
- The plan's "Strip man/doc pages" → there are none in the root.

## Unverified

- Whether libvirt's `<os firmware='efi'>` autoselection would pick QEMU's bundled edk2 over Alpine's `ovmf`.
  Inferred from the descriptor JSONs only, not run.
- That the community repository is supported only until 3.25. `releases.json` carries one
  `eol_date` per branch, not per repository.
- Whether any Alpine archive of superseded packages exists (not searched beyond dl-cdn).
- The content of `usr/lib/modules-load.d/tailscale.conf` (not read), and whether OpenRC's `modules` service
  reads `/usr/lib/modules-load.d`.
- Rootless Docker / Podman behaviour: only Docker-default caps vs. `--cap-drop SYS_CHROOT` were tested.
- The plan's kernel-config claims are out of this topic's scope and were not checked here.
