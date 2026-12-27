#!/bin/sh
# tests/stage-inputs.test.sh: tw stage-inputs (tools/towerdev/stage_inputs.py), the per-stage input sets (image,
# unit-<suite>; no rig stage, R175) and the image and unit keys (R99–R103, R160; no result store, R198), upstream's
# rules: what holds in any checkout, a fork's or the public one. A fork's own rows (towerdev.local: its IMAGE_NOT,
# BUILD_TOOLS and suite rows) are its own suite's. The membership cases and the lints against the real suites need python3 >= 3.12 alone;
# the dead-row lint, the sets over the real tree and the key/diff cases need git too. A host suite
# (tests/unit-envs): the runtime image has neither.
# shellcheck disable=SC2016
. "$(dirname "$0")/harness.sh"

require 'a host suite (tests/unit-envs): python3 >= 3.12 (tools/tw)' python3
PATH=$REALPATH python3 -c 'import sys; sys.exit(sys.version_info < (3, 12))' ||
	{ echo "$SUITE: SKIP: python3 here is older than 3.12 (tools/tw refuses it)"; finish; }
si() { sh "$ROOT/tools/tw" stage-inputs "$@"; }
in_() { si in "$1" "$2"; }
out_() { not si in "$1" "$2"; }
# has_all STAGE LABEL PATH… / lacks_all: one `members` call for every PATH (each tw start costs ~45 ms), then one
# check each, named printf LABEL PATH (LABEL holds one %s); mem PATH: PATH is in the last call's members
mem() { grep -qxF -- "$1" "$T/members"; }
has_all() {
	_ha_s=$1 _ha_l=$2
	shift 2
	printf '%s\n' "$@" | si members "$_ha_s" > "$T/members"
	for _ha_p; do
		# shellcheck disable=SC2059 # LABEL is a format
		check "$(printf "$_ha_l" "$_ha_p")" mem "$_ha_p"
	done
}
lacks_all() {
	_ha_s=$1 _ha_l=$2
	shift 2
	printf '%s\n' "$@" | si members "$_ha_s" > "$T/members"
	for _ha_p; do
		# shellcheck disable=SC2059 # LABEL is a format
		check "$(printf "$_ha_l" "$_ha_p")" not mem "$_ha_p"
	done
}
# rc COMMAND…: prints the exit code, output discarded
rc() { "$@" > /dev/null 2>&1; echo $?; }
# the site the image set reads (TOWEROS_SITE, which the harness unsets; else a fork's DEFAULT_SITE; else example)
IMG_SITE=$(cd "$ROOT" && PATH=$REALPATH PYTHONPATH=tools PYTHONDONTWRITEBYTECODE=1 python3 -c 'from towerdev.stage_inputs import SITE; print(SITE)')
check 'the site was read' [ -n "$IMG_SITE" ]

# ---------------------------------------------------------------- membership (no git)
t membership-image
check 'image has lib.sh (tw stage-inputs in)' in_ image rootfs/usr/lib/toweros/lib.sh
check 'image lacks docs/design.md (tw stage-inputs in)' out_ image docs/design.md
has_all image 'image has %s' rootfs/usr/lib/toweros/lib.sh rootfs/etc/inittab config/packages build/image.sh \
	build/Dockerfile build.sh .gitignore .gitattributes rootfs/.gitattributes modules/samba/module.conf \
	"sites/$IMG_SITE/system.conf" newtop/file
lacks_all image 'image lacks %s' docs/design.md docs/facts/x.md README.md CLAUDE.md CONTRIBUTING.md UPGRADING.md \
	SECURITY.md LICENSE tests/lib.test.sh tests/harness.sh tests/fixtures/xml/a.xml tests/unit-envs tools/x.sh local/x \
	.github/workflows/x.yml sites/README.md

# the docs feed no stage but the suites that read them (R160: no docs stage)
t membership-docs
check 'docs is no stage (R160)' [ "$(rc si in docs docs/design.md)" = 2 ]
for s in image unit-lib unit-early unit-build-host unit-static unit-check-neg unit-harness unit-run unit-example; do
	check "a docs/design.md change feeds no $s" out_ "$s" docs/design.md
done
check 'docs/tower-health-report.md feeds tower-health' in_ unit-tower-health docs/tower-health-report.md

