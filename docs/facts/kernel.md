# Facts: kernel, modules, early-boot cpio

> Measured on Alpine 3.24.2 with linux 6.18.54 (2026-10-03). Later builds record Alpine 3.24.4 with linux 6.18.67; these figures are not re-measured.

Fact-check of the project's original plan (the maintainer's, kept private): the Alpine 3.24.2 kernel config and
sizes, the artifacts and `/init`, early boot and the bootstrap modules, the cmdline and modprobe.d. Measured
2026-10-03 on the build host (x86_64, Docker 29.8.2) in `alpine:3.24.2` containers, in a scratch dir removed
afterwards; no real machine was touched. "The plan" below is that plan.

Versions seen: linux-lts **6.18.54-r0** (`6.18.54-0-lts`), zfs-lts 6.18.54-r0, kmod 34.2-r1, busybox 1.37.0-r31,
squashfs-tools 4.7.5, intel-ucode 20260812-r0, QEMU 11.0.3, ovmf 0.0.202605-r0.
Kernel sources cited are `git.kernel.org/.../stable/linux.git/plain/<file>?h=v6.18.54` (fetched with curl).

Staging root: `apk add --root /w/root --initdb --keys-dir /etc/apk/keys --repositories-file /etc/apk/repositories --no-cache linux-lts zfs-lts`.

---

## 0. Install-time traps (new)

