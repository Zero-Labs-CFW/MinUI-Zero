#!/bin/sh
# Device Sync's hotspot needs a DHCP server for the joining device and BaseOS (pvaibhav/BaseOS) ships none: its
# busybox has udhcpc only, and there is no dnsmasq (checked on the Plus, BaseOS 1.5.4, 2026-12-04). This builds
# busybox with ONLY the udhcpd applet from the source File Transfer already pins (workspace/tg5040/makefile,
# BUSYBOX_HASH, the 1_36_1 tag), in the tg5040 toolchain the h700 ELFs come from. The result is checked in as
# skeleton/SYSTEM/h700/bin/udhcpd, beside hostapd and darkhttpd, and sync-net.sh runs it by full path.
# Run inside the toolchain container (after a tg5040 build has fetched the busybox source):
#   docker run --rm --platform linux/amd64 -v $PWD/workspace:/root/workspace tg5040-toolchain \
#     /bin/bash -c ". ~/.bashrc && sh /root/workspace/h700/udhcpd/build.sh"
#   cp workspace/h700/udhcpd/udhcpd skeleton/SYSTEM/h700/bin/udhcpd
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/../../tg5040/other/busybox
WANT=1a64f6a20aaf6ea4dbba68bbfa8cc1ab7e5c57c4
[ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" = "$WANT" ] || { echo "ERROR: $SRC is not busybox $WANT (run a tg5040 build first)"; exit 1; }
B=/tmp/bb-udhcpd
rm -rf "$B"; mkdir -p "$B"
git -C "$SRC" archive "$WANT" | tar -x -C "$B"
cd "$B"
# setup-env.sh puts the cross toolchain's UNPREFIXED as/ld first on PATH, which breaks busybox's host-side
# tools (same workaround as BUSYBOX_PATH in workspace/tg5040/makefile)
PATH=$(echo "$PATH" | sed "s|/opt/aarch64-linux-gnu/aarch64-linux-gnu/bin:||")
export PATH
make -s allnoconfig
for s in CONFIG_UDHCPD CONFIG_LFS; do
	sed -i "s/^# $s is not set/$s=y/" .config
done
yes "" | make -s oldconfig > /dev/null
grep -qx "CONFIG_UDHCPD=y" .config || { echo "ERROR: CONFIG_UDHCPD did not stick"; exit 1; }
make -s -j4 CROSS_COMPILE="$CROSS_COMPILE" busybox
cp busybox "$HERE/udhcpd"
ls -la "$HERE/udhcpd"
"${CROSS_COMPILE}readelf" -d "$HERE/udhcpd" | grep NEEDED
