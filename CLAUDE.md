# toweros — notes for Claude

towerOS is an immutable Alpine 3.24 hypervisor image booted from a USB stick into RAM: ZFS for the pools, QEMU +
libvirt for the VMs, versioned ids `toweros-YYYYMMDD.N` with boot counting, bless and a fallback. What it is and how
to adopt it: `README.md`; the image's contracts: `docs/design.md`; a site's reference: `sites/README.md`.

A fork adds files and never edits these: see `tools/towerdev/extension.py`.

Read `CONTRIBUTING.md` before changing anything: the shell dialects, a script's header, the exit codes, the test hooks,
the tests and their environments, goldens, where a check goes, commits and the public-text rule are there. This file
adds what an agent needs on top: the product paths, which are an ABI, and the notes below.

## The product, and why its paths are an ABI

| Path | What |
|---|---|
| `build.sh`, `build/` | the build: fetch → image → check. `--site NAME` picks the site (default `example`, or a fork's `DEFAULT_SITE`); the build is local only (into `out/<id>/`, its tag never pushed). `build/seed.sh` makes a seed, `build/provision.sh` a stick (README); `build/builder.lock` holds the builder's package versions (a refused builder: upstream bumps the lock, `sh build/bump-lock.sh`; a fork or an adopter builds with `TOWEROS_BUILDER_DRIFT=warn` until it merges the bump: design §2.3) |
| `config/`, `rootfs/`, `modules/`, `sites/` | the image's inputs: `config/` and `rootfs/` are the generic base, with no site value (bless reads its host facts from the image's `host.conf` alone); the site layer's builder is `rootfs/usr/libexec/toweros/layer-build` with its libraries in `rootfs/usr/lib/toweros/` and the schema `rootfs/usr/share/toweros/system.schema`; `modules/` the upstream modules (samba, nfs, beszel, smartd, syslog-remote, vm-backup); `sites/<site>/system.conf` declares a site once and `sites/<site>/checks.sh` holds its own build checks; `sites/example/` is the template, which builds and boots unedited, and `sites/README.md` the adopters' reference. `rootfs/usr/local/sbin/tower-init` makes a fresh machine's pools; `rootfs/usr/local/sbin/tower-config` changes a host's settings on the host (the stick's `site/`) as generations, and `rootfs/usr/lib/toweros/gen.sh` builds a generation's layer there and is the one stick writer of generations, `tower-update`'s too (R174); `rootfs/usr/lib/toweros/switch.sh` applies a generation to the running host live, kept as the next boot's trial once confirmed and else undone by a timer's reboot (R177): callers source it, and it sources its part `switch-timer.sh` (the pending switch and its timer, which needs lib.sh alone: the timer's sh sources those two) and `layer.sh`, the one formatter and parser of a layer manifest's `path` records (`layer_rec`, `layer_recs`) |
| `tests/` | one suite per component, `harness.sh`, `run.sh`, `unit-envs` (the environments); `tests/fixtures/sites/full/` is a full site of made-up values, `tests/example.test.sh` checks the template; `tests/fixtures/tower-health/` is read by a monitor's contract test too |
| `tools/tw`, `tools/towerdev/` | the dev CLI, Python's standard library: `test`, `build`, `fetch`, `stage-inputs`, `compare-roots`, `deploy`, `boot-test`; `extension.py` loads a fork's optional `local.py` |
| `tools/compare-roots.sh` | two images' roots compared under an allow file: every difference a change may make is named, with its why; `--strict` holds the archives entry by entry too; `tools/reproduce.allow` is boot-test's, for two builds of one commit (R191) |
| `docs/` | `design.md` (the contracts), `facts/` (the measurements), `tower-health-report.md`, `decisions.md` (R173 on), `operations.md` (the adopter's details the README leaves out: refusals, the live switch's rules, twins) |

Moving or renaming a product path breaks something that reads it by name:
- `build/provision.sh` makes a stick from `git archive <the id's tag> build rootfs/usr/lib/toweros/lib.sh`, and
  `build/mkstick.sh` sources `../rootfs/usr/lib/toweros/lib.sh`: every tag ever built must still provision.
- `tools/towerdev/stage_inputs.py` (`tw stage-inputs`) keys the image and each unit suite on `<mode> <blob> <path>` of
  its files and picks the files by path (`IMAGE_NOT` + `BUILD_TOOLS`, per suite `SUITE_ERE`); a fork adds its own rows
  through `local.py`. A rename is a new key. **A new top-level path is an image input** until it is ruled out in
  `IMAGE_NOT`, as this file, `CONTRIBUTING.md`, `UPGRADING.md` and `SECURITY.md` are, so a new file needs no row
  (`sites/README.md` and every `sites/<dir>/` but the built site's are no image input); there is no rig stage and no
  boot path (R175). The suite lints that each `BUILD_TOOLS` path and suite row alternative still matches a tracked
  file. A new `tools/towerdev/` module costs nothing unless build.py or fetch.py imports it: then
  `tests/py/test_stage_inputs.py`'s closure case fails until it is added to `BUILD_TOOLS`.
- `docs/tower-health-report.md`, `rootfs/usr/local/bin/tower-health` and its goldens are a contract with a monitor's
  contract test outside this repo, which reads the goldens: change the three together, and keep each golden's verdict.
- `rootfs/usr/libexec/toweros/preflight` and `rootfs/usr/share/toweros/preflight.d/` (R194): a running base's gen.sh
  runs the new base's runner by that path, and `tw deploy` looks for it on the host; a runner moved is skipped, so its
  checks never run.
- Build ids are the `toweros-*` tags (`build.sh`); the build ignores any other tag. A generation's id, minted on the
  host (lib.sh's `gen_mint`), has the same grammar and no tag; a build's generation 1 has the build's id.

## Decisions

`docs/decisions.md` holds the base's decisions from R173 on (`CONTRIBUTING.md` says when one gets an entry). Code
comments, the facts files and `docs/tower-health-report.md` also cite decisions numbered below R173: those are the
maintainer's record from before the public base, kept private and not in this repository, and a citation of one is a
pointer for the maintainer, never a contract: the contract is what the code does and `docs/design.md` says. Never cite
one in the guides or `docs/design.md`: write the reason. A change a host or a site must act on before an update gets a
note in `UPGRADING.md`.

## Tests

`CONTRIBUTING.md` has the commands, the environments and what each prints. `tools/tw test SUITE…` runs the suites a
change touches, and `tools/tw test --changed` those whose inputs moved since they last passed. `tools/tw boot-test`
needs `/dev/kvm`, Docker and minutes, and a change to the image needs a pass (`tools/tw boot-test --check` says
whether one is recorded). `build.sh` and `tools/tw build` are not tests: they tag commits and fill `out/`.
