# towerOS

towerOS turns a PC into a hypervisor. It boots from a USB stick and runs from RAM: an immutable Alpine 3.24 image,
with ZFS for the disks and QEMU with libvirt for the VMs.

- **The stick holds the system,** and stays in the machine while it runs: the kernel's modules are read from it as they
  are needed, and every change is written to it. The disks hold your ZFS pools, the system's state and the files of each
  update.
- **Every change is tried before it is kept.** A new version boots as a *trial*. If the machine runs well for nine
  minutes, a health check (*bless*) keeps it. Otherwise the machine reboots by itself, back into the version before.
- **You describe your machine once,** in one file, `sites/<name>/system.conf`. After the first boot you change it on
  the machine itself, and each change is tried the same way.

**What it is not.** It has one network layout (a static address on the bridge `br0` over one wired NIC), one user
(root), one architecture (x86_64 with UEFI) and no installer: the system lives on the stick, and the build box makes
it. If your site is not that, the build refuses it.

**How mature it is.** One person maintains it. There are no releases and no signed images: you build your own from
`main`. A newer base may refuse a site that an older one took. No fix reaches your machine by itself, a security fix
included: you get it only when you rebuild and update (section 6). `SECURITY.md` says how to report a flaw.

**Try it in a VM first.** `tools/tw boot-test --keep` builds the template, makes a stick and boots it in QEMU on your
build box (it needs `/dev/kvm` and Docker, and takes minutes), and keeps the result for you to look at.

## Words used here

- **site**: your machine's settings, `system.conf` and any files of your own. It starts in `sites/<name>/` in your
  copy of this repository; from the first boot on, the copy that counts is on the stick, in `site/`.
- **base**: one build of towerOS itself, with none of your settings. Its id is `toweros-YYYYMMDD.N`.
- **layer**: your site, built into files that boot on top of a base.
- **generation**: a base plus the layer of your site built on it. This is what the machine boots. Its id has a base's
  form.
- **trial**: a new generation that bless has not kept yet. bless keeps it nine minutes after its boot if its checks
  pass. If they fail, the machine reboots by itself into the generation before (section 6).
- **seed**: the host's ssh host keys and its root console password. Every stick made from one seed is the same host.

## What you need

- **A build box:** x86_64 Linux with Docker, your user in the `docker` group, git, `ssh-keygen`, OpenSSL 1.1.1
  or later, and Python 3.12 or later (the standard library only). It needs the network (a build fetches Alpine's
  packages; the first stick also builds an image) and disk: about 230 MB in `out/` for each build, and `cache/`, which
  grows with each build's inputs. Nothing prunes either: delete old builds yourself.
