# Sites: describing your machine to towerOS

A towerOS image has two parts. The base is the same for everyone. Your site is the other part: your host name,
address, NICs, keys, disks and the optional features you want. You write the site as a directory under `sites/`. The
build makes a layer of it, which boots over the base, and checks the two together.

This file is the whole reference for a site. It covers the `system.conf` file, the upstream modules, and the files a
site may add of its own.

Your site lives in your own private copy of this repository, which adds paths and never edits upstream's: your
`sites/<name>/`, and anything else of your own. Taking an update from upstream is then a merge that never conflicts
(the top-level README, sections 1 and 6). Copy the template rather than editing `sites/example/` in place: the
template is upstream's file, and your merge would conflict when upstream changes it.

After the first stick, the site lives on the stick. `provision.sh` copies your `sites/<name>/` to the stick's
`site/`, and from then on that copy is your machine's configuration: you change it on the machine with `tower-config
edit` and `tower-config boot` (or `tower-config switch`, which applies a change live), and `tower-update` builds it
onto every new base (the top-level README, sections 6 and 7). Your `sites/<name>/` is where the first stick started;
to keep a history, copy the machine's site back into it and commit it (README, section 7). This reference holds for
both copies: the machine builds its layer with the base's own layer builder and the same checks, and refuses a site with
the same lines as the build. A few checks only the build box can make: a file whose exec bit no `perms` line keeps (the
stick's FAT shows no modes, see [perms](#perms)), a file that git ignores, a name that the build's own FAT tools cannot
write ([Limits on what a site may change](#limits-on-what-a-site-may-change)), and the bootstrap modules against the
modloop (a site may not change `/lib/modules/`).

## Contents

1. [Start here](#start-here)
2. [What a site directory holds](#what-a-site-directory-holds)
3. [The grammar of system.conf](#the-grammar-of-systemconf)
4. [Value types](#value-types)
5. [Sections and keys](#sections-and-keys)
6. [Upstream modules](#upstream-modules)
7. [A site's own files](#a-sites-own-files)
8. [Writing a module](#writing-a-module)
9. [What towerOS cannot do yet](#what-toweros-cannot-do-yet)

## Start here

1. Copy the example: `cp -r sites/example sites/<name>`.
2. Edit `sites/<name>/system.conf`. Set the host name, the address, the router, the MAC of your NIC and your SSH
   public key (the example has none: root then logs in on the console only, and the build prints a NOTE). The example
   uses addresses reserved for documentation (RFC 5737); replace every one.
3. Commit the site: `git add sites/<name>` and `git commit`. The build refuses a tree with uncommitted changes, and
   it builds the committed tree only.
4. Build: `sh build.sh --site <name>`.
5. Make the stick and boot it (the top-level README, sections 4 and 5). Later changes are made on the machine
   (section 7 there).

The build validates `system.conf` first, before it takes a build id or fetches anything. It stops with one line per
problem, each naming the section and the key, and with the refusals of
[What towerOS cannot do yet](#what-toweros-cannot-do-yet). After the layer is built it runs the checks
(see [Writing a module](#writing-a-module)). A failed check prints `check: FAIL ...` and the build ends with nothing
written.

The test suites (`tools/tw test`) test the base against the template and a full site of made-up values
(`tests/fixtures/sites/full/`); they need nothing of yours. Your site is checked by every build of it: the layer's
checks, each enabled module's and your own `checks.sh`.

Read the top-level README for the rest of the install: the build host, the seed and the stick, the first boot,
updates and changing the configuration on the machine.

## What a site directory holds

Only `system.conf` is required.

| Path in `sites/<name>/` | What it is |
|---|---|
| `system.conf` | The site's facts. See [The grammar](#the-grammar-of-systemconf). |
| `rootfs/` | Files laid over the image, as an overlay. See [A site's own files](#a-sites-own-files). |
| `perms` | Modes to set after `rootfs/` is laid, one `MODE PATH` per line. |
| `modules/<name>/` | Your own modules, in the same format as the upstream ones. |
| `checks.sh` | Your own checks of the built root. |

The whole directory is copied into the image as `/etc/toweros/site/`, and a hash of its files goes into the layer
manifest. Keep secrets out of it: keys in `system.conf` must be public keys. A symbolic link anywhere in the site
directory is refused, because the copy inside the image would not keep it.

## The grammar of system.conf

A file is a list of sections. A section is a header line followed by `key = value` lines.

```
# a comment, on its own line
[host]
name = toweros
dns = 192.0.2.53
dns = 192.0.2.54

[nic lan0]
mac = 02:00:00:00:00:01
```

| Rule | Detail |
|---|---|
| Header | `[kind]` for a section that exists once, `[kind name]` for one of a kind. Nothing else may follow the `]`. |
| Kind | Lowercase letters, digits and `-`, starting with a letter. |
| Instance name | Letters, digits and `. _ @ : / * -`. Each kind restricts it further (see the table in [Sections and keys](#sections-and-keys)). |
| Key | Lowercase letters, digits and `-`, starting with a letter. |
| Value | Everything after the first `=`, with the blanks around it removed. It may hold `=`, `#`, quotes and commas. It may not be empty and may not hold a tab. |
| Comments | A line whose first non-blank character is `#`. A `#` after a value is part of the value. |
| Blank lines | Ignored. |
| Repeated key | A key marked `list` below is given once per item, one line each, in order. Any other key given twice is refused. |
| Repeated section | Refused. |
| Line endings | Unix ones (LF): a Windows line ending (CR LF) is refused, naming the file. A UTF-8 byte-order mark at the start and a missing final newline are accepted. |
| Order | Sections may come in any order. A key must follow a header. |

The parser's errors look like `sysconf: system.conf:12: not 'key = value'`. The validator's look like
`system.conf: [host] ip4: missing (required)`. Both name the file and the place. The validator reports:

- `unknown section`
- `unknown key`
- `missing (required)`
- `given twice`
- `'VALUE' is not TYPE`
- `bad name 'NAME'`

## Value types

Every key has a type. A value that does not match is refused with `'VALUE' is not TYPE`; for an ssh key, a number of
bytes and a replica's blanks the line goes on to say what is wrong with it. All hexadecimal is lowercase.

