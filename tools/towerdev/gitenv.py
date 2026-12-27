"""The git variables that point a git command at a repository, and the environment without them.

A hook (pre-push, say) runs with GIT_DIR, GIT_INDEX_FILE and the like set for its own repository: a tw command run
from one must not hand them to the git it runs for another, nor to a test suite's own git sandbox."""

import os
from collections.abc import Mapping

GIT_REPO_VARS = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                 "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX")


def clean(env: Mapping[str, str] | None = None) -> dict[str, str]:
    """A copy of ENV (the process's environment when None) without GIT_REPO_VARS."""
    return {k: v for k, v in (os.environ if env is None else env).items() if k not in GIT_REPO_VARS}
