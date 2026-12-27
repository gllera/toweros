"""towerdev: towerOS's build-host-side build and test tooling, run by tools/tw (python3 >= 3.12, the standard library
only).

What runs on the host stays BusyBox ash; Python calls the ash libraries through shell.run_ash and never copies one of
their rules. Modules: shell (run_ash), suites (the unit suites, their environments and images, from tests/unit-envs),
testrun (tw test), stage_inputs (tw stage-inputs: each stage's input set and its key), compare_roots (tw
compare-roots), build (tw build: build.sh), fetch (tw fetch, in the builder), boottest (tw boot-test) and extension (a
fork's optional local.py, its one hook). build, fetch, shell and extension, with this file, __main__ and tools/tw, shape
the image: they are image inputs.
"""
