#!/bin/sh
# build-h700-baseos-payload.sh: the h700 card payload for BaseOS (pvaibhav/BaseOS), as its own zip in ./releases.
# BaseOS owns the loader, kernel, device tree and OS; Zero ships only what goes on the card, and the user extracts
# the zip onto the card root. Run by `make h700-baseos-payload`, after `make h700-build`.
#
# Deliberately NOT a MinUI.zip and NO .tmp_update: a MinUI.zip at the card root makes BaseOS's frontend-session run
# .tmp_update/h700.sh out of it (its NextUI install lane). The entry is System/launch_frontend.sh, BaseOS's generic
# frontend, which hands off to .system/h700/paks/MinUI.pak/launch.sh.
#
# Same inputs as the image's card stage (build-h700-stripped.sh, p6), minus what the image line alone needs:
#   - no .system/h700/board: BaseOS names the board (BASEOS_TARGET), and one payload serves every board
#   - no minui-frontend.sh, min-rootfs or dropbearmulti: those belong to our own rootfs
#   - no Tools/h700/Files.pak: DinguxCommander draws through SDL's GPU driver, and BaseOS ships no SDL
# Bundled because BaseOS does not ship them: SDL2, SDL2_image, libogg + libvorbis/vorbisfile (picodrive) from
# workspace/h700/baseos-libs/build.sh, and our libSDL2_ttf from workspace/h700/sdl2_ttf/build.sh, both cached under
# $ASSETS. They go in .system/h700/lib (first on LD_LIBRARY_PATH in MinUI.pak/launch.sh), their license texts in
# .system/LICENSES/<name>. Without them this payload does not start on a stock BaseOS (the NOLIBS zip below).
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
ASSETS="${H700_ASSETS:-$REPO/.notes/2026-08-05-h700-image}"
VERSION="${ZERO_VERSION:-dev}"
STAMP=$(TZ=GMT date +%Y%m%d)
BASE="MinUI-Zero-anbernic-baseos-$STAMP"
n=0; while [ -e "$REPO/releases/$BASE-$n.zip" ]; do n=$((n + 1)); done
NAME="$BASE-$n"
OUT="$REPO/build/h700-baseos"
STAGE="$OUT/card"

# Freshness, as the image builder gates it: a binary older than its sources ships silently.
[ -f "$REPO/workspace/all/minui/build/h700/minui.elf" ] || { echo "ERROR: run 'make h700-build' first"; exit 1; }
_newest_src=$(find "$REPO/workspace/all/common" "$REPO/workspace/all/minui" "$REPO/workspace/all/minarch" "$REPO/workspace/h700/platform" \
	"$REPO/workspace/h700/libmsettings" "$REPO/workspace/h700/tools" "$REPO/workspace/h700/boards.txt" "$REPO/workspace/h700/gen-boards.sh" \
	\( -name "*.c" -o -name "*.h" -o -name boards.txt -o -name gen-boards.sh \) 2>/dev/null | xargs stat -f "%m" 2>/dev/null | sort -n | tail -1)
_elf_time=$(stat -f "%m" "$REPO/workspace/all/minui/build/h700/minui.elf" 2>/dev/null || echo 0)
if [ "${_newest_src:-0}" -gt "${_elf_time:-0}" ]; then
	echo "ERROR: minui.elf is OLDER than the sources; run 'make h700-build' first."
	exit 1
fi

rm -rf "$OUT"; mkdir -p "$STAGE" "$REPO/releases"
mkdir -p "$STAGE/System" "$STAGE/.system/h700/bin" "$STAGE/.system/h700/lib" "$STAGE/.system/h700/cores" \
         "$STAGE/.system/res" "$STAGE/.userdata/h700/logs" "$STAGE/.userdata/shared/.minui" \
         "$STAGE/Saves" \
         "$STAGE/Bios/FC" "$STAGE/Bios/GB" "$STAGE/Bios/GBA" "$STAGE/Bios/GBC" "$STAGE/Bios/MD" "$STAGE/Bios/PS" "$STAGE/Bios/SFC" \
         "$STAGE/Roms/1) Game Boy Color (GBC)" \
         "$STAGE/Roms/2) Game Boy Advance (GBA)" \
         "$STAGE/Roms/3) Nintendo (FC)" \
         "$STAGE/Roms/4) Super Nintendo (SUPA)" \
         "$STAGE/Roms/5) Sega Genesis (MD)" \
         "$STAGE/Roms/6) PlayStation (PS)"
