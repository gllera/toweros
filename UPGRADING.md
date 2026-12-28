# Upgrading towerOS

What a host, a site or a tool of yours needs when it moves to a newer base. The update itself is `README.md` section
6; read this page before it. Most notes name their decision in `docs/decisions.md`, which says why the change was
made and what it costs.

towerOS has no release numbers: a base is its build id, `toweros-YYYYMMDD.N`, built from one commit. A note is yours
when the base your host runs was built from a commit without that decision. On the build box, with `REV` the
`TOWEROS_GIT_REV` line of the host's `/etc/toweros-manifest`, `git show REV:docs/decisions.md | grep '^## R187'` (say)
prints nothing then.

## Every update: a newer base may refuse your site

A new base checks the site with its own schema and modules (R174 item 5), and these checks grow. tower-update then
prints the build's lines and writes nothing: fix the site against the new base with `tower-config edit --base <id>`
(README section 7), then run tower-update again. What newer bases refuse is listed below, under "Site lines a newer
base refuses".

A new base checks the host too, before it builds anything (R194): its preflight prints `preflight: FAIL …` for what this
host must change first, and tower-update then writes nothing, or `preflight: WARN …` for what you should know, and the
update goes on. Do what a FAIL line says, then run tower-update again.

## The first base that checks the host (R194)

A base older than R194 has no preflight, and its tower-update runs none, so the first base that carries one is checked
only when `tw deploy` installs it (README section 6): on a host without `/usr/libexec/toweros/preflight`, it runs the
new base's checks before tower-update, and stops on a FAIL with nothing installed. Installed by hand, that base is
checked by no one: act on this page's notes for it first. From that base on, tower-update runs each new base's checks
itself.

## A stick made before generations (R174)

A stick made before generations has no `site/`, and nothing converts it. Make a new stick from your seed and the new
build (README section 4), and boot the machine from it. The pools import as they are, the host keeps its keys, and the
old stick stays your way back.

**Do not run tower-update on a machine that booted from an old stick.** Its tower-update predates generations and
installs the new base as it installed every build: as an entry with none of your settings (no address, no keys). bless
can only fail that trial, having no `host.conf` to judge it by, and the stick falls back to the version before only once
the trial has failed. A tower-update or tower-config of a base with generations refuses a stick without `site/` and
writes nothing (`this stick predates generations: make a new stick (README §4)`).

A machine still on an old stick also runs an image without tower-config: make it a new stick.

## Guests that ran as root (R187)

