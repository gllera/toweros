"""The fork's one hook into tw: towerdev.local, an optional module only a fork has. Upstream never ships it.

local() is that module, or None when it does not exist. Only the ModuleNotFoundError of towerdev.local itself is
taken for "absent": a local.py that fails to import (a missing module of its own, a syntax error) raises, so a broken
fork file is never mistaken for a public checkout. attr(NAME, DEFAULT) is getattr(local(), NAME, DEFAULT).

What local.py may define, each read through attr():
  COMMANDS        {name: module}, tw's own commands beside the public ones (__main__)
  USAGE           text appended to `tw --help`: the fork's commands, one line each, as __main__.USAGE has the public
                  ones (__main__)
  ENVS            extra environment names for the unit-env files, in the order their images are made and their phase
                  starts them; UNIT_ENV_FILES the extra files naming them (suites, testrun)
  env_image       a function: the docker image of an environment of the fork's (suites)
  ENV_BASES       {env: (env, …)} the environments whose images ENV's image is built FROM: made first (testrun)
  CHECK_NEG_ROOTS paths (`~` expanded) whose out/ check-neg's build may come from, after this checkout's (testrun)
  DEFAULT_SITE    the site tw build and tw stage-inputs use without TOWEROS_SITE; default "example" (build, stage_inputs)
  IMAGE_NOT       an ERE added to the paths that are no image input (stage_inputs)
  BUILD_TOOLS     paths added to the tools that shape the image (stage_inputs)
  SUITE_ERE       {suite: ERE} rows added to the unit suites' input sets (stage_inputs)
  AFTER_BLESS     a function (host, bid, root) -> int: tw deploy --reboot and --resume call it once HOST blessed base
                  BID, ROOT the checkout (a Path); its non-0, or an exception, ends the deploy with exit 1 (deploy)"""

import importlib
import types


def local() -> types.ModuleType | None:
    name = (__package__ or "towerdev") + ".local"
    try:
        return importlib.import_module(name)
    except ModuleNotFoundError as e:
        if e.name == name:
            return None
        raise


def attr(name: str, default):
    return getattr(local(), name, default)