- **The machine:** x86_64 with UEFI and Secure Boot off (the stick's boot loader, systemd-boot, is unsigned), one wired
  NIC, a disk for the `nvme` pool, and optionally disks for the `hdd` pool. Updates need `hdd`: it holds their files
  and the VM disk replicas. It needs at least 1 GiB of free RAM to build your settings on the machine itself
  (`tower-config`, `tower-update`), on top of the RAM its guests use (what the ZFS cache can give back counts as free:
  `docs/operations.md`, "Not enough memory for a build"); the base itself runs from RAM too. It takes its time from NTS
  servers over TCP 4460 alone: on a network that blocks them it gets none, which `chronyc -n sources` shows (no server
  marked `^*`); then name servers it can reach in a `rootfs/etc/chrony/chrony.conf` of your site's. In the firmware's
  setup, turn on Intel VT-x or AMD-V (also called SVM), or no `type='kvm'` VM can be defined; for passthrough, VT-d or
  IOMMU too.
- **A USB stick** of 2 GiB or more, in a USB port of any version. towerOS looks for its stick on USB alone. To run it
  in a VM, attach the stick's image as a USB disk: from a SATA, SCSI, NVMe or virtio disk the kernel starts, but the
  boot never finishes.

What the image does not ship:

- **AMD microcode.** Only Intel's (`intel-ucode`) is loaded; an AMD CPU runs with the microcode its firmware has.
- **Device firmware.** No firmware package is included. A NIC or a disk controller that needs a firmware file will not
  work until you add it under `sites/<name>/rootfs/lib/firmware/` (not `usr/lib/firmware/`, which the kernel does not
  read). The file reaches the machine with the next generation, and a driver reads it at boot, so use
  `tower-config boot`.
- **Graphics firmware.** Two drivers need it: `radeon` (AMD's Radeon HD 2000 and later, to about 2015) and `xe`
  (Intel's Arc B, Core Ultra 200V and 300). With such a GPU the screen freezes or goes black early in the boot. Keep the
  driver off, `blacklist = radeon` (or `xe`) in `[kernel]` (section 2), and the plain console stays.
- **A console on a serial port.** The console is the screen and a keyboard. On a machine with a serial port alone, use
  ssh; or, for one boot, if the boot menu shows on that port, press `e` there, type `console=ttyS0,115200` and a space,
  then Enter.

## 1. Make your own private copy

Your copy will hold your addresses and your keys: keep it private. Do not use GitHub's fork button, because the fork
of a public repository is public. Clone instead, and push to an empty private repository of your own (on GitHub, or a
bare repository on a box you own):

```sh
git clone https://github.com/gllera/toweros.git && cd toweros
git remote rename origin upstream
git remote add origin <your empty private repository>
git push -u origin main
```

Only add files to your copy; never edit upstream's. Then taking an update (section 6) is a merge that never conflicts.

## 2. Describe your machine

Copy the template and edit the copy:

```sh
cp -r sites/example sites/<name>
$EDITOR sites/<name>/system.conf
```

The template builds and boots as it is, with addresses reserved for documentation (RFC 5737). For real hardware, set
at least:

- `[host]`: `name`, `ip4` (address/prefix), `gw4` (your router), `dns`, and optionally `timezone`.
- `[nic lan0]`: the MAC address of your wired NIC. Leave `[bridge br0]` with `ports = lan0`.
- `[user root]`: your ssh public keys, one `key =` line each. They are the only way in over the network: with no key,
  root can log in on the console only, and the build prints a NOTE saying so.

Add the rest when you need it:

- `[kernel]`: `intel_iommu=on` for passthrough on Intel (AMD's IOMMU is on once the firmware's setting is), any CPU
  isolation, the drivers to keep off the host; and `[passthrough]`.
- `[zfs]`, and a `[pool NAME]` for each pool with its `scrub-day`.
  A pool besides `nvme` and `hdd` is imported only when its section says `import = yes`.
- The modules: `samba`, `nfs`, `smartd` (your disks by `/dev/disk/by-id/`), `syslog-remote` (a log host),
  `vm-backup` (one `replica` per VM disk to copy to `hdd`) and `beszel` (a monitoring agent).
- Your own additions: checks in `sites/<name>/checks.sh`, extra files in `sites/<name>/rootfs/`, modules in
  `sites/<name>/modules/`.

`sites/README.md` documents every section, key and module.

towerOS currently supports one network layout, and the build refuses any other: a static address on the bridge `br0`
over `lan0`, with a router (`gw4`). bless judges each trial by them (section 6). Root is the only user.

Commit the site. The build uses the committed tree, never your working tree, and refuses uncommitted changes:

```sh
git add sites/<name> && git commit
```

## 3. Build

```sh
sh build.sh --site <name>
```

The build checks `system.conf` first and stops with one line per problem. Then it picks an id, `toweros-YYYYMMDD.N`,
tags the commit with it (the tag stays local: nothing is pushed), and leaves the build in `out/<id>/`. Its check
reads a stick of the build with no seed (no host keys, no console password), which the build removes once the check
passes: never flash the one a failed build keeps; section 4 makes the stick. A build that refuses its builder
(`lock_check: refused: …`) is section 6's last case.

Without `--site` it builds `sites/example/`. To make your site the default, set `TOWEROS_SITE=<name>`, or add a file
`tools/towerdev/local.py` holding `DEFAULT_SITE = "<name>"` (`tools/towerdev/extension.py` describes that hook).

## 4. Make the seed and the stick

Make the seed once, then the stick:

```sh
sh build/seed.sh ~/toweros-seed                                  # asks for the root console password
sh build/provision.sh --seed ~/toweros-seed -o stick.img <id>
sudo dd if=stick.img of=/dev/sdX bs=4M conv=fsync && rm stick.img  # /dev/sdX: your stick
```

The console's keyboard is a US one: choose a password you can type on it. After logging in, `loadkeys de` (say) changes
the layout until the next boot.

Keep the seed out of git, and back it up: a stick made from another seed gives the host new keys and another
password. `provision.sh` writes the stick image (mode 0600) from the builds in `out/`.

The stick holds:

- `toweros/<id>/`: the base.
- `site/`: a copy of your `sites/<name>/`. From the first boot on, **this copy is your machine's configuration**
  (section 7).
- `gen/<id>/`: the layer built from that site. Booting `<id>` boots the base with it.
- `seed/`: the host's private ssh keys and the hash of root's password, unencrypted.

**Whoever holds the stick owns the host.** They can read the seed and change the system that the machine boots. Keep the
stick as safe as the seed, and overwrite all of it (`sudo dd if=/dev/zero of=/dev/sdX bs=4M`) before you give it away.

## 5. First boot: make the pools

Boot the machine from the stick. With no pool yet, `zfs-import` fails after 30 s; ssh and the console come up anyway.

**Make the pools before you change or update anything,** even when the network is down because a setting is wrong. A
trial without the `nvme` pool always fails: ten minutes after its boot, the machine would reboot back into the wrong
setting. So `tower-config boot` and `tower-update` refuse until the pool is there. `tower-init` needs no network: run it
on the console, correct the setting (`tower-config edit`, then `tower-config boot`, section 7), and only then reboot.

Log in as root, then:

1. Wipe the disks you give to towerOS (`wipefs -a /dev/disk/by-id/<disk>`, once per disk). `tower-init` never wipes a
   disk, and refuses one that is not blank.
2. Try it first: `tower-init --dry-run --nvme '<vdev spec>' [--hdd '<vdev spec>']`. A spec is written as for
   `zpool create`, as one argument: for example `'mirror /dev/disk/by-id/nvme-A /dev/disk/by-id/nvme-B'`. Each disk
   needs a link in `/dev/disk/by-id/`, where every boot looks for the pools: in a VM, give the disk a serial. Without
   `--hdd` now, you can add `hdd` at any time: `tower-init` with `--hdd` alone leaves `nvme` as it is.
3. If the dry run passes, run the same command with `--yes` in place of `--dry-run`, then `reboot`.

The next boot imports the pools and mounts the state. `tower-health once` reports how the host is doing; its `smart`
lines are for SATA and NVMe disks alone: a SAS disk has none.

### What persists

The system itself is in RAM and starts fresh at each boot. What survives a reboot is on the `nvme` pool: libvirt's VM
definitions (`/etc/libvirt/qemu`) and state (`/var/lib/libvirt`: nvram and vTPM state), the logs (`/var/log`), each
module's state dataset (`nvme/sys/<module>`, such as samba's), and your VM disks, which you keep on zvols under
`nvme/vms/<vm>/`. Anything else you write to the root is gone at the next boot: put it in `site/` (section 7).

A pool is not a backup. The `vm-backup` module copies the VM disks you name to `hdd` every night, and
[Restoring a VM's disk](docs/operations.md#restoring-a-vms-disk) gets one back.

### Your first VM

The VMs are libvirt's: `virsh` and `qemu-img` are there, and `virt-install` is not. Make a disk, put the installer's
ISO on a pool, write a definition and define it. QEMU runs as the user `qemu`, not as root, so every directory above a
disk, an ISO or an nvram file must let others search it (`o+x`): an ISO in `/root` (mode 0700) fails to open with
`Permission denied` (R187). With the bridge `br0` for the network and the base's own firmware (`/usr/share/OVMF`), a
small one is:

```sh
zfs create -p -V 20G nvme/vms/guest-a/disk0          # the disk: a zvol, which vm-backup can replicate
zfs create nvme/iso                                  # the ISOs, at /mnt/nvme/iso: copy the installer there
cat > /root/guest-a.xml <<'EOF'
<domain type='kvm'>
  <name>guest-a</name>
  <memory unit='GiB'>2</memory>
  <vcpu>2</vcpu>
  <os>
    <type arch='x86_64' machine='q35'>hvm</type>
    <loader readonly='yes' type='pflash'>/usr/share/OVMF/OVMF_CODE.fd</loader>
    <nvram template='/usr/share/OVMF/OVMF_VARS.fd'/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode='host-passthrough'/>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type='block' device='disk'>
      <driver name='qemu' type='raw'/>
      <source dev='/dev/zvol/nvme/vms/guest-a/disk0'/>
      <target dev='vda' bus='virtio'/>
      <boot order='1'/>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='/mnt/nvme/iso/installer.iso'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
      <boot order='2'/>
    </disk>
    <interface type='bridge'>
      <source bridge='br0'/>
      <model type='virtio'/>
    </interface>
    <graphics type='vnc' listen='127.0.0.1'/>
    <video><model type='vga'/></video>
  </devices>
</domain>
EOF
virsh define /root/guest-a.xml && virsh start guest-a
```

The empty disk boots nothing, so the ISO boots; once the guest is installed, the disk boots first. A console listens on
loopback only: reach it through an ssh tunnel to the VNC port `virsh vncdisplay guest-a` names. To bring a definition
from another host, run it on towerOS through `prep-xml.sh IN.xml > OUT.xml`, which makes the emulator path, the video
and the console fit (a SPICE console becomes VNC, virtio video VGA). It refuses what is yours to choose and says what to
write: a machine type this QEMU does not have, another distribution's UEFI files (without them the guest loses its saved
boot entries), Secure Boot with enrolled keys (the image has none) and more (`docs/design.md` §3.13). The disks' paths
and the network it does not look at. Set `autostart` with `virsh autostart guest-a`.

**A VM that starts with the host must have every disk and ISO on `nvme`.** Those VMs start before the other pools
are imported: one with a disk on `hdd` often stays off after a boot, and an update's trial then fails (section 6).

## 6. Update to a new base

Read `UPGRADING.md` first: some changes need a step before the update (a host whose guests ran as root, a site a newer
base refuses, a stick made before generations, a script that reads an exit code).

On the build box, take upstream's changes and build:

```sh
git fetch upstream && git merge upstream/main
sh build.sh --site <name>
```

Copy the new base to the host, install it, reboot into it and wait for its verdict, in one command:

```sh
tools/tw deploy root@<host> <id> --reboot
```

**After that reboot, leave the VMs alone for ten minutes.** The new generation runs as a trial, and a trial that fails
reboots the machine by itself. Nine minutes after the boot, bless keeps it if it finds:

- the `nvme` pool imported, and the state on it mounted;
- the network up: the NIC's link, your address on `br0`, sshd listening on it, on any port, and an answer from your
  router;
- libvirt answering, and **every VM that starts with the host running**, not shut down or paused;
- the passthrough devices on their driver, and the watchdog running.

After ten minutes without that, the machine reboots into the generation before. When only the router is silent, it tries
the trial again first, three boots in all. `tower-config status` says `blessed` once the trial is kept.

`tw deploy` checks the build here, copies its seven files in one ssh session into `/mnt/hdd/backups/toweros/<id>/`
(refused while the hdd pool's dataset is not mounted there; a complete copy the host already holds is skipped, so a
rerun after a refusal skips the copy and runs the rest again), runs the new base's checks of the host itself when the
host's base has none (below), then tower-update on the host. With `--reboot` it then runs `tower-reboot` on the host
(below) and waits, up to 30 minutes, for the boot that follows: exit 0 once the new generation's trial is blessed; 1
when the host fell back to another base, when it did not reboot into the trial (a VM still running, its line says which;
or the host booted another entry: the trial stays pending, untried), when the wait ran out, or when a fork's step after
the bless failed (`AFTER_BLESS`, `tools/towerdev/extension.py`; the base stays blessed); 2 when tower-reboot refused, or
the host's running base has none, the new base installed all the same. Without `--reboot` it never reboots: run
`ssh root@<host> tower-reboot` yourself. `tw deploy root@<host> <id> --resume` is the wait alone, for a deploy that
ended before its verdict (one run from a VM of that host may end with the VM). By hand: copy exactly `SHA256SUMS
cmdline intel-ucode.img manifest modloop.squashfs rootfs.cpio.zst vmlinuz` of `out/<id>/toweros/<id>/` into
`/mnt/hdd/backups/toweros/<id>/` (tower-update refuses any other file), then run `tower-update <id>` on the host.

tower-update checks the base, builds your settings (the stick's `site/`) on it with the new base's own checks, and
writes both to the stick as a new generation. It prints the generation's id and never reboots: the reboot is yours, and
it starts the trial (above).

`tower-reboot` reboots the host once its VMs allow it. It shuts down each running VM that does not start with the host
(no autostart), waits for them, up to 10 minutes (`--stop-timeout SECS`), then reboots; the reboot shuts down the VMs
that autostart.

**A reboot cuts the power of a VM that is still running after 3 minutes.** `tower-reboot` leaves only the VMs that
autostart to that; a plain `reboot`, a failed trial's and an unconfirmed switch's (section 7) leave every running VM to
it. A trial that fails because the watchdog is not running, or that nothing has judged after twelve minutes, does not
wait at all: the machine resets at once, and its VMs with it. If a VM may need longer, one that is installing updates,
say, shut it down yourself first.

A paused or suspended VM without autostart is left as it is, and it holds `tower-reboot` until you resume it (it is then
shut down) or stop it yourself. A VM without autostart that still runs or is paused after the 10 minutes stops the
reboot: `tower-reboot` never forces one off, and the log says which (`/var/log/toweros/reboot.log`, or `tower-reboot
--status`). It goes on by itself once started, so you may run it from a VM of that host; `tower-reboot --cancel` stops
it before the reboot. It refuses while another command writes the stick, while a live switch is pending, and on a trial
boot until bless has judged it, within about ten minutes of the boot. It reboots into a `tower-config boot` trial
(section 7) as well.

`tower-reboot --hibernate VM` (repeatable; `tw deploy … --reboot --hibernate VM` passes it on) hibernates that VM across
the reboot instead of shutting it down, so its sessions survive (without autostart it stays off until you start it,
and then resumes); the VM needs a swap area for its RAM, `resume=` (and
`resume_offset=` for a swap file) on its kernel line and in its initramfs, and a guest agent that supports suspend to
disk (else it is shut down as usual). A VM that mounts the host's NFS over TCP also needs a systemd-sleep `post` hook
running `ss -t -K state established dport = 2049`: when the host does not reboot after all, its restored socket hangs.

- **Your settings come from the stick, not from the build box.** The build's site goes only onto a new stick. To have
  the build check the settings the machine will use, first copy the machine's site into `sites/<name>/` (section 7).
- **A new base may refuse a site an older one took** (a renamed key, say). tower-update then prints the build's lines
  and writes nothing. Fix the site against the new base with `tower-config edit --base <id>` (section 7), then run
  tower-update again.
- **A new base checks the host first** (its preflight, before it builds anything): a `preflight: FAIL …` line names what
  the host must change before it takes this base (a directory that would block qemu, say), and tower-update then writes
  nothing; do what it says, then run tower-update again. A `preflight: WARN …` line is for you to know, and the update
  goes on. A host whose base predates these checks gets them only through `tw deploy` (`UPGRADING.md`).
- **A trial you have not rebooted into yet** gives way when the base you install is newer than its own: tower-update
  installs over it and says so (`superseding the untried trial …`); any other pending trial refuses before the build.
- **To go back after an update was kept,** run `tower-config boot --base <id>` with the id of the base before
  (`tower-config status` lists it), then `tower-reboot`: your settings as they are now, on the old base, as a trial. The
  second change after the update can drop the old base from the stick: then `tw deploy` its build, as for an update
  (keep that build in `out/` until then).
- **A stick made before generations** (one without `site/`) cannot take a base with generations: make a new stick
  (section 4). **Do not run tower-update on a machine booted from an old stick:** its tower-update would install the
  base with none of your settings, a trial that can only fail (`UPGRADING.md`).
- **If a command refuses because of a *twin*** (two names on one file's data, left on the stick by a power cut during
  a rename), its lines say how to repair the stick on another computer. `docs/operations.md` explains twins and what
  else can happen.
- **If the build refuses its builder** (`lock_check: refused: …`): the builder's package versions are upstream's lock,
  `build/builder.lock`, and Alpine no longer serves one of those that write the image. Do not edit the lock: build with
  `TOWEROS_BUILDER_DRIFT=warn sh build.sh --site <name>` until upstream bumps it and you merge that. The manifest's
  `# builder` line records the drift, and that build's bytes are not the locked builder's (`UPGRADING.md`).

## 7. Change the configuration

The stick's `site/` holds your settings, laid out as `sites/<name>/` is. This is the copy that counts: you change it on
the machine, and tower-update builds it onto every new base. No build box or network is needed. Log in as root
(`ssh root@<host>`) and choose one of two ways.

**At the next boot** (works for any change):

```sh
tower-config edit           # edit site/system.conf; the change is checked before it is saved
tower-config boot           # make the next boot a trial of the new settings
tower-reboot                # stop the VMs without autostart, then reboot (section 6)
```

**Now, without a reboot** (for a change the running machine can take):

```sh
tower-config edit
tower-config switch         # applied now; press Enter to keep it, or the machine reboots without it
```

Either way the change is tried before it is kept: bless judges a `boot` trial, and a `switch` that you do not confirm
undoes itself. After the reboot into a trial, leave the VMs alone for ten minutes, as after an update (section 6).

### The commands

- `tower-config edit [FILE]` edits `site/FILE` (`system.conf` by default), the way visudo does: on a copy, which is then
  built on the running base with a build's checks. A change that does not build is refused with the build's lines,
  nothing is written, and your copy is kept. FILE may be any path in `site/`, a new one too, such as `perms` or
  `rootfs/etc/motd`. `edit` changes `site/` only, not the running system. `--base <id>` checks against another base:
  one on the stick, or one in `/mnt/hdd/backups/toweros/<id>/` (the one tower-update refused, say).
- `tower-config boot [--dry-run]` builds `site/` on the running base into a new generation and makes it the next
  boot's trial (`next boot: <id> (trial)`). `--base <id>` builds on another base already on the stick. It refuses while
  another trial or a switch is pending, while the running generation is not blessed yet, or while there is no nvme pool
  (`tower-init` first); running `boot` again before the reboot replaces its own trial on the same base. `--dry-run`
  builds and checks, and writes nothing.
- `tower-config switch [--dry-run] [--force] [--confirm-within DURATION]` builds `site/` the same way, applies it to
  the running machine at once, and keeps it only once you confirm it (below). `--dry-run` prints what it would do.
- `tower-config confirm` keeps a pending switch from another session, as an Enter at the switch's prompt does.
- `tower-config status` lists the generations, newest first: each one's id, its base, `blessed`, `trial` or `bad`, and
  `running` on the one that booted. A pending switch is listed first. The last line says whether `site/` holds a
  change that does not run yet (`site: changed since <id>`).
- `tower-config diff [A [B]]` shows what changed between two sites: by default, between what runs live (a switch's
  generation too) and `site/`.

If a trial fails and the stick falls back, `site/` still holds your change, and the next `boot` or tower-update builds
it again: fix it or undo it first.

The software comes with the base: a site's layer holds settings only. A module whose packages the base lacks is
refused (`layer: module NAME needs PACKAGE: build a base with them`).

### A live switch

`tower-config switch` writes the new and changed files into the running system and does what they need: it sets a
new host name, applies the sysctl files again, makes a new module's state dataset, starts a new service, reloads sshd,
and reloads or restarts a module's service when its files change. Then it prints a summary and waits. Enabling samba
and adding a key to root, say:

```
toweros-20261212.3 → toweros-20261212.4: module samba, 13 paths, dataset nvme/sys/samba, samba start, sshd reload
press Enter within 2 min to keep it; otherwise the host reboots into toweros-20261212.3
```

- **Enter keeps it:** the generation becomes the next boot's trial, and runs until then.
- **Anything else leaves it pending** (other input, no answer or Ctrl-C, and the switch exits 3; a dropped session,
  and it exits 129): `tower-config confirm` from any session can still keep it until the time it names.
- **If no one confirms it in time,** a timer reboots the machine into the generation the prompt names. Every running VM
  has 3 minutes to shut down, then its power is cut (section 6). Nothing of the switch reached the stick, so the machine
  comes back without it. The timer runs apart from your session, so a change that cuts your connection undoes itself.
  `--confirm-within` sets the time, from 10 s to 60 min (2 min by default).

A switch refuses a change that only a boot can apply, and offers `tower-config boot` instead: a removed file (a
disabled module, say), a stopped service, and changes to the network, the kernel command line, the drivers and
passthrough (`modprobe.d`), the time zone or libvirt, whose restart would stop every VM. It also refuses to overwrite
a file edited by hand on the machine; `--force` overwrites it. `docs/operations.md` lists every rule, what happens
when a switch fails, and what an interrupted command does.

### Editing site/ on another computer

`site/` is on the stick's FAT partition, so you can also edit it with the machine off and the stick in another
computer. Keep Unix line endings (LF) in the files the build reads (`system.conf`, `perms`, `checks.sh`, and a module's
`module.conf`, `perms`, `checks.sh` and `render.sh`): Windows line endings are refused, naming the file. FAT keeps no
file modes: a file is laid 0644 unless a `perms` line says otherwise. The change is built at the next
`tower-config boot` or `switch`.

### Removing a file from site/

`edit` creates and changes files but never removes one. Remove it with the stick in another computer, or on the
machine: hold the stick lock (bless and every writer of the stick take it) while the stick is writable, then make it
read-only again:

```sh
flock /run/toweros/stick.lock sh -c 'mount -o remount,rw,sync /media/stick && { rm /media/stick/site/rootfs/etc/motd;
  sync -f /media/stick; }; mount -o remount,ro,async /media/stick'
```

### Keeping a copy

**The stick has the only lasting copy of these settings.** When it dies, every change since your last copy is lost. So
after each change you keep, copy the machine's site into your copy of the repository and commit it:

```sh
ssh root@<host> tar -C /media/stick/site -c . | tar -x -C sites/<name>
git add sites/<name> && git commit
```

tar adds and replaces files but deletes none: remove from `sites/<name>/` what you removed on the machine. The commits
are your history too. [A dead stick](docs/operations.md#a-dead-stick) says how to make a new one from this copy.

## Contributing

- **Tests:** `tools/tw test [SUITE…]` runs every unit suite in its environment (Docker, about two minutes). It prints
  `all passed`, or the failed suites with their output. `CONTRIBUTING.md` describes the environments and the
  conventions.
- **The boot test:** `tools/tw boot-test [--keep] [REV]` builds the template twice, makes a stick and boots it in QEMU
  with KVM inside Docker. It makes the pools, checks that the machine builds the build box's layer byte for byte,
  updates to the second build and waits for bless. Then it changes the configuration with `tower-config`: one switch
  left unconfirmed (the timer must undo it), one confirmed and then booted as a trial. It needs `/dev/kvm` and takes
  minutes. A change to the image needs a pass.
- **The design:** `docs/design.md` holds the image's contracts, `docs/facts/` the measurements behind them,
  `docs/tower-health-report.md` the health report's format, `docs/decisions.md` the base's decisions, and
  `docs/operations.md` the details of running a host. `sites/README.md` is the reference for sites and modules.

Open a pull request against `main` with `tools/tw test` green (`CONTRIBUTING.md`).

towerOS is MIT-licensed (`LICENSE`).
