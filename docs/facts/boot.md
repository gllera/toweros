# Facts: boot loader, efivars, OpenRC, busybox init, watchdog

> Measured on Alpine 3.24.2 with linux 6.18.54 (2026-10-03). Later builds record Alpine 3.24.4 with linux 6.18.67; these figures are not re-measured.

Fact-check of the project's original plan (the maintainer's, kept private): the boot loader, early boot, OpenRC,
bless, the watchdog and the update path, and the boot checks that test them. Measured 2026-10-03 on the build host
(x86_64) in unprivileged `alpine:3.24.2` containers (QEMU with `--device /dev/kvm` only; no `--privileged`, no loop
devices), in a scratch dir removed afterwards; no real machine was touched. "The plan" below is that plan.

Versions seen (`apk search -x`, Alpine v3.24.2 index): systemd-boot **260.2-r0**, linux-lts **6.18.54-r0**,
busybox / busybox-openrc / busybox-static **1.37.0-r31**, openrc **0.63.2-r0**, udev-init-scripts-openrc 35-r1,
zfs-openrc 2.4.4-r0, libvirt-daemon-openrc 12.3.0-r0, openssh-server-common-openrc 10.3_p1-r1, chrony-openrc
4.8-r7, smartmontools-openrc 7.5-r0, samba-server-openrc 4.23.8-r0, ovmf 0.0.202605-r0, QEMU 11.0.3.

Upstream sources read (fetched with curl, cited as `file:function`):

| Source | How |
|---|---|
| systemd **v260.2** | `github.com/systemd/systemd/archive/refs/tags/v260.2.tar.gz` (`meson.version` = `260.2`); v257/v258/v259/v260.5/v261/v262 single files via `raw.githubusercontent.com/systemd/systemd/<tag>/...` |
| Linux **v6.18.54** | `git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain/<file>?h=v6.18.54` (Makefile: `SUBLEVEL = 54`) |
| busybox **1.37.0** | `busybox.net/downloads/busybox-1.37.0.tar.bz2`, sha256 `3311dff3…043a4` = the published `.sha256`; Alpine patches + config from `gitlab.alpinelinux.org/alpine/aports/-/raw/3.24-stable/main/busybox/` (`pkgver=1.37.0`, `pkgrel=31`) |
| OpenRC **0.63.2** | `github.com/OpenRC/openrc/archive/refs/tags/0.63.2.tar.gz` |
| libvirt **v12.3.0**, QEMU **v11.0.3** | `gitlab.com/libvirt/libvirt/-/raw/v12.3.0/...`, `gitlab.com/qemu-project/qemu/-/raw/v11.0.3/...` |
| Alpine init scripts | installed into a staging root: `apk add --root /w/root --initdb ... busybox-openrc openrc eudev-openrc zfs-openrc libvirt-daemon-openrc openssh-server chrony-openrc smartmontools-openrc samba-server-openrc ...` |

---

## 1. systemd-boot 260.2

### 1.1 The package and the binary

| Fact | Evidence |
|---|---|
| `systemd-boot-260.2-r0` ships exactly one file and no deps. | `apk info -L systemd-boot` -> `usr/lib/systemd/boot/efi/systemd-bootx64.efi`; `apk info -R` -> (empty); size 111104 B, sha256 `981b183d659e2a8456017a552ab88f2063506b62e2c0d11ae82d29b96aae3302` |
| It identifies as 260.2. | `strings -a` -> `systemd-boot 260.2-0 (x64)`, `systemd-boot.alpine,1,Alpine Linux,systemd-boot,260.2`; booted guest: `LoaderInfo ... val=[systemd-boot 260.2-0]` |
| Both `LoaderEntryDefault` and **`LoaderEntryPreferred` exist in 260** (Preferred is new in v260). | `strings -el` -> `LoaderEntryDefault`, `LoaderEntryPreferred`, `Preferred boot entry selected.`, `Default boot entry selected.`; NEWS "CHANGES WITH 260" l.269: "A new LoaderEntryPreferred setting has been added ... will skip entries that have the tries-left counter set to zero." Guest `LoaderFeatures` = `ff ff 0f 00` -> bits 0-19 incl. bit 4 (boot counting) and bit 19 (LoaderEntryPreferred) per docs/BOOT_LOADER_INTERFACE.md |
| Other variables it knows: `LoaderEntrySysFail`, `LoaderSysFailReason`, `LoaderEntryLastBooted`, `LoaderConfigTimeout`, `LoaderConfigTimeoutOneShot`, `LoaderConfigConsoleMode`, `LoaderSystemToken`, path `\loader\random-seed`. | `strings -el systemd-bootx64.efi` |

### 1.2 Boot counting: syntax, rename, "bad", ordering

* **Syntax** (`src/boot/boot.c:boot_entry_parse_tries`): the counter is the text after the **last** `+`,
  `LEFT` then optional `-DONE`, and must be immediately followed by the suffix (`.conf`, compared
  case-insensitively): `/* We want the last "+". */` ... `if (!strcaseeq16(counter, suffix)) return;`.
  Series from the source comment: `foobar+3.efi → foobar+2-1.efi → foobar+1-2.efi → foobar+0-3.efi → STOP!`.
  `next_name` = `LESS_BY(tries_left, 1u)` and `MIN(tries_done + 1, INT_MAX)`, so a `+0-N` entry is renamed
  `+0-(N+1)` when it is booted.
* **Rename on boot** (`boot.c:boot_entry_bump_counters`): returns early only if `tries_left < 0` (no counter);
  otherwise `SetInfo` renames the file, `Flush`es, then
  `efivar_set_str16(..., u"LoaderBootCountPath", new_path, 0)`. Called from `run()` right before
  `save_selected_entry()` and starting the kernel.