cp "$REPO/skeleton/BOOT/baseos/System/launch_frontend.sh" "$STAGE/System/"
cp "$REPO/workspace/all/minui/build/h700/minui.elf"     "$STAGE/.system/h700/bin/"
cp "$REPO/workspace/all/minarch/build/h700/minarch.elf" "$STAGE/.system/h700/bin/"
for _h in confirm say settings clock status; do
	cp "$REPO/workspace/all/$_h/build/h700/$_h.elf" "$STAGE/.system/h700/bin/" 2>/dev/null || \
		{ echo "ERROR: $_h.elf missing for h700, run 'make h700-build' first"; exit 1; }
done
cp "$REPO/workspace/h700/libmsettings/libmsettings.so" "$STAGE/.system/h700/lib/"
if [ -f "$ASSETS/sdl2_ttf/libSDL2_ttf-2.0.so.0" ]; then
	cp "$ASSETS/sdl2_ttf/libSDL2_ttf-2.0.so.0" "$STAGE/.system/h700/lib/"
else
	echo "WARNING: no libSDL2_ttf-2.0.so.0 in $ASSETS/sdl2_ttf (workspace/h700/sdl2_ttf/build.sh); not bundled"
fi
if [ -d "$ASSETS/baseos-libs/lib" ]; then
	cp "$ASSETS"/baseos-libs/lib/*.so.* "$STAGE/.system/h700/lib/"
else
	echo "WARNING: no $ASSETS/baseos-libs/lib (workspace/h700/baseos-libs/build.sh); SDL2, SDL2_image, ogg, vorbis not bundled"
fi
for _l in "$REPO"/skeleton/SYSTEM/h700/lib/*; do if [ -f "$_l" ]; then cp "$_l" "$STAGE/.system/h700/lib/"; fi; done
for _b in "$REPO"/skeleton/SYSTEM/h700/bin/*; do
	[ -f "$_b" ] || continue
	cp "$_b" "$STAGE/.system/h700/bin/"
	chmod +x "$STAGE/.system/h700/bin/$(basename "$_b")"
done
cp "$REPO"/workspace/tg5040/cores/output/*.so "$STAGE/.system/h700/cores/"
cp "$REPO"/skeleton/SYSTEM/res/* "$STAGE/.system/res/"
cp -R "$REPO"/skeleton/SYSTEM/h700/paks "$STAGE/.system/h700/paks"
cp "$REPO/workspace/h700/boards.txt" "$STAGE/.system/h700/boards.txt"
cp -R "$REPO"/skeleton/SYSTEM/h700/bootlogo "$STAGE/.system/h700/bootlogo"
[ -f "$REPO/skeleton/SYSTEM/h700/system.cfg" ] && cp "$REPO/skeleton/SYSTEM/h700/system.cfg" "$STAGE/.system/h700/system.cfg"

if [ -d "$REPO/skeleton/EXTRAS/Tools/h700" ]; then
	mkdir -p "$STAGE/Tools/h700"
	cp -R "$REPO"/skeleton/EXTRAS/Tools/h700/* "$STAGE/Tools/h700/"
	rm -rf "$STAGE/Tools/h700/Files.pak"   # hidden on BaseOS until a GPU-capable SDL ships (header)
	[ -f "$REPO/workspace/all/minput/build/h700/minput.elf" ] && \
		cp "$REPO/workspace/all/minput/build/h700/minput.elf" "$STAGE/Tools/h700/Input.pak/"
	FT="$STAGE/Tools/h700/File Transfer.pak"
	if [ -d "$FT" ]; then
		sh "$REPO/tools/h700-check-ft-bins.sh" "$REPO" || exit 1
		for _f in busybox dufs; do cp "$REPO/workspace/tg5040/other/$_f/$_f" "$FT/"; done
		FT_BUSYBOX=1
	fi
fi

# every emu pak names a core that is staged, and the staged cores are real (the image builder's two gates)
MISSING=""
for _pak in "$STAGE"/.system/h700/paks/Emus/*.pak; do
	[ -d "$_pak" ] || continue
	_core=$(sed -n "s/^EMU_EXE=//p" "$_pak/launch.sh" 2>/dev/null | head -1)
	[ -n "$_core" ] || { MISSING="$MISSING $(basename "$_pak" .pak):no-EMU_EXE"; continue; }
	_core="${_core}_libretro.so"
	[ -f "$STAGE/.system/h700/cores/$_core" ] || MISSING="$MISSING $(basename "$_pak" .pak):$_core"
done
[ -z "$MISSING" ] || { echo "ERROR: paks without a core:$MISSING (build the cores: make tg5040)"; exit 1; }
sh "$REPO/workspace/all/cores/check-payload.sh" "$STAGE/.system/h700" h700

# -dirty: the zip holds edits the recorded commit does not
_rev=$(cd "$REPO" && git rev-parse --short HEAD)
[ -z "$(cd "$REPO" && git status --porcelain 2>/dev/null)" ] || _rev="$_rev-dirty"
printf 'MinUI Zero (%s)\n%s\n' "$VERSION" "$_rev" > "$STAGE/.system/version.txt"
mkdir -p "$STAGE/.system/LICENSES"
cp "$REPO/LICENSE.md" "$REPO/THIRD_PARTY_NOTICES.md" "$STAGE/.system/LICENSES/"
# the bundled libraries' texts, written next to each build by its build.sh
for _d in "$ASSETS"/sdl2_ttf/LICENSES/* "$ASSETS"/baseos-libs/LICENSES/*; do
	[ -d "$_d" ] && cp -R "$_d" "$STAGE/.system/LICENSES/"
done
# the cores are the tg5040 builds, so their license texts come from there (the makefile's package loop, for h700)
# A worktree has the built cores (output/) but not their sources: take the texts from the main checkout then.
CORES_SRC="${CORES_SRC:-$REPO/workspace/tg5040/cores/src}"
if [ ! -d "$CORES_SRC" ]; then
	_main=$(cd "$REPO" && git worktree list --porcelain 2>/dev/null | sed -n "1s/^worktree //p")
	[ -d "$_main/workspace/tg5040/cores/src" ] && CORES_SRC="$_main/workspace/tg5040/cores/src"
fi
[ -n "${LICENSE_CORES:-}" ] || echo "WARNING: LICENSE_CORES is empty (run through make h700-baseos-payload); no core license texts in this zip"
NOLIC=""
for _n in ${LICENSE_CORES:-}; do
	_got=
	for _f in COPYING Copying COPYING.LIB copyright COPYRIGHT LICENSE LICENSE.MD LICENSE.md LICENSE.txt; do
		_s="$CORES_SRC/$_n/$_f"
		if [ -f "$_s" ]; then mkdir -p "$STAGE/.system/LICENSES/$_n"; cp "$_s" "$STAGE/.system/LICENSES/$_n/"; _got=1; fi
	done
	[ -n "$_got" ] || NOLIC="$NOLIC $_n"
done
[ -z "$NOLIC" ] || { echo "ERROR: no license text for:$NOLIC (looked in $CORES_SRC; set CORES_SRC)"; exit 1; }
# File Transfer ships busybox (GPL-2.0): its text goes with it
if [ -n "${FT_BUSYBOX:-}" ]; then
	mkdir -p "$STAGE/.system/LICENSES/busybox"
	cp "$REPO/workspace/tg5040/other/busybox/LICENSE" "$STAGE/.system/LICENSES/busybox/" || exit 1
fi
printf 'Corresponding source\n====================\nMinUI Zero source: https://github.com/Zero-Labs-CFW/MinUI-Zero\nThe exact MinUI Zero commit is recorded in .system/version.txt. Emulator cores are built from the upstream\nrepositories and exact commits pinned in workspace/tg5040/cores/makefile at that commit; local modifications ship\nas patches in workspace/tg5040/cores/patches/. Each core binary remains under its own license (texts in this folder).\n' > "$STAGE/.system/LICENSES/SOURCES.txt"
printf '# WiFi: one network per line as SSID:password (# comments ignored). Example:\n# MyNetwork:mypassword\n' > "$STAGE/wifi.txt.example"
touch "$STAGE/.metadata_never_index"
find "$STAGE" -name '.DS_Store' -delete
find "$STAGE" -name '.keep' -delete

# Without SDL2 the menu cannot load and BaseOS powers the device off after five failed starts (and without vorbis,
# picodrive cannot): such a zip is a dev artifact and stays out of ./releases. A lib without its license text counts
# as missing.
DEST="$REPO/releases"
_nolibs=""
for _l in libSDL2-2.0.so.0:SDL2 libSDL2_image-2.0.so.0:SDL2_image libSDL2_ttf-2.0.so.0:SDL2_ttf libogg.so.0:libogg \
          libvorbis.so.0:libvorbis libvorbisfile.so.3:libvorbis; do
	[ -f "$STAGE/.system/h700/lib/${_l%%:*}" ] && [ -d "$STAGE/.system/LICENSES/${_l#*:}" ] || _nolibs="$_nolibs ${_l%%:*}"
done
if [ -n "$_nolibs" ]; then
	echo "WARNING: not bundled:$_nolibs; this payload does not start on a stock BaseOS. Writing a NOLIBS zip to $OUT."
	NAME="$NAME-NOLIBS"; DEST="$OUT"
fi
( cd "$STAGE" && zip -qr "$DEST/$NAME.zip" System .system Tools Roms Saves Bios wifi.txt.example .metadata_never_index )
echo "h700 BaseOS payload: $DEST/$NAME.zip"
