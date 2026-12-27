# Contributing to towerOS

What a change needs before it goes to a pull request against `main`: the conventions of the code, the tests and where
they run, and the rules for decisions, commits and public text. `README.md` installs towerOS, `docs/design.md` holds
the image's contracts, and `CLAUDE.md` adds what an AI agent working in this repository needs, among it the product
paths that must never move. A vulnerability goes to no issue and no pull request: `SECURITY.md` says how to report it.

## Before you open a pull request

- `tools/tw test` passes (`all passed`); a change to the image also needs a `tools/tw boot-test` pass.
- A change to a contract (what an adopter, a host or another tool reads or relies on) changes `docs/design.md` with it;
  a decision an adopter would notice gets an entry in `docs/decisions.md`; a change a host or a site must act on before
  an update gets a note in `UPGRADING.md`, and a note about the host's state (a mode, an owner, a file the new base
  needs) also ships a check of it in `rootfs/usr/share/toweros/preflight.d/`, which the new base runs before it installs
  (R194).
- shellcheck 0.9.0 is run on the scripts you changed. Nothing gates on it; a deliberate exception is a
  `# shellcheck disable=SCnnnn` line.
- No product path is moved or renamed: `CLAUDE.md` lists them and what reads each by name.

## Code

- **Shell.** Runtime code is BusyBox ash (BusyBox 1.37) using only what the image ships, and must work with BusyBox
  sed and diff; `tower-health` is strictly POSIX. Build and tool code is POSIX sh.
- **Python.** 3.12 or later, standard library only, in `tools/towerdev/`, started by `tools/tw`; its tests are
  `unittest` cases under `tests/py/`, run by the `towerdev` suite. It calls the ash libraries and never copies a
  runtime rule.
- **A script's header** opens with its usage, what it writes, its exit codes and its environment knobs with their
  defaults.
- **Exit codes.** Most scripts exit 0 done, 2 refused with nothing written (the usage included), 1 failed after
  writing; `build.sh` exits 0 built, 2 the usage, 1 anything else, a refused preflight (which writes nothing) included;
  `tw deploy --reboot` exits 2 after a successful install when tower-reboot refused or the running base has none (the
  reboot step wrote nothing, the trial stays pending: R196 item 4). An irreversible step takes `--dry-run`, refuses
  without `--yes`, and runs every pre-check before any write (`tower-init`).
- **Test hooks** are environment variables that default to the real thing, one prefix per component: `TW_*` roots for
  runtime code (`TH_*` in tower-health, `TI_*` in tower-init), `TOWEROS_*` (build), `SI_*` (stage-inputs), `TB_*`
  (boot-test), `TD_*` (deploy), `PF_*` (preflight).
- **Citations.** `R<n>` is a decision of `docs/decisions.md` (R173 on); `§n` cites `docs/design.md`, and `pkg §n`,
  `kern §n` and `boot §n` the facts files in `docs/facts/`. Code comments, the facts files and
  `docs/tower-health-report.md` may cite a decision numbered below R173: those are the maintainer's record from before
  the public base, kept private, and a citation of one is a pointer for the maintainer, never a contract. The guides
  (`README.md`, `sites/README.md`, `docs/operations.md`, `UPGRADING.md`, `SECURITY.md`, this file) and
  `docs/design.md` never cite one: they write the reason instead.

## Tests

```sh
tools/tw test [--changed] [--strict [--allow-skip S,…]] [-j N] [SUITE…]  # every suite (or those named), ~2 min
tools/tw boot-test [--keep] [REV]       # the template built, provisioned and booted in QEMU/KVM
tools/tw boot-test --check [REV]        # exit 0 when a pass is recorded for REV or for its image inputs
```

`tools/tw` needs python3 3.12 or later, which one interpreter per call checks first; it runs `tools/towerdev/`, the
standard library only, with its bytecode cached in `${XDG_CACHE_HOME:-~/.cache}/toweros-pyc`, and is tested by the host
suite `towerdev`.

### tw test

`tw test` runs each suite in its environment from `tests/unit-envs` (a suite on no line is rt; a fork adds its own
environments through `local.py`): rt and bt at once, then the host suites. It prints `== <env>: <run.sh's last line>`
per environment, with `(skipped: a, b)` when a suite skipped and the environment's seconds, `(63 s)`, last, then
`all passed` (`(skipped: <env>/<suite>, …)`) or `FAILED: <env>/<suite>…` with their output; exit 0, 1, 2 usage, 130/143
on INT/TERM.

- `--strict` passes `-r` to `run.sh`: a skip fails, a skipped unittest case of `towerdev` too. `--allow-skip SUITE[,…]`
  (or `ENV/SUITE`) allows the named suites to skip, still listed, and fails any other: CI runs `tw test --strict
  --allow-skip check-neg`, since CI makes no build.
- Without `-j`, the host suites run one at a time and each image at nproc/2: suites that wait in real time flake under
  load.