* **Bad** = `tries_left == 0`. **Ordering** (`boot.c:boot_entry_compare`): first
  `CMP(a->tries_left == 0, b->tries_left == 0)` ("Order entries that have no tries left to the end of the
  list"), then sort-key (none here), then `-strverscmp_improved(id_a, id_b)` (newest version first), then more
  tries left first, then fewer done first.
* **Version sort**: `src/fundamental/string-util-fundamental.c:strverscmp_improved` treats `-` and `.` as
  separators and compares numeric segments numerically (leading zeros skipped, longer = newer), so
  `toweros-20261003.10` sorts above `.9`. Confirms the plan ("sd-boot orders ids by version comparison").
* **Default choice with no `default`/`preferred`** (`boot.c:config_select_default_entry`): order is
  SysFail -> **OneShot** (`check_assessment=false`) -> Preferred efivar (`check_assessment=true`, skips bad) ->
  `preferred` in loader.conf -> **Default efivar** (`check_assessment=false`, may pick a bad entry) ->
  `default` in loader.conf -> "select the first suitable entry" = first entry in sorted order whose type may
  auto-select (`LOADER_TYPE_MAY_AUTO_SELECT` includes `LOADER_LINUX`) — **bad entries are not excluded here**,
  so when every versioned entry is bad, the first bad one boots (and is renamed again).
* **Entry dropped if its `linux` file is missing** (`boot.c:boot_entry_add_type1`):
  `/* Check existence of loader file */ ... err = root_dir->Open(root_dir, &handle, entry->loader, ...); if (err != EFI_SUCCESS) return;`
  Only the `linux` (loader) path is checked, not `initrd` paths. Confirms the plan.
* **Entry ids**: `boot_entry_parse_tries` sets `entry->id = xasprintf("%.*ls%ls", prefix_len - 1, file, suffix)`
  = file name **without the counter but with `.conf`**; ids without a counter are `xstrdup16(file)`; then
  `strtolower16(entry->id)`. v258's `boot.c` still did `entry->id = xstrdup16(file)` before parsing (counter
  kept); v259's has the `xasprintf` stripping (`grep` of each tag's boot.c). **Confirms the plan "sd-boot ≥259
  strips counters from ids".** Note docs/BOOT_LOADER_INTERFACE.md recommends ids *without* `.conf`; the 260.2
  code keeps it — the measured value is authoritative (§2).

### 1.3 Variables (all GUID `4a67b082-0a4c-41cf-b6c7-440b29bb8c4f`)

| Variable | Content / attributes (measured in §2 unless noted) |
|---|---|
| `LoaderEntrySelected` | id of the booted entry, e.g. `toweros-20261003.2.conf` (counter stripped, `.conf` kept, lowercased); attrs `06000000` = BS\|RT (volatile); written by `save_selected_entry()` every boot |
| `LoaderBootCountPath` | ESP-relative path, **backslashes**, of the file *after* the rename: `\loader\entries\toweros-20261003.2+2-1.conf`; attrs `06000000` (volatile, gone after the next reset); **also set when a `+0` (bad) entry is booted** (run B, §2) |
| `LoaderEntries` | all ids, NUL-separated, in menu order; an entry with missing `linux` is absent; `auto-reboot-to-firmware-setup` appended |
| `LoaderEntryOneShot` | UTF-16LE NUL-terminated id; read then **deleted** by sd-boot (`efivar_unset(..., EFI_VARIABLE_NON_VOLATILE)`, `config_load_defaults`) **whether or not it matched**; matched with `efi_fnmatch` (glob) against the lowercased id, so it must be `<id>.conf`; matches bad entries too |
| `LoaderEntryDefault` / `LoaderEntryPreferred` | written NV by sd-boot only when changed at the menu: `d` sets/clears **Preferred**, `D` sets/clears **Default** (`menu_run`, keys `'d'`/`'D'`; written after leaving the menu with `EFI_VARIABLE_NON_VOLATILE`) |
| `LoaderConfigTimeout` | NV, written when `t`/`+` or `T`/`-` is pressed at the menu (`update_timeout_efivar`); it **overrides** loader.conf's `timeout` (`config_load_defaults` reads it after the file). From `timeout 3`, pressing `T`/`-` four times walks 3→2→1→0 (`menu-hidden`)→`menu-force`, which persists "Timeout disabled, menu will always be shown." = every later boot waits for a key |

### 1.4 random-seed

* 260.2 **never creates** `loader/random-seed` (`src/boot/random-seed.c:process_random_seed`): it opens
  `\loader\random-seed` with `EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE` only and returns on
  `EFI_NOT_FOUND`/`EFI_WRITE_PROTECTED`. If the file exists it is **rewritten on every boot** (`handle->Write`
  + `Flush`). Measured: after 5 boots `mdir ::loader` lists only `entries/` and `loader.conf` (§2).
* `bootctl install` writes one by default: `src/bootctl/bootctl.c:55: bool arg_install_random_seed = true;`,
  `bootctl-random-seed.c:install_random_seed` writes `loader/random-seed`.