t membership-unit
for s in lib early backstop build-host zzz-unknown; do
	printf '%s\n' tests/harness.sh tests/run.sh tests/post-fx.sh rootfs/usr/lib/toweros/lib.sh "tests/$s.test.sh" \
		"tests/fixtures/$s/a/b" | si members "unit-$s" > "$T/members"
	check "unit-$s has the harness" mem tests/harness.sh
	check "unit-$s has the runner" mem tests/run.sh
	check "unit-$s has a new tests/*.sh helper" mem tests/post-fx.sh
	check "unit-$s has lib.sh" mem rootfs/usr/lib/toweros/lib.sh
	check "unit-$s has its own file" mem "tests/$s.test.sh"
	check "unit-$s has its own fixtures" mem "tests/fixtures/$s/a/b"
done
check 'unit-lib lacks another suite' out_ unit-lib tests/early.test.sh
check 'unit-lib lacks another suite fixtures' out_ unit-lib tests/fixtures/early/x
check 'unit-lib lacks rootfs scripts' out_ unit-lib rootfs/usr/libexec/toweros/early
check 'unit-early has early' in_ unit-early rootfs/usr/libexec/toweros/early
check 'unit-early has its init.d' in_ unit-early rootfs/etc/init.d/toweros-early
check 'unit-early lacks backstop' out_ unit-early rootfs/usr/libexec/toweros/backstop
check 'unit-early lacks early.bak (anchored)' out_ unit-early rootfs/usr/libexec/toweros/early.bak
# check-neg runs check.sh and mkstick.sh of the tree against a real build: the image set (the runner keys B in, R157)
has_all unit-check-neg 'unit-check-neg has %s' build/check.sh build/mkstick.sh build.sh config/packages \
	rootfs/etc/inittab rootfs/usr/libexec/toweros/layer-build modules/beszel/module.conf "sites/$IMG_SITE/system.conf" \
	.gitignore
lacks_all unit-check-neg 'unit-check-neg lacks %s' docs/design.md tools/x.sh tests/unit-envs README.md
check 'unit-harness lacks tools/' out_ unit-harness tools/x.sh
check 'unit-run lacks rootfs/ scripts' out_ unit-run rootfs/usr/libexec/toweros/early
check 'an unknown suite takes everything' in_ unit-zzz-unknown docs/design.md
check 'an unknown suite takes tools/' in_ unit-zzz-unknown tools/x.sh
check 'unit-stage-inputs takes everything (its lints read the repo)' in_ unit-stage-inputs docs/design.md
check 'a suite name is a literal (the dot of prep-xml.test.sh)' out_ unit-prep-xml tests/fixtures/prep-xmlX/a
check 'unit-samba has samba_guard, modules/samba/render.sh (R163, R171)' in_ unit-samba modules/samba/render.sh
check 'unit-samba lacks build/common.sh (samba_guard left it, R171)' out_ unit-samba build/common.sh
check 'unit-samba has the nfs module' in_ unit-samba modules/nfs/files/etc/init.d/nfs
check 'unit-samba has the full fixture site (its host values)' in_ unit-samba tests/fixtures/sites/full/system.conf
check 'unit-samba lacks build/image.sh' out_ unit-samba build/image.sh
check 'unit-build-host has the schema (the preflight validates system.conf, R171)' in_ unit-build-host rootfs/usr/share/toweros/system.schema
check 'unit-build-host has layer-checks.sh (layer_refusals at the preflight)' in_ unit-build-host rootfs/usr/lib/toweros/layer-checks.sh
check 'unit-build-host has the full fixture site (its sites/hv1)' in_ unit-build-host tests/fixtures/sites/full/system.conf
check 'unit-modules has the schema (an upstream module'"'"'s options validate with it)' in_ unit-modules rootfs/usr/share/toweros/system.schema
has_all unit-static 'unit-static has %s (it lints every suite)' tests/early.test.sh tests/zz-new.test.sh
for s in example sections static; do
	check "unit-$s has the full fixture site" in_ "unit-$s" tests/fixtures/sites/full/system.conf
done
check 'unit-example has the template' in_ unit-example sites/example/system.conf
check 'unit-example has sites/README.md (its readme case)' in_ unit-example sites/README.md
check 'unit-example has site_validate (build/common.sh)' in_ unit-example build/common.sh
check 'unit-example lacks another site' out_ unit-example sites/foo/system.conf
has_all unit-towerdev 'unit-towerdev has %s' tools/towerdev/testrun.py tools/towerdev/stage_inputs.py tools/tw \
	tests/py/test_testrun.py tests/unit-envs build.sh build/Dockerfile tools/compare-roots.sh
