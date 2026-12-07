#!/bin/bash
# Turn an official muOS 2606.0 rootfs tree into the MinUI Zero rootfs. Runs inside the tg5040-toolchain
# container from tools/h700-muos/build.sh: rootfs.sh <tree> <inputs> <dev|release>
#
# Everything below the UI stays muOS's: kernel modules, firmware, device config, display, init. We delete
# muOS's frontend content (cores, emulators, themes, apps), start MinUI where muOS starts its frontend, and
# route audio straight to ALSA. Zero's own boot changes (fast boot, menu-first, boot marks) are not here:
# they belong to the boot layer and go on top later.
set -e
R=$1; IN=$2; MODE=$3
M="$R/opt/muos"
fail() { echo "ERROR: $*"; exit 1; }
need() { grep -q "$2" "$1" || fail "$3"; }

[ -f "$M/script/init/S99muos.sh" ] || fail "no muOS 2606 init in the rootfs (rdump empty or not a 2606 donor)"
[ "$(cat "$M/config/system/version" 2>/dev/null)" = "2606.0_ANDROMEDA" ] || fail "donor rootfs is not muOS 2606.0"

echo "  stripping muOS frontend content..."
# 3 GB of RetroArch cores, emulators, themes, apps and media. Kept: share/conf (rootfs.sh restore copies
# common configs from it), share/font and share/bootlogo (muOS splash and warning helpers draw with them).
for d in core emulator archive application soundfont theme media language info web profile shader filter hotkey task; do
	rm -rf "$M/share/$d"
done
# muOS's own UI and its menu-side tools. The rest of /opt/muos/frontend stays: 2606 keeps helper binaries
# there that init uses (muvarctl config cache, display and splash helpers).
rm -f "$M/frontend/muxfrontend" "$M/frontend/muxretro" "$M/frontend/muxmedia" "$M/frontend/muxterm" "$M/frontend/muxcharge"
# extras nothing on our path runs
rm -f "$M/bin/syncthing" "$M/bin/syncthing.backup" "$M/bin/gdb" "$M/bin/rclone" "$M/bin/strace" "$M/bin/ttyd" \
      "$M/bin/dfrotz" "$M/bin/nosefart" "$M/bin/chafa" "$M/bin/lt-chafa" "$M/bin/fastfetch" "$M/bin/rg"
rm -rf "$R/opt/java" "$R/opt/zulu" "$R/opt/sftpgo" "$R/opt/fish" "$R/opt/micro" "$R/opt/openssh"
rm -f "$R/usr/bin/retroarch"
# 32-bit compat tree for 32-bit RetroArch cores we never ship (MinUI and its cores are aarch64)
rm -rf "$R/usr/lib32" "$R/lib32" "$R/lib/ld-linux-armhf.so.3"
rm -rf "$R/usr/share/fonts/truetype/noto" "$R/usr/share/soundfonts" "$R/usr/share/vim" "$R/usr/bin/vim" 2>/dev/null || true
rm -f "$R/etc/udev/hwdb.bin"
KOSTRIP=$(command -v aarch64-linux-gnu-strip 2>/dev/null || echo /opt/aarch64-linux-gnu/bin/aarch64-linux-gnu-strip)
find "$R/lib/modules" -name "*.ko" -exec "$KOSTRIP" --strip-debug {} + 2>/dev/null || true

# An official image boots into the muOS factory setup first (S99muos.sh runs system/factory.sh when
# boot/factory_reset is 1): its installer and reset.sh FORMAT the ROM partition and fill it with muOS themes
# and PortMaster. MinUI owns the card, so the image starts as already set up. (The old 2601 donor was
# dumped from a card that had booted once, which is why it never showed up there.)
printf 0 > "$M/config/boot/factory_reset"
need "$M/config/boot/factory_reset" "^0" "factory setup is still armed"

echo "  starting MinUI instead of the muOS frontend..."
S99="$M/script/init/S99muos.sh"
sed -i 's|^\([[:space:]]*\)HOTKEY start$|\1true # MinUI Zero: no hotkey daemon (minui reads input directly)|' "$S99"
sed -i 's|^\([[:space:]]*\)FRONTEND start$|\1sh /opt/minui-zero/minui-frontend.sh \&|' "$S99"
sed -i 's|^\([[:space:]]*\)FRONTEND stop$|\1true # MinUI Zero: the frontend stops itself|' "$S99"
sed -i 's|^\([[:space:]]*\)HOTKEY stop$|\1true|' "$S99"
# boot maintenance work for muOS features we do not ship
sed -i 's|^\([[:space:]]*\)/opt/muos/script/mux/sdl_map.sh &$|\1true \&|' "$S99"
sed -i 's|^\([[:space:]]*\)ionice -c 3 /opt/muos/script/system/catalogue.sh &$|\1true \&|' "$S99"
need "$S99" "sh /opt/minui-zero/minui-frontend.sh" "frontend hook did not land in S99muos.sh"
grep -q "^[[:space:]]*FRONTEND start" "$S99" && fail "muOS frontend still starts"
grep -q "^[[:space:]]*HOTKEY start" "$S99" && fail "muOS hotkey daemon still starts"