* Later upstream (single-file fetches): **v261** adds `EFI_FILE_MODE_CREATE` when the file is absent and the
  firmware RNG seeded us ("If the file does not exist, but we are reasonably well seeded, create the seed
  file") — a machine with an EFI RNG would see 261 write the stick every boot; **v262** also creates it but
  skips when the volume is read-only or the file has `EFI_FILE_READ_ONLY` ("a way to explicitly turn off random
  seed handling"); **v260.5** backports the read-only checks but still never creates. Confirms the plan
  ("on 260.x ship none ... ≥262 with the FAT read-only attribute, never 261").

### 1.5 Menu, timeout, keys, failures

* `timeout 3` shows the menu with a countdown (serial: `Boot in 3s.` / `2s.` / `1s.`); editor defaults on
  (`config_load_defaults`: `.editor = true`). Keys (`menu_run`): `e`/`E` edit, `d` preferred, `D` default,
  `t`/`+`/`T`/`-` timeout efivar, `r`/`R` console mode (efivar `LoaderConfigConsoleMode`), `1`-`9` pick entry,
  `p` print, `h`/`?` help, `Q` quit. With timeout 0/hidden, a key within 100 ms of start opens the menu
  (`console_key_read(&key, 100 * 1000)`).
* **Start failure** (`run()`): `if (config.reboot_on_error == REBOOT_YES || (config.reboot_on_error == REBOOT_AUTO && entry->tries_left > 0))`
  -> "Failed to start boot entry. Rebooting in 5s."; otherwise `return err` to the firmware — the next entry
  is **not** tried. Measured in runs C/D (§2).

---

## 2. QEMU/OVMF experiment (stick layout, renames, efivars)

Build (container, unprivileged): `truncate -s 512M stick.img`; `printf 'label: gpt\nstart=2048, type=uefi, name="TOWEROS"\n' | sfdisk -q stick.img`;
`mkfs.vfat -F 32 -n TOWEROS --offset 2048 stick.img <sectors/2>` (pass the block count: without it mkfs.vfat
sizes to the end of the file, over the backup GPT — it warned `block count mismatch: found 523264 but assuming 522240`);
`mmd`/`mcopy -i stick.img@@1048576` for `EFI/BOOT/BOOTX64.EFI` (= systemd-bootx64.efi), `toweros/<id>/{vmlinuz,intel-ucode.img,rootfs.cpio.zst}`
(Alpine's `vmlinuz-lts`, `intel-ucode.img`, a zstd cpio with busybox-static + a test `/init` + `efivarfs.ko`,
`lpc_ich`, `iTCO_vendor_support`, `intel_pmc_bxt`, `iTCO_wdt`), `loader/loader.conf` = `timeout 3`, entries with
two `initrd` lines and `options console=ttyS0,115200 panic=10 tb.entry=<name>`, no `root=`.
Boot: `qemu-system-x86_64 -machine q35 -accel kvm -cpu host -m 1024 -drive if=pflash,...OVMF_CODE.fd,readonly=on -drive if=pflash,...vars.fd -device qemu-xhci,id=xhci -drive if=none,id=stick,format=raw,file=stick.img -device usb-storage,bus=xhci.0,drive=stick,bootindex=0 -serial stdio`.
Entries: `toweros-20261003.1.conf`, `toweros-20261003.2+3.conf`, `toweros-00000000.0.conf`, `toweros-20261003.3+0-3.conf`,
`toweros-20261003.9+0-3.conf`, `toweros-20261003.10+0-3.conf`, `toweros-20261003.20.conf` (`linux /toweros/missing/vmlinuz`).

| Result | Evidence (serial log / mtools) |
|---|---|
| The stick layout boots: OVMF removable-media path -> sd-boot -> EFI-stub kernel with **two initrds** (ucode + zstd cpio) and no `root=` -> the cpio's `/init` runs. | `Command line: initrd=\toweros\toweros-20261003.1\intel-ucode.img initrd=\toweros\toweros-20261003.1\rootfs.cpio.zst console=ttyS0,115200 panic=10 tb.entry=toweros-20261003.2+3`; `TB: === STEP 1 ===`; `LoaderImageIdentifier ... val=[\EFI\BOOT\BOOTX64.EFI]` |
| Menu order = non-bad by version desc, then bad by version desc; missing-`linux` entry dropped. | menu: `toweros-20261003.2+3`, `.1`, `00000000.0`, `.10+0-3`, `.9+0-3`, `.3+0-3`, `Reboot Into Firmware Interface`; `LoaderEntries` = `toweros-20261003.2.conf ; toweros-20261003.1.conf ; toweros-00000000.0.conf ; toweros-20261003.10.conf ; toweros-20261003.9.conf ; toweros-20261003.3.conf ; auto-reboot-to-firmware-setup` (no `.20`) |
| **`<id>+3.conf` is renamed to `<id>+2-1.conf`** before the kernel starts. | boot 1: `LoaderBootCountPath ... val=[\loader\entries\toweros-20261003.2+2-1.conf]`; first run's `mdir` after boot 1: `::/loader/entries/toweros-20261003.2+2-1.conf` |
| `LoaderEntrySelected` / `LoaderBootCountPath` visible in the guest; attrs and immutability. | `LoaderEntrySelected attrs=06000000 lsattr=----i--------------- size=52 val=[toweros-20261003.2.conf]`; `LoaderBootCountPath attrs=06000000 lsattr=----i--------------- size=92` |
| One-shot **without** `.conf` does not match; it is still consumed; the default (trial) boots again (+1-2). | boot 2: `LoaderEntrySelected ... [toweros-20261003.2.conf]`, `CountPath [...2+1-2.conf]`, `LoaderEntryOneShot <absent>` |
| One-shot `toweros-20261003.1.conf` boots that entry; a counter-less boot has no `LoaderBootCountPath`. | boot 3: `cmdline ... tb.entry=toweros-20261003.1`, `LoaderEntrySelected ... [toweros-20261003.1.conf]`, `LoaderBootCountPath <absent>` |
| Next plain boot (after a TCO reset) is the trial again (+0-3); the one after that falls back to `.1`, and `.2` moves into the bad group. | boot 4: `CountPath [...2+0-3.conf]`; boot 5: `Selected [toweros-20261003.1.conf]`, `LoaderEntries` = `.1 ; .0 ; .10 ; .9 ; .3 ; .2 ; auto-...` |
| Across 5 boots only the counted entry's **name** changed; no `loader/random-seed`. | file-level sha256 diff of `mcopy -s` trees: only `-…toweros-20261003.2+3.conf` / `+…toweros-20261003.2+0-3.conf` (same hash `d4facdce…`); `mdir -b ::loader` -> `entries/`, `loader.conf` |
| **Run B** — a lone `+0-1` entry boots every time and is renamed each boot; `LoaderBootCountPath` is set for it. | `STEP 1 ... Selected=[toweros-20261003.5.conf] CountPath=[\loader\entries\toweros-20261003.5+0-2.conf]`, `STEP 2 ... CountPath=[...5+0-3.conf]`; final `mdir`: `toweros-20261003.5+0-3.conf` |
| **Run C** — a `+1` trial with a truncated vmlinuz (1 MiB) + a good counter-less entry: sd-boot renames to `+0-1`, fails, reboots after 5 s, then boots the fallback. | serial: `Error loading EFI binary`, `Failed to start boot entry. Rebooting in 5s.`, then `STEP 1 entry=toweros-20261003.1 Selected=[toweros-20261003.1.conf] CountPath=[]`; `mdir`: `toweros-20261003.6+0-1.conf` |
| **Run D** — the same corrupt vmlinuz in a counter-less (blessed) entry: no reboot, the fallback is not tried, firmware ends waiting for a key. | `../src/boot/boot.c:2820@call_image_start: Error loading EFI binary \toweros\bad\vmlinuz: Unsupported`, `BdsDxe: No bootable option or device was found.`, `BdsDxe: Press any key to enter the Boot Manager Menu.` (QEMU then killed by `timeout`) |

---

## 3. efivarfs from busybox sh

Kernel side (`fs/efivarfs/*.c`, v6.18.54):
* `CONFIG_EFIVAR_FS=m` (`k/boot/config-6.18.54-0-lts`); `efivarfs.ko.gz` has no deps (`modinfo -F depends` empty).
* Each `write()` is one `SetVariable`: `file.c:efivarfs_file_write` takes the first 4 bytes as attributes
  (`if (attributes & ~(EFI_VARIABLE_MASK)) return -EINVAL;`) and the rest as data; a write with no data deletes.
  So the whole variable must go out in **one** write.
* Immutable: `inode.c:efivarfs_get_inode` -> `inode->i_flags = is_removable ? 0 : S_IMMUTABLE;` where
  `vars.c:efivar_variable_is_removable` is true only for names in `variable_validate[]` (Boot*, BootOrder,
  ConIn/Out, Lang, Timeout, ... and `LINUX_EFI_CRASH_GUID "*"`). Every `Loader*` variable is therefore
  immutable, **including one the OS just created** (`efivarfs_create` uses the same test). The flag is only a
  VFS flag: `efivarfs_fileattr_set` accepts only `FS_IMMUTABLE_FL`.

Measured in the guest (busybox 1.37.0 static, Linux 6.18.54):

| Step | Output |
|---|---|
| create `LoaderEntryOneShot` with one `printf` | `create OneShot rc=0`; hex `07 00 00 00 74 00 6f 00 … 2e 00 31 00 00 00` (attrs NV\|BS\|RT, UTF-16LE, NUL) ; `lsattr=----i---…` (immutable right after creation) |
| write it again | `/init: line 24: can't create /sys/firmware/efi/efivars/LoaderEntryOneShot-4a67…: Operation not permitted` |
| `chattr -i` then write | `chattr -i rc=0`, `rewrite OneShot after chattr -i rc=0`, `lsattr=--------------------` |
| `rm` without `chattr -i` | `rm: can't remove '…LoaderEntryOneShot-…': Operation not permitted` (also with `rm -f`); with stdin on the console tty, plain busybox `rm` **blocked** (first run hung there until the 420 s timeout) — `libbb/remove_file.c`: `access(path, W_OK) < 0 && !S_ISLNK(...) && isatty(0)` -> `"%s: remove '%s'? "` prompt |
| `chattr -i` then `rm` | `rm after chattr -i rc=0`, `LoaderEntryOneShot <absent>` |
| `cat tmpfile > var` | `cat-write rc=0`, read back `attrs=07000000 val=[cat-test]` |
| read back | `tail -c +5 <file> \| tr -d '\000'` -> `toweros-20261003.1.conf` |

Recipe used (ASCII ids; a single `printf` is a single write — proven by the read-back; keep payloads far below
musl's stdio buffer):

```sh
V=/sys/firmware/efi/efivars; G=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
u16() { s=$1; o=; i=0; while [ $i -lt ${#s} ]; do o="$o${s:$i:1}\\000"; i=$((i+1)); done; printf '%s' "$o\\000\\000"; }
setvar() { f=$V/$1-$G; [ -e "$f" ] && chattr -i "$f"; printf "\\007\\000\\000\\000$(u16 "$2")" > "$f"; }
setvar LoaderEntryOneShot "toweros-20261003.1.conf"     # the id MUST carry .conf
sel=$(tail -c +5 $V/LoaderEntrySelected-$G | tr -d '\000')
```

Alpine's busybox has `CONFIG_CHATTR=y`, `CONFIG_LSATTR=y`, `CONFIG_ASH_PRINTF=y` (aports `busyboxconfig`),
and the staging root has `/bin/chattr -> /bin/busybox`.

---

## 4. OpenRC 0.63.2

### 4.1 Shipped `depend()` (from the staging root; owner via `apk info --who-owns`)

| Script (package) | depend() |
|---|---|
| sshd (openssh-server-common-openrc) | `use logger dns`; `after entropy`; unless `rc_need` is set: if `print_listen_addresses` (= `sshd -G` listenaddress not 0.0.0.0/[::]) is non-empty -> `need net` + `ewarn "You are binding an interface in ListenAddress statement..."` |
| syslog (busybox-openrc) | `need clock hostname localmount`; `provide logger` |
| klogd (busybox-openrc) | `need clock hostname localmount logger`; `before net`; `keyword -vserver -lxc` |
| zfs-mount (zfs-openrc) | `do_depend`: `before localmount` if `/` is zfs else `after localmount`; `before bootmisc logger`; `after zfs-import sysfs`; `use mtab` |
| zfs-import (zfs-openrc) | `do_depend`: `before swap`; `after sysfs udev`. Start = `do_import` -> `ZPOOL_IMPORT_ALL_VISIBLE='no'` (conf.d/zfs:49) -> `do_verbatim_import`: `zpool import -c "$ZPOOL_CACHE" -N -a` **only if** `/etc/zfs/zpool.cache` exists |
| zfs-zed (zfs-openrc) | `do_depend`: `after zfs-mount localmount` |
| networking (openrc) | `need localmount hostname`; `want dev-settle`; `after bootmisc hwdrivers modules`; `provide net` |
| udev (udev-init-scripts-openrc) | `need sysfs dev-mount`; `use modloop`; `before checkfs fsck` |
| udev-trigger | `need udev`; `provide dev` |
| udev-settle | `need udev`; `after udev-trigger`; `provide dev-settle` |
| libvirtd (libvirt-daemon-openrc) | `need virtlogd`; `use ceph dbus iscsid virtlockd`; `after cgconfig corosync ebtables iptables ip6tables nfs nfsmount ntp-client ntpdportmap rpc.statd sanlock xenconsoled` |
| virtlogd | `after ntp-client ntpd nfs nfsmount corosync` |
| libvirt-guests | `use libvirtd` |
| watchdog (busybox-openrc) | `need dev`; `after hwdrivers`; plus `start_pre()` (fails if `WATCHDOG_DEV` empty); `command_args="${WATCHDOG_OPTS} -F ${WATCHDOG_DEV}"`, `pidfile="/run/watchdog.pid"`, `command_background=true`; conf.d: `#WATCHDOG_OPTS="-t 30"`, `WATCHDOG_DEV=""` |
| samba (samba-server-openrc) | `need net`; `after firewall`; `start_pre() { checkpath --directory "$piddir"; }` |
| chronyd | `need net`; `after firewall`; `provide ntp-client ntp-server`; `use dns` |
| acpid (**busybox-openrc**) | `need dev localmount`; `after hwdrivers modules` |
| crond (busybox-openrc) | `need localmount`; `need logger` |
| smartd | `need localmount`; `after bootmisc` |
| devfs / sysfs / cgroups | devfs `provide dev-mount`, `before dev`; sysfs none; cgroups `after sysfs` |
| hwclock / modules / sysctl / hostname | hwclock `provide clock`, `want modules`; modules `before hwclock hwdrivers`; sysctl `after clock`, `before bootmisc logger`; hostname `after clock` |

* conf.d cannot override a function the init script defines: `sh/openrc-run.sh.in` sources
  `$_conf_d/$RC_SVCNAME` (l.274-275) **before** `sourcex "$RC_SERVICE"` (l.293). Confirms the plan for the
  baked watchdog and samba scripts.
* `/etc/inittab` (alpine-baselayout-data-3.7.2-r1): `::sysinit:/sbin/openrc sysinit`, `::sysinit:/sbin/openrc boot`,
  `::wait:/sbin/openrc default`, tty1-6 `respawn` gettys, ttyS0 commented, `::ctrlaltdel:/sbin/reboot`,
  `::shutdown:/sbin/openrc shutdown`.

### 4.2 Cycles: OpenRC breaks them silently

* No message: OpenRC 0.63.2's source has no "circular"/"dependency loop" message (`grep -rni circular src sh`
  -> only `queue.h` comments); the binaries' only loop string is `Loop detected in stacked runlevels...`.
  `src/librc/librc-depend.c:visit_service` just returns on an already-visited service, and
  `rc_deptree_update` has "Phase 5 - Remove broken before directives" (drops the `iafter`).
* Demo (chroot into the staging root, `rc-depend -u`): `cyca: need cycb` + `cycb: after cyca` ->
  `* Caching service dependencies ... [ ok ]`, start order `cycb cyca`, `rc-depend -t iafter cycb` -> `cycb`
  (the `after` was dropped, nothing logged).
* the plan's rejected layout, modeled with the real scripts (`rc-depend -a -s -t ineed,iuse,iwant,iafter`
  over sysinit+boot, as `rc_deptree_order` does), ListenAddress 192.0.2.10 in sshd_config:
  - A) import + zfs-mount + syslog + klogd + sshd in boot, stock deps:
    `... zfs-import zfs-mount syslog klogd networking sshd` -> **sshd starts after the import**.
  - B) + `rc_after="sshd"` for zfs-import: `... networking sshd zfs-import zfs-mount syslog klogd` —
    klogd's `before net` and sshd's `use logger` silently lost (`iafter(syslog)` now lists `sshd`).
  This confirms the plan's reasoning ("OpenRC breaks [them] at a point of its own choosing": sshd after the
  import, or syslog/klogd reordered) — but the smoke check 'no "circular dependency" in the boot log'
  can never fire (see contradictions).
