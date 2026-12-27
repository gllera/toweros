#!/bin/sh
# tools/compare-roots.sh [--strict] OLD_CPIO_ZST NEW_CPIO_ZST ALLOW: an image change's acceptance (R171), and with
# --strict two builds' sameness (R191), tools/towerdev/compare_roots.py (its header holds the usage, the allow grammar
# and the exit codes). It replaced an sh original.
# Needs python3 >= 3.12 (the builder image has it) and root. Exit codes: the tool's (0, 1, 2).
exec sh "$(dirname "$0")/tw" compare-roots "$@"
