FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6
# tools/boot.Dockerfile: tw boot-test's image (tools/towerdev/boottest.py), tagged toweros-boot:<sha256[:12] of this
# file> and built from it alone (no context). The pinned Alpine of build/Dockerfile (tests/py/test_boottest.py holds
# the two FROM lines equal), with QEMU and its OVMF for the boot, and mtools and dosfstools for the update's FAT image.
RUN apk add --no-cache qemu-system-x86_64 qemu-img ovmf mtools dosfstools python3