* The plan's chosen split modeled with stubs for toweros-early (`after devfs sysfs; before udev`), baked watchdog
  (`after toweros-early; before udev`), toweros-bless, zfs-import (`after udev-settle`), tower-state/pstore-archive/
  zfs-import-hdd/syslog/klogd/virtlogd/libvirtd `rc_after` as in the plan:
  - sysinit: `sysfs cgroups devfs toweros-early watchdog udev udev-trigger udev-settle`
  - boot: `modules hwclock hostname fsck root localmount networking sshd sysctl toweros-bless`
    (networking's `need localmount` pulls in localmount/fsck/root)
  - default: `zfs-import tower-state ... syslog klogd ... virtlogd libvirtd libvirt-guests pstore-archive smartd zfs-import-hdd zfs-zed`
  No reordering against the stated constraints. **sysctl runs after networking and sshd** (no dependency
  links them; list order decides) — see contradictions.

---

## 5. libvirt-guests

* conf.d variables (all commented): `LIBVIRT_URIS` (`qemu:///system`), `LIBVIRT_SHUTDOWN` (`managedsave`),
  `LIBVIRT_MAXWAIT` (`500`), `LIBVIRT_START` (`yes`), `LIBVIRT_IGNORE_AUTOSTART` (`no`), `LIBVIRT_NET_SHUTDOWN` (`yes`).
  init.d: `*) LIBVIRT_SHUTDOWN="managedsave" ;;`, `[ -z ${LIBVIRT_MAXWAIT} ] && LIBVIRT_MAXWAIT=500`.
* Errors discarded: `do_virsh() { ... LC_ALL=C virsh -c ${hvuri} "$@" 2>/dev/null | head -n -1; }` and
  `do_virsh "${uri}" ${shutdown_type} ${uuid} > /dev/null`.
* The wait loop counts down only in shutdown mode:
  ```sh
  while [ ${dom_count} -gt 0 ] && [ ${counter} -gt 0 ] ; do
      dom_count="$(libvirtd_dom_count ${uri} ${persist})"
      sleep 1
      if [ "${shutdown_type}" = "shutdown" ]; then
          counter=$((${counter} - 1))
      fi
      printf "."
  done
  ```
  then, in shutdown mode only, `eerror "  ${dom_name} forcibly stopped"` + `destroy`. `stop()` runs this for
  `--persistent` then `--transient` domains (transient are always `shutdown`), so the worst case is two
  MAXWAIT rounds, each iteration > 1 s (a `virsh list` per tick). `start()`: `[ "x${LIBVIRT_START}" = "xno" ] && return 0`.
* Why managedsave never ends on a VFIO guest (code chain, not run on real VFIO): libvirt
  `qemu_driver.c` save path -> `qemuMigrationSrcIsAllowed(vm, false, VIR_ASYNC_JOB_SAVE, 0)`; with QEMU's
  `QEMU_CAPS_MIGRATION_BLOCKED_REASONS` it asks QEMU for blockers -> `"cannot migrate domain: %1$s"`; QEMU
  11.0.3 `hw/vfio/migration.c:vfio_migration_realize` registers a blocker when `vfio_migration_init` fails
  (`-ENOTTY` -> "VFIO migration is not supported in kernel"). The refusal is discarded by `2>/dev/null`, the
  domain stays running, the managedsave loop never decrements -> hang. Confirms the plan.

### 5.1 `rc_after="nfs samba"` orders libvirt-guests' stop before theirs

Measured 2026-12-13, an `alpine:3.24` container with `apk add openrc` (0.63.2, `[DOCKER]` mode), nothing of it in the
repo. Mock services that log their start and stop: `netx` (no deps), `libvirtd` (`use netx`), `libvirt-guests`
(`use libvirtd`, as the shipped one), all three in `default`; `nfs` and `samba` (`need netx`) in no runlevel, started by
hand with `rc-service` after `openrc default`. Then `rc-update -u` and `openrc shutdown` (rc.c `do_stop_services`: the
started services sorted by `ineed iwant iuse iafter`, stopped in reverse), the deptree rebuilt before each run:

| conf.d/libvirt-guests | `openrc default` starts | `openrc shutdown` stops |
|---|---|---|
| none | netx, libvirtd, libvirt-guests | samba, nfs, **libvirt-guests**, libvirtd, netx |
| `rc_after="nfs samba"` | netx, libvirtd, libvirt-guests | **libvirt-guests**, samba, nfs, libvirtd, netx |
| same, nfs and samba not installed | netx, libvirtd, libvirt-guests | libvirt-guests, libvirtd, netx |

* Without the line the order is not constrained to the one wanted: nothing links them, and the server stopped first.
* Why it matters: a guest holding a `hard` mount of a host share unmounts it while the share is still served, instead
  of hanging on a server that is gone.
* At boot the line makes libvirt-guests neither wait for nor start nfs and samba: `after` is ordering only, and the two
  are in no runlevel.
* A restart or stop of nfs or samba never touches libvirt-guests: with the line set and all three started,
  `rc-service nfs restart`, `samba restart`, `nfs stop` and `nfs start` each logged only that service's own
  stop/start, and `rc-service libvirt-guests status` stayed `started` after every step (`after` binds an ordering,
  not a dependency).
* `/run/openrc/deptree` holds `iafter` nfs and samba for libvirt-guests and `ibefore` libvirt-guests for each of them.

---

## 6. busybox init

* Action types (`init/init.c`): `SYSINIT` and `WAIT` are run and waited for; `ONCE` "Start these after WAIT and
  *dont* wait for completion"; `run_actions()` iterates the inittab list in file order and calls `waitfor(pid)`
  for `SYSINIT | WAIT | CTRLALTDEL | SHUTDOWN`.
* Signals: `init_main` blocks SIGINT, SIGQUIT, SIGPWR, SIGUSR1, SIGTERM, SIGUSR2, SIGHUP, SIGCHLD
  (`sigprocmask(SIG_BLOCK, &G.delayed_sigset, NULL)`) and consumes them only in `check_delayed_sigs()`, called
  after the SYSINIT group, after the WAIT group, and in the main loop; `RESPAWN | ASKFIRST` (gettys) first run
  in the main loop after `run_actions(ONCE)`. So a hung `::wait:` (or `::sysinit:`) action blocks gettys,
  Ctrl-Alt-Del and a plain `reboot`. Confirms the plan.
* **Alpine patch** `0001-init-add-support-for-separate-reboot-action.patch` (in 1.37.0-r31's APKBUILD) adds a
  **`::reboot:`** action: `if ((sig != SIGTERM) || (run_actions(REBOOT) == 0)) { (void)run_actions(SHUTDOWN); }`
  — `reboot` (SIGTERM) runs the `reboot` actions and runs the `shutdown` actions **only if there are no
  `reboot` lines**; `poweroff`/`halt` run `shutdown`. REBOOT actions are also waited for.
* After the shutdown/reboot actions `run_shutdown_and_kill_processes` does `kill(-1, SIGTERM)`, `sync()`,
  `sleep1()`, `kill(-1, SIGKILL)`, `sync()` (global syncs: they block on a suspended pool, after
  toweros-deadline has already dropped the watchdog daemon), then `pause_and_low_level_reboot`.
* `reboot`/`halt` applet (`init/halt.c:halt_main`): `if (!(flags & 2)) /* no -n */ sync();` comes before the
  `-f` test, so `-f` alone still syncs; with `-f` it calls `reboot(magic)` directly, without `-f` it signals
  PID 1 (`CONFIG_FEATURE_CALL_TELINIT` unset, `CONFIG_LINUXRC` unset). `/sbin/reboot -> /bin/busybox` in the
  staging root. Confirms the plan.

---

## 7. busybox watchdog applet

`miscutils/watchdog.c` (1.37.0):
* `-T N` = `htimer_duration` (default 60000 ms), `-t` default **`stimer_duration = htimer_duration / 2`**;
  plain numbers are seconds (`suffixes`: `"ms"` x1, `""` x1000). `-T 180` -> `WDIOC_SETTIMEOUT` 180 s and a
  write every 90 s. Confirms the plan.
* Ping = `write(3, "", 1)` (a NUL byte). Magic close only on a caught signal:
  `bb_signals(BB_FATAL_SIGS, shutdown_on_signal)` -> `shutdown_watchdog()` writes `'V'` and closes. SIGKILL
  closes without `'V'`.
* **Alpine builds it with `CONFIG_FEATURE_WATCHDOG_OPEN_TWICE=y`** (aports busyboxconfig l.862): `watchdog_open`
  opens, magic-closes, re-opens. Under nowayout every daemon start logs
  `watchdog: watchdog0: nowayout prevents watchdog being stopped!` + `watchdog: watchdog0: watchdog did not stop!`
  (seen at `[1.575185]`/`[1.576160]`, right after `watchdog -T 20 /dev/watchdog`, before any kill).
* Writes its own pidfile (`write_pidfile_std_path_and_ext("watchdog")`, `CONFIG_PID_FILE_PATH="/run"`), the
  same path OpenRC's stock script uses.

---

## 8. Kernel watchdog core + iTCO_wdt, 6.18.54

> **Superseded for the armed device (design R124):** a TCO v6 that the firmware locks never resets (`TCO_LOCK` +
> `TCO_SMI_EN`: the firmware owns it); towerOS arms **softdog** (`nowayout=1 soft_panic=1`, `-T 360`) and
> blacklists iTCO_wdt. The core facts below (release ping, no pinging after a nowayout close) hold for softdog too.

* Config: `CONFIG_WATCHDOG_CORE=y`, `# CONFIG_WATCHDOG_NOWAYOUT is not set` (so `options iTCO_wdt nowayout=1`
  is needed, as the plan has), `CONFIG_WATCHDOG_SYSFS=y`, `CONFIG_ITCO_WDT=m`, `CONFIG_LPC_ICH=m`,
  `CONFIG_I2C_I801=m`, `CONFIG_MFD_INTEL_PMC_BXT=m`. `iTCO_wdt.ko` depends on **`intel_pmc_bxt,iTCO_vendor_support`**
  (`modinfo -F depends`). `modules.builtin.modinfo`: `watchdog.parm=stop_on_reboot:Stop watchdogs on reboot (0=keep watching, 1=stop)`.
* `watchdog_dev.c:watchdog_write` clears `_WDOG_ALLOW_RELEASE` and sets it if any byte is `'V'`, then pings.
* `watchdog_dev.c:watchdog_release` (`int err = -EBUSY;`): stops only if `_WDOG_ALLOW_RELEASE` or no
  `WDIOF_MAGICCLOSE` (iTCO advertises `WDIOF_MAGICCLOSE`); `watchdog_stop()` returns `-EBUSY` under
  `WDOG_NO_WAY_OUT` ("nowayout prevents watchdog being stopped!"); then
  `if (err < 0) { pr_crit("watchdog%d: watchdog did not stop!\n", wdd->id); watchdog_ping(wdd); }`.
  `WDOG_ACTIVE` stays set, and `watchdog_need_worker` only feeds a device that is *not* active
  (`t && !watchdog_active(wdd) && watchdog_hw_running(wdd)`) or whose timeout exceeds `max_hw_heartbeat_ms`
  (iTCO sets none) — so after the close nothing pings again. Confirms "the kernel pings once more".
* `iTCO_wdt.c`: `seconds_to_ticks`: `p->iTCO_version == 3 ? secs : (secs * 10) / 6` (0.6 s ticks for every
  version except 3, incl. v6: 180 s -> 300 ticks, max `0x3ff` = 613 s); `iTCO_wdt_set_timeout`:
  `/* For TCO v1 the timer counts down twice before rebooting */ if (p->iTCO_version == 1) tmrval /= 2;`.
  `iTCO_wdt_probe`: `watchdog_set_nowayout(&p->wddev, nowayout)`, `watchdog_stop_on_reboot(&p->wddev)`.
* `watchdog_core.c:watchdog_reboot_notifier`: on `SYS_DOWN || SYS_HALT || SYS_POWER_OFF`, if
  `watchdog_hw_running(wdd)` -> `wdd->ops->stop(wdd)` (directly, nowayout not consulted).
  `kernel/reboot.c:kernel_restart_prepare` = `blocking_notifier_call_chain(&reboot_notifier_list, SYS_RESTART, cmd)`
  **then** `device_shutdown()`; `include/linux/notifier.h`: `#define SYS_RESTART SYS_DOWN`. So reboot(2) stops
  the TCO before device_shutdown — confirms the plan's "accepted gap"; `stop_on_reboot` (-1 default) overrides
  the driver's choice.
* Measured on q35 (`iTCO_wdt iTCO_wdt.1.auto: Found a ICH9 TCO device (Version=2, TCOBASE=0x0660)`,
  `initialized. heartbeat=30 sec (nowayout=1)`; QEMU 11.0.3 `ICH9-LPC ... noreboot=<bool> (default: off)`):
  - `watchdog -T 20`, **SIGKILL** at uptime 5.34 -> `watchdog did not stop!` at `[5.597795]`; `timeleft` ran
    18 ... 0 (uptime 24.40), **reloaded to 19** (25.40), ran to 0 (44.45); next line was the reboot ->
    **reset 39-40 s = 2 x T after the kill** (QEMU's ICH9 TCO model counts down twice).
  - **SIGTERM** (magic close) at 4.86 -> `nowayout prevents watchdog being stopped!` + `watchdog did not stop!`;
    last tick 43.69 -> reset ~39-40 s later. Confirms "never stop the watchdog service by hand" and
    the rig's expectations.

---

## 9. Verdicts against the plan

| The plan's claim | Verdict |
|---|---|
| BOOTX64.EFI = Alpine's systemd-bootx64.efi 260.2; stick = GPT + FAT ESP TOWEROS via sfdisk + mkfs.vfat + mcopy | confirmed (booted under OVMF from a USB disk on qemu-xhci); pass mkfs.vfat an explicit block count |
| `bootctl install` creates loader/random-seed, sd-boot rewrites it every boot; ship none on 260.x; ≥262 with the read-only attribute, never 261 | confirmed (§1.4) |
| `timeout 3`, no `default`: menu and `e` reachable | confirmed; add: `t`/`T`/`-`/`+` keys persist `LoaderConfigTimeout` (NV) which overrides loader.conf (can become `menu-force`) |
| `<id>[+3].conf`, ids sorted by version comparison, config-only rebuild must sort later | confirmed (§1.2, §2) |
| Blessed entry never counted | confirmed (no counter -> `tries_left < 0` -> no rename, no LoaderBootCountPath) |
| LoaderEntryOneShot NV\|BS\|RT, UTF-16 id | confirmed; the id must be `<id>.conf` (without `.conf` it does not match and is silently consumed) |
| "trial boot (LoaderBootCountPath exists)" | true for trials, but LoaderBootCountPath is also set when a `+0` entry is booted (run B) |
| Never test LoaderEntrySelected for '+', sd-boot ≥259 strips counters | confirmed (v258 vs v259 code; 260.2 measured `toweros-20261003.2.conf`) |
| sd-boot keeps booting a lone `+0` entry | confirmed (run B), renaming it `+0-N+1` on every boot |
| clear LoaderEntryDefault/Preferred set by d/D; chattr -i first, plain rm fails EPERM | confirmed (`d`=Preferred, `D`=Default; EPERM measured) |
| sd-boot drops an entry whose `linux` file is missing | confirmed (code + `.20` absent) |
| busybox init: no getty / no signal until a `wait` action returns; `once` fixes it; shutdown actions in file order, each waited for | confirmed, with the Alpine `::reboot:` caveat (§6) |
| stock watchdog `need dev` waits for udev; conf.d start_pre overridden | confirmed (`udev-trigger: provide dev`; conf.d sourced before the script) |
| upstream zfs-import imports only what zpool.cache lists | confirmed (`ZPOOL_IMPORT_ALL_VISIBLE='no'` -> `-c "$ZPOOL_CACHE"` only if the file exists) |
| sshd needs net and uses logger; klogd needs logger, before net; zfs-mount before bootmisc logger; cycles broken by OpenRC | depend() lines confirmed; cycle-breaking confirmed and shown to be **silent** (§4.2) |
| libvirt-guests defaults managedsave/500/yes; errors discarded; loop counts down only in shutdown mode | confirmed (§5) |
| `-T 180` pings every 90 s; release pings once more; iTCO halves only for v1; reboot(2) stops the TCO | confirmed in code; 2xT reset measured on the q35 v2 model |
| TCO **v6** resets on the second 180 s expiry -> 360 s after a kill | **contradicted** on a board whose firmware locks the TCO (no reset: firmware SMM swallows the expiry) -> softdog, design R124 |
| busybox `reboot` syncs unless `-n`, with or without `-f` | confirmed (`halt.c`) |
| The smoke: 'no "circular dependency" in the boot log' | **contradicted**: OpenRC 0.63.2 never prints one |

## 10. Contradictions and design-relevant new facts

1. **The plan's smoke check 'no "circular dependency" in the boot log' cannot fail**: OpenRC 0.63.2 resolves
   cycles silently (§4.2). Check the order instead (e.g. sshd started before zfs-import in the OpenRC log, or
   run the §4.2 `rc-depend` model in build.sh against the baked runlevels and fail on a reordering).
2. **The plan's "`all` covers lan0/lan1, which exist before sysctl runs; br0 inherits `default`"**: in the
   modeled boot runlevel sysctl starts **after** networking and sshd (no dependency between them), so br0
   already exists. The result still holds: `net/ipv6/addrconf.c:addrconf_disable_ipv6` — writing
   `all.disable_ipv6` also sets `devconf_dflt` and `addrconf_disable_change()` applies it to every existing
   device; but IPv6 is up on lan0/br0 from networking until sysctl runs.
3. **The plan's "a corrupt kernel ... in a blessed entry (it panics before toweros-early runs)"**: a corrupt
   vmlinuz makes sd-boot fail `LoadImage` ("Error loading EFI binary ...: Unsupported"); for a counter-less
   entry sd-boot returns to the firmware (no reboot, the fallback entry is not tried) and OVMF waits for a
   key. Still in the plan's "not covered" list; only the mechanism differs. A `+N` trial with the same fault
   recovers (5 s reboot, run C).
4. LoaderEntryOneShot / LoaderEntrySelected ids are `<id>.conf` (lowercased); bless and toweros-early must
   compare and write that form. LoaderBootCountPath is `\loader\entries\<file>` with backslashes: bless must
   map it onto the stick mount (`/media/stick/loader/entries/<file>`).
5. LoaderBootCountPath also exists when sd-boot boots a `+0` entry (only possible when every entry is bad, or
   via OneShot/Default naming it); a bad entry booted that way is renamed again on every boot.
6. A menu keypress can persist NV state beyond Default/Preferred: `LoaderConfigTimeout` (`t`/`T`/`+`/`-`;
   `menu-force` stops every later unattended boot) and `LoaderConfigConsoleMode` (`r`/`R`). tower-update /
   tower-health should clear or report `LoaderConfigTimeout` alongside LoaderEntryDefault/Preferred.
7. Alpine's busybox init has a `::reboot:` action (aports patch). The inittab must keep **no**
   `::reboot:` lines (then `reboot` falls back to the `::shutdown:` lines, toweros-deadline first), or repeat
   toweros-deadline + `openrc shutdown` under `::reboot:`.
8. Alpine's busybox watchdog opens the device twice (`FEATURE_WATCHDOG_OPEN_TWICE=y`): under nowayout each
   daemon start logs `watchdog did not stop!` — tower-health must not treat that
   line as a fault.
9. Every efivarfs `Loader*` variable is immutable, including one just created: write with
   `[ -e f ] && chattr -i f` first. Busybox `rm` of an immutable variable **prompts and blocks** when stdin is
   a tty (console shell, `toweros.shell`); use `chattr -i` then `rm -f`.
10. `iTCO_wdt` needs `intel_pmc_bxt` (+ `iTCO_vendor_support`) as module deps — kmod's `modprobe` resolves
    them (busybox `insmod` would not).
11. With `::once:` the default runlevel can still be running when a reboot is requested; busybox init then
    starts the shutdown actions (and `openrc shutdown`) while `openrc default` runs — see Unverified.

## 11. Unverified

* TCO **v6** double countdown and 0.6 s tick on a real PCH (only the driver code and QEMU's ICH9 v2 model were
  exercised): the 360 s / 270-360 s figures await a real board (with `-T 20`, expect ~40 s).
* A real firmware's FAT driver keeping sd-boot's rename (OVMF did).
* How OpenRC 0.63.2 behaves when `openrc shutdown` starts while a `::once:` `openrc default` is still running
  (not tested).
* libvirt's managedsave refusal with a real VFIO hostdev (code chain only; the plan already lists it).
* reboot(2) stopping a real v6 TCO (code path only).
* `<watchdog model='itco' action='reset'/>` in libvirt — only plain `-machine q35` was run, where
  `noreboot` defaults off.
* The exact count "three dependency cycles": the mechanism and both outcomes the plan names were
  reproduced (§4.2); the cycles were not enumerated one by one.
