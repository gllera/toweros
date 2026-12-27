#!/bin/sh
# tests/harness.test.sh: tests/harness.sh itself, through a fake suite run under sh (a check's own result is not
# observable from inside the suite that uses it).
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh harness
# shellcheck shell=sh disable=SC1090,SC1091,SC2016
. "$(dirname "$0")/harness.sh"

D=$T/suite
mkdir -p "$D"
cp "$ROOT/tests/harness.sh" "$D/harness.sh"
# fake BODY: $D/fake.test.sh sources the copied harness, then BODY; its output is $T/out, its rc $T/rc
fake() {
	printf '#!/bin/sh\n. "$(dirname "$0")/harness.sh"\n%s\n' "$1" > "$D/fake.test.sh"
	(cd "$D" && PATH=$REALPATH sh ./fake.test.sh) > "$T/out" 2>&1
	echo $? > "$T/rc"
}

t "check: a failing command makes check itself fail (rc 1), so a trailing || runs"
fake 't x
check "nope" false || echo "after-fail rc=$?"
{ check "yes" true; } && echo "after-pass"
finish'
check "the failure is reported" grep -q '^FAIL \[x\] nope$' "$T/out"
check "check returned 1 on the failure" grep -qx 'after-fail rc=1' "$T/out"
check "check returned 0 on the pass" grep -qx 'after-pass' "$T/out"
check "tally 1 passed, 1 failed" grep -qx 'fake: 1 passed, 1 failed' "$T/out"
check "the suite exits 1" [ "$(cat "$T/rc")" = 1 ]

t "check: a trailing && after a failing check does not run (the second command is not silently skipped as a pass)"
fake 't x
{ check "first" false; } && check "second" true
finish'
check "only the first check counted, as a failure" grep -qx 'fake: 0 passed, 1 failed' "$T/out"

# ---------------------------------------------------------------- the shared helpers (2026-10-14: 14 suites carried eq, 3 gone)
t "eq: equal passes silently; unequal prints want/got and fails"
fake 't x
check "same" eq a a
check "differ" eq got want
finish'
check "eq equal → pass" grep -qx 'fake: 1 passed, 1 failed' "$T/out"
check "eq unequal prints want and got" sh -c 'grep -qx "    want \[want\]" "$1" && grep -qx "    got  \[got\]" "$1"' x "$T/out"

t "gone/alive: a process that ends is gone within 2 s; a sleeping one is alive"
fake 't x
"$SLEEP_BIN" 60 & P=$!
check "alive while sleeping" alive "$P"
kill -KILL "$P"
check "gone after the kill" gone "$P"
wait "$P" 2> /dev/null
check "SLEEP_BIN is the real sleep, not the stub" [ "$SLEEP_BIN" != "$T/bin/sleep" ]
finish'
check "all three pass" grep -qx 'fake: 3 passed, 0 failed' "$T/out"

t "git_sandbox: git reads no operator config and commits as t"
fake 't x
git_sandbox
check "HOME under T" [ "$HOME" = "$T/home" ]
check "home exists" [ -d "$HOME" ]
check "no system config" [ "$GIT_CONFIG_NOSYSTEM" = 1 ]
check "author t" [ "$GIT_AUTHOR_EMAIL" = t@t ]
check "no inherited repository variable" [ -z "${GIT_DIR}${GIT_INDEX_FILE}${GIT_WORK_TREE}${GIT_OBJECT_DIRECTORY}${GIT_COMMON_DIR}" ]
finish'
check "all pass" grep -qx 'fake: 5 passed, 0 failed' "$T/out"

t "git_sandbox: a repository's own variables (a hook's GIT_DIR, say) are not inherited"
GIT_DIR=/nonexistent GIT_INDEX_FILE=/nonexistent GIT_WORK_TREE=/nonexistent GIT_OBJECT_DIRECTORY=/nonexistent
GIT_COMMON_DIR=/nonexistent GIT_ALTERNATE_OBJECT_DIRECTORIES=/nonexistent
export GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_ALTERNATE_OBJECT_DIRECTORIES
fake 't x
git_sandbox
check "GIT_DIR gone" [ -z "${GIT_DIR+x}" ]
check "GIT_INDEX_FILE gone" [ -z "${GIT_INDEX_FILE+x}" ]
check "GIT_WORK_TREE gone" [ -z "${GIT_WORK_TREE+x}" ]
check "GIT_OBJECT_DIRECTORY gone" [ -z "${GIT_OBJECT_DIRECTORY+x}" ]
check "GIT_ALTERNATE_OBJECT_DIRECTORIES gone" [ -z "${GIT_ALTERNATE_OBJECT_DIRECTORIES+x}" ]
check "GIT_COMMON_DIR gone" [ -z "${GIT_COMMON_DIR+x}" ]
finish'
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_ALTERNATE_OBJECT_DIRECTORIES
check "all six unset" grep -qx 'fake: 6 passed, 0 failed' "$T/out"

