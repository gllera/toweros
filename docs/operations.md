# Operating a towerOS host: the details

`README.md` is the guide: it installs a machine, updates it (section 6) and changes its configuration (section 7).
This page holds what the guide leaves out: what each command refuses, how a live switch decides, and how to recover
when a command or a power cut leaves the stick in an unusual state. The contracts behind it are in `docs/design.md`
(§3.12 `tower-update`, §3.12a generations, §3.12c `tower-config`, §3.12d the live switch). What a host needs when it
moves to a newer base, an old stick among it, is in `UPGRADING.md`.

## Interrupting a command

- **tower-update**, **`tower-config boot`** and **`tower-config confirm`** run to their last line once they have written
  the next boot's entry: a Ctrl-C, a Ctrl-\ or a dropped session then no longer cuts them short. While they write the
  stick, a Ctrl-Z does not stop them. A dropped session never cuts a `confirm`.
- **`tower-config switch`**: once you press Enter, a dropped session no longer cuts the confirm; a Ctrl-C or a Ctrl-\
  before it has written the next boot's entry still does, and the switch stays pending (see "A live switch" below).

## Exit codes

tower-update exits 0 when it has installed, 2 when it refused with nothing written to the stick (a bad id, a bad source,
no nvme pool, a pending switch or trial, a twin on the stick, a site the base refuses, a host its preflight refuses:
the message says which; a new module's state dataset it made before a late refusal stays), 1 when it failed after
writing or a build failed, and 129, 130, 131 or 143 for a signal: a caller tells "nothing happened, fix and retry" (2)
from "look at the stick" (1).

## A build that refuses its builder

`build.sh`, on the build box, refuses before it tags or fetches anything when a builder package that writes the image is
not the version `build/builder.lock` holds (`lock_check: refused: …`, then each package that differs): Alpine serves
only a package's newest version, so a locked one goes once Alpine ships a newer one. The lock is upstream's (`sh
build/bump-lock.sh`, design §2.3); a fork or an adopter does not edit it. Build with `TOWEROS_BUILDER_DRIFT=warn` until
your copy merges upstream's new lock: the manifest's `# builder` line records the drift (`drift=`), and the build's
bytes are not the locked builder's, so two such builds of one commit may differ. A drift of any other builder package
only warns.

## Not enough memory for a build

`tower-config edit`, `boot` and `switch` and tower-update build in RAM, and refuse before they start when a build could
take memory from a running VM. A build takes about 560 MiB. It needs 1 GiB: what Linux counts as available
(`MemAvailable` in `/proc/meminfo`) plus what the ZFS cache can give back, since the cache fills the RAM that the guests
leave. The refusal says both numbers; stop a VM, and try again.

128 MiB of it must be available before the cache gives any back, which it does only once memory is short. On a small
host whose cache is full that can be missing. The refusal then says `… KiB needed before the ZFS cache gives back any of
its … KiB`, with a command that lowers the cache: type it as it is printed and try again. Its second half, `zpool sync
nvme`, is needed: ZFS takes a new `zfs_arc_max` at once, but shrinks the cache only when a pool is next used. The number
holds until the next boot; `arc-max` in `[zfs]` of `system.conf` keeps the cache lower for good.

## tower-config in full

- `tower-config edit [FILE]` edits `site/FILE`, `system.conf` by default, the way visudo does: you edit a copy in `/run`
  with `$EDITOR` (vi), and then the site with your change is built on the running base, with the checks a build runs on
  a site. A few of those checks are the build box's alone (the start of `sites/README.md` lists them): so an executable
  file needs a `perms` line, which the stick's FAT cannot show. A site that does not build is refused with the build's
  lines and nothing is written; your copy is kept, and the refusal names its path. FILE may be any path inside `site/`,
  a new one included, such as `perms` or `rootfs/etc/motd`, named plainly: a `.` part or a `//` is refused (one leading
  `./` is fine). `edit` writes `site/` only: the running system does not change.
- `tower-config boot` builds `site/` on the running base into a new generation and writes it to the stick as the next
  boot's trial; it prints `next boot: <id> (trial)`. `--dry-run` builds and checks, and writes nothing. Running `boot`
  again before the reboot replaces that trial when it is on the same base. Any other pending trial refuses, and so do
  a running generation that bless has not kept yet and a pending switch. tower-update of a newer base before the
  reboot supersedes that trial, never booted, and says so (`gen: superseding the untried trial <entry> (base <base>)`);
  any other pending trial refuses it, before its build. When the trial fails and the stick falls back, `site/` still
  holds the change: `status` says `site: changed since <id>`, and the next `boot` or tower-update builds it again
  (each says so, `note: site/ differs from what <id> was built from`, the id of what runs live). Edit it back, or fix
  it, first.

  `boot`, `boot --dry-run` and tower-update refuse, before any build, while no nvme pool is imported or it lacks the
  state datasets (`nvme/sys/log`, the last one `tower-init` makes of the base's): bless wants them mounted, so ten
  minutes after the reboot it would fail the trial and take the machine back to the settings before. The refusal says
  the order, which ends in a blessed boot:
  - on a new machine, `tower-init`, then the refused command again, then the reboot. None of it needs the network: do
    it on the console when the change is what repairs the network;
  - on a machine set up before, whose pool is not imported, `zpool import -N nvme` in place of `tower-init`, which
    never makes a pool again. Should the import fail, its line says why, and that comes first;
  - with a pool `nvme` that lacks the datasets (one made by hand, or a `tower-init` cut short), the missing ones made by
    hand, as the line says. A `tower-init` cut short made no `hdd` pool yet: while nothing is on `nvme`, `zpool destroy
    nvme`, wipe its disks and run it again instead.

  When `tower-init` does not see the disks because the site's `[passthrough] ids` match them too (they are on `vfio-pci`
  from the start of the boot), neither the pool nor a trial can come first. Correct `ids` in `sites/<name>/` on the
  build box, with any edit you made on the machine, build, and make a new stick from the same seed (README section 4).
  Nothing is lost, as there is no pool yet; on a machine set up before, the new stick imports the pool as it is.

  A pool that is imported but does not answer (suspended after its disks failed, say) refuses nothing: the reboot may
  import it whole again.
- `tower-config switch [--dry-run] [--force] [--confirm-within DURATION]` builds `site/` as `boot` does, applies the
  change to the running machine at once, and keeps it only once you confirm it (below). `--dry-run` builds, checks and
  prints what the switch would do, and writes nothing.
- `tower-config confirm` keeps a pending switch from another session, as an Enter at the switch's prompt does. It keeps
  the switch whose id it read, never a newer one (`the pending switch is <id>, not <id>`). It refuses:
  - when no switch is pending;
  - when the switch failed to apply (no confirm keeps it: the timer reboots);
  - when it is still applying or was cut short (`it cannot be kept yet`; `tower-config status` shows where it stands);
  - while another session holds the switch (`another session holds the switch (a confirm, or the timer's reboot)`);
  - once the timer has begun the reboot (`too late: the host is rebooting into <id>`).

  Its lines promise a reboot only while the timer runs; without one they say `no timer: reboot to end it`.
- `tower-config status` lists the generations, newest first: the id, its base, `blessed`, `trial` or `bad`, and
  `running` on the one that booted. A name with tries of a trial bless marked failed shows as `trial`: the next install
  prunes it (see "A failed trial with a twin"). A pending switch comes first:
  - `<id> base <base> pending switch, live: confirm by <time>, or the host reboots into <id>`;
  - one that no confirm can keep says `failed switch, live` or `unfinished switch, live`, and when the host reboots;
  - once the timer has begun its reboot, the line ends `switch, live: the host is rebooting into <id>`, whatever the
    switch's state;
  - if the switch's timer no longer runs (it was killed, say, or its reboot did not happen), no reboot comes and the
    line ends `no timer: reboot to end it (confirm still keeps an applied one)`, with the timer's reason when it left
    one (`no timer (<why>): …`).

  After a kept switch its generation shows `trial live`: it runs, and boots at the next reboot. The last line is
  `site: as live`, or `site: changed since <id>` when `site/` holds a change that does not run yet (`site: cannot
  compare with the live source (/etc/toweros/site/)` when the running system holds no site source).
- `tower-config diff [A [B]]` compares the site sources of A and B, by default what runs live (a kept or pending
  switch's generation included) and `site/`: a bare `diff` shows what `status` calls changed. When both are
  generations it also lists their layer manifests' path records (type, mode, owner, hash and path) that differ, `- `
  for A's only and `+ ` for B's only, so a changed file shows as a `-`/`+` pair; `site/` is not built yet, so against it
  only the sources are compared.

A generation's id has a build's form, `toweros-YYYYMMDD.N`, and the machine picks it so that it sorts above every
entry; `status` says which base each generation runs.

## A live switch

`tower-config switch` builds `site/` on the running base and compares the new generation with what runs. It writes
the new and changed files into the running system, then does what they need:

- it sets a new host name;
- it applies every sysctl file again, in the boot's order, when one changes;
- it makes and mounts a new module's state dataset;
- it starts a new service. samba and nfs start only once the hdd pool is imported and mounted: otherwise the line says
  `<service> starts with the hdd pool` while the boot has yet to import it, or `<service> is not started (hdd is not
  imported and mounted): rc-service <service> start once hdd is imported and mounted`;
- it reloads sshd when its configuration changes;
- it reloads or restarts a module's service when a file its `restart-on` names changes, and restarts it, never a mere
  reload, when its init script or `conf.d` files change, whatever laid them (`sites/README.md`). A service that such a
  restart stopped on its way (one that needs the restarted one) is started again.

A module's downloaded program comes with the base: a new one takes a new base, tower-update and a reboot. A changed
file that no action names is read at its service's next start: sshd's `conf.d` file and init script among them, since
sshd is only ever reloaded, and a reload keeps the command line it started with.

Before it writes anything into the running system it says what it applies, and what comes unless you keep it
(`applying <id> → <id>: <summary>; unless kept, the host reboots into <id> 2 min after the prompt that follows (its
timer stands at <time> for now)`): the time there gives the apply room, and the prompt names the one that counts.
After the build's lines and one line per action, it prints what it did and asks you to keep it. Enabling samba and
adding a key to root, say:

```
toweros-20261212.3 → toweros-20261212.4: module samba, 13 paths, dataset nvme/sys/samba, samba start, sshd reload
press Enter within 2 min to keep it; otherwise the host reboots into toweros-20261212.3
```

The summary names the modules the change enables, the number of paths written, the actions in order, and each file of
`site/rootfs/` it wrote (`file /etc/motd`): such a file restarts nothing.

### Keeping it, or not

- **Enter keeps it** (`kept: next boot: <id> (trial)`), this switch alone, never a newer one another session made,
  even of the same id: the generation is written to the stick as the next boot's trial, as `boot` writes one, and runs
  until then. bless judges it at that boot, as any trial, and the stick falls back to the generation before if it
  fails. Until that boot, a later `switch` or `boot` on the same base replaces the trial. A switch needs no nvme pool,
  but its trial does: without one, the switch or the `confirm` that keeps it says so before its last line (`note: do
  not reboot yet: the nvme pool is not imported, …`), with the order to follow, `tower-config boot` included, which
  makes the state datasets the switch could not.
- **Anything else leaves it pending:** any other input (a `y`, say, which prints
  `only an empty line (Enter) keeps it`), no Enter in time, the end of input, a Ctrl-C or a Ctrl-\, or a session that
  drops. Where it can still print, the switch ends with
  `pending: tower-config confirm keeps it until <time>; otherwise the host reboots into <id>`, exit code 3, and
  `tower-config confirm`, from any session, keeps it until that time. It may end otherwise:
  - `kept (by another session): next boot: <id> (trial)` if another session kept it meanwhile;
  - `no switch is pending: another session kept or ended it; tower-config status` if another session kept it and
    replaced it, or ended it (or `the pending switch is <id>: …` when a newer one pends);
  - `not kept: the host is rebooting into <id>`, exit code 1, once the timer has begun its reboot (with no prompt when
    the reboot began before it, and after the confirm's `too late: the host is rebooting into <id>` when it follows an
    Enter).

  The other lines here exit 0, as does a kept switch: a script tells kept (0) from pending (3).
- **Not kept in time,** a timer reboots the machine (its guests have 3 minutes to shut down, then their power is cut:
  README section 6) into what the stick boots next (a menu pin first: bless's pin of the fallback, say), the id the
  prompt names, after a line on the console (`toweros-config: switch <id> not confirmed by <time>: rebooting into
  <id>`). A shutdown that hangs is reset by the watchdog; should the shutdown never start, the timer forces the reboot 7
  minutes later, and at once when the reboot command fails. Nothing of the switch reached the stick, so the machine
  comes back without it; only a state dataset the switch made stays on the pool, empty or with what its service wrote,
  as does one made for a `boot` trial that falls back.

### The timer

The timer runs apart from your session: a change that cuts your connection undoes itself. It allows 2 minutes from the
prompt; `--confirm-within` sets another time, `<n>s` or `<n>m`, from 10 s to 60 min. Until the prompt, while the change
is applied, it allows 5 minutes more, counted again before each action, so that a slow restart is not cut short.
Should the timer's last re-arm fail, the prompt names the time the timer keeps instead
(`press Enter by <time> to keep it; …`) and waits until then. It counts the time since boot, not the clock, so setting
the clock does not move it.

### While a switch is pending

`boot`, tower-update and a second `switch` refuse, before they build: confirm it, or let the timer reboot (or reboot
sooner). `edit` still works: it writes `site/` only.

### When a switch fails

The change cannot be kept, and the timer reboots into the id it named within 30 seconds, at the time the line names
(you may reboot sooner), when the switch fails to:

- apply the change;
- make a module's state dataset (the starts after it are then skipped);
- reload sshd with the change. sshd's init script tests the configuration first, and the running sshd keeps the old
  one; the switch also fails when sshd no longer runs 2 s after the reload, as when it cannot listen where the new
  configuration says. With sshd stopped, the switch runs the test, `sshd -t`, itself, as the init script would, with
  its `conf.d` settings, and fails when sshd's start would have to make a host key those settings ask for
  (`key_types_to_generate`, `rsa_bit_size` or `ecdsa_bit_size`): the next boot's sshd would refuse the new one.

Another action that fails is said and does not stop the switch. A failure before the first live write ends with
`nothing written, and no reboot comes`, unless the switch's state dir in `/run` cannot be removed then, which the line
says.

### What a switch refuses

A switch refuses, with nothing written and each reason on a line:

- **The state of the machine:** a running generation that bless has not kept yet; a pending trial (a failed trial's
  marked names are none: see "A failed trial with a twin"), but a kept switch's own, which the next confirm replaces
  (`a trial is pending: <entry>: reboot into it first`: a `boot` trial may hold the very change, which the switch's
  reboot would then boot); a pending switch; another writer of the stick; a twin on the stick (below); or no entry that
  the stick would boot next. `tower-config boot` is a way out only of a trial that never booted, and the refusal then
  offers it, with `--base <id>` for a trial on another base; while a trial runs, wait for bless.
- **The site:** `site/` that holds what runs (`nothing to switch`), or that does not build.
- **A change that only a boot applies,** for which the refusal offers `tower-config boot`:
  - a removed file (a disabled module, say, or a file set back to the base's own bytes, which the layer then no longer
    carries), a stopped service, a dropped state dataset, a file that changes type;
  - the kernel command line, and a sysctl file that stops setting a key (the running kernel would keep it);
  - the files only a boot reads: the network's (`/etc/network/`: the address, the bridge), udev's (its rules: the
    NICs' names; `udev.conf`, `hwdb.bin`), every `modprobe.d` (the passthrough ids, the blacklist, the zfs options),
    `/lib/firmware/` (a driver reads it when it probes), `/etc/modules` and `modules-load.d` (the modules loaded at
    boot), the time zone (`/etc/localtime`, `/etc/timezone`), `/etc/fstab`, `/etc/inittab`,
    `/etc/toweros/host.conf`, the boot's own services' init scripts, `conf.d` files and the programs they run,
    `/etc/rc.conf` and `/etc/rc.conf.d/` (their cgroup settings are read at boot), `/etc/zfs/vdev_id.conf` (udev reads
    it as a disk appears), the init scripts and `conf.d` files of the services in the next item, and `/etc/libvirt/`,
    which they read only when they start. A service's files count under any `NAME.<suffix>` too: OpenRC reads
    `conf.d/NAME.<runlevel>` instead of `conf.d/NAME`.
- **A restart of a service that is never restarted live,** which also takes `tower-config boot`: libvirtd,
  libvirt-guests (its stop shuts down every VM), virtlogd, the boot's own services, networking and the early system
  services, the mounts among them (networking needs `localmount`: restarting it would take the network down). sshd is
  reloaded, never restarted, so the session you switch from stays.
- **A write the running system cannot take,** even with `--force` (`cannot write /P: …`): a parent that is a link, no
  directory, missing, or another mount (a pool, the stick), or a directory where a file goes, or the reverse; and a
  running system it cannot check (its mounts cannot be read).
- **A file edited by hand on the machine:** a file the change writes whose content, mode or owner is not what the
  running generation laid there. The refusal names each. `--force` overwrites them and names each; or make `site/`
  hold your edit. A file it cannot check is refused even with `--force`.

Root's password is not part of the comparison: toweros-early sets root's hash in `/etc/shadow` from the seed at every
boot, and a switch that writes `/etc/shadow` (a samba `account`, say) keeps root's live hash. Files on a state dataset
(`/var/lib/samba`, say) are the dataset's: a switch neither compares nor writes them.

## Twins on the stick

A power cut in the middle of a rename on the stick can leave a twin: two names on one file's data. Removing either
would damage the other, so nothing on the machine removes one. tower-update (before it builds), `tower-config boot`,
`switch` and `confirm` refuse while the stick holds one, or two names they cannot read to compare. Each twin gets a
line that says how to repair it on another computer: run `fsck.vfat -n` and then `-r` on the pulled stick, then remove
the leftover name by hand. `tower-stick-check` reports twins too.

A trial whose bless finds two of its entry files with the same bytes, or two it cannot read to compare, stays up,
unblessed, rather than reboot (a `.conf.tmp` twin alone does not stop its bless).

### A failed trial with a twin

A trial that fails its checks with such a twin cannot be marked bad. bless instead makes the newest other blessed
generation sd-boot's default (`LoaderEntryDefault`) and marks the trial's id (`TowerOSFailedTrial`), so the machine
boots that one until the stick is repaired, and the twin lines say to empty a name of the trial without a counter,
never to keep it.

Once the stick is repaired, its names left with tries count as no pending trial, so an install or a switch goes ahead,
and the next install prunes the trial and clears both. Should the trial, picked in sd-boot's menu, pass meanwhile,
bless clears the mark and that pin itself.

An install that would keep the marked id (booted by its name without a counter, picked in sd-boot's menu, say)
refuses: boot another entry from sd-boot's menu and install again; or, to keep that id, clear the mark by hand:

```sh
chattr -i /sys/firmware/efi/efivars/TowerOSFailedTrial-8c3a1f2e-5b7d-4e19-9a6c-0d2f4b6e8a1c
rm /sys/firmware/efi/efivars/TowerOSFailedTrial-8c3a1f2e-5b7d-4e19-9a6c-0d2f4b6e8a1c
```

## A stick the kernel set read-only

A power cut in the middle of a write can leave a name on the stick whose data the stick counts as free space. The next
write that meets it makes Linux set the stick read-only, so an install or an edit fails, and its line says `the kernel
has set the stick read-only: run this again, …`. Nothing the machine boots from is touched.

1. Copy an edit you want to keep from the path the line names: it is in RAM.
2. Run the same command again, up to three times: each run clears some of what the cut left. That is enough after a cut
   install.
3. If it still fails, run `fsck.vfat -a` on the pulled stick's partition on another computer, and again, until
   `fsck.vfat -n` finds nothing. Put the stick back and repeat the install or the edit.

After an install that a power cut ended, `tower-config edit` refuses (`toweros/<id>.tmp is a cut install's leftover,
…`), because its write could land on that free space. Run the install again, or `tower-config boot`; either clears it.

`tower-stick-check` finds most such names before an install does (`unread`). When the stick holds a twin too, repair
that first, as above: `fsck.vfat -a` picks for itself which of the two names it empties.

Such a cut in an `edit` of an older version can leave `site/FILE` damaged, or empty once `fsck.vfat -a` has run, with
its new text whole in `FILE.tower-config.tmp`. Then `edit`, `boot`, `switch` and `tower-update` refuse, naming both:
copy the `.tmp` onto `FILE` if its text is whole, then remove the `.tmp`. If `FILE` is meant to be empty, just remove
the `.tmp`, which the machine itself can do (README section 7, "Removing a file from site/").

## Editing site/ on another computer

macOS's `._*` and `.DS_Store` files are ignored, and so is a `FILE.tower-config.tmp` that an `edit` cut by a power
loss leaves. The next `edit` removes it, unless it holds FILE's very bytes, a twin: it then stays, said, and an `edit`
of FILE refuses until `fsck.vfat` repairs the pulled stick. It stays too, and `edit` refuses, when FILE is empty or
cannot be read (above).

## Recovering a host

### A dead stick

A stick can also die while the host runs. If an update passed its trial but bless could not write the stick, the kernel
log says `… not blessed: ` and why, such as `the stick refuses writes`. The host is healthy and stays up, but the next
reboot may not come back: replace the stick first. tower-health shows it as `boot_trial …` still `pending` 15 minutes
after the boot, or `?` with the stick gone. When it says `boot_trial none` or `done`, look at `boot_entries`: the id in
`boot_selected` has no plain `<id>.conf`.

The pools hold the VMs and the state, and a new stick finds them as they are. The settings come back as they were in
your last copy of `site/` (README section 7, "Keeping a copy"). On the build box, in your copy of the repository:

1. **Copy the settings, if the host still runs.** It holds the ones it runs with in RAM, so do this before any reboot:

   ```sh
   ssh root@<host> tar -C /etc/toweros/site -c . | tar -x -C sites/<name>
   git add sites/<name> && git commit
   ```

2. **Build:** `sh build.sh --site <name>`. A new stick gets the settings its build was made from, so a commit alone does
   not reach it. If `out/` still has a build of these very settings that the host has run, use that id instead.
3. **Make the stick with the same seed.** The host then keeps its ssh keys and its console password:

   ```sh
   sh build/provision.sh --seed ~/toweros-seed -o stick.img <id>
   sudo dd if=stick.img of=/dev/sdX bs=4M conv=fsync && rm stick.img  # /dev/sdX: your new stick
   ```

4. **Shut the host down, change the stick and start it.** The first boot is no trial: nothing falls back if it fails.
   For a second entry in the boot menu, name an older build's id after `<id>` in step 3.

If the stick is lost, not dead, whoever finds it has the host's keys: make a new seed as well (README section 4).

### Restoring a VM's disk

The `vm-backup` module (`sites/README.md`) keeps up to 30 nights of each disk on `hdd`, as snapshots of its replica.
List them, oldest first:

```sh
zfs list -t snapshot -s createtxg -o name hdd/backups/vms/guest-a/disk0
```

Shut the VM down (`virsh shutdown guest-a`) and wait until `virsh domstate guest-a` says `shut off`. Then follow the
part below for its kind of disk. `nvme` needs room for the old disk and the restored one.

#### A zvol

Here `nvme/vms/guest-a/disk0`, as the README makes it.

1. Set the old disk aside and copy the night back. If the old disk is gone, run `zfs create -p nvme/vms/guest-a` in
   place of the rename, and skip what names `disk0-old` below:

   ```sh
   zfs rename nvme/vms/guest-a/disk0 nvme/vms/guest-a/disk0-old
   zfs send -w hdd/backups/vms/guest-a/disk0@bk-<stamp> | zfs recv nvme/vms/guest-a/disk0
   ```

   Both refuse a name that is taken, so neither harms a disk. If `disk0-old` is there from an earlier restore, `disk0`
   is still today's disk: rename the earlier one first. To try another night later, rename the restored disk to a third
   name and run the second command alone.

2. An encrypted disk comes back locked, under the key the old one had, and has no device until you load that key. It
   asks for the key even if the old one read it from a file, so name the file again:

   ```sh
   zfs set keylocation=file:///<path> nvme/vms/guest-a/disk0    # only if the key is in a file
   zfs load-key nvme/vms/guest-a/disk0
   ```

3. The old disk's other settings, such as `compression`, are not in the replica. List both disks' and `zfs set` what the
   new one lacks, all but `refreservation` (step 5):

   ```sh
   zfs get -s local all nvme/vms/guest-a/disk0-old nvme/vms/guest-a/disk0
   ```

4. Start the VM, and check that it runs and holds what you expect.
5. Only then remove the old disk. See first what would go, which must be `disk0-old` and its snapshots, nothing else:

   ```sh
   zfs destroy -rnv nvme/vms/guest-a/disk0-old
   ```

   Then destroy it, and reserve the new disk's whole size, as a new disk has it:

   ```sh
   zfs destroy -r nvme/vms/guest-a/disk0-old
   zfs set refreservation=auto nvme/vms/guest-a/disk0
   ```

If you took an older night than the newest, the next replica fails: see [After a rollback](#after-a-rollback).

#### An image file

Here `disk.img` in the dataset `nvme/vms/guest-b`. Copy the file alone out of the replica, and never rename or destroy
the dataset to restore it: **the datasets under `nvme/vms/guest-b` would go with it, and its replica does not hold
them.**

Look first that `zfs list -r -t filesystem -o name,mounted hdd/backups/vms/guest-b` says `no` to all. If `guest-b`
itself says `yes`, do step 3 first. If a dataset under `guest-b` says `yes`, an older base left it mounted, and step 3
would then fail until a reboot: run `zfs set canmount=off` on it, once.

1. Mount the replica:

   ```sh
   zfs load-key hdd/backups/vms/guest-b     # only if encrypted; with -L file:///<path> if the key is in a file
   zfs mount hdd/backups/vms/guest-b
   ```

2. Set the old file aside and copy the night's:

   ```sh
   cd /mnt/nvme/vms/guest-b
   mv --update=none-fail disk.img disk.img.old &&
   cp -a /mnt/hdd/backups/vms/guest-b/.zfs/snapshot/bk-<stamp>/disk.img /mnt/nvme/vms/guest-b/
   ```

   If `mv` refuses because `disk.img.old` is there from an earlier restore, `disk.img` is still today's disk: look at
   both, rename the earlier one, and run this again. **To copy again after this step,** the same night or another, or if
   there is no `disk.img` at all, run only the `cp`, with the VM shut off and the replica mounted.

3. Put the replica away:

   ```sh
   zfs unmount hdd/backups/vms/guest-b
   zfs unload-key hdd/backups/vms/guest-b   # only if encrypted
   ```

4. Start the VM and check it. Only then `rm /mnt/nvme/vms/guest-b/disk.img.old`.

**If the dataset itself is gone,** copy it back whole instead. Do not create it first: the copy is refused if it exists.

```sh
zfs send -w hdd/backups/vms/guest-b@bk-<stamp> | zfs recv nvme/vms/guest-b
```

If it is encrypted, load its key as in step 2 for a zvol, then `zfs mount nvme/vms/guest-b`. Set its other settings
again, and restore or make again each dataset that was under it. After an older night than the newest, see below.

### After a rollback

`zfs rollback` to a disk's newest `bk-` snapshot does no harm to its replica. Further back it needs `-r`, which destroys
the newer snapshots on the disk but not on the replica. From then on the replica takes nothing: every night fails with
`recv rc 1` in `/var/log/toweros/vm-backup`, and `/var/log/messages` says why. If the disk has no `bk-` snapshot left,
the first log gets no line at all, only the second a refusal. A disk restored from an older night fails the same way.

Set the replica aside, and the next night makes a whole new one:

```sh
zfs rename hdd/backups/vms/guest-a/disk0 hdd/backups/vms/guest-a/disk0-old
```

Once the new one is there, see what would go with the old one. An image file's replica may have another disk's under it,
nights and all:

```sh
zfs destroy -rnv hdd/backups/vms/guest-a/disk0-old
```

If you can lose all that, `zfs destroy -r hdd/backups/vms/guest-a/disk0-old`.

If `hdd` has no room for both, or other replicas are under this one, roll the replica back instead, to the newest `bk-`
snapshot the disk still has (with none left, only the rename works: see [the next
part](#a-replica-with-others-under-it)). The replica's later nights are then lost:

```sh
zfs list -t snapshot -s createtxg -o name nvme/vms/guest-a/disk0
zfs rollback -r hdd/backups/vms/guest-a/disk0@bk-<stamp>
```

### A replica with others under it

The replica of an image file's dataset, here `hdd/backups/vms/guest-b`, can have other disks' replicas under it. A
`zfs rename` takes them along, so to set it aside takes the steps below. `/var/log/messages` asks for them after a
rollback, and also when that replica was refused from its first night on (`exists with no bk- snapshot in common`): a
replica under it ran first and made the dataset, empty, and it takes no stream since. The replicas under it are good,
and keep their nights.

1. List what is under it:

   ```sh
   zfs list -r -d 1 -t filesystem,volume -o name hdd/backups/vms/guest-b
   ```

2. Set it aside, make the new one by hand, before the next night, and move each dataset of the list back under it:

   ```sh
   zfs rename hdd/backups/vms/guest-b hdd/backups/vms/guest-b-old
   tower-vm-backup nvme/vms/guest-b hdd/backups/vms/guest-b
   zfs rename hdd/backups/vms/guest-b-old/data hdd/backups/vms/guest-b/data    # each of them
   ```

   If `tower-vm-backup` fails, for want of room for example, take the first rename back:
   `zfs rename hdd/backups/vms/guest-b-old hdd/backups/vms/guest-b`.

3. See what would go with the old one, which must be itself and its own snapshots, nothing else. If it was refused from
   its first night on, `ls -A /mnt/hdd/backups/vms/guest-b-old` must show no file of yours either:

   ```sh
   zfs destroy -rnv hdd/backups/vms/guest-b-old
   ```

   If you can lose all that, `zfs destroy -r hdd/backups/vms/guest-b-old`.

### A lost nvme pool

1. **Make sure that it is lost:** more of its disks are dead for good than its layout can spare. Nothing else is a
   reason to make it again. If `zpool status nvme` says `DEGRADED`, your data is there: replace the failed disk (`zpool
   replace`) and stop here. If it says `no such pool`, see what `zpool import -d /dev/disk/by-id` says of `nvme`:
   - `ONLINE` or `DEGRADED`: import it (`zpool import -N nvme`, then reboot) and stop here.
   - Its `status` names features this system does not support: the pool is whole, even if it says `UNAVAIL`. A `zpool
     upgrade` under a newer base does this. Boot that base (the boot menu, or a new stick), and wipe nothing.
   - `UNAVAIL`, and disks of it are `UNAVAIL` too, or `nvme` is not listed: the machine does not see those disks. A
     loose cable looks the same as a dead disk. Try each one in another slot or machine before you call it dead.
   - Anything else, `UNAVAIL` with every disk `ONLINE` too: follow its `status` and `see` lines, and wipe nothing.
2. Only with those disks dead for good, shut down, replace them and boot. The `hdd` pool imports by itself, and
   `tower-init` with `--nvme` alone leaves it as it is. It refuses while it sees the old `nvme` on a disk that is left.
   List the pools again:

   ```sh
   zpool import -d /dev/disk/by-id
   ```

   If `nvme` is listed, it must still show the dead disks as `UNAVAIL`. Those it shows `ONLINE` are the ones left: wipe
   each by its id. **This ends any hope of getting the old pool back:**

   ```sh
   wipefs -a /dev/disk/by-id/<disk>
   ```

   Then, or at once if `nvme` is not listed, make the new pool:

   ```sh
   tower-init --yes --nvme '<vdev spec>'    # README section 5
   ```

3. `reboot`: the boot mounts the new state datasets.
4. If you replicated the definitions and the state (`sites/README.md`, "vm-backup"), put them back before any VM runs:
   later, this would put the old state over the new.

   ```sh
   zfs mount hdd/backups/sys/qemu && zfs mount hdd/backups/sys/libvirt
   cp -a /mnt/hdd/backups/sys/libvirt/qemu/nvram/. /var/lib/libvirt/qemu/nvram/
   cp -a /mnt/hdd/backups/sys/libvirt/swtpm/. /var/lib/libvirt/swtpm/
   virsh define /mnt/hdd/backups/sys/qemu/guest-a.xml       # each VM; then virsh autostart, if it had it
   zfs unmount hdd/backups/sys/qemu && zfs unmount hdd/backups/sys/libvirt
   ```

   Then `zfs rename` these two replicas aside, as after a rollback: the new pool shares no snapshot with them.
   If you did not, define each VM again (README section 5).
5. Restore each disk, as above for one that is gone. If a VM's definition names an installer ISO that was on `nvme`, as
   the README's does, the VM does not start without it: make the dataset again (`zfs create nvme/iso`) and copy the ISO
   there, or take its drive out (`virsh detach-disk guest-a sda --config`).