check 'unit-towerdev lacks another tool' out_ unit-towerdev tools/x.sh
lacks_all image 'the image lacks %s' tools/towerdev/testrun.py tools/towerdev/stage_inputs.py tools/towerdev/suites.py \
	tools/towerdev/compare_roots.py tests/py/test_shell.py tests/unit-envs tools/twx tools/t tools/towerdevx/y tools/x.sh
# build.sh is a launcher of tools/tw build, and the build runs the snapshot's tools/tw fetch: BUILD_TOOLS (tw and the
# modules they import) shape the image, so they are image inputs and in the suites that run the build (R172)
set -- tools/tw tools/towerdev/build.py tools/towerdev/fetch.py tools/towerdev/shell.py tools/towerdev/__main__.py \
	tools/towerdev/__init__.py tools/towerdev/extension.py
has_all image 'the image has %s (build.sh and the fetch run it)' "$@"
has_all unit-build-host 'unit-build-host has %s' "$@"
has_all unit-check-neg 'unit-check-neg has %s' "$@"
# a module the build does not import is no image input: a new module needs no row
lacks_all image 'the image lacks %s' tools/towerdev/newmod.py tools/towerdev/sub/x.py
has_all unit-towerdev 'unit-towerdev has %s' tools/towerdev/newmod.py tools/towerdev/sub/x.py
check 'members filters stdin' [ "$(printf 'docs/a\nrootfs/b\ntools/c\n' | si members image)" = rootfs/b ]

t usage
check 'unknown stage → 2' [ "$(rc si in nosuch rootfs/x)" = 2 ]
check 'unknown stage hash → 2' [ "$(rc si hash nosuch)" = 2 ]
check 'no command → 2' [ "$(rc si)" = 2 ]
check 'ledger, gate and imgkey are gone (R138)' sh -c "[ '$(rc si ledger)' = 2 ] && [ '$(rc si gate)' = 2 ] && [ '$(rc si imgkey)' = 2 ]"
check 'changed and stages are gone (R160)' sh -c "[ '$(rc si changed HEAD HEAD)' = 2 ] && [ '$(rc si stages)' = 2 ]"
check 'lookup and record are gone (R198)' sh -c "[ '$(rc si lookup image xyz)' = 2 ] && [ '$(rc si record image xyz PASS abcdef0 x)' = 2 ]"
check '--help prints the usage' sh -c "sh '$ROOT/tools/tw' stage-inputs --help | grep -q 'tw stage-inputs diff STAGE BASE REV'"
check '--help names no gate, ledger, imgkey, changed or stages' \
	sh -c "! sh '$ROOT/tools/tw' stage-inputs --help | grep -Eq 'gate |ledger|imgkey|tw stage-inputs (changed|stages)'"

# R175: no rig stage and no boot path. `rig` is refused as any unknown stage by every command, the usage names no rig,
# and the module keeps no BOOT_NOT, RIG_HARNESS or BOOT (a fork's local.py defining the first two changes no set and
# fails no lint: tests/py/test_stage_inputs.py's Rules)
t no-rig-stage
for cmd in 'in rig rootfs/etc/inittab' 'list rig' 'hash rig' 'diff rig HEAD HEAD'; do
	# shellcheck disable=SC2086 # the words of the command
	si $cmd > "$T/si.out" 2> "$T/si.err" < /dev/null
	check "$cmd → 2" eq "$?" 2
	check "$cmd: refused as no such stage" eq "$(cat "$T/si.err")" "stage-inputs: unknown stage: 'rig'"
	check "$cmd: nothing on stdout" not [ -s "$T/si.out" ]
done
check 'members rig → 2' [ "$(printf 'rootfs/etc/inittab\n' | rc si members rig)" = 2 ]
check '--help names no rig' sh -c "! sh '$ROOT/tools/tw' stage-inputs --help | grep -Eqiw 'rig'"
PATH=$REALPATH PYTHONPATH=$ROOT/tools PYTHONDONTWRITEBYTECODE=1 python3 -c '
from towerdev import stage_inputs as m
print(" ".join(n for n in ("BOOT_NOT", "RIG_HARNESS", "BOOT") if hasattr(m, n)))' > "$T/si.names" 2>&1
check 'the module has no BOOT_NOT, RIG_HARNESS or BOOT' eq "$(cat "$T/si.names")" ''

