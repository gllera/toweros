#!/bin/sh
# tests/towerdev.test.sh: tools/towerdev, the build-side Python package (standard library only), through its unittest
# cases in tests/py, and its launcher tools/tw: from any directory, and its refusal when python3 is missing or older
# than 3.12. A host suite (tests/unit-envs): the runtime image has no python3.
. "$(dirname "$0")/harness.sh"

require 'a host suite (tests/unit-envs): python3 >= 3.12' python3
PATH=$REALPATH python3 -c 'import sys; sys.exit(sys.version_info < (3, 12))' ||
	{ echo "$SUITE: SKIP: python3 here is older than 3.12 (tools/tw refuses it)"; finish; }
TW=$ROOT/tools/tw

# cases DIR: DIR's unittest cases from the repo's root, as `python3 -m unittest discover -s DIR` runs them, then a
# `<suite>: SKIP:` line for each skipped one, the form run.sh lists and -r fails. They run with the real PATH (the
# harness's sleep stub never blocks) and write no __pycache__ into the tree
cases() {
	(cd "$ROOT" && PATH=$REALPATH PYTHONPATH=tools PYTHONDONTWRITEBYTECODE=1 python3 -c '
import sys, unittest
suite, d = sys.argv[1:]
r = unittest.TextTestRunner().run(unittest.defaultTestLoader.discover(d, top_level_dir=d))
sys.stderr.flush()
for case, why in r.skipped:
    print(f"\n{suite}: SKIP: {case.id()}: {chr(32).join(why.split())}")
sys.exit(not r.wasSuccessful())' "$SUITE" "$1") 2>&1
}

t unittest-skip
mkdir "$T/py"
cat > "$T/py/test_fx.py" << 'EOF'
import unittest


class Fx(unittest.TestCase):
    def test_runs(self):
        pass

    @unittest.skip("needs a\nthing")
    def test_skips(self):
        self.fail("it ran")
EOF
cases "$T/py" > "$T/out"
check "a skipped case is no failure" eq "$?" 0
check "...and the harness's SKIP: line, which run.sh lists and --strict fails" \
	eq "$(grep SKIP "$T/out")" "$SUITE: SKIP: test_fx.Fx.test_skips: needs a thing"

t unittest
cases tests/py > "$T/ut.out"
rc=$?
check "the tests/py cases pass (python3 -m unittest discover -s tests/py)" eq "$rc" 0 || cat "$T/ut.out"
check "...and some ran" grep -Eq '^Ran [1-9][0-9]* tests' "$T/ut.out"
grep "^$SUITE: SKIP: " "$T/ut.out"

t tw-any-cwd
(cd "$T" && PATH=$REALPATH sh "$TW" --help) > "$T/out" 2>&1
check "tw --help from another directory: rc 0" eq "$?" 0
check "...the usage names tw test" grep -q '^  test ' "$T/out"
(cd / && PATH=$REALPATH "$TW" test --help) > "$T/out" 2>&1
check "tools/tw is executable; tw test --help: rc 0" eq "$?" 0
check "...the usage names --changed" grep -q -- '--changed' "$T/out"

# the version check runs in the one interpreter tw starts (towerdev/__main__.py, first): a python 3.11 is faked as the
# real python3 with sys.version_info 3.11.9, running the `-m MODULE ARGS…` tw asks for
t tw-old-python
cat > "$T/py311" << 'EOF'
#!/bin/sh
[ "$1" = -m ] || exit 9
m=$2
shift 2
exec python3 -c 'import runpy, sys; sys.version_info = (3, 11, 9, "final", 0); m = sys.argv.pop(1); runpy.run_module(m, run_name="__main__", alter_sys=True)' "$m" "$@"
EOF
chmod +x "$T/py311"
out=$(PATH=$REALPATH TW_PYTHON=$T/py311 sh "$TW" test 2>&1)
check "python 3.11: rc 2" eq "$?" 2
check "...one line, the version found" eq "$out" 'tw: python3 >= 3.12 is required (found 3.11.9)'

t tw-no-python
out=$(TW_PYTHON=$T/nosuch sh "$TW" test 2>&1)
check "no interpreter: rc 2" eq "$?" 2
check "...one line, none found" eq "$out" 'tw: python3 >= 3.12 is required (found none)'

finish
