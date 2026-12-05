# Third-party notices / provenance

This is an independent personal fork of `shauninman/MinUI`. It borrows and adapts code from sibling
forks freely; this file records what was taken and from where, so provenance is preserved.
Add an entry whenever code or a non-trivial technique is imported, with the donor repo,
branch, and commit SHA(s).

---

## Deep sleep (suspend-to-RAM)
- **Source:** `zhaofengli/MinUI`, branch `deep-sleep`
- **Commits:** `8266da9`..`6400c0e` (Implement deep sleep; Enable on tg3040/tg5040; platform
  suspend executable; retry on failure; faux-sleep→suspend escalation; `bin/suspend` script;
  ALSA mixer save/restore).
- **Imported into:** `workspace/all/common/api.c` (`PWR_sleep`/`PWR_deepSleep`/`PWR_waitForWake`
  escalation, weak `PLAT_deepSleep`/`PLAT_supportsDeepSleep`, resume debounce),
  `workspace/all/common/api.h`, `workspace/all/common/defines.h` (`BIN_PATH`),
  `workspace/tg5040/platform/platform.c` (`PLAT_supportsDeepSleep`),
  `skeleton/SYSTEM/tg5040/bin/suspend`.
- **Modifications:** ported onto our tree (no rename churn beyond `PWR_fauxSleep`→`PWR_sleep`),
  `DEEP_SLEEP_DELAY` made a named tunable, `bin/suspend` detach syntax made POSIX-explicit.
- See `docs/deep-sleep-design.md`.

---

## Governor evidence (referenced, not copied)
The closed-loop CPU governor (`workspace/all/common/governor.{c,h}`) is our own implementation.
NextUI commits informed the *direction* (kernel-governor architecture) but no code was copied:
`6990d474` (userspace loop → kernel governors), `afb3783d` (ondemand→schedutil + caps),
`e9e91137` (stuck-in-performance fix). See `docs/thermal-governor-design.md`.