# ---------------------------------------------------------------- lints against the real repo (no git)
# every repo path a suite names ($ROOT/<path>, or a bare build/ config/ rootfs*/ docs/ tools/ modules/ sites/ path on a
# code line) is in that suite's set; a directory reference must cover a file under it (a fork lints its own dirs), a
# glob ("$ROOT"/tests/*.test.sh) a new file it would match
t lint-suites
: > "$T/allrefs"
for f in "$ROOT"/tests/*.test.sh; do
	s=${f##*/}
	s=${s%.test.sh}
	case $s in stage-inputs) continue ;; esac # takes everything (its own data)
	grep -v '^[[:space:]]*#' "$f" |
		grep -oE '\$\{?ROOT\}?"?/[A-Za-z0-9_./*-]+|(^|[ "=(])(build|config|rootfs[a-z-]*|docs|tools|modules|sites)/[A-Za-z0-9_./-]+' |
		sed 's/^[ "=(]//; s/^\${\{0,1\}ROOT}\{0,1\}"\{0,1\}\///; s/\/*$//; s/\.$//' | sort -u | while read -r p; do
		case $p in
		'' | out | out/* | cache/* | rootfs | rootfs-) continue ;;
		*\**) printf '%s\n' "$p" | sed 's/\*/zz-any/g'; continue ;;
		esac
		[ -e "$ROOT/$p" ] || continue # a path the suite builds in its own temp tree
		if [ -d "$ROOT/$p" ]; then echo "$p/zz-any"; else echo "$p"; fi
	done > "$T/refs"
	si members "unit-$s" < "$T/refs" > "$T/in"
	cat "$T/refs" >> "$T/allrefs"
	while read -r p; do
		check "unit-$s covers $p (named by tests/$s.test.sh)" grep -qxF "$p" "$T/in"
	done < "$T/refs"
done

