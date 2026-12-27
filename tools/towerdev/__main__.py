"""python3 -m towerdev COMMAND [ARGS…], as tools/tw runs it: the command dispatcher. Exit 2 (usage) for no command or
an unknown one; otherwise the command's own exit code.

It runs in the one interpreter tools/tw starts, whatever its version: the version check comes first and refuses
older than 3.12 with tw's one line (rc 2), so this file holds no syntax a 3.x before 3.12 cannot parse (no f-string,
no annotation), and each command's module is imported only when that command runs."""

import sys

if sys.version_info < (3, 12):
    sys.stderr.write("tw: python3 >= 3.12 is required (found %d.%d.%d)\n" % tuple(sys.version_info[:3]))
    sys.exit(2)

import importlib  # noqa: E402 (after the version check)

from towerdev import extension  # noqa: E402

USAGE = """usage: tw COMMAND [ARGS…]
  test [--changed] [--strict [--allow-skip S,…]] [-j N] [SUITE…]   every unit suite, each in its environment (tw test --help)
  stage-inputs COMMAND …                        each stage's input set and its key (--help)
  compare-roots [--strict] OLD NEW ALLOW        two rootfs.cpio.zst under an allow file (root; --strict: entry by entry)
  build [--site NAME] [--inputs-from ID | --fetch] [--local]   the image build (build.sh runs it)
  fetch [--upstream-only] ID                    the build's fetch stage, in the builder container
  deploy HOST ID [--reboot | --resume]          copy and install a build (tower-update); --reboot: then reboot, wait for bless
  boot-test [--keep | --check] [REV]            the template boots, inits, updates and blesses (QEMU, KVM, Docker)
"""
USAGE += extension.attr("USAGE", "")  # a fork's own commands, one line each (towerdev.local)
COMMANDS = {"test": "testrun", "stage-inputs": "stage_inputs",  # command → its module, imported when it runs
            "compare-roots": "compare_roots", "build": "build", "fetch": "fetch", "boot-test": "boottest",
            "deploy": "deploy"}
COMMANDS.update(extension.attr("COMMANDS", {}))  # a fork's own (towerdev.local)


def main(argv):
    if argv and argv[0] in ("-h", "--help", "help"):
        sys.stdout.write(USAGE)
        return 0
    if not argv or argv[0] not in COMMANDS:
        sys.stderr.write(("tw: unknown command: %s\n" % argv[0] if argv else "") + USAGE)
        return 2
    return importlib.import_module("towerdev." + COMMANDS[argv[0]]).main(argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