# First boot grows the ROMS partition, and a MinUI.zip install repairs the card first: both need the card
# unmounted, and both can take longer than the 15 s S99muos.sh waits for storage before it shows "Mount
# Failure" and powers off (it did, mid-expansion, on the first 2606 boot: sysinit runs its mount step in the
# background). So they run from inittab, to completion, before muOS's sysinit starts any of that.
mkdir -p "$R/opt/minui-zero"
cat > "$R/opt/minui-zero/pre-mount.sh" <<"PRE"
#!/bin/sh
# MinUI Zero: card jobs that need the card unmounted, before muOS mounts it
[ -x /opt/minui-zero/expand-roms.sh ] && /opt/minui-zero/expand-roms.sh
[ -x /opt/minui-zero/card-fsck.sh ] && /opt/minui-zero/card-fsck.sh
exit 0
PRE
chmod 755 "$R/opt/minui-zero/pre-mount.sh"
IT="$R/etc/inittab"
grep -q "^::sysinit:/opt/muos/script/init/sysinit$" "$IT" || fail "inittab muOS sysinit line changed"
sed -i 's|^::sysinit:/opt/muos/script/init/sysinit$|::sysinit:/opt/minui-zero/pre-mount.sh\n&|' "$IT"
need "$IT" "^::sysinit:/opt/minui-zero/pre-mount.sh" "pre-mount step did not land in inittab"

# BOOT TRIMS. muOS holds S99muos.sh (which starts MinUI) until Bluetooth and audio report ready
# (settings/advanced/audio_ready); Bluetooth alone took 5.3 s on the Plus, and MinUI switches it off anyway.
printf '#!/bin/sh\n# MinUI Zero: no Bluetooth (the frontend keeps the radio off)\nexit 0\n' > "$M/script/init/S75bluetooth.sh"
printf 0 > "$M/config/settings/advanced/audio_ready"
# S02network.sh start loads the WiFi driver at every boot (3.2 s in the background on the Plus) even with
# connect-on-boot off. The frontend connects on demand through system/network.sh, which uses connect, so
# the boot-time start has nothing to do.
S02="$M/script/init/async/S02network.sh"
sed -i 's|^\([[:space:]]*\)start) DO_START start ;;$|\1start) exit 0 ;; # MinUI Zero: the frontend connects on demand|' "$S02"
need "$S02" "MinUI Zero: the frontend connects on demand" "S02network.sh boot start did not land"

# INPUT. 2606 starts muinput on the H700 boards (device/module.sh load): it grabs the pad, republishes it as
# a virtual "muOS-Keys" device with muOS's own MENU handling, then unbinds the raw dierct-keys-polled driver.
# MinUI then read the virtual pad and MENU did nothing in games (Plus, 2026-12-02). MinUI reads the raw pad,
# as on 2601: no muinput, no unbind. The same block loads the WiFi driver at every boot; it loads on demand.
MS="$M/script/device/module.sh"
sed -i 's|^\([[:space:]]*\)/opt/muos/frontend/muinput &$|\1true # MinUI Zero: no muinput (MinUI reads the raw pad)|' "$MS"
sed -i 's|^\([[:space:]]*\)H700_ISOLATION_ATTEMPT=0$|\1H700_ISOLATION_ATTEMPT=50 # MinUI Zero: keep the raw key driver bound|' "$MS"
sed -i 's|^\([[:space:]]*\)\[ "\$HAS_NETWORK" -eq 1 \] \&\& modprobe -q "\$NET_NAME"$|\1true # MinUI Zero: WiFi driver loads on demand|' "$MS"
grep -q "^[[:space:]]*/opt/muos/frontend/muinput &" "$MS" && fail "module.sh still starts muinput"
need "$MS" "keep the raw key driver bound" "raw key driver unbind not neutralised in module.sh"
need "$MS" "WiFi driver loads on demand" "boot WiFi load not removed from module.sh"