check 'the suites name repo paths (the lint ran)' [ "$(sort -u "$T/allrefs" | wc -l)" -gt 50 ]
# the towerdev suite's unittest cases (tests/py/*.py) name the repo's files as `REPO / "<path>"` (REPO is the repo
# root, as $ROOT in a suite; an f-string's path up to its first `{`): each is in unit-towerdev's set. `REPO / "tools"`
# alone is the package's PYTHONPATH, whose files are tools/towerdev/
for f in "$ROOT"/tests/py/*.py; do
	grep -v '^[[:space:]]*#' "$f" | grep -oE 'REPO / f?"[A-Za-z0-9_./{}-]+"' |
		sed 's/^REPO \/ f\{0,1\}"//; s/"$//; s/{.*//; s/\/*$//' | sort -u | while read -r p; do
		case $p in '' | tools) continue ;; esac
		[ -e "$ROOT/$p" ] || continue
		if [ -d "$ROOT/$p" ]; then echo "$p/zz-any"; else echo "$p"; fi
	done
done | sort -u > "$T/pyrefs"
check 'the tests/py cases name repo paths (the lint ran)' grep -qx build.sh "$T/pyrefs"
si members unit-towerdev < "$T/pyrefs" > "$T/in"
while read -r p; do
	check "unit-towerdev covers $p (named by a tests/py case)" grep -qxF "$p" "$T/in"
done < "$T/pyrefs"

# provision.sh rebuilds sticks from `git archive … build rootfs/usr/lib/toweros/lib.sh`: image inputs
for p in build/zz-any rootfs/usr/lib/toweros/lib.sh; do check "image covers provision's $p" in_ image "$p"; done

# the paths the image set leaves out are never named by the code that builds: no code line of build.sh/build/ names
# docs/ tests/ tools/ (but the image's own tools/ inputs) README or CLAUDE.md (comments aside)
t lint-excluded
code() { (cd "$ROOT" && find "$@" -type f) | while read -r f; do grep -v '^[[:space:]]*#' "$ROOT/$f" | sed "s|^|$f: |"; done; }
# build.sh launches tools/tw build: the build's Python (build.py, fetch.py) is build code too, and a path it names may
# be one of the image's tools/ inputs (tools/tw, the modules), never another
code build.sh build tools/towerdev/build.py tools/towerdev/fetch.py > "$T/bcode"
check 'build code read' [ -s "$T/bcode" ]
grep -oE '(^|[^A-Za-z0-9_.-])((docs|tests|tools)/[A-Za-z0-9_./-]*|README\.md|CLAUDE\.md)' \
	"$T/bcode" | sed 's/^[^A-Za-z]//' | sort -u > "$T/bnamed"
check 'build code names tools/tw (the launcher; the lint ran)' grep -qx tools/tw "$T/bnamed"
si members image < "$T/bnamed" > "$T/bimage"
check 'build.sh/build/ and the build modules name no path the image set leaves out' \
	eq "$(comm -13 "$T/bimage" "$T/bnamed" | tr '\n' ' ')" ''

# what a file in a unit set sources is in the same set: "PATH DEP" for each `. "…/NAME.sh"` of a code line of rootfs/,
# build/, modules/ and the suites, whatever names its directory (${TW_LIB%/*}, $SRC, a `for f in …; do . "$d/$f.sh"`),
# NAME.sh being the one in rootfs/usr/lib/toweros/ or build/; "PATH ? TARGET" when it names neither, which is no
# library of the repo (below) or a form to teach this. A file but a suite that only names TW_LIB or common.sh needs
# them too
t lint-sourcing
(cd "$ROOT" && find rootfs build build.sh modules tests/*.test.sh -type f 2> /dev/null) > "$T/files"
cat > "$T/sourced.py" << 'EOF'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
dot = re.compile(r"""(?:^|&&|\|\||[;({'"]|\bthen|\bdo|\belse)\s*\.\s+(\\?"[^"\\]+|[$/][^\s;)'"]+)""")
for p in sys.stdin.read().splitlines():
    words = {}  # the last `for VAR in WORDS` of each VAR
    for line in (root / p).read_text(errors="replace").splitlines():
        if line.lstrip().startswith("#"):
            continue
        words |= {var: ws.split() for var, ws in re.findall(r"\bfor (\w+) in ([\w -]+)", line)}
        for target in (t.lstrip('\\"') for t in dot.findall(line)):
            m = re.search(r"/(?:([\w-]+)|\$\{?(\w+)\}?)\.sh\}?$", target)
            names = ([m[1]] if m[1] else words.get(m[2], [])) if m else []
            deps = [d for n in names for d in (f"rootfs/usr/lib/toweros/{n}.sh", f"build/{n}.sh") if (root / d).is_file()]
            for d in deps if names and len(deps) == len(names) else ["? " + target]:
                print(p, d)
EOF
PATH=$REALPATH python3 "$T/sourced.py" "$ROOT" < "$T/files" > "$T/sourced"
grep -v ' ? ' "$T/sourced" > "$T/deps"
while read -r p; do
	grep -q 'build/common\.sh' "$ROOT/$p" 2> /dev/null && echo "$p build/common.sh" >> "$T/deps"
	grep -q 'TW_LIB\|toweros/lib\.sh' "$ROOT/$p" 2> /dev/null && echo "$p rootfs/usr/lib/toweros/lib.sh" >> "$T/deps"
done << EOF
$(grep -v '^tests/' "$T/files")
EOF
sort -u -o "$T/deps" "$T/deps"
for f in "$ROOT"/tests/*.test.sh; do
	s=${f##*/}
	s=${s%.test.sh}
	case $s in stage-inputs) continue ;; esac
	cut -d' ' -f1 "$T/deps" | si members "unit-$s" > "$T/in"
	cut -d' ' -f2 "$T/deps" | sort -u | si members "unit-$s" > "$T/members"
	while read -r p d; do
		grep -qxF "$p" "$T/in" || continue
		check "unit-$s: $p needs $d" mem "$d"
	done < "$T/deps"
done
check 'some files source lib.sh (the lint ran)' grep -q 'lib\.sh$' "$T/deps"
check 'some files source common.sh (the lint ran)' grep -q 'common\.sh$' "$T/deps"
check 'it follows ${TW_LIB%/*}/NAME.sh' grep -qx 'rootfs/usr/local/sbin/tower-init rootfs/usr/lib/toweros/site.sh' "$T/deps"
check '...and a loop over the names' grep -qx 'build/common.sh rootfs/usr/lib/toweros/sections.sh' "$T/deps"
# what the runtime sources that is none of the repo's libraries: lib.sh by its path in a variable, a file of the host's
# or the layer's (conf.d, a health check, a module's checks.sh), an inline sh's argument
grep ' ? ' "$T/sourced" | grep -v '^tests/' | cut -d' ' -f3- | sort -u |
	grep -vxE '\$TW_LIB|\$lib|\$1|\$HC|\$M/checks\.sh|\$_st_f|(\$_st_l)?/etc/conf\.d/[A-Za-z.$_]+' > "$T/unknown"
check "every sourcing line is followed ($(tr '\n' ' ' < "$T/unknown"): teach sourced.py the form, or add it here)" \
	[ ! -s "$T/unknown" ]