| Type | Accepts | Example |
|---|---|---|
| `hostname` | 1 to 63 lowercase letters, digits and `-`; it may not start or end with `-`. | `toweros` |
| `ip4` | A dotted IPv4 address, each part 0 to 255 with no leading zeros. | `192.0.2.1` |
| `ip4cidr` | An IPv4 address, `/` and a prefix length 0 to 32. | `192.0.2.10/24` |
| `ip4cidr-or-dhcp` | `dhcp`, or an `ip4cidr`. | `192.0.2.10/24` |
| `mac` | Six lowercase hex pairs separated by `:`. | `02:00:00:00:00:01` |
| `tz` | A zone name from the image's zoneinfo: segments of letters, digits and `_ + -` joined by `/`. A name the image has no file for is refused at build time. | `America/Sao_Paulo` |
| `enum:a,b` | Exactly one of the listed words. | `a` |
| `words` | One or more words separated by single spaces. | `ahci xhci_pci` |
| `uint` | Digits only. | `60` |
| `bytes` | A number of bytes: digits only, with no 0 before it (the kernel would read it as octal, or refuse it), at most 18446744073709551615. | `4294967296` |
| `pciids` | One or more `vendor:device` pairs, four lowercase hex digits each, separated by single spaces. | `ffff:0001 ffff:0002` |
| `bdfs` | One or more PCI addresses `domain:bus:slot.function`, separated by single spaces. | `0000:03:00.0 0000:03:00.1` |
| `bdf` | One PCI address. The function is 0 to 7. | `0000:02:00.0` |
| `zfsopt` | `zfs_` and a name of lowercase letters, digits and `_`, then `=` and digits. | `zfs_prefetch_disable=1` |
| `day` | A day of the month, 1 to 28. | `15` |
| `path` | Starts with `/`. | `/home/admin` |
| `text` | Any non-empty value. | `mirror disk-a disk-b` |
| `authkey` | Exactly one public key, the whole line of its `.pub` file, with no quotes around it: a type sshd takes (`ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`, `sk-ssh-ed25519@openssh.com` or `sk-ecdsa-sha2-nistp256@openssh.com`), its base64 body, which must decode to a whole key of that type, and an optional comment. Options may stand before the type, joined by commas with no blank between them and each value in double quotes: `from="192.0.2.0/24",restrict`. The names and values of the options are not checked, and sshd refuses a key with one it does not know (`form="..."`) or cannot use (`from="A, B"`, with a blank). | `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKeyExampleKeyExampleKeyExampleKeyExa you@example` |
| `pubkey` | Exactly one public key alone: a type, its body and an optional comment, as for `authkey`. No options before the type, and the comment may not hold `"`, `$`, `` ` `` or `\`. | `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleHubKeyExampleHubKeyExampleHubKeyExa0 hub` |
| `addrport` | An IPv4 address, `:` and a port 1 to 65535. | `192.0.2.20:45876` |
| `account` | A user name (lowercase letters, digits, `_` and `-`, up to 32, not starting with a digit or `-`), `:` and a numeric uid. | `share:1001` |
| `dataset` | A ZFS dataset name with at least one `/`. | `pool/vms/disk0` |
| `replica` | Two datasets joined by ` -> `, with one blank on each side. Only a name after the first `/` may hold a space. | `pool/vms/Disk 1 -> backup/vms/Disk 1` |

## Sections and keys

`[host]` is required. Every other section may be left out. Each key shows whether it is `required` or `optional`,
and `one` (given once) or `list` (repeat the line).

| Section | Instance name rule |
|---|---|
| `[host]`, `[kernel]`, `[passthrough]`, `[zfs]` | none: one of each |
| `[nic NAME]`, `[bridge NAME]` | a lowercase letter, then up to 14 lowercase letters or digits |
| `[pool NAME]` | a lowercase letter, then lowercase letters, digits, `_`, `.` or `-` |
| `[user NAME]` | a lowercase letter or `_`, then up to 31 of lowercase letters, digits, `_` or `-` |
| `[module NAME]` | a lowercase letter, then lowercase letters, digits or `-`; it must name an upstream module or one in `sites/<name>/modules/` |

### [host]

The machine itself. Required.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `name` | required | one | `hostname` | none | Written to `/etc/hostname` and to `/etc/hosts` next to the address. |
| `ip4` | required | one | `ip4cidr-or-dhcp` | none | The address and prefix of the network interface (the bridge, or the first NIC when there is no bridge). `dhcp` is valid for the schema, but the build currently refuses it. |
| `gw4` | optional in the schema, currently required | one | `ip4` | none | The router: the default route goes through it. Without it the build is refused with `check: FAIL layer: [host] gw4: required in this release: bless's arping needs the gateway`. |
| `dns` | optional | list | `ip4` | none | One `nameserver` line each in `/etc/resolv.conf`. With none, the file is not written, and with a static `ip4` (the only kind currently taken) nothing else writes it: the machine resolves no names, and gets no time either, since chrony's servers are host names (NTS ones, whose key exchange also needs the answer of a resolver). Give at least one. |
| `timezone` | optional | one | `tz` | `UTC` | Sets `/etc/localtime`. |

Also written from `[host]` and `[passthrough]`: `/etc/toweros/host.conf`. It holds the facts the boot-time health
check (bless) judges a trial boot by, `HOST_IP4`, `HOST_GW4` (the router), `VFIO_BDFS` and `HOST_USB_BDF`. bless has no
facts of its own: without this file its L3, L4, L6, L7 and S1 checks fail with `no host.conf`.

### [nic NAME]

A network card, named by its MAC. One section per card.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `mac` | required | one | `mac` | none | A udev rule renames the card with this address to `NAME` when it appears. |

### [bridge NAME]

A network bridge over one or more cards. When the site has a bridge, the host's address goes on it. Only one
`[bridge]` is allowed.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `ports` | required | one | `words` | none | The names of the `[nic]` sections that are the bridge's ports, separated by spaces. Written as `bridge-ports`. |

### [kernel]

Optional.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `cmdline` | optional | one | `words` | none | Extra kernel command-line words, for example Intel's IOMMU switch (`intel_iommu=on`; AMD's IOMMU is on once the firmware's setting is) and CPU isolation. They go first on the image's boot command line (its `cmdline` file), before the base's own words. |
| `blacklist` | optional | one | `words` | none | Kernel modules to keep from loading: one `blacklist WORD` line each in `/etc/modprobe.d/site.conf`. It does not hold for a module the base loads by name at boot (`/usr/share/toweros/bootstrap-modules`), the USB host controllers' drivers among them: a controller for a guest goes in `[passthrough] ids`. |

