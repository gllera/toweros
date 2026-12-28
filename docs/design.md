# towerOS — the image's design

The image's contracts and what a test harness needs from it (§4): what each component guarantees, the paths and formats
others depend on, the safety rules and the measurements behind a limit; the current contracts only, no history.

Citations:
- `Rn` is a decision in `docs/decisions.md`, which starts at R173. A rule older than the public base cites no number:
  the reason it stands for is written beside it.
- `pkg §n`, `kern §n` and `boot §n` are the facts files `docs/facts/{packages,kernel,boot}.md`.
- `[En]` is a measurement (Appendix A); **UNVERIFIED** marks a claim no command checked.

Conventions: **runtime code** is busybox ash (Alpine 3.24, busybox 1.37) using only what the image ships, but
`tower-health` is strictly POSIX (§5.1). **Build code** is POSIX sh but the orchestration, Python ≥ 3.12 (§2):
`build.sh` and `provision.sh` run on the build host, the rest in `toweros-builder`. Runtime scripts take their roots
from `TW_*` variables (§3.1) and every command from `PATH`. A version id is `toweros-YYYYMMDD.N`, its entry file
`loader/entries/<id>[+L[-D]].conf`, its directory `toweros/<id>/`; the efivar form carries `.conf` (boot §1.2).

## 1. Repository layout

`build.sh`, `build/` (§2); `config/`, `rootfs/` (the base: no site value, §3.15); `modules/` and `sites/<site>/` (the
layer's sources, which the base's own `layer-build` makes into a site's layer, §2.5a; `sites/README.md` is their
reference, `sites/example/` the template); `tools/` (`tw`, `towerdev/`, `compare-roots.sh`, `reproduce.allow`, §5.3);
`tests/` (§5.1); `docs/` (§3.14's report spec). Generated into the image: `/etc/toweros-manifest`,
`/usr/share/toweros/{bootstrap-modules,state-mounts,state-skel}`; by the layer: §3.15's *rendered* files,
`/etc/toweros-features`, `/etc/toweros/{host.conf,pools,import-pools,layer.manifest,site/}` and the generation's
`/etc/toweros-manifest` (§2.6). Outputs (gitignored, kept: §2.9):
`out/<id>/{toweros/<id>/,gen/<id>/,site/,systemd-bootx64.efi,build.log}` (the base, generation 1 and a copy of
`sites/<site>/`, §2.8; the check's `stick.img`, with no seed, only until the check passes), `cache/inputs/<id>/`.

## 2. Build pipeline

`./build.sh [--site NAME] [--inputs-from <id> | --fetch] [--local]` (`exec sh tools/tw build "$@"`) on any x86_64 Docker
box with python3 ≥ 3.12: the generic base and, beside it, `sites/NAME/`'s layer as generation 1 (default `example`,
`TOWEROS_SITE`, or a fork's `DEFAULT_SITE`). The build is local only (R175): it leaves the build in `out/<id>/` and tags
nothing on any remote; `--local` changes nothing. Exit 0 built, 2 the usage or no python3 ≥ 3.12, 1 otherwise.

### 2.1 Preflight (host, `build.sh`)

Before an id is taken it refuses a dirty tree (committed is enough; nothing is pushed), and a site that is no plain name
with a committed `system.conf`, holds a file git ignores (junk aside) or fails `site_validate` (§2.5a steps 1 and 7).

### 2.2 Version id and source snapshot (host)

`SOURCE_DATE_EPOCH`, the build instant, is taken once and passed to every container; the commit's committer time goes to
the image stage alone, as `TOWEROS_COMMIT_EPOCH` (§2.5 step 14). A build instant before the commit's time is a warning,
`build: WARNING: the build's time is before the commit's`: that build does not reproduce. N is the highest of this
clone's `toweros-*` tags of the day plus 1 (`for-each-ref` [E33]); the id must sort above every `toweros-*` tag (boot
§1.2), and neither `out/<id>/` nor `cache/inputs/<id>/` may exist yet (R188). Making its annotated tag allocates it, in
this clone; nothing is pushed (R175). `toweros-00000000.0` is reserved for a harness's relabelled fallback (§4).
Containers see only `git archive` of the tag, read-only at `/src`, never the working tree.

### 2.3 Builder image (host)

`FROM alpine:3.24.2@sha256:294b683c…77e6` (a multi-arch index) + tools, each package at the version `build/builder.lock`
holds (R191): one `name=version` line per installed package, `apk list -I` through `common.sh`'s `lock_lines`, in byte
order (`#` comments dropped). The Dockerfile carries the lock's sha256; the image is tagged
`toweros-builder:<sha256(Dockerfile)[:12]>`, built with `--provenance=false --sbom=false` under BuildKit (`docker buildx
version` answers and `DOCKER_BUILDKIT` is not 0). The manifest records its `apk list -I` hash; `keys_check` holds
`/etc/apk/keys` to `config/apk-keys.sha256`, the whole trust anchor (pkg §5). When a locked version is no longer served
(pkg §5), the Dockerfile installs every tool at its newest instead. build.py builds the builder before it tags an id and
runs `lock_check` in it: a package that writes the image (`LOCK_IMAGE`: BusyBox, coreutils, squashfs-tools, zstd, kmod,
apk-tools, mtools, dosfstools, sfdisk, musl, and their libraries, `lock_image`'s closure by the builder's apk db) off
the lock refuses the build, nothing tagged, fetched or logged (exit 1), unless `TOWEROS_BUILDER_DRIFT=warn`; another
package's drift warns. One line per package that differs; the manifest's `# builder` line records them all (`drift=`).
`sh build/bump-lock.sh` (`toweros-builder:bump`, built without the lock) writes the new lock and the Dockerfile's sha256
at once, once the builder built from them installs exactly that lock.

### 2.4 Fetch stage (container with network: `sh /src/tools/tw fetch <id>`)

`cache/inputs/<id>/`: `repo/{main,community}/x86_64/` (the frozen indexes, the closure of the base's and every module's
packages, the five fetched apks), `upstream/fetch/<sha256>` (every module's `[fetch]`, by its pin), `inputs.date` (=
`TOWEROS_INPUTS_DATE`), `inputs.key` (it hashes `fetch.py`) and `inputs.list` (`sha256  relpath`, written last).
- **One snapshot:** the closure and the five fetched apks resolve against the signed indexes `apk update` cached (`apk
  fetch --simulate --url`), byte-identical across the fetch [E35], and every download is of those (`apk fetch` takes no
  version, pkg §5); `apk verify` on every apk; an offline install of the set from the frozen repos must give rc 0 (not
  `apk add --initdb -s`: rc 99 on a fresh root [E36]). A `[fetch]` must pass its checksums line and its module's pin.
- `--inputs-from <old>`: local inputs only, hard-linked; `TOWEROS_INPUTS_DATE` stays the snapshot's (§3.14). **Automatic
  reuse** (R191, `reuse.sh`) takes the newest local inputs of a lower id that pass their `inputs.list`: whole, as
  `--inputs-from`, when their `inputs.key` and dl-cdn's current index hashes are unchanged; else `prev/`, their `repo/`
  hard-linked with their `inputs.list` in it, of which the fetch keeps each apk the list names whose `C:` and `S:` the
  new index repeats (none of a repo whose old index fails the list) and whose linked bytes still have the list's sha256,
  downloads the others and every `[fetch]`, and drops `prev/`. The proof installs only the set: `config/fetched`'s apks,
  and those of the closure that the set's `!name` constraints keep out, have `apk verify` and, kept, that sha256 alone.
  `--fetch`, and a failed fetch's retry, reuse nothing. `inputs.key`'s site line hashes each `[fetch]`'s module, name,
  version and URLs, not its pin (a new pin alone is downloaded by the upstream step); the check never fails a build.

### 2.5 Image stage (container: `docker run --rm --network none --memory 2g --memory-swap 2g`, default capabilities)

Unprivileged (no `--privileged`, no devices, no loop devices), `set -e`, umask 022; steps 0–11 build the base, 12 the
site's layer (generation 1), 13–16 write the base, its generation and the stick:
0. `caps_check` (pkg §2: the install's scripts need Docker's default capabilities): CapEff has CHOWN, SYS_CHROOT, MKNOD,
   not SYS_ADMIN; no `/dev/loop*`; logged `caps CapEff=<hex> loop=0`. `keys_check`. `lock_check` again (§2.3). 1.
   `sha256sum -c inputs.list`. 2. Offline install of `config/packages` and every module's packages (`site_packages`:
   upstream's and the site's own, enabled or not: the host never runs apk); never `apk add linux-lts` (kern §0). 3.
   Owners asserted: chrony's dir chrony's (the root's passwd and group), shadow 0:42, the bridge helper 0:36 4710. 4.
   Kernel side by named tar members only. 5. zfs-lts ↔ linux-lts ↔ zfs agree.
6. Overlay `rootfs/`, `modules/` → `usr/share/toweros/modules/`: 0:0, modes by the git exec bit, then `config/perms`.
   6a. Every module's `[fetch]` file from `upstream/fetch/` (`mod_fetch_all`): its sha256 (and extract-sha256), its
   mode, 0:0; a `to` that two fetches name is refused (`mod_pins`).
7. Root locked, its line held to `root:*::` (class 8; Alpine ships `root:::` [E4]: a stick with no seed would give a
   password-less root console); no `etc/libvirt/qemu/networks`; `var/lib/swtpm-localca` 36:34 0750 once `etc/passwd` and
   `etc/group` say qemu is 36 in kvm 34 (R187); `/init` → `/sbin/init`. 8. `bootstrap-modules`, `state-mounts`
   (`nvme/sys/{qemu,libvirt,log}`), `state-skel`. 9. Modloop, its modules gunzipped, every mtime and its
   `SOURCE_DATE_EPOCH` the later `builddate` of the `linux-lts` and `zfs-lts` apks (R191: the same bytes whatever the
   fetch), `mksquashfs -comp zstd -Xcompression-level 19 -b 1M` (kern §4); its sha256 is `TOWEROS_MODLOOP_SHA256`.
10. The closure of `bootstrap-modules` into the cpio, `modprobe -D` per name ([E37]): 32 files, 1,442,596 B (softdog
    among them, §3.4). 11. The base's manifest, `TOWEROS_EPOCH` = `SOURCE_DATE_EPOCH`. 12. The base's own `layer-build`
    (§2.5a) with `--epoch` that epoch and `--id` the build id (generation 1's id), into `gen/<id>/` (§2.8), as a host's
    `gen_build` writes it, from a copy (the staging root stays the base). `sites/<site>/` is copied to `site/`.
13. No man or doc path in the base (an assertion, pkg §2; class 3). 14. The base's `cpio -o -H newc | zstd -19 -T8`
    (`root_cpio`, R191): every mtime after the commit's time (`TOWEROS_COMMIT_EPOCH`) set to it, older ones kept (§2.2);
    `.` and the device nodes with their dirs first, then the names in byte order; `--renumber-inodes --ignore-devno`,
    then each device node's own number written back into that head (BusyBox zeroes it too, pkg §5); so one commit built
    twice from the same inputs, on one kind of file system, gives the same root (a directory's link count is the file
    system's). Owners and set-id bits kept: never `-R 0:0` or `chown -R` (kern §5.4). The build makes no device node
    (kern §5.1): the base's are the five `apk --initdb` makes (kern §0), which class 3 holds (§5.2).
15. `toweros/<id>/` = `vmlinuz intel-ucode.img rootfs.cpio.zst modloop.squashfs manifest cmdline SHA256SUMS`, the base:
    `manifest` the base's, `cmdline` = `config/cmdline` alone (an entry's options: §2.8).
16. `mkstick.sh --site site/ --gen gen/<id>` (§2.8) into `stick.img`, for class 12 alone (§2.9): generation 1's entry
    `<id>.conf` on the base. 17. Sizes logged, each on its stated basis: apk's `OK:` total, the staging tree's du, the
    cpio uncompressed, each file of the version dir and the dir; the layer's size too. 18. `own_outputs`.

### 2.5a The site's layer (`usr/libexec/toweros/layer-build`)

`layer-build --base-root DIR --site DIR --out DIR --epoch N --id GENID`, POSIX sh, as root; exit 0 done, 2 refused or a
check failed (OUT untouched), 1 a step failed; `sites/README.md` holds every key and module contract. 1. Parse and
validate `system.conf` and the modules: one `system.conf: [kind name] key: …` line per error. 2. The enabled modules'
packages must be in the base (`layer_need_packages`, before the copy), else `layer: module M needs P…: build a base with
them`; nothing runs apk or fetches. 3. Copy the base; a link in the site source is refused. 4. `render_own`,
`render_edits` (§3.15). 5. Each module's files, templates, perms and `render.sh` (a chroot with only `PATH`, `LAYER`,
`OPT_*`; its `[fetch]` files are the base's, §2.5 step 6a); every other write passes `layer_put` (no `..`, no parent out
of the root). A `[module]`, `[option]` or `[fetch]` name in a `module.conf` is `[a-z][a-z0-9-]*`, a `[service]` name
`[a-z0-9][a-z0-9._-]*`: `sc_validate` refuses any other (R180). 6. The site's `rootfs/`, `perms`; the source →
`etc/toweros/site/`; then the generation's `etc/toweros-manifest` (§2.6, `layer_toweros_manifest`), a path of the layer.
The site's own files (`rootfs/`, its modules' `files/`, the copy) are laid 0:0, 0644, and the dirs they make 0755,
whatever their modes; `perms`, the site's and a module's, sets any other mode; an upstream module's files keep their
exec bit. 7. Every check before a verdict: `layer_checks` (with every module's pin, enabled or not: `mod_pins_check`, as
check.sh class 3; no `state-mounts` mountpoint at or under a link of the root, and no last line without its newline),
`layer_refusals` (only static `ip4` + `gw4` on `[bridge br0]` over `[nic lan0]`, no `[user]` but root, no `bdfs` without
`ids`: what bless judges; no replica bound to fail), every `checks.sh`, `layer_names`; a miss: `check: FAIL layer|module
NAME|site: …`. 8. `layer_diff` refuses a removed base path, a change in `dev/ proc/ sys/ run/ tmp/`. 9. `layer.manifest`
(`base`, `site`, `epoch`, `cmdline`, `fetch` (an enabled module's pin), `service`, `restart`, `restart-full`,
`boot-only` (§3.12d), `path TYPE MODE UID:GID SHA256|TARGET|- PATH`, a path's fields from layer.sh's one formatter
(`layer_rec ROOT P` gives one path's, `-` when it does not exist), `etc/shadow`'s sha256 taken with root's fields 2 and
3 as every layer holds them, `*` and empty; every reader goes through its one parser, `layer_recs`) and
`layer.cpio.zst`: the same base (its `TOWEROS_EPOCH` is `--epoch`), site and generation id give the same bytes, from
image.sh or on a host (§3.12a); the layer's `etc/toweros-manifest` says the id (`TOWEROS_ID`).

### 2.6 Manifest format (`toweros/<id>/manifest`, the base's; `/etc/toweros-manifest`, the generation's)

```
TOWEROS_ID=toweros-20261003.1
TOWEROS_BASE=toweros-20261003.1               (a generation's only: its base's id)
TOWEROS_BUILD_DATE=2026-10-03T18:42:07Z
TOWEROS_EPOCH=1759516927                      (the build date in seconds: a layer's --epoch, on any host)
TOWEROS_INPUTS_DATE=2026-10-03T18:40:11Z      (the Alpine snapshot's; kept by --inputs-from)
TOWEROS_GIT_REV=<40 hex>
TOWEROS_KVER=6.18.54-0-lts
TOWEROS_ALPINE=3.24.2
TOWEROS_FEATURES=samba,nfs                    (/etc/toweros-features order; empty without the modules)
TOWEROS_PROFILE=release                       (always, §2.11)
TOWEROS_MODLOOP_SHA256=<64 hex>
# index main|community <DESCRIPTION> <sha256 of APKINDEX.tar.gz>
# inputs-from toweros-…                       (only on --inputs-from builds)
# pkg <one `apk list --installed` line each>
# input <apk> <sha256>                        (×5: linux-lts zfs-lts intel-ucode systemd-boot zfs-scripts)
# efi systemd-bootx64.efi <sha256>
# upstream beszel-agent <version> binary=<sha256> tarball=<sha256>   (only with [module beszel])
# layer site=<sha256 of the site source>
# builder toweros-builder:<tag> image=<image id> tools=<sha256 of the builder's apk list -I> drift=<lock_check's>
                                              (drift=none, or [!]NAME:LOCKED>INSTALLED,… with - for absent, ! for a
                                              package that writes the image: §2.3)
```

The base's manifest (`toweros/<id>/manifest`, its cpio's `/etc/toweros-manifest`) has no `TOWEROS_BASE`, `# upstream` or
`# layer` line and empty features. The running system's is its generation's, which `layer-build --id` writes into the
layer over the base's: the base's lines, `TOWEROS_ID` the generation's id with `TOWEROS_BASE` right after it, and the
layer's features, `# upstream` and `# layer` lines; `TOWEROS_INPUTS_DATE` stays the base's (§3.14). Headers are unquoted
`KEY=value` and body lines start with `# `, so `. /etc/toweros-manifest` is safe. `TOWEROS_MODLOOP_SHA256` ties the
modloop to the cpio it boots with. The VM firmware is the `ovmf` package's: its `# pkg ovmf-` line.

### 2.7 SHA256SUMS

`SHA256SUMS` sits in the version dir and lists the six files by bare name (and `toweros/<id>/` holds nothing else).
tower-update holds its copy of the base to the hash of this file (§3.12 steps 3–4, `--sums`).

### 2.8 The stick (`build/mkstick.sh`) and provisioning (`build/provision.sh`)

One GPT partition `TOWEROS` (FAT32), all that sd-boot reads (R174):

```
EFI/BOOT/BOOTX64.EFI
loader/loader.conf                 timeout 3 + reboot-on-error yes (a failed start reboots, boot §1.5); no default
loader/toweros-bootx64.sha256
loader/entries/<id>[+L[-D]].conf   one per generation (entry_conf)
toweros/<base>/                    a base: the seven files of §2.5 step 15
gen/<id>/                          a generation: layer.cpio.zst, layer.manifest, base, SHA256SUMS
site/                              the host's site source, laid out as sites/<name>/
seed/                              the host keys and root.hash (below), installed at every boot (§3.2 step 10)
```

**A generation** is a base and a layer of settings built on it from `site/` (R174): its entry boots the base's kernel
and initrds, then `/gen/<id>/layer.cpio.zst` over them. `gen/<id>/base` holds its base's id and a newline (`gen_base`,
§3.1); its `SHA256SUMS` lists `base layer.cpio.zst layer.manifest` by bare name. Its id has the versions' grammar and
sorts above every entry (`gen_mint`). `site/`, the host's one source of its settings, is written on the host only by
`tower-config edit` (§3.12c); a file is removed from it under the stick lock (README §7), or with the stick pulled. A
stick with no `site/` or `gen/` keeps booting what it holds; the writers refuse it (§3.12, §3.12c).