# the site layer's trees (R171): modules/ and the one site's sites/<site>/ are image inputs; another site's directory
# and sites/README.md are not
t site-layer-sets
has_all image 'image has %s' modules/samba/files/etc/init.d/samba modules/nfs/files/etc/init.d/nfs \
	modules/samba/files/etc/samba/smb.conf modules/beszel/files/etc/conf.d/beszel-agent modules/samba/checks.sh
check 'image lacks sites/README.md' out_ image sites/README.md
# an adopter's site (sites/README.md: cp -r sites/example sites/<name>): the image reads sites/<site>/ alone, so any
# other sites/<dir>/ is no image input, and a name that only begins or ends like the site's is another site's
P=$(printf '%s' "$IMG_SITE" | cut -c1) Q=${IMG_SITE%?}
lacks_all image "image lacks %s (another site's)" sites/zz-other/system.conf sites/zz-other/checks.sh \
	sites/zz-other/rootfs/etc/motd sites/zz-other/modules/m/module.conf "sites/$P/system.conf" "sites/$Q/system.conf" \
	"sites/${IMG_SITE}x/system.conf" "sites/${IMG_SITE}2/checks.sh" "sites/x$IMG_SITE/system.conf"
has_all image "image has %s (the site's own)" "sites/$IMG_SITE/system.conf" "sites/$IMG_SITE/checks.sh" \
	"sites/$IMG_SITE/rootfs/etc/motd" "sites/$IMG_SITE/modules/m/module.conf"

# ---------------------------------------------------------------- the real tree (git)
require "the git cases: sh tests/stage-inputs.test.sh" git

# every BUILD_TOOLS path and every alternative of each suite row still matches a tracked file: a row whose path is
# gone is dropped, not kept as a dead name (a new image input needs no row; IMAGE_NOT keeps its lookahead and a fork's
# archived dirs on purpose and is not linted). Upstream's rows are linted always, a fork's own (towerdev.local: its
# BUILD_TOOLS and SUITE_ERE) when there is a local.py
t lint-dead-rows
git -C "$ROOT" -c core.quotePath=false ls-files > "$T/tracked"
check 'the tracked files were listed (the lint ran)' [ "$(wc -l < "$T/tracked")" -gt 100 ]
PATH=$REALPATH PYTHONPATH=$ROOT/tools PYTHONDONTWRITEBYTECODE=1 python3 -c '
import re, sys
from towerdev.stage_inputs import row_alternatives
paths = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\n")[:-1]
for row, alt in row_alternatives():
    rx = re.compile(alt)
    print(f"{row}\t{alt}\t{sum(1 for p in paths if rx.search(p))}")
' < "$T/tracked" > "$T/alts"
check 'the rows were taken apart (the lint ran)' [ "$(wc -l < "$T/alts")" -gt 100 ]
tab=$(printf '\t')
while IFS=$tab read -r row alt n; do
	check "$row: $alt matches a tracked file (else drop it from tools/towerdev/stage_inputs.py)" [ "$n" -gt 0 ]
done < "$T/alts"

# the sets over the real tree, its history and the paths at each set's edges (list, hash, salted hash, diff, members)
# against their documented rules: tests/py/test_stage_inputs.py's cases, here because this suite is keyed on every
# file, so a new path the rules classify differently reruns them
t sets-over-the-tree
(cd "$ROOT" && PATH=$REALPATH PYTHONPATH=tools PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests/py \
	-t tests/py -k test_members_on_history_and_edges -k test_list_and_key_are_the_sets_over_the_tree \
	-k test_diff_is_the_changed_paths_in_the_set) > "$T/ml.out" 2>&1
rc=$?
check 'tw stage-inputs gives the documented sets, keys and diffs on the tree' eq "$rc" 0 || cat "$T/ml.out"
check '...three cases ran' grep -q '^Ran 3 tests' "$T/ml.out"

# ---------------------------------------------------------------- keys and diffs (a sandbox repo)
git_sandbox
R=$T/repo
SI_REPO=$R
export SI_REPO
K1=1111111111111111111111111111111111111111111111111111111111111111

w() { mkdir -p "$R/$(dirname "$1")" && printf '%s\n' "$2" > "$R/$1"; }
commit() { git -C "$R" add -A && git -C "$R" commit -q -m "$1" && git -C "$R" rev-parse HEAD; }
h() { si hash "$@"; }

