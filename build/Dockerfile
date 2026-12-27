FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6
# The tools, each package at the version build/builder.lock holds (design §2.3). The lock's sha256 is here, so that a
# new lock is a new Dockerfile, so a new toweros-builder tag. Alpine serves only the newest version of a package: when
# a locked one is gone, the tools come at their newest instead, and the build refuses that builder when a package that
# writes the image differs, naming each package that does (lock_check, in common.sh; TOWEROS_BUILDER_DRIFT=warn builds
# anyway). TOWEROS_LOCK=/dev/null installs the tools at their newest: bump-lock.sh's new lock.
ARG TOWEROS_LOCK=/etc/toweros-builder.lock
COPY builder.lock /etc/toweros-builder.lock
RUN echo '5be20158b411220334a9d016c3e637c0f45a3c114877cbef8a36b5f6e67de553  /etc/toweros-builder.lock' | sha256sum -c - && \
	{ apk add --no-cache squashfs-tools dosfstools mtools sfdisk zstd kmod coreutils curl python3 $(sed 's/#.*//' "$TOWEROS_LOCK") || \
	{ echo 'build/Dockerfile: Alpine no longer serves a version build/builder.lock holds: the newest instead' >&2 && \
	apk add --no-cache squashfs-tools dosfstools mtools sfdisk zstd kmod coreutils curl python3; }; }
