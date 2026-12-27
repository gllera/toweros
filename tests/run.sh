#!/bin/sh
# tests/run.sh [-j N] [-r] [SUITE...]: runs tests/<suite>.test.sh for each named suite (all suites when none is
# named), each under `sh` (busybox ash in the runtime image), and exits non-zero if any suite fails or is missing.
# (`run.sh --worker …` is -j's own worker, not a command.)
# A suite outside its environment prints a `<suite>: SKIP: why` line (harness.sh's require) and passes; such suites
# are named on a `skipped (a SKIP: line):` line, and -r (require) makes them failures, for a run that must cover
# everything it names. The word elsewhere in a suite's output (a check's text) is not a skip.
#   docker run --rm -v "$PWD":/w:ro alpine:3.24.2@sha256:294b683c… sh /w/tests/run.sh lib early
# -j N: run up to N suites at once (default: the number of CPUs; -j 1 is the plain serial run, output streamed).
# With N > 1 each suite gets its own TMPDIR and its output (stdout+stderr) is buffered and printed whole, in the
# order the suites were named, as soon as it and every suite before it are done (xargs -P runs the suites; see
# there). The "FAILED: ..." / "all passed: ..." summary and the exit status are the same either way. Suites must not
# share fixed paths (harness.sh gives each its own mktemp tree).
here=$(cd "$(dirname "$0")" && pwd) || exit 1
if [ "$1" = --worker ]; then # --worker W I NAME: -j's worker, one suite: its output to W/out.I, then its rc to W/rc.I
	W=$2 i=$3 s=$4
	mkdir "$W/tmp.$i" || exit 1
	export TMPDIR=$W/tmp.$i
	{
		echo "== $s"
		f=$here/$s.test.sh
		if [ ! -f "$f" ]; then
			echo "run.sh: no such suite: $f" >&2
			rc=1
		else
			sh "$f"
			rc=$?
		fi
	} > "$W/out.$i" 2>&1
	echo $rc > "$W/rc.tmp.$i"
	mv "$W/rc.tmp.$i" "$W/rc.$i"
	exit 0
fi
jobs= require=0
while [ $# -gt 0 ]; do
	case $1 in
	-j) [ $# -ge 2 ] || { echo "run.sh: -j needs a number" >&2; exit 2; }; jobs=$2; shift 2 ;;
	-j[0-9]*) jobs=${1#-j}; shift ;;
	-r) require=1; shift ;;
	--) shift; break ;;
	-*) echo "run.sh: unknown option: $1" >&2; exit 2 ;;
	*) break ;;
	esac
done
if [ -z "$jobs" ]; then
	jobs=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)
fi
case $jobs in "" | *[!0-9]* | 0) echo "run.sh: -j wants a positive number, got '$jobs'" >&2; exit 2 ;; esac
if [ $# -eq 0 ]; then
	for f in "$here"/*.test.sh; do
		[ -f "$f" ] || continue
		b=${f##*/}
		set -- "$@" "${b%.test.sh}"
	done
fi
[ $# -gt 0 ] || { echo "run.sh: no suites found in $here" >&2; exit 1; }
[ "$jobs" -le $# ] || jobs=$#

# skipped: the output has a `<suite>: SKIP: …` line (a suite outside its environment, or part of one)
is_skip() { grep -qE '^[^ :]+: SKIP: ' "$1"; }
failed= skipped=
if [ "$jobs" -le 1 ]; then
	S=$(mktemp "${TMPDIR:-/tmp}/toweros-run.XXXXXX") || exit 1
	trap 'rm -f "$S" "$S.rc"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	for s in "$@"; do
		f=$here/$s.test.sh
		echo "== $s"
		if [ ! -f "$f" ]; then
			echo "run.sh: no such suite: $f" >&2
			failed="$failed $s"
			continue
		fi
		# streamed, and kept for the SKIP scan; the suite's rc comes through a file (no pipefail in sh), removed first:
		# a left half killed before it writes one leaves none, a failure, never the previous suite's 0
		rm -f "$S.rc"
		{ sh "$f" 2>&1; echo $? > "$S.rc"; } | tee "$S"
		[ -f "$S.rc" ] || { echo "run.sh: suite $s left no status"; echo 1 > "$S.rc"; }
		[ "$(cat "$S.rc")" = 0 ] || failed="$failed $s"
		is_skip "$S" && skipped="$skipped $s"
	done
	rm -f "$S.rc"
else
	W=$(mktemp -d "${TMPDIR:-/tmp}/toweros-run.XXXXXX") || exit 1
	P=
	trap '[ -z "$P" ] || kill "$P" 2>/dev/null; rm -rf "$W"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	n=$#
	i=0
	for s in "$@"; do
		i=$((i + 1))
		echo "$i $s"
	done > "$W/list"
	# the printer: $W/rc.K appears (atomically, via mv) when suite K is done; its block $W/out.K is printed once every
	# block before it has been
	(
		shown=0
		while [ "$shown" -lt "$n" ]; do
			[ -d "$W" ] || exit 0 # run.sh is gone (its trap removed $W): nothing left to print
			k=$((shown + 1))
			if [ -f "$W/rc.$k" ]; then
				cat "$W/out.$k"
				shown=$k
				continue
			fi
			sleep 0.2
		done
	) &
	P=$!
	# the suites: xargs runs each as a foreground descendant of run.sh, never as an asynchronous job of it. ash and
	# dash start an asynchronous command with SIGINT ignored, and a signal ignored on entry cannot be trapped, so a
	# suite run with `&` could not exercise its script's INT trap (a suite's did, and failed only under -j).
	# The price: a TERM aimed at run.sh alone is acted on once xargs returns (a shell runs a trap after its foreground
	# command); Ctrl-C and a process-group kill reach xargs and the workers directly, as they did the jobs.
	xargs -P "$jobs" -n 2 sh "$here/run.sh" --worker "$W" < "$W/list"
	k=0
	while [ "$k" -lt "$n" ]; do
		k=$((k + 1))
		[ -f "$W/rc.$k" ] && continue
		# a worker that died before writing its status (nothing in this script does; a kill from outside would)
		echo "run.sh: suite $k left no status" >> "$W/out.$k"
		echo 1 > "$W/rc.$k"
	done
	wait
	k=0
	while [ "$k" -lt "$n" ]; do
		k=$((k + 1))
		eval "s=\${$k}"
		[ "$(cat "$W/rc.$k")" = 0 ] || failed="$failed $s"
		is_skip "$W/out.$k" && skipped="$skipped $s"
	done
fi
[ -n "$skipped" ] && echo "skipped (a SKIP: line):$skipped"
if [ "$require" = 1 ]; then
	for s in $skipped; do
		case " $failed " in *" $s "*) ;; *) failed="$failed $s" ;; esac
	done
fi
if [ -n "$failed" ]; then
	echo "FAILED:$failed"
	exit 1
fi
echo "all passed: $*"
