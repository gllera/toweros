#!/bin/sh
# build.sh [--site NAME] [--inputs-from <id> | --fetch] [--local]: the host driver of the towerOS image build (design
# §2), now tools/towerdev/build.py through tools/tw (its header holds the steps); it replaced an sh original. Needs
# python3 >= 3.12 on the build host, the standard library only. The build is local only (R175): --local is accepted
# and changes nothing; the tag is made in this clone and pushed nowhere.
# Exit: 0 built; 2 the usage, or (tools/tw, one line, nothing run) no python3 >= 3.12; 128+N stopped by signal N
# (INT 130, TERM 143, HUP 129); 1 anything else, a refusal before the id included (the preflight, a builder that is not
# build/builder.lock's: nothing tagged, fetched or logged). Everything printed goes to out/<id>/build.log too.
# Environment: SOURCE_DATE_EPOCH (now), TOWEROS_DRY_RUN (stop after the snapshot), TOWEROS_ARCH (uname -m),
# TOWEROS_SITE (the site without --site, over a fork's DEFAULT_SITE; unset: DEFAULT_SITE, else example),
# TOWEROS_BUILDER_DRIFT (refuse: a builder one of whose packages that write the image is not build/builder.lock's is
# refused; warn builds on it, the drift in the manifest's # builder line; design §2.3). A drift of the others warns.
exec sh "$(dirname "$0")/tools/tw" build "$@"