rm -rf "$R"
git init -q "$R"
w rootfs/a a1
w rootfs/usr/lib/toweros/lib.sh lib1
w config/packages busybox
w build/image.sh img1
w build.sh b
w tools/run.sh run1
w tests/harness.sh harness
w tests/run.sh runner
w tests/lib.test.sh libtest
w tests/fixtures/xml/a.xml '<x/>'
w docs/design.md d1
w local/paths l1
w README.md readme
C1=$(commit c1)
w docs/design.md d2
w README.md readme2
C2=$(commit docs-only)
w tools/run.sh run2
C3=$(commit tools)
w rootfs/a a2
C4=$(commit rootfs)
chmod +x "$R/rootfs/a"
C5=$(commit mode)
w local/paths l2
C6=$(commit local)
w rootfs/usr/lib/toweros/lib.sh lib2
C7=$(commit lib)
w newtop/x n
C8=$(commit newtop)
git -C "$R" rm -q rootfs/a
C9=$(commit delete)
w tests/fixtures/xml/a.xml '<y/>'
C10=$(commit xmlfixture)
w rootfs/etc/inittab tty1
C11=$(commit inittab)
w rootfs/etc/ssh/sshd_config port22
C12=$(commit sshd)

t keys-image
check 'image key: 64 hex' sh -c "sh '$ROOT/tools/tw' stage-inputs hash image $C1 | grep -Eqx '[0-9a-f]{64}'"
check 'image key is by content, not commit: a docs-only commit keeps it' [ "$(h image "$C1")" = "$(h image "$C2")" ]
check 'a tools/ change keeps the image key' [ "$(h image "$C2")" = "$(h image "$C3")" ]
check 'a local/ change keeps the image key' [ "$(h image "$C5")" = "$(h image "$C6")" ]
check 'a tests/ fixture change keeps the image key' [ "$(h image "$C9")" = "$(h image "$C10")" ]
check 'a rootfs change moves the image key' [ "$(h image "$C3")" != "$(h image "$C4")" ]
check 'a mode change (git exec bit) moves the image key' [ "$(h image "$C4")" != "$(h image "$C5")" ]
check 'a lib.sh change moves the image key' [ "$(h image "$C6")" != "$(h image "$C7")" ]
check 'a new top-level path moves the image key' [ "$(h image "$C7")" != "$(h image "$C8")" ]
check 'a deletion moves the image key' [ "$(h image "$C8")" != "$(h image "$C9")" ]
check 'HEAD is the default rev' [ "$(h image)" = "$(h image "$C12")" ]
check 'a salt moves the key' [ "$(h --salt x image "$C1")" != "$(h image "$C1")" ]
check 'salts are ordered words' [ "$(h --salt 'a b' image "$C1")" != "$(h --salt a --salt b image "$C1")" ]
echo e1 > "$T/extra"
k1=$(h --extra "$T/extra" image "$C1")
echo e2 > "$T/extra"
check 'an extra file content moves the key' [ "$k1" != "$(h --extra "$T/extra" image "$C1")" ]
check 'an unreadable extra → 2' [ "$(rc h --extra "$T/nope" image "$C1")" = 2 ]
check 'an unknown rev → 2' [ "$(rc h image deadbeef)" = 2 ]
check 'unit-harness and unit-run list the same files' [ "$(si list unit-harness "$C1")" = "$(si list unit-run "$C1")" ]
check '...yet their keys differ: the stage name is part of the key' [ "$(h unit-harness "$C1")" != "$(h unit-run "$C1")" ]
# the preimage is fixed (R160: every stored key was keyed with it): with no salt and no extra, "stage-inputs v1
# <stage>", "files", then "<mode> <blob> <path>" of the set's files in git ls-tree order; a salt and an extra come
# between the header and "files"
pre() { # pre STAGE REV: the set's file lines, built from git alone
	si list "$1" "$2" > "$T/pre.paths"
	git -C "$R" ls-tree -r --full-tree "$2" | awk -F '\t' 'NR == FNR { m[$0] = 1; next } $2 in m { split($1, f, " "); print f[1], f[3], $2 }' "$T/pre.paths" -
}
check 'image key = sha256 of the fixed preimage' \
	[ "$(h image "$C12")" = "$({ printf 'stage-inputs v1 image\nfiles\n'; pre image "$C12"; } | sha256sum | cut -d' ' -f1)" ]
check 'unit-lib key = sha256 of the fixed preimage' \
	[ "$(h unit-lib "$C12")" = "$({ printf 'stage-inputs v1 unit-lib\nfiles\n'; pre unit-lib "$C12"; } | sha256sum | cut -d' ' -f1)" ]
