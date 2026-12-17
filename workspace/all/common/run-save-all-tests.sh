#!/bin/sh
# Host test for the console checklist behind minarch's Save for console. No device, no toolchain, no SDL.
#
# The pieces are EXTRACTED from minarch.c rather than duplicated, so the test can never drift from
# the shipping implementation: the cfg line rewrite that pushes the global-owned settings into a
# saved console cfg, and the buffer it writes through. Config_getValue comes along so the test reads the results back
# the way minarch loads them.
#
# Built under AddressSanitizer: the rewrite walks raw bytes, including a line with no newline.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/../minarch/minarch.c"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

[ -f "$SRC" ] || { echo "cannot find minarch.c at $SRC"; exit 1; }

{
	awk '/^typedef struct ButtonMapping \{/,/^\} ButtonMapping;/' "$SRC"
	awk '/^static int Config_getValue\(/,/^}/' "$SRC"
	awk '/^typedef struct ConfigBuffer \{/,/^\} ConfigBuffer;/' "$SRC"
	awk '/^static void ConfigBuffer_append\(/,/^}/' "$SRC"
	awk '/^typedef struct CfgLine \{/,/^\} CfgLine;/' "$SRC"
	awk '/^static void Config_rewriteLines\(/,/^}/' "$SRC"
	awk '/^static void Config_skipCollisions\(/,/^}/' "$SRC"
} > "$OUT/save_all_extracted.h"

for SYM in ButtonMapping Config_getValue ConfigBuffer ConfigBuffer_append CfgLine Config_rewriteLines Config_skipCollisions; do
	grep -q "$SYM" "$OUT/save_all_extracted.h" || { echo "extraction missed $SYM"; exit 1; }
done

cc -std=gnu99 -g -fsanitize=address -fno-omit-frame-pointer \
   -I"$OUT" "$HERE/save_all_test.c" -o "$OUT/save_all_test"
"$OUT/save_all_test"