echo "  audio: ALSA straight to the codec (no pipewire)"
cat > "$R/etc/asound.conf" <<"ASOUND"
pcm.!default {
    type plug
    slave.pcm "hw:0,0"
}
ctl.!default {
    type hw
    card 0
}
ASOUND
# rootfs.sh restore copies asound.conf from share/conf at every boot; point that copy at ours
[ -f "$M/share/conf/rootfs/etc/asound.conf" ] && cp "$R/etc/asound.conf" "$M/share/conf/rootfs/etc/asound.conf"
cat > "$M/script/init/S80pipewire.sh" <<"PWSH"
#!/bin/sh
# MinUI Zero: no pipewire. Restore the codec mixer state once, unless the frontend already did.
case "$1" in
start)
	if [ -e /run/zero-codec-done ]; then
		: >/run/zero-codec-ready
	elif alsactl -U -f /opt/muos/device/control/asound.state restore 2>/dev/null; then
		amixer -c 0 -q cset name="tx hub mode" 0 2>/dev/null
		: >/run/zero-codec-ready
	fi
	;;
esac
exit 0
PWSH
chmod +x "$M/script/init/S80pipewire.sh"
# the frontend still calls the 2601 path for its codec fallback
mkdir -p "$M/script/system"
ln -sf ../init/S80pipewire.sh "$M/script/system/pipewire.sh"

echo "  network: the frontend owns WiFi"
printf 0 > "$M/config/settings/network/boot"
: > "$M/config/network/ssid" 2>/dev/null || true
: > "$M/config/network/pass" 2>/dev/null || true
rm -f "$R/etc/wpa_supplicant.conf"
# 2606 moved network.sh to init/async/S02network.sh, and its connect now takes a PROFILE NAME, loading the
# SSID and password from $MUOS_STORE_DIR/network/<name>.ini (a bare connect fails "profile not found",
# silently for us: it logs to muOS's log). The frontend writes the credentials from wifi.txt into muOS's
# config as before, so this shim turns them into a profile and connects to it by name.
cat > "$M/script/system/network.sh" <<"NETSH"
#!/bin/sh
# MinUI Zero: the 2601 network.sh path the frontend and Settings call, on muOS 2606.
N=/opt/muos/script/init/async/S02network.sh
case "$1" in
connect)
	. /opt/muos/script/var/func.sh
	SSID=$(GET_VAR "config" "network/ssid")
	PASS=$(GET_VAR "config" "network/pass")
	[ -n "$SSID" ] || { echo "network.sh: no SSID configured (wifi.txt)"; exit 1; }
	mkdir -p "$MUOS_STORE_DIR/network"
	(umask 077; printf "[network]\nssid=%s\npass=%s\ntype=dhcp\n" "$SSID" "$PASS" >"$MUOS_STORE_DIR/network/minui-zero.ini")
	exec "$N" connect minui-zero
	;;
*) exec "$N" "$@" ;;
esac
NETSH
chmod +x "$M/script/system/network.sh"
sh -n "$M/script/system/network.sh" || fail "network.sh shim does not parse"

echo "  charge mode boots straight to MinUI (its charging screen shows the live percentage)"
printf '#!/bin/sh\n# MinUI Zero: muxcharge is stripped; MinUI renders the charge screen itself.\nexit 0\n' > "$M/script/device/charge.sh"
chmod +x "$M/script/device/charge.sh"

echo "  ssh: key only, nothing inherited"
rm -f "$R/root/.ssh/authorized_keys"
mkdir -p "$R/root/.ssh"; chmod 700 "$R/root/.ssh"
[ "$MODE" = dev ] && [ -s "$IN/authorized_keys" ] && cp "$IN/authorized_keys" "$R/root/.ssh/authorized_keys"
sed -i 's|^root:[^:]*:|root:!:|' "$R/etc/shadow"
need "$R/etc/shadow" "^root:!:" "root password lock did not apply"

echo "  MinUI Zero files"
mkdir -p "$R/opt/minui-zero"
for f in minui-frontend.sh expand-roms.sh card-update.sh card-fsck.sh zero-codec rootfs-level; do
	cp "$IN/$f" "$R/opt/minui-zero/$f"
done
[ -f "$IN/installing.raw" ] && cp "$IN/installing.raw" "$R/opt/minui-zero/installing.raw"
chmod 755 "$R/opt/minui-zero/minui-frontend.sh" "$R/opt/minui-zero/expand-roms.sh" "$R/opt/minui-zero/card-update.sh" \
	"$R/opt/minui-zero/card-fsck.sh" "$R/opt/minui-zero/zero-codec"

if [ "$MODE" = release ]; then
	[ -s "$R/root/.ssh/authorized_keys" ] && fail "release rootfs carries an ssh key"
	echo "  release gate: no ssh key"
fi
for f in /opt/minui-zero/minui-frontend.sh /opt/minui-zero/expand-roms.sh /opt/minui-zero/card-update.sh \
         /opt/minui-zero/card-fsck.sh /opt/muos/script/init/S99muos.sh /opt/muos/script/init/S80pipewire.sh; do
	[ -x "$R$f" ] || fail "boot-critical file missing or not executable: $f"
done
echo "  rootfs: $(du -sh "$R" | cut -f1)"