Entry text (`entry_conf`, the one generator; no `root=` or `console=`); a version's own entry, before generations,
has `<base>` = `<id>`, no `/gen/` line and its version dir's `cmdline`:

```
title towerOS <id>
linux /toweros/<base>/vmlinuz
initrd /toweros/<base>/intel-ucode.img
initrd /toweros/<base>/rootfs.cpio.zst
initrd /gen/<id>/layer.cpio.zst
options <the layer manifest's cmdline words> <the base's cmdline>
```

`mkstick.sh -o OUT.img --efi FILE [-s SIZE=2G] [--seed DIR] [--part-uuid UUID] [--site DIR] [--gen GENDIR[=ENTRY]]...
VERSIONDIR[=ENTRY]...` writes it without a loop device: each VERSIONDIR as `toweros/<id>/` (the files its `SHA256SUMS`
lists, and that file), `--site DIR` as `site/` (a link in it refused), each `--gen` as `gen/<its dir's name>/`, whose
`base` must name a VERSIONDIR, with the entry `<ENTRY>.conf` (default the name; options as above, exactly, R175); with
any `--gen` the versions get no entry of their own, else one `<ENTRY>.conf` each; an optional `seed/` (`--seed DIR`:
exactly the files the environment's `SEED_FILES` names, its caller's list), no `random-seed` (boot §1.4). It reads it
all back (each `SHA256SUMS`, the efi, each entry against `entry_conf`); a miss removes OUT, exit 1 (a usage error exits
2, nothing written). 2 GiB holds ≈ 0.22 GB per base × (2 kept + 1 copying), §3.12a's keep set; a layer is about 13 KB
(§2.10). **Provisioning runs where the seed is: the seed never travels**: `provision.sh [--local] [--no-seed | --seed
DIR] -o … <id>[=ENTRY]...` runs the id's own `git archive <id> build rootfs/usr/lib/toweros/lib.sh` (every tag ever
built must still provision), output 0600, from this clone's `out/` (`--local` changes nothing): each
`out/<id>/toweros/<id>/` (an older build's `NOT-MIRRORED` marker skipped) and `out/<first id>/systemd-bootx64.efi`
(which must hash to `# efi`). Each id's tag must be the commit its manifest's `TOWEROS_GIT_REV` names (R188). An id
whose build made a generation (`out/<id>/gen/<id>/`) goes on as one: `--site` the first id's `out/<id>/site/`, one
`--gen` per id with its entry (or `=ENTRY`), each gen dir's `SHA256SUMS` checked first; an id built before generations
makes the old layout. Every check runs before the first write, and any refusal (the usage, a mix of layouts, none of
`--seed`, `TOWEROS_SEED` and `--no-seed`, a mount path with whitespace or `:`) exits 2, nothing written. mkstick runs in
`toweros-builder`, built from the first id's own `build/Dockerfile` (§2.3's tag, in the host's arch) when the box lacks
it, the one networked step, which sees no seed; the mkstick container has `--network none`, runs as the invoking user,
mounts every input and the seed read-only and writes into a mode-700 work dir next to OUT, which provision moves into
place (R188). The seed (`build/seed.sh DIR`, mode 700) holds exactly `SEED_FILES`,
`ssh_host_{rsa,ecdsa,ed25519}_key{,.pub}` + `root.hash` (a SHA-512 crypt line: the root console's password, never in
git): any other seed dir is refused. **One partition GUID per stick:** toweros-early mounts only the partition sd-boot
started from (`LoaderDevicePartUUID` [E29]), so a spare stick is never counted, blessed or updated.

### 2.9 Retention

The build deletes only `out/<id>/stick.img`, once its check passes (R197): `out/<id>/` and `cache/inputs/<id>/` stay
until removed by hand (R175). The version dir is `out/<id>/unchecked/<id>/` (the containers' `/out/toweros/<id>/`) until
its check has passed, `out/<id>/toweros/<id>/` from then on (R204). A build whose image or check stage fails or is
stopped by a signal (a HUP too, but under `nohup`) is quarantined, its tag and stick kept: its `SHA256SUMS` becomes
`SHA256SUMS.failed`, which provision.sh and tower-update refuse.

### 2.10 Numbers re-checked against the facts

The sizes hold for any site: the base carries every module's packages and `[fetch]` files (§2.5 steps 2 and 6a, R174).

| Quantity | Measured | Limit it sets |
|---|---|---|
| RAM root (≈ the uncompressed cpio) | 219.8 MB, package set [E36]; 278.3 MB, the base with every module's packages and `[fetch]` files (252.1 MiB in 213 packages; the example site, 2026-12-08) | check.sh warns above 0.35 GiB (measured + 10 %, rounded up): a site whose own modules `[fetch]` about 52 MB of programs, ≈ 330 MB (R176) |
| rootfs cpio (zstd -19) | 62.5 MB [E12]; 76.7 MB, the same base; 98.9 MB, a site whose own modules `[fetch]` about 52 MB of programs (R176) | warns above 110 MB (measured + 10 %, rounded up to 5 MB) |
| per base on the stick (`toweros/<base>/`) | ≈ 0.22 GB (modloop 113.6 MB at zstd-19/1M, §2.5 step 9; 2026-12-08); 242 MB, a site whose own modules `[fetch]` about 52 MB of programs (R176) | check.sh warns above 0.30 GB (measured + 10 %, rounded up to 0.05 GB); the 2 GiB partition (§2.8) |
| per generation on the stick (`gen/<id>/`) | `layer.cpio.zst`: 7,374 B in 13 paths for the template; 13,434 B in 36 paths (48,152 B uncompressed) for a site with all six modules (`tests/fixtures/sites/full/`), on the base of 2026-12-08 | none |
| a layer build on the host (§3.12a) | 562 MiB of RAM for a RAM root of 274 MiB: the base unpacked and layer-build's copy of it (552 MiB in scratch), and the tools; some 630 MiB with a guest and a bulk write beside it (a VM of 3,000 MiB, 2026-12-27) | gen_build refuses below 1 GiB of `MemAvailable` plus what the ZFS cache can give back (its size over `c_min`, at most what its lists can evict), and below 128 MiB of `MemAvailable` alone (R212) |
| build RAM | peak 1.68 GB, page cache included [E11] | `--memory 2g` |

### 2.11 One build profile, release; no VM snapshot

Every build compresses at zstd level 19 (§2.5 steps 9 and 14) and writes `TOWEROS_PROFILE=release`; a
`TOWEROS_PROFILE=dev` build cannot ship: check.sh and tower-update refuse it. No booted VM is snapshotted.

## 3. Runtime components

### 3.0 Boot timeline and shared state

```
sd-boot 260.2 ─ renames <id>+L-D → <id>+(L-1)-(D+1); sets LoaderBootCountPath, LoaderEntrySelected, LoaderEntries,
                LoaderDevicePartUUID; loader.conf reboot-on-error yes → a failed start reboots after 5 s
kernel ─ unpacks builtin cpio (/dev/console) + ucode cpio + rootfs.cpio.zst + a generation's layer.cpio.zst into
         tmpfs, in that order, execs /init → busybox init
inittab ::sysinit: openrc sysinit   devfs sysfs watchdog toweros-early(backstop&) cgroups udev udev-trigger udev-settle
        ::sysinit: openrc boot      modules hwclock hostname sysctl networking(+localmount,fsck,root) sshd toweros-bless(&)
        ::once:    openrc default   zfs-import tower-state syslog klogd pstore-archive chronyd acpid smartd zfs-zed crond
                                    virtlogd libvirtd libvirt-guests beszel-agent zfs-import-hdd(&)
reboot/poweroff ─ ::shutdown: toweros-deadline (hold; SIGKILL watchdog daemon) ─ ::shutdown: openrc shutdown (killprocs mount-ro)
```

| `/run` path: its only writers | Readers | Meaning |
|---|---|---|
| `toweros.hold`: operator, toweros-early (stop), toweros-deadline (every shutdown, R200) | backstop, bless (every iteration) | no bless action, no backstop |
| `toweros.noimport`: toweros-early (stop) | the importers, tower-state, pstore-archive, bless | as the cmdline flag; implies hold |
| `toweros.bless-done`: bless | backstop | disarms the trial deadline |
| `toweros/early`: toweros-early | backstop, tower-health | `ok` or the reason, before any shell, stop or reboot |
| `toweros/trial`, `trial.unrenamed`: toweros-early | bless, backstop, tower-health | this trial's entry file name |
| `toweros/backstop.{trial,disarm}`: toweros-early; `disarm` bless too (the trial passed) | backstop | deadline armed; disarmed |
| `toweros/last-shutdown`: tower-state | tower-health | `clean`/`unclean`/`unknown` |
| `toweros/last-reboot`: toweros-early | tower-state | the previous boot's records, boots' fields: `hard-reboot=`, `bless=`, `maintenance-stop=` (R190) |
| `toweros/stick.lock`: bless, gen.sh's `gen_install` (tower-update, tower-config boot, a switch's confirm), tower-config edit and switch, tower-reboot (flock) | — | serialises the stick's writers |
| `toweros/switch/`: tower-config switch (made under the stick lock; `deadline`, `at` through `sw_arm`; `applied`, `failed`), the effects (`deadline`, `at`: re-armed), its timer (`timer`, `timer-ended`, `rebooting`, `synced`), `sw_confirm` (`from` after a failed write, or ID after a kept one it cannot rename away; takes it away) | gen_install, tower-config, tower-update, the timer | a pending live switch (§3.12d); in RAM, so any reboot ends it |
| `toweros/stick-check`, `vm-backup` (+ `.lock`): their programs | tower-health | results while /var/log is not `nvme/sys/log` |
| `watchdog.pid`: busybox watchdog | deadline, backstop, bless, tower-health | the daemon |

**efivars** (sd-boot's `TW_GUID`, towerOS's `TW_GUID_TW`) are immutable, even one the OS just made: a write is `chattr
-i` then one `write()`, a delete `chattr -i` then `rm -f`, by hand too (boot §3). `LoaderEntryOneShot` is written by
toweros-early (§3.2), bless (§3.6) and the backstop (§3.3); `LoaderEntryDefault` by bless's twin pin (§3.6);
toweros-early deletes a `LoaderEntryDefault` or `Preferred` naming no blessed entry (§3.2 step 9); `gen_install` deletes
those and `LoaderConfigTimeout` (a menu key persists it over loader.conf's, `menu-force` too, which stops every
unattended boot: boot §1.3). Under `TW_GUID_TW`: `TowerOSHardReboot`, `tw_hard_reboot`'s reason (§3.1);
`TowerOSFailedTrial`, bless's mark (§3.6), cleared by bless or `gen_install`; `TowerOSNewTrial`, the trial `gen_install`
wrote last (§3.12a step 9), and `TowerOSEarlyFails` (`tw_early_count`, §3.1; toweros-early's ok deletes it too, §3.2
step 12), both deleted by bless once blessed; `TowerOSBlessVerdict` (§3.6); `TowerOSCleanStop` (§3.9). toweros-early
reads and deletes `TowerOSHardReboot`, `TowerOSBlessVerdict` and `TowerOSCleanStop` each boot (§3.2 1b).

### 3.1 `usr/lib/toweros/lib.sh` (sourced by every runtime script; `TW_LIB` overrides its path)

Roots `TW_EFIVARS TW_SYS TW_PROC TW_RUN TW_DEV TW_ETC TW_STICK TW_VARLOG TW_KMSG TW_MODULES TW_MODLOOP TW_HDDSRC`
(`/mnt/hdd/backups/toweros`), `TW_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f`, `TW_SYSRQ_GUARD_S=30`. Others rely on:
- `tw_flag hold|noimport`: the cmdline word `toweros.<f>` **or** `$TW_RUN/toweros.<f>` (noimport implies hold); `tw_flag
  shell`: **the cmdline word only** (no `/run` file turns on the early shell; no mode: §4).
- `opt_refused WORD` (R174), the one rule of every writer and check of an entry's options, refuses `root=*`,
  `softdog.*`, `console=*`, `efi_pstore.*`, `firmware_class.path=*`, `module_blacklist=*` and `initcall_blacklist=*`,
  each with `-` for `_` too, a bare `--`, and a word with a `"` or a byte outside 0x21–0x7e (why each: lib.sh's header):
  `a word no entry carries: <WORD>`; any other word is carried as it is.
- `efivar_set`: VALUE `^[A-Za-z0-9._+-]+$`, `chattr -i`, then **one** write (boot §3). `entry_parse`:
  `^(toweros-[0-9]{8}\.[0-9]+)(\+([0-9]+)(-([0-9]+))?)?\.conf$` → `E_ID`, `E_LEFT` (empty = blessed), `E_DONE`;
  `id_cmp`: date then N, sd-boot's order for our ids (boot §1.2); `booted_id`: `LoaderEntrySelected`, else the
  manifest's id; `release_ok DIR`: DIR's manifest is not a dev build.
- `entry_after ID`: the first id older than ID that `LoaderEntries` lists after ID (sd-boot's menu order, read without
  the stick): never ID again, never a newer one and never one of sd-boot's own entries
  (`auto-reboot-to-firmware-setup`). `tw_new_trial`: the id in `TowerOSNewTrial`, `gen_install`'s mark of its trial.
  `tw_early_count ID`: one more early failure in a row of the trial ID before the stick is read, or boot of the
  unrenamed one (§3.2 step 9b), in `TowerOSEarlyFails` = `COUNT.ID` (another id starts at 1), at most
  `TW_EARLY_FAILS=3`; one write, none while it stays (R184, R201).
- `tw_token MAX TEXT…`: TEXT as one word `efivar_set` takes and a `boots` field holds (each other byte `_`, MAX bytes,
  `unknown` for none). `tw_try CMD…`: CMD with its stderr in a file in RAM (never a pipe), `TW_ERR` its last two lines
  with text as one (≤ 200 B), which a failure's log line ends with (zfs-import, import-hdd, tower-state); never for a
  CMD that starts a daemon. `tw_uptime`: `/proc/uptime`'s whole seconds, rc 1 when it does not read.
- `entry_conf ID OPTIONS [BASE]`: the entry text (§2.8), the one generator; with BASE, a generation's. `gen_base ID`:
  the first line of `gen/ID/base` on the stick, else ID (a version is its own base). `gen_mint [CANDIDATE]`: its new id:
  CANDIDATE when it sorts above every entry and no entry or `gen/` dir has it; else `toweros-D.N`, D the later of today
  (UTC) and the newest entry's date, N one above the highest of D among the entries and `gen/` dirs (else 1).
- `stick_find`: `blkid -t PARTUUID=<LoaderDevicePartUUID, lower-cased>` (`LABEL=TOWEROS` without sd-boot), rc 0 one, 1
  none, 2 several ([E39]); `stick_sync` = `sync -f $TW_STICK`, **never** a bare `sync` (a suspended pool blocks it).
- **A cut's damage** (R202): a cut amid a flush can leave a name on clusters the FAT has as free; the next removal of it
  makes the kernel set the stick read-only. `stick_ordered CMD…` runs CMD with the stick mounted `sync`, then `async`
  again, so that a name goes before its clusters are freed and comes after they are taken: every removal, new dir and
  small file goes through it, never a base's copy nor a rename. `stick_mv TMP FILE` renames over FILE, the old FILE held
  open until the rename is synced. Neither makes a stick the kernel set read-only (`stick_gone_ro`) writable again:
  gen_install and `tower-config edit` then fail, their line ending with the way out (`stick_gone_said`: run it again, up
  to three times, then `fsck.vfat -a` on the pulled stick).
- `entry_rename`: the only way to rename an entry, under the stick lock (§3.6 when it cannot take it); never a `mv` onto
  an existing name ([E30]). With NEWNAME there or more than one entry file of the id, a twin among the names it touches
  (those files, NEWNAME, NEWNAME.tmp) refuses it: rc 3, nothing renamed, each pair logged as a record of its own; else
  every name but FILE is removed (`stick_ordered`), synced, and FILE renamed, synced: never a copy. A NEWNAME.tmp alone
  is left as it is, and FILE that is NEWNAME already (`-ef`), the id's one entry file (a `+0-D` trial marked bad): rc 0,
  nothing done. rc 1: any other failure, each logged there and by its caller.
- **Twins** (R178): `entry_twins` lists each non-empty `loader/entries/*.conf.tmp` with the bytes of an entry file of
  its id, and each two entry files of one id with the same non-empty bytes; `dir_twins` each `gen/<id>.tmp` or
  `toweros/<id>.tmp` whose whole tree (`diff -r`) is that of `<id>` beside it, two empty dirs too; a pair they cannot
  read whole counts, `unread`. Each is `TMP KEPT` (`twin_order`: a `.tmp` is TMP; of two entry files KEPT is the
  counter-less one, else the one with fewer tries left), but a counter-less entry beside a counted one of a trial bless
  did not bless is TMP (`twin_unblessed`: in entry_rename's rename to a counted name, and of bless's mark,
  `tw_failed_trial`, §3.6). `twin_said [-u] TMP KEPT`, logged a record per twin, says the way out (R178 item 4).
- `wd_drop`: SIGKILL the daemon if its comm is `watchdog`, the last ping: softdog panics one timeout later and
  `panic=10` resets (§3.4). `tw_sysrq_guard [FILE]`: a 30 s sysrq-`b` guard, spawned, stood down when FILE exists by
  then. `tw_hard_reboot`: arm one (no stand-down), record `TowerOSHardReboot` (`tw_token`, 120 B), remount the stick ro,
  `reboot -n -f` (sysrq `b` skips `device_shutdown()`, which can block [E28]); never syncs. `cold_verify`: drop the page
  cache, then `sha256sum -c`; a `SHA256SUMS` with a line of another form fails (GNU's `-c` skips it, exit 0).

### 3.2 `toweros-early` (`etc/init.d/toweros-early` → `usr/libexec/toweros/early`)

Sysinit, `after devfs sysfs watchdog; before udev cgroups`. It mounts the booted stick at `/media/stick`
(`ro,nodev,nosuid,noexec,uid=0,gid=0,fmask=0177,dmask=0077`: the seed's keys are root-only), its base's modloop,
installs the seed and writes `/run/toweros/early`. A failure goes to `early_fail <reason>`: −1. Once per boot: an
existing result is printed, exit 0/1, nothing touched.
0. Unless hold, start the backstop (§3.3, its early guard). 1. efivarfs (→ `efivarfs`).
1b. **The previous boot's records** (R190), at every boot, hold and noimport too, before anything can fail:
   `TowerOSHardReboot`, `TowerOSBlessVerdict`, `TowerOSCleanStop` read and deleted, into `/run/toweros/last-reboot` as
   `hard-reboot=<reason> bless=<verdict> maintenance-stop=<boot_id>` (those present, each a `tw_token`) and kmsg;
   tower-state appends them to `boots` (§3.9). One whose delete fails, or that reads empty, is said in kmsg alone.
2. **Trial** = `countpath_file` succeeds: `/run/toweros/trial` and, unless hold, `backstop.trial`, before the stick
   wait. 3. `modprobe vfio-pci`, then `vfio_iommu_type1` (→ `vfio`): vfio-pci claims first.
4. The other bootstrap modules (→ `modules`), every USB host controller's among them; efi_pstore enabled **after** its
   load (R206): its parameter written or, read-only from linux 6.18.69, the module reloaded with it; never by a
   modprobe.d line: check.sh class 10 and every layer build refuse an `options`, `install`, `remove`, `softdep` or
   `alias` line that applies to it, a pattern's too, in any `modprobe.d` file, read as kmod 34 reads it (modules.sh's
   `modprobe_lines`), and a name there they cannot read as a file; `opt_refused` one on an entry's command line.
5. **Stick:** 60 × `stick_find`, 1 s apart; rc 2 → `stick-ambiguous`; none → `stick` (§2.8). 6. Mount (→ `stick-mount`).
7. **Unrenamed trial:** the booted id has no `<id>.conf`, and sd-boot's rename failed [E29] (no `LoaderBootCountPath`;
   of a cut rename's two names, the one it booted, R210) or never reached the stick (its file is not there, R201):
   `/run/toweros/trial` the name on the stick, plus `trial.unrenamed` (§3.3, §3.6). Else a missing file is bless's.
8. A trial with no other blessed entry: `backstop.disarm`.
9. `LoaderEntryDefault`/`Preferred` naming no blessed entry are deleted ([E29]).
9b. **An unrenamed trial's boots** (R201) count in `TowerOSEarlyFails` (`tw_early_count`), each once, after step 7's
   marker. After 3 in a row unblessed, the next one, `unrenamed-trial`, OneShots the newest other blessed, deletes the
   count and `tw_hard_reboot`s; with no other, a OneShot not written or a hold, it boots on, said.
10. **Seed:** each file judged alone (`root.hash` sets root's fields 2 and 3, its hash and date, by `chpasswd -e`); a
    bad or missing one is logged, **never fatal** (root stays locked, §2.5 step 7).
11. **Modloop:** the base's, `toweros/<gen_base of the booted id>/modloop.squashfs`: present (→ `modloop-missing`), its
    sha256 the manifest's (→ `modloop-corrupt`; a generation's manifest keeps its base's line, §2.6), mounted (→
    `modloop-mount`), the kernel's `modules.dep` there (→ `modloop-kver`).
12. `TowerOSEarlyFails` deleted (no write when absent; an unrenamed trial's stays: 9b), then `ok`.

**`early_fail`** records the reason, then takes the first branch that matches; **stop** = `/run/toweros.noimport` +
`/run/toweros.hold`, a console message, rc 1: a maintenance boot, no reboot, with the seed's login, or none before the
stick is read, said (no `sulogin` [E5]; `toweros.shell`, typed at sd-boot's menu, is the one shell with no login). Past
branch 1 its reads and OneShot write run under a sysrq guard (`tw_sysrq_guard`), which a stop's noimport stands down.
1. `toweros.shell`: a root shell on tty1. 2. `stick-ambiguous`: stop (a human removes the copy). 3. A trial:
   `tw_hard_reboot` (burns a try). Before the stick is read (step 7 may yet find the rename lost) it counts too
   (`tw_early_count`, R201), and the 3rd in a row OneShots `entry_after` it, if there is one. 4. `LoaderEntrySelected` ≠
   `LoaderEntries`' first (a OneShot fallback, a pin, a menu pick): stop, decided without the stick. 5. No stick or
   efivars: `tw_hard_reboot`; for the trial `gen_install` marked (`tw_new_trial` = Selected), counted alike (R184): the
   3rd in a row OneShots `entry_after` Selected, and with none, or a OneShot not written, stops.
6. Unrenamed trial: OneShot the newest other blessed, `tw_hard_reboot`; none: stop. 7. A blessed default boot: OneShot
   the newest other blessed (if any), `tw_hard_reboot`.

### 3.3 Backstop (`usr/libexec/toweros/backstop`)

**Early guard**, every boot: fire at start + 300 s unless `/run/toweros/early` exists (early's worst case is ~60 s; kern
§1). On a trial not marked unrenamed, sd-boot's counted one (R201) or the one `gen_install` marked, selected, the fire
counts as an early failure (`tw_early_count`, R184): the 3rd in a row OneShots `entry_after` it, if there is one.
**Trial deadline:** with `backstop.trial`, fire at start + 720 s unless bless-done, a hold or `backstop.disarm` (polled
every 10 s); an unrenamed trial's OneShot is written first. **Fire** = `wd_drop` and a sysrq guard (`tw_sysrq_guard`, no
stand-down) before any efivar (R184 item 4), then those reads and writes, then `tw_hard_reboot`: never a sync (boot §6),
never the stick lock, kmsg only; time is `tw_uptime`.

### 3.4 Watchdog service (`etc/init.d/watchdog`, replaces busybox-openrc's)

busybox `watchdog -T 360 -F /dev/watchdog`, oom −1000, `before toweros-early udev` (not `need dev`, which waits for
udev); `start_pre` loads softdog and fails unless `/dev/watchdog` appears. **softdog** (never the PCH TCO: a firmware
that locks it to its SMI handler never lets it reset the board): `nowayout=1 soft_panic=1`, `blacklist iTCO_wdt`; it
fires 360 s after the last ping and panics, `panic=10` resets, so a shutdown has ~360 s. Armed **before toweros-early**,
so the stick wait and the modloop mount are covered. If it fails, the boot goes on and a trial fails bless's L9. Gap: a
hard lockup (IRQs off) resets nothing: the kernel only logs it, by choice (no `nmi_watchdog=panic`,
`hardlockup_panic=0`: the guests keep running until a human acts on the report).

### 3.5 `toweros-deadline` (`usr/local/sbin/toweros-deadline`) and the inittab

The program sets `/run/toweros.hold` (a failed write said), so that no trial is judged while the shutdown stops what
bless checks (R200), then `wd_drop`: it always exits 0, never blocks, never syncs. `etc/inittab` (baked, complete):

```
::sysinit:/sbin/openrc sysinit
::sysinit:/sbin/openrc boot
::once:/sbin/openrc default
tty1::respawn:/sbin/getty 38400 tty1
ttyS0::respawn:/usr/libexec/toweros/serial-getty
::ctrlaltdel:/sbin/reboot
::shutdown:/usr/local/sbin/toweros-deadline
::shutdown:/sbin/openrc shutdown
```

No `::wait:` and no `::reboot:` line (with Alpine's patch it replaces every `::shutdown:` action, boot §6). The deadline
drops the watchdog before OpenRC stops anything: softdog bounds a shutdown (with no daemon to drop, nothing does).

### 3.6 `toweros-bless` (`etc/init.d/toweros-bless` → `usr/libexec/toweros/bless`)

Boot runlevel, `after sshd`, backgrounded; acts only on the trial `/run/toweros/trial` names. **Declines** (bless-done,
exit 0): no trial, a hold, no other blessed entry (a lone `+0` loops); the trial file gone: exit **without** bless-done,
and the backstop ends the boot. **Local checks**, each probe under `timeout 30`: L1 `nvme` `ONLINE` or `DEGRADED` (a
pool suspended after its mounts fails it); L2 every `state-mounts` line mounted (as tower-state mounts them, §3.9); L3
`VFIO_BDFS` on `vfio-pci`; L4 `HOST_USB_BDF` on a USB host driver; L5 br0 up, lan0 carrier; L6 `HOST_IP4` on br0; L7
sshd itself listening there, on any port (`netstat`'s PID, its `comm`; R210); L8 libvirtd answers, every autostart
domain runs; L9 the watchdog daemon holds `/dev/watchdog`, `nowayout` 1. Values from `/etc/toweros/host.conf` (the
layer's, §3.15), never its own (R173): empty `VFIO_BDFS` or `HOST_USB_BDF` pass; with no such file L3, L4, L6, L7 and S1
fail, logged. The soft check S1 arpings the router (`HOST_GW4`). Every boot runs all.
- **Soak** (a blessed entry is never counted, boot §1.2): every 10 s, a hold first, then L1–L9 and S1; **bless** once
  uptime ≥ `BLESS_AT_S` (540) after 6 passing iterations with S1 passing now; at `BLESS_DEADLINE_S` (600) a failing
  L-check **marks bad**, anything else **soft-reboots**. A panic after bless is a monitor's to report.
- **Bless:** a write probe to `/var/log/toweros/bless.log` + `sync -f`, no timeout (a suspended pool blocks it: the
  backstop ends the boot); the stick lock; the hold again; `backstop.disarm`, said (a slow stick is no failure, R210);
  rw; bless's mark of this id cleared, then `twin_pin`'s pin, a Default naming that fallback, no other (`unpin`; a clear
  that fails is logged, with the way by hand); `entry_rename` to `<id>.conf`, sync, ro; bless-done; the `blessed` line
  and verdict; then `TowerOSNewTrial` and `TowerOSEarlyFails` deleted (R184, R201). A stick lock that cannot be taken
  (its file does not open, or `flock` fails twice) is logged and the hold read all the same; the bless is tried again
  each poll; with no lock by the deadline it soft-reboots (`no stick lock to bless it`). **A stick that refuses the
  bless of a trial that passed** (a twin (§3.1, R178), no remount rw, a failed rename or sync) reboots nothing, as the
  next boot needs it (R210): ro, bless-done, the verdict `twin`, `stick-refused` or `not-renamed` (no write tried), the
  way out logged, `tower-stick-check` started apart, early's count (9b) deleted; the trial runs on, its counter kept
  (§3.14's `tower_boot`). A bless-done that cannot be written is logged; the backstop, if armed, ends the boot.
- **Mark bad:** under the lock, rename to `<id>+0-<done>.conf` (a trial on its last try has that name already: left as
  it is); when that fails, `LoaderEntryOneShot` = the newest other blessed entry, and when a twin refused it, `twin_pin`
  (R178 item 5): the mark `TowerOSFailedTrial` = the id (when it fails, the pin only with a counter-less twin of the
  trial there), then `LoaderEntryDefault` = that entry, until an install clears both (§3.12a steps 4 and 9), each write
  that fails said, and `tower-stick-check` started apart. With L1 or L2 failing (`L1(probe)` too), the verdict,
  `marked-bad <failing>: <what L1 and L2 saw>; <the rename>` (`tw_token`, 200 B), goes to the NV efivar
  `TowerOSBlessVerdict` too, before bless-done, a failed write said (R190). Then with L9 failing `tw_hard_reboot`; else
  bless-done, `wd_drop`, `reboot`. **Soft reboot:** bless-done, `wd_drop`, `reboot` (an unrenamed trial is counted down
  first under the lock, a failed rename as mark bad's; its count of boots stays, §3.2 step 9b). A lock that cannot be
  taken for these two is logged, the hold read, and the rename goes on without it. Its `bless.log` line gets 2 s.

### 3.7 `zfs-import` (`etc/init.d/zfs-import`, replaces zfs-openrc's)

Default runlevel, before tower-state; skipped with noimport. `zpool import -N -d /dev/disk/by-id -o cachefile=none
nvme`, retried 30 s, then `zfs mount -R nvme`; a failure is rc 1. The last two lines of its stderr (`tw_try`, §3.1) end
each failed try's kmsg line and the final failure's eerror. No export at shutdown; no `/etc/hostid`.

### 3.8 `zfs-import-hdd` (`etc/init.d/zfs-import-hdd` → `usr/libexec/toweros/import-hdd`)

Backgrounded after libvirtd: 1. noimport → exit; 2. `hdd` alone (`zpool import nvme hdd` renames nvme to hdd), then `zfs
mount -R hdd`, and `-R nvme` for a key loaded since §3.7; 3. each pool of `/etc/toweros/import-pools` (`import = yes`),
hdd or not: imported so, never `-f`, its datasets mounted one by one, none over the running system, nvme or hdd (R209);
4–5. with hdd, once 3 ends (samba in 120 s at most, nfs once `zfs` answers): samba, nfs, if on. Failures: logged.

### 3.9 `tower-state` (`etc/init.d/tower-state`)

Before syslog, klogd, pstore-archive, virtlogd and libvirtd (their conf.d: `rc_after="tower-state"`). **start** (nothing
with noimport): mount the `state-mounts` datasets (blank and `#` lines skipped, trailing slashes dropped, `/` kept; a
failure is rc 1, the mounts this run made undone, its lines ending with mount's stderr, `tw_try`), re-create missing
`state-skel` dirs; `clean-shutdown` present → `clean` (removed, `sync -f`), else a maintenance boot's clean stop
(`maintenance-stop=` in `/run/toweros/last-reboot`) → `clean`, else a non-empty `boots` → `unclean`, else `unknown`,
into `/run/toweros/last-shutdown`; append `<epoch> <boot_id> <booted_id> <state>[ hard-reboot=<reason>][
bless=<verdict>][ maintenance-stop=<boot_id>]` to `/var/log/toweros/boots`, the fields toweros-early's records (§3.2
step 1b); it reads no efivar. **stop:** `clean-shutdown` written, `sync -f`'d, before the unmounts; with noimport, at a
shutdown (`RC_RUNLEVEL` `shutdown`, a reboot's and a poweroff's alike, or `reboot`) the boot_id goes to the NV efivar
`TowerOSCleanStop` instead (R190); an operator's stop or restart mid-boot records nothing; the maintenance boot: none.

### 3.10 `pstore-archive` (`etc/init.d/pstore-archive`)

Only when `/var/log` is `nvme/sys/log`: each record copied to `/var/log/pstore/<UTC>-<boot>/`, `sync -f` (checked) and
`cmp`, and only then removed (which deletes the NVRAM variable, or the ERST record); otherwise all stay. Always rc 0.

### 3.11 Samba guard (`etc/init.d/samba`, a build edit; module `samba`)

The `samba` module (`sites/README.md`): its packages, `smb.conf` (a `[global]` + `include = /var/lib/samba/shares.conf`,
the operator's to write: the image shares nothing itself; SMB on 445 alone, `smbd` only, no nmbd, R181), the dataset
`nvme/sys/samba`, a passwd line per `account` (a uid of 1000 to 4294967294, not the base's, no name or uid twice, R181);
`restart-on = /etc/samba/smb.conf`, a reload on a live switch (§3.12d). Its `samba_guard` edits the stock init script,
only the pinned one (an upstream change fails the build), so `start_pre` refuses without `/mnt/hdd` mounted, even on a
manual start (boot §4.1). In no runlevel: import-hdd starts it.

### 3.11b NFSv4 server (`modules/nfs/files/etc/init.d/nfs`; module `nfs`)

The server for the operator's folder exports (`/var/lib/nfs/shares.exports`, `exportfs -ra`): **v4 only**, `rpc.nfsd -N
3 -H <the site's address>` (nfs-utils 2.6 rejects `-N 2`). Its state is the legacy dataset `nvme/sys/nfs`, which the
script mounts itself, and without which it refuses to start (`sites/README.md`). A failing `exportfs -r` warns but
starts (it still exports the rest). In no runlevel: import-hdd starts it (§3.8 step 5). No `restart-on`.

### 3.12 `tower-update` (`usr/local/sbin/tower-update <id>`)

Installs base `<id>` from `$TW_HDDSRC` with the host's settings: the stick's `site/` built on it as a new generation, a
`+3` trial (R174). It writes through `gen_install` (§3.12a), the stick's one writer of entries, bases and generations,
bless's renames aside. HUP/INT/QUIT/TERM exit 129/130/131/143 through an EXIT cleanup that removes its scratch (a second
signal in it ignored), until step 12 (steps 10 and 11 below); then §3.12a's callers' signals. SIGPIPE is ignored. Exit:
0 done; 2 refused with nothing written (usage, every row's refusal below, and gen.sh's own refusal, which passes through
as its 2, gen_build's 3 too); 1 failed (gen_install's failure after it wrote, a failed `zfs create`, a layer build that
failed rather than refused: gen.sh's 1 passes through as 1); a signal's code as above (R186). A refusal's message is its
own on stderr and through `logger -t tower-update`, gen.sh's (`gen: …`) on stderr and in the kernel log.

| # | Check or action | Refusal |
|---|---|---|
| 1–2 | one id, `^toweros-[0-9]{8}\.[0-9]+$`, not `toweros-00000000.0`; then the nvme pool has its state datasets (`gen_no_pool`, R208) | bad id; `gen_no_pool`'s line |
| 3–4 | `$TW_HDDSRC` on zfs; `SRC/<id>/` exactly the seven files (a stray file, an older build's `NOT-MIRRORED` marker included, refuses: `UPGRADING.md`) and `sha256sum -c`; the hash of its `SHA256SUMS`, taken first, is what step 12 holds the copy to | not on zfs; incomplete or corrupt |
| 5, 5b | the manifest names `<id>`; `release_ok` (§2.11) | mis-named; dev build |
| 6 | the source cmdline one line, no word `opt_refused` refuses (§3.1); the running cmdline's words never reach the entry | `a word no entry carries: <word>` |
| 7 | the stick is mounted and holds `site/` (§2.8); no live switch is pending (`gen_switch_pending`, §3.12a) and no twin is on the stick (`gen_twins`, R178), said before the build and `gen_datasets` (step 12 checks both again under the lock) | not mounted; `this stick predates generations: make a new stick (README §4)`; gen_install's line for a pending switch; `tower-update: a twin on the stick, nothing written: <twin_said>`, a line each |
| 8 | no entry's generation runs on `<id>` (`gen_base`), a trial on it included; then no trial is pending but an untried one on an older base, which step 12 supersedes (`gen_trial_pending --below <id>`, R192), said before the build and `gen_datasets` (step 12 checks again under the lock) | already installed (`tower-config boot --base <id>` makes a new generation on it); gen_install's line for a pending trial, `tower-update: a trial is pending: <entry>` |
| 9 | the generation's id, `gen_mint <id>` (§3.1): `<id>` itself when it sorts above every entry and no entry or `gen/` dir has it, else a new id that sorts first | — |
| 10 | `gen_build` (§3.12a): `site/` built on the base in RAM scratch, once the base's own preflight has checked the host (R194, §3.15: its WARN lines said, `gen: preflight: WARN …`); a refusal in the layer's own lines is the base refusing the site (R174: no promise across bases) | the layer's lines, then `fix it for this base: tower-config edit --base <id>`; or gen_build's own refusal (§3.12a: memory, Windows line endings, a link, a base without `TOWEROS_EPOCH`, the preflight's FAIL lines then `the base's preflight refused this host (<id>): fix what its FAIL lines say, then try again`, gen_build's 3, exit 2), its `gen:` lines with no hint; a signal that ends it alone (a kill by hand), `the layer build was ended by a signal (rc N): nothing written`, its code; one that ends layer-build or a child of it is a failure, rc 1 (an OOM kill takes what the kernel picks by size and `oom_score_adj`, mostly a VM's QEMU, and the build goes on) |
| 11 | `gen_datasets`: a new module's state dataset created before the first boot (a refusal at step 12 leaves it, empty) | a failed `zfs create`; a signal that ends it alone, `making the new datasets was ended by a signal (rc N): nothing written to the stick (a dataset it made stays)`, its code |
| 12 | `gen_install --supersede --sums <hash>` (§3.12a): the base and the layer written as `<gen>+3.conf`; an untried trial on an older base pruned, said (R192), any other pending trial refused; **never reboots** | `gen_install`'s |
| 13 | `installed <id> as <gen>+3.conf` | — |

### 3.12a Generations (`usr/lib/toweros/gen.sh`) — R174

Sourced after lib.sh (busybox ash); each function runs in a subshell. Lines are `gen: MESSAGE`: stdout what it writes,
stderr why it refused or failed, each logged. rc 0 done, 2 refused with nothing written, 1 failed after writing.

**`gen_install [--replace] [--supersede] [--switch] [--sums HASH] BASESRC GENSRC GENID`** is the one stick writer of a
generation (tower-update, tower-config boot, a live switch's confirm; bless only renames entries, under the same lock
when it can take it, §3.6). It writes `toweros/<base>/` unless the stick keeps it, `gen/GENID/` and `GENID+3.conf`,
prunes everything outside the keep set, clears the pins, and never reboots. `--replace` (tower-config boot, a confirm)
and `--supersede` (tower-update, R192) prune an untried trial that would else refuse (step 3). `--switch` is the write
that keeps a pending live switch (§3.12d), the one write a pending switch allows. The stick is rw from step 6 on and
remounted ro on every exit, HUP, INT, QUIT and TERM included ([E41]; a second signal in that cleanup is ignored). Those
four end the run (rc 129, 130, 131, 143) until step 10's rename, whatever its caller ignores, and are ignored from just
before it; but an sh started with HUP ignored cannot trap it (§3.12d's `_sw_writer`). **Its callers' signals:** a
caller ignores those four from its call on and passes a signal's code on, so a run that wrote its entry ends rc 0 on the
caller's last line (one between the caller's ignore and gen_install's traps is ignored: the run writes, and says so);
and it ignores TSTP, TTIN and TTOU over the call, which gen_install inherits (at their defaults again after it).

| # | Check or action | Refusal |
|---|---|---|
| 1 | `flock -n` the stick lock (bless takes it too); then no pending live switch (`/run/toweros/switch/`, which tower-config switch makes under this lock), or, with `--switch`, that switch's own write: one is pending, its `id` is GENID, and it applied (its `applied` present, `failed` absent: a switch still applying, cut short or failed is never kept) | another stick writer; `gen_switch_pending`'s line (below): `a switch is pending (ID): tower-config confirm keeps it, or the host reboots at AT`; `a failed switch is pending (ID): …` or `an unfinished switch is pending (ID): the host reboots into FROM at AT`, which no confirm changes; when its timer does not run (lib.sh's `tw_switch_timer`), `a switch is pending (ID): tower-config confirm keeps it; no timer: reboot to end it` or `a failed\|an unfinished switch is pending (ID): no timer: reboot to end it`; once the timer's reboot has begun (lib.sh's `tw_switch_rebooting`), whatever the state, `a switch is pending (ID): the host is rebooting into FROM`; with `--switch`, none pending, another id, or one that did not apply |
| 2 | GENID an id; BASESRC's manifest names its dir, its `SHA256SUMS` lists exactly the six files (no `NOT-MIRRORED`) and, with `--sums`, hashes to HASH; GENSRC's `SHA256SUMS` lists exactly `base layer.cpio.zst layer.manifest`, and `base` holds BASESRC's id; the options (lib.sh's `entry_opts`: the layer manifest's `cmdline` words then the base's `cmdline`, each one line, no word `opt_refused` refuses, §3.1) | bad id; mis-named, incomplete or corrupt; built on another base; the source changed since it was checked; a refused word |
| 3 | the stick mounted; no twin, of a kept id or not (`gen_twins`: §3.1's `entry_twins` and `dir_twins`, R178); no pending trial (`E_LEFT ≥ 1`, none of bless's marked id: step 6 prunes it) but an untried one (`+N`, never booted) that the prune removes: with `--replace` on the same base, with `--supersede` on a base that sorts below BASESRC's (lib.sh's `id_cmp`); GENID new and sorting above every entry | `a twin on the stick, nothing written: <twin_said>`, a line each; a trial is pending; already installed; sd-boot would never boot it |
| 4 | the keep set: the booted generation, which must be blessed, the newest blessed one older than it (the fallback), their `gen/` dirs and the bases their entries boot, and BASESRC when it is the stick's own `toweros/<base>/` (`tower-config boot`, a switch's confirm); each `cold_verify`'d **before writing anything**. When BASESRC's base is kept, its `SHA256SUMS` must be BASESRC's; any other `toweros/<id>/`, an entry-less one included, is pruned and copied again. Neither generation may be the id of bless's mark (`tw_failed_trial`, §3.6: a counter-less twin of a trial it did not bless was kept, or picked in the menu) | the running entry is not blessed; `ID is a trial bless did not bless (its mark TowerOSFailedTrial), and this install would keep it as blessed: boot another entry (sd-boot's menu) and install again, which prunes it; or, to keep ID all the same, clear the mark by hand: chattr -i <its efivarfs file>, then rm it`; duplicate entries; `<k>.conf` does not boot `toweros/<b>`, the base of its generation; a kept generation or base corrupt; the stick's `toweros/<base>` holds other bytes than BASESRC |
| 5 | room: the free space plus the delete set ≥ the copies + 16 MiB | no space |
| 6 | the prune, said and logged first, after the trial `--supersede` prunes (`superseding the untried trial <entry> (base <base>)`): every other entry and `*.conf.tmp`, then every other item of `gen/` and `toweros/` (`*.tmp` too: none is a twin, step 3), each pass `stick_ordered` (§3.1, R202) and synced | (failed) nothing copied |
| 7 | the copies, the base unless kept, then the layer, each through `<dir>.tmp` (made, and the layer copied, `stick_ordered`), `cold_verify`'d, held to step 2's sums, renamed; then the options read again from the copies | (failed) no entry: what a failed copy leaves (its `.tmp`, a base copied before it) is entry-less, for the next writer's prune; changed options remove what this run copied |
| 8 | the kept dirs `cold_verify`'d again | (failed) what it copied removed, no entry |
| 9 | `LoaderEntryDefault`, `LoaderEntryPreferred` and `LoaderConfigTimeout` cleared (§3.0), bless's pin among them; then bless's mark (its id outside the keep set, step 4, so pruned at step 6): `cleared TowerOSFailedTrial (ID)`; then `TowerOSNewTrial` = the new id (R184) | (failed) no entry; a mark that stays is said, no failure (it names an id no longer on the stick); a `TowerOSNewTrial` not written is said, no failure (that trial is retried as before) |
| 10 | `GENID.conf.tmp` → `GENID+3.conf`, `entry_conf GENID "<options>" <base>` | — |

Power cut: nothing a fallback needs is rewritten, and the entry is written last; the next writer prunes a `gen/<id>.tmp`
or `toweros/<id>.tmp` and a `gen/<id>/` with no entry, and refuses a twin a cut rename left (step 3); sd-boot drops an
entry with no `linux` (boot §1.2), and no `.conf.tmp` matches. One window is left open (R202): a cut in a base's copy
can leave a damaged `toweros/<base>.tmp`, on which the next install's prune fails until it is run again (§3.1). A write
before that prune could be given its free clusters and lose them to it: `tower-config edit` refuses while a `*.tmp` of
`toweros/` or `gen/` is there (**`gen_cut_install`**). **`gen_switch_pending`**: rc 0 when a live switch is pending,
with step 1's line for it on stdout; rc 1 none. **`gen_trial_pending [--id ID] [--below NEWBASE] [BASE]`** is step 3's
rule of a pending trial, tower-update's and tower-config switch's too: the first entry with tries left, rc 0, its file
name on stdout; with BASE an untried one on BASE is none, with `--below NEWBASE` one on a base that sorts below NEWBASE,
and with `--id ID` only when its id is ID; an entry of bless's marked id (`tw_failed_trial`) is none.

**`gen_build [--check] BASEDIR SITEDIR GENID OUTDIR`** builds a generation's layer on the host with the base's own
layer-build (§2.5a) into OUTDIR only (gen_install's GENSRC). Checks first: BASEDIR's manifest has `TOWEROS_ID` and
`TOWEROS_EPOCH`; `SITEDIR/system.conf` exists; each file the build parses (`system.conf`, `perms`, `checks.sh`, and its
own modules' `module.conf`, `perms`, `checks.sh` and `render.sh`) has LF line endings (lib.sh's `site_crlf`, the build
box's too: `site/PATH has Windows line endings: save it with LF`); the site holds no link; no `FILE.tower-config.tmp`
may be FILE's only text (**`gen_site_lost SITEDIR`**, `tower-config edit`'s check too: one not empty, beside a FILE that
is, or that cannot be read); OUTDIR is absent or empty; `MemAvailable` plus what the ZFS cache can give back ≥
`TW_GEN_MIN_MEM_KB` (1 GiB, §2.10), and alone ≥ an eighth of it (R212). Then, in a scratch dir under `TW_SCRATCH`
(`/var/tmp/toweros`, in RAM) removed on every exit (HUP, INT, QUIT, TERM: rc 129, 130, 131, 143, a QUIT once layer-build
has ended): the site copied by `gen_site_copy`, the base's `rootfs.cpio.zst` unpacked, its preflight run (§3.15) unless
it is the running base, and its layer-build run with `--epoch` the base's `TOWEROS_EPOCH` and `--id GENID`; then `base`,
`SHA256SUMS` and lib.sh's `layer_sizes` warnings (`gen: WARN …`: class 14's limits, §5.2, the running base's). It says
`built the layer of GENID on BASE into OUTDIR`; with `--check` (`tower-config edit`'s), `check build on BASE: the layer
builds (no generation is made)`. layer-build's lines pass through, the preflight's as `gen: preflight: …` (FAIL on
stderr, WARN on stdout); a refusal is rc 2, OUTDIR untouched, 3 for a preflight's FAIL. The tools layer-build runs
(`sh`, `cpio`, `zstd`, `touch`), and the preflight's, are the running base's: the bytes are the build box's while both
ship the same, and a base that needs a newer one takes an intermediate base or a new stick (R174 item 2).
**`gen_site_copy SITEDIR DEST`** is the one filter of the site source: a copy without macOS's `._*` and `.DS_Store`
files and the `FILE.tower-config.tmp` a cut `tower-config edit` leaves, at any depth; `gen_build`, `tower-config` and
`gen_site_same` read `site/` through it. **`gen_site_same SITEDIR`**: rc 0 when its copy holds what the live root's
`/etc/toweros/site/` holds (a kept switch's, not the booted one's), 1 when it differs, 2 with nothing to compare.
**`gen_site_note SITEDIR GENID`**: on a 1, the line `note: site/ differs from what <live id> was built from: GENID
carries the difference (tower-config diff shows it)`, the live id the live root's `TOWEROS_ID` (`the live generation`
when it does not read), which tower-update and `tower-config boot` print. **`gen_datasets GENDIR`**: each line of the
layer's `usr/share/toweros/state-mounts` whose dataset `zfs list` lacks is `zfs create`d (an `nvme/sys/NAME`, inheriting
`mountpoint=legacy`, as tower-init makes them), so that a new module's state dataset exists before its generation's
first boot; without `nvme/sys`, nothing; rc 1 when a `zfs create` fails (those before stay). **`gen_no_pool COMMAND`**
(R208): rc 0 and a line with the order when no pool nvme is imported, or it answers and lacks `nvme/sys/log`.

### 3.12b `tower-init` (`usr/local/sbin/tower-init [--dry-run | --yes] [--nvme 'VDEV…'] [--hdd 'VDEV…']`)

Makes the pools it is given and touches no other (R209): `--nvme` whatever hdd is, `--hdd` once nvme is imported.
`nvme` (`ashift=12`, `cachefile=none`, `/mnt/nvme`, no compression) has `nvme/vms`, each `nvme/sys/NAME` of the image's
`state-mounts` (the base's, each module's `[dataset]`) and, with nfs, `nvme/sys/nfs`; `hdd` has `hdd/backups/toweros`.
Every check precedes the first write: a readable state-mounts of `nvme/sys/NAME` datasets alone, no pool of that name
imported or importable, each device a block device with a by-id link, off the stick's disk and blank: no signature for
`blkid -p`, its first and last 8 MiB read whole; it never wipes. Exit 0 done, 2 refused (nothing written), 1 failed.

### 3.12c `tower-config` (`usr/local/sbin/tower-config edit|boot|switch|confirm|status|diff`) — R174, R177

A host's settings changed on the host (README §7), busybox ash: the stick's `site/` is the source, and a change becomes
a generation through gen.sh, or is laid into the running root first and kept once confirmed (`switch`, §3.12d). It never
reboots itself; a switch's timer does. Every command refuses a stick not mounted or without `site/` (`this stick
predates generations: make a new stick (README §4)`). Its scratch under `TW_SCRATCH` goes on every exit, and a stick it
made rw is remounted ro (a second signal in that cleanup ignored). Lines: stdout what it writes, stderr why it refused
or failed (`tower-config: MESSAGE`), each logged (tag `config`); gen.sh's, switch.sh's and layer-build's pass through.
It writes `site/FILE` (`edit`); through gen.sh (`boot`, `confirm`) state datasets, `gen/GENID/`, its entry and
gen_install's prune; through switch.sh (`switch`) the running root, the pending switch's state dir and its timer. Exit 0
done, 2 refused with nothing written (usage included), 1 failed (a build, or a write once begun); `switch`'s: §3.12d
("Arming, and the exits"); `confirm`'s: `sw_confirm`'s; 129, 130, 131, 143 a HUP, INT, QUIT, TERM before `boot`'s or a
confirm's write, and a build's own signal code (129 to 159, its shell killed by hand: `the build of site/ on B was ended
by a signal (rc N): …`), but a signal that ends layer-build or a child of it is a failed build (`gen: layer-build failed
(rc 137)`), rc 1 (§3.12 step 10); from that write on, §3.12a's callers' signals.

- **`edit [--base ID] [FILE]`**: `site/FILE` (default `system.conf`; a path inside `site/` with no `..` part, no other
  `.` part and no `//`, one leading `./` dropped; a new file allowed) copied to `/run/toweros/edit.<pid>/` (0700),
  `$EDITOR` on the copy, then `gen_build --check` of a scratch copy of `site/` holding it, on the running generation's
  base or on ID (`toweros/ID` on the stick, else `$TW_HDDSRC/ID`, read only). An unchanged copy writes nothing; a
  refusal, a failure, the editor's non-zero exit or a `site/FILE` changed during the edit writes nothing and keeps the
  copy, naming it; a name `gen_site_copy` leaves out is refused, its case and trailing dots aside. Otherwise, under the
  stick lock, rw for that write only, the leftovers of a cut write (`*.tower-config.tmp`) are pruned and synced, but one
  holding its file's very bytes (a cut vfat rename's twin, [E30]) stays, said, and an edit of that file or of the
  leftover refuses, under any name vfat takes for either (`test -ef`). One that may be its file's only text
  (`gen_site_lost`, §3.12a), or a cut install's leftover (`gen_cut_install`), refuses before the editor and again under
  the lock. Then the copy goes to `site/FILE` through `FILE.tower-config.tmp` (`stick_ordered`, `stick_mv`, R202): a cut
  leaves the old FILE or the new one. Nothing running changes; `edit` removes no file (§2.8).
- **`boot [--base ID] [--dry-run]`**: `gen_build` of `site/` on the running base, or on `toweros/ID` (never the hdd's),
  with `gen_mint`'s id; `gen_datasets`; then `gen_install --replace`, the next boot's `+3` trial (§3.12a). It says `next
  boot: <id> (trial)`, after `gen_site_note`'s line. A refusal of `gen_install` exits 2 and leaves a dataset
  `gen_datasets` made, empty. `--dry-run` writes nothing. Both refuse while a switch is pending or `gen_no_pool` says so.
- **`switch [--dry-run] [--force] [--confirm-within DURATION]`**: DURATION is `<n>s` or `<n>m`, 10 s to 60 min, 2 min by
  default. In order, the steps below.

| # | Check or action |
|---|---|
| 1 | The checks, each a refusal with nothing written: the booted generation is blessed; no switch is pending; the stick lock (`flock -n`, held to the end of the effects; the pending check again under it); no trial is pending (`a trial is pending: FILE: reboot into it first`; for an untried one also `, or replace it with tower-config boot`, with `--base ID` when it is on another base) but a kept switch's own (the live generation's, untried, on the running base, `gen_trial_pending --id LIVE`, R177 item 2); no twin (`gen_twins_said`'s lines, rc 2, R178); an entry the stick boots next (`sw_next_boot`: FROM); `site/` differs from the live source (`gen_site_same`, else `nothing to switch`) |
| 2 | `gen_build` of `site/` on the running base as `gen_mint`'s id, into scratch, and the layer unpacked |
| 3 | `sw_classify` against the live layer manifest: a change that takes a reboot refuses after its lines, offering `tower-config boot` |
| 4 | `sw_writable`: a write the apply could not make, or a root it cannot check, refuses after its lines, offering `tower-config boot`, even with `--force`; then `sw_hand_edits`: hand-edited paths refuse, named, unless `--force`, which names each it overwrites (`overwriting hand edits: /P …`); paths it cannot check refuse even with `--force` |
| 5 | `--dry-run`: `dry run: LIVE → GENID: SUMMARY; nothing written`, rc 0 |
| 6 | The pending switch: refused unless a timer can be armed (the uptime reads; a uuid, its nonce, reads in `/proc/sys/kernel/random/uuid`, `[0-9a-f-]` only; `setsid` exists): `cannot read …: no timer could be armed; nothing written`. From here until the stick lock is let go, HUP, INT, QUIT, TERM, TSTP, TTIN and TTOU are ignored (R177 item 4) by tower-config and what it runs itself (the state dir's commands, `sw_apply`); the timer and the effects each start in a session of their own (`setsid`; the timer's sh sources lib.sh and switch-timer.sh alone, the effects' lib.sh, gen.sh, site.sh and switch.sh), those seven signals and PIPE at their defaults. The state dir is made (§3.12d), then its timer, started apart (a second `setsid`), must announce itself within 5 s, before the first live write, armed by `sw_arm` with SECS DURATION plus 300 s; else the dir is dropped, `the timer did not start within 5 s, so nothing was applied`, rc 1, no reboot. Before the first live write it says, and logs, `applying LIVE → GENID: SUMMARY; unless kept, the host reboots into FROM N min\|N s after the prompt that follows (its timer stands at AT for now)` (AT is no bound: step 7's last re-arm brings it in to DURATION from the prompt, and an effect's re-arm may move it later; a terminal that holds the line, Ctrl-S, past AT gets the timer's reboot, nothing applied) |
| 7 | `sw_apply`, then `sw_effects`, neither holding the stick lock's fd. An apply that refuses before any write (an input or the state mounts it cannot read) drops the switch: `the apply refused (the line above): LIVE → GENID is dropped; nothing written`, rc 2. A failed apply marks it `failed`, brings the deadline in to 30 s from then when sooner (`sw_arm`), and says `the apply failed: LIVE → GENID is not kept; …` with the timer as it then stands (`the host reboots into FROM at AT (reboot now to return sooner)` while it runs, `the host is rebooting into FROM` once its reboot has begun, else `no timer: reboot to end it`), rc 1; a mark or a re-arm it cannot make is said by the shell, and the line names the deadline the timer keeps. The effects run in a new sh (stdin `/dev/null`), waited for, with the state dir and DURATION plus 300 s; their lines are said after them, stderr's first. A FAILED effect does not stop the switch, but a `dataset` one (`sw_effects`' rc 3: a module's state dataset exists before its generation is kept), an sshd one (rc 4) or effects that did not run fail it as an apply does, the deadline brought in alike (`a state dataset was not made (the line above): …`, `sshd refused the change (the line above): …`, `the effects did not run (the line above): …`), and so does an `applied` it cannot make (`failed` instead: `cannot mark the switch applied: …`). Else, under the lock, the deadline is re-armed to the uptime plus DURATION plus 1 s (`sw_arm`; not once the reboot has begun: `too late: LIVE → GENID is not kept; the host is rebooting into FROM`, rc 1; a re-arm that fails is logged, the deadline as the effects left it) and `applied` made, then the lock let go |
| 8 | The prompt. A terminal's input typed ahead is discarded (stdin that is no terminal is read as it comes: an empty line already there keeps the switch), then `LIVE → GENID: SUMMARY` and `press Enter within <n> min\|<n> s to keep it; otherwise the host reboots into FROM` (`…; no timer: reboot to end it` without a timer); after a failed re-arm (logged), `press Enter by AT …`, AT the deadline the timer keeps. The wait is `DIR/deadline` less the uptime less 1 s, read then (at least 1 s; the window when either does not read): it never outlasts the timer. None once the timer's reboot has begun (`tw_switch_rebooting`): the run ends on `not kept: …` (below). TSTP, TTIN and TTOU are at their defaults again; a HUP or a TERM before an Enter ends the run (rc 129, 143), the switch pending; a Ctrl-C or a Ctrl-\ (QUIT, trapped) ends the wait. Only an empty line in the wait confirms, this switch alone, by its `nonce` (`sw_confirm GENID NONCE`, §3.12d): `kept: next boot: GENID (trial)`, rc 0; from that confirm on HUP, INT, QUIT and TERM are ignored, but for its writer's own INT, QUIT and TERM until its entry (`_sw_writer`); a confirm cut or refused ends the run as below. Before any `kept…: next boot: …` line, `confirm`'s too, `note: do not reboot yet: …` with `gen_no_pool`'s line when it has one. Any other line says `only an empty line (Enter) keeps it` first. Unless this run kept it, the state is read again (the dir this switch's while its `nonce` is this run's) and the last line says where it stands: `GENID+3.conf` on the stick, `kept: next boot: GENID (trial)` when this run's confirm wrote it but could not take the dir away, else `kept (by another session): …`, rc 0; the dir no longer this switch's, `no switch is pending: another session kept or ended it; …` or `the pending switch is X: another session kept or ended this one; …`, rc 0; the timer's reboot begun, `not kept: the host is rebooting into FROM`, rc 1; else `pending: tower-config confirm keeps it until AT; otherwise the host reboots into FROM` (AT and FROM read again), or `…; no timer: reboot to end it` when its timer does not run, rc 3 |

LIVE is the live generation (the running root's `TOWEROS_ID`). SUMMARY joins with commas: `module M` per module the
switch enables, the paths written (`1 path`, `N paths`), the plan's actions in order (`hostname`, `sysctl /P`, `dataset
DS`, `SVC start` for a start or a start-hdd, `SVC reload` for sshd, `SVC restart` for a restart or a restart-full), then
`file /P` per file of the site's `rootfs/` it wrote.

- **`confirm`**: keeps the pending switch whose id it reads (`sw_confirm GENID`, §3.12d), `kept: next boot: GENID
  (trial)`; `no switch is pending` refuses, and `sw_confirm`'s refusals and rcs are its own (`the pending switch is X,
  not GENID` when the dir holds another id by then); its signals are step 8's confirm's (130, 131 or 143 passes on).
- **`status`**: a pending switch first, `<id> base <base> pending switch, live: confirm by AT, or the host reboots into
  FROM`; one no confirm keeps says `<id> base <base> failed|unfinished switch, live: the host reboots into FROM at AT`
  (failed: its apply or a dataset; unfinished: neither applied nor failed). Once the timer's reboot has begun (lib.sh's
  `tw_switch_rebooting`), whatever the state: `…switch, live: the host is rebooting into FROM`. A switch whose timer
  does not run (lib.sh's `tw_switch_timer`) gets no reboot promised: `…switch, live: no timer: reboot to end it (confirm
  still keeps an applied one)`, `no timer (WHY)` when the timer said why it ended (`timer-ended`). Then one line per
  entry, newest first, `<id> base <base> blessed|trial|bad`, with ` running` on the booted one and ` live` on the live
  one when another one booted (a kept switch); then `site: as live` when `site/` holds what the live root's
  `/etc/toweros/site/` holds (`gen_site_same`), `site: changed since <live id>` when it does not, and `site: cannot
  compare with the live source (/etc/toweros/site/)` when the live root holds none (or a copy failed).
- **`diff [A [B]]`**: `diff -r` of A's and B's site sources (a generation's: its layer's `etc/toweros/site/`), B `site/`
  by default (through `gen_site_copy`); with no A, the live generation's source as the live root holds it
  (`/etc/toweros/site/`, named by the live id), a kept or pending switch's too. When both are generations, their layer
  manifests' differing `path` records follow: `- RECORD` A's only, `+ RECORD` B's only.

### 3.12d The live switch (`usr/lib/toweros/switch.sh`) — R177

Sourced after lib.sh, gen.sh and site.sh by tower-config `switch`, `confirm` and `status` (§3.12c), busybox ash, each
function in a subshell but `sw_pending`, `sw_arm` and `sw_drop`. It sources, from beside lib.sh, layer.sh (`layer_rec`,
`layer_recs`, §2.5a) and its part `switch-timer.sh` (`sw_next_boot`, `sw_pending`, `sw_arm`, `sw_drop`, `sw_confirm`,
`sw_timer`), which needs lib.sh alone: the timer's sh sources those two only. Lines are `switch: MESSAGE`, the apply's,
the effects' and the confirm's also logged (not a usage or read error's), the timer's in the log alone. Roots: lib.sh's
and `TW_ROOT` (empty: `/`); `TW_SW_INSTALL` (`gen_install`) is the confirm's writer. **The comparison**: the live layer
manifest, `/etc/toweros/layer.manifest` (the booted layer's, or the last switch's), against the new one: a path is
written when the new manifest's `path` record of it is missing from the live one (`new`) or differs (`changed`); a file
the layer does not carry is the base's. **`sw_classify RUNMAN NEWMAN LIVE STAGE`** writes nothing; rc 0 prints the plan,
one line each, in the order the apply and the effects run it:

| Plan line | When |
|---|---|
| `module NAME` | a `[module NAME]` the new `system.conf` has and the live one lacks |
| `write new\|changed TYPE PATH` | each written path, in the new manifest's order, the `etc/runlevels/` paths after every other: configuration first, then the runlevel links |
| `file PATH` | a written file the site's `rootfs/` lays (the manifest has `etc/toweros/site/rootfs/PATH`): it restarts nothing |
| `hostname` | `etc/hostname` is written |
| `sysctl PATH` | a sysctl file is written: `etc/sysctl.conf`, or a `*.conf` of `etc/`, `lib/` or `usr/lib/sysctl.d/` (what the image's sysctl service reads; no layer carries its `run/sysctl.d/`); the effects run one action for them all |
| `dataset DATASET MOUNTPOINT` | a line of the new `usr/share/toweros/state-mounts` the live one lacks (blank and `#` lines skipped, its first two words: tower-state's reading), its mountpoint compared and printed without its trailing slashes (`/` kept), as tower-state mounts it |
| `start SVC [KIND]` | a `service` record the live manifest lacks, its runlevel not `shutdown`; once, and not for an SVC a `start-hdd` line starts (a second start would restart it). KIND, when a written restart path names SVC (its kind below): what the effect does instead of the start when SVC runs already |
| `start-hdd SVC [KIND]` | one of lib.sh's `hdd_services` (samba, nfs) turned on in `etc/toweros-features`; KIND as `start`'s |
| `reload sshd` | `etc/ssh/sshd_config` is written, or a `restart` or `restart-full` record names sshd and its path is written; once |
| `restart SVC` | a `restart MODULE SVC PATH` record (a module's `restart-on`) whose PATH is written; SVC not sshd, not never-live and not started above; once, in the order of its first such record |
| `restart-full SVC` | the same, for an SVC with such a `restart-full MODULE SVC PATH` record (what its start reads, which no reload re-reads: `etc/init.d/SVC`, and each `etc/conf.d/SVC` or `SVC.*`, with `B` and `B.*` too for a dotted SVC, `B.X`, as openrc-run.sh may source them, when its `files/` lays them or the generation's root holds them, however they got there, a `render.sh`'s or the site's `rootfs/` included; none for a never-live service or sshd, nor for a `[fetch]`'s `to`: the base lays every module's, and `mod_pins_check` refuses a layer that differs there, so only a new base changes it); it wins over `restart` |

rc 2: the change takes a reboot. Every reason is said, one `switch: WHY` line each, and nothing is printed on stdout:

| Line | Why |
|---|---|
| `built on B, the running layer on B0` | another base: tower-update's |
| `the kernel command line changes` | the `cmdline` records' words differ |
| `removes /P` | a live `path` record the new manifest lacks: a switch only adds and changes |
| `/P changes type (T0 → T)` | a path both hold, of another type |
| `/P takes a reboot` | a written path a `boot-only` record of either manifest names (layer-build's one pattern, below); or one only a never-live service reads, at its start, from `_SW_NEVER` (which layer-build does not read): `etc/conf.d/SVC` or `etc/init.d/SVC` of an SVC of the list, or `SVC.X` there (a runlevel's or a multiplexed name), and `etc/libvirt/` or a path under it |
| `/P drops KEY: takes a reboot` | a written sysctl file whose live copy (none, and P `etc/sysctl.d/N.conf`: the `lib/` and `usr/lib/sysctl.d/N.conf` it masks) sets KEY and whose new one does not (a link sets what its target sets: an absolute target from the root, a relative one beside the link, read from the stage when the layer holds it, else from the live root, which holds the base's copy; a target that leaves the root, or is reached through another link, of the stage or of the live root, sets none): `sysctl -p` cannot unset a key. Keys as `sysctl -p` reads them, comments and blanks ignored, compared per file; one line per KEY |
| `stops SVC` | a live `service` record of a service the new manifest has none of, or an hdd service turned off; a service dropped from one of two runlevels, or moved to another, is no stop: its link's `removes` refuses it |
| `drops the state dataset DATASET` | a live `state-mounts` line the new one lacks |
| `SVC is never restarted live` | a `restart` or `restart-full` record of an SVC of `_SW_NEVER` whose path is written, whether SVC starts or not; once each |

rc 1: a file it cannot read (a read error midway too), a `system.conf` that does not parse, a usage error. **Boot-only**
paths: layer-build's `boot-only` records (each named with its reader in `rootfs/usr/libexec/toweros/layer-build`'s
header) and switch.sh's own (above); `hwdb.d`, `usr/lib/firmware/`, the sysctl files, `etc/toweros/pools` and
`etc/toweros/import-pools` are written live. **Never restarted live**: `_SW_NEVER`, by OpenRC name, R177 item 2's list
(site.sh's `SC_NEVER_LIVE`, which modules.sh reads too), checked against the restarted service, not those that need it.

**No difference.** A state path, at or under the mountpoint (literal, trailing slashes dropped) of a state dataset
mounted there (a `state-mounts` line), is the dataset's: nothing compares or writes it (the apply says `switch: /P is
the state dataset's: kept`), but the classification (the manifests alone) still refuses one the new layer removes or
retypes and counts one it writes in `N paths`. A function that needs `state-mounts` and `/proc/self/mounts` refuses
without them (`switch: cannot read the state mounts`). `/etc/shadow` keeps root's live hash (R177 item 5): root's fields
2 and 3 are no difference (§2.5a), and a written `/etc/shadow` takes them from the live file. Under DHCP
(`HOST_IP4="dhcp"`), `/etc/resolv.conf` is the DHCP client's, held by neither the hand-edit check nor `sw_verify`.

| Function | Contract |
|---|---|
| `sw_verify MANIFEST [ROOT]` | Holds every `path` record but a state path to ROOT: `switch: /P differs from the layer manifest` each on stdout, rc 1 when any; 2 usage, or a MANIFEST or state mounts it cannot read. |
| `sw_writable PLAN LIVE` | Reads only, before the timer: for each written path but a state path, its first miss, `switch: cannot write /P: WHY` on stderr: each parent from the top a real directory, or absent and made by a `d` line (`/D is a link`, `/D is no directory`, `/D is missing`); at or under no other mount (`/M is another mount`); a `d` path no link and a directory or absent (`it is a link`, `it is no directory`), an `f` or `l` path no directory (`it is a directory`). rc 0 all writable, 1 not (a line per path, in the plan's order), 2 it could not check (usage, the plan, the state mounts or `/proc/self/mounts`). |
| `sw_hand_edits PLAN RUNMAN BASEZST LIVE` | Each written path but a state path must be what the running generation laid there: a `changed` one's live record the live manifest's, a `new` one's the base's (`rootfs.cpio.zst`), or in neither (with no `new` path the base is not read). rc 0 none; 1 some, `/P` each on stdout in the plan's order; 2 it could not check (usage, an unreadable file or state mounts, no scratch dir, a base it cannot unpack: one `switch: WHY` line after the failed tool's own, nothing on stdout). |
| `sw_apply PLAN STAGE NEWMAN LIVE` | Writes each `write` line in order from the unpacked layer, held to the new manifest's record: a directory made where none is, then its owner and mode; a file or link as `.tower-switch.tmp` beside it (P's own name may be 255 bytes long), then renamed onto P; a written `/etc/shadow`, its new root fields put back, must hash to the record. Last, the layer's `etc/toweros/layer.manifest` the same way. Then each dir of the new `usr/share/toweros/state-skel` (else the live root's) the root lacks is made with its mode and owner (`switch: cannot make /D`, no failure). rc 0 written; 1 at the first failure (a write, or a record not held), `switch: cannot write /P`, its tmp removed, nothing written after it, the live layer manifest neither; 2 nothing written (usage, or the plan, the new manifest, the stage's `layer.manifest` or the state mounts unreadable). |
| `sw_effects PLAN LIVE [DIR SECS]` | Runs the plan's actions in order, umask 022, each command's stdin and stdout `/dev/null` (its stderr passes), and says `switch: ACTION: ok`, `switch: ACTION: FAILED (rc N)` or why it left one alone, each logged: ACTION the plan line, but `sysctl` for the sysctl lines' one action, no KIND for a start, and `reload SVC` or `restart SVC` for a restart (a start's KIND too) as it reloads or not. With DIR and SECS (the pending switch's dir, DURATION plus 300 s), the deadline is re-armed SECS ahead before each action (R177 item 3); a re-arm that fails is said once, `switch: cannot re-arm the timer of the switch in DIR`, or, once the timer's reboot has begun, `switch: the timer's reboot has begun: the host is rebooting into FROM`, and the actions go on. rc 0 every action ok or left alone; 1 one failed (the rest still ran); 3 a `dataset` action failed, whatever else did; 4 an action of sshd failed (its reload, sshd gone after it, its test when stopped, a start or restart, its start after a restart), and no `dataset` one; 2 usage, or a plan it cannot read. |

`sw_effects`' actions:

| Action | What runs |
|---|---|
| `hostname` | `hostname -F /etc/hostname` |
| `sysctl P` | the first sysctl line: the image's `/etc/init.d/sysctl` on the live files, in its order (`sysctl -q -p` of each `lib/` and `usr/lib/sysctl.d/*.conf` whose name `etc/` or `run/sysctl.d/` does not hold, a failure of these vendor files no failure, as the service only warns; each `etc/sysctl.d/*.conf` whose name `run/sysctl.d/` does not hold; `etc/sysctl.conf`; each `run/sysctl.d/*.conf`), every file, not P alone, so that the last that sets a key wins as at the next boot. The later sysctl lines are that action, and say nothing |
| `dataset DS MP` | without `nvme/sys` (no pools) nothing: `no pools: DS is made by tower-init`. Else `zfs create DS` unless `zfs list` shows it; `mount -t zfs DS MP` unless it is mounted there (not under `toweros.noimport`: `ok (noimport: not mounted)`); then the missing dirs of `state-skel` at or under MP (`install -d`; one it cannot make is said, and fails the action). A failed step ends the action, and every later `start` and `start-hdd` is `skipped (a state dataset was not made)` (the plan names no dataset's module) |
| `start SVC [KIND]` | `rc-service SVC start`; with KIND, when SVC runs already, KIND's restart instead (below) |
| `start-hdd SVC [KIND]` | as `start`, when what import-hdd needs before it starts one holds: no `noimport`, `hdd` imported (`zpool list`), and every `hdd` dataset its `zfs mount -R hdd` mounts (`canmount` on, a mountpoint but `none` or `legacy`, its key not unavailable) mounted; else `SVC starts with the hdd pool` while import-hdd is still to run (no `noimport`, and no `zfs-import-hdd` in OpenRC's `started/`), or, once it ran (it runs once, at boot; still running, it may yet start SVC itself) or under `noimport`, `SVC is not started (hdd is not imported and mounted): rc-service SVC start once hdd is imported and mounted` |
| `reload sshd` | `rc-service sshd reload` when it runs (the image's sshd init runs `sshd -t` first: a configuration sshd refuses fails the reload, and the running sshd keeps the old one), then sshd must still run (`rc-service sshd status` 4 times 0.5 s apart, the last look deciding: sshd re-executes itself on the reload's HUP and exits when it cannot bind what the new config names, which `sshd -t` does not test; the restart takes `/run/sshd.pid` away for a few ms, in which OpenRC says crashed, so an earlier look that fails is no verdict, and nothing starts an sshd that exited), else `FAILED (sshd does not run after it: rc N)`; when it is stopped, the test its start runs first, as its init runs it (`_sw_sshd_t`: the live root's OpenRC `functions.sh` and `rc-functions.sh`, `rc.conf`, `rc.conf.d/*.conf`, `conf.d/sshd.RL` (RL the runlevel whose `etc/runlevels/` holds sshd) or `conf.d/sshd` sourced in openrc-run's order; its `cfgfile`, `SSHD_*`, `command_args`, `SSHD_BINARY`, the `sshd.krb5` or `sshd.pam` its `update_command` picks, `-o PidFile=`, `-f`; its `start_pre`, the host key generation mirrored without the write: unless `sshd_disable_keygen` says yes, with `key_types_to_generate`, `rsa_bit_size` or `ecdsa_bit_size` set, each type it lists (`dsa ecdsa ed25519 rsa` when none is; the image's ssh-keygen refuses dsa) whose key is missing fails the test, `sshd's start would make its TYPE host key (…): KEY is missing`; with none set its `ssh-keygen -A` is not mirrored: the keys are there, the seed's that toweros-early installs, else those sshd's start at boot made), and no start: a configuration it refuses (or a config file that does not parse, or whose last command fails) is `sshd -t (sshd is stopped): FAILED (rc N)`, else `sshd is stopped: it reads the change when it starts` |
| `restart SVC` | when it runs, `rc-service SVC reload` if its init script's `extra_commands` or `extra_started_commands` names reload (the line says `reload SVC`), else `rc-service SVC restart` |
| `restart-full SVC` | when it runs, `rc-service SVC restart`, never a reload |

A stopped service (a restart's; sshd once `sshd -t` passes) is left alone: `SVC is stopped: it reads the change when it
starts`. After the actions, each service started before them and stopped now is started (re-armed first), `start SVC
(stopped by a restart): ok` or `FAILED` (ok when OpenRC started it meanwhile), once OpenRC's starts and stops have
settled when a restart ran (1 s, then up to 60 s while `starting/` or `stopping/` holds one). A daemon an effect starts
inherits the effects' stderr, a scratch file tower-config prints after them.

**The pending switch** is the dir `/run/toweros/switch/` (lib.sh's `tw_switch_dir`), in RAM: any reboot ends it.
tower-config switch makes it as `switch.tmp` (removed unless made whole) under the stick lock and renames it; it goes
only whole, by a rename under its lock. Its files: `id` (the switch's generation), `nonce` (a kernel uuid), `live` (the
live id before it), `from` (FROM, what sd-boot boots next, **`sw_next_boot`**, boot §1.2: the entry `LoaderEntryOneShot`
names, else `Preferred`'s (unless its every name is `+0`), else `Default`'s, each a versioned `<id>.conf` on the stick
with any counter (a bad one too but for `Preferred`; one naming no such entry is passed over), else the newest one
blessed or with tries left; rc 1 none; a glob pin, or an unversioned entry's, is not read, so the reboot may boot
another: FROM only informs), `base` (the stick's `toweros/<base>`), `deadline` (uptime seconds), `at` (the deadline as
local `HH:MM:SS`), `gen/` (the layer dir), `stage/` (the layer unpacked), `plan`, `applied` (the apply and the effects
done: only then can a confirm keep it), `failed` (the apply or a dataset failed), `lock` (the confirm's and the timer's
`flock`), `timer` (`PID START`: the timer's pid and its start, field 22 of `/proc/PID/stat`, in clock ticks since the
boot, written through `timer.tmp` once it waits; lib.sh's `tw_switch_timer` counts the timer as running only while that
pid's stat names a live, non-zombie process with that start, so a pid given again since names no timer), `timer-ended`
(one line: why the timer ended without its reboot), `rebooting` (the timer's reboot begun: then no deadline moves, a
confirm says `too late`, and every line says the host is rebooting) and `synced` (its sync ended). switch-timer.sh
writes only `lock` (made when missing), `timer`, `timer-ended`, `rebooting`, `synced`, `deadline`, `at` and `from`.
While the dir exists, gen_install refuses every write but its confirm's (§3.12a step 1): `tower-config boot`,
tower-update, a second switch; `tower-config edit` stays allowed.

| Function | Contract |
|---|---|
| `sw_pending` | rc 0 while the dir exists, else 1 |
| `sw_arm DIR SECS` | `deadline` the uptime's whole seconds plus SECS plus 1 (it never fires early), `at` that time, each through `NAME.tmp` and a rename, `at` first when the deadline moves earlier, else second (`at` never later than the deadline kept); rc 0; 2 nothing written, the reboot begun; 1 the uptime or the time does not read, or a write failed. |
| `sw_drop DIR WORD [-T]` | Renames the dir to `DIR.WORD.PID` (`mv`, `-T` when given) and removes it, once more after 1 s when that fails; rc 0 done, 2 the rename failed (the dir stays), 1 the removal failed (`DIR.WORD.PID` left); WORD the confirm's `kept` or tower-config's `dropped` (`-T`). |
| `sw_confirm [ID [NONCE]]` | Keeps the pending switch, ID's when given (and NONCE's). In order: no dir, `no switch is pending`, rc 2; its `id` not ID, `the pending switch is X, not ID`, rc 2. With TSTP, TTIN and TTOU ignored, it takes the dir's lock, `flock -n`, held until the dir is gone; not taken, rc 2: `too late: the host is rebooting into FROM` once the reboot has begun (`rebooting`, the timer alive; looked for up to 1 s), else `another session holds the switch (a confirm, or the timer's reboot)`; taken but the reboot begun, `too late: …`, rc 2; `cannot take DIR/lock: flock cannot run (rc N)` for an rc of 126 or more; a lock that does not open, `no switch is pending` when the dir went meanwhile, else `cannot open DIR/lock`, rc 2. Then, HUP, INT, QUIT and TERM ignored, under the lock: `id` read again (another, or the dir gone: as above); with NONCE, another `nonce` or none, `the pending switch is ID, another switch of that id (made since by another session)`, rc 2; `failed`, `the switch to ID did not apply: it is not kept; the host reboots into FROM at AT (reboot now to return sooner)`, or `…; no timer: reboot to end it`, rc 2; no `applied`, `the switch to ID is still applying, or was cut short (tower-config status): it cannot be kept yet`, rc 2. Then **`_sw_writer`** runs `gen_install --replace --switch BASE DIR/gen ID` (the next boot's `+3` trial) in a new `sh` with HUP ignored, INT, QUIT and TERM the writer's own until its entry (§3.12a), TSTP, TTIN and TTOU still ignored; that sh waits for the writer whatever signal the group gets, so that sw_confirm's rc is the writer's. What reached the stick decides. Written (rc 0, or `ID+3.conf` on the stick whatever the rc, logged): `sw_drop DIR kept`, rc 0; a rename that fails makes `from` ID, `kept as the next boot's trial, but DIR stays: the host reboots into ID at AT` (`…: no timer: reboot to end it` without one), rc 1. Not written: FROM is read again (`sw_next_boot` into `from` through `from.tmp`; none, as it was), `not kept: the host reboots into FROM at AT unless tower-config confirm succeeds first` (without a timer `not kept: no timer: reboot to end it (tower-config confirm still keeps it)`), gen_install's rc (2, 1, or 130, 131, 143 a signal before its entry), the dir left for the timer or a later confirm. FROM and AT are read when a line says them. gen_install's lines pass through; sw_confirm's go to stderr, logged, and `kept ID` is logged. |
| `sw_timer DIR NONCE` | Started by tower-config switch in its own session, it outlives the ssh session; it holds no fd of its caller, ignores HUP, and ends on an INT or a TERM (rc 130, 143) once its nap or wait returns; rc 2 usage (not two arguments, or NONCE empty); a relative DIR is taken from the working dir it starts in. It serves only a dir whose `nonce` is NONCE (else rc 0, nothing written), and checks and writes from within the dir, so a dir dropped and made again since gets none of it. First it announces itself, `PID START` in `DIR/timer`; a start time it cannot read: `timer-ended` says `cannot read its own start time in …/self/stat`, logged, rc 1, and tower-config drops the switch. It is the timer of the first non-empty `id` it reads; the dir gone, or another's, at any point: it ends, nothing done. |
| `sw_timer`: the wait | It waits in passes of at most 5 s on the uptime (never the clock) and `DIR/deadline`: an uptime that does not read is the last plus the time slept; a deadline that does not read as at most 18 digits keeps the last one, none yet: due. Once announced, a `nonce` or `id` there that does not read (no fd, no memory) is no verdict: at the deadline it lets the lock go and looks again 1 s later, and the 30th such look in a row (counted again after a re-arm) reboots all the same, logged `cannot read DIR/FILE at the deadline for 30 looks in a row, 1 s apart: rebooting all the same, as an unconfirmed switch never stays`. |
| `sw_timer`: the reboot | At the deadline, and only then, it takes the dir's lock, waiting for a confirm that holds it (one it cannot open or take: without it), and reads both again: a deadline moved later lets the lock go. Else it marks `rebooting`, writes one KERN_CRIT kernel-log line, printed on the console under `quiet` too, `toweros-config: switch ID not confirmed by AT: rebooting into FROM` (ID `?` when `id` never read; a failed write stops nothing), and reboots gracefully: a `sync` run apart (holding no lock), 60 s at most (`synced`; else `the sync did not end within 60 s: rebooting without it`), then `reboot -n`, never `-f` (OpenRC's shutdown, bounded by softdog, §3.4, §3.5). The timer never drops the watchdog itself (toweros-deadline does, as the shutdown starts), so a reboot that does not happen leaves the host watched. |
| `sw_timer`: the force, its end | It holds the lock through the shutdown, 420 s (past softdog's ~360 s bound on a shutdown, §3.4: the force acts only when init's shutdown never ran). Still alive then (WHY `the reboot did not happen within 420 s`), or at once when `reboot -n` fails (WHY `the reboot failed (rc N)`), it logs `WHY: ID: a forced reboot` and runs `tw_hard_reboot` (§3.1, reason `switch ID: WHY`), the lock and `timer` held past its sysrq guard: when `reboot -n -f` returns it logs `the forced reboot did not happen: ID: a reboot by sysrq follows within TW_SYSRQ_GUARD_S s` and sleeps that and 5 s; still alive, `neither the forced reboot nor the sysrq one happened: ID stays live until the next reboot`, the lock let go (a confirm may still keep it), rc 1. Any end without its reboot while the dir is its switch's (not the shutdown's TERM in the 420 s wait) writes `timer-ended`, one line (`WHY; neither the forced reboot nor the sysrq one happened`, or `the timer ended (rc N)`, logged `the timer of switch ID ended (rc N): it stays live until the next reboot`), then takes `timer` and `rebooting` away, last. |

**Arming, and the exits.** Arming: §3.12c steps 6 and 7. `tower-config switch` exits 0 kept or no longer this run's; 3
left pending (`pending: …`); 2 refused with nothing written; 1 failed, before any live write (`…: nothing written, and
no reboot comes`) or after it (§3.12c steps 7 and 8: the timer reboots, in 30 s once step 7 fails it); 129, 130, 131 or
143 a signal before step 6, 129 or 143 a HUP or a TERM at the prompt, and a build's own signal code, 129 to 159. A
dropped switch whose dir cannot be removed (tried again after 1 s) says so instead: `…: LIVE → GENID is dropped, but
DIR.dropped.PID cannot be removed` (no switch pends); `the timer did not start within 5 s, and DIR cannot be removed:
nothing applied; tower-config boot and tower-update refuse until a reboot`; an apply that refused, its dir still there,
is not kept (`failed`: the timer reboots). `tower-config confirm` exits as `sw_confirm`. tower-health's `os toweros
<id>` is the layer's `/etc/toweros-manifest` `TOWEROS_ID`: after a switch, the live generation.

### 3.12e `tower-reboot` (`tower-reboot [--hibernate GUEST]… [--stop-timeout SECS] | --status | --cancel`) — R195

Refused, rc 2, nothing done: another one armed, the stick lock held, a live switch pending, a twin, a trial boot bless
has not judged yet (R200: no bless-done, no hold), a `--hibernate` GUEST that is no defined domain's name. Else its
worker, detached, announces itself in `/run/toweros/reboot.pid` (rc 0; none in 5 s, rc 1). Every active guest without
autostart (any state but shut off) must be off: a running one gets one `virsh shutdown` (another if it is started
again), a paused or pmsuspended one is never stopped or woken, none gets a `destroy`. A running `--hibernate` guest gets
`virsh dompmsuspend G --target disk` instead, off within 300 s (else `not rebooting: G did not hibernate within 300 s`),
and the guests are stopped once more after it; a worker that gives up starts the hibernated guests again. At most SECS
(10–3600, default 600), outside softdog's bound (§3.4); one still active: `not rebooting: G still runs after SECS s` (or
`G is STATE`, `virsh domstate`'s). Then, no cancel heeded, under the stick lock: the refusals again, `reboot -n`, the
shutdown waited out with the locks held. Log: `/var/log/toweros/reboot.log`. `--status`: `armed PID since TIME` or
`idle`, then its last 5 lines; `--cancel`: a TERM before the reboot (0), `too late` after (1), none armed (2).

### 3.13 `prep-xml.sh` (`usr/local/sbin/prep-xml.sh IN.xml > OUT.xml`)

busybox sed on a `virsh dumpxml` of another host. It rewrites the emulator (any path), QXL and virtio video (VGA), VNC's
listen and, the image's QEMU having no SPICE, a SPICE console (VNC, same listen) and its audio (`none`); SPICE's
channels, USB redirections and smartcards go. What `virsh define` or a start still refuses is refused, exit 1, saying
what to write: other video or a second one, a second VNC, a machine type QEMU does not list, UEFI files or enrolled
Secure Boot keys the image lacks (the cure loses the guest's), `0.0.0.0`, `/mnt/user/`, `websocket=`. **Consoles stay on
loopback (R179):** each `<graphics>` and `<listen>` tag, SPICE's too, is held to an allow-list: `0.0.0.0` (VNC) and
`localhost` become `127.0.0.1`; then no address, `127.0.0.1`, or a `socket` or `none` listen pass. Any other address, a
`network` listen, a double-quoted attribute or a tag that spans lines is refused, exit 2. A refusal prints no XML.

### 3.14 tower-health towerOS facts, stick re-read and a monitor's rules

One copy, this repository's: `rootfs/usr/local/bin/tower-health`, its goldens `tests/fixtures/tower-health/` and its
spec `docs/tower-health-report.md` (every report line, both result-file formats); a monitor's contract test outside this
repo reads these goldens, so a change is paired with one there. Every probe is read-only and bounded; `boot_trial` is
`pending` until bless renames the file (`LoaderBootCountPath` lasts the boot). **`tower-stick-check`** (monthly) never
writes the stick: it cold-verifies each version and generation dir (`*.tmp` skipped), BOOTX64 against
`toweros-bootx64.sha256`, the exact loader.conf, each entry against `entry_conf` and its generation's options, and finds
each twin (§3.1, R178) and each name it cannot look up or read (`unread`, R202; a file of a single cluster reads whole,
unseen), these two said with the way out on stderr and in the kernel log. Its result line and fault tokens: the report
spec. **`tower-vm-backup SRC DST`** (nightly, the `vm-backup` module's one cron line, the replicas one after another, a
DST after those above it, R213; its `checks.sh` refuses a crontab, a site's own, that does not run each; its run lock
refuses a second run): a `bk-<UTC>` snapshot sent raw (`zfs send -w`) into a read-only replica (`volmode=none`; a
filesystem's, `canmount=noauto`, R199); 3 snapshots kept on SRC, 30 on DST, in the pool's order (`createtxg`), no stamp
given twice (R203); a refusal is exit 2 with no result line, a failed stream exit 1, its snapshot destroyed unless the
replica received it (the next run's base). tower-health reads only the result files (their newest line: the report spec,
R203). **A monitor's rules** (one monitor's, outside this repo; the goldens' verdicts) FAIL on: `tower_boot` (entries
`error`/`none`, a `+0`, a trial pending after 900 s, running other than the newest blessed, a `+L` below the running
id); `tower_loader_pins` (bless's pin too, §3.6); `tower_cmdline`; `tower_image_age` (inputs > 45 days old,
`TOWEROS_INPUTS_DATE`: a rebuild from old inputs does not reset it); `tower_unclean`; `tower_pstore`; `tower_early`;
`tower_watchdog` (not softdog, active, nowayout, daemon, §3.4); `tower_stick` (failed, > 35 days); `tower_backup` (a
source missing, failed, > 48 h: the age catches what writes no line, a refusal included).

### 3.15 Static configuration in `rootfs/` and the site's layer

The base holds no site value (a site is its layer, §2.5a); **rendered** files are the layer's, from `system.conf` (the
values shown are examples; `sites/README.md` maps each key to its file). The lines that carry a why:

| File | Content and why |
|---|---|
| cmdline | `iommu=pt cpufreq.default_governor=performance panic=10 watchdog_thresh=30 pstore.kmsg_bytes=4096` after the site's `[kernel] cmdline`, e.g. `isolcpus=domain,managed_irq,<cpus> nohz_full=<cpus> intel_iommu=on` (`isolcpus=` alone left every ZFS thread on cpu 0, where kthreadd forks them, under the guests' vCPU 0: `nohz_full=` moves the kernel's housekeeping to the other CPUs) |
| `etc/modprobe.d/toweros.conf` | `softdep xhci_pci pre: vfio-pci`, `install br_netfilter /bin/false`, softdog `nowayout=1 soft_panic=1`, `blacklist iTCO_wdt` (§3.4), `tiny_power_button power_signal=12` (a PC's power button is usually ACPI's fixed button, which linux's `button` binds no more from 6.18.57: this driver does; 12, SIGUSR2, is busybox init's poweroff, the driver's default SIGPWR its halt); **no** efi_pstore option (§3.2 step 4) |
| `etc/modprobe.d/{site,zfs}.conf` | **rendered**: the vfio-pci ids and the `[kernel] blacklist`; `[zfs]`'s `zfs_arc_max=`, `zfs_arc_min=` and options, e.g. `zfs_scan_mem_lim_fact=128` |
| `etc/modprobe.d/kvm.conf` | `ignore_msrs=1 halt_poll_ns=0`, `kvm_intel nested=1`; ignore_msrs stays: guests were seen reading the MSRs 0x492, 0x87, 0x64d and 0xcf, which KVM does not emulate |
| `etc/lvm/lvm.conf` | in place of the lvm2 package's, whose one setting, `library_dir`, it keeps. `global_filter` rejects `/dev/zd*` and `/dev/zvol/` (R207): a VM's disk is a zvol, and lvm2's udev rule (`69-dm-lvm.rules`) activated on the host the volume groups a guest had made in it, so `zfs destroy` and `zpool export` failed as busy, and the host wrote to a raid1 volume's disk. The line stays as it is and the file's first but for comments (inside another section LVM ignores it), and nothing else in `etc/lvm/*.conf` sets `global_filter`: LVM takes a device when any of its names matches an `a` pattern, a zvol's `/dev/disk/by-id/` link too. A site's own patterns go in `devices/filter`, best in `lvmlocal.conf`. A devices file (`use_devicesfile`, off by default) replaces the filter: LVM then takes the devices it lists, no other. LVM on a real disk works as before; a whole disk given to a guest, and a loop device, are not covered |
| `etc/sysctl.d/90-toweros.conf` | IPv6 off; `kernel.panic = 10`: Alpine's `00-alpine.conf` sets 120 after the cmdline (a booted image read 120); `kernel.dmesg_restrict = 1`, `kernel.kptr_restrict = 2`, `user.max_user_namespaces = 0` (R187: nothing in the image makes a user namespace) |
| `etc/libvirt/qemu.conf` | `user`, `group`, `swtpm_user`, `swtpm_group`: `qemu` and `kvm` (36 and 34, the qemu package's), never root (R187); libvirt's `dynamic_ownership` (on by default) gives each guest's disks, nvram and `/dev/vfio/N` to them while it runs (for good: a read-only or shareable disk's file, an ISO's, and the backing files under a disk's top image), and its vTPM code gives them the vTPM state dir and its files for good. It re-owns files, never the directories above them, so every directory above a disk image or its backing files, an ISO, an nvram file, a chardev's path, a 9p share's dir or a vTPM state dir must let others search it (`o+x`), no definition may turn relabelling off, and what it does not label (a 9p share's dir, a PCI `<rom file=…>`) must be qemu's to use: a host whose guests ran as root checks this before it takes a base with this rule (`UPGRADING.md`, R187 item 2), and a base that carries R194 checks it itself (`preflight.d/R187.sh`, below) |
| `usr/share/toweros/preflight.d/` | the base's checks of a host before it installs (R194): `usr/libexec/toweros/preflight [--root DIR]` runs each `DIR/usr/share/toweros/preflight.d/*.sh` (DIR `/` by default) by `sh` in C order, with `PF_BASE` = DIR and `PF_ROOT` the host's root (empty; a test hook). A check reads, writes nothing, and prints only `FAIL <check>: …` and `WARN <check>: …` lines, which the runner says after `preflight: `; a check that exits non-zero with no FAIL line, or prints another line, is a FAIL, and so is one not ended in 300 s, which is stopped. Exit 2 on a FAIL, else 0. gen_build runs a base's own on a base other than the running one (§3.12a; tower-update's, `tower-config boot --base` and `edit --base` alike: what they build becomes a trial on this host), its refusal gen_build's 3 (tower-config's last line `the preflight of B refused this host (its lines above say why): …`), `tw deploy` the first base that carries it (its bootstrap: the running base's tower-update runs none). `R187.sh`: R187 item 2's rule for every defined guest: each dir above a path it names must let qemu search it, by the bits that apply to qemu (owner qemu, uid 36: u+x; else group kvm, gid 34: g+x; else o+x or t; an ACL is not read, so a grant by one alone is a FAIL whose line says how to pass; a disk's backing files are read by qemu-img only as the format the definition, or the header above, names, never in a raw image, which its guest writes), and no `<seclabel>` of model `dac`, or naming none, may turn relabelling off (`relabel='no'`, `type='none'`; another model's is not judged); a path absent with its parent, a locked dataset's, is a WARN, never a FAIL; what libvirt never labels (a 9p share's own dir, a `<rom file=…>`) is not judged, only the dirs above it; `ovmf.sh`: a WARN when the base's `ovmf` package is another version than the running one's (`# pkg ovmf-`, §2.6) |
| network, `etc/toweros/host.conf`, sshd, keys | **rendered**: `HOST_IP4`, `HOST_GW4`, `VFIO_BDFS`, `HOST_USB_BDF` (bless's facts, §3.6); NICs named by MAC; `br0` static over `lan0`; `ListenAddress`; root's `[user root] key` lines, 0600 in 0700 (`from=`-limited where the site says so); the base's sshd: no passwords, `Subsystem sftp internal-sftp` |
| `etc/conf.d/libvirt-guests` | `LIBVIRT_SHUTDOWN="shutdown"`, `LIBVIRT_MAXWAIT="180"` (a guest still running then is destroyed, so the wait is long; with the ~20 s the rest of a shutdown takes, it stays inside softdog's 360 s, §3.4), `LIBVIRT_START="no"`, `rc_after="nfs samba"`: at a shutdown the guests are stopped before the NFS and SMB servers (§3.11, §3.11b; neither is in a runlevel, import-hdd starts them); an absent or unstarted service is no constraint (boot §5.1) |
| smartd | `[module smartd]`: `-n standby,48,q` per disk and `-q never` (with no disk smartd 7.5 exits 17); `restart-on = /etc/smartd.conf`, which a live switch turns into a reload (a HUP, on which smartd reads it again); the module's checks have the root's smartd read the file, no disk opened, and refuse one it cannot (R211); its laid `conf.d/smartd`, a full restart. A disk meant to spin down needs a drive setting (EPC `Standby_Z`): in `Idle_B`, every SMART read loads its heads again |
| beszel-agent | `[module beszel]`: under `supervise-daemon` (5 s delay, at most 10 respawns in 300 s), its stdout and stderr in syslog under the tag `beszel-agent` at `daemon.info` (it writes every line, its level in it, to stderr), as the account `beszel` (uid and gid 870, no login, locked: the module's `render.sh`, which `checks.sh` verifies); `/var/lib/beszel-agent` is that account's, 0700. It reads `/proc`, `/sys` and the ARC's kstat, all world-readable; SMART is off (`SMART_DEVICES` empty): `smartctl` needs root, and the agent wakes a disk it first finds in standby, which smartd's `-n standby` never does. The port must be 1024 or above: the module's checks refuse a lower one at the build, and so does the start (R183). Its fingerprint falls back to the boot id (`product_uuid` is root's, the image has no `/etc/machine-id`, and its data dir is in RAM): new at each boot, which only a WebSocket-mode hub sees |
| `etc/init.d/zfs-zed` | replaces zfs-openrc's, whose `status()` recursed until busybox sh segfaulted (seen in a booted image's dmesg) |

`config/runlevels`: §3.0's sysinit, boot and default lines (less what is in parentheses) but a module's services
(smartd, beszel-agent: the layer's); **shutdown** killprocs mount-ro; watchdog before toweros-early (§3.4).

## 4. Interfaces a test harness needs from the image

The boot test (§5.3) uses the serial console's, the container's and `tower-update`'s rows. No cmdline word puts a
harness's boot in another mode (R175): its entries are a production stick's, its boots run production checks and timers.

| Harness use | Image interface |
|---|---|
| A stick with `<id>+3.conf` and a counter-less fallback | `build/mkstick.sh -o … --efi out/<id>/systemd-bootx64.efi --site out/<id>/site --gen out/<id>/gen/<id>=<id>+3 out/<id>/toweros/<id>` (a generation's entry boots the base with its layer; without `--gen` a version dir's own entry boots the bare base, with no site's settings); a fallback is a second generation dir on the same base, e.g. one relabelled `toweros-00000000.0`. toweros-early finds its modloop through `gen_base` (the generation's base's), and the modloop hash in the manifest still matches (§3.2 step 11) |
| Serial console | inittab `ttyS0::respawn:/usr/libexec/toweros/serial-getty`; `/etc/securetty` has ttyS0; the kernel console comes from outside the entries (`console=` is a word no entry carries): the boot test passes `console=ttyS0,115200n8` in an SMBIOS type 11 `io.systemd.boot.kernel-cmdline-extra` string |
| Pools a harness makes off the host: `zpool create -o compatibility=openzfs-2.3` | `/usr/share/zfs/compatibility.d/openzfs-2.3` in the rootfs (checked) |
| `toweros.noimport` / hold | `tw_flag` (cmdline, or `/run/toweros.<f>` for hold and noimport only); zfs-import, zfs-import-hdd, tower-state and pstore-archive skip; bless re-checks hold every iteration |
| Boot-count variants: no MAC rule, `pre-up sleep infinity`, `sleep infinity` after zfs-import's mount | `rootfs.cpio.zst` is plain newc + zstd with no signature inside: a harness unpacks, patches, repacks and recomputes the variant's `SHA256SUMS`, in scratch only. The modloop is untouched, so `TOWEROS_MODLOOP_SHA256` still matches |
| tower-update in a test | `TW_HDDSRC` = `/mnt/hdd/backups/toweros` (the boot test copies its second id there) |
| Order check replacing "no circular dependency" (OpenRC breaks a cycle silently, boot §4.2) | check.sh's `rc-depend` model at build time; a harness can check the booted order in the serial log |
| Footprint | check.sh logs the uncompressed cpio size (the tmpfs root's Shmem) |
| Debug shells | `rdinit=/bin/sh`, **not** `init=` (ignored while `/init` exists, kern §5.2); `toweros.shell` for the early-failure shell |
| A container with /dev/kvm | an image from the builder's digest-pinned base (`tw boot-test`'s: `tools/boot.Dockerfile`) |
| Unclean/pstore/stick facts | `/run/toweros/last-shutdown`, `last-reboot`, `pstore_records`, `stick_check`; `/var/log/toweros/boots` |

## 5. Test plan

### 5.1 Unit tests (no boot)

One suite per component, `tests/<name>.test.sh`, each case RED first; its header names the component and where it
runs. `tests/harness.sh` gives `t`, `check`, a temp root `$T` whose fixture trees are the `TW_*`/`TH_*` roots (efivars
in sd-boot's byte layout) and `PATH` stubs that log their argv. Runtime suites run under busybox ash in the pinned
alpine, build suites in `toweros-builder`, tower-health also under `bash --posix` and dash.

### 5.2 Build-level checks (`build/check.sh`, every build)

Every class runs; each miss prints `check: FAIL <n> …` and fails the build. Classes 1–15 hold on any site; 16 is the
site's, judged from the root's own copies with the snapshot's libraries. Of classes 3, 4, 5, 6, 8, 9, 10 and 15, what a
site can change is the base's policy, one copy each in `layer-checks.sh` (`base_paths`, `base_inittab`, `base_sshd`,
`base_programs`, `base_owners`, `base_runlevels`, `base_kernel`, `base_lvm`, `base_timers`), which `layer_checks` runs on
every layer build too, a host's included (R174): a miss there prints a class's line and a `layer:` one. The rest is
the build box's alone: the artifacts (1, 2, 11, 12, 13), class 3's files a site cannot remove and its bootstrap modules
against the modloop (a layer may not change `/lib/modules/`), class 10's power button driver in the modloop, and class
14's compressed base and version dir: 1 manifests (the base's: id, rev, dates, `TOWEROS_EPOCH` = the build date, modloop
sha, the `#` lines (`# builder` with its `drift=`), `release`, zstd level 19 for the modloop and the cpio (§2.11), no
site line; generation 1's, the root's: `layer_toweros_manifest` of the base's, its id the build's, its `# layer site=`
the layer manifest's digest); 2 zfs-lts ↔ linux-lts ↔ zfs; 3 cpio (`/init`, exactly the 32 module files, no
`/etc/hostid` or man/doc, the `openzfs-2.3` file, `/sbin/blkid`, `/sbin/wipefs`, `chronyd -v` with `+NTS`, every
module's `[fetch]` file, enabled or not, with its pin, its mode and 0:0; the base's device nodes exactly `dev/console`
5:1 0600 and `null` 1:3, `random` 1:8, `urandom` 1:9, `zero` 1:5 0666, 0:0, read before the layer goes over it); 4
inittab (§3.5); 5 sshd's base lines, as sshd reads the file (the first of a keyword, Includes, `Match`); 6 the programs
executable; 7 none (the `beszel` module's own checks); 8 owners and modes (`var/lib/swtpm-localca` 36:34 0750 among
them), root locked as `root:*::`; 9 runlevels and `config/order.expect` through `rc-depend` (the base ships both lists
in `usr/share/toweros/`, the copies a host's layer build reads); 10 modprobe.d (§3.2 step 4's efi_pstore rule;
`toweros.conf` and `kvm.conf` read as kmod reads them), `90-toweros.conf`'s IPv6 and hardening lines, sysctl's effective
panic policy, `/etc/modules`, LVM's filter; 11 cmdline (= `config/cmdline`), the entry's options (lib.sh's `entry_opts`),
`SHA256SUMS`, exactly the seven files; `gen/` exactly `<id>/`, holding exactly `layer.cpio.zst`, `layer.manifest` (the
root's copy), `base` (= `<id>`) and the `SHA256SUMS` of those three; `site/` = the root's `etc/toweros/site/`; 12 step
16's `stick.img` (one entry `<id>.conf`, generation 1's, BOOTX64 = `# efi`, loader.conf, `toweros/`, `gen/` and `site/`
= the build's); 13 built unprivileged (the `caps` line); 14 sizes, warnings only: the RAM root, the base's and
generation 1's cpio uncompressed, above 0.35 GiB (R176; the RAM root's share of a 0.42 GiB footprint budget) and the
layer above 5 MB (lib.sh's `layer_sizes`, gen_build's on a host too), the compressed base above 110 MB, the version dir
above 0.30 GB; 15 production timers (`build/check-timers.sh`, `base_timers`: 300/720, 540/600/6/10, `-T 360` and 180,
each set once and never assigned again, R175; no `conf.d/watchdog.*` or `conf.d/libvirt-guests.*`; softdog's lines
exactly `options softdog nowayout=1 soft_panic=1` and iTCO_wdt blacklisted with no option, in what kmod 34 reads, §3.4);
16 the layer (its manifest's `base` and `epoch` the build's, `layer_verify`, `layer_checks`, the modules' and the site's
`checks.sh`). `tests/check-neg.test.sh` tampers with a real build per class and expects a failure.

### 5.3 Proven only by booting (the boot test)

`tools/tw boot-test` proves the template's whole life on blank disks under QEMU/KVM: the first boot, `tower-init`, the
host's own build of the build's layer (byte for byte, §2.5a), `tower-update` and bless, then two live switches (§3.12d):
one left unconfirmed, which its timer reboots into the blessed id gracefully (reboot(2) reached) from 2 s before the
window ends to 10 s after it (the guest's clock, else the host's), and one kept, which runs live, holds the live root to
its layer manifest, keeps root's hash and boots as a trial; every boot logs efi_pstore enabled (R206). Its two builds,
the second from the first's inputs, must reproduce (R191, `reproduce`): `modloop.squashfs` byte for byte, and
`tools/compare-roots.sh --strict` of their cpios naming nothing beyond `tools/reproduce.allow` (the manifest's id, build
instant and `# inputs-from` line; apk.log's wall-clock line), trees then archives, their names in one order, every other
entry, header field and data. Its steps: boottest.py's header. A real counted trial boot proves the 540 s soak.
**Still UNVERIFIED:** the early guard on a hung stick read and `tw_hard_reboot`'s guard when `device_shutdown` blocks.

## Appendix A — evidence

Cited from code and the other documents, or run in unprivileged `alpine:3.24.2` on the build host; E1–E41 in full in the
maintainer's record, kept private. Measured on Alpine 3.24.2 with linux 6.18.54 (2026-10-03); later builds record
Alpine 3.24.4 with linux 6.18.67, and E28 and E30 are not re-measured.

| # | Decisive output |
|---|---|
| E4, E5, E6 | Alpine's shadow `root:::0:::::`; busybox has `sync -f` and `reboot -n`, no `sulogin`; sshd sets its own oom scores |
| E11, E12 | modloop 15 s, `memory.peak=1680429056` under `--memory 2g`; cpio 62,543,882 B, 16 s |
| E17 | stock samba `start_pre() { checkpath --directory "$piddir" }`; sshd honours `rc_need`; libvirtd `rc_need="net"` |
| E28 | linux 6.18.54: `emergency_restart()` (sysrq `b`) runs no notifier and no `device_shutdown()`, which takes `device_lock` per device |
| E29 | systemd 260.2: a failed rename returns "Failed to rename …, ignoring" before `LoaderBootCountPath` is set; Default is looked up with `check_assessment=false`; `LoaderDevicePartUUID` upper-case |
| E30 | linux 6.18.54 `namei_vfat.c`: `vfat_add_entry(new_dir…)` before `fat_remove_entries(old_dir…)` |
| E33, E34 | `ls-remote --tags` lists `….10^{}`, `--refs` only the refs; the alpine image id equals its repo digest |
| E35, E36 | `CapEff: 00000000a80425fb`, no loop node; the indexes unchanged by a 182-file fetch; `OK: 209.1 MiB in 179 packages`, cpio 219,810,480 B; `apk add --initdb -s` rc 99 |
| E37 | only `boot lib` taken from the linux-lts apk; `modprobe -D a b` reads `b` as a parameter; 26 files, 1,261,627 B (32 since R206) |
| E39 | busybox `findfs` knows only `LABEL=` and `UUID=`; util-linux `blkid -t`, `-p`; `sfdisk --part-uuid` works on an image |
| E41 | busybox ash: a HUP trap that exits runs the EXIT trap (`rc=129 … ran-EXIT`); an EXIT trap alone does not |
