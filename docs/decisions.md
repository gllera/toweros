# towerOS — decisions

The base's decisions, from R173 on: each records a choice an adopter would notice, why it was made, and what it costs
if it is wrong. A new decision takes the next number and goes at the end; a superseded one stays, with a
*(Superseded …)* note at its head. An implementation choice goes in its commit's body instead.

R1 to R172 are the maintainer's record from before the public base, kept private. Code comments, the facts files and
`docs/tower-health-report.md` still cite them, and a citation of one of them is a pointer for the maintainer, never a
contract of its own; `docs/design.md` holds the current contracts they led to, and it and the guides write the reason
instead of the number.

## R173: a public base, and each site a private fork that only adds its own paths

*(Superseded in part by R174: item 4's layers built on the host. Superseded in part by R175: item 3's build modes,
item 5's `update-gate`, and item 6's install, which reads no gate: the template no longer sets one to `none`.
Superseded in part by R177: item 4's live switch.)*

2026-12-06. towerOS is published as a base that anyone adopts by describing only their own machine.

1. **Upstream holds the product only:** the base (`config/`, `rootfs/`), the upstream modules, the build, the tests,
   the dev CLI (`tools/tw`) and a template site, `sites/example/`, that builds and boots unedited. Its history starts
   at one root commit, P0. Its text names no machine, address, key or person; examples use RFC 5737 addresses,
   locally administered `02:` MACs and made-up names.
2. **A site is a private fork** that adds `sites/<name>/` and whatever else is its own, and never edits an upstream
   file. Taking an update is then a merge that never conflicts. GitHub's fork button is not the way: a fork of a
   public repository is public, and a site holds its owner's addresses and keys (`README.md`, section 1).
3. **Every place a fork needs has an extension point,** so no fork edits an upstream file to be a site:
   - the build's default site is `example`; a fork names its own with `--site`, `TOWEROS_SITE` or `DEFAULT_SITE`;
   - `tools/towerdev/local.py`, an optional module upstream never ships (`extension.py` loads it), adds a fork's
     `tw` commands, test environments, stage-inputs rows, default site and build modes;
   - `tests/unit-envs` holds the public suites' environments, and a fork adds its own in a file of its own.
4. **The build's site layer stays the architecture:** a site is `system.conf` plus optional modules, files and
   checks, baked into the image when it is built. Download-and-boot images, layers built on the host, a live switch
   and signed releases are not part of this base.
5. **The base holds no site's values.** bless reads its host facts only from the image's `/etc/toweros/host.conf`,
   which the layer always writes; without it, bless's L3, L4, L6, L7 and S1 fail with `no host.conf`. `[host]
   update-gate` is required (`smoke` or `none`), with no default either way. The template has no key in `[user root]`:
   root then logs in on the console only, and the build prints one NOTE line saying so.
6. **The boot test** (`tools/tw boot-test`) builds the template twice, provisions a stick, boots it in QEMU/KVM,
   runs `tower-init`, reboots, installs the second id with `tower-update` and waits for bless. It runs by hand, not
   in `tw test`, and a change to the image needs a pass before it reaches upstream's `main`.
7. **The decisions:** this file continues the R sequence for base decisions. A fork records its own decisions in its
   own files, under a prefix of its own, so the numbers never collide.

Cost: a fork carries its own merges and its own leak guard; the citations R1 to R172 cannot be read publicly; a site
that edits `sites/example/` in place instead of copying it conflicts when upstream changes the template.

## R174: a host changes its own settings, as generations on the stick

*(Superseded in part by R175: item 2's options rule carries the words of the retired rig mode, inert, and refuses
`root=`, `softdog.*` and `console=`. Superseded in part by R177: item 9's change without a reboot. Superseded in part
by R192: item 6's one exception, now two: tower-update supersedes an untried trial on an older base.)*

2026-12-08. A host's settings change on the host, with no build box and no network, and each change boots as a trial
that bless keeps or the stick drops, as a new version does.

1. **Generations.** The stick holds the host's site source in `site/`, laid out as `sites/<name>/`; from the first
   stick on it is the one copy that counts, and the repository's `sites/<name>/` is where that stick started. A
   generation is a base (`toweros/<base>/`, the seven files) and a layer of settings built on it from `site/`
   (`gen/<id>/`: `layer.cpio.zst`, `layer.manifest`, `base`, `SHA256SUMS`). It has its own entry, boot counting,
   bless and fallback, so a fallback restores code and settings together. Its id is in the versions' grammar,
   `toweros-YYYYMMDD.N`, and the host mints it to sort above every entry, so every reader of entry names works
   unchanged; the running system's `TOWEROS_ID` is the generation's, with `TOWEROS_BASE` beside it. `tower-config
   edit|boot|status|diff` changes the settings (README, section 7), `tower-update` builds `site/` onto a new base, and
   one writer, `gen_install`, writes every generation. A build's own layer is generation 1, with the build's id.
2. **The host builds the build box's layer.** It runs the base's own layer-build, with the base's `TOWEROS_EPOCH` and
   the checks a build runs on a site: the layer checks, which hold the base's policy too (what `build/check.sh`'s
   classes 3 to 15 judge and a site can change, one copy each in `layer-checks.sh`), the options' rule (`lib.sh`'s
   `opt_refused`: no rig word, `root=` or `softdog.*`, for every writer of an entry), every module's and the site's
   `checks.sh`, the files the build parses with LF line endings, and the size warnings. Two stay the build box's: the
   bootstrap modules against the modloop, which a host build has not (a layer may not change `/lib/modules/`, so no
   site changes them), and a site file's exec bit (item 8). The same base, site and generation id give the same bytes,
   on a build box or on a host; the id counts because the layer carries its generation's manifest. The host runs the
   new base's layer-build with its running base's tools (`sh`, `cpio`, `zstd`, `touch`): the bytes are the build box's
   while both bases ship the same tools, and a base whose layer-build needs a newer tool is reached through an
   intermediate base, or a new stick. The base is unpacked into RAM for
   each build and removed after it, and a build needs 1 GiB of `MemAvailable`: a copy kept per base would need a
   dataset on every pool, pruning and an integrity check, to save seconds a build. `tw boot-test` holds a layer
   built on its booted host to the build's, byte for byte, and boots a generation that `tower-config` made.
3. **Packages come with the base.** The base carries every module's packages and `[fetch]` files, upstream's and the
   site's own, enabled or not. A layer holds settings only: it never runs apk and never fetches, so a host builds one
   offline. A module whose package the base lacks is refused (`layer: module NAME needs PACKAGE: build a base with
   them`), and a new package means a new base.
4. **A new stick for the new layout.** A stick made before this release has no `site/`, and nothing converts it.
   This release's `tower-update` and `tower-config` refuse such a stick with nothing written (`this stick predates
   generations: make a new stick (README §4)`); a host still running from one has an older `tower-update`, which would
   install a new base as a plain version with no layer, a trial that bless fails, so README §6 says not to run it
   there. A host moves by booting a new stick made from its seed: its pools import as they are, and the old stick
   stays its way back. Every tag ever built still provisions, an older one in the old layout.
5. **No compatibility promise across bases.** A new base validates the site with its own schema and modules. A site
   it does not build is refused with the build's lines and nothing written; `tower-config edit --base <id>` fixes the
   site against that base, and the update runs again.
6. **One pending trial.** While a trial is pending, or the running generation is not yet blessed, a writer of a
   generation refuses. The one exception is `tower-config boot` replacing an untried trial (`+3`, never booted) on
   the same base, so that two edits before a reboot need no clean-up.
7. **The size budget.** With every module's packages in the base, the RAM root no longer depends on the modules a
   site enables: 278.3 MB uncompressed and 76.7 MB compressed for the template (2026-12-08), against 219.8 MB and
   62.5 MB for `config/packages` alone. `build/check.sh` class 14 warns above 0.30 GiB uncompressed for the RAM root,
   the base and generation 1's layer (0.25 GiB before), above 85 MB compressed (75 MB before) and above 0.25 GB per
   version dir, as before. A generation's layer is about 13 KB with every module enabled, 7 KB for the template, and a
   layer above 5 MB is warned of. A host's layer build warns as class 14 does, of the RAM root and of the layer
   (`lib.sh`'s `layer_sizes`), against the running base's limits.
8. **Modes on the FAT.** The stick's FAT keeps no modes, so the layer lays every site file 0644 and every directory
   0755, owned by root, and a `perms` line, the site's or its module's, sets any other mode: a host builds the build
   box's bytes. A site file with an exec bit that no `perms` line keeps would silently stop being executable, so the
   build box's preflight, where the bit is still seen, refuses it, naming the file and the line to add; a host cannot
   see the bit and does not check it.
9. **Not in this release:** applying a change without a reboot, and packages on the host.

Cost: about 58 MB more RAM on a host that enables no module with packages; a new build for a package no module
carries; a host on an older stick needs a new stick; a site may need an edit when a new base changes its schema; an
entry's id is no longer always a build's tag (`tower-config status` and `tower-update` say which base a generation
uses); and the repository's `sites/<name>/` drifts from the host's until it is copied back (README, section 7).

## R175: no rehearsal hooks in the base: no update gate, rig mode, mirror mode or rig stage

*(Superseded in part by R194: the cost's "the base has no hook to hang it on": a base checks the host itself before it
installs, in its preflight. Superseded in part by R198: item 5's result store.)*

2026-12-08. The base drops the hooks that only a fork's rehearsal pipeline used: a smoke test that stamped builds, a
rig that booted them with shortened timers, and a mirror that carried them to a deploy box. The one fork that used
them retired that pipeline, and no adopter had them. They are removed, not deprecated: a key or a word kept and
ignored would be a second contract to retire later.

1. **No update gate.** `[host] update-gate` leaves the schema: a site, or a stick's `site/`, that still carries it is
   refused with `system.conf: [host] update-gate: unknown key`, nothing built (on a host, `tower-config edit --base
   <id>` removes the line: R174 item 5). `host.conf` has no `UPDATE_GATE`, and one left in a generation built before
   R175 is ignored. `tower-update` reads no smoke stamp and logs no `UNSTAMPED`: it installs any release build that
   passes its other checks, as it did for a site whose gate was `none`, and `--untested` is no option (a bad id).
   `--sums` stays: it pins the bytes tower-update checked, whoever vouched for them.
2. **No rig mode.** The cmdline word `toweros.rig` and the timer knobs `toweros.bless_at`, `toweros.backstop_s`,
   `toweros.wd_t` and `toweros.guests_maxwait` mean nothing: bless skips no check and keeps its production times, the
   backstop, the watchdog and libvirt-guests read their own values only, and `tower-update` carries no word of the
   running cmdline into an entry. lib.sh has no `tw_flag rig`, `tw_rig_val`, `tw_rig_knob` or `tw_cmdline_val`
   (`tw_flag shell` stays); `gen_install` takes no extra options, and `tower-stick-check` holds an entry's options to
   `entry_opts` exactly. `opt_refused` refuses `root=*`, `softdog.*` and `console=*`, each with `a word no entry
   carries: <WORD>`, and carries the old mode's words as any other word: on a production stick they are inert where
   they used to be refused. The timers do not move: bless at 540 s with a 600 s deadline, a streak of 6 and a 10 s
   poll; the backstop's 300 and 720 s; the watchdog's `-T 360`; libvirt-guests' 180 s. `build/check.sh` class 15
   asserts each, set once and never assigned again.
3. **No `--append`.** `build/mkstick.sh` and `build/provision.sh` add nothing to an entry's options: they are the
   build's (`entry_opts`), exactly, and an `--append` is a usage error. A harness that put a word on a stick's entries
   (a dry boot's `toweros.noimport`, the rig's words) passes it outside them: in the SMBIOS type 11
   `io.systemd.boot.kernel-cmdline-extra` string, as the boot test passes its console, or in sd-boot's editor.
4. **No mirror mode.** The build is local only: it leaves `out/<id>/`, pushes no tag and copies nothing to another
   box. `--no-mirror`, build.sh's exit codes 3 and 4 and the fork hooks `DEFAULT_BUILD_MODE`, `BUILD_ENV` and
   `preflight` are gone; `--local` is accepted by `build.sh` and `provision.sh` and changes nothing, so an old command
   line still works; a usage error of build.sh exits 2. A build writes no `NOT-MIRRORED` marker, and `provision.sh`
   takes this checkout's `out/` only. Every tag ever built still provisions: a build made before R175 may hold the
   marker in its version dir, which `provision.sh` and `mkstick.sh` skip, never refuse, and which a copy for
   `tower-update` leaves out (tower-update refuses any file but the seven).
5. **No rig stage.** `tw stage-inputs` keys the image and the unit suites only: no rig set, no boot path, no
   `BOOT_NOT` or `RIG_HARNESS`, and `rig` is refused as any unknown stage. The keys, the result store, `tw test
   --changed` and the dead-row lints are as they were. A fork's `local.py` that still defines `BOOT_NOT`,
   `RIG_HARNESS` or the mirror hooks is read by nothing: it changes no set, no build and no lint. The base keeps the
   test-environment hooks (`ENVS`, `UNIT_ENV_FILES`, `env_image`, `ENV_BASES`, `CHECK_NEG_ROOTS`) as generic fork
   extension points.
6. **tower-health** keeps its code: `cmdline_flags` still reports every `toweros.*` word it finds. Its golden
   `once-toweros-rig.report` and that row of `docs/tower-health-report.md` go, paired with a monitor's contract test
   outside this repo, which drops that golden's verdict.

What stays the same on a production stick: every timer, bless's checks, `--sums`, and every tag ever built
provisioning from its `out/<id>/`. What differs: `tower-update` has no gate, the old mode's words are no longer
refused in an entry's options or a site's `[kernel] cmdline`, no tool appends a word to an entry, and the build's
checks move as items 2 and 4 say: class 15 holds each timer set once, and class 11 refuses a `NOT-MIRRORED` marker in
a new build.

Cost: an adopter who wants a check before an install (a test boot, a stamp, a second pair of eyes) keeps it in its own
tooling, run before `tower-update`, since the base has no hook to hang it on; a harness that needs a word on the
kernel cmdline passes it outside the entries; a site or a stick's `site/` written before R175 needs its `update-gate`
line removed before the next build; and an id that only a retired mirror holds provisions with that build's own
`provision.sh`, from its tag.

## R176: the RAM root's warning counts what a site's own modules fetch, so it is 0.35 GiB

2026-12-08. The warning that the RAM root (the base and the layer, uncompressed) is too large was set at 0.30 GiB from
the example site's base with every upstream module's packages (278,357,596 B). A site's own modules' `[fetch]`
downloads go into the base too: a site that fetches about 52 MB of programs (two static binaries) lands near 330 MB and
would have warned on every build, `tower-update` and `tower-config` run. The limit is now 0.35 GiB (375,809,639 B), the
measure on such a site plus 10 %, rounded up to 0.05 GiB. The compressed base's warning moves with it, to 110 MB (85 MB
before): that site's rootfs.cpio.zst is 98,851,598 B, plus 10 %, rounded up to 5 MB. Its version dir, 242 MB, would
have left 0.25 GB no margin, so that limit is 0.30 GB. They are still warnings only; the layer's 5 MB limit is
unchanged.

## R177: a change applied live, kept only once confirmed

2026-12-10. `tower-config switch` applies a change of `site/` to the running host without a reboot, and keeps it only
once it is confirmed: an Enter at its prompt, or `tower-config confirm` from another session. A reboot stops every
VM, and a key, a module or a sysctl should not cost one; R174 left this out (its item 9).

1. **What a switch does.** It builds `site/` on the running base, as `tower-config boot` does, and compares the new
   layer's manifest with the live one, `/etc/toweros/layer.manifest`, which a switch writes last: a switch after a kept
   one compares with what runs. It writes the new and changed files into the running root, configuration first and the
   runlevel links last, then runs the effects: the host name; every sysctl file applied again in the boot's order when
   one changes, so the last that sets a key wins, as at the next boot; a new module's state dataset created and mounted;
   a new service started (samba and nfs only when the hdd pool is imported and mounted: else import-hdd starts them when
   the boot has yet to run it, or the switch says to start them by hand); sshd reloaded when its configuration changes;
   when a path a module's `restart-on` names changes, that service reloaded if its init script offers a reload, else
   restarted; and when what its start reads changes (its init script or its `conf.d` files, `NAME.*` and a multiplexed
   service's base name's too, whatever laid them: the module, its `render.sh` or the site's `rootfs/`), which no reload
   re-reads, that service restarted in full. A module's fetched program is the base's: a new one comes with a new base,
   through tower-update and a reboot. A service such a restart stopped on its way is started again. A plain file of the
   site's `rootfs/` restarts nothing, and the summary names it. Files on a mounted state dataset are the dataset's: a
   switch neither compares nor writes them.
2. **It only adds and changes, and only what a running host can take.** It refuses with nothing written. First, at the
   first that holds: a running generation bless has not kept; a pending trial, but a kept switch's own untried one,
   which the confirm replaces (a `tower-config boot` trial may carry the very change, which the switch's reboot would
   boot); a pending switch or another writer of the stick; a twin on the stick (R178); no entry the stick would boot
   next. Then the change itself, every reason said: another base; a changed kernel command line; a removed path, a path
   that changes type, a stopped service or a dropped state dataset; a sysctl file that stops setting a key the running
   one sets, which `sysctl -p` cannot unset; a path that layer-build marks boot-only (the network, udev's rules and
   configuration, every `modprobe.d`, the firmware a driver loads as it probes, the modules loaded at boot, the time
   zone, `fstab`, `host.conf`, `inittab`, the boot machinery's init scripts, `conf.d` files and programs, the cgroup
   settings of `rc.conf` and `rc.conf.d/`, the `vdev_id.conf` udev reads as a disk appears), and a never-live service's
   `conf.d` file or init script, or `/etc/libvirt/`, which only its start reads (a service's files under any
   `NAME.<suffix>` too: OpenRC reads `conf.d/NAME.<runlevel>` in place of `conf.d/NAME`, and `init.d/NAME.<suffix>` is
   NAME multiplexed); and a restart of a service that is never restarted live: libvirtd, libvirt-guests (its stop shuts
   down every VM) and virtlogd; the boot machinery (toweros-early, toweros-bless, watchdog, zfs-import, zfs-import-hdd,
   tower-state); networking; the early services (devfs, sysfs, cgroups, udev, udev-trigger, udev-settle, hwclock,
   modules, sysctl, hostname, killprocs, mount-ro) and the mounts the boot starts as dependencies (root, fsck,
   localmount, procfs, bootmisc: networking needs `localmount`, so its restart would take the network and the session
   down). sshd is only reloaded. Then, whatever `--force` says, a write the running root cannot take (a parent that is a
   link, no directory, missing or another mount; a directory where a file goes, or the reverse), so that no apply fails
   after the timer is armed. `tower-config boot` takes any of these changes to the next boot. A file the change writes
   that was edited by hand on the host refuses, each named; `--force` overwrites it, named.
3. **A confirm, or a reboot that a timer makes.** Before its first live write the switch arms a timer, detached from the
   session, and waits up to 5 s for it to start (else it drops the switch, nothing applied). At the deadline the timer
   says so on the console and reboots the host gracefully into what the stick boots next (sd-boot's menu pins first,
   bless's pin of a fallback among them); the watchdog bounds a shutdown that hangs, and the timer forces the reboot
   when the host is still up 420 s later, past that bound (the shutdown never began), or at once when the reboot command
   fails; nothing of the switch reached the stick, and no `tower-config boot` trial waits there, so the host comes back
   without it. The window is 2 min from the prompt (`--confirm-within`, 10 s to 60 min), and 300 s more while the change
   is applied, counted again before each effect, so that a slow restart is not cut; should the last re-arm fail, the
   prompt names the deadline the timer keeps, and waits until then. The deadline counts the uptime, never the clock, so
   an NTP step cannot move it; one the timer cannot read fails toward the revert (the last it read holds, and with none
   read it is due), and so does the switch's own nonce, or id, the timer cannot read at the deadline (no file
   descriptor, no memory): it looks again each second, and reboots all the same after 30 such looks in a row. A timer
   that ends without its reboot says why, and no line then promises one. A confirm keeps the switch it was shown, never
   a newer one (the prompt's Enter keeps its own, told by its nonce, never a newer one of the same id another session
   made): it writes the generation through `gen_install --switch`, the one write a pending switch allows, as the next
   boot's `+3` trial, replacing an untried one on the same base: bless judges it at that boot, as any trial. Only a
   switch whose apply and effects finished can be confirmed; a failed apply, a state dataset not made among them, is
   rebooted away, and so is a configuration sshd refuses (its reload fails, the running sshd keeps the old one, and the
   next boot's sshd would refuse it, leaving the host unreachable), or one it cannot serve (sshd no longer runs 2 s
   after the reload, as when it cannot listen where the new configuration says); with sshd stopped, the switch runs the
   test its start runs first, `sshd -t` as its init script runs it (with its OpenRC configuration), and fails when that
   start would have to make a host key it is configured to make (`key_types_to_generate`, `rsa_bit_size` or
   `ecdsa_bit_size`), which may fail; it starts nothing. Once the timer has begun its reboot it marks so first: no
   re-arm moves its deadline, no confirm keeps the switch, every line says the host is rebooting, and a switch that ends
   so exits 1. The pending switch lives in `/run`, so any reboot ends it, and while it is pending `tower-config boot`,
   `tower-update` and a second switch refuse.
4. **A dropped session cannot cut the live writes.** HUP, INT, QUIT and TERM, and the terminal's stop keys, are ignored
   from the making of the pending switch until the stick lock is let go, after the effects. At the prompt only an Enter,
   an empty line, keeps the switch: any other line, a Ctrl-C or a Ctrl-\, the end of input or a dropped session leaves
   it pending, and the timer decides. A confirm that has written the next boot's entry says so whatever signal comes,
   and no dropped session cuts a confirm, at the prompt or from `tower-config confirm`: its writer starts with HUP
   ignored, which a shell cannot trap again (a Ctrl-C or a Ctrl-\ before its entry still cancels it).
5. **`/etc/shadow` keeps root's live hash.** toweros-early sets root's hash from the seed at every boot, and every layer
   holds root's line as `root:*::`, locked and undated, which the image build and every layer build check. A switch that
   writes `/etc/shadow` takes root's hash and its date from the live file, and the hand-edit check compares the file
   with those two fields locked, so a seed's password is no hand edit.

Cost: a never-live list that is too narrow restarts a risky service live; one that is too wide refuses a change that
a `boot` then applies at the next reboot. A lost session reboots the host, guests included, unless another session
confirms in time: by design, since the change may be what cut it. A switch's generation runs before bless has judged
it, until the next boot. sshd is only reloaded, and a reload keeps the command line it started with: its own `conf.d`
file and init script, written live, take effect at its next start, as does a service's changed file that its
`restart-on` does not name and that is not its init script or `conf.d` file, while the switch says the change is
applied. A revert does not undo what ran in the window: a service restarted on a new program or configuration may
have migrated its state on a dataset, which the older one then finds after the reboot (as after a trial's fallback),
and a cron line the switch laid may already have run. A state dataset a switch made stays on the pool when the switch
is not kept, empty or with what its service wrote, as one `tower-config boot` made does when its trial falls back. A
switch that is not kept leaves no generation, so the next build mints its id again: an id names what reached the
stick, and skipping it would need a record of the unkept switch that outlives the reboot.

## R178: a twin on the stick is refused, never removed

2026-12-11. A vfat rename writes the new name before it removes the old one: a power cut between the two leaves both
names on one cluster chain, a twin. Removing either name frees the clusters the other still uses, and so does truncating
either; removing both frees them twice, and the kernel remounts the stick read-only. Every rename towerOS makes of an
entry, a generation or a base can leave one: bless's, mark bad's and the countdown's of an entry, gen_install's of
`GENID.conf.tmp` to `GENID+3.conf`, and its copies' of `gen/<id>.tmp` and `toweros/<id>.tmp` to the dir `<id>`;
sd-boot's own countdown rename may too (not measured), and the same check finds what it leaves. `tower-config edit`'s
rename of `site/FILE.tower-config.tmp` has a rule of its own: such a twin is kept, said, and an edit of that file
refused, and no build reads it. Until now the next writer's prune removed a `.tmp`, and the repair of an id's duplicate
entries removed every name of the id: either could free the clusters of an entry, a layer or a base the stick boots.

1. **What a twin is.** A non-empty `loader/entries/*.conf.tmp` with the very bytes of an entry file of its id; two entry
   files of one id with the same non-empty bytes; a `gen/<id>.tmp` or `toweros/<id>.tmp` whose whole tree is that of the
   dir `<id>` beside it. No tool on the image reads a start cluster, so the bytes tell: a copy with the same bytes on
   clusters of its own counts too, and stays refused until it is removed by hand; so do two that cannot be compared (a
   read fails), said so.
2. **Refused, never removed.** `gen_install` refuses before any write while the stick holds a twin, of a kept id or not,
   so `tower-update`, `tower-config boot` and a switch's confirm write nothing, and its prune never meets one
   (`tower-update` says so before it builds); `tower-config switch` refuses one before its live apply, which its confirm
   would refuse after. The one rename of an entry, `entry_rename`, refuses when two of the names it would touch are
   twins and renames nothing, so bless, mark bad and the countdown change no name; its repair of duplicate entries
   removes the other names, then renames, and copies nothing.
3. **bless leaves a trial that passed up.** A twin is no failure of the boot: when one refuses bless's rename, bless
   writes bless-done and the verdict `twin`, starts `tower-stick-check`, and does not reboot. The host runs on
   unblessed, the trial keeps its counter, and a monitor sees `boot_trial` pending and, once the stick check ends,
   `stick_check` failed. Mark bad and the countdown, which reboot in any case, write the one-shot fallback for a
   refused rename, as for any failed one, and pin it (item 5).
4. **Reported, with the way out.** `tower-stick-check` reports each as `twin:<path>`, relative to the stick, and every
   refusal says each twin in a kernel-log record of its own (and on a line of stderr where a command runs), with the way
   out: on the pulled stick, `fsck.vfat -r` until `fsck.vfat -n` names neither of the two, answering the name to empty
   (the `.tmp`, or of two entry files the one with a counter, or of two counters the one with more tries left) whenever
   it asks which to truncate, and Delete to an orphaned long name; if the name kept is then empty or gone (`fsck.vfat
   -a` may truncate either), the other copied onto it; then the other removed by hand. Of a trial bless did not bless,
   the counter-less name is the one to empty, never to keep (item 5).
5. **A failed trial's twin pins the fallback.** When a twin refuses mark bad's or the countdown's rename, no name of the
   trial may change until the stick is repaired, and sd-boot would boot it again at every plain reboot. So bless marks
   the trial's id in the efivar `TowerOSFailedTrial` (towerOS's own GUID), pins the newest other blessed entry as
   `LoaderEntryDefault`, sd-boot's default at every boot, and starts `tower-stick-check`. Every twin line, bless's,
   `gen_install`'s and the stick check's, then names a counter-less entry of that id as the name to empty, never to keep
   (kept, it would boot as blessed a trial that was not), and its counted one as the one to remove or rename to its `+0`
   name. The marked id is no pending trial (bless has judged it, and, pinned off, it would never count down), so
   installs and a switch go ahead while a name of it survives the repair; the next install, once no twin is left, prunes
   the id and clears the pin and the mark. An install that would keep the marked id (the id booted, or the fallback)
   refuses: boot another entry from sd-boot's menu and install again, or, to keep the id, clear the mark by hand
   (`chattr -i` its efivarfs file, then `rm` it). A bless of that id, picked since in the menu, clears the mark first
   and then that pin, a Default naming the fallback the pin chose, and no other: it has passed since. Without the mark
   (its write failed), only a counter-less twin of the trial, the one name a plain reboot would boot as blessed, is
   pinned: a counted pair alone is left to count down.

Cost: a power cut at the wrong instant stops every write of a generation to the stick (tower-update, `tower-config
boot`, `switch` and its confirm; `tower-config edit` writes `site/` only), and the bless of a trial two of whose entry
files share their bytes (a `.conf.tmp` twin alone does not stop it), until the operator pulls the stick and repairs it
on another computer; a byte-equal copy that shares no clusters is refused all the same, and removed by hand: an older
image's repair of an id's duplicate entries, which copied the entry to `NEWNAME.tmp` before it removed the others,
leaves one when cut after its copy. A trial that meets a twin runs unblessed until the operator acts. A trial an earlier
boot was marking bad, its rename cut into a twin, runs on when its checks pass now, where the backstop used to reboot it
hard until its tries ran out: the way out keeps its bad name, so the reboot after the repair falls back. A pinned
fallback keeps a monitor's loader pin check failing until the repair and the next install, or the trial's pass; a mark
that cannot be written leaves the gen and stick-check lines keeping the counter-less twin, which bless's own lines say
to empty. That double fault can only meet a counted trial (an unrenamed one has one entry file, whose rename no twin
refuses; changed by R210). It brings back the behaviour of before: the fallback once, then the trial again at the next
plain reboot, judged and counted down by sd-boot; should sd-boot's rename fail then, early sees two entry files and
marks no trial, and the trial runs on unjudged until the stick is repaired (changed by R210). Installs are refused on
the twin meanwhile, and after the repair the name left, unless it is a `+0` one, is judged at its next boot (counted
down by bless when sd-boot cannot, §3.6). A pin no line explains would instead freeze installs for good.

## R179: prep-xml refuses a console that listens beyond loopback

2026-12-12. `prep-xml.sh` rewrote only `0.0.0.0` on a VNC element, so an imported definition with a LAN or IPv6 listen
address, a `<listen type='network'>` or a SPICE console gave an unauthenticated console on the network. It now holds
every `<graphics>` and `<listen>` tag (each of several on one line, blanks allowed around an attribute's `=`) to an
allow-list: no address, `127.0.0.1`, or a `socket`/`none` listen; `0.0.0.0` and `localhost` are rewritten to
`127.0.0.1`; anything else, `::1` included, is refused with exit 2 (§3.13).

Cost: a definition that did pass before may now be refused: edit its console to listen on loopback and reach it
through an ssh tunnel. A hand-written definition whose console attributes are double-quoted is refused too, loopback or
not: virsh writes single quotes.

## R180: names in a module.conf have a grammar

2026-12-12. A `[service]`, `[fetch]` or `[option]` name was any text, a `*` included, and the build word-split the names
in loops that glob: the same inputs gave a layer with a restart record from an empty working directory and without it
from one holding a matching file. A name is now `[a-z][a-z0-9-]*` for an option or a fetch (a module's rule) and
`[a-z0-9][a-z0-9._-]*` for a service (OpenRC's names, `net.eth0` among them), and the build refuses any other with
`bad name 'NAME'`, so no name can glob.

Cost: a site module that used another name (`[fetch My_Tool]`, `[fetch 7z]`, `[service Foo]`) fails its next layer
build, a host that holds it on its stick included. A fetch's name is a label (the `fetch` manifest record and the pin
lines; the downloaded file is keyed by its sha256, and its destination is `to`): rename it in the section header alone.
A service's name is also its init script's: rename the script (`files/etc/init.d/NAME`) and any `conf.d` file with it.
An option's name is also its key in `[module NAME]` of `system.conf` and its `OPT_` variable in `render.sh` and
templates (it had the module rule already).

## R181: Samba serves SMB on 445 only, and an account is a real user

2026-12-12. The `samba` module ran nmbd and answered NetBIOS (137, 138, 139) for no modern client. It now runs `smbd`
alone (`daemon_list="smbd"`, `disable netbios = yes`, `smb ports = 445`). An `account` is now refused at build time
when its uid is below 1000, is already another user's in the base's `/etc/passwd` (qemu, say), or repeats an earlier
account's name or uid: it used to be appended as a second uid-0 or colliding user (§3.11).

Cost: a client finds the host by a DNS name or its address alone. Browsing the network no longer lists it, and a
Windows client that maps `\\HOST\share` by the host's name, which NetBIOS answered, loses the share: the host's address
is static, so no DHCP server gives its name to the network's DNS. Add a DNS or `hosts` entry for it, or map the share
by address. A site whose account has a uid below 1000, or a name or uid twice, fails its next build; an account given a
new uid leaves the files it owns on the shares under the old one, until they are `chown -R`'d to the new.

## R182: time comes from NTS servers

2026-12-12. `chrony.conf` named four unauthenticated NTP servers, so anyone on the path could skew the clock under the
JWT-expiry and TLS-validity checks of the services on the host. It now names three NTS servers (`time.cloudflare.com`,
`nts.netnod.se`, `ptbtime1.ptb.de`), checked against the image's CA bundle. `nocerttimecheck 1` skips the certificate
date check until the first clock update, so a boot with a wrong RTC still converges; every later handshake is
checked in full. The NTS cookies are kept in `/var/lib/chrony`, which is RAM: each boot makes its key exchange
again. The servers are not a site's knob (the schema has none): a site that needs others lays its own
`rootfs/etc/chrony/chrony.conf`. Alpine's `chrony` package is built without NTS (`chronyd -v` says `-NTS`), and with
it these servers give no time at all, silently: `config/packages` takes `chrony-nts` in its place, the same chronyd
and chronyc built with NTS, which provides `chrony` and keeps `chrony-common` (the user and `/var/lib/chrony`) and
`chrony-openrc`. Check class 3 holds `chronyd -v` to `+NTS`.

Cost: a network that blocks TCP 4460 to these servers gets no time any more, where UDP 123 alone served before.
chronyd keeps running, the boot never waits for it, and bless checks no time, so such a host runs on its RTC's time
and only `chronyc -n sources` says so (no source marked `^*`). chronyd now links GnuTLS and Nettle.

## R183: beszel-agent runs supervised, logged and unprivileged

2026-12-12. The agent ran as root, started in the background with its output sent to `/dev/null`: a crash left no
agent and no trace. It now runs under `supervise-daemon` (respawned, at most 10 times in 300 s), logs to syslog under
the tag `beszel-agent` at `daemon.info` (it writes every line, its level in it, to stderr, so none is a syslog error),
and runs as the account `beszel` (uid and gid 870) that the module creates. `listen` must name a port of 1024 or above:
the agent holds no capability to bind a lower one, and the module's checks refuse one at every build, the start too
(§3.15).

Cost: SMART is off in the agent: `smartctl` needs root, and the agent wakes a disk it first sees in standby, so the
hub shows no SMART data for the host (smartd, with `-n standby`, still watches the disks). A site whose `listen` names
a lower port fails its next build. The agent's fingerprint comes from the machine's `product_uuid` (root's alone) or
`/etc/machine-id` (the image has none), so it falls back to the boot id, and the copy it keeps in
`/var/lib/beszel-agent` is in RAM: it changes at each boot. The hub-initiated SSH mode this module sets up is not
affected; a hub the agent connects to by WebSocket sees a new fingerprint at each boot.

## R184: a new trial's early failures before the stick are bounded, so an unrenamed one falls back

*(Superseded in part by R192: the cost's refusal of `tower-update` while that trial stays `+3`: a newer base
supersedes it. Superseded in part by R201: item 2's counted trial, whose early failures before the stick count too, and
its `ok`, which leaves an unrenamed trial's count.)*

2026-12-12. On firmware that cannot rename an entry (sd-boot counts a try by renaming the entry file, through the
firmware) sd-boot counts nothing on a trial, and toweros-early learns that a boot is an unrenamed trial only once it has
read the stick (its step 7). A trial that failed before that, loading its modules or finding its stick, was retried as a
blessed boot is: a hard reboot with no one-shot fallback, into the same entry, forever. So was one whose toweros-early
hung there until the backstop's early guard fired.

1. **The new trial is marked.** `gen_install` writes the id of the trial it makes in towerOS's NV efivar
   `TowerOSNewTrial` (its own GUID), after the pins it clears and before the `+3` entry; bless deletes it when it
   blesses that trial. Only a boot whose `LoaderEntrySelected` names that id is bounded: every other boot, a blessed
   one included, fails before the stick as it did: a hard reboot into the same entry, which tries again.
2. **One count of its early failures.** `TowerOSEarlyFails` holds `COUNT.ID`: the failures in a row of toweros-early
   before the stick is read, and the fires of the early guard, of the marked trial. One of another id starts the count
   again at 1, and an early that ends ok deletes it. A failure costs one write, none once the count stays at its bound;
   an ok boot without a count writes nothing. A counted trial is never counted (sd-boot counts its tries), nor a trial
   toweros-early has marked unrenamed (the backstop names its newest other blessed entry as a one-shot fallback);
   and toweros-early counts no fallback or menu pick that fails, which it stops, so that a failing fallback never
   reboots into the entry it fell back from.
3. **The bound is 3,** the tries an installed entry starts with. Below it the boot retries as before. At it, the next
   towerOS entry older than the trial that `LoaderEntries` lists after it (sd-boot's menu order, read without the stick;
   never the trial again, never a newer one, which is a bad one, never sd-boot's `auto-reboot-to-firmware-setup`) boots
   once, by `LoaderEntryOneShot`. With no such entry, or when that OneShot cannot be written (the reboot would boot the
   trial again, at its bound, and retry the write at every boot), toweros-early stops (a maintenance boot: no pool
   imported, bless and the backstop held, a console login), and says why on the console; the backstop, whose
   toweros-early is hung, reboots all the same.
4. **Bounded before any efivar.** The backstop's fire drops the watchdog daemon before it reads or writes an efivar,
   so that a toweros-early hung inside an efivarfs call, holding its lock, cannot hang the fire too: softdog resets
   the board. toweros-early's count, which comes after `/run/toweros/early` has ended the early guard, runs under a
   sysrq guard like `tw_hard_reboot`'s, which a stop stands down.

Cost: the marked trial, unrenamed and failing before its stick is read, boots its fallback once after three failures,
and stays as it was: it never counts down (`+3`: sd-boot cannot rename it, and bless, whose soft reboot counts an
unrenamed trial down by renaming it itself, never runs: toweros-early hard-reboots first), and the fallback's ok boot
deletes the count, so every plain reboot from there costs three failing boots of the trial before the fallback boots
again, until the trial is replaced. A pending trial all that time (gen_trial_pending), it refuses `tower-update`;
`tower-config boot` on its base replaces it. With no older entry to fall back to, it stops in a maintenance boot after
three, and once at the bound each such failure stops at once, until an early ends ok. A hang of both the trial and its
fallback cycles three boots of one and one of the other, where it hung the trial forever. A mark that is not written
(gen_install says so) gives that trial the retry of before, for ever; a mark that stays (bless's delete failed, logged,
or the trial was marked bad) bounds that id alone, until the next install writes its own. A count whose write fails
retries as before. Blessed boots, and every boot but the marked trial's, are unchanged. The first update onto a base
with this change is installed by the running base's `gen_install`, which marks nothing: that trial keeps the retry of
before, and the bound holds from the next update on.

## R185: a switch left pending exits 3

2026-12-12. `tower-config switch` exits 3 when it leaves its switch pending: its last line `pending: tower-config
confirm keeps it until AT; otherwise the host reboots into FROM`, or `pending: …; no timer: reboot to end it`. It exits
0 only when the switch is kept (an Enter, or another session's confirm the run finds), or is no longer this run's to
keep (another session kept or ended it), and for a dry run; 2, 1 and the signal codes are as before (design §3.12d's
exits, §3.12c step 8 for when each comes). Until now a pending switch exited 0, as a kept one does, so a script, or an
ssh session's caller, could not tell a change that stays from one the timer is about to undo without parsing the last
line.

Cost: a caller that held any non-zero exit for a failure now sees one in a switch that worked and waits for a confirm;
it must treat 3 as "applied live, not kept yet", and the boot test does (its `switch-revert` and `switch-keep` steps
expect 3).

## R186: tower-update exits 2 when it refuses

2026-12-12. `tower-update` follows the exit convention of the other commands: 2 when it refuses with nothing written to
the stick (a bad id or usage, a source that is not on zfs, incomplete, corrupt or a dev build, a stick without `site/`,
a pending switch or trial, a twin, a base already installed, a site the base refuses, gen_install's refusals), 1 when it
failed (gen_install after it wrote, a failed `zfs create`, a layer build that failed), 0 when it installed; the signal
codes are as before (design §3.12). A dataset for a new module that step 11 made stays when gen_install refuses after
it. Until now every refusal exited 1, and `after_gen` folded gen.sh's 2 (refused) and 1 (failed after writing) into 1,
so a caller could not tell a run that left the stick as it was from one that may not have (§3.12).

Cost: a caller that matched exit 1 as the refusal of tower-update, or that treated 2 as a usage error of its own
tool, sees a different code for the same refusal; the message on stderr is unchanged. The boot test's update step
expects 0 only.

## R187: QEMU and swtpm run as qemu, never as root

2026-12-12. libvirt's compiled default on Alpine runs QEMU as root, and the base ran swtpm as root too, for want of a
`tss` user. With no AppArmor or SELinux active, a guest that escaped QEMU's device emulation, or libtpms in its vTPM,
was host root, with every pool in reach.

1. **QEMU and swtpm run as `qemu:kvm`**, uid 36 and gid 34, the qemu package's user and its primary group:
   `/etc/libvirt/qemu.conf`'s `user`, `group`, `swtpm_user` and `swtpm_group`. libvirtd (12.3) stays root. While a
   guest runs, its disks, ISOs, nvram, `/dev/vfio/N` and other host devices are qemu's: `dynamic_ownership` (on by
   default) gives them to qemu at the guest's start and back to their owners at its stop (`remember_owner`), except a
   read-only or shareable disk's file, an ISO's say, and the backing files under a disk's top image, which stay qemu's
   (another guest may be using them): a share's user who wrote an ISO there may no longer write it.
   libvirt's vTPM code, which no setting turns off, gives qemu the vTPM's state dir, every file in it and swtpm's log
   at each start, and never gives them back. libvirtd raises a VFIO guest's locked-memory limit as before, and at each
   start of its own gives qemu its dirs under `/var/lib/libvirt/qemu/`.
2. **Before a host whose guests ran as root takes this base**, QEMU and swtpm must reach every path its guest
   definitions name. libvirt re-owns files, never the directories above them: it re-owns only its own dirs (such as
   `/var/lib/libvirt/qemu/nvram`), and makes a vTPM's `/var/lib/libvirt/swtpm/<uuid>/` 0711 only when it creates it.
   So every directory above a disk image (a qcow2's backing files too), an ISO, an nvram file, a chardev's file or
   socket (`<source path=…>`), a 9p share's dir (`<filesystem>`'s `<source dir=…>`) or a vTPM state dir (one copied
   in included) must let others search it (`o+x`); no definition may turn relabelling off (`<seclabel …
   relabel='no'>`, `type='none'`); and what libvirt does not label must be qemu's to use: a 9p share's dir itself
   (readable, and writable for a share the guest writes), a PCI `<rom file=…>`, a `<qemu:commandline>` argument. On
   the host, as root, this prints each directory that would block qemu (a share's dir too), and nothing when none
   does; `chmod o+x` each one it prints (a share's dir: what the guest needs):

   ```sh
   { sed -n -E -e "s/.*[[:space:]](file|path|dev)='(\/[^']*)'.*/\2/p" -e "s/.*[[:space:]]dir='(\/[^']*)'.*/\1\/./p" \
       -e 's/.*<nvram[^>]*>(\/[^<]*)<.*/\1/p' /etc/libvirt/qemu/*.xml
     ls -d /var/lib/libvirt/swtpm/*/tpm2; } 2> /dev/null | while IFS= read -r p; do d=${p%/*}
     while [ -n "$d" ]; do ls -ldL "$d" | grep -q '^d.\{8\}[xt]' || ls -ldL "$d"; d=${d%/*}; done; done | sort -u
   ```

   It does not look under a qcow2 image: `qemu-img info -U -f qcow2 FILE` names its backing file, whose directories
   need the same; ask that file in turn only where `backing file format:` says qcow2. Never run it without `-f`, nor on
   a raw image, whose content is the guest's: root's qemu-img would follow any path or network address a guest wrote
   there.

   A guest that a directory blocks does not start (QEMU or swtpm cannot open its path) until it is fixed, and an
   autostart guest that does not start fails the trial: bless holds every autostart guest running (its L8), so the new
   base falls back at bless's 600 s deadline. Fix the directories on the fallback, then install that base again with
   `tower-config boot --base <id>` (tower-update refuses an id already on the stick).
3. **swtpm's local CA**, `/var/lib/swtpm-localca` on the RAM root, is qemu's (0750): `swtpm_setup` makes a new
   vTPM's certificates with `swtpm_localca`, which refuses a directory it cannot write.
4. **Three kernel settings** in `90-toweros.conf`: `kernel.dmesg_restrict = 1` (the kernel log for root alone),
   `kernel.kptr_restrict = 2` (kernel addresses printed as zeros) and `user.max_user_namespaces = 0`: nothing in the
   image makes a user namespace. QEMU's `-sandbox` and swtpm's are seccomp filters, and libvirt makes no namespace for
   QEMU on this build: its per-guest mount namespace needs SELinux support, which Alpine's libvirt is built without.

Cost: every guest runs as the same user. An escape from any guest's QEMU or swtpm no longer reaches the host, but still
reaches the disks, nvram and devices of every running guest, the vTPM state of every guest, running or stopped (libvirt
never gives it back), and the swtpm CA's signing key in `/var/lib/swtpm-localca`. A host updated without item 2's check
has guests that do not start until the directories are fixed, and an autostart one among them makes the update fall
back. An ISO or a backing file a guest used stays qemu's after it stops. A definition whose `<seclabel>` turns
relabelling off gets none of `dynamic_ownership`'s chowns (its disks, nvram and devices must be qemu's already); its
vTPM state and log are given to qemu all the same. A site that needs user namespaces sets `user.max_user_namespaces` in
a sysctl file of its own.

## R188: provisioning makes the stick offline, from one clone's build and an exact seed

2026-12-12. `build/provision.sh` ran mkstick in a stock alpine container that installed its tools from the network, as
root, with the seed's private keys mounted and the whole output directory writable; it took an id's scripts from the
clone's tag and its version from `out/` without checking that both were one build (ids are unique per clone only); and
the stick got every regular file of the seed dir.

1. mkstick runs in `toweros-builder`, built from the first id's own `build/Dockerfile` (the build's tag, §2.3, in the
   host's arch) when the box lacks it: that build is the only step with network, and it sees no seed. The mkstick
   container has `--network none`, runs as the invoking user, mounts every input and the seed read-only, and writes
   into a mode-700 work dir next to OUT; provision moves the image into place.
2. Each id's tag must be the commit its manifest's `TOWEROS_GIT_REV` names: two clones' builds of one id are refused,
   never mixed on a stick.
3. The seed dir holds exactly the seven seed files (`SEED_FILES`); one holding anything else is refused, and mkstick
   copies exactly those.
4. Every check runs before the first write. A refusal exits 2 (the usage too, which exited 1), a failure after
   writing 1, INT and TERM 130 and 143; the work dir goes each time.
5. The build refuses an id whose `out/<id>/` or `cache/inputs/<id>/` exists already, and automatic reuse takes only
   inputs of an id below the new one.

Cost: the first stick on a box builds the builder image, which needs the network then and about 90 MB of Docker's
disk; a box that cannot build it cannot provision. A seed dir holding a backup or a note must be cleaned first. A
caller that took provision's exit 1 for a refusal now sees 2. A copy of `out/` without its clone's tags cannot be
provisioned. A leftover `out/<id>/` or `cache/inputs/<id>/` under the next id stops the build until it is moved away.

## R189: the image ships wipefs, and the feature file names no tailscale

2026-12-12. The README, `tower-init` and its refusal tell the operator to clear a disk with `wipefs -a`, and the image
had no `wipefs` (util-linux's `blkid` alone, and BusyBox has none). `config/packages` now lists Alpine's `wipefs`
package (30 KiB, from the `libblkid` and `libsmartcols` the image has), and check class 3 holds `/sbin/wipefs` as it
does `/sbin/blkid`. `/etc/toweros-features` no longer carries a `tailscale=0` line on every host: nothing read it, and
the base does not ship tailscale.

Cost: 30 KiB more in the base. A host keeps `samba=` and `nfs=` lines only, and a generation built on the new base has
a features file one line shorter: a tool of the operator's that read `tailscale=` finds none.

## R190: a boot's end leaves records the next boot reads first

2026-12-12. Three things a boot knew of its own end were lost at the reboot, or said of the wrong boot. tower-state
moved `tw_hard_reboot`'s reason (the efivar `TowerOSHardReboot`, written before a hard reboot) into `boots` only once
every state mount had succeeded, and never under noimport, so a reason left before a boot whose state did not mount was
said of a later boot. A trial bless marked bad because L1 or L2 failed kept its verdict only in `bless.log` and kmsg,
both in RAM then, and both lost. And a maintenance boot (noimport), with no state to write its clean-shutdown marker on,
made the next boot record `unclean`.

1. **Read first, at every boot.** toweros-early reads and deletes the records right after efivarfs, under hold and
   noimport too: `TowerOSHardReboot`, and two new NV efivars under towerOS's GUID, `TowerOSBlessVerdict` and
   `TowerOSCleanStop`. It writes them to `/run/toweros/last-reboot` as `boots` fields, and to kmsg. tower-state appends
   them to the `boots` line when it mounts the state, and reads no efivar itself. Only a record whose delete succeeds
   is recorded: one that stays would be read at every boot and said of each, and a clean stop's would make every
   later unclean shutdown `clean`; it goes to kmsg with its value, not attributed.
2. **bless's verdict.** When L1 or L2 fails (a failed write probe, `L1(probe)`, too), mark_bad writes `marked-bad
   <failing>: <what L1 and L2 saw>; <the rename>` to `TowerOSBlessVerdict` before either reboot, cut to 200 bytes, each
   byte `efivar_set` does not take an `_`. With only L3 to L9 failing, `bless.log` is on the pool and keeps the
   verdict: nothing is written.
3. **A maintenance boot's clean stop.** tower-state's stop under noimport, at a shutdown (OpenRC's `RC_RUNLEVEL`
   `shutdown` or `reboot`; never an operator's stop or restart mid-boot), writes the boot's `boot_id` to
   `TowerOSCleanStop`, and the next boot records `clean`.
4. **The `boots` line** gains optional fields after `<state>`: `hard-reboot=<reason>` as before, then `bless=<verdict>`
   and `maintenance-stop=<boot_id>`. `/run/toweros/last-reboot` holds the same fields; it held the bare reason before.

Cost: a record read at a boot whose state never mounts (noimport, a failed mount), or at one that ends (a crash, a
hard reboot) before tower-state runs, lasts only that boot, in `/run` and kmsg; before, `TowerOSHardReboot` waited for
the next boot with a state, and was said of that one. A maintenance boot still gets no line of its own, and one that
crashes, or whose tower-state an operator stopped before the shutdown (OpenRC runs no second stop), writes no record:
the next boot says `unclean`, or reads the marker the boot before it left, as before. A record whose delete fails is
in kmsg only, at every boot, until a delete succeeds; the boot whose delete then succeeds records it, of its previous
boot, which may not have written it (a delete that fails now and then).
A fallback to an image from before R190 leaves `TowerOSBlessVerdict` and `TowerOSCleanStop` unread, and the next boot
of a later image says them of its previous boot, which did not write them. Each mark-bad with L1 or L2 failing and
each maintenance boot's shutdown cost one NV write. A reader of `last-reboot` must read `key=value` fields.

## R191: builds reproduce, from a locked builder, and reuse their inputs per package

2026-12-13. A build's bytes depended on more than its commit and its inputs: the builder took whatever tool versions
Alpine served the day its image was built, the base's cpio carried every file's wall-clock mtime and the build box's
inode numbers, and the modloop's epoch was the fetch's own instant. Nothing proved that two builds of one commit agree.
Automatic reuse was all or nothing: one changed package in either index downloaded the whole closure again.

1. `build/builder.lock` holds the builder's installed packages, `name=version` (`apk list -I` normalised, in byte
   order). The lock is a tripwire, not a pin: Alpine serves only the newest version of a package, so the Dockerfile
   installs the lock's versions while they are served and the tools at their newest once one is not. It carries the
   lock's sha256, so a new lock is a new builder tag; build.py builds it with `--provenance=false --sbom=false` where
   `docker build` is BuildKit's. build.py builds the builder before it tags an id and runs `lock_check` in it: a
   package that writes the image (BusyBox, coreutils, squashfs-tools, zstd, kmod, apk-tools, mtools, dosfstools,
   sfdisk, musl, and their closure in the builder's apk db) that differs from the lock refuses the build, with nothing
   tagged or fetched, unless `TOWEROS_BUILDER_DRIFT=warn`; the others' drift warns. The manifest's `# builder` line
   records every drift (`drift=`). `sh build/bump-lock.sh` bumps the lock and the Dockerfile's sha256 in one command,
   proving the new builder installs exactly the new lock (design §2.3).
2. The base's cpio (`root_cpio`): every mtime after the commit's committer time (`TOWEROS_COMMIT_EPOCH`, which
   build.py passes the image stage) set to it, names in byte order, inode numbers renumbered and the file system's
   device number zeroed by BusyBox cpio (`--renumber-inodes --ignore-devno`, as the layer's), the stage under umask
   022. BusyBox zeroes a device node's own number with it, so the nodes of `dev/` go first, behind their dirs, and
   that head of data-less entries is written again with each node's number, once BusyBox's bytes are proven to be
   that head with 0 (pkg §5); check.sh's class 3 holds the five nodes. The modloop's epoch is the later `builddate`
   of the linux-lts and zfs-lts apks (their `.PKGINFO`), the kernel's and zfs's own build time, so the same kernel and
   zfs give the same modloop whatever the fetch; not the APKINDEX member's mtime in main's frozen index, which moves
   with each rebuild of Alpine's index while the kernel stays. `SOURCE_DATE_EPOCH` stays the build instant: it dates
   the id, `TOWEROS_EPOCH` and the layer's epoch; one before the commit's time is a warning.
3. `tw boot-test` asserts it: after its second build, from the first's inputs, the step `reproduce` fails unless the
   two `modloop.squashfs` are one sha256 and `tools/compare-roots.sh --strict` of the two `rootfs.cpio.zst` names
   nothing beyond `tools/reproduce.allow` (the manifest's id, build instant and `# inputs-from` line; apk.log's
   wall-clock line, each with its why): the trees, the names' order, and every other entry byte for byte, each header
   field and its data.
4. Reuse goes per package. The newest earlier inputs that pass their `inputs.list` are reused whole when nothing
   changed, as before; otherwise the fetch starts from their apks, keeping each one their `inputs.list` names whose
   checksum and size both indexes agree on and whose bytes, once linked, still have that list's sha256 (hard links),
   and downloads the rest and every `[fetch]`. Every apk is verified, and every one the set installs proven, as
   before. `inputs.key` hashes each `[fetch]`'s module, name, version and URLs but not its pin: a pin changed alone
   reuses the inputs whole, the upstream step downloading the new pin. `--fetch`, and the retry of a failed fetch,
   reuse nothing.

Cost: (a) an older commit's builder can be built again only while Alpine serves its locked versions of the packages that
write the image (seven of 64 changed in one week, pkg §5, though none of those); after that, on a box without its cached
builder image, after `docker system prune -a`, or on an adopter's or a fork's box, that commit builds only with
`TOWEROS_BUILDER_DRIFT=warn`, its drift in the manifest and its bytes no longer the locked builder's. (b) A drift of any
other builder package only warns. (c) Bumping the lock needs the network and Docker, one command, and a commit,
upstream's: the lock and the Dockerfile are base files, which a fork never edits, so a fork or an adopter whose build
refuses builds with `TOWEROS_BUILDER_DRIFT=warn` until it merges upstream's new lock. A commit dated after the build's
start (a clock behind the committer's) leaves the files written in between unclamped, a warning: that build does not
reproduce. A directory's link count is the file system's, so two build boxes on different file systems (btrfs against
ext4) give different cpio bytes. A fetch that keeps an apk trusts that its checksum and size in both indexes name the
same file, which `apk verify` and the proof install then check as they check a download. A linux-lts or zfs-lts apk
without one numeric `builddate` refuses the image stage (abuild writes one in every apk).

## R192: tower-update supersedes a trial that never booted, on an older base

2026-12-13. Amends R174 item 6. An install of a new base used to be refused while a trial installed earlier waited
for its first boot, and only after the layer build: the host had to reboot into that trial and sit through its
nine-minute bless before the install could run, about 13 minutes measured on a host.

1. **What goes.** tower-update installs over an untried trial: an entry with tries left and none done (`+N`, no `-M`),
   which never booted, so bless judged nothing, whose base sorts below the base it installs (lib.sh's `id_cmp`, the
   order `gen_mint` mints ids in). gen_install's prune removes it with its generation, and its base when nothing kept
   boots it, and the run says so before it writes: `gen: superseding the untried trial <entry> (base <base>)`. The new
   generation is built from `site/`, which holds what that trial was built from, or a later edit, and it is the trial
   `TowerOSNewTrial` marks (R184): its mark replaces the superseded trial's.
2. **Why the refusal could go.** It was the operator's intent, not an invariant: R174 item 6 keeps `tower-config boot`,
   which builds on the running base, from silently discarding a pending base upgrade. Nothing on the stick relies on
   it: the keep set never holds a trial, `gen_mint` already picks an id above it, and the prune already removes one
   (`--replace`). The mechanism is a `gen_install` option only tower-update passes, `--supersede`, and its exemption
   in `gen_trial_pending`, `--below NEWBASE`; `tower-config boot` keeps `--replace`, the same base only.
3. **What is still refused,** as before, with exit 2 and nothing written (R186): a trial that has booted (`+N-M`),
   whatever its base; an untried trial on a base that sorts above the new one or is the new one (no silent downgrade);
   a pending live switch; a twin; and everything else gen_install refuses. Bless's marked id (R178 item 5) is no
   pending trial, as before.
4. **Refused before the build.** tower-update checks for a pending trial lock-free and with the same exemption, just
   after its check that the base is not installed already and before it builds the layer or makes a dataset, and
   refuses in gen_install's words (`tower-update: a trial is pending: <entry>`); gen_install checks again under the
   lock. A trial on the very base being installed, untried or booted, is refused by the earlier check, as before:
   `already installed: <entry> (tower-config boot --base <id> makes a new generation on it)`. One trial passes that
   check and is refused later: the running entry itself, an unrenamed `+3` (R184), is no untried trial to drop, and
   gen_install's step 4 refuses it as not blessed, after the build and with nothing pruned.

Cost: an untried trial on an older base is dropped without a question: an operator who meant to boot that base first
(to try the two in turn, say) installs it again afterwards. The line and the kernel log name what went. A trial that
R184 bounds, failing before its stick is read, keeps its `+3` (sd-boot could not rename it) and is untried by its name:
a newer base supersedes it too, where R184's cost has tower-update refuse it.

## R193: `tw deploy` copies a build to the host and installs it

*(Superseded in part by R194: item 3's rerun, which runs the preflight's bootstrap again too on a host without the
runner, and item 4's commands: the bootstrap's run `zstd`, a base's and not BusyBox's, and are built from `TD_ROOT` as
well as the id and DIR. Superseded in part by R196: item 1's "It never reboots", which holds without `--reboot` alone.)*

2026-12-13. A build's seven files take seconds to copy to the host, but the operator's commands around the copy took
30 to 100 s on a measured update.

1. **What it is.** `tools/tw deploy HOST ID` replaces the operator's three commands before the reboot (an ssh mkdir,
   an scp of seven files, an ssh tower-update; README section 6): it checks the build's seven files and `SHA256SUMS`
   locally, copies them to `DIR/ID` on the host in one ssh session (a tar stream unpacked into `DIR/ID.tmp`, checked
   there with `sha256sum -c`, then renamed, so a failed copy leaves no `DIR/ID`), runs `tower-update ID` and prints a
   line telling the operator to reboot. It never reboots. DIR is `/mnt/hdd/backups/toweros`, the one tower-update
   reads, and no option changes it.
2. **Where it copies.** DIR must be a mounted zfs dataset, by tower-update's own rule; else deploy refuses with nothing
   written (the hdd pool not imported, say: a copy would then fill the RAM root). It never makes DIR, only `DIR/ID.tmp`
   in it.
3. **Reruns.** A `DIR/ID` on the host that is this build's complete copy (byte-identical `SHA256SUMS`, exactly the
   seven files, `sha256sum -c` passing) skips the copy, so a rerun after a tower-update refusal only runs tower-update
   again; any other `DIR/ID` is refused with nothing written (the operator removes it). A session that drops while
   tower-update runs leaves it running to its end on the host: deploy says so, and a rerun shows how it ended
   (`already installed` once it did).
4. **Host side unchanged.** tower-update takes the same directory it always did and still refuses any other file. The
   commands sent to the host use BusyBox's tools only and are built from the validated id and DIR alone.
5. **Exit codes.** 0 installed; 2 refused with nothing written, tower-update's own 2 (R186) included, since it left
   the stick as it was (the copy deploy made on the host is staging, as the dataset tower-update makes is); 1 failed
   after writing (the copy, or tower-update's other codes); 130 interrupted while tower-update ran.

Cost: one more command in the dev CLI to keep; doing it by hand still works.

## R194: a new base checks the host before it installs

2026-12-13. Amends R175's cost. An `UPGRADING.md` note that asks for a check of the host before an update is a step an
operator can skip, and one was: R187's base booted a trial whose guests could not start, their nvram dir root's and
0700. A note about the host's state is a check the new base can run itself, before it installs.

1. **What it is.** A base carries `usr/libexec/toweros/preflight [--root DIR]` and its checks,
   `usr/share/toweros/preflight.d/*.sh`. The runner runs each check with `sh`, in C order, and says each line it prints
   after `preflight: `; it exits 2 when a check printed a FAIL line, else 0.
2. **What a check may do.** It reads the host and writes nothing. It prints only `FAIL <check>: …`, a state this host
   must leave before it takes this base, the line saying how, and `WARN <check>: …`, what the operator should know while
   the install goes on. It judges the host's state, never its history: a host fixed by hand passes, and a check run
   twice says the same. A check that exits non-zero with no FAIL line, or prints another line, is a FAIL: a broken check
   refuses rather than passes. One that has not ended in 300 s is stopped and is a FAIL too, and what a check leaves
   running is stopped when it ends. A path a check cannot see, on a dataset not unlocked say, is a WARN, never a FAIL:
   one locked dataset must not refuse every update.
3. **Where it runs.** `gen_build` runs the new base's own, unpacked as its layer-build is, on the host, when the base it
   builds is not the running one (lib.sh's `gen_base` of the booted id): always for tower-update, and for `tower-config
   boot --base` and `edit --base` on another base, `edit`'s check build included: what they build becomes a trial on
   this host, so the host's check applies. A FAIL refuses before the layer is built, with nothing written: gen_build's
   rc 3, a code of its own, so that tower-config's last line names the preflight and not the site, and tower-update
   exits 2 as for any refusal; a WARN line is said and logged, and the build goes on. A build on the running base runs
   none: the host runs that base already.
4. **The trust boundary is unchanged.** tower-update already runs the new base's layer-build as root (R174 item 2), from
   bytes held to its `SHA256SUMS`; the preflight is more code from the same bytes, run the same way, with the running
   base's `sh` and tools.
5. **The bootstrap.** A running base older than R194 has no runner, and its tower-update runs none. `tw deploy` (R193)
   runs it instead: on a host with no `/usr/libexec/toweros/preflight`, after the copy and before tower-update, it
   unpacks the copied base's runner, its checks and its manifest from `rootfs.cpio.zst` into a scratch dir under
   `/var/tmp/toweros`, runs the runner on them and removes the dir; a FAIL ends the deploy with exit 2, nothing
   installed. The first base that carries R194, installed by hand on such a host, is checked by no one: its
   `UPGRADING.md` notes still apply.
6. **The checks it ships.** `R187.sh` holds R187 item 2's rule for every defined guest: each directory above a path its
   definition names, a disk's backing files and its vTPM state dir must let qemu search it, judged by the bits that
   apply to qemu (its owner's when qemu owns it, its group's when kvm is its group, else others'), and no `<seclabel>`
   of model `dac`, or naming no model, may turn relabelling off; a label of another model (the no-op `none` driver's,
   which an old definition may carry) is not judged. BusyBox's `ls` shows no ACL, so a dir qemu reaches by an ACL alone,
   or by a group of its other than kvm, is refused, and the line says how to pass. It does not check what libvirt does
   not label, which R187 item 2 also asks to be qemu's to use: a 9p share's own dir, which qemu must search, read and,
   for a share the guest writes, write (only the dirs above it are judged); a PCI `<rom file=…>`; a `<qemu:commandline>`
   argument. Those stay the operator's to check. A backing chain is read a layer at a time, each image only as the
   format its definition, or the header above it, names, and never a raw one: a raw image is its guest's to write, and
   until 2026-12-28 a header a guest put there could name a directory the check then told the operator to open, a FIFO
   that hung it, or an address root connected to. `ovmf.sh` warns when the new base's `ovmf` package is another version
   than the running one's: a guest with a TPM may then ask for its BitLocker recovery key.
7. **A host-state note ships a check.** An `UPGRADING.md` note that asks the operator to check or change the host before
   an update comes with a check in `preflight.d/` from now on (`CONTRIBUTING.md`); the note stays, for a host that
   updates otherwise.

Cost: an install on another base reads every guest's definition and runs `qemu-img info` on each qcow2 disk image and
the files under it before it builds. A check that fails a host wrongly blocks every update until the base is fixed or
the host made to suit it, and one that passes wrongly is no worse than the note alone was. A check runs with the running
base's tools, so one that needs a newer tool waits, as layer-build does (R174 item 2). The first base that carries R194
is checked through `tw deploy` alone.

## R195: `tower-reboot` stops the guests that do not autostart, then reboots

2026-12-13. A plain `reboot` stops every active guest at once through libvirt-guests (an ACPI shutdown, a 180 s wait,
then a destroy of any guest still up), inside the ~360 s softdog gives a shutdown (design §3.4). A guest that does not
autostart is the operator's own (a desktop with a passed-through GPU, say): it had to be shut down by hand before each
reboot, or it risked that destroy.

1. **What it is.** `tower-reboot [--stop-timeout SECS]`, on the host: every active guest without autostart, in any
   state but shut off, must be off before the host reboots, since libvirt-guests acts on each active one, whatever its
   state. A running one gets one `virsh shutdown`; once none is active, the host reboots, and libvirt-guests stops the
   guests that autostart, in parallel, as before. It stops the running ones by default: it never refuses for one, nor
   asks. `--status` says where it stands, and `--cancel` ends it before the reboot (the guests it stopped stay off).
2. **Detached.** Its worker runs in a session of its own, its stdio `/dev/null`, as tower-config's switch timer does:
   the caller is often an ssh session from a guest of this very host, which ends as that guest stops, and the worker
   must outlive it. The caller returns once the worker has announced itself, a line naming the log.
3. **Never a destroy, nor a wake.** A guest that ignores its shutdown keeps running, and the host does not reboot
   (`not rebooting: G still runs after SECS s`, logged): a destroy cuts the power to that guest's disks and work, which
   the operator decides, not a timeout. A paused or pmsuspended guest is neither shut down nor resumed or woken: a
   pause may be the operator's or a failed disk's (`paused (ioerror)`), and a woken guest would run on where it was
   left. It holds the reboot (`G is STATE: no shutdown sent …` at once, `not rebooting: G is STATE after SECS s` at the
   end), and gets its shutdown if it runs again within SECS: a pause of a moment (a snapshot's, say) does not refuse the
   reboot.
4. **Outside softdog's bound.** The wait, 600 s by default (10 to 3600), comes before the reboot, while the watchdog is
   still fed: libvirt-guests' wait cannot grow, since the whole shutdown must end within softdog's ~360 s, and a guest
   may need longer (an update it installs as it shuts down).
5. **Guarded.** Refused, nothing done, while another tower-reboot is armed, the stick lock is held, a live switch is
   pending or a twin is on the stick; checked again under the stick lock just before the reboot, and that lock held
   until the shutdown ends, so that no stick write is cut by it.
6. **tower-update still never reboots.** An install stays a write the operator follows with a reboot when the guests
   allow, and a `tower-config boot` trial needs the same reboot: one command serves both.

7. **`--hibernate GUEST` (amended 2026-12-14).** A guest the operator names, repeatable, is hibernated across the reboot
   instead of shut down: `virsh dompmsuspend GUEST --target disk` (its kernel writes its RAM to its own swap and powers
   off), and libvirt's autostart starts it after the reboot, its kernel resuming with its sessions (one without
   autostart stays off until started, and then resumes). It is hibernated beside the other stops, autostart or not, and
   the reboot waits until it is shut off, at most 300 s on the uptime: past that,
   `not rebooting: G did not hibernate within 300 s`. A dompmsuspend that fails at once (no guest agent, or one that
   refuses) is the plain path: an autostart guest is left to libvirt-guests, any other gets its shutdown. A name that is
   no defined domain is refused at the arming (rc 2, nothing done); one not running is said, and the plain rules apply.
   The guests are stopped once more after the hibernations ended, for one started meanwhile. When the worker gives up
   without rebooting after it hibernated a guest, it waits for the hibernations still going on and starts each such
   guest again; `--cancel` waits for none, names a guest still going down as left hibernating and starts the others, so
   that they resume instead of staying down: the guests it stopped stay off, but a hibernation is a pause the operator
   did not ask to be a stop.

Cost: a guest that never stops, or stays paused or suspended, blocks the reboot until someone stops it or tower-reboot
runs again once it is off, and a paused one costs the whole wait before its line says so (the log names it at once); a
guest meant to be the host's but left without autostart is stopped before the others rather than with them; and a
worker no terminal sees reports only through its log and `--status`. A hibernation costs the guest a swap area as
large as its RAM and up to 300 s of the reboot's wait, and one that cannot be started again after a give-up stays down.

## R196: `tw deploy --reboot` reboots the host into the new base and waits for its verdict

2026-12-13. Amends R193 item 1. After `tw deploy` the operator still ran the reboot, then watched for the bless by hand
and did the chores that follow it by hand; the update measured that day lost minutes to each step's wait.

1. **What it is.** `tw deploy HOST ID --reboot`, after tower-update's 0: reads the host's boot id and clock, runs
   `tower-reboot` (R195) there, then waits for the verdict of the boot that follows: exit 0 once ID's trial is blessed,
   1 when the host fell back to another base, did not reboot or the wait ran out. `--resume` is the wait alone, with no
   copy, install or reboot: a deploy run from a guest of that host ends when tower-reboot or the reboot stops the guest,
   and its rerun with `--resume` picks the wait up from the boot it finds (from the arming's boot while a tower-reboot
   is armed there; else that boot is judged at once).
2. **How the wait decides.** Every 15 s one ssh session reads the boot id (`/proc/sys/kernel/random/boot_id`),
   `tower-reboot --status`, the booted generation's `TOWEROS_BASE`, tower-health's `boot_trial` and `boot_entries`
   lines, and which of the stick's entries boot base ID (an entry's `linux` line names its base); a session that
   fails is the reboot, never an error. A boot id other than the arming's is a boot that followed it. That boot is
   blessed when its `TOWEROS_BASE` is ID, `boot_trial` says `done` or `none`, and `boot_entries` holds its
   generation's counter-less entry: bless renames a passed trial's entry so, but renames a failed one's `+0`, of which
   `boot_trial` says `done` all the same; `none` with that entry is a generation blessed in an earlier boot, and
   without it an unrenamed trial that bless still judges. Another `TOWEROS_BASE` is a fallback only when no entry that
   boots ID is untried (`<gen>+N.conf`: tries left, none done, as tower-update installs it; the generation's name
   need not be ID's): with one, the host never booted ID's trial, which is not rebooted, the trial pending; with the
   stick's entries unread, neither. Anything else (pending, `?`, a line not read) waits on: a failed trial reboots
   once more, into the fallback, and every poll judges the newest boot. While the arming's boot runs, tower-reboot
   idle with a line logged since the arming that gives up (`not rebooting: …`) ends the wait: not rebooted, the trial
   pending for the next reboot. 30 minutes on (tower-reboot's 10, a reboot, bless's soak of about 9), the outcome is
   unknown, the last state seen said; `--resume` waits again.
3. **The fork's hook.** On a bless, `tw deploy` calls `AFTER_BLESS(host, bid, root)` when the fork's `local.py`
   defines it (`tools/towerdev/extension.py` lists it): the chores a site does after each update. Its non-0, or an
   exception, ends the deploy with exit 1, said with the traceback's last line; the base stays blessed.
4. **Exit codes.** The form without `--reboot` exits as R193 item 5 says, unchanged; only its closing line's words
   changed (it names `tower-reboot` and `--reboot`), so no caller needs a note. With `--reboot`, tower-reboot's
   refusal, or a running base with none (one older than R195), exits 2 with the base installed: the reboot step wrote
   nothing, as R186's 2 means, but the install before it did, and deploy says so. 1 also covers tower-reboot's other
   codes (its worker may run all the same: `--resume`), and 130 an interrupt, said by how far it got: nothing armed,
   tower-reboot running, or the reboot armed (it goes on); in the hook, the base blessed.
5. **`--hibernate GUEST`** (repeatable, only with `--reboot`, else the usage and exit 2) is passed to the host's
   `tower-reboot` (R195 item 7), each name shell-quoted; `--resume` takes none.
6. **Host side unchanged.** The wait only reads the host: `cat`, `date`, `grep`, `sed`, tower-health and `tower-reboot
   --status`. What it sends is built from the validated id and `TD_ROOT`, and a boot id the host gave, held to a boot
   id's form.

Cost: the verdict rests on tower-health's `boot_trial` and `boot_entries` lines, the entry text and bless's renames,
contracts that change only with a note. A wait longer than 30 minutes (a `--stop-timeout` above the default, a slow
guest) ends as unknown, and `--resume` takes it up. A trial that failed before sd-boot could count it keeps its
untried name (R184's bound, a stick not read in time): deploy then says the trial was not booted, where it failed, and
the host's own lines tell the two apart. A hook that fails leaves its chores to the operator.

## R197: a build keeps no stick of its own

2026-12-17. The image stage writes `out/<id>/stick.img` with `build/mkstick.sh`, a stick of the build with no seed
(sparse, some 0.24 GB on disk: the base it carries), whose layout the check stage's class 12 holds to the build's files.
Nothing reads it after that: `build/provision.sh` makes every stick an operator flashes, `tw boot-test` provisions its
own, and no tool deploys it. Nothing prunes `out/` (R175), so every build kept a quarter of a GB that nobody read.

`tw build` now removes it once the check stage passes, on the host (the check stage mounts `out/<id>/` read-only). A
build whose image or check stage fails keeps it with the rest of its quarantined `out/<id>/`, for a look. A stick the
build cannot remove is said in its log and fails nothing. `tests/check-neg.test.sh`, which runs `check.sh` on a real
build, makes the stick class 12 reads with the tree's `mkstick.sh` when the build kept none.

Cost: the stick a passing build checked is gone; `mkstick.sh` makes the same layout again from `out/<id>/`'s files
(design §2.8), and `provision.sh` makes one to flash. A tool that read `out/<id>/stick.img` finds none; it was never a
stick to flash, having no seed.

## R198: `tw stage-inputs` keeps no result store

2026-12-17. Amends R175 item 5. `tw stage-inputs lookup` and `record`, and the store they shared, `SI_STORE`, are
removed. They were the store of a CI runner that looked a stage's key up before it ran the stage and recorded the
verdict after; that runner was the one fork's, retired with the pipeline R175 names, and nothing else called them:
`tw test --changed` keeps its own passing keys, and `tw boot-test` its own passes.

1. **What is left.** `tw stage-inputs` is the input sets and their keys: `in`, `members`, `list`, `diff` and `hash`,
   with the sets, the keys, the exit codes and `SI_REPO` unchanged.
2. **A caller of the two.** `lookup` and `record` exit 2 with the usage, as an unknown command does. A runner that
   takes 2 for "run the stage", as the usage says of every 2, runs every stage and stores nothing.

Cost: a runner that reused verdicts through the store keeps them itself, keyed by `tw stage-inputs hash`, whose keys
are those the store held.

## R199: vm-backup replicates a filesystem too

2026-12-23. `tower-vm-backup` took a zvol alone and refused every other dataset, so a VM whose disk is an image file had
no replica, and a refusal writes no result line: nothing said that the VM in use was the one not covered.

SRC may now be the filesystem that holds the image file: the same `bk-` snapshots, raw stream, retention and result
line. Its replica is received `canmount=noauto`, so an import never mounts it over anything and a file can still be
taken from it by hand. Only the dataset named is sent, never one under it, and each needs its own `replica` line.

Cost: a whole filesystem goes, whatever else it holds, and a file rewritten in place costs its changed records (128 KiB
by default) in each snapshot, against a zvol's smaller blocks.

## R200: a shutdown ends the judging of a trial

2026-12-26. bless judges a trial about ten minutes into its boot. A reboot begun shortly before that stopped the guests
that autostart, bless found them down, and it marked a healthy trial bad: the next boot fell back.

1. **A shutdown holds the judges.** `toweros-deadline`, the first thing every shutdown runs, sets `/run/toweros.hold`,
   which bless and the backstop already honour as the operator's own hold.
2. **`tower-reboot` refuses on an unjudged trial**, with exit 2. It waits for guests, up to 10 minutes, before the
   shutdown begins, so item 1 would come too late for it. A plain `reboot` still works at any time.

Cost: a trial cut off so spends one of its three tries. A `tower-reboot` in a trial's first ten minutes has to be run
again. With no watchdog daemon running, nothing bounds the shutdown of a trial, as nothing bounds any other.

## R201: an unrenamed trial's boots are bounded

2026-12-26. Supersedes R184 item 2 in part. sd-boot counts a trial's tries by renaming its entry on the stick. When the
rename fails, or never reaches the medium (a stick that drops its writes), every boot finds the same tries again.
towerOS then does the counting, but only bless and the backstop did it, minutes into the boot: a trial that panicked
before that booted for ever, with a good generation beside it.

1. **Each boot counts.** `toweros-early` counts every boot of such a trial in `TowerOSEarlyFails`, once it has read the
   stick. After three with no verdict, the next one boots the newest other blessed generation once. bless deletes the
   count when it keeps the trial.
2. **A lost rename is seen.** A trial whose counted name is not on the stick, but whose old one is, is such a trial too.
3. **Before the stick is read** nothing can tell a lost rename from a real one, so there every early failure of a trial
   counts, and the third in a row boots the next entry once: the one sd-boot takes next itself when it did count.

Cost: an efivar write at each such boot, and at each early failure of a trial before the stick. A healthy unrenamed
trial rebooted three times before its verdict falls back once.

## R202: the stick is written in an order a power cut cannot turn into damage

2026-12-26. The stick is vfat, which has no journal. A cut in the middle of a write could leave a name on clusters that
the FAT counts as free. The next writer to meet it got a FAT error, on which the kernel sets the stick read-only, and
every later install failed until someone repaired the stick on another computer.

1. **Names and clusters in order.** Every removal, new directory and small file is written with the stick mounted
   `sync` meanwhile (`stick_ordered`): a name goes before its clusters are freed, and comes after they are taken.
2. **A rename over a file** holds the old one open until the rename is on the stick (`stick_mv`).
3. **Renames and a base's copy stay `async`.** `sync` would write a rename's two names apart, a twin, and a base
   cluster by cluster, for minutes.
4. **What is left open is contained.** A cut in a base's copy can still damage its own `.tmp`. `tower-config edit`
   refuses while one is there, as it could be given those free clusters, and the next install clears it, at worst after
   failing once or twice.
5. **Damage is said.** A writer that finds the stick set read-only says so, with the way out; `tower-stick-check`
   reports `unread` for a name it cannot read; an edit's leftover that may be its file's only text is never pruned.

Measured on linux 6.18 in a VM killed amid its writes: 21 of 315 cuts damaged the stick before, none of 283 after, a
base's copy aside.

Cost: pruning a 220 MB base takes about 1000 writes instead of 8. After a cut install, an edit waits until an install
has run.

## R203: a wrong clock breaks neither the replicas nor their report

2026-12-26. `tower-vm-backup` ordered its snapshots by the time stamp in their names, and tower-health took the result
line with the latest time. After one night with the clock wrong, every later replica could fail until someone repaired
it by hand, and tower-health could go on showing the good result dated in the future.

1. **The pool orders the snapshots** (`createtxg`), on both sides; the stamp is a name only.
2. **No stamp is given twice.** A run whose stamp either side already has waits up to 10 seconds for the next one, then
   refuses (exit 2).
3. **A result dated after the host's clock** counts only when its source has no other. The format is unchanged.

Cost: with the clock hours or days behind, tower-health shows an older result until NTP sets it.

## R204: a build's version directory gets its name once its check has passed

2026-12-26. A build that fails its check is quarantined: its `SHA256SUMS` is renamed, so that nothing installs it. That
takes a live process to do it, and one ended by a closed terminal, a `kill -9` or a crash of the box left an unchecked
version directory that `provision.sh` and `tw deploy` took for a good one.

The directory is now written as `out/<id>/unchecked/<id>/` and becomes `out/<id>/toweros/<id>/` only once the check
stage has passed. A closed terminal stops the build and quarantines it, as Ctrl-C does; `nohup` still protects it. The
quarantine stays, for a copy made by hand.

Cost: a build that did not pass is looked for in `unchecked/`, and its `toweros/` is empty. After a `kill -9` the
unchecked directory still has valid sums: do not copy it by hand.

## R205: an ssh key sshd cannot read is refused

2026-12-27. `key` took any line that looked like a key. One in quotes, cut short in a paste, of a type sshd does not
know or with a blank among its options built, booted and was blessed, and then nobody could log in over ssh.

1. **The key is decoded**, on the build box and on the host alike: a type the image's sshd takes, and a body that holds
   exactly that type's fields. Options are names, or names with a value in double quotes, joined by commas with no blank
   between them; spare commas pass, as in sshd.
2. **The refusal says what to do**: drop the quotes, paste the whole line.
3. **`pubkey` has the same rule**, with no options.

Cost: a type a later OpenSSH adds is refused until site.sh lists it. A key altered into another well-formed one still
passes, and so does an option name or value sshd refuses: neither is checked.

## R206: panics leave records again, and the stick may be on any USB port

2026-12-27. From linux 6.18.69 efi_pstore's `pstore_disable` is read-only, so toweros-early's write of it failed: a
panic left no record in the firmware's variables, one kernel line said so, and the boot test passed. And the initramfs
carried the xHCI driver alone: a machine or a VM with its stick on an older USB controller never found it.

1. **toweros-early loads efi_pstore again** with `pstore_disable=0` when its write is refused, and says it is enabled
   only when pstore names it as the backend. Where pstore has another already (`erst`, on firmware with ACPI ERST), that
   one keeps the panics, and toweros-early says so. A failure is logged and never stops the boot. Nothing else may set
   the option: on a kernel before 6.18.69, setting it at the load loses the records.
2. **The boot test fails** when a boot's console lacks that line.
3. **The initramfs has the EHCI, UHCI, OHCI and Renesas xHCI drivers**, loaded after vfio-pci, so a controller passed
   through is still the guest's. bless takes each of them for `usb-bdf`.
4. **The stick is on USB, and nothing else.** No disk controller's driver is added: the host would claim controllers
   that are a guest's or a pool's before the site has a say. A stick on SATA, NVMe or virtio is not found, and
   toweros-early says why.
5. **The boot test hands `TOWEROS_BUILDER_DRIFT` to its builds**, and still drops every other `TOWEROS_*` variable.

Cost: 180 KB more in the initramfs. The four drivers are loaded by name, which no `[kernel] blacklist` line stops.

## R207: the host leaves the LVM inside its VMs' disks alone

2026-12-27. The image has LVM, which libvirt needs, and its udev rule activates every complete volume group it sees. A
VM's disk is a zvol whose partitions the host sees, so a guest installed on LVM, as several installers do by default,
had its volume groups activated on the host: at each import, and whenever the VM let go of its disk. `zfs destroy` of
the disk and `zpool export` then failed as busy, and activating a mirrored volume wrote to the guest's disk.

The base ships its own `/etc/lvm/lvm.conf`, whose `global_filter` rejects every zvol. A site may lay its own, but the
base's `global_filter` line stays as it is and comes first in it, but for comments, since LVM ignores it inside another
section; and nothing else in `/etc/lvm/*.conf` sets `global_filter`: LVM takes a device when any of its names matches
an accept pattern, and a zvol has names under `/dev/disk/` too. A site's own patterns go in `devices/filter`, best in
`/etc/lvm/lvmlocal.conf`. LVM on the host's real disks works as before.

Cost: the host cannot use LVM on a zvol of its own, nor look into a guest's volume groups without overriding the filter
for that command. The check compares the line, not its meaning, so it also refuses another spelling of the same filter.
A whole disk given to a guest, and a disk image attached as a loop device, are not covered.

## R208: no trial is written without the nvme pool

2026-12-27. bless wants the pool `nvme` and the state datasets under `nvme/sys` mounted, so a trial written before
`tower-init` could only fail. On a first boot with a wrong address, an admin corrected `site/`, booted the trial and
had the network back; ten minutes later the host rebooted by itself into the wrong address, out of reach.

1. **`tower-config boot` and `tower-update` refuse** (exit 2, nothing written) while no pool `nvme` is imported or it
   lacks `nvme/sys/log`, the last dataset `tower-init` makes on every host, and say the order: `tower-init`, the same
   command again, then the reboot. On a machine set up before, `zpool import -N nvme` takes `tower-init`'s place.
2. **A pool that is there but does not answer refuses nothing** (suspended, its disks gone for a while): the reboot may
   import it whole, and the trial then passes.
3. **`tower-config boot --dry-run` refuses too:** it says what `boot` would do.
4. **`edit` and `switch` still work.** A switch kept without the pool says, before its last line, what its trial needs
   before the reboot.

Cost: the first correction that takes a reboot, the network's among them, waits for the pools. Passthrough `ids` that
also match the host's nvme disks cannot be corrected on the host: they take a new stick (`docs/operations.md`).

## R209: one pool can be made alone, and another pool is imported when its section says so

2026-12-28. tower-init refused while any pool of the two existed, so a dead `nvme` could not be made again beside the
`hdd` that held its replicas, and a host set up without `hdd` could not add it. It made pools on disks without a
`/dev/disk/by-id` link, which no later boot found. And a `[pool NAME]` besides the two was accepted, scrubbed by cron
and never imported, with no word of it.

1. **tower-init looks at the pools it is asked for alone.** `--nvme` goes whatever `hdd` is, `--hdd` once `nvme` is
   imported. A pool that exists is still never made again, and one not asked for is never written to.
2. **A disk the boot could not find is refused**: one without a by-id link, as a VM's disk without a serial.
3. **After a failure it prints what undoes that run**, of the pool it was making alone. Of a pool found cut short it
   names `zpool destroy` only when nothing but its own empty datasets is on it.
4. **`import = yes` in a `[pool NAME]` has every boot import that pool**, after `hdd`, by id, one command each. Without
   the key nothing is imported and the build says so: the disk may be a guest's, and an update must not make the host a
   second writer. `import = no` silences it. The key is refused on `nvme` and `hdd`. The names go in
   `/etc/toweros/import-pools`; `/etc/toweros/pools` keeps its format.
5. **An import is never forced.** A pool that a system with a hostid used last and did not export stays out until the
   operator imports it once by hand.
6. **A dataset that would mount over the running system is skipped** and logged: `/`, `/mnt`, a system directory, a path
   in nvme or hdd. So the base's own steps mount the datasets of `nvme` and `hdd` alone (`zfs mount -R`), not every
   imported pool's.
7. **samba and nfs start after these imports**, and still need `hdd` alone. samba waits 120 s at most. nfs, whose start
   runs a zfs command, is started once zfs answers: started behind an import that hangs it would only stay starting, and
   hold up a shutdown until the watchdog's reset.

Cost: nothing stops an owner from writing `yes` for a pool whose disk a guest gets, and both then write to it. A disk
that hangs, and does not fail, blocks the host's zpool and zfs commands while the import lasts: nfs waits for the disk,
and bless's pool check does too, which can cost a trial. `zfs mount -a` by hand still mounts a skipped dataset.

## R210: a trial that passed is not rebooted for its stick, and L7 asks for sshd itself

2026-12-28. Four ways in which bless and early judged a boot wrongly. A trial that had passed was rebooted when the
stick refused bless's write, onto the stick that had just failed; with its writes failing, sd-boot started nothing, over
and over. A write whose sync failed was reported as a bless. L7 wanted a listener on port 22, whoever's. A trial with
two counted names was never judged.

1. **A stick that refuses the bless of a trial that passed reboots nothing.** The remount rw, the rename or its sync
   fails: bless puts the stick back read-only, writes bless-done, says "not blessed" with the reason and the way out,
   records the verdict `stick-refused`, and starts `tower-stick-check`, as it does for a twin (R178 item 3). The host
   runs on unblessed: replace the stick before the next reboot. When no write was tried (the entry gone, as from an
   unplugged stick, or the check for twins cut short) the end is the same, with the verdict `not-renamed`, and the line
   does not ask for a new stick. tower-health's `boot_trial` stays `pending`, or `?` when the stick is gone. Of an
   unrenamed trial it says `none`, or `done` when sd-boot's rename was lost, and `boot_entries` tells: the running id
   has no blessed entry.
2. **The backstop is disarmed before that write,** once the trial has passed and bless holds the stick lock: a stick may
   take minutes to fail one. bless says so first, as a write that hangs lets it say nothing more.
3. **L7 is sshd's own listener** on the host's address, at any port. Another service on sshd's port does not pass for
   it. netstat gives the PID and `/proc/PID/comm` the name (`sshd`, `sshd.pam`, `sshd.krb5`): netstat's own name comes
   from the process title, where any path among sshd's arguments takes its place.
4. **Two counted names of one id are a trial.** A power cut inside sd-boot's countdown rename leaves both, and sd-boot
   can then rename neither. early takes the one sd-boot booted and treats it as an unrenamed trial (R201): judged, and
   given up after three boots in a row without a verdict.
5. **A boot that passed ends early's count** (R201), also when a twin or the stick kept it from being blessed.

Cost: an update on a failing stick stays unblessed until the stick is replaced, and the generation before may come back
at a later boot. A write that hangs for good leaves the host up, with the line of item 2 the last one of bless. Hung in
the remount, `boot_trial` says `pending`; hung in the sync it says `done`, as the rename is in memory already, so a
monitor and `tw deploy --reboot` read the trial as blessed, for minutes too on a stick that is slow to fail.
`tower-reboot` refuses meanwhile, and a plain `reboot` works. With two ports in `sshd_config`, one that sshd could not
bind goes unnoticed. An ssh server whose program has another name fails L7, where any listener on port 22 passed. Items
4 and 5 replace two sentences of R178's Cost: an unrenamed trial can have two entry files, and its rename then meets a
twin; and with two entry files early now marks the trial, so it no longer runs on unjudged.

## R211: a layer whose smartd.conf smartd cannot read is refused

2026-12-28. One word that smartd does not know in one `device` line is a fatal error of the whole file, and `-q never`,
which keeps smartd up when a disk is absent, kept it up then too: the service showed started, no disk was watched, and
only the log said so.

1. **The smartd module's checks have the root's own smartd read the file,** on the build box and on the host, and refuse
   the layer, naming the line and smartd's reason. No disk is opened: smartd is stopped at a last line it cannot read,
   before it goes on to the disks.
2. **A list that names no disk, and DEVICESCAN wherever smartd would see it,** are refused too.
3. **A smartd that does not show where it stops reading** gives a NOTE, and the file is not judged: a reworded message
   of a later smartd must not refuse every site.

Cost: a site that built before may be refused, one whose disks were not being watched. An absent disk or an unknown `-d`
type is still only logged.

## R212: a layer build counts what the ZFS cache gives back

2026-12-28. `tower-config` and `tower-update` build in RAM and wanted 1 GiB of `MemAvailable`, which leaves out the ZFS
cache. The cache fills what the guests leave, so a small host refused every change and update once it had run for a
while.

1. **What the cache can give back counts:** its size over its own floor, and never more than it can evict at that
   moment.
2. **128 MiB must be available before that.** The cache gives back only once memory is short, and an OOM kill meanwhile
   would take a guest. A build takes 562 MiB, some 630 beside a busy guest. In a VM of 3 GB with guests and a full
   cache, more than thirty builds began with 57 to 740 MiB available and none caused a kill. Real hosts of 8, 16 and 64
   GB were not measured.
3. **The refusal says which is missing,** and for the cache the command that lowers it: `[zfs] arc-max` takes a build
   itself. The command ends with a `zpool sync`, as ZFS shrinks the cache only when a pool is next used.

Cost: a small host whose cache leaves less than 128 MiB is still refused until the cache is lowered. If the cache of
some host answers more slowly than the one measured, a build there could cost a guest.

## R213: a replica runs after the one above it, and none is made in the clear under an encrypted one

2026-12-28. With a VM's disk listed before the filesystem above it, `tower-vm-backup` made that filesystem's target as a
plain dataset to put the disk's replica in, and the filesystem's own replica was then refused every night, with only a
log line to say so.

1. **The module orders its line:** as the site lists them, but a DST after any DST above it. A site's own crontab is not
   reordered or refused.
2. **Under a filesystem's replica** a missing parent is made `canmount=off`: mounted, it kept the replica from being
   unmounted.
3. **No replica of an unencrypted disk is made in the clear under an encrypted dataset.** It takes the key above it, or
   fails, as before; in the empty parent that the tool itself makes there for an encrypted disk's replica
   (`encryption=off`, `readonly=on`) it is refused. A rule that allowed it would have to know what was encrypted there
   before, and nothing on the host tells. The exception is a dataset that somebody made there by hand with
   `encryption=off` and that is not read-only, as on a pool whose root is encrypted: that is their choice, and a replica
   goes there as before. A replica that is there already goes on.
4. **The log names the way out** of a target that takes nothing: the plain dataset above, a disk rolled back past its
   replica, an encrypted dataset above. The tool never forces, renames or destroys a target. The result line is
   unchanged.
5. **The build refuses a crontab with Windows line endings** when the module is on: cron hands the carriage return to
   the last command of the line, and with one on `SHELL=` runs nothing.

Cost: an unencrypted disk cannot be replicated under an encrypted filesystem's replica, nor in a read-only
`encryption=off` dataset under an encrypted one. It needs a DST elsewhere.

## R214: the site checks refuse what a stick or a host could only fail on

2026-12-28. Some site lines passed every check and failed later, with a message that named nothing, or with none.

1. **`[zfs] arc-max` and `arc-min` are numbers of bytes with no 0 before them,** at most 2^64 - 1. The zfs module does
   not load with `08589934592`, so the host boots with no pool, and reads `010` as octal, 8.
2. **A vm-backup `replica` that fails every night is refused:** a second SRC to one DST, and a SRC that is its own DST.
   A SRC with two DSTs, a DST under its SRC and a line given twice work, so they get a `layer: NOTE` instead.
3. **A file name the stick's FAT cannot hold is refused by name,** on the build box and on a host. What the build's FAT
   tools alone cannot write is refused by the build only, as a host's stick may hold it: two names that differ in their
   case alone by the preflight, `con` or `é` by `mkstick.sh`.
4. **A NOTE names each site file under a state dataset's mountpoint:** the dataset hides it from the first boot on. A
   layer built on a host says the NOTEs that only the build box said.
5. **A scrub line is found whatever its blanks,** and refused with a carriage return at its end: cron would scrub a pool
   of another name.

Cost: a dataset whose name ends in a blank can no longer be a replica's SRC, and a site whose arc size had a 0 before
it, and booted with a wrong one, must correct it.