t "finish: a suite that exits before it is not a pass (exit 0 before finish fails, with a line saying so)"
fake 't x
check "before" true
exit 0'
check "named" grep -qx 'fake: exited before finish' "$T/out"
check "exit 1" [ "$(cat "$T/rc")" = 1 ]
fake 't x
check "before" true
finish'
check "a finished suite prints no such line" not grep -q 'exited before finish' "$T/out"
check "...and exits 0" [ "$(cat "$T/rc")" = 0 ]
fake 't x
check "before" true
exit 3'
check "a nonzero exit before finish is kept" [ "$(cat "$T/rc")" = 3 ]
check "...and named too" grep -qx 'fake: exited before finish' "$T/out"
fake 't x
exit 130'
check "a signal's 130 is kept and not reported as a bypassed finish" [ "$(cat "$T/rc")" = 130 ]
check "...no such line" not grep -q 'exited before finish' "$T/out"
fake 't x
require "r" frobnicate-no-such-command
exit 0'
check "a SKIP finished the suite: no such line" not grep -q 'exited before finish' "$T/out"
check "...exit 0" [ "$(cat "$T/rc")" = 0 ]
fake 't x
HARNESS_AT_EXIT="echo fake: cleaned up"
check "before" true
exit 0'
check "HARNESS_AT_EXIT runs at the exit" grep -qx 'fake: cleaned up' "$T/out"
check "...and the check that finish ran stays" grep -qx 'fake: exited before finish' "$T/out"
check "...exit 1" [ "$(cat "$T/rc")" = 1 ]

t "require: a missing command skips the rest of the suite with a SKIP line, exit 0"
fake 't x
check "before" true
require "run it in the moon image" sh frobnicate-no-such-command
check "never reached" false
finish'
check "SKIP line names the suite, the command and the hint" grep -qx 'fake: SKIP: no frobnicate-no-such-command here (run it in the moon image)' "$T/out"
check "the tally stops at 1 passed" grep -qx 'fake: 1 passed, 0 failed' "$T/out"
check "exit 0" [ "$(cat "$T/rc")" = 0 ]

t "TOWEROS_SITE: a suite, and what it runs, does not inherit it (build.sh keeps its default, R171)"
TOWEROS_SITE=mine
export TOWEROS_SITE
fake 't x
echo "suite=${TOWEROS_SITE-unset} child=$(sh -c '\''echo "${TOWEROS_SITE-unset}"'\'')"
check "after" true
finish'
check "the suite and its children see no TOWEROS_SITE" grep -qx 'suite=unset child=unset' "$T/out"
check "exit 0" [ "$(cat "$T/rc")" = 0 ]
unset TOWEROS_SITE

t "require_root: a non-root uid skips the rest of the suite; uid 0 runs on"
for u in 1000 0; do
	HARNESS_UID=$u
	export HARNESS_UID
	fake 't x
check "before" true
require_root "run it as root"
check "after" true
finish'
	if [ "$u" = 0 ]; then
		check "uid 0: runs on" grep -qx 'fake: 2 passed, 0 failed' "$T/out"
	else
		check "uid $u: SKIP line" grep -qx 'fake: SKIP: not root here (run it as root)' "$T/out"
		check "uid $u: the tally stops at 1 passed" grep -qx 'fake: 1 passed, 0 failed' "$T/out"
	fi
	check "uid $u: exit 0" [ "$(cat "$T/rc")" = 0 ]
done
unset HARNESS_UID

t "fx_busybox_root: a chroot-able root where sh runs (skipped unless root with a busybox)"
if [ "$(id -u)" = 0 ] && command -v busybox > /dev/null 2>&1 && command -v chroot > /dev/null 2>&1; then
	fake 't x
fx_busybox_root "$T/bb" || echo "fx rc=$?"
check "sh is there" [ -x "$T/bb/bin/sh" ]
check "the chroot runs a shell" eq "$(chroot "$T/bb" /bin/sh -c "echo in")" in
check "applets are installed (cat, env)" test -e "$T/bb/bin/cat" -a -e "$T/bb/usr/bin/env"
finish'
	check "no fx failure" not grep -q '^fx rc=' "$T/out"
	check "three pass" grep -qx 'fake: 3 passed, 0 failed' "$T/out"
else
	echo "harness: fx_busybox_root case skipped (not root, or no busybox/chroot here)"
fi

finish
