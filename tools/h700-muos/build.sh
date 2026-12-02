#!/bin/sh
# Build a MinUI Zero image for ONE Anbernic H700 board from that board's official muOS 2606.0 image.
#
#   H700_BOARD=rgcubexx-h H700_DONOR=~/Downloads/MustardOS_RGCUBEXX-H_2606.0_ANDROMEDA-db2a3bd0.img.gz \
#     [H700_MODE=dev|release] [H700_VERSION=vX.Y.Z] [H700_OUT=dir] sh tools/h700-muos/build.sh
#
# The boot area (everything before the rootfs: the Allwinner boot chain, kernel, device tree, p1-p4) is
# the official muOS image byte for byte, checked after assembly; only the GPT is rewritten for our
# partition sizes. p5 is the muOS rootfs with its frontend content swapped for MinUI (rootfs.sh); p6 is
# the card payload (stage-card.sh). No other board's files are mixed in: one image per board.
# Prerequisites: make h700-build (frontend binaries), the tg5040 cores, docker with tg5040-toolchain, mtools.
set -e
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
BOARD="${H700_BOARD:?set H700_BOARD (an id from workspace/h700/boards.txt)}"
DONOR="${H700_DONOR:?set H700_DONOR to the official muOS 2606.0 .img.gz for this board}"
MODE="${H700_MODE:-dev}"
OUT="${H700_OUT:-$REPO/build/h700-muos}/$BOARD"
MT=/opt/homebrew/bin
ROOTFS_LEVEL=4          # matches tools/build-h700-stripped.sh, so current MinUI.zip payloads install (open: Codex)
PAYLOAD_MIN_ROOTFS=3
P5_SECTORS=2097152      # 1 GiB rootfs slot
P6_SECTORS=524288       # 256 MiB ROMS (FAT32), grown to the card on first boot
fail() { echo "ERROR: $*"; exit 1; }

case "$MODE" in
	dev) VERSION="dev-$(date +%Y%m%d)" ;;
	release)
		VERSION="${H700_VERSION:-$(cd "$REPO" && git describe --tags --abbrev=0 2>/dev/null || true)}"
		case "$VERSION" in v[0-9]*.[0-9]*.[0-9]*) ;; *) fail "release needs a vX.Y.Z tag or H700_VERSION" ;; esac ;;
	*) fail "H700_MODE must be dev or release" ;;
esac

# the donor must be the official file listed for this board, by name and SHA-256
_line=$(grep "^$BOARD " "$REPO/workspace/h700/muos-donors.txt") || fail "$BOARD has no donor in workspace/h700/muos-donors.txt"
_file=$(echo "$_line" | cut -d' ' -f2); _want=$(echo "$_line" | cut -d' ' -f3)
[ "$(basename "$DONOR")" = "$_file" ] || fail "donor for $BOARD must be $_file, not $(basename "$DONOR")"
echo "== checking donor $_file"
_got=$(shasum -a 256 "$DONOR" | cut -d' ' -f1)
[ "$_got" = "$_want" ] || fail "donor SHA-256 $_got does not match the official $_want"

# frontend binaries must be newer than their sources (a stale minui.elf once shipped silently)
_elf="$REPO/workspace/all/minui/build/h700/minui.elf"
[ -f "$_elf" ] || fail "run 'make h700-build' first"
_newest=$(find "$REPO/workspace/all/common" "$REPO/workspace/all/minui" "$REPO/workspace/all/minarch" "$REPO/workspace/h700" \
	-path "*/libretro-common" -prune -o \( -name "*.c" -o -name "*.h" -o -name boards.txt \) -print 2>/dev/null |
	xargs stat -f "%m" 2>/dev/null | sort -n | tail -1)   # libretro-common is cloned by the build itself, after minui.elf
[ "${_newest:-0}" -le "$(stat -f "%m" "$_elf")" ] || fail "minui.elf is older than its sources; run 'make h700-build'"

rm -rf "$OUT"; mkdir -p "$OUT/in"
IMG="$OUT/MinUI-Zero-$BOARD-$VERSION.img"
echo "== $BOARD, $MODE, $VERSION -> $IMG"