- `--changed` runs only the suites whose stage-inputs key moved since they last passed under it. The key is of the
  working tree, uncommitted edits included, salted with what the suite runs on (its environment's image tag and docker
  image id; on the host, PATH's python3 and git versions). It keeps the last 8 passing keys of a suite, so switching
  branches reruns nothing that passed on one. A suite whose inputs were edited while it ran is not recorded as passed (a
  line on stderr names it): the suites read the live checkout. A suite whose image is not there yet runs, and is keyed
  once `tw test` has made the image, so that its pass is stored.
- The git variables of a hook's repository (`GIT_DIR`, …) never reach the host suites.

### tw boot-test

`tw boot-test` is not part of `tw test`: it needs `/dev/kvm`, Docker and minutes. It builds the template twice, checks
that the two builds reproduce (one modloop; the cpios, entry for entry, differ only as `tools/reproduce.allow` says),
seeds and provisions a stick, boots it in QEMU/KVM inside Docker, runs `tower-init`, reboots, `tower-update`s to the
second id and waits for bless. Every boot's console must show toweros-early's `efi_pstore enabled` before the login
prompt, or its step fails: a panic of that boot would leave no record (R206). The two builds get your
`TOWEROS_BUILDER_DRIFT` (`warn` when your builder is not the lock's) and no other `TOWEROS_*` variable. Exit 0 PASS,
which writes `${XDG_CACHE_HOME:-~/.cache}/toweros-boot/<sha>.pass` (`PASS <sha> <utc> <id1> <id2> <s>s image=<key>`, the
key of `TOWEROS_SITE=example tw stage-inputs hash image <sha>`); 1 FAIL (the failed step and the serial log's path); 2
usage, no `/dev/kvm` or no Docker. `--check [REV]` exits 0 when a pass is recorded for REV or for any commit with the
same image key (a docs-only commit needs no new run), else 1. A change to the image needs a pass. The key is the
template's image's, whatever a fork's `DEFAULT_SITE`, and the image's alone: a change to the boot test itself
(`tools/towerdev/boottest.py`, `tools/towerdev/compare_roots.py`, `tools/reproduce.allow` or `tools/boot.Dockerfile`)
moves no key, and `--check` still finds the old pass: such a change needs a run of its own.

### The environments, by hand

Underneath, `tests/run.sh [-j N] [SUITE…]` (all suites when none is named). A suite outside its environment prints a
`<suite>: SKIP: why` line (`harness.sh`'s `require`) and passes, so `all passed` from one image does not cover the
others (`-r` makes a skip a failure). By hand, one environment of `tests/unit-envs` at a time, its line's suites (rt:
`build/Dockerfile`'s first `FROM`, where every suite may run and the others skip; bt: `toweros-builder`; host: the
machine itself, with git and python3):

```sh
docker run --rm --network none -v "$PWD":/w:ro IMAGE sh /w/tests/run.sh [-j N] SUITE…   # IMAGE: rt or bt
sh tests/run.sh [-j N] SUITE…                                                             # the host line
```

Apart from all of these, and from `tw test`: `bash --posix tests/tower-health.test.sh; dash tests/tower-health.test.sh`
(the suite under the other shells).

- **Images.** `tw test` tags and makes them (`towerdev.suites.env_image`): rt is `build/Dockerfile`'s first `FROM`, bt
  `toweros-builder` at its Dockerfile's sha256[:12]; rt is pulled and bt built when missing (a changed Dockerfile is a
  new tag). By hand: `docker build -t toweros-builder:test build/`.
- **check-neg** tampers with a real build, and a build older than the tree fails its baseline. `tw test` mounts the
  newest build of this checkout's `out/` (or of a dir a fork adds, `CHECK_NEG_ROOTS`) whose manifest's
  `TOWEROS_GIT_REV` has the working tree's image key (`tw stage-inputs hash image`), that build alone; with none,
  check-neg skips and one stderr line names the newest build and its rev. Either way bt sees the checkout's `out/`
  empty: without `TOWEROS_CHECK_OUT` check-neg takes the newest `/w/out/toweros-*`, stale or not. By hand: the newest
  `out/toweros-*` of this checkout, or `TOWEROS_CHECK_OUT`.
- **`run.sh -j`** runs the suites through `xargs -P`, not as its own background jobs: ash and dash start those with
  SIGINT ignored, which a script cannot trap.
- **`build.sh` is not a test:** it tags commits and fills `out/`.

### Goldens and fixtures

Goldens and fixtures are written and reviewed by hand; nothing regenerates them (tower-health's suite prints a `diff|`
block on a mismatch). Fixture values are made up: RFC 5737 addresses, locally administered `02:` MACs, invented serials
and keys. `docs/tower-health-report.md`, `rootfs/usr/local/bin/tower-health` and its goldens are a contract with a
monitor's contract test outside this repository, which reads the goldens: change the three together, and keep each
golden's verdict.

### Where a check goes

A check that holds on any site goes in `build/check.sh` / `tests/static.test.sh`, with its values read from
`sites/<site>/system.conf` (a layer check, `layer-checks.sh`, when the layer decides it). One that only a site's own
choices make true goes in that site's `checks.sh` and its own suite, so that the base stays generic and a fork keeps
its own facts in its own files. The public suites run against `sites/example/` and `tests/fixtures/sites/full/`. A check
of the host a new base needs before it installs goes in `rootfs/usr/share/toweros/preflight.d/` and
`tests/preflight.test.sh` (R194, design §3.15): it reads under `$PF_ROOT`, writes nothing and prints only `FAIL <check>:
…` and `WARN <check>: …` lines, and a path it cannot see, a locked dataset's, is a WARN.

## Decisions and the design documents

`docs/decisions.md` holds the base's decisions from R173 on, one entry each, appended with the next number, and only
for a decision an adopter would notice: what was chosen, why, and what it costs if it is wrong. An implementation
choice goes in its commit's body. The design documents describe the current contracts and change when a contract
does, not when an internal does.

## Commits

One subject line of at most 72 characters, `<area>: <what>`, and a body only when the why needs it, e.g.
`build/seed.sh: refuse a seed directory that exists`.

## Public text

Public text names no machine, address, key or serial of anyone's: examples use RFC 5737 addresses, `02:` MACs and
made-up names.