## Sleep audio-device close (technique, reimplemented)
`SND_pause`/`SND_resume` in `workspace/all/common/api.c` (close the SDL audio device during sleep
so its thread fully stops — was ~7% CPU while "asleep" — reopen at the negotiated rate on wake)
implements the technique from MyMinUI (Turro75/MyMinUI) commit `5c0b3704` ("close audio device
during sleep"). Reimplemented against our stock-MinUI `SND_*` engine, not copied.

## Allwinner disp2 / ION UAPI headers (tools/disp-probe/)
`sunxi_display2.h` and `sunxi_ion.h` are Allwinner kernel UAPI headers, taken via MyMinUI
(Turro75/MyMinUI, `workspace/m21/platform/`). Used only by the `/dev/disp` recon probe to match the
A133P display-engine ioctl ABI. Kernel-origin headers (GPL); attribution retained as courtesy.

---

## Shipped third-party binaries (release-zip audit 2026-07-12)
The base release zip ships three prebuilt third-party programs alongside the emulator cores:

- **Info-ZIP unzip 6.0** (`.tmp_update/tg5040/unzip`) — built from `shauninman/unzip60`
  (cloned by `workspace/tg5040/makefile`); Info-ZIP license text ships in `LICENSES/unzip60/`.
- **Dropbear 2022.83** (`.system/tg5040/bin/dropbearmulti`) — SSH server/client for dev access
  (the Smart Pro firmware ships no sshd). Built from the `dropbear-2022.83` release tarball
  (https://matt.ucc.asn.au/dropbear/) with the MinUI tg5040 Docker toolchain as a dynamically
  linked multi-call binary (static builds segfault on this BSP — see docs/DECISIONS.md).
  Dropbear is MIT-licensed (per-file notices in its LICENSE); only spawned when the
  `enable-ssh` dev flag exists.
- **Dropbear 2022.83** (`.system/miyoomini/bin/dropbearmulti`) — the same thing for the Miyoo, which
  has no sshd of its own either. Built 2026-09-08 from the same upstream release tarball
  (sha256 `bc5a121ffbc94b5171ad5ebe01be42746d50aa797c9549a4639894a16749443b`) in the
  `miyoomini-toolchain-sdl2` image: `./configure --host=arm-linux-gnueabihf --disable-zlib
  --disable-lastlog --disable-utmp --disable-utmpx --disable-wtmp` then
  `make PROGRAMS="dropbear dropbearkey" MULTI=1`, armhf and DYNAMICALLY linked for the same reason
  as the tg5040 build. NOTE: that image exports `LIBNAME=libSDL2-2.0.so.0`, which silently defeats
  libtommath's `ifndef LIBNAME` and makes its default target a no-op — `unset LIBNAME` before
  building. Only spawned when the `devmode.txt` dev flag exists, never on a user card.
- **glibc `libutil.so.1`** (`.system/miyoomini/lib/libutil.so.1`) — one GNU C Library shared object
  (glibc 2.28, armhf), copied verbatim from the `miyoomini-toolchain-sdl2` image's sysroot
  (`/opt/miyoomini-toolchain/arm-linux-gnueabihf/libc/lib/libutil-2.28.so`). The Miyoo firmware's
  own glibc 2.28 was built WITHOUT this object, so dropbear (which needs `openpty`/`forkpty` for the
  login PTY) could not load; we supply the ABI-matched copy and add it to `LD_LIBRARY_PATH` only
  when starting dropbear. glibc is LGPL-2.1+; corresponding source is the standard glibc 2.28
  release. Present only on the SD, loaded only by the dev-gated SSH path.
- **DinguxCommander** (`Tools/tg5040/Files.pak/DinguxCommander`) — the Files tool, built from
  `shauninman/DinguxCommander-sdl2` @ `8eaa0ef` (cloned, hash-pin-verified, and built by
  `workspace/tg5040/makefile`). Inherited from upstream MinUI, which ships the same program. The source tree
  carries no license file (OpenDingux-scene lineage, original by Mia); provenance and
  corresponding source are recorded here and in `LICENSES/SOURCES.txt`.

## Shipped third-party binaries: Anbernic (BaseOS) zip
The Anbernic zip adds these prebuilt programs to the emulator cores and the libraries listed under `LICENSES/`:

- **BusyBox 1.36.1** (`Tools/h700/File Transfer.pak/busybox`): the FTP server behind File Transfer. Built from
  BusyBox @ `1a64f6a20aaf6ea4dbba68bbfa8cc1ab7e5c57c4` (cloned, hash-verified and built by `workspace/tg5040/makefile`)
  with one local patch (`workspace/tg5040/other/patches/busybox-ftpd.patch`: a one-time login code) and an
  applet-only config beside it. GPL-2.0; the license text ships in `LICENSES/busybox/`.
- **dufs 0.46.0** (`Tools/h700/File Transfer.pak/dufs`): the browser file server behind File Transfer. The upstream
  aarch64 musl release binary of `sigoden/dufs`, unmodified, pinned by version and hash in
  `workspace/tg5040/makefile`. Apache-2.0 (or MIT, at your option).
- **hostapd 2.6** (`.system/h700/bin/hostapd`) and **libnl-tiny** (`.system/h700/lib/libnl-tiny.so`): the Device Sync
  hotspot. Prebuilt aarch64 binaries carried unmodified since Device Sync was added (commit `17da23ad`); this
  tree does not record where they were built. hostapd is BSD-3-Clause (copyright 2002-2016 Jouni Malinen and
  contributors); libnl-tiny is LGPL-2.1 (the OpenWrt cut of libnl).
- **darkhttpd 1.16** (`.system/h700/bin/darkhttpd`): the Device Sync file server. Built from
  `workspace/tg5040/other/darkhttpd/darkhttpd.c`, whose header carries the ISC license text
  (copyright 2003-2024 Emil Mikulic).
- **BusyBox udhcpd** (`.system/h700/bin/udhcpd`): the Device Sync hotspot's DHCP server, a single-applet BusyBox
  build (`workspace/h700/udhcpd/build.sh`). GPL-2.0, same text as above.

## BPreplay (modified: BPreplay Zero)

`skeleton/SYSTEM/res/BPreplayBold-unhinted.otf` is BPreplay Bold, (c) 2004 Magenta, 2008 George Triantafyllakos, released under the SIL Open Font License 1.1. MinUI Zero adds one glyph (U+2605, a solid star) with `tools/add-star-glyph.py` and renames the family to "BPreplay Zero" as the OFL asks of modified versions.

## Heroicons (star outline)

The star glyph's outline is the Heroicons v2 solid "star" icon, (c) Tailwind Labs, Inc., MIT License (https://github.com/tailwindlabs/heroicons/blob/master/LICENSE).

## Zero kernel (tg5040)

`.system/tg5040/kernel/` (staged from `workspace/tg5040/zerokernel/`, installed by `bin/zerokernel.sh`) ships a Linux 4.9.191 kernel and modules built by MinUI Zero. Linux, all kernel patches, MinUI Zero's built-in init (zinit) and its kernel build scripts are GPL-2.0. The notice and the kernel's `COPYING` ship in `LICENSES/zero-kernel/`.

- **Base:** Allwinner's Linux 4.9.191 for the A133 from Creality's Sonic Pad SDK (`CrealityTech/sonic_pad_os` @ `7f37a7f`, `lichee/linux-4.9`), as packed by plastron (`linux-4.9.191-a133.tar.xz`, sha256 `93710f3a1f1a54678641fe15b7898fd64bc151b63377ac698c5eced8806fa743`), published in [zero-kernel-source](https://github.com/Zero-Labs-CFW/zero-kernel-source/releases/tag/ship10).
- **Patches and build method:** plastron by Eric Reinsmidt (`ericreinsmidt/plastron` @ `b897f7c`, GPL-3.0-or-later; kernel patches GPL-2.0), plus MinUI Zero's own patches.
- **Corresponding source:** `zero-tg5040-kernel-4.9.191-zero-ship10-src.tar.gz` (sha256 `09be0b470b138f615125722e97302d29be1a617c2807d26a6265a4f5141d3960`), published in [zero-kernel-source](https://github.com/Zero-Labs-CFW/zero-kernel-source/releases/tag/ship10); it rebuilds the shipped image byte for byte.
- **procd:** MinUI Zero distributes no procd binary. On the Brick, `/usr/lib/zero/procd` is made on the device at install time from the device's own `/sbin/procd` (OpenWrt procd, GPL-2.0) by `bin/zerokernel.sh`, which carries the patch (offsets and bytes) as plain text.
- **Closed:** Imagination's PowerVR DDK 1.11@5516664 userspace libraries and `rgx.fw.22.102.54.38` (`usr/lib/zero/gpu/`), unmodified, from the same Sonic Pad SDK (`package/libs/libgpu/ge8300/fbdev/glibc/lib64`), under Imagination's terms. No source exists for them.
- **Not shipped:** the XR829 Wi-Fi firmware; the kernel loads the device's own copy.