| Fact | Evidence |
|---|---|
| `apk add linux-lts` into a root pulls **mkinitfs** (via `initramfs-generator`) and the **whole linux-firmware** set (`linux-firmware-any`): 138 packages, 952.4 MiB, `/lib/firmware` = 766.6 MB. | `apk info -R linux-lts` -> `initramfs-generator`, `linux-firmware-any`; `du -sh /w/root/lib/firmware` -> `766.6M` |
| The mkinitfs trigger **fails** in an unprivileged `--root` install (exit 1 from apk). | `apk fix ... -v` -> `* mkinitfs failed!` / `ERROR: lib/apk/exec/mkinitfs-3.14.1-r0.trigger: exited with error 1` / `1 error; 138 packages ... 952.4 MiB` |
| So the build's `apk fetch` (not `apk add`) for linux-lts / zfs-lts is required. The `zfs` userland does **not** pull a kernel: the package set gives no linux-lts, firmware or mkinitfs. | full-set install: `OK: 212.1 MiB in 180 packages`; `grep -E "^(zfs\|linux\|mkinitfs)"` lists only zfs, zfs-libs, zfs-openrc, zfs-udev |
| `zfs-lts` depends on the exact kernel build. | `apk info -R zfs-lts` -> `linux-lts=6.18.54-r0` |
| `apk add --root --initdb` **creates device nodes** in `<root>/dev` when the container has CAP_MKNOD (the Docker default): console 5,1, null 1,3, random, urandom, zero (+ `pts/`, `shm/` in the full set). Without CAP_MKNOD it warns and **`/dev/null` ends up a regular file** (a chrooted install script's redirect creates it). | default container: `crw------- 1 root root 5, 1 ... console` etc.; `--cap-drop=MKNOD --cap-drop=CHOWN`: `WARNING: busybox-1.37.0-r31: failed to create initial device nodes: Operation not permitted` and `-rw-r--r-- 1 root root 29 ... null` |
| `apk add --root --initdb` creates `/sbin/init -> /bin/busybox` and **no `/init`** (confirms the plan). | `ls -la /w/mini/init` -> `No such file or directory`; `/w/mini/sbin/init -> /bin/busybox` |

## 1. Kernel config claims

Source: `/w/root/boot/config-6.18.54-0-lts` (header `# Linux/x86_64 6.18.54 Kernel Configuration`) and
`lib/modules/6.18.54-0-lts/modules.builtin` (171 lines); runtime values from QEMU/KVM boots (section 6).

| Item | Config / runtime evidence | The plan's claim | Verdict |
|---|---|---|---|
| INTEL_IOMMU | `CONFIG_INTEL_IOMMU=y`, `# CONFIG_INTEL_IOMMU_DEFAULT_ON is not set`, `# CONFIG_INTEL_IOMMU_SCALABLE_MODE_DEFAULT_ON is not set`; boot with `intel_iommu=on` logs `DMAR: IOMMU enabled` | built in, not default-on | confirmed |
| IOMMU default domain | `CONFIG_IOMMU_DEFAULT_DMA_LAZY=y`, `# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set` | (the cmdline adds `iommu=pt`) | `iommu=pt` is needed for passthrough, as planned |
| IRQ_REMAP | `CONFIG_IRQ_REMAP=y` | built in | confirmed |
| IOMMUFD | `CONFIG_IOMMUFD=y`; modules.builtin has `kernel/drivers/iommu/iommufd/iommufd.ko` | built in | confirmed |
| VFIO_CONTAINER | `CONFIG_VFIO=m`, `CONFIG_VFIO_GROUP=y`, `CONFIG_VFIO_CONTAINER=y`, `CONFIG_VFIO_IOMMU_TYPE1=m`, `# CONFIG_VFIO_DEVICE_CDEV is not set`, `# CONFIG_VFIO_NOIOMMU is not set` | "built in" | **nuance**: the container code is linked into **vfio.ko** (module), not vmlinux: drivers/vfio/Makefile:8 `vfio-$(CONFIG_VFIO_CONTAINER) += container.o`; `strings vfio.ko` has `vfio_container_attach_group`. No vfio cdev (no iommufd-backed VFIO), so legacy container + type1 is the only path, which is why type1 is mandatory |
| DEVTMPFS / DEVTMPFS_MOUNT | `CONFIG_DEVTMPFS=y`, `CONFIG_DEVTMPFS_MOUNT=y`, `CONFIG_DEVTMPFS_SAFE=y` | built in | confirmed, but DEVTMPFS_MOUNT **does not apply to an initramfs** (section 5.1) |
| BLK_DEV_INITRD + RD_ZSTD | `CONFIG_BLK_DEV_INITRD=y`, `CONFIG_RD_ZSTD=y` (also GZIP/BZIP2/LZMA/XZ/LZO/LZ4), `CONFIG_INITRAMFS_SOURCE=""`, `CONFIG_INITRAMFS_PRESERVE_MTIME=y` | built in | confirmed; empty INITRAMFS_SOURCE embeds the default cpio (5.1) |
| EFI_STUB | `CONFIG_EFI_STUB=y`, `CONFIG_EFI_HANDOVER_PROTOCOL=y`; OVMF boot logs `efi: EFI v2.7 by EDK II` | built in | confirmed (booted through the stub under OVMF) |
| PSTORE | `CONFIG_PSTORE=y`, `CONFIG_PSTORE_DEFAULT_KMSG_BYTES=10240`, `CONFIG_PSTORE_COMPRESS=y`; modules.builtin `kernel/fs/pstore/pstore.ko` | built in | confirmed; `pstore.kmsg_bytes=4096` reads back `kmsg_bytes=4096` |
| EFI_VARS_PSTORE | `CONFIG_EFI_VARS_PSTORE=m` (file `kernel/drivers/firmware/efi/efi-pstore.ko.gz`), `CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE=y`; runtime default `pstore_disable=Y` | module, shipped disabled | confirmed; `/etc/modprobe.d/*.conf: options efi_pstore pstore_disable=0` in the cpio -> `pstore_disable=N`, `pstore: Registered efi_pstore as persistent store backend` (OVMF boot). **Corrected 2026-10-04:** that option is wrong: the same boot also logs `backend 'efi_pstore' already loaded: ignoring 'efi_pstore'` (the parameter callback registered it during the load, module_init again; the failed second register frees the live backend's buffer) and a panic logs `pstore: backend (efi_pstore) writing error (-2)` with no record. Enabled by writing `N` to the parameter after the load, until linux 6.18.68. **Changed in 6.18.69** (stable commit 935b0def2ab0, upstream 3285c9db0ff4, "Make pstore_disable parameter read-only again"): the parameter is 0444 (`Permission denied`, root's write too) and read at the load alone, whose module_init registers once, so `pstore_disable=0` at the load is right from there on. toweros-early writes it and, when that is refused, runs `rmmod efi_pstore` and `modprobe efi_pstore pstore_disable=0` (design §3.2 step 4, R206); proven on 6.18.71 (section 6) |
| EFIVAR_FS | `CONFIG_EFIVAR_FS=m` (`kernel/fs/efivarfs/efivarfs.ko.gz`) | module | confirmed; mounted under OVMF: `efivarfs mounted, 27 vars` |
| WATCHDOG | `CONFIG_WATCHDOG=y`, `CONFIG_WATCHDOG_CORE=y`, `CONFIG_WATCHDOG_SYSFS=y`, `# CONFIG_WATCHDOG_NOWAYOUT is not set`, `CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y`, `CONFIG_WATCHDOG_OPEN_TIMEOUT=0`, `CONFIG_ITCO_WDT=m`, `CONFIG_LPC_ICH=m`, `CONFIG_I2C_I801=m`, `CONFIG_SOFT_WATCHDOG=m` (`softdog.ko.gz` 6,710 B, no deps), `CONFIG_W83627HF_WDT=m` (covers the common Nuvoton and Winbond Super I/O chips), `CONFIG_WDAT_WDT=m`; runtime `/sys/module/watchdog/parameters/stop_on_reboot` = `-1`. v6.18 core: after a nowayout close the core pings once and never again (no `max_hw_heartbeat_ms` → no worker); `open_timeout` only bounds a watchdog already running at registration. **A locked TCO** (`TCO_LOCK`=1, `TCO_SMI_EN`=1, no WDAT table, as on a measured board) never resets | core built in; the armed device is softdog via `options softdog nowayout=1 soft_panic=1` + `blacklist iTCO_wdt` (design R124) | confirmed (`watchdog.stop_on_reboot` exists); TCO dead end confirmed on a locked board |
| UEVENT_HELPER | `CONFIG_UEVENT_HELPER=y`, `CONFIG_UEVENT_HELPER_PATH="/sbin/hotplug"`; runtime `/proc/sys/kernel/hotplug` = `/sbin/hotplug` | y, /sbin/hotplug | confirmed. The item-1 package set ships no `/sbin/hotplug` (`ls` -> No such file); `/sbin/mdev -> /bin/busybox` exists but is not on that path |
| MAGIC_SYSRQ | `CONFIG_MAGIC_SYSRQ=y`, `CONFIG_MAGIC_SYSRQ_DEFAULT_ENABLE=0x1`, `CONFIG_MAGIC_SYSRQ_SERIAL=y`; runtime `sysrq=1` (all functions) | built in | confirmed |
| CGROUPS / MEMCG / CPUSETS | `CONFIG_CGROUPS=y`, `CONFIG_MEMCG=y`, `CONFIG_CPUSETS=y` (+ PIDS, FREEZER, HUGETLB, DEVICE, CPUACCT, PERF, BPF, DMEM) | built in | confirmed |
| PANIC_TIMEOUT | `CONFIG_PANIC_TIMEOUT=0`, `# CONFIG_PANIC_ON_OOPS is not set`; runtime without cmdline `panic_on_oops=0` | 0 | confirmed |
| Lockup detectors | `CONFIG_SOFTLOCKUP_DETECTOR=y`, `CONFIG_HARDLOCKUP_DETECTOR=y` (`_PERF=y`, `_BUDDY` not set), `# CONFIG_BOOTPARAM_SOFTLOCKUP_PANIC is not set`, `# CONFIG_BOOTPARAM_HARDLOCKUP_PANIC is not set`, `CONFIG_RCU_CPU_STALL_TIMEOUT=60`; defaults at runtime `softlockup_panic=0 watchdog_thresh=10` | built in, no panic by default | confirmed. **New**: `# CONFIG_DETECT_HUNG_TASK is not set`: no hung-task detector exists (`/proc/sys/kernel/hung_task_timeout_secs` absent), so a D-state hang is caught only by the watchdog path (softdog since R124) |
| THP | `CONFIG_TRANSPARENT_HUGEPAGE_ALWAYS=y`; runtime `[always] madvise never` | always | confirmed |
| CONFIG_LSM | `CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,integrity"`; `# CONFIG_SECURITY_LOADPIN is not set`, `# CONFIG_SECURITY_SAFESETID is not set`, `# CONFIG_INTEGRITY is not set`, `CONFIG_SECURITY_APPARMOR=y` with `# CONFIG_DEFAULT_SECURITY_APPARMOR is not set`, `# CONFIG_SECURITY_SELINUX is not set`, `CONFIG_LOCK_DOWN_KERNEL_FORCE_NONE=y`; runtime `/sys/kernel/security/lsm` = `lockdown,capability,landlock,yama`, `lockdown` = `[none] integrity confidentiality` | (not in the plan) | **new**: no AppArmor/SELinux active; **no LoadPin**, so loading modules first from the cpio and later from the modloop squashfs is not blocked (proved in boot) |
| cpufreq default governor | `CONFIG_CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y`, `CONFIG_X86_INTEL_PSTATE=y`, `CONFIG_CPU_FREQ_GOV_PERFORMANCE=y`, `CONFIG_CPU_FREQ_GOV_POWERSAVE=m` | schedutil (= powersave under intel_pstate) | confirmed from source: for a setpolicy driver, cpufreq.c:1144-1151 `pol = cpufreq_parse_policy(default_governor); ... if (pol == CPUFREQ_POLICY_UNKNOWN) pol = policy->policy;` and intel_pstate.c:3108 `policy->policy = CPUFREQ_POLICY_POWERSAVE;`. `cpufreq.default_governor=performance` is cpufreq.c:3080 `module_param_string(default_governor, ...)`; boot reads back `default_governor=performance`. (intel_pstate being in *active* mode on real hardware is UNVERIFIED) |
| Module signing | `CONFIG_MODULE_SIG=y`, `# CONFIG_MODULE_SIG_FORCE is not set`, `CONFIG_MODULE_COMPRESS_GZIP=y`, `# CONFIG_MODULE_DECOMPRESS is not set` (kmod decompresses in userspace: `kmod -V` -> `+ZSTD +XZ +ZLIB +OPENSSL`) | not enforced | confirmed |
| Console / display | `CONFIG_DRM=y`, `CONFIG_DRM_SIMPLEDRM=y`, `CONFIG_SYSFB_SIMPLEFB=y`, `CONFIG_FB_EFI=y`, `CONFIG_VT=y`, `CONFIG_VT_CONSOLE=y`, `CONFIG_FRAMEBUFFER_CONSOLE=y`, `CONFIG_VGA_CONSOLE=y`, `CONFIG_SERIAL_8250=y`, `CONFIG_SERIAL_8250_CONSOLE=y`, `CONFIG_SERIO_I8042=y`, `CONFIG_KEYBOARD_ATKBD=y`, `CONFIG_TMPFS=y` | built in | confirmed |
| Host drivers as modules | `find` gives a `.ko.gz` and modules.builtin has no entry for each: usbcore, xhci-hcd, xhci-pci, usb-storage, uas, sd_mod, vfat, fat, nls_cp437, nls_utf8, squashfs, loop, efivarfs, hid, usbhid, hid-generic, vfio, vfio-pci, vfio-pci-core, vfio_iommu_type1, kvm, kvm-intel, vhost_net, vhost, tun, bridge, igc, **atlantic** (CONFIG_AQTION=m), nvme, ahci, i2c-i801, lpc_ich, iTCO_wdt, efi-pstore, button, evdev, coretemp, i915, xe, nouveau, snd-hda-intel, btrfs, xfs, zstd; zfs/spl in `extra/` | all modules | confirmed. Note the file names: `efi-pstore.ko.gz` (module name `efi_pstore`) and `atlantic.ko.gz` (the Kconfig symbol is AQTION, the module is **atlantic**) |
| vfat charset | `CONFIG_FAT_DEFAULT_CODEPAGE=437`, `CONFIG_FAT_DEFAULT_IOCHARSET="utf8"`, `CONFIG_NLS_DEFAULT="utf8"`, `CONFIG_NLS_UTF8=m`, `CONFIG_NLS_CODEPAGE_437=m`; stick mount reads `codepage=437,iocharset=utf8` | utf8 (needs nls_utf8 + nls_cp437) | confirmed |
| squashfs decompressors | `CONFIG_SQUASHFS=m` with `_ZLIB/_LZ4/_LZO/_XZ/_ZSTD=y`, `CONFIG_SQUASHFS_DECOMP_SINGLE=y`, `CONFIG_SQUASHFS_FILE_DIRECT=y`; `CONFIG_XZ_DEC=y`, `CONFIG_ZSTD_DECOMPRESS=y` built in | (modloop) | xz and zstd both usable; `modprobe -D squashfs` needs no extra module |

## 2. Bootstrap module set (the plan: "25 modules, 1.25 MB")

```
for m in xhci-pci usb-storage uas sd_mod vfat nls_cp437 nls_utf8 squashfs loop efi_pstore usbhid \
         hid-generic efivarfs vfio-pci vfio_iommu_type1; do modprobe -d /w/root -S 6.18.54-0-lts -D $m; done
```
Union of the `insmod` lines, de-duplicated, gives **25 files** (no `FAIL` lines):
loop, efi-pstore, hid-generic, hid, usbhid, scsi_common, scsi_mod, sd_mod, usb-common, usbcore, xhci-hcd, xhci-pci,
uas, usb-storage, vfio-pci-core, vfio-pci, vfio, vfio_iommu_type1, efivarfs, fat, vfat, nls_cp437, nls_utf8, squashfs, irqbypass.

- Size: `du -cb` -> **1,254,917 bytes** compressed (.ko.gz); 4,994,207 bytes uncompressed. **"25 modules, 1.25 MB" confirmed.**
- Own `depmod -b <mini-root> 6.18.54-0-lts` over just these 25 + `modules.order`, `modules.builtin`,
  `modules.builtin.modinfo`, then `modprobe -d <mini-root> -S ... -D` for each of the 15: no gaps. depmod
  regenerates `modules.softdep` (`softdep vfio post: vfio_iommu_type1 vfio_iommu_spapr_tce`).
- Boot proof (section 6): all 25 load from the cpio: `SMOKE: 25 modules loaded: efi_pstore efivarfs fat hid ...`.
- efivarfs: **module** (`CONFIG_EFIVAR_FS=m`), not built in.
- **2026-12-27** (linux 6.18.71, R206): with softdog and the drivers of every other PCI USB host controller, `ehci-pci`,
  `uhci-hcd`, `ohci-pci` and `xhci-pci-renesas` (+6 files: those and `ehci-hcd`, `ohci-hcd`), the closure is **32 files,
  1,442,596 B**. `uhci-hcd` and `ohci-pci` have `softdep: pre: ehci_pci` in the module. xhci-pci leaves the Renesas
  1912:0014 and 1912:0015 to `xhci-pci-renesas` (`CONFIG_USB_XHCI_PCI_RENESAS=m`; xhci-pci.c's `pci_ids_renesas`). The
  names the five PCI drivers register in sysfs, bless's L4, are not the modules': `xhci_hcd` (xhci-pci),
  `xhci-pci-renesas`, `ehci-pci`, `uhci_hcd` and `ohci-pci` (`ls /sys/bus/pci/drivers` of the booted image).

## 3. Softdeps and autoload

- **vfio_iommu_type1 via softdep**: `modinfo -F softdep vfio` -> `post: vfio_iommu_type1 vfio_iommu_spapr_tce`;
  `modprobe -D vfio-pci` prints `insmod .../vfio_iommu_type1.ko.gz` between vfio and vfio-pci-core.
  At boot: `modprobe vfio-pci rc=0 -> loaded: vfio_pci vfio_pci_core irqbypass vfio_iommu_type1 vfio`. Confirmed (kmod).
  (busybox modprobe/insmod not honouring softdeps: not tested here, UNVERIFIED.)
- **tun / vhost_net aliases**: `modules.alias` has only `devname:net/tun`, `char-major-10-200` (tun) and
  `devname:vhost-net`, `char-major-10-238` (vhost_net); `modules.devname`: `tun net/tun c10:200`, `vhost_net vhost-net c10:238`.
  `modinfo vhost_net` -> `depends: vhost,tun,tap`, so loading vhost_net also loads tun.
- The `char-major-*` path needs an existing node: drivers/char/misc.c:138 calls
  `request_module("char-major-%d-%d", MISC_MAJOR, minor)` only from `misc_open()`, i.e. when the node is opened.
  devtmpfs creates nodes only for registered devices. Boot proof: `tun-node-before=ls: /dev/net/tun: No such file or directory`,
  and after `modprobe vhost_net`: `crw------- ... 10, 200 /dev/net/tun`, `10, 238 /dev/vhost-net`.
- Nothing creates static nodes: eudev 3.2.14-r6's `50-udev-default.rules` has `OPTIONS+="static_node=net/tun"`,
  `static_node=vhost-net`, `static_node=kvm` and others, but those only set permissions on pre-made nodes. `grep -E "static|mknod|kmod"`
  over `/etc/init.d/udev*` (eudev-openrc) finds nothing. `apk search -x opentmpfiles` -> rc=1; `apk search -q kmod-openrc` -> empty.
  OpenRC's `devfs` seeds only console, tty1, tty, null and kmsg (`/etc/init.d/devfs:73-82`). **"No autoload trigger" confirmed.**
  The data does exist: `kmod static-nodes -f devname` prints `tun net/tun c10:200`, `vhost_net vhost-net c10:238`
  (and `-f tmpfiles`: `c! /dev/zfs 0600 - - - 10:249`, `/dev/vfio/vfio 10:196`). A 3-line mknod loop would add
  autoload. The plan's `/etc/modules: tun, vhost_net` is simpler (and tun is already implied by vhost_net).

## 4. Modloop squashfs

The tree is `lib/modules/6.18.54-0-lts` from the staging root: 3,776 `.ko.gz` = 166,968,390 bytes, of which zfs.ko.gz
is 33,530,195 and spl.ko.gz 1,538,134. The tree with its index files is 176,463,219 bytes. The plan's "modules 142 MB" matches the
tree **without** extra/ (about 141.4 MB incl. index files). The .ko.gz sum without zfs/spl is 131.9 MB.

`mksquashfs <tree> out -comp <c> -noappend -no-progress -quiet -all-root` (`-all-root` makes ownership independent of the build user):

| Input | gzip | zstd | zstd -19 | xz | xz -Xbcj x86 | xz -Xbcj x86 **-b 1M** | zstd -19 -b 1M |
|---|---|---|---|---|---|---|---|
| as shipped (.ko.gz) | 164,782,080 | 164,773,888 | 164,069,376 | 163,500,032 | 163,500,032 | | |
| gunzipped .ko (646,193,517 B) + `depmod -b` | | 140,148,736 | 135,237,632 | 121,425,920 | 121,409,536 | **100,073,472** (17 s) | 113,283,072 |

- **164 MB confirmed** for the as-shipped .ko.gz tree. The compressor does not matter there, because the data is already gzip.
- **New:** gunzip every module, re-run `depmod -b`, then `-comp xz -Xbcj x86 -b 1M` gives **100.1 MB** (−39%, −64 MB per
  version on the stick). Booted: the stick's `modloop.squashfs` was this xz/1M image, mounted by loop, and gave
  `modprobe zfs rc=0 zfs version=2.4.4-1`. zfs.ko alone is 113,046,159 bytes uncompressed. kmod loads plain .ko fine.
- `depmod -b` over a tree extracted from the apk trips on the absolute symlink `lib/modules/<kver>/vmlinuz -> /boot/vmlinuz-lts`:
  `depmod: ERROR: fstatat(3, vmlinuz): No such file or directory`, and the exit status was still 0. Drop that symlink first; with it removed
  depmod is silent. The package's own `modules.dep` already lists `extra/zfs.ko.gz: extra/spl.ko.gz`.
- Runs unprivileged: depmod and `mksquashfs -comp xz -Xbcj x86 -b 1M` in a container with `CapEff: 00000000a00025f0`
  (MKNOD, CHOWN, FOWNER, DAC_OVERRIDE, SYS_CHROOT dropped) -> same 100,073,472 bytes, `unsquashfs -lls` shows `root/root`.

## 5. The early-boot cpio

### 5.1 /dev/console, devtmpfs, and approach (d)

- init/main.c:1557-1558 `wait_for_initramfs(); console_on_rootfs();`. `console_on_rootfs()` (1510-1521) does
  `filp_open("/dev/console", O_RDWR, 0)` on the unpacked rootfs **before** `/init` is exec'd. On failure it logs
  `Warning: unable to open an initial console.`
- **DEVTMPFS_MOUNT does not apply to an initramfs.** `devtmpfs_mount()` is called only from `prepare_namespace()`
  (init/do_mounts.c:493), and `prepare_namespace()` runs only when `/init` is *not* accessible (main.c:1565-1570).
  Boot proof: `/proc/mounts` before any mount by /init shows only `rootfs / rootfs rw,size=996528k,...` and `proc`. **Approach (d) fails.**
- **The kernel supplies `/dev/console` itself.** With `CONFIG_INITRAMFS_SOURCE=""`, usr/Makefile:24-25 builds the
  built-in initramfs from `usr/default_cpio_list` (`dir /dev 0755 0 0`, `nod /dev/console 0600 0 0 c 5 1`, `dir /root 0700 0 0`).
  `do_populate_rootfs()` unpacks it first (init/initramfs.c:721 `unpack_to_rootfs(__initramfs_start, __initramfs_size)`)
  and the external initrd after it (initramfs.c:733).
  **Boot proof**: a cpio with an empty `dev/` and no device entries (`cpio -itv` shows only `drwxr-xr-x ... dev`) booted with
  `SMOKE: early (before any redirect): ls: /dev/null: No such file or directory;crw------- 1 0 0 5, 1 Sep 28 09:04 /dev/console;drwx------ 2 0 0 40 Sep 28 09:04 /root;`.
  Sep 28 09:04 is the kernel build time. PID 1 ran with `fd0=/dev/console fd1=/dev/console fd2=/dev/console`.
  **So the cpio needs no device nodes at all.** The question "how to make /dev/console without mknod" does not arise.
  *Correction (2026-12-13, pkg §5, R191): the base's cpio does carry device nodes, the five apk's `--initdb` makes
  (§0), and a host's layer build chroots into the unpacked base and uses its `dev/null`: their numbers must survive
  the packing, which BusyBox's `--ignore-devno` zeroes.*
- `/dev/null` is not provided. Any `>/dev/null` before something mounts devtmpfs on /dev creates a **regular file**
  `/dev/null` in the tmpfs root. Seen: a 45-byte file holding the smoke script's own `ls` error. It is harmless once
  OpenRC `devfs` mounts devtmpfs over /dev, since that hides it. Optional: ship a `c 1 3` entry (methods below) or `rm -rf <staging>/dev/*`.

### 5.2 `/init -> /sbin/init` and `root=`

- `ramdisk_execute_command = "/init"` (main.c:165). `init_eaccess()` resolves it with `kern_path(filename, LOOKUP_FOLLOW, ...)`
  (fs/init.c:118), so a symlink works. Then `run_init_process("/init")` (main.c:1468-1469) sets `argv_init[0] = init_filename`
  (main.c:1356) and calls `kernel_execve`. Boot: `Run /init as init process`, `pid1 exe=/bin/busybox cmdline=/init`.
  busybox dispatches on basename `init` and ran `/etc/inittab`'s `::sysinit:` action. **Confirmed.**
- **Correction to the plan's reasoning** ("no root= is given, so the kernel execs the cpio's /init"): the kernel execs
  `/init` whenever it exists, **with or without `root=`**. root= is only read inside `prepare_namespace()` (do_mounts.c:483-491).
  What "no root=" does decide is the **rootfs type**: `init_rootfs()` sets `is_tmpfs = true` only if
  `!saved_root_name[0] && !root_fs_names` (do_mounts.c:516). Boot: rootfs mount shows `size=996528k` (50% of RAM),
  `stat -f /` -> `tmpfs`. Item 3's "no root= (the kernel unpacks the cpio into a tmpfs root)" is right for this reason.
- **New, for maintenance/debug:** `init=` is **ignored** while `/init` exists (main.c:1468-1471 return before
  `execute_command` is tried). Boot with `init=/bin/false` still ran `/init` (`Run /init as init process`, smoke completed).
  Use **`rdinit=`** instead: `rdinit=/etc/smoke.sh` -> `Run /etc/smoke.sh as init process`, `pid1 ... cmdline=/bin/sh /etc/smoke.sh`.
  An operator who types `init=/bin/sh` at the sd-boot `e` prompt gets a normal boot.

### 5.3 Producing the newc cpio unprivileged: approaches tested

Precondition: in a **default** Docker 29 container (no `--privileged`) root keeps CAP_MKNOD and CAP_CHOWN
(`CapEff: 00000000a80425fb`; `mknod /w/t/console c 5 1` -> `MKNOD_OK`, `CHOWN_OK`). With `--cap-drop=MKNOD --cap-drop=CHOWN`:
`mknod: /tmp/console: Operation not permitted`, `chown: /tmp/f: Operation not permitted`. All four methods below were
run in the cap-dropped container (`CapEff: 00000000a00425fa`) on a 9.6 MB busybox+kmod test root:

| Method | Result |
|---|---|
| (a) kernel `usr/gen_init_cpio` | **not shipped by Alpine**: `linux-lts-dev` (22 MB apk) contains `usr/gen_initramfs.sh` but no gen_init_cpio source or binary (`grep -ci gen_init_cpio` -> 0). Built from kernel.org `usr/gen_init_cpio.c` with gcc (build-base): works. `gen_initramfs.sh -u 0 -g 0 <dir> <list>` with list `nod /dev/console 0600 0 0 c 5 1` needs **GNU findutils** (busybox find: `find: unrecognized: -printf`). It needs a compiler, which conflicts with item 1's "Nothing compiles" |
| (b) fakeroot + cpio | `fakeroot sh -c "mknod dev/console c 5 1 && mknod dev/null c 1 3 && chown -R 0:0 . && find . \| cpio -o -H newc"` -> `crw-r--r-- 0 0 5,1 dev/console`. Works for nodes. See 5.4 for its ownership problem when wrapped around `apk` |
| (c1) bsdtar + mtree | `bsdtar --format newc --uid 0 --gid 0 -cf - . @devnodes.mtree`, mtree lines `./dev/console type=char mode=0600 uid=0 gid=0 device=native,5,1` -> `crw------- 0 0 0 5,1 ./dev/console` (libarchive-tools 3.8.7) |
| (c2) Python newc writer | ~50 lines (directory walk + `--nod PATH MODE MAJ MIN`) -> `crw------- 1 0 0 5,1 dev/console` |

All four produced **identical file content** (sha256 over extracted regular files: `fc39b07a99a48de5`, 69 files, 309 symlinks)
and all four **booted** (section 6). Since the kernel provides /dev/console (5.1), none of them is needed for nodes.
The plain archivers are enough:

| Plain archiver on the staging tree (no node fabrication) | Owners preserved? |
|---|---|
| `find . \| busybox cpio -o -H newc` (busybox 1.37 has `-o`) | yes |
| `find . \| cpio -o -H newc` (GNU cpio 2.15) | yes |
| `bsdtar --format newc -cf out .` | yes |

### 5.4 Ownership trap (new; matters more than device nodes)

The package set's staging root (installed in a default container) has **non-root owners and set-id bits** that must survive into the cpio:
```
101:102 750  directory     ./var/lib/chrony
0:42    640  regular file  ./etc/shadow   (and shadow-)
0:36    640  regular file  ./etc/qemu/bridge.conf
0:36    4710 regular file  ./usr/lib/qemu/qemu-bridge-helper
0:5     2755 regular file  ./usr/bin/wall
```
(`find . \( ! -user 0 -o ! -group 0 \)`; no device files other than /dev, no files with link count > 1.)
- Any "force 0:0" option is **wrong for the full root**: bsdtar `--uid 0 --gid 0`, `cpio -R 0:0`, `chown -R 0:0`, or a writer that
  hard-codes 0:0 (as a test writer here did) would make chronyd's state dir root-owned and drop shadow/kvm groups.
  Use one of the plain archivers above. All three listed `drwxr-x--- 101:102 var/lib/chrony`, `-rw-r----- 0:42 etc/shadow`,
  `-rws--x--- 0:36 qemu-bridge-helper`.
- **Without CAP_CHOWN, `apk add --root` silently gets these wrong**: `/var/lib/chrony` -> `0:0 750` and `/etc/shadow` -> `0:0 640`
  (default container: `101:102 750`, `0:42 640`). The only messages are the device-node warning and, with linux-pam,
  `failed to preserve usr/sbin/unix_chkpwd: owner`.
- `fakeroot -s state -- apk add --root ...` + `fakeroot -i state -- sh -c 'find . | cpio -o -H newc'` fixes the
  extracted files (`101 102 var/lib/chrony`) but **not changes made by apk's chrooted install scripts**:
  `/etc/shadow` came out `-rw-r--r-- 0 0` (should be 0:42 640), the same in a default container. Not a full fix.
- Consequence for build.sh: it needs a container where root has CAP_CHOWN (Docker's default). It should **assert**
  a few known owners (e.g. `stat -c %u:%g var/lib/chrony` = `101:102`, `/etc/shadow` = `0:42`) so it fails loudly on a box
  where apk could not chown. Rootless Docker/Podman (user namespace) was not available here (UNVERIFIED).

### 5.5 Size of the full root cpio (the plan: "233 MiB -> rootfs cpio 65 MB zstd")

The package set (alpine-baselayout busybox busybox-openrc openrc eudev kmod ifupdown-ng iproute2 openssh-server openssh-keygen chrony
qemu-system-x86_64 qemu-img libvirt-daemon libvirt-qemu libvirt-client libvirt-daemon-openrc swtpm zfs zfs-openrc zfs-udev
smartmontools coreutils tzdata) + `ovmf`. tzdata was pruned to one zone (the set ships no man/doc), and the root got the 25
bootstrap modules and `/init`. **Without** beszel-agent, vendored firmware files and samba:

| Variant | installed | cpio | zstd -3 | zstd -19 | zstd -22 --ultra |
|---|---|---|---|---|---|
| without ovmf | `OK: 212.1 MiB in 180 packages`, du 225 MiB | 224,932,352 | 76,545,955 | 62,265,133 | 58,315,791 (83 s) |
| with ovmf | `OK: 220.1 MiB in 181 packages`, du **233 MiB** | 233,325,568 | | **63,682,361** (GNU cpio: 63,740,834) | |

**65 MB is about right** (63.7 MB before beszel-agent). Per version: vmlinuz 14,590,976 + intel-ucode.img 15,265,040 +
cpio about 63.7 MB + modloop 164.8 MB, which is about **0.258 GB**, so "~0.26 GB" is confirmed. With the xz/1M modloop it is about **0.194 GB**.
Boot of the full cpio (with ucode prepended, 78,947,401 B): unpack `0.704 s -> 1.752 s` (`Trying to unpack` -> `Freeing initrd memory: 77100K`)
in a KVM guest; tmpfs root `Shmem: 236012 kB`. Alpine's stock `/etc/inittab` in the set: `::sysinit:/sbin/openrc sysinit`,
`::sysinit:/sbin/openrc boot`, `::wait:/sbin/openrc default`, `tty1..6::respawn:/sbin/getty`, `::ctrlaltdel:/sbin/reboot`, `::shutdown:/sbin/openrc shutdown`.

### 5.6 intel-ucode prepended (two initrds)

`intel-ucode.img` (15,265,040 B) is an uncompressed newc cpio with a **single** entry, `kernel/x86/microcode/GenuineIntel.bin`, and no
directory entries. The kernel unpacked `ucode cpio + zstd cpio` concatenated (the same byte stream sd-boot builds from two `initrd`
lines) without complaint. The microcode file does **not** land in the RAM root: `ls: /kernel: No such file or directory`, and Shmem is
the same with and without it (9.6 MB). Microcode *loading* cannot be observed in a KVM guest (UNVERIFIED on metal).

## 6. Boot tests (the build host, QEMU 11.0.3 + KVM, in a container with `--device /dev/kvm`)

```
qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -kernel vmlinuz-lts -initrd <ucode+cpio.zst> \
  -append 'console=ttyS0 panic=10' -nographic -no-reboot \
  -device qemu-xhci,id=xhci -drive if=none,id=stick,format=raw,file=stick.img,readonly=on -device usb-storage,bus=xhci.0,drive=stick
```
Test root: `apk add --root --initdb busybox kmod` + the 25 modules (own depmod) + `/init -> /sbin/init` + `/etc/inittab`
`::sysinit:/etc/smoke.sh` (prints state, loads modules, mounts the stick and modloop, then `poweroff -f`). Stick: GPT +
FAT32 `LABEL=TOWEROS` built with sfdisk + `mkfs.vfat --offset 2048` + `mcopy` (no loop device), holding the xz/1M `modloop.squashfs`.

| Boot | Result (all `reboot: Power down`, qemu rc 0) |
|---|---|
| bsdtar cpio | `Run /init` at 1.27 s; all SMOKE lines; power down at 6.28 s |
| python / fakeroot / gen_init_cpio cpios | same SMOKE results (`25 modules loaded`, `modprobe zfs rc=0`) |
| cpio **without any /dev entries** | `/dev/console` from the built-in cpio; full success |
| OVMF (`-machine q35`, OVMF_CODE/VARS pflash) | `efi: EFI v2.7 by EDK II`; efivarfs mounted (27 vars); efi_pstore registered with `pstore_disable=0` from cmdline and, separately, from `/etc/modprobe.d` |
| the full package set's root | unpack 1.05 s, everything as above |
| the whole image, 2026-12-27 (linux 6.18.71, OVMF, `-m 3072`), the stick on `qemu-xhci`, on `usb-ehci`, on `piix3-usb-uhci` | each: `pstore: Registered efi_pstore as persistent store backend`, once, `toweros-early: efi_pstore enabled (pstore_disable=N)`, a login; `echo c > /proc/sysrq-trigger`: 6 records of the panic, which the next boot moved to `/var/log/pstore/`, none left in NVRAM |
| the same image, the stick on `usb-ehci`, beside it an EHCI, a UHCI, an OHCI and an xHCI controller | each on its host driver; with `intel_iommu=on vfio-pci.ids=` naming the first three, those on `vfio-pci`, the stick's still on `ehci-pci` |
| the same image, a machine with ACPI ERST (`-device acpi-erst`) | the kernel's own `erst` backend registers first (`pstore: backend 'erst' already in use: ignoring 'efi_pstore'`) and `/sys/module/pstore/parameters/backend` reads `erst`; the panic leaves one record, `dmesg-erst-<n>`, no efivar; the next boot moves it to `/var/log/pstore/`, and it does not come back at the boot after |
| the same image, the stick a SATA disk | `toweros-early: no stick after 60 lookups: it must be on USB …`, then the hard reboot: no disk controller's driver is in the cpio |
| production cmdline under OVMF, `-smp 32` | no `Unknown kernel command line parameters` line; read back `panic=10 panic_on_oops=1 softlockup_panic=1 hardlockup_panic=1 watchdog_thresh=30 default_governor=performance isolated=<the isolated cpus> kmsg_bytes=4096`, `DMAR: IOMMU enabled` |

Steps confirmed in each successful boot: `findfs LABEL=TOWEROS` -> `/dev/sda1 after 2s`; vfat ro mount; `mount -o loop,ro modloop.squashfs`
-> `/dev/loop0 /.modloop squashfs ro`; `mount --bind /.modloop /lib/modules/<kver>`; zfs 2.4.4-1 loaded from the modloop.
A bind mount over the cpio's `/lib/modules/<kver>` only *hides* the cpio's 1.25 MB copies. Freeing them needs an `rm` (the plan says "freeing").

Kernel source facts for the cmdline: kernel/watchdog.c:106-107 (`nmi_watchdog=panic` sets `hardlockup_panic = 1`), :124 `__setup("nmi_watchdog=")`,
:377 `__setup("softlockup_panic=")`, :601-603 softlockup threshold = `watchdog_thresh * 2` (so `watchdog_thresh=30` gives soft 60 s, as the plan says).

## 7. Summary for the design

1. The plan's kernel config: every listed item is confirmed. Nuance: VFIO_CONTAINER is `=y` **inside vfio.ko**, not vmlinux. New:
   no hung-task detector, no LoadPin, LSMs active = lockdown,capability,landlock,yama, no VFIO cdev.
2. Item 4 bootstrap set: 25 modules, 1,254,917 B. Confirmed; efivarfs is a module; vfat defaults to iocharset utf8.
3. vfio_iommu_type1 arrives via vfio's `softdep post:` under kmod. Confirmed by `-D` and at boot.
4. tun/vhost_net have no autoload path without a pre-made node. Confirmed (misc.c:138, eudev/openrc grep).
5. The cpio needs **no device nodes**: the kernel's built-in default cpio provides `/dev/console` (+ `/dev`, `/root`).
   *Correction (2026-12-13): the base carries apk's five, and a host's layer build needs its `dev/null` (pkg §5).*
   DEVTMPFS_MOUNT does not apply to initramfs boots. Pack the staging tree with a plain, owner-preserving archiver
   (busybox `cpio -o -H newc` is already in the build image). Never force 0:0. Optionally `rm -rf staging/dev/*`.
6. Owners: the build needs CAP_CHOWN (default Docker) and should assert known owners (chrony 101:102, shadow 0:42).
7. `/init -> /sbin/init` works. Fix the stated reason: /init is exec'd regardless of root=, and "no root=" is what makes rootfs tmpfs.
   Debug with `rdinit=`, not `init=`.
8. Modloop: 164 MB as shipped (confirmed). Optional saving: gunzip + depmod + `xz -Xbcj x86 -b 1M` = 100 MB (boot-proven).
   Remove the dangling `vmlinuz` symlink before depmod -b.
9. Never `apk add linux-lts` into the staging root (pulls 766.6 MB firmware + mkinitfs, whose trigger fails).

## 8. Unverified

- Whether intel_pstate runs in active mode on real hardware (it decides whether `cpufreq.default_governor=performance` maps
  to the performance *policy*, cpufreq.c:1144, or to the performance *governor*). Needs a real machine, out of scope.
- Perf-NMI hard-lockup detector on bare metal: in KVM `NMI watchdog: Perf NMI watchdog permanently disabled` (`nmi_watchdog=0`),
  but `hardlockup_panic=1` was set by the cmdline.
- Intel microcode early load (impossible to observe under KVM).
- busybox modprobe/insmod ignoring `softdep` (not tested in this run).
- libvirt 12.3 opening /dev/net/tun without loading tun (outside the kernel topic; not tested).
- Rootless Docker / Podman behaviour (user namespace: chown to mapped ids vs mknod). Only cap-dropped rootful containers were tested.
- `xhci-pci-renesas` binding a controller, and a stick behind one: QEMU has no such device (`nec-usb-xhci` is a 1033:0194,
  xhci-pci's). Its driver loads and registers.