The CPUs run at the `performance` governor, which favours speed over idle power. A word here cannot change that: the
base's own `cpufreq.default_governor=performance` comes after yours, and the kernel keeps the last. To use another, one
that a CPU's `scaling_available_governors` lists, write its name into each
`/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor` at every boot. For that, a module of yours with `[service
local]` and `runlevel = default` starts the base's `local` service, which runs a file of yours as
`/etc/local.d/governor.start`, once a [perms](#perms) line makes it executable (`0755 /etc/local.d/governor.start`).

### [passthrough]

Devices handed to virtual machines. Optional.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `ids` | optional | one | `pciids` | none | Bound to `vfio-pci` at boot: `options vfio-pci ids=...` in `/etc/modprobe.d/site.conf`. |
| `bdfs` | optional | one | `bdfs` | none | The PCI addresses the health check expects to find on `vfio-pci` after boot. Only `ids` binds devices to `vfio-pci`, so `bdfs` without `ids` is refused (see [What towerOS cannot do yet](#what-toweros-cannot-do-yet)). |
| `usb-bdf` | optional | one | `bdf` | none | The PCI address of the USB controller the health check expects on the host's own driver, of any kind (xHCI, EHCI, UHCI, OHCI). |

### [zfs]

ZFS module parameters. Optional. The section writes `/etc/modprobe.d/zfs.conf` as one `options zfs ...` line.
Without `[zfs]`, or with no key in it, the file is not written.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `arc-max` | optional | one | `bytes` | none | Becomes `zfs_arc_max=VALUE`, in bytes: the most RAM the ZFS cache takes. |
| `arc-min` | optional | one | `bytes` | none | Becomes `zfs_arc_min=VALUE`, in bytes. |
| `option` | optional | list | `zfsopt` | none | Each value is copied as it is, for example `zfs_prefetch_disable=1`. |

### [pool NAME]

A ZFS pool. Optional. All of its keys are optional, so `[pool NAME]` alone is valid.

Every boot imports `nvme` and `hdd`, declared or not, and `tower-init` makes them. The base leaves any other pool alone
unless its section says `import = yes`. Then every boot imports it after `hdd`, through the links in `/dev/disk/by-id/`,
and mounts its datasets. A failure is logged (`grep zfs-import-hdd /var/log/messages`) and stops nothing else: samba and
nfs still need `hdd` alone, and start after these imports. An encrypted dataset waits for its key: `zfs load-key` it,
then `zfs mount` it.

Before you write `import = yes`:

- **Never for a pool whose disk a VM gets.** Both systems would write to it, and that destroys it. Nothing stops you:
  the import does not see the VM, nor the VM's start the import.
- **A disk that hangs.** One that fails is no problem. One that does not answer blocks the `zpool` and `zfs` commands of
  the whole host until it does. samba starts after 120 s all the same, but nfs, whose start needs them, only once the
  disk answers. The first boot of a new base or generation can fail its trial then, and the host goes back to the one
  before.
- **A pool from another system** that was not exported there is refused, when that system has a hostid. Once no other
  system uses the pool, run `zpool import -f -N NAME` once, then reboot. Always with `-N`: without it the import mounts
  every dataset at once, wherever its mountpoint says.
- **A mountpoint that would hide the running system.** Another system's boot pool has datasets that mount on `/`,
  `/etc` or `/var`. Mounted here, one on `/etc` would replace the host's accounts and network settings until the next
  boot. The boot skips such a dataset, one on `/mnt/nvme` or `/mnt/hdd` too, and logs it; the rest of the pool is
  mounted. `zfs mount -a` by hand does mount it: give it another mountpoint first (`zfs set
  mountpoint=/mnt/NAME/etc NAME/etc`), or `canmount=noauto`.

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `vdevs` | optional | one | `text` | none | The pool's layout. Written to `/etc/toweros/pools`, one `NAME` and `vdevs` line per pool (`-` when absent). Nothing acts on it yet: `tower-init` takes each pool's layout as its own arguments (`--nvme`, `--hdd`). A live switch (`tower-config switch`) writes it, as nothing reads it at run time. |
| `scrub-day` | optional | one | `day` | none | Adds a cron line to `/etc/crontabs/root` that scrubs the pool at 03:00 on that day of the month. |
| `import` | optional | one | `enum:yes,no` | none | `yes`: every boot imports the pool, from the next one on. **Never `yes` for a pool whose disk a VM gets** (above). `no`: the base leaves the pool alone. So it does with no key, but then the build, and each `tower-config` or `tower-update` that builds a generation, prints `layer: NOTE: [pool NAME] has no import: …`: write `no` when a module or a guest of yours uses the pool. Refused on `nvme` and `hdd`, which every boot imports. |

### [user NAME]

An account. Optional. Only `[user root]` is currently supported (see [What towerOS cannot do yet](#what-toweros-cannot-do-yet)).

| Key | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `key` | optional | list | `authkey` | none | One public key per line, written to `/root/.ssh/authorized_keys` (0600, directory 0700). With no key the build, and each `tower-config` or `tower-update` that builds a generation, prints `layer: NOTE: [user root] has no key: root logs in on the console only`. |
| `groups` | optional | one | `words` | none | Accepted by the schema, and currently unused. |
| `shell` | optional | one | `path` | none | Accepted by the schema, and currently unused. |
| `home` | optional | one | `path` | none | Accepted by the schema, and currently unused. |

`[user root]` also decides who may log in over ssh. `sshd_config` always gets `PasswordAuthentication no` and
`KbdInteractiveAuthentication no`, and `ListenAddress` set to the host's address. With at least one `key`, it gets
`AllowUsers root` and `PermitRootLogin prohibit-password`. With none, it gets `PermitRootLogin no`, and nobody can
log in over ssh. Give the site at least one key.

### [module NAME]

Enables the module `NAME`. Its keys are the options its `module.conf` declares; see
[Upstream modules](#upstream-modules). A module with no options is enabled with an empty `[module NAME]` line.
Modules are applied in the order the sections appear.

## Upstream modules

Each module lives in `modules/<name>/` of this repository. Enable one with a `[module <name>]` section. Options
marked `list` repeat. A required option missing from the section is refused.

### beszel

The Beszel monitoring agent, the upstream static release, pinned by checksum. The hub connects to the agent over SSH.
The agent's version must equal the hub's. Every build downloads the release, whether the site enables beszel or not (it
needs network access then), checks it against the pinned hash and puts it in the base. The service is in the default
runlevel. Its module declares `restart-on` for its `conf.d` file: a live switch (`tower-config switch`) that changes
that file restarts the agent, whose init script offers no reload. Its init script and `conf.d` file are the module's
own, recorded for a full restart too (`restart-full`, see [module.conf](#moduleconf)). Its program comes with the base:
a new version takes a new base (tower-update) and a reboot.

The agent runs under `supervise-daemon` (respawned after 5 s, at most 10 times in 5 minutes) as the account `beszel`
(uid and gid 870, no login; the module creates it), and its output goes to syslog under the tag `beszel-agent`, at
`daemon.info`. It reads only what any user can: `/proc`, `/sys` (temperatures) and the ZFS ARC statistics. SMART is off
in the agent, which needs root for it and wakes a disk it first finds in standby; smartd, which never wakes one, is the
disks' monitor. A site that enables smartd's module has the disk state there. The port in `listen` must be 1024 or
above. The agent's fingerprint changes at each boot (it cannot read the machine's id): the hub's SSH connection, which
this module sets up, does not mind, and a hub the agent connects to by WebSocket sees a new fingerprint each time.

| Option | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `listen` | required | one | `addrport` | none | The address and port the agent listens on. The port must be 1024 or above: the agent is unprivileged, and the build refuses a lower one, as the start does. |
| `key` | required | one | `pubkey` | none | The hub's public key. It is not a secret. It is written between double quotes in a file the shell reads at boot, so it may hold no `"`, `$`, `` ` `` or `\`. |

```
[module beszel]
listen = 192.0.2.10:45876
key = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleHubKeyExampleHubKeyExampleHubKeyExa0
```

### nfs

An NFSv4-only server. It has no options. Its package, `nfs-utils`, comes with the base. It binds to the host's
address and is in no runlevel: the pool import starts it. Its state is the dataset `nvme/sys/nfs`, which `tower-init`
makes when nfs is enabled; on a machine set up before enabling it, make it once with `zfs create -o mountpoint=legacy
nvme/sys/nfs`, or nfs refuses to start.

The exports are yours to manage at run time. While nfs runs, write them into `/var/lib/nfs/shares.exports`, a line for
each folder as in any `/etc/exports`, then run `rc-service nfs reload`. A client's users write as their own ids, its
root as `nobody`:

```
/mnt/hdd/media 192.0.2.0/24(rw,no_subtree_check)
```

A live switch (`tower-config switch`) that enables nfs starts it once the hdd pool is imported. Its module declares
no `restart-on`: nfs's reload re-reads only the exports, and a restart would drop the clients. The file the module
renders, `/etc/conf.d/nfs`, holds the host's address, a change a switch refuses (the network's files take
`tower-config boot`); nfs reads it when it starts.

```
[module nfs]
```

### samba

Samba with guest access and no shares of its own. Its Samba packages come with the base. It refuses to start unless
`/mnt/hdd` is a mount point. It puts a dataset `nvme/sys/samba` at `/var/lib/samba`, so the site needs a pool
named `nvme`. Samba is in no runlevel: the pool import starts it.

The shares are yours to manage at run time. Write them into `/var/lib/samba/shares.conf`, as in any `smb.conf`, then
run `rc-service samba reload`; `testparm -s` finds the mistakes. An `account` logs in once you give it a password on the
machine, with `smbpasswd -a NAME`. In this example guests and accounts both write, as the group `users`: give it the
folder, with `chgrp users /mnt/hdd/media` and `chmod 775 /mnt/hdd/media`.

```
[media]
path = /mnt/hdd/media
read only = no
guest ok = yes
force group = users
```

Samba serves SMB on port 445 alone: smbd runs, nmbd does not, and NetBIOS (137 to 139) is off. A Windows client finds
the share by DNS name or address, not by browsing the network.

A live switch (`tower-config switch`) that enables samba makes and mounts its dataset, and starts Samba once the hdd
pool is imported. Its module declares `restart-on` for `/etc/samba/smb.conf`: a switch that changes that file
reloads Samba, never restarts it (the init script's reload sends smbd a HUP, and the connections stay); its
`conf.d` file, which the module lays, restarts it in full. One that changes `account` writes `/etc/passwd` and
`/etc/shadow`, and reloads nothing.

| Option | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `account` | optional | list | `account` | none | A user a share can name, as `NAME:UID`. Each is added to `/etc/passwd` and `/etc/shadow` with group 100, no login and no shell. The UID must be 1000 to 4294967294 and no other user's, and a name or UID may not repeat: the build refuses otherwise. |

```
[module samba]
account = share:1001
```

### smartd

Scheduled disk self-tests. There is no automatic device scan, so you list each device. The service is in the
default runlevel. Its module declares `restart-on` for `/etc/smartd.conf`: a live switch (`tower-config switch`)
that changes the devices reloads smartd, whose init script's reload (a HUP) makes it read the file again; its
`conf.d` file, which the module lays, restarts it in full; one that enables the module starts it.

| Option | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `device` | required | list | `text` | none | One `smartd.conf` device line each, written as given. |

```
[module smartd]
device = /dev/disk/by-id/ata-EXAMPLE -d removable -n standby,48,q -s L/../10/./02
```

The build, on the host too, has smartd itself read these lines, no disk touched, and refuses one it cannot read, naming
it: smartd would then watch no disk at all. A disk that is not there, by a wrong id or a wrong `-d` type too, fails
nothing and is only logged: after a change, look for smartd's `not available` and `Monitoring` lines in
`/var/log/messages`.

### syslog-remote

Forwards every system log line to a log store over UDP. The local log file is kept. Its module declares
`restart-on` for syslog's `conf.d` file: a live switch (`tower-config switch`) that changes that file restarts
`syslog` in full, as the module lays that file (`restart-full`), and its init script offers no reload anyway.

| Option | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `to` | required | one | `addrport` | none | The log store's address and port. |

```
[module syslog-remote]
to = 192.0.2.30:514
```

### vm-backup

Nightly replicas of virtual machine disks. At 01:30 every day, one cron line runs `tower-vm-backup SRC DST` for
each replica, one after another, in the order you list them, but a DST after any DST above it. SRC is a ZFS volume (a
zvol, as a VM disk is: `nvme/vms/<vm>/disk0`) or, for a VM whose disk is an image file, the filesystem that holds the
file (`nvme/vms/<vm>`; a dataset under it is not included). A filesystem's replica never mounts by itself: mount it by
hand to take a file from it. DST is a dataset on a pool that is imported, such as one under `hdd/`; it is made on the
first run, and its parents with it, and it is not to be used for anything else. To run the replicas at another hour, put
their commands in a `rootfs/etc/crontabs/root` of your own; the build refuses one that lacks any of them. A DST cannot
be made once one under it has run: `hdd/backups/vms/guest-b`, added later than `hdd/backups/vms/guest-b/data` or after
it in a crontab of your own, is [refused every night](../docs/operations.md#a-replica-with-others-under-it).

**An encrypted disk's replica is encrypted, under the same key.** An unencrypted disk's cannot go under an encrypted
dataset, an encrypted filesystem's replica included: its run fails, and `/var/log/messages` says so. Give it a DST that
is not under one or, on a pool that is itself encrypted, one in a dataset you made there with `encryption=off`.

The day after you add a replica, check that `zfs list -t snapshot DST` shows a night: one that is refused from the start
shows only in `/var/log/messages`.

**A VM disk's replica is the disk alone.** The VM's definition, its nvram and its vTPM state (without which a Windows
guest asks for its BitLocker recovery key) are in two datasets of the base, `nvme/sys/qemu` and `nvme/sys/libvirt`, and
are lost with the `nvme` pool. Replicate those two as well, as below. To get a disk back, see [Restoring a VM's
disk](../docs/operations.md#restoring-a-vms-disk); read [After a rollback](../docs/operations.md#after-a-rollback)
before you `zfs rollback` a disk that has a replica.

| Option | Need | Card | Type | Default | What it does |
|---|---|---|---|---|---|
| `replica` | required | list | `replica` | none | `SRC -> DST`: SRC is a zvol (a VM disk) or the filesystem of a VM's image file, DST the dataset that receives its replica. A name may hold a space. |

```
[module vm-backup]
replica = nvme/vms/guest-a/disk0 -> hdd/backups/vms/guest-a/disk0
replica = nvme/sys/qemu -> hdd/backups/sys/qemu
replica = nvme/sys/libvirt -> hdd/backups/sys/libvirt
```

## A site's own files

### rootfs/

Everything under `sites/<name>/rootfs/` is laid over the image root, after the built-in sections and all modules.
It wins over any file already there, with one exception: the files `system.conf` renders. Paths are relative to `/`.

Do not put a file at a path `system.conf` renders. The build checks that the built root still matches `system.conf`,
and an overlay file there fails it with a line such as `check: FAIL layer: /etc/hostname is not what system.conf renders`.
Change the value in `system.conf` instead. The paths are:

| Path | Rendered from | Present |
|---|---|---|
| `/etc/hostname`, `/etc/hosts` | `[host]` | always |
| `/etc/resolv.conf` | `[host] dns` | with at least one `dns` |
| `/etc/udev/rules.d/70-toweros-net.rules` | `[nic]` | always |
| `/etc/network/interfaces` | `[host]`, `[bridge]` | always |
| `/etc/modprobe.d/site.conf` | `[passthrough] ids`, `[kernel] blacklist` | when either gives a line |
| `/etc/modprobe.d/zfs.conf` | `[zfs]` | when `[zfs]` gives a line |
| `/etc/toweros/host.conf`, `/etc/toweros/pools`, `/etc/toweros-features` | `[host]`, `[passthrough]`, `[pool]`, `[module]` | always |
| `/etc/toweros/import-pools` | `[pool] import` | when a `[pool]` says `import = yes` |
| `/etc/localtime` | `[host] timezone` | always; the check requires the zone's file |
| `/etc/crontabs/root` | `[pool] scrub-day`, `[module vm-backup]` | edited only when a `[pool]` has a `scrub-day` or vm-backup is enabled: one `0 3 DAY * * /usr/sbin/zpool scrub NAME` line per pool, and vm-backup's one line. A file of your own replaces the base's lines too; it must keep each scrub line (its blanks may differ), and run each replica's `/usr/local/sbin/tower-vm-backup SRC DST`, at any hour and in any number of lines (a name with a space in quotes) |
| `/etc/ssh/sshd_config` | `[user root] key`, `[host] ip4` | edited: `ListenAddress` with a static `ip4`; `AllowUsers root` and `PermitRootLogin prohibit-password` only with a `key`, else `PermitRootLogin no`. It must keep those lines and the base's own (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, …), each before any other line of its keyword and before any `Match`: sshd takes the first. A `Match` block may not turn a password login on. An `Include`'s files are read too: name one of the image, without quotes |
| `/root/.ssh/authorized_keys` | `[user root] key` | with at least one `key`; it must be exactly the keys, mode 0600, owner 0:0, in `/root/.ssh` at 0700 0:0 (not a link) |

- Every file becomes mode 0644, owned by root, whatever its mode in the site directory: the stick's FAT keeps no
  modes, and a host must build the same layer as the build box. A file that needs another mode, an executable one
  included, needs a line in [perms](#perms).
- Directories are made 0755. A link in `rootfs/` is refused (see [What a site directory holds](#what-a-site-directory-holds)).
- Files are copied as they are. They are not templates.
- A file under a state dataset's mountpoint (`/etc/libvirt/qemu`, `/var/lib/libvirt`, `/var/log`, each enabled module's
  `[dataset]`, and `/var/lib/nfs` with nfs) is never seen: the dataset is mounted over it at boot. It is not refused,
  but a `layer: NOTE: /PATH will not be seen` line names it: put the file there on the running machine instead. An empty
  file gets no such line: it is how to have its directory made on the dataset.
- A write that would leave the image root is refused. So is a file that would replace a directory or a directory
  that would replace a file.

A live switch (`tower-config switch`) writes a changed file of `rootfs/` into the running machine, and the file
restarts nothing of itself. It refuses a path that only the boot reads (`/PATH takes a reboot`), and `tower-config
boot` takes that change to the next boot. These paths, rendered or your own, are recorded as `boot-only` in the layer
manifest:

- `/etc/network/` (networking);
- udev's: the `rules.d` of `/etc/udev/`, `/usr/lib/udev/` and `/usr/local/lib/udev/`, `/etc/udev/udev.conf`, and the
  `hwdb.bin` of `/etc/udev/` and `/usr/lib/udev/` (udevd applies them to a device as it is added, so the devices
  present at boot keep what the boot's rules gave them);
- the `modprobe.d` of `/etc/`, `/lib/`, `/usr/lib/` and `/usr/local/lib/`, each dir's own path too (a loaded module
  keeps its options; kmod reads a file at that path as configuration);
- `/lib/firmware/` (the kernel reads firmware when a driver probes: at boot, or later for a hot-plugged device or a
  module loaded later; it reads no `/usr/lib/firmware/`);
- `/etc/modules` and the `modules-load.d` of `/etc/`, `/lib/` and `/usr/lib/` (the modules loaded at boot);
- `/etc/localtime` and `/etc/timezone` (a running program keeps the time zone it read);
- `/etc/fstab`, `/etc/toweros/host.conf`, `/etc/inittab` and `/usr/share/toweros/bootstrap-modules`;
- the init scripts and `conf.d` files of `toweros-early`, `toweros-bless`, `watchdog`, `zfs-import`, `zfs-import-hdd`,
  `tower-state` and `networking`, each also as `NAME.<suffix>` (OpenRC reads `/etc/conf.d/NAME.<runlevel>` in place of
  `/etc/conf.d/NAME`, and an `/etc/init.d/NAME.<suffix>` is NAME multiplexed), and the programs the boot runs through
  them, `/usr/libexec/toweros/early`, `bless`, `backstop` and `import-hdd` (nothing else runs them);
- `/etc/rc.conf` and `/etc/rc.conf.d/` (OpenRC reads both, and the cgroups service reads its cgroup settings at boot
  alone);
- `/etc/zfs/vdev_id.conf` (udev's `vdev_id` reads it as a disk is added, as udev's rules are read).

It refuses too the `conf.d` file and init script of a service it never restarts live, under `NAME.<suffix>` too, and
`/etc/libvirt/` (see `restart-on` in [module.conf](#moduleconf)), and a sysctl file that stops setting a key the running
one sets (`/PATH drops KEY: takes a reboot`): a running kernel keeps the key. A changed sysctl file is applied live,
with every other, in the boot's order.

### perms

`sites/<name>/perms` sets modes after `rootfs/` is laid, and it is the only way to give a site's file a mode other
than 0644: an executable file needs its line here. One line per path: an octal mode of 3 or 4 digits, a space, then
the path. The path is the rest of the line: it may hold a space, and a `#` after it is part of it. Blank lines and lines
starting with `#` are ignored. The path must already exist in the image and may not be a link.

```
0700 /usr/local/sbin/site-report
```

The build refuses a site file with an exec bit that no `perms` line keeps (`… is executable, and no perms line keeps
it so …: add '0755 /PATH' to …/perms`): the stick's FAT keeps no modes, so without the line the file would silently
stop being executable. Only the build box sees the bit; a machine building from its stick's `site/` cannot.

A mode in `perms` does not make a file secret. The site directory is kept in git, and its copy in the image,
`/etc/toweros/site/`, holds every file at 0644, whatever `perms` says. Secrets do not belong in a site.

### Limits on what a site may change

- A site may add files and replace files. It may not delete a path of the base.
- The base carries every module's packages and `[fetch]` files: upstream's and the site's own, enabled or not. The
  build installs them all, and a site's layer installs and downloads nothing. A module whose package the base does not
  ship is refused (`layer: module NAME needs PACKAGE: build a base with them`): a new package needs a new build.
- A `[fetch]`'s `to` is unique across every module, upstream's and the site's own, enabled or not: two fetches to one
  path are refused (`layer: modules A and B both fetch to /PATH`). A site may not replace a module's fetched file,
  enabled or not: a file its `rootfs/` or a module lays at a `to` fails the checks (`module NAME: fetch F: /PATH is not
  the pinned SHA256`). To ship another version, change the module's pin and build a new base.
- Nothing may be left under a `man` or `share/doc` directory.
- Files the layer changes under `/dev`, `/proc`, `/sys`, `/run` and `/tmp` are refused.
- A path whose name holds a tab, a newline or a backslash is refused, and so is a link whose target holds a space,
  a tab or a newline: the layer's records are lines of fields separated by spaces.
- A name the stick's FAT cannot hold is refused, anywhere in the site directory (`the stick's FAT cannot hold the name
  …`): one with a control character or one of `: * ? " < > |`, and one that ends in a dot or a space.
- The build's own FAT tools (mtools) cannot write a few names that a host's stick can hold, so only the build refuses
  them: two names in one directory that differ only in upper and lower case, and `con` or `é`, say, with which it fails
  as it makes the stick, naming the file. Rename one here, or remove it (README section 7 says how on the machine).
- A base file with more than one hard link may not be changed: unpacking the layer would write through the link.
- A path may not change type when a directory is on either side (a directory becoming a file or a link, or the
  reverse): unpacking the layer cannot replace a directory.

## Writing a module

A site's own module lives in `sites/<name>/modules/<module>/`. It has the same layout as an upstream one. Enable it
with `[module <module>]`. A site module may not take the name of an upstream module, whether it is enabled or not.

```
modules/<module>/
  module.conf   required
  files/        optional: files laid into the image
  perms         optional: modes, as in a site's perms
  render.sh     optional: a script run in the image
  checks.sh     optional: checks of the built root
```

### module.conf

`module.conf` uses the same grammar as `system.conf`. Every section is optional except that the file must exist.
Anything not listed here is refused.

| Section | Key | Need | Card | Meaning |
|---|---|---|---|---|
| `[module]` | `description` | optional | one | One line of text. |
| `[option NAME]` | `type` | optional | one | One of the [value types](#value-types). Default `text`. |
| | `default` | optional | list | The value when the site gives none. Repeat it only for a list option. |
| | `required` | optional | one | `yes` or `no`. |
| | `list` | optional | one | `yes` or `no`. A list option may be repeated in `[module NAME]`. |
| | `description` | optional | one | One line of text. |
| `[packages]` | `add` | optional | list | Alpine packages the module needs, as words. The build installs every module's into the base. |
| `[service NAME]` | `runlevel` | optional | one | `sysinit`, `boot`, `default` or `shutdown`. Links `/etc/init.d/NAME` into that runlevel. Without it, the service is in none. A live switch (`tower-config switch`) that adds the link, in any runlevel but `shutdown`, starts the service; one that removes it is refused, and takes `tower-config boot`. |
| | `restart-on` | optional | list | A path whose change reloads or restarts the service in a live switch (`tower-config switch`): a reload when its init script's `extra_commands` or `extra_started_commands` names `reload`, else a restart; a stopped service is left alone, and a service the same switch starts is reloaded or restarted instead, by that rule (a full restart for a `restart-full` path), when it runs already. It is recorded in the layer manifest (`restart MODULE SERVICE PATH`). Besides, the build records what the service's start reads, which no reload re-reads: its `/etc/init.d/NAME`, and each `/etc/conf.d/NAME` or `NAME.*` (for a multiplexed `B.X`, `/etc/conf.d/B` and `B.*` too, as OpenRC may read them), whenever the module's `files/` lays them or the built root holds them, whoever laid them (the module's `render.sh`, the site's `rootfs/`, the base) (`restart-full MODULE SERVICE PATH`). A switch acts on such a record only when it writes the path: then it restarts the service, never a mere reload, even when a `restart-on` names the same path; its summary says `NAME restart` for either. A `[fetch]`'s `to` gets no record: the base lays every module's fetched file, and a layer that changes one is refused, so a fetched program changes only with a new base (tower-update) and a reboot. A service that a restart stops on its way (one that needs it) is started again. A switch refuses to restart a service that is never restarted live, and refuses a change to its `/etc/conf.d/NAME` or `/etc/init.d/NAME` (or `NAME.<suffix>` there), or to `/etc/libvirt/`, which take `tower-config boot`: `libvirtd`, `libvirt-guests`, `virtlogd`, `toweros-early`, `toweros-bless`, `watchdog`, `zfs-import`, `zfs-import-hdd`, `tower-state`, `networking`, `devfs`, `sysfs`, `cgroups`, `udev`, `udev-trigger`, `udev-settle`, `hwclock`, `modules`, `sysctl`, `hostname`, `killprocs`, `mount-ro`, `root`, `fsck`, `localmount`, `procfs` and `bootmisc`; none of these gets a `restart-full` record. Nor does `sshd`, which a switch only reloads: a reload re-reads `sshd_config` but keeps the command line sshd started with, so its `/etc/conf.d/sshd` and init script take effect at its next start. A changed file that no record names (one a `render.sh` writes, other than those, say) is written, and the service reads it at its next start. A generation that takes one of these files back to the base's own bytes removes it from the layer, a removal a switch refuses: `tower-config boot`. |
| `[dataset NAME]` | `mount` | required | one | A path, as the mount table shows it: no `//`, `/./` or `/../`, no trailing `/`, `/.` or `/..`, and no whitespace (the mount table shows a blank as `\040`); nor may it be, or lie under, a link of the built root. The ZFS dataset `NAME`, `nvme/sys/<name>` (lowercase letters, digits, `_`, `.`, `-`; a letter or digit first), is mounted there at boot. `tower-init` makes it on a fresh machine; `tower-config boot` and `tower-update` make it on a running one, and a live switch (`tower-config switch`) makes and mounts it at once. |
| `[fetch NAME]` | `url` | required | one | Where the build downloads the file. The base carries every module's, enabled or not. |
| | `sha256` | required | one | The download's SHA-256, 64 lowercase hex digits. |
| | `to` | required | one | Where the file lands in the image: an absolute path, starting with `/`. No whitespace. |
| | `mode` | optional | one | Octal, 3 or 4 digits. Default `0644`. |
| | `version` | optional | one | Recorded in the manifest. No whitespace. |
| | `extract` | optional | one | The name of one member of a tar download to install instead of the download. Needs `extract-sha256`. |
| | `extract-sha256` | optional | one | The member's SHA-256, 64 lowercase hex digits. Required with `extract`. |
| | `checksums` | optional | one | The URL of the release's checksums file, which the download is also checked against. |

Names: an option's or a fetch's name is a lowercase letter, then lowercase letters, digits or `-` (as a module's); a
service's is a lowercase letter or digit, then lowercase letters, digits, `.`, `_` or `-` (`net.eth0`). Any other name,
a glob character included, is refused (`bad name 'NAME'`): names are words, never patterns, so a layer is the same bytes
from any working directory. In `[module NAME]` of `system.conf` the option is a key with that name.

The user a package of `[packages]` makes may have another uid in the next base: Alpine gives most of them the next free
one in install order, so one more package, upstream's or yours, moves those after it, and the files on a `[dataset]`
keep the old number. A service that keeps state therefore runs as an account of its module's own, which its `render.sh`
makes with a fixed uid and gid, 500 to 999, that no other account has, as `modules/beszel/render.sh` does with 870.

### Order of work

Before any module is applied, every enabled module's packages must be in the base, or the build is refused. Every
module's `[fetch]` files are in the base already: the base's build checks each against its hashes and lays it at `to`.
Then, for each enabled module, in order:

1. `files/` is laid, then `perms` is applied.
2. `render.sh` runs.
3. Each `[service]` with a `runlevel` is linked. The service's `/etc/init.d/NAME` must exist by then and be
   executable: a site module's own init script needs its line in the module's `perms` (`0755 /etc/init.d/NAME`).
4. Each `[dataset]` is recorded.

After every module come the site's `rootfs/` and `perms`, then the checks.

### files/ and templates

Files under `files/` are laid as described for `rootfs/`: 0644 whatever their mode, and the module's `perms` sets
any other. An upstream module, which comes with the base, keeps its files' execute bit (0755). In addition, a file
that contains `{{` is a template. Each `{{name}}` is replaced:

| Placeholder | Becomes |
|---|---|
| `{{option}}` | The option's value, inserted verbatim: nothing is quoted or escaped. A list is joined with spaces. A default fills in for a missing value. |
| `{{host.name}}` | `[host] name`. |
| `{{host.addr}}` | The address of `[host] ip4`, without the prefix. Empty for `dhcp`. |
| `{{host.iface}}` | The bridge's name, or the first NIC's when there is no bridge. |

Choose each option's type for where its value lands, since the value is inserted as it is. Inside `"..."` in a file
the shell sources (an OpenRC `conf.d` file), a `"`, `$`, `` ` `` or `\` would be read as shell at boot: give such an
option a type that cannot hold them (beszel's `key` is `pubkey` for that reason), never `text`.

An unknown placeholder name (not an option of the module, not one of the three `host.` names) is refused, and the
error names the file. A known option with no value and no default, or `{{host.addr}}` under `dhcp`, becomes an empty
string. A file holding a NUL byte is copied as
it is. There is no escape for a literal `{{`.

### render.sh

`render.sh` runs once, after the module's files, as `/bin/sh /tmp/.render.sh` inside a chroot of the image being
built. Its environment is only:

| Variable | Value |
|---|---|
| `PATH` | `/usr/sbin:/usr/bin:/sbin:/bin` |
| `LAYER` | `/`. Write below `$LAYER`, so the script's paths do not depend on where it runs. |
| `OPT_<name>` | The option's value, with `-` in the name written as `_`. A list is one value per line. |
| `OPT__epoch` | The build's timestamp in seconds. Use it instead of the current date, so the same inputs give the same bytes. |

Rules for the script:

- It runs under BusyBox ash with only the tools the image has.
- Its input is empty. It must exit 0. A non-zero exit refuses the build.
- It may write only inside the root. It may not leave a process running; one that does is killed and the build is
  refused.
- It sees `/dev/null` and the image's own files, but not the host.

### checks.sh

`checks.sh` is sourced after the whole root is built. It must define a function `checks`. The root is `$R`, the
module's own directory is `$M`, and the module's options are in `OPT_<name>`. Two helpers exist:

- `fail MESSAGE` prints `check: FAIL module NAME: MESSAGE` (`site` for the site's own file) and marks the build as
  failed. The build runs every check before it stops.
- `has FILE ERE...` succeeds when every extended regular expression matches a line of FILE. Comments are dropped and
  runs of blanks become one space before matching. On a miss it prints the expression that failed and returns 1; for a
  missing file it prints `missing`. `has -k FILE ERE...` reads FILE as kmod reads a `modprobe.d` file instead (a `\` at
  a line's end joins the next, `#` starts a comment only in the first column, a `-` in a module name is `_`), so a check
  sees the lines kmod applies.

```sh
checks() {
	has "$R/etc/conf.d/example" '^LISTEN="[0-9.]+:[0-9]+"$' > /dev/null || fail "conf.d/example has no LISTEN"
	[ -x "$R/etc/init.d/example" ] || fail "example is not executable"
}
```

The site's own `checks.sh` works the same way. It has no options: only `R`, `M` (the site directory) and `fail` and
`has`.

A module's and the site's `checks.sh` run on the machine too, as root and outside any chroot, whenever it builds a
layer (`tower-config edit`, `boot` and `switch`, `tower-update`): read under `$R` only, and write nothing. An absolute
path there is the running machine's, not the root being checked.

### Checks the build always runs

Whatever the site, the build checks that the built root matches `system.conf`:

- every file the sections render equals what `system.conf` gives;
- `sshd_config` holds the lines above and keeps password login off, as sshd reads it (the first line of a keyword);
- root's `authorized_keys` is exactly the `key` lines, at the right modes;
- each pool's scrub line and the time zone's file are in place;
- no two vm-backup `replica` lines bring different SRCs to one DST (the second would fail every night), and none has its
  SRC as its DST. One SRC with two DSTs, a DST under its SRC and a line given twice get a `layer: NOTE` that says what
  to expect;
- every name in the site directory is one the stick can hold;
- every module's `[fetch]` file, enabled or not, is in place with its pinned hash, its mode and owner root;
- the root holds no `man` or `share/doc` path;
- what every site keeps, as the build checks the base (a site's `rootfs/` that changes it fails): `/init`, the inittab,
  `sshd_config`'s hardening, the programs executable, the owners and modes of `/etc/shadow` and the rest, the runlevels
  and their start order, sysctl's panic policy, `/etc/modules`, the production timers (no `/etc/conf.d/watchdog.*` or
  `/etc/conf.d/libvirt-guests.*`: OpenRC reads `conf.d/NAME.<runlevel>` in place of `conf.d/NAME`); no `/etc/hostid`;
- modprobe.d, read as kmod reads it: no `options`, `install`, `remove`, `softdep` or `alias` line that applies to
  `efi_pstore` (a pattern's too; a `blacklist` is allowed) in any file under a `modprobe.d` dir, `*.conf` or not, at any
  depth; softdog's lines exactly `options softdog nowayout=1 soft_panic=1`, and `iTCO_wdt` blacklisted with no option,
  in what kmod reads (each top-level `*.conf`, the first of a name in the order `/etc/`, `/run/`, `/usr/local/lib/`,
  `/usr/lib/`, `/lib/`: a line in any other file counts for nothing); in a `modprobe.d` dir only files and directories
  (no link, fifo, device or socket), and no file at a `modprobe.d` dir's own path;
- LVM leaves the VMs' disks alone: the first line of `/etc/lvm/lvm.conf` that is neither blank nor a comment is the
  base's `devices { global_filter = [ … ] }`, as it is, and nothing else in `/etc/lvm/*.conf` sets `global_filter` (your
  own patterns go in `devices/filter`, best in `/etc/lvm/lvmlocal.conf`);
- a `[kernel] cmdline` word no entry may carry is refused: `root=`, `softdog.*`, `console=`, `efi_pstore.*`,
  `efi-pstore.*`, `firmware_class.path=` and `firmware-class.path=` (the kernel then reads firmware from
  `/lib/firmware/` alone, a boot-only path), a bare `--` (the kernel hands every word after it to init, the base's own
  too), `module_blacklist=`, `module-blacklist=`, `initcall_blacklist=` and `initcall-blacklist=` (they would stop a
  module the base needs, softdog or efi_pstore, from loading or starting), a word with a `"` (the kernel and kmod strip
  the quotes, so a quoted word is not read as written), and a word with a byte outside printable ASCII (the kernel
  splits words at some of them where the build does not);
- a layer that changes `/lib/modules/` is refused;
- a path the checks read that is a link, or sits under a link out of the root, fails.

Every file the build parses (`system.conf`, `perms`, `checks.sh`, a module's `module.conf`, `perms`, `checks.sh`,
`render.sh`) needs Unix line endings: Windows ones are refused, naming the file.

These rules grow, so a site an older base built may be refused by a newer one (`UPGRADING.md` lists what newer bases
refuse). On a running machine tower-update then prints the build's lines and writes nothing: fix the site for the new
base with `tower-config edit --base <id>` (README section 6).

## What towerOS cannot do yet

The boot-time health check (bless) currently judges one fixed shape of network, and root is the only account.
The build refuses any site outside that shape, and two mistakes that would leave a machine bless fails or nobody can
log in to, with one of these lines. `build.sh` checks them first, before it takes a build id or fetches anything: all
but the last are printed as `check: FAIL layer: ...`, every one that applies, and the build ends with `build: ERROR:
sites/<name> is refused (the lines above): nothing was tagged, fetched or built`. The last, two `[bridge]`
sections, is printed alone as `sections: one [bridge] at most in this release`, with no `check:` prefix. The layer's
checks refuse the same lines again, ending with `layer: N check(s) failed`.

| Your site | The refusal |
|---|---|
| `ip4 = dhcp` | `ip4 = dhcp is not in this release: give a static address with its prefix` |
| no `gw4` | `[host] gw4: required in this release: bless's arping needs the gateway` |
| the address is not on a bridge named `br0` whose only port is `lan0` | `bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0` |
| there is no `[nic lan0]` | `bless judges br0 and lan0 in this release: name the bridge br0 and its port lan0, and declare [nic lan0]` |
| a `[user NAME]` other than root | `[user NAME]: users other than root are not in this release` |
| `[passthrough] bdfs` without `ids` | `[passthrough] bdfs needs ids: bless finds bdfs on vfio-pci, and only ids binds a device to it` |
| two `[bridge]` sections | `sections: one [bridge] at most in this release` |

So a working site currently has:

- a static address with a prefix, and a router (`gw4`);
- `[nic lan0]`, with the MAC of the card that carries the network;
- `[bridge br0]` with `ports = lan0`;
- at most one account, `[user root]`, and a key for it.

The example in `sites/example/system.conf` has exactly this shape, with no key (add yours). With
`ip4 = dhcp`, the no-`gw4` and `br0`/`lan0` rows are not checked, but the `ip4 = dhcp` row and the rows below the
`[nic lan0]` one still are.