QEMU and swtpm run as `qemu:kvm` (uid 36, gid 34), never as root. Before a host whose guests ran as root takes a base
with this change, every directory above a guest's disk image (and its backing files), ISO, nvram file, chardev path, 9p
share or vTPM state dir must let others search it (`o+x`), no definition may turn relabelling off, and what libvirt does
not label (a 9p share's dir, a PCI `<rom file=…>`, say) must be qemu's to use. R187 item 2 has the command that prints
each directory that would block qemu, but for those above a qcow2 image's backing files, which it says how to find; a
base that carries R194 runs that check itself (its `R187.sh`) and refuses a host that fails it (a dir qemu owns, or of
group kvm, passes by its owner's or group's bit; one qemu reaches by an ACL alone does not, as BusyBox cannot read
ACLs), but it does not check what libvirt does not label (a 9p share's own dir, which qemu must search, read and maybe
write; a `<rom file=…>`; a `<qemu:commandline>` argument): check those yourself. A guest that one blocks does not start
until it is fixed, and an autostart guest that does not start fails the trial: the update falls back after ten minutes.
Then fix the directories on the fallback and install the same base again with `tower-config boot --base <id>`
(tower-update refuses an id already on the stick). An ISO a guest used stays qemu's once the guest stops. A site that
needs user namespaces (`user.max_user_namespaces = 0` since R187) sets the key in a sysctl file of its own.

## sshd on another port, or an ssh server of another name (R210)

bless now looks for sshd itself on the host's address, at any port, where it looked for any listener on port 22. A site
whose `sshd_config` names another port can now be blessed; before, each of its updates was marked bad and fell back.
There is nothing to do for it.

A site whose ssh server is another program (`SSHD_BINARY` in `/etc/conf.d/sshd`, or a service of its own) must act
before the update: the program's file name must be `sshd`, `sshd.pam` or `sshd.krb5`, or each update is marked bad and
falls back.

## Builds, options and keys the base no longer has (R175)

| What you may still use | What it is now |
|---|---|
| `[host] update-gate` in a site, or a stick's `site/` | refused (`system.conf: [host] update-gate: unknown key`): remove the line; on a host, `tower-config edit --base <id>` |
| `build.sh --local`, `provision.sh --local` | accepted, and changes nothing: the build is always local, and nothing is pushed or mirrored |
| `build.sh --no-mirror`; build.sh's exit codes 3 and 4 | gone: a usage error exits 2 |
| `mkstick.sh --append`, `provision.sh --append` | a usage error: an entry's options are the build's, exactly. A word a harness needs goes outside the entries: the SMBIOS type 11 `io.systemd.boot.kernel-cmdline-extra` string, or sd-boot's editor |
| `tower-update --untested` | no option (a bad id): tower-update reads no smoke stamp |
| the cmdline words `toweros.rig`, `toweros.bless_at`, `toweros.backstop_s`, `toweros.wd_t`, `toweros.guests_maxwait` | inert: carried as any other word, and every timer keeps its production value |
| a fork's `DEFAULT_BUILD_MODE`, `BUILD_ENV`, `preflight`, `BOOT_NOT` or `RIG_HARNESS` in `local.py` | read by nothing; `tw stage-inputs` refuses the `rig` stage |

A build made before R175 may hold a `NOT-MIRRORED` marker in its version dir. Leave it out when you copy a
base to a host: tower-update refuses any file but the seven. `provision.sh` and `mkstick.sh` skip it. An id that only a
retired mirror holds provisions with that build's own `provision.sh`, from its tag.

## Site lines a newer base refuses

- **Names in a site module's `module.conf`** (R180): an `[option]` or `[fetch]` name is `[a-z][a-z0-9-]*`, a
  `[service]` name `[a-z0-9][a-z0-9._-]*`; any other is refused with `bad name 'NAME'`. Rename a fetch in its section
  header alone; a service with its init script and `conf.d` file; an option with its key in `[module NAME]` and its
  `OPT_` variable.
- **samba's `account`** (R181): a uid of 1000 or more, not a user of the base's `/etc/passwd`, and no name or uid twice.
  An account you give a new uid leaves its files on the shares under the old one: `chown -R` them to the new uid on
  the host once the base with the new site boots.
- **beszel's `listen`** (R183): a port of 1024 or above. The agent runs unprivileged, so the hub shows no SMART data;
  smartd still watches the disks.
- **A `[dataset]` `mount`** that is not written as the mount table shows it, or that holds a blank.
- **The `[kernel] cmdline` words** `--`, and `module_blacklist=` and `initcall_blacklist=` in either spelling (`_` or
  `-`).
- **An `/etc/ssh/sshd_config` of your own** whose required lines sshd would not follow. The check now reads the file as
  sshd does: each required line must be the first of its keyword and stand before any `Match`, in any case, written
  `Keyword value` or `Keyword=value`, and `Include`d files count. Also refused: a `Match` that turns password logins on,
  a `ListenAddress`, `AllowUsers` or `PermitRootLogin` that allows more than `system.conf` does, and an `Include` with
  quotes or a backslash, of a link, of a file outside `/etc` that the image lacks, or nested more than 16 deep.
- **An `/etc/crontabs/root` of your own** with `[module vm-backup]` on, when it does not run every replica: it replaces
  the crontab the module's lines go into, so the backups stopped with nothing said. Copy the module's commands into
  yours, `/usr/local/sbin/tower-vm-backup SRC DST` for each `replica`, at any hour, with a name that holds blanks
  quoted.
- **samba's `account`** with a uid already used under another spelling (`01000` for `1000`), or above 4294967294.
- **A `usr/share/toweros/state-mounts` of your own** whose last line has no newline: that line was never mounted.
- **An ssh `key` sshd cannot read** (R205), in `[user root]` and `[module beszel]`: in quotes, cut short, of a type sshd
  does not take, or, in `[user root]`, with a blank between its options or a value without double quotes. sshd refuses
  all of these: a key that lets you in today is not one of them. Paste the whole line of the `.pub` file, with no
  quotes around it.
- **An `/etc/lvm/lvm.conf` of your own** (R207) whose first line, but for comments and blank ones, is not the base's
  `devices { global_filter = [ … ] }` as it is, or any other line in `/etc/lvm/*.conf` that sets `global_filter`: copy
  the base's line to the top of the file, and put your own patterns in `devices/filter`, best in
  `/etc/lvm/lvmlocal.conf`.
- **A smartd `device` line smartd cannot read** (R211), which is refused by the build and by tower-update, with the line
  and smartd's reason. Until now such a line left every disk unwatched (`grep smartd /var/log/messages` shows `fatal
  syntax errors`). So are a list that names no disk and, in an `/etc/smartd.conf` of your own, a DEVICESCAN after blanks
  or on a continued line, on which smartd scanned: name the disks.
- **`[zfs] arc-max` and `arc-min`** (R214) with a 0 before the number, or above 18446744073709551615. zfs reads a
  leading 0 as octal, or does not load: write the number of bytes in plain digits.
- **A vm-backup `replica`** (R214) whose DST another line gives to another SRC, whose DST is its SRC, or with two blanks
  before the `->`. Each failed every night: give each SRC a DST of its own, and check that it has a replica.
- **An `/etc/crontabs/root` of your own with Windows line endings** (R213), when `[module vm-backup]` is on: the last
  command of each such line never ran as written, a replica among them. Save the file with LF line endings, and check
  that each replica has a recent night.
- **A file name that ends in two dots, or in a blank and a dot** (R214), anywhere in the site directory on the build
  box: a stick was made with it, but no host can read the file, nor build from that stick's `site/`. Rename the file; on
  such a stick, `mdel` of mtools removes it.
- **A site directory that holds a file git ignores** (your own excludes file counts), on the build box: such a file was
  never in the image. Move it away, or commit it with `git add -f` if the site needs it. What macOS, Windows, editors
  and Python leave behind (`.DS_Store`, `._*`, `Thumbs.db`, `*~`, swap files, `__pycache__`) is not refused for that.
- **An `/etc/passwd` or `/etc/group` of your own** without the base's `chrony` line: keep it as the base has it.

A `perms` file whose last line has no newline is not refused, but that line was ignored and is now applied: look at it
before the update, as the file it names may change its mode.

## Building a base: the builder's lock (R191)

The build runs in a builder whose package versions `build/builder.lock` holds. When Alpine no longer serves a locked
version of a package that writes the image, the build refuses with nothing tagged (`lock_check: refused: …`). The lock
is upstream's to bump; a fork or an adopter does not edit it. Until your copy merges upstream's new lock, build with
`TOWEROS_BUILDER_DRIFT=warn sh build.sh --site <name>`: the manifest's `# builder` line records the drift, and that
build's bytes are no longer the locked builder's.

## Programs and scripts that read towerOS

- **tower-update** (R186) exits 2 when it refuses with nothing written, 1 when it failed after writing, where every
  refusal exited 1. A caller that held every non-zero code for a failure and showed the message on stderr needs no
  change; one that matched 1 as the refusal must take 2.
- **`tower-config switch`** (R185) exits 3 when it leaves its switch pending, where it exited 0: 3 is "applied live, not
  kept yet".
- **provision.sh** (R188) exits 2 when it refuses, where it exited 1. Its seed dir must hold exactly the seven seed
  files, and the first stick on a box builds the builder image, which needs the network once.
- **`/run/toweros/last-reboot`** (R190) holds `key=value` fields (`hard-reboot=`, `bless=`, `maintenance-stop=`), where
  it held the bare reason; the `boots` line gains the same fields after its state. A fallback to a base from before
  R190 leaves its two new efivars unread, and the next boot of a later base says them of its previous boot.
- **`/etc/toweros-features`** (R189) has no `tailscale=0` line.
- **`tower-config status`**'s last line says `site: as live` where it said `site: as running` (the live generation, a
  kept switch's after a switch, is what `site/` is compared with), and **`tower-config diff`** with no generation named
  compares the live generation, where it compared the running one.
- **`prep-xml.sh`** (R179) exits 2 when it refuses a console that listens beyond loopback; other errors still exit 1.
- **Four new NV efivars** under towerOS's GUID: `TowerOSNewTrial` and `TowerOSEarlyFails` (R184), and
  `TowerOSBlessVerdict` and `TowerOSCleanStop` (R190). A tool that lists or clears towerOS's efivars leaves them be.
- **Superseding an untried trial** (R192) works only once the running base has this change: the first update onto it
  is installed by the old tower-update, which still refuses a pending trial of an older base, and only after the
  build; the supersede holds from the next update on.
- **A new trial's early failures are bounded** (R184) only once the running base has this change: the first update
  onto it is installed by the old base, which marks no trial, so that trial keeps the old retry; the bound holds from
  the next update on.
- **tower-reboot** (R195) runs only once the running base has it: reboot the host by hand into the first base that
  carries it, as `tw deploy`'s closing line says (`--reboot` installs that base, then exits 2, not rebooted), and `tw
  deploy HOST ID --resume` then waits for its verdict.
- **tower-reboot** (R200) exits 2 on a trial boot until bless has judged it, within about ten minutes of the boot: wait,
  or use `reboot`, which costs the trial one try. `--hibernate` takes a guest's name only, no id or UUID.
- **`/run/toweros.hold`** (R200) also appears at the start of every shutdown, where only an operator or a maintenance
  boot set it.
- **`TowerOSEarlyFails` and `/run/toweros/early`** (R201): the efivar also counts the boots of a trial sd-boot could not
  rename, and the file can read `unrenamed-trial`.
- **The order the stick is written in** (R202) holds only once the running base has it: the first update onto it is
  still written by the old base. Run `tower-stick-check` after that update. An `unread` line names damage an earlier
  power cut left, with the way out. From then on `tower-config edit`, `boot`, `switch` and tower-update can refuse
  (exit 2) over what a power cut left (`docs/operations.md`, "A stick the kernel set read-only").
- **tower-vm-backup** (R203): where it has failed each night with `recv rc 1` since the clock was wrong, let it run once
  on the new base. If it still fails, `zfs rename` the replica aside, and the next run sends a full one. tower-health
  may now show failures that a result dated in the future had hidden.
- **A build that did not pass its check** (R204) lies in `out/<id>/unchecked/<id>/`, where it was in
  `out/<id>/toweros/<id>/`.
- **`tower-config boot`, its `--dry-run` and tower-update** (R208) exit 2 while no nvme pool is imported, or while it
  lacks `nvme/sys/log`, the last state dataset `tower-init` makes. A host set up with `tower-init` sees no change while
  its pool is imported. A script that writes a trial before `tower-init` must run `tower-init` first. A site whose own
  `usr/share/toweros/state-mounts` leaves `nvme/sys/log` out needs it now: `zfs create nvme/sys/log` on the host.
- **Panic records** (R206): a base with linux 6.18.69 or later and without this change keeps none in the firmware's
  variables. Nothing to do but update; `dmesg | grep efi_pstore` then says `enabled`. On firmware with ACPI ERST, the
  records were kept there and still are, and the line says `pstore has the erst backend`.
- **USB controllers** (R206): the base now loads the EHCI, UHCI, OHCI and Renesas xHCI drivers at boot. A controller you
  pass to a guest must be in `[passthrough] ids`, which vfio-pci claims first: a `[kernel] blacklist` of `ehci_pci`,
  `uhci_hcd`, `ohci_pci` or `xhci_pci_renesas` no longer keeps it off the host.
- **`prep-xml.sh`** makes a SPICE console VNC and virtio video VGA, and refuses (exit 1) what this image's libvirt or
  QEMU would: other SPICE, RDP, a second video or VNC, a machine type QEMU does not list, another distribution's UEFI or
  BIOS files, enrolled Secure Boot keys. Run it on the host, whose QEMU it asks. A script that calls it may see a
  definition changed or refused that passed before; none of those could be defined and started as it was.
- **`tw stage-inputs lookup` and `record`** (R198) are gone, with `SI_STORE`: each exits 2 with the usage, as an
  unknown command does. A runner that kept its stages' verdicts through them keeps them itself, keyed by `tw
  stage-inputs hash`, which is unchanged.

## The network and the guests

- **Samba** (R181) serves SMB on 445 alone, with no NetBIOS: browsing the network no longer lists the host, and a
  Windows client that maps `\\HOST\share` by the host's name, which NetBIOS answered, loses the share (the host's
  address is static, so no DHCP server puts its name in the network's DNS). Before the update, add a DNS or `hosts`
  entry for the host on the clients, or map the share by its address.
- **Time** (R182) comes from NTS servers over TCP 4460: a network that blocks it gets no time, where UDP 123 served,
  and nothing fails or warns. After the update, `chronyc -n sources` on the host lists the servers, `^*` before the one
  in use. A network that cannot reach them needs servers it can reach, in a `rootfs/etc/chrony/chrony.conf` of the
  site's own (`tower-config boot`).
- **`prep-xml.sh`** (R179) refuses a console that listens beyond loopback, so a definition it took before may be
  refused: make its console listen on loopback, and reach it through an ssh tunnel.
- **LVM inside a VM's disk** (R207) is no longer activated on the host. From the first boot of the new base,
  `zfs destroy` and `zpool export` no longer fail as busy for that reason. A volume group of the host's own on a zvol is
  no longer seen either: move it to a real disk, or to a dataset, before the update.

## Pools, memory and replicas

- **`[pool NAME]`** (R209): the base still imports no pool but `nvme` and `hdd` until you write the new key, and a build
  now says so of each other pool a site declares (`layer: NOTE: [pool NAME] has no import`). Once the new base is kept
  (an older one refuses the key), write `import = yes` to have every boot import the pool, never for a pool whose disk a
  VM gets, or `import = no` when a module or a guest of yours uses it. A script of your own that imports the pool can go
  once the key says `yes`.
- **The boot mounts the datasets of `nvme` and `hdd` alone** (R209), where it ran `zfs mount -a`. A pool that a script
  of yours imports with `zpool import -N` is no longer mounted along with them. Before the update, have the script run
  `zfs mount -R NAME` after its import. Once the new base is kept, you can write `import = yes` instead, and drop the
  script.
- **tower-init** (R209) refuses a disk without a link in `/dev/disk/by-id/` (a VM's disk needs a serial). A script that
  reads its messages finds other lines; the exit codes are the same.
- **An update refused for want of memory** (R212): a base without R212 does not count the ZFS cache, and says `not
  enough memory for a layer build` on a host whose guests leave enough. Halve the cache for the update, then run
  tower-update again:

  ```sh
  awk '$1 == "size" { printf "%.0f\n", $3 / 2 }' /proc/spl/kstat/zfs/arcstats > /sys/module/zfs/parameters/zfs_arc_max
  zpool sync nvme
  ```

  The next boot sets the cache back. Still refused: run the two lines once more, or stop a VM.
- **vm-backup** (R213): where `/var/log/messages` says each night that a filesystem's replica `exists with no bk-
  snapshot in common`, that replica was never made: another one under it ran first. The new base orders the runs but
  cannot repair it: follow `docs/operations.md`, "A replica with others under it", once. In a crontab of your own, put a
  DST after any DST above it.
- **An unencrypted disk whose DST is under an encrypted dataset** (R213), an encrypted filesystem's replica included: a
  new replica failed there every night, unless it could take that dataset's key, and still does; `/var/log/messages` now
  says why. Give the disk a DST that is not under one or, on a pool that is itself encrypted, one in a dataset you made
  there with `encryption=off`, and check that it has a night. New: if that dataset is read-only (`readonly=on`), a first
  replica in it is refused; make it `readonly=off`. A replica that is there goes on until you set it aside, after a
  rollback for example: then the same holds for the new one.
