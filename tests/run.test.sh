#!/bin/sh
# tests/run.test.sh: tests/run.sh itself (serial vs -j), against fake suites in a copy of the tests dir.
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh run
# shellcheck shell=sh disable=SC1090,SC1091,SC2016
. "$(dirname "$0")/harness.sh"

RUNSH=$ROOT/tests/run.sh
D=$T/tests
mkdir -p "$D"
cp "$RUNSH" "$D/run.sh"
rm -f "$D"/*.test.sh

fake() { # fake NAME 'BODY'
	printf '#!/bin/sh\n%s\n' "$2" > "$D/$1.test.sh"
}
# each fake suite writes a file at a fixed name in its own mktemp dir (and TMPDIR): a collision would show as a
# wrong content read back
iso='d=$(mktemp -d); echo "$0" > "$d/mine"; sleep_real() { PATH=$REALPATH sleep "$1"; }; sleep_real 0.3; [ "$(cat "$d/mine")" = "$0" ] && [ "${TMPDIR:-x}" != "$(dirname "$d")x" ] || exit 9; rm -rf "$d"'
fake apass 'echo "apass: 3 passed, 0 failed"'
fake bfail 'echo "FAIL [x] nope"; echo "bfail: 1 passed, 1 failed"; exit 1'
fake cslow 'PATH=$REALPATH sleep 1.5; echo "cslow: slow done"'
fake s1 'PATH=$REALPATH sleep 3; echo s1'
fake s2 'PATH=$REALPATH sleep 3; echo s2'
fake s3 'PATH=$REALPATH sleep 3; echo s3'
fake s4 'PATH=$REALPATH sleep 3; echo s4'
fake dskip 'echo "dskip: SKIP: no docker here (run it where docker is)"; exit 0'
# the word in a check's text is not the protocol: only a `<suite>: SKIP: …` line (harness.sh's require) skips
fake kword 'echo "ok [skip] the skipped step is skipped"; echo "kword: 1 passed, 0 failed"'
fake eiso1 "$iso; echo eiso1 ok"
fake fiso2 "$iso; echo fiso2 ok"
fake gfail2 'echo "gfail2 out"; echo "gfail2 err" >&2; exit 3'
fake hpass 'echo "hpass: 1 passed, 0 failed"'
# a suite that sends itself INT and must see its own trap run (a suite that checks a script's INT trap does this):
# ash and dash start an asynchronous command with SIGINT ignored, and a signal ignored on entry cannot be trapped
fake iint 'trap "echo iint: INT trapped; exit 0" INT; kill -INT $$; PATH=$REALPATH sleep 0.2; echo "iint: INT ignored"; exit 1'
# a suite whose serial run is cut before its status is written: it kills the pipeline's left half, its parent, which
# would have written it
fake jcut 'echo "jcut: 1 passed, 0 failed"; kill -KILL $PPID; PATH=$REALPATH sleep 1; exit 0'

RR() { PATH=$REALPATH sh "$D/run.sh" "$@"; }
now() { PATH=$REALPATH date +%s; }

t "serial: summary and exit status"
RR -j 1 apass bfail dskip > "$T/s.out" 2>&1; echo $? > "$T/s.rc"
check "exit 1" [ "$(cat "$T/s.rc")" = 1 ]
check "FAILED line lists only bfail" grep -qx 'FAILED: bfail' "$T/s.out"
check "no all passed" not grep -q '^all passed' "$T/s.out"

t "serial: a suite that leaves no status fails, never with the previous suite's"
RR -j 1 apass jcut > "$T/s.out" 2>&1; echo $? > "$T/s.rc"
check "exit 1" [ "$(cat "$T/s.rc")" = 1 ]
check "FAILED line lists jcut" grep -qx 'FAILED: jcut' "$T/s.out"
check "...saying it left no status" grep -qx 'run.sh: suite jcut left no status' "$T/s.out"

t "all-pass summary, serial == parallel"
RR -j 1 apass dskip hpass eiso1 fiso2 kword > "$T/s.out" 2>&1; echo $? > "$T/s.rc"
RR -j 4 apass dskip hpass eiso1 fiso2 kword > "$T/p.out" 2>&1; echo $? > "$T/p.rc"
check "serial exit 0" [ "$(cat "$T/s.rc")" = 0 ]
check "parallel exit 0" [ "$(cat "$T/p.rc")" = 0 ]
check "outputs identical" cmp -s "$T/s.out" "$T/p.out"
check "all passed: line" grep -qx 'all passed: apass dskip hpass eiso1 fiso2 kword' "$T/p.out"
check "the skipped suite is named (its SKIP: line), serial" grep -qx 'skipped (a SKIP: line): dskip' "$T/s.out"
check "...and -j" grep -qx 'skipped (a SKIP: line): dskip' "$T/p.out"

t "-r: a skipped suite fails"
RR -r -j 1 apass dskip hpass > "$T/r.out" 2>&1; echo $? > "$T/r.rc"
RR -j 4 -r apass dskip hpass > "$T/rp.out" 2>&1; echo $? > "$T/rp.rc"
check "exit 1, serial" [ "$(cat "$T/r.rc")" = 1 ]
check "exit 1, -j" [ "$(cat "$T/rp.rc")" = 1 ]
check "FAILED names it, serial" grep -qx 'FAILED: dskip' "$T/r.out"
check "FAILED names it, -j" grep -qx 'FAILED: dskip' "$T/rp.out"
check "no all passed" not grep -q '^all passed' "$T/r.out"
check "without a skip, -r passes" sh -c 'PATH=$REALPATH sh "$1/run.sh" -r -j 1 apass hpass | grep -qx "all passed: apass hpass"' x "$D"
check "the word skip in a check's text is no skip: -r passes" sh -c 'PATH=$REALPATH sh "$1/run.sh" -r -j 1 kword | grep -qx "all passed: kword"' x "$D"

t "failures and missing suite: serial == parallel"
RR -j 1 apass bfail nosuch gfail2 hpass > "$T/s.out" 2>&1; echo $? > "$T/s.rc"
RR -j 5 apass bfail nosuch gfail2 hpass > "$T/p.out" 2>&1; echo $? > "$T/p.rc"
check "both exit 1" [ "$(cat "$T/s.rc")$(cat "$T/p.rc")" = 11 ]
check "outputs identical (suite order kept)" cmp -s "$T/s.out" "$T/p.out"
check "FAILED line" grep -qx 'FAILED: bfail nosuch gfail2' "$T/p.out"
check "missing suite reported" grep -q 'no such suite' "$T/p.out"
check "stderr of a suite is kept in its block" grep -qx 'gfail2 err' "$T/p.out"

t "output blocks are whole and in the named order"
RR -j 8 hpass cslow apass > "$T/p.out" 2>&1
check "order" [ "$(grep '^==' "$T/p.out" | tr '\n' ' ')" = '== hpass == cslow == apass ' ]
check "block contiguity" [ "$(sed -n '2p;4p;6p' "$T/p.out" | cut -d: -f1 | tr '\n' ' ')" = 'hpass cslow apass ' ]

t "parallel is really parallel (and -j 1 is not)"
a=$(now); RR -j 1 s1 s2 s3 s4 > /dev/null 2>&1; b=$(now); serial=$((b - a))
a=$(now); RR -j 4 s1 s2 s3 s4 > /dev/null 2>&1; b=$(now); par=$((b - a))
# four 3 s suites: serial takes at least 12 s whatever the load; parallel, at most 6 s unless the box is starved
check "-j 1 runs them one after another ($serial s, at least 12)" [ "$serial" -ge 12 ]
check "-j 4 runs them together ($par s, under 6)" [ "$par" -lt 6 ]

t "-jN spelling, default, bad values"
RR -j2 apass hpass > "$T/o" 2>&1; check "-j2 works" grep -qx 'all passed: apass hpass' "$T/o"
RR apass hpass > "$T/o" 2>&1; check "default works" grep -qx 'all passed: apass hpass' "$T/o"
RR -j 0 apass > /dev/null 2>&1; check "-j 0 rejected" [ $? = 2 ]
RR -j x apass > /dev/null 2>&1; check "-j x rejected" [ $? = 2 ]
RR -j > /dev/null 2>&1; check "-j alone rejected" [ $? = 2 ]
RR -j 3 > "$T/o" 2>&1; check "no named suites: runs every one found" grep -Eq "^(all passed|FAILED):? " "$T/o"

t "a suite under -j can trap INT (it is not an asynchronous job of run.sh)"
RR -j 1 iint apass > "$T/i1.out" 2>&1; echo $? > "$T/i1.rc"
RR -j 2 iint apass > "$T/i2.out" 2>&1; echo $? > "$T/i2.rc"
check "serial: trapped" grep -qx 'iint: INT trapped' "$T/i1.out"
check "serial: exit 0" [ "$(cat "$T/i1.rc")" = 0 ]
check "-j 2: trapped" grep -qx 'iint: INT trapped' "$T/i2.out"
check "-j 2: exit 0" [ "$(cat "$T/i2.rc")" = 0 ]
check "-j 2: outputs identical to serial" cmp -s "$T/i1.out" "$T/i2.out"

# a suite that announces itself and then waits; the run is signalled while it waits
fake zhang 'echo $$ > "$HANG_DIR/pid"; PATH=$REALPATH sleep 30'
# sigrun J SIG: run.sh -j J zhang zhang in the foreground of its own process group (as a terminal's job: SIGINT is
# not ignored, as it is for a run started with &), SIG sent to the whole group once the suite is up (testrun.py's
# kill() does the same); sets sigrc; the TMPDIR it used is $T/sigtmp
sigrun() {
	rm -rf "$T/sigtmp" "$T/hang"
	mkdir -p "$T/sigtmp" "$T/hang"
	(
		wait_for "$T/hang/pid" 10 && wait_for "$T/hang/pg" 10 && "$SLEEP_BIN" 0.3
		PATH=$REALPATH kill "-$2" "-$(cat "$T/hang/pg")"
	) &
	HANG_DIR=$T/hang TMPDIR=$T/sigtmp PATH=$REALPATH setsid sh -c 'echo $$ > "$HANG_DIR/pg"; exec sh "$@"' x \
		"$D/run.sh" -j "$1" zhang zhang > "$T/sig.out" 2>&1
	sigrc=$?
	wait
	# the printer's last poll (0.2 s apart): up to 2 s for the run's last process to be gone
	_n=0
	while leftover > /dev/null && [ "$_n" -lt 20 ]; do
		"$SLEEP_BIN" 0.1
		_n=$((_n + 1))
	done
}
export HANG_DIR
# a process of the run left behind (its args name $D/run.sh)
leftover() { PATH=$REALPATH ps -eo args | grep -F "$D/run.sh" | grep -v grep; }

t "INT to a serial run's group leaves no temp dir"
sigrun 1 INT
check "run.sh ended on INT (130)" [ "$sigrc" = 130 ]
check "nothing left in TMPDIR" [ -z "$(ls "$T/sigtmp")" ]
check "no process of the run survives" not leftover

t "INT to a -j 2 run's group leaves no temp dir and no printer behind"
sigrun 2 INT
check "run.sh ended on INT (130)" [ "$sigrc" = 130 ]
check "nothing left in TMPDIR" [ -z "$(ls "$T/sigtmp")" ]
check "no process of the run survives" not leftover

t "TERM to a -j 2 run's group: 143, nothing left"
sigrun 2 TERM
check "run.sh ended on TERM (143)" [ "$sigrc" = 143 ]
check "nothing left in TMPDIR" [ -z "$(ls "$T/sigtmp")" ]
check "no process of the run survives" not leftover

t "no temp dirs left behind"
mkdir -p "$T/tmpd"
TMPDIR=$T/tmpd RR -j 4 apass bfail hpass > /dev/null 2>&1
check "run dir removed" [ -z "$(ls "$T/tmpd")" ]

finish