echo "== inputs"
for f in minui-frontend.sh expand-roms.sh card-update.sh card-fsck.sh; do cp "$REPO/tools/h700-strip/$f" "$OUT/in/"; done
echo "$ROOTFS_LEVEL" > "$OUT/in/rootfs-level"
[ "$MODE" = dev ] && [ -f "$HOME/.ssh/tg5040_dev.pub" ] && cp "$HOME/.ssh/tg5040_dev.pub" "$OUT/in/authorized_keys"
docker run --rm --platform linux/amd64 -v "$REPO/workspace/h700/tools:/w" -v "$OUT/in:/a" tg5040-toolchain bash -c \
	"/opt/aarch64-linux-gnu/bin/aarch64-linux-gnu-gcc -Os -static -nostdlib -fno-stack-protector -fno-builtin -Wall -Werror -o /a/zero-codec /w/zero-codec.c && /opt/aarch64-linux-gnu/bin/aarch64-linux-gnu-strip /a/zero-codec" ||
	fail "zero-codec build"
TTF="$OUT/sdl2_ttf/libSDL2_ttf-2.0.so.0"
sh "$REPO/workspace/h700/sdl2_ttf/build.sh" "$OUT/sdl2_ttf" || fail "lean SDL2_ttf build"
[ -f "$TTF" ] || fail "lean SDL2_ttf did not build"

echo "== splitting the official image"
python3 -I "$REPO/tools/h700-muos/image.py" split "$DONOR" "$OUT/head.img" "$OUT/donor-p5.img"

echo "== rootfs (p5)"
docker run --rm --platform linux/amd64 -v "$OUT:/o" -v "$REPO/tools/h700-muos:/t:ro" tg5040-toolchain /bin/bash -c "
set -e
R=/work/root; rm -rf \$R; mkdir -p \$R
debugfs -R 'rdump / '\$R /o/donor-p5.img 2>/dev/null
bash /t/rootfs.sh \$R /o/in $MODE
mke2fs -q -F -t ext4 -d \$R -L rootfs /o/p5.img $((P5_SECTORS / 2))k
"
rm -f "$OUT/donor-p5.img"

echo "== card payload (p6)"
sh "$REPO/tools/h700-muos/stage-card.sh" "$REPO" "$OUT/card" "$BOARD" "$MODE" "$VERSION" "$TTF" "$PAYLOAD_MIN_ROOTFS"
dd if=/dev/zero of="$OUT/p6.img" bs=512 count=$P6_SECTORS status=none
"$MT/mformat" -i "$OUT/p6.img" -F -v ZERO ::
for entry in "$OUT/card"/* "$OUT/card"/.[!.]*; do
	[ -e "$entry" ] || continue
	COPYFILE_DISABLE=1 "$MT/mcopy" -i "$OUT/p6.img" -s "$entry" ::
done

echo "== assembling"
python3 -I "$REPO/tools/h700-muos/image.py" build "$OUT/head.img" "$OUT/p5.img" "$OUT/p6.img" "$IMG" $P5_SECTORS $P6_SECTORS
python3 -I "$REPO/tools/h700-muos/image.py" check "$IMG" "$DONOR"
rm -f "$OUT/head.img" "$OUT/p5.img" "$OUT/p6.img"
if [ "$MODE" = release ]; then
	[ -e "$OUT/card/devmode.txt" ] && fail "release image carries devmode.txt"
	[ -s "$OUT/in/authorized_keys" ] && fail "release build has a baked ssh key"
fi
xz -9 -T0 -f -k "$IMG"
shasum -a 256 "$IMG.xz" > "$IMG.xz.sha256"
echo ""
echo "IMAGE: $IMG.xz ($(du -h "$IMG.xz" | cut -f1)), SHA-256 $(cut -d' ' -f1 "$IMG.xz.sha256")"
echo "Flash a spare card: diskutil unmountDisk /dev/diskN && xz -dc $IMG.xz | sudo dd of=/dev/rdiskN bs=4m"