echo sums0 > "$T/sums0"
check 'a salted key = the header, "salt <word>", "extra <sha256>", then the files' \
	[ "$(h --salt toweros-20261004.1 --extra "$T/sums0" unit-check-neg "$C12")" = "$({ printf 'stage-inputs v1 unit-check-neg\nsalt toweros-20261004.1\nextra %s\nfiles\n' "$(sha256sum < "$T/sums0" | cut -d' ' -f1)"; pre unit-check-neg "$C12"; } | sha256sum | cut -d' ' -f1)" ]

t keys-no-rig
check 'hash rig → 2 at any rev (no such stage, R175)' [ "$(rc h rig "$C1")" = 2 ]
check 'hash --image is gone' [ "$(rc h --image $K1 image "$C1")" = 2 ]

t keys-unit
check 'unit-lib: a rootfs/a change keeps the key' [ "$(h unit-lib "$C3")" = "$(h unit-lib "$C4")" ]
check 'unit-lib: a docs change keeps the key' [ "$(h unit-lib "$C1")" = "$(h unit-lib "$C2")" ]
check 'unit-lib: a lib.sh change moves the key' [ "$(h unit-lib "$C6")" != "$(h unit-lib "$C7")" ]
# check-neg (R157): the tree's image set, plus the build it tampers with as the runner passes it (--salt id, --extra
# its SHA256SUMS)
echo sums1 > "$T/sums"
kn() { h --salt toweros-20261004.1 --extra "$T/sums" unit-check-neg "$@"; }
check 'unit-check-neg: a docs change keeps the key' [ "$(kn "$C1")" = "$(kn "$C2")" ]
check 'unit-check-neg: a tools/ change keeps the key' [ "$(kn "$C2")" = "$(kn "$C3")" ]
check 'unit-check-neg: a local/ change keeps the key' [ "$(kn "$C5")" = "$(kn "$C6")" ]
check 'unit-check-neg: a rootfs change moves the key' [ "$(kn "$C3")" != "$(kn "$C4")" ]
check 'unit-check-neg: another build id moves the key' \
	[ "$(kn "$C1")" != "$(h --salt toweros-20261004.2 --extra "$T/sums" unit-check-neg "$C1")" ]
k1=$(kn "$C1")
echo sums2 > "$T/sums"
check 'unit-check-neg: another SHA256SUMS moves the key' [ "$k1" != "$(kn "$C1")" ]
check 'unit-check-neg: no SHA256SUMS → 2 (the runner runs it and records nothing)' \
	[ "$(rc h --salt x --extra "$T/nope" unit-check-neg "$C1")" = 2 ]
check 'unit-check-neg keys without them too (no suite is refused a key: rc 3 is gone)' [ "$(rc h unit-check-neg "$C1")" = 0 ]

t list-diff
check 'list image at C1' [ "$(si list image "$C1" | tr '\n' ' ')" = 'build.sh build/image.sh config/packages rootfs/a rootfs/usr/lib/toweros/lib.sh ' ]
check 'list unit-lib at C1' [ "$(si list unit-lib "$C1" | tr '\n' ' ')" = 'rootfs/usr/lib/toweros/lib.sh tests/harness.sh tests/lib.test.sh tests/run.sh ' ]
check 'diff image C3 C4 = rootfs/a' [ "$(si diff image "$C3" "$C4")" = rootfs/a ]
check 'diff image C1 C2 is empty' [ -z "$(si diff image "$C1" "$C2")" ]
check 'diff image C2 C3 is empty (tools/)' [ -z "$(si diff image "$C2" "$C3")" ]
check 'diff image C8 C9 names the deleted file' [ "$(si diff image "$C8" "$C9")" = rootfs/a ]
check 'diff image C10 C11 = inittab' [ "$(si diff image "$C10" "$C11")" = rootfs/etc/inittab ]
check 'diff image C1 C12 spans the range' [ "$(si diff image "$C1" "$C12" | tr '\n' ' ')" = 'newtop/x rootfs/a rootfs/etc/inittab rootfs/etc/ssh/sshd_config rootfs/usr/lib/toweros/lib.sh ' ]
check 'diff unit-lib C1 C2 is empty (docs)' [ -z "$(si diff unit-lib "$C1" "$C2")" ]
check 'diff unit-lib C6 C7 = lib.sh' [ "$(si diff unit-lib "$C6" "$C7")" = rootfs/usr/lib/toweros/lib.sh ]
check 'diff of a stage that is gone → 2' [ "$(rc si diff docs "$C1" "$C2")" = 2 ]

finish
