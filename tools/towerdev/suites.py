"""The unit suites (tests/<suite>.test.sh), the environment each runs in and that environment's image.

The environments are tests/unit-envs's, then each file of a fork's UNIT_ENV_FILES (its local.py hook), which a
fork's own tools may read too: one line per environment, `host|bt SUITE…` and a fork's own (blank lines and `#` lines
aside); a suite on no line runs in rt."""

from pathlib import Path

from towerdev import extension
from towerdev.build import builder_image

ENVS = ("host", "bt") + tuple(extension.attr("ENVS", ()))  # the lines of the env files
UNIT_ENV_FILES = ("tests/unit-envs",) + tuple(extension.attr("UNIT_ENV_FILES", ()))
DEFAULT_ENV = "rt"
CONTAINER_ENVS = ("rt", "bt") + tuple(extension.attr("ENVS", ()))  # the fork's container environments follow


def load_envs(repo: Path) -> dict[str, str]:
    """suite → env from REPO's tests/unit-envs and the fork's files. ValueError (naming the file) on an unknown
    environment or a suite listed twice; OSError when a file cannot be read."""
    envs: dict[str, str] = {}
    where: dict[str, str] = {}
    for rel in UNIT_ENV_FILES:
        for n, line in enumerate((Path(repo) / rel).read_text().splitlines(), 1):
            words = line.split()
            if not words or words[0].startswith("#"):
                continue
            env, names = words[0], words[1:]
            if env not in ENVS:
                raise ValueError(f"{rel}:{n}: unknown environment {env!r} (want one of {' '.join(ENVS)})")
            for s in names:
                if s in envs:
                    other = f" ({where[s]})" if where[s] != rel else ""
                    raise ValueError(f"{rel}:{n}: {s} is already in {envs[s]}{other}")
                envs[s], where[s] = env, rel
    return envs


def env_of(envs: dict[str, str], suite: str) -> str:
    """The environment of SUITE: its line of the env files, else rt."""
    return envs.get(suite, DEFAULT_ENV)


def all_suites(repo: Path) -> list[str]:
    """Every tests/<suite>.test.sh of REPO, sorted."""
    return sorted(p.name[:-len(".test.sh")] for p in (Path(repo) / "tests").glob("*.test.sh") if p.is_file())


def env_image(repo: Path, env: str) -> tuple[str, list[str]]:
    """(tag, the `docker build -t TAG` arguments, run in REPO) of ENV's image, tagged so that any caller names the same
    image: rt is build/Dockerfile's first FROM, pulled when missing (no arguments); bt is toweros-builder at the
    sha256[:12] of its Dockerfile, so a changed Dockerfile is a missing image; any other environment is a fork's (its
    local.py's env_image). OSError: a Dockerfile is missing; ValueError: no FROM, or ENV is no container environment."""
    repo = Path(repo)
    if env == "rt":
        for line in (repo / "build/Dockerfile").read_text().splitlines():
            if line.startswith("FROM "):
                return line[len("FROM "):].strip(), []
        raise ValueError(f"{repo / 'build/Dockerfile'}: no FROM line")
    if env == "bt":
        return builder_image(repo / "build/Dockerfile"), ["build/"]
    other = extension.attr("env_image", None)
    if other is not None:
        return other(repo, env)
    raise ValueError(f"no image for environment {env!r}")
