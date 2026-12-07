#!/bin/sh
# Stage the h700 card payload (the FAT ROMS partition): stage-card.sh <repo> <stage-dir> <board> <dev|release>
#   <version> <libSDL2_ttf> <payload-min-rootfs>
# The same payload tools/build-h700-stripped.sh stages, with the same gates (frontend binaries, core
# coverage, check-payload, release absences). Kept in step with that script until it moves onto this one.
set -e
REPO=$1; STAGE=$2; BOARD=$3; MODE=$4; VERSION=$5; TTF=$6; MIN_ROOTFS=$7
fail() { echo "ERROR: $*"; exit 1; }

rm -rf "$STAGE"
mkdir -p "$STAGE/.system/h700/bin" "$STAGE/.system/h700/lib" "$STAGE/.system/h700/cores" \
         "$STAGE/.system/res" "$STAGE/.userdata/h700/logs" "$STAGE/.userdata/shared/.minui" \
         "$STAGE/Saves" "$STAGE/Bios" \
         "$STAGE/Roms/1) Game Boy Color (GBC)" \
         "$STAGE/Roms/2) Game Boy Advance (GBA)" \
         "$STAGE/Roms/3) Nintendo (FC)" \
         "$STAGE/Roms/4) Super Nintendo (SUPA)" \
         "$STAGE/Roms/5) Sega Genesis (MD)" \
         "$STAGE/Roms/6) PlayStation (PS)"
cp "$REPO/workspace/all/minui/build/h700/minui.elf"     "$STAGE/.system/h700/bin/"
cp "$REPO/workspace/all/minarch/build/h700/minarch.elf" "$STAGE/.system/h700/bin/"
for _h in confirm say settings clock status; do
	cp "$REPO/workspace/all/$_h/build/h700/$_h.elf" "$STAGE/.system/h700/bin/" 2>/dev/null ||
		fail "$_h.elf missing for h700, run 'make h700-build' first"
done
cp "$REPO/workspace/h700/tools/build/nightlayer" "$STAGE/.system/h700/bin/" || fail "nightlayer missing, run 'make h700-build'"
cp "$REPO/workspace/h700/tools/build/bootclock" "$STAGE/.system/h700/bin/" || fail "bootclock missing, run 'make h700-build'"
cp "$REPO/workspace/h700/libmsettings/libmsettings.so" "$STAGE/.system/h700/lib/"
cp "$TTF" "$STAGE/.system/h700/lib/"
for _l in "$REPO"/skeleton/SYSTEM/h700/lib/*; do [ -f "$_l" ] && cp "$_l" "$STAGE/.system/h700/lib/"; done
cp "$REPO/skeleton/SYSTEM/tg5040/bin/dropbearmulti" "$STAGE/.system/h700/bin/dropbearmulti"
chmod +x "$STAGE/.system/h700/bin/dropbearmulti"
for _b in "$REPO"/skeleton/SYSTEM/h700/bin/*; do
	[ -f "$_b" ] || continue
	cp "$_b" "$STAGE/.system/h700/bin/"
	chmod +x "$STAGE/.system/h700/bin/$(basename "$_b")"
done
cp "$REPO"/workspace/tg5040/cores/output/*.so "$STAGE/.system/h700/cores/"
cp "$REPO"/skeleton/SYSTEM/res/* "$STAGE/.system/res/"
cp -R "$REPO"/skeleton/SYSTEM/h700/paks "$STAGE/.system/h700/paks"
cp "$REPO/workspace/h700/boards.txt" "$STAGE/.system/h700/boards.txt"
cp "$REPO/tools/h700-strip/minui-frontend.sh" "$STAGE/.system/h700/bin/minui-frontend.sh"
echo "$MIN_ROOTFS" > "$STAGE/.system/h700/min-rootfs"
[ -f "$REPO/skeleton/SYSTEM/h700/system.cfg" ] && cp "$REPO/skeleton/SYSTEM/h700/system.cfg" "$STAGE/.system/h700/system.cfg"
if [ -d "$REPO/skeleton/EXTRAS/Tools/h700" ]; then
	mkdir -p "$STAGE/Tools/h700"
	cp -R "$REPO"/skeleton/EXTRAS/Tools/h700/* "$STAGE/Tools/h700/"
	[ -f "$REPO/workspace/all/minput/build/h700/minput.elf" ] && cp "$REPO/workspace/all/minput/build/h700/minput.elf" "$STAGE/Tools/h700/Input.pak/"
	DC="$REPO/workspace/tg5040/other/DinguxCommander-sdl2"
	if [ -d "$STAGE/Tools/h700/Files.pak" ]; then
		[ -f "$DC/DinguxCommander-h700" ] || fail "DinguxCommander-h700 missing; run 'make tg5040' (its early target builds both Files binaries)"
		cp "$DC/DinguxCommander-h700" "$STAGE/Tools/h700/Files.pak/DinguxCommander"
		cp -R "$DC/res" "$STAGE/Tools/h700/Files.pak/" 2>/dev/null || true
	fi
	FT="$STAGE/Tools/h700/File Transfer.pak"
	if [ -d "$FT" ]; then
		sh "$REPO/tools/h700-check-ft-bins.sh" "$REPO" || exit 1
		for _f in busybox dufs; do cp "$REPO/workspace/tg5040/other/$_f/$_f" "$FT/"; done
	fi
fi
# every emu pak must have its core, and the cores must be real (same two gates as the image build)
MISSING=""
for _pak in "$STAGE"/.system/h700/paks/Emus/*.pak; do
	[ -d "$_pak" ] || continue
	_core=$(grep -oE "[a-z0-9_]+_libretro\.so" "$_pak/launch.sh" 2>/dev/null | head -1)
	[ -n "$_core" ] || continue
	[ -f "$STAGE/.system/h700/cores/$_core" ] || MISSING="$MISSING $(basename "$_pak" .pak):$_core"
done
[ -z "$MISSING" ] || fail "paks without a core:$MISSING"
sh "$REPO/workspace/all/cores/check-payload.sh" "$STAGE/.system/h700" h700
printf 'MinUI Zero (%s)\n%s\n' "$VERSION" "$(cd "$REPO" && git rev-parse --short HEAD)" > "$STAGE/.system/version.txt"
printf '%s\n' "${BOARD#rg35xx-}" > "$STAGE/.system/h700/board"
printf '# WiFi: one network per line as SSID:password (# comments ignored). Example:\n# MyNetwork:mypassword\n' > "$STAGE/wifi.txt.example"
printf '# SSH: rename this to "authorized_keys" and paste your ssh PUBLIC key (one per line).\n# Without it dropbear never starts. Password login is not supported.\n' > "$STAGE/authorized_keys.example"
if [ "$MODE" = dev ]; then
	printf 'MinUI Zero dev flag: keeps the device awake (no autosleep, no idle power-off) so SSH sessions\nsurvive. Delete this file for stock power behaviour / best battery life.\n' > "$STAGE/devmode.txt"
else
	[ -e "$STAGE/devmode.txt" ] && fail "release payload contains devmode.txt"
fi
echo "  card payload staged for $BOARD"
