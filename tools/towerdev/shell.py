"""Calling the ash libraries from Python: the runtime's rules (lib.sh, sysconf.awk's callers, the layer helpers) stay
in sh, and Python runs them instead of copying them."""

import subprocess

# $1 the library, $2 the function, the rest its arguments: each reaches the function as one word, never re-parsed
_CALL = '. "$1"; shift; f=$1; shift; "$f" "$@"'


def run_ash(lib: str, fn: str, *args: str, env: dict | None = None, cwd: str | None = None,
            stdout: int | None = subprocess.PIPE,
            stderr: int | None = subprocess.PIPE) -> subprocess.CompletedProcess[str]:
    """Source LIB in `sh` and call its function FN with ARGS, each passed verbatim as one argument.

    stdout and stderr are captured as text by default; stdout=None or stderr=None lets the function write to this
    process's own (its lines then come out as it writes them, in order, and the result's field is None). stdin is
    /dev/null. env, as in subprocess, is the child's whole environment (None: this process's); cwd its directory.
    Never raises on a non-zero exit: the caller reads .returncode."""
    return subprocess.run(["sh", "-c", _CALL, "sh", lib, fn, *args], stdin=subprocess.DEVNULL, stdout=stdout,
                          stderr=stderr, text=True, env=env, cwd=cwd, check=False)
