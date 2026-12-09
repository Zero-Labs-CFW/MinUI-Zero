# Decisions Log

A running log of the choices made while building MinUI Zero and the reasoning behind them, so the
why survives even when the diff does not show it. Entries are numbered (D1, D2, ...) and are cited
from code comments, docs, and release notes. It started with the thermal governor and now covers
everything: the render path, sleep, audio, threading, each platform, and the launcher. Newest at
the bottom.

## D1 — Module placement: `workspace/all/common/governor.{c,h}`
The governor is shared frontend logic that calls a platform primitive
(`PLAT_setCPUFreq`), exactly like `api.c`. It lives next to `api.c` in
`workspace/all/common/` and is added to `minarch`'s makefile `SOURCE` list. It is
*not* pulled into every platform automatically — only `minarch` compiles it.

## D2 — Split the controller into a pure step + an I/O tick
`docs/thermal-governor-design.md` writes `gov_tick()` with file-static state and an
internal temp read. To make it testable with scripted traces (task 5) and free of
sysfs on non-device builds, the algorithm is factored into:
- `gov_step(GovState*, profile, temp_c, frame_overrun)` — **pure**, no I/O, returns
  next kHz. This is the exact algorithm from the design doc.
- `gov_tick(GovState*, profile, frame_overrun)` — reads temp from the thermal zone,
  calls `gov_step`, writes the result via `PLAT_setCPUFreq`. The device entry point.
- `GovState` struct replaces the design doc's three file-static globals so the
  harness can run many independent controllers and the real path keeps one.
The numbers and branch structure are unchanged from the design doc.

## D3 — Frequency write goes through `PLAT_setCPUFreq(int khz)`
Per the task list. tg5040 writes kHz to `scaling_setspeed` (reusing the existing
`GOVERNOR_PATH`, keeping the `userspace` governor `boot.sh` set). macOS logs instead
of writing. A `FALLBACK_IMPLEMENTATION` (weak) no-op lives in `api.c` so every other
platform (rg35xx, my355, …) still links without change.

## D4 — Temp read stays a direct sysfs read in `governor.c` (graceful -1)
The design doc reads `T_SENSOR` directly. Kept that way (clearly marked ASSUMED).
On any non-device build the path is absent, `fopen` fails, and the reader returns
`-1`, which the controller treats as "temp unknown → don't let temp gate downward
probing." So no extra platform function is needed for temp, and the harness injects
temp directly via `gov_step`.

## D5 — `frame_overrun` reuses minarch's existing frame-budget measurement
`api.c` already computes `SDL_GetTicks() - frame_start` vs `FRAME_BUDGET` (17 ms) to
decide vsync inside `GFX_flip`. We capture that same comparison into a flag exposed
as `GFX_didOverrun()` and feed it to `gov_tick`. No new timing path is introduced.
Caveat: `FRAME_BUDGET` is a fixed 60 Hz budget; for sub-60 Hz cores (PAL, VB, etc.)
a frame that comfortably holds the core's own rate can still read as an "overrun,"
making the governor slightly less eager to downclock those cores. This is
conservative (never unsafe) and is flagged as an on-device tuning item.

## D6 — Governor is authoritative during gameplay; the static CPU menu stays
The existing in-game `minarch_cpu_speed` menu (`setOverclock`) is left in place to
keep scope tight (the task says replace the *pick*, not remove the menu). Because
`gov_tick` rewrites `scaling_setspeed` every tick (~0.5 s), it re-asserts its clock
over whatever the static menu last set, so the governor wins during gameplay without
ripping out UI. Menu/sleep clocks (`CPU_SPEED_MENU`) are untouched.

## D7 — Per-pak `launch.sh` exports `MINARCH_FMIN` / `MINARCH_FMAX` (kHz)
Most flexible wiring for "per-system f_min/f_max": each emu pak exports its two clock
bounds as env vars; minarch reads them on game load and builds the profile. If the
vars are absent (un-updated pak / other platform), minarch falls back to a safe
default profile (`600000`/`2000000` kHz) — guaranteed to hold frame rate, governor
sinks from there. Profile numbers come from the design doc's P_8BIT / P_16BIT / P_PS1
brackets, mapped per system.

## D8 — Local build flag `-U__ARM_ARCH` for macOS verification only
`api.c` selects 32-bit ARM inline-asm blend helpers under `#if __ARM_ARCH >= 5`,
which clang cannot assemble on arm64 Apple Silicon (`__ARM_ARCH==8`). The documented
build command predates Apple Silicon. `-U__ARM_ARCH` forces the identical C-fallback
blend locally. This is a **local verification flag only** (in `.notes/verify.sh`); no
committed source changes, and it does not touch the render path. On the real Linux
cross-toolchain (`make tg5040`) and Intel Macs the stock command is unaffected.

## D9 — Governor safety hatch: `GOV_DISABLE` env
Setting `GOV_DISABLE=1` makes `gov_tick` a no-op (governor off, static menu clock
stands). Default is on. Cheap, reversible escape hatch for on-device bring-up.

## D10 — Batch overrun threshold: ≥25% of frames in a tick window
`minarch` samples `GFX_didOverrun()` every gameplay frame and calls `gov_tick` once
per `GOV_TICK_FRAMES` (30). The batch is declared "overrun" when `slips*4 >= frames`
(≥25% of the window missed budget). This catches a sustained inability to hold rate
while ignoring rare one-frame hiccups (loads, audio underruns). The 25% threshold is
a minarch-side aggregation policy, not part of the pure controller — a tuning knob.

## D11 — Per-system bracket assignment (tg5040 paks)
`launch.sh` exports (kHz), by system, mapping the design doc's three brackets:
- **8-bit `480000..1008000`**: FC, GB, GBC, SMS, GG, PCE, NGP, NGPC, PKM
- **16-bit `600000..1320000`**: SFC, MD, GBA, MGBA, SGB, SUPA, VB
- **heavy `1008000..2000000`**: PS, P8 (PICO-8/fake08, Lua interpreter)
`PAK.pak` is a stub (no `minarch.elf`) and is skipped. Other platforms' paks are not
touched (this fork targets tg5040); there minarch falls back to `GOV_P_DEFAULT` and
their `PLAT_setCPUFreq` is the weak no-op, so behavior is unchanged.
Borderline cases flagged for on-device tuning (may want a higher `f_max`): MGBA and
SGB (accuracy mGBA core, heavier than gpsp) and SUPA (supafaust SNES). Safe as-is —
if they slip at `f_max` the governor simply pins `f_max`; raising it only recovers
lost frames, never overheats (the ceiling still bounds it).


## D12 — Reworked to the HYBRID model + removed the 2.0 GHz overclock (per docs/project-direction.md)
The pure userspace-pin design (write exact kHz to `scaling_setspeed`) is superseded. Now:
- **`schedutil` + ceiling.** `boot.sh` selects `schedutil`; the controller (and the static menu
  tiers) set `scaling_max_freq` as a *cap*, and the kernel picks the instantaneous freq beneath
  it. Benefit: keeps frame-awareness *and* lets the kernel drop the clock in light scenes
  (cooler) with cheaper transitions. No governor-mode switching — every CPU-control point just
  sets the cap. `PLAT_setCPUFreq`->**`PLAT_setCPUMaxFreq`** (scaling_max_freq); `GovState.cur_khz`
  ->`ceil_khz`. The control math (fast-up/slow-down, hysteresis, thermal backstop) is unchanged.
- **No overclock.** `f_max` for PS1/DEFAULT 2000000->**1800000**; the static PERFORMANCE tier
  2000000->1800000; `launch.sh` PS/P8 FMAX 2000000->1800000; `boot.sh` no longer pins 2000000.
  `GOV_STOCK_MAX_KHZ=1800000` is a clearly-marked ASSUMED stock cap — confirm on device, never
  cap at/above 2.0 GHz (the number-one constraint: never require overclocking).
- **Deferred (needs device / follow-up):** full Auto-restore on every core init/exit/crash/
  resume (today the menu cap + gov re-assert cover the common paths); treating audio underruns
  as a separate signal from presentation misses; gating the governor off during fast-forward;
  runtime OPP-table discovery to replace the assumed `STOCK_MAX_KHZ`/`STEP_KHZ`. Tracked in
  docs/project-direction.md (Stage 1) + ON-DEVICE-CHECKLIST.md.


## D13 — Scope: tg5040 only (TrimUI Brick + Smart Pro). Expansion evaluated + declined (2026-06-30)
Considered widening support and explicitly chose not to. Rationale:
- **Miyoo Mini / Mini Plus — rejected.** Different SoC/arch entirely: SigmaStar SSD202D, 32-bit
  ARMv7 Cortex-A7 (confirmed from `mymin` miyoomini flags `-march=armv7ve -mtune=cortex-a7`), vs our
  64-bit ARMv8 Cortex-A53 (A133P). Our aarch64 cores wouldn't run; no A133P governor/DE2/thermal work
  transfers; philosophically inverted (MyMinUI *overclocks* the weak Miyoo for perf via `overclock.elf`
  — opposite of our downclock-for-cold). It's a from-scratch rewrite of a device we can't test, and
  MyMinUI already covers it. Skip.
- **Other A133P handhelds exist** (Powkiddy V20 640x480, R36S Plus 720p, Ampown Mini Zero 28, rebrands).
  These ARE the viable expansion IF ever wanted: same aarch64 A133P -> our -O3 cores + schedutil-cap
  governor transfer; only display-res/input/thermal-paths need per-device wiring (~a weekend). Declined
  for now to keep single-chip depth (our differentiator vs MyMinUI's breadth) and honesty (only ship
  what we can physically test).
- **Hedge (do regardless):** keep the governor's dynamic-OPP path clean (read `scaling_available_
  frequencies`, à la NextUI) so a future *tested* A133P device is config, not a rewrite. Don't hardcode
  A133P assumptions where a dynamic read is nearly free.
- Decision: **stay tg5040 (Brick + Smart Pro).** Revisit only if a same-SoC device lands in hand to test.


## D14 - Governor CAPS spikes; it must NOT force schedutil below race-to-idle (2026-07-01, on-device)
Tried "fixing" the governor's slip signal to use PURE CPU work (subtracting the audio-pacing block that
SND_batchSamples adds during core.run). It made the governor sink the PS1 ceiling aggressively to 1008
(the floor). On-device result from the project owner in free skate: "runs fine but feels warmer."
Why: capping schedutil at 1008 forces the CPU to ~100% util the whole frame, instead of running at ~1416
and then IDLING (WFI, near-zero power) for the rest of each frame. Running slower-continuously is WARMER
than faster-then-asleep -- race-to-idle. So the audio-pacing "false slips" that pinned the ceiling high
were actually PROTECTIVE: they let the CPU race-to-idle. Reverted the governor to GFX_didOverrun()
(proven cool: ceiling holds 1800, schedutil ~1416-with-idle, 35-36C). Kept the pure-work subtraction for
the BENCH metric only. Lesson: the closed-loop ceiling should cap runaway spikes, not drive schedutil
below the clock at which it can finish-the-frame-and-sleep. A future ceiling floor must respect race-to-idle.


## D15 — GPU-dark MENU shipped: software present to /dev/fb0 (2026-07-01, on-device)
The whole present path (games *and* menu) went through GLES on the PowerVR GE8300 — `minarch` held
`/dev/dri/renderD128`, the GPU power domain sat `active`, `pll_gpu`/`gpu` at 702 MHz. The menu is a
static native-res (1024×768) surface that needs **no scaling**, so software-presenting it is nearly free
(one RGB565→XRGB8888 convert + copy). Shipped `PLAT_flipFB` (tg5040 `platform.c`, env `ZERO_FB_PRESENT`,
**on by default** in `MinUI.pak/launch.sh`): the launcher/menu presents straight to `/dev/fb0`, no GL
client, so the **GPU power domain runtime-suspends while browsing.** On-device: **26°C, owner-confirmed
"super fast."** This is a structural edge NextUI can't copy — their entire UI is GPU-based. Games keep
GLES (see D18); GPU-dark is the low-risk, native-res menu slice where the CPU-scale cost that makes the
games case borderline simply doesn't exist.

## D16 — Deep sleep ENABLED (opt-in), validated on-device (2026-07-01)
Deep sleep (hybrid faux-sleep → suspend-to-RAM, ported from `zhaofengli`, see `THIRD_PARTY_NOTICES.md`)
moved from "designed, awaiting hardware" to **validated + enabled.** On-device: **33 → 27°C, clean
resume**, no stuck-radio `EBUSY`. Kept opt-in behind the `enable-deep-sleep` flag in `.userdata/shared`
rather than defaulting on, so a normal install is unaffected until the owner turns it on. The `bin/suspend`
choreography quiesces radios + saves the ALSA mixer (`alsactl store`) so the kernel accepts `mem` and
audio returns clean on resume. The resume-debounce interlock (D-series in deep-sleep-design) prevents the
wake-press from immediately re-sleeping.

## D17 — Radios + ambient LEDs dark by default (2026-07-01)
MinUI has no networking, yet OFW left Wi-Fi/BT powered (`S96wpa_supplicant`) — a continuous idle rail for
nothing. `boot.sh` now kills Bluetooth and **gates Wi-Fi on the dev-only `enable-ssh` flag**, so a normal
install boots radio-dark; SSH stays available for on-device iteration when the flag is set. Ambient LEDs
are zeroed every boot. These are standing-power rails NextUI's feature set (WiFi/NTP, Pak Store,
RetroAchievements, ambient LEDs) keeps lit — a continuous efficiency win we hold structurally.

## D18 — GPU-dark GAMES: measured EXACT break-even → SHELVED, menu-only (2026-07-01, on-device)
Tested whether the GPU-dark win extends to gameplay. Built a software-scale-to-fb0 game present
(`ZERO_FB_GAME`, `PLAT_flipFB_game`, commit `33b5e6e`): it **renders correctly and the GPU domain does
suspend during play**; naive nearest-neighbor scale (256→1024) cost ~1 core (choppy), a **row-caching**
pass (scale each source row once, `memcpy` to identical dst rows) cut it to **72% CPU — smooth, no
tearing** (owner-confirmed). Then the honest test: a clean `charge_counter` drain A/B with the GPU
**verified suspended the whole window** = **exact break-even, ~6h, identical to GLES** (also only ~1–2°C
cooler). The software-scale CPU cost *precisely offsets* the GPU power it saves → net zero. **Decision:
games keep GLES; GPU-dark is MENU-ONLY; `ZERO_FB_GAME` off by default.** Not worth a per-launch flag + an
in-game-menu GLES seam for zero net gain. The only real-win path is the **DE hardware scaler** (`/dev/disp`
layer — no GPU *and* no CPU scale), which probed unavailable on this kernel (legacy fbdev scanout; nobody
holds `card0`) — a research project, not shipped work. **Measured, not assumed** — the negative result is
itself the finding, exactly as the CLAUDE.md non-negotiable demands.

## D19 — QoL Tier-1 mostly no-ops on our tree: verify-before-porting (2026-07-01)
Surveyed NextUI/MyMinUI/upstream/zhaofengli for QoL wins, then checked each against **our actual tree**
(stock MinUI + schedutil governor). Most survey "wins" fell away because they refine features or baselines
our tree doesn't share: instant-first-press is already ours (`api.c` sets `just_repeated` on initial
press); favorite-toggle requires a favorites feature we don't have (= bloat); MyMinUI's sleep-clock
drop / audio-close savings are likely redundant under schedutil (measure-first, not ported blind).
**Not porting them *is* the thesis working.** Only two Tier-1 items were genuine gaps and both shipped
(#4 failed-load bail, #6 AV-info handling — see `qol-backlog.md`). Lesson: verify a fork's "fix" against
our code before porting; a patch that fixes *their* refactor is a no-op or a regression on ours.

## D20 — First measured baseline: ~6h on Game Boy, 408 MHz OPP floor (2026-07-01, on-device)
Measurement is unblocked: `current_now` is dead on the AXP2202, but `charge_counter` works, so drain over
a fixed window gives a real rate. First energy baseline: **~6h on Game Boy** (4% / 15 min). Confirmed the
**CPU OPP floor = 408 MHz** with no lower step — which settles a recurring design question: a sub-408
"sleep clock" is **impossible**, so schedutil already idles at the lowest hardware clock and there's
nothing lower to chase (kills QoL #2's premise on this SoC). Stock cap held at 1800; 2.0 GHz OC never
used. These are the first real numbers to validate future changes against — no more optimizing blind.

## D21 — FMIN floors stay at 600 for 16-bit systems: 408 pegs the core for zero thermal win (2026-07-01, on-device)
Tested Genesis (picodrive, Aladdin) with `MINARCH_FMIN=408000`: the governor sank cleanly to a 408
ceiling with no overruns — but at **102% CPU, fully saturated**, no idle time at all, and no measurable
temperature win over the 600 floor (36°C vs 37°C, within session drift; 600 runs 76% util with real
race-to-idle headroom). Saturated-at-min-clock is the exact anti-pattern D14 documented on PS1: no
C-state residency, fragile on heavy scenes, nothing gained. The shipped per-system floors (408 for
8-bit, 600 for 16-bit, 1008 for PS1) are already at the race-to-idle sweet spot — don't lower them
without new evidence.

**Field addendum (same day):** user-reported "serious slowdowns" in Contra (NES/fceumm) turned out to
be the governor **limit-cycling** at the FC floor: `408 overrun → 624 clean → sink → 408 overrun → …`
(visible in the FC log as alternating ceiling moves). Every re-probe of 408 = a burst of slow frames.
A floor must leave real idle headroom, not merely "usually hold" — fceumm's floor raised 408→600
(gambatte/GBC stays 408; it holds 54% util there). If a future game stutters periodically, check the
gov log for this oscillation signature first.

## D23 — The governor was blind to real slowdowns; fixed with period-based slip + failed-floor memory (2026-07-01)
Contra stayed slow at the 600 floor with **zero overruns logged** ("way better" pinned at 1008 = clock-
bound, yet the detector saw nothing). Two compounding blind spots, fixed in `api.c`/`governor.c`:
1. **The slip signal measured only pre-present work.** `frame_work_us` stops at `GFX_flip` entry, so
   `PLAT_flip`'s CPU cost (GL texture upload + PowerVR driver submission — expensive at low clocks)
   was invisible: work "under budget," vblank missed anyway. And the PowerVR stack **late-swaps**
   rather than snapping to 33ms, so the game floats at ~50-55fps (18-22ms periods). Fix: slip = frame
   PERIOD > core budget + ~6% (`GFX_setFrameBudget` tracks the core's real fps, incl. AV re-sync).
2. **The controller had no memory** — 4 clean ticks and it sank right back into the clock that just
   failed (600↔816 limit cycle, one slowdown burst per cycle). Fix: `fail_khz`/`fail_hold` — a ceiling
   that slips isn't re-probed for ~60s (`GOV_FAIL_HOLD`), then one probe is allowed (scene may have
   lightened). Unit tests extended pass (`make test-governor`).
Result: Contra rides a steady 816 ceiling (stock max 1800 — no OC), schedutil still dips to 600 in
light moments, temp unchanged (36-37°C), gameplay confirmed right. The thesis is "lowest clock that
HOLDS FRAME RATE" — a detector that can't see dropped frames silently optimizes the wrong half.

## D24 — Period-based slip detection was over-sensitive; the true signal is the core generation rate (2026-07-02)
Two clean automated sweeps (100%/95% battery, discharging, no USB — and the identical "dirty" run
that falsified the MTP-contamination theory) showed the D23 period detector false-slipping EVERY
system to its max ceiling at 60-70% CPU: the pipeline is bursty by design (audio-block pacing + GL
buffering), so a flawless 60fps average still contains >17ms frame gaps. Zelda "needed" 1008 by
period while an hour of validated play proved 408.
Redesign (`minarch.c` gov tick + `governor.h` GOV_SIGNAL_*):
- **SLIP (climb)** = core generation rate short of target: `cpu_double < core.fps × 0.975`
  (core.run iterations/sec from trackFPS — jitter-immune ground truth of game speed; rate window
  reset on menu exit to avoid a false drop).
- **BUSY (hold, don't sink)** = ≥25% of frames' pure work over budget — D14's protection against
  probing into saturation (audio-block noise overcounts work; that bias is protective).
- **SLACK (may sink)** = neither; fail-memory (D23) still bounds boundary re-probes.
Decisive sweep: GBC 45×408 `gen=59.6/59.7` (proven baseline restored), MD 600@75%, GBA 600@71%,
**supafaust holds full rate at 600 (131% CPU = multi-threaded across the quad — the saturation
scare was detector artifact; it may be the coolest SNES core)**. Known refinement: the BUSY hold
keeps NES/PS1 one OPP step above their proven minimums (1008 vs 816, 1800 vs 1416) — safe-direction
conservatism; tune only with BENCH telemetry data, not guesses.
Meta-lesson: three detector designs in one day, each falsified by measurement, until the signal
matched the thesis itself — measure "is the game running at full speed," not proxies for it.

## D25 — Upstream's `fceumm_sndquality = High` default cost NES ~400MHz AND crackled; Low restored, D21 evidence retracted (2026-07-02)
"Why is NES demanding?!" (user, correctly). Three-way BENCH A/B, Contra attract, 130s each:
| run | p50 work | lived at | budget misses | audio underruns |
|-----|----------|----------|---------------|-----------------|
| fceumm **High** (as shipped) | 9.3ms | 1008 | 60 | **76** |
| fceumm **Low** | 6.5ms | 600→408 | 0 | 10 |
| **QuickNES** (`5ae7551`, -O3/A53) | **2.5ms** | **408 flat** | 0 | 10 |
`fceumm_sndquality = High` ships in **stock MinUI's FC.pak default.cfg** — inherited by every fork;
the expensive SexyFilter DSP path burned ~400MHz of clock headroom and STILL underran audio 7×
more than Low. Nobody caught it because no other fork measures what NES costs. Fixed to Low in
skeleton `default.cfg`/`default-brick.cfg`.
**Retraction:** D21's "fceumm saturates at 408" data was collected under the hidden High regime —
FC floor restored to 408 (at Low, the A/B recorded clean 408 windows; the gen-rate detector +
fail-memory handle any climb). **QuickNES** measured 2.6× lighter than fceumm-Low and lives at the
OPP floor like gambatte; kept as a validated option (fceumm-Low stays default for mapper coverage —
swap only if a compat-vs-cost case emerges). Worth upstreaming the sndquality finding to MinUI.

## D26 — Option-cost audit of the remaining suspects: dithering + h_filter measured FREE, keep both (2026-07-02)
Same BENCH A/B harness, 130s runs: **PS1 `pcsx_rearmed_dithering`** enabled-vs-disabled = p50 9.0 vs
8.9ms, identical clock profile — the NEON GPU plugin dithers for free; keep the authentic look.
**supafaust `h_filter`** blend-vs-plain-512 = 8.6 vs 8.4ms — `phr256blend_auto512` only blends in
512-wide hires mode (rare); keep the core default. gambatte color-correction not tested (GBC already
runs 65%@408 — nothing to win). Audit tally: one conviction (D25, 400MHz), two acquittals, each
closed in ~10 min. The per-option A/B loop (guarded sweep + BENCH CSVs) is now the standard way to
answer "does this option cost anything" — measure, don't debate.

## D27 — Pillar 4/5 hardening: crash-safe saves shipped + 50-cycle deep-sleep soak passed (2026-07-02)
**Crash-safe saves** (`minarch.c` Crash_install/Crash_handler): on SIGSEGV/BUS/ILL/FPE/ABRT,
emergency-write the cached SRAM/RTC pointers using only async-signal-safe syscalls, atomic via
.tmp+rename (a mid-write death can't corrupt a good save), then re-raise. Validated on-device:
kill -SEGV on a live game → handler message → 32KB .sav written → clean crash → launcher recovered.
A core crash no longer costs the session's progress.
**Deep-sleep soak** (`tools/sleep-soak.sh`: RTC wakealarm + real `bin/suspend` choreography):
50 unattended suspend/resume cycles with a live game — 49 flawless 42s round-trips, game survived
all 50, 0 wake hangs; 1 cycle aborted suspend instantly (failed SAFE, awake — the runtime path
retries 3× for this case). 3% battery over the 47-min gauntlet; 26-30°C. **Default-on deep sleep
is now evidence-certified.** Known dev-only casualty: ~50 suspends can wedge wifi until reboot
(users don't run wifi; soak logs go to SD, not tmpfs, for this reason).

## D28 — Predictive sink gate replaces the busy-hold; NES recovered 600MHz of ceiling (2026-07-02)
The D24 busy-hold (25% of frames over budget → never sink) counted audio-BLOCKED frames as work and
held NES at 1008 / PS1 at 1800. Replacement (`gov_sink_target`/`gov_sink_fits`, unit-tested):
per-batch p95 of PURE work (audio-pacing wait subtracted), scaled to the next-lower clock
(work ∝ 1/clock); sink allowed only if predicted p95 fits **85% of the frame budget** — the 15%
idle headroom is D14's race-to-idle rule made quantitative. Mistakes stay bounded: the fps SLIP
signal climbs back and D23 fail-memory prevents cycling.
On-device: **Contra sinks 1008→792→576→408, gen 60.2/60.1 — full speed at the OPP floor**
(post-D25 NES is 8-bit-cheap and now runs like it). PS1 Tony Hawk: ceiling stays 1800 (attract's
FMV/3D spikes keep p95 high) but schedutil lives at 1416 with dips to 1008 — the D14 sweet spot
with burst headroom, arguably better than a hard cap. Note: the controller ladder is arithmetic
(1800−216=1584); the kernel quantizes ceilings to real OPPs, so 1584 ≡ the 1416 OPP effectively.

## D29 — NextUI PR mining: two real adopts, several verified non-applies (2026-07-02)
Mined LoveRetro/NextUI's PR queue (open+merged+closed) for shared-ancestry fixes. Adopted, both
validated on-device (3-cycle soak through the new path, 3/3 clean):
1. **Suspend-script hardening** (idea: NextUI #632): our `bin/suspend` ran a bare `echo mem` under
   `set -euo pipefail` — a failed suspend write aborted the script BEFORE the service-restore ran
   (radios/audio left torn down) and fed `PWR_deepSleep` a failure → spurious retry/power-off. Also
   guards the A133P quirk where the write returns nonzero despite a successful suspend (asleep ≥5s
   → treat as success). Likely explains the D27 soak's single 1s-abort anomaly.
2. **`RETRO_ENVIRONMENT_SHUTDOWN` handler** (idea: NextUI #699): env cmd 7 had no case, so cores
   with in-game quit menus (PRBoom, PICO-8) hung on quit. Now sets `quit = 1`.
Verified non-applies: picodrive `ARCH` (#636 — already falsified byte-identical here), rewind/
cheat/SRM-compression/resampler fixes (NextUI-only subsystems), governor stuck-boost class (#733 —
impossible here: our ceiling re-asserts every tick), white-point gamma LUT (#760 — feature, but
NOTED: the `/dev/disp` gamma ioctl WORKS on this kernel — a breadcrumb for the DE-scaler research).
Open question for the user: NextUI's #461 2s-resume-mute (alsactl restore) — chase only if heard.

## D30 — Full fork-archaeology campaign closed: 380 NextUI PRs + 811 MyMinUI commits triaged (2026-07-02)
Every finding verified against our tree before verdict (three tempting "fixes" would have actively
broken the software render path — #286 disables load-bearing GFX_resize/clearAll "because OpenGL").
**Adopted (5 total):** suspend-script hardening (#632), RETRO_ENVIRONMENT_SHUTDOWN handler (#699),
`/tmp/stay_awake`+`/tmp/stay_alive` suspend-inhibit locks (#756), msettings accessor null-guards
(#273 class — guarded at the source, all 8 accessors), supafaust thread affinity emu=0x3/ppu=0xc
(#161, documented in the core's own README; A/B on Aladdin: work within noise, pinned trended lower
clocks with zero excursions above 600 — kept; the claimed big win is Mode7/SuperFX, untested).
**Watch-items (symptom-tied, don't fix speculatively):** #461 2s-resume-mute (only if heard);
MyMinUI `74934b9a` Config_readOptions in SET_CORE_OPTIONS (only if a core drops saved options).
**Facts banked:** NextUI #300 independently converged on the 408 floor; Brick exposes
`/sys/class/motor/voltage` (variable haptics, 0.5-3.3V); the `/dev/disp` gamma-LUT ioctl WORKS on
this kernel (NextUI #760 — breadcrumb for DE-scaler research); MyMinUI's reliability fixes mostly
fix its own refactor (its portable wins were already extracted in the optimization sweep).
Method note: PR queues beat commit logs for this — they carry the discussion, the rejected
alternatives, and fixes for code both forks inherited. Zero's edge is verify-then-adopt with
on-device validation, which turned a rival's review queue into five shipped fixes in an afternoon.

## D22 — CPU core hotplug: exact break-even, closed (2026-07-01, on-device drain A/B)
Offlining cpu2/3 for a light workload (Genesis attract loop, 12-min `charge_counter` windows,
back-to-back same scene): 4 cores = 60 units, 2 cores = 60 units. Dead heat. `cpuidle` already
power-gates idle A53 cores, so hotplug only formalizes what the hardware does on its own — and with
keymon at 0 idle wakeups/sec the spare cores genuinely stay parked. No per-system hotplug bracket;
don't re-chase. (Break-even #3, after GPU-dark games and picodrive ARCH.)

## D31 — CPU Speed menu item hidden; the no-overclock stance reaffirmed (2026-07-03)
**The knob was dead:** since the closed-loop governor shipped, it re-asserts its ceiling every tick
(~0.5s), so the static CPU Speed pick (Powersave/Normal/Performance/Overclock) was overridden almost
immediately. A knob that does nothing is worse than no knob. Hidden via the cfg lock (`-minarch_cpu_speed`
in `system.cfg`/`system-brick.cfg` — zero code), and the seven inert per-pak `minarch_cpu_speed` relics
removed. The dev escape hatch remains `GOV_DISABLE=1` (D9). Considered and rejected: adding a "Smart
Variable" choice — the governor IS smart-variable, always, for every game; the fix was making the UI
stop pretending otherwise.
**Overclock stance (user asked "would there ever be a reason?"):** NO — reaffirmed, with reasoning:
1. Every "needs more clock" case this project has ever hit turned out to be a BUG, not a clock
   shortage (Contra = upstream sndquality config, D25; SNES "saturation" = detector artifact, D24).
   "Needs overclock" is a debugging smell, not a requirement.
2. No documented title slips at the 1800 stock max. Building OC support for a hypothetical violates
   the lean rule.
3. If such a title ever appears, the escalation ladder is: core option audit → alternate core →
   accept it's a bad fit for the device. The 2.0GHz OPP stays untouched — "never overclocks" is in
   the README as a product promise, and D14's race-to-idle work shows raw clock is rarely the answer
   anyway.

## D32 — Smart Pro fully validated: the second device now has the same evidence file as the first (2026-07-03)
First-ever instrumented session on Smart Pro hardware (via our own shipped dropbear — the device
firmware has no SSH server; the static build segfaulted, the dynamic build shipped). Findings:
- **Governor sweep: PASS, numbers rhyme with the Brick** — GBC 408@65%, NES ~816@100%, SNES 600@140%
  (multi-threaded), MD/GBA 600, PS1 hunting 1008-1584 with the demo's varying load exactly as the
  closed loop should. Panel runs ~61Hz vs the Brick's 60.8; the generation-rate detector is
  indifferent, as designed.
- **GPU-dark menu: UNGATED — works on both devices.** The Smart Pro "black menu" that motivated the
  gate was the model-cache misdetection (D-note 2026-07-02), not the fb path: PLAT_flipFB is
  geometry-agnostic (runtime vinfo/stride), fb verified 1280x720/5120 pixel-perfect by screenshot
  WITH the GPU suspended. Gate removed; the earlier gate was a misdiagnosis bandage.
- **Menu layout: upstream shipped the Smart Pro an 80px inset** (PADDING 40 vs the Brick's 5) and
  8 rows tuned to it — the "too much padding" report. Now PADDING 10 (20px ring) + 10 rows,
  fb-screenshot verified, user-approved.
- **Deep-sleep certification: 50 cycles, 0 wake-hangs**, game survived all 50, 2 benign insta-abort
  entries (same safe class as the Brick's single one; runtime retries cover it). 30-33°C, ~2%/hour
  while cycling. Default-on deep sleep is now evidence-backed on BOTH devices.
Remaining (user thumb-tests): analog sticks in a PS1 title, FN mute switch behavior.

## D33 — Smart Pro audio saga: stock had it right; the bug was elsewhere (2026-07-03)
User report: "volume doesn't work at all" on the Smart Pro (+ FN does nothing + aspect wrong).
Diagnosis wandered through two WRONG fixes before the ear tests settled it:
- WRONG #1: "DAC restore should be a percent" — the SP DAC range runs 0-255, but 255 = +72dB of
  digital GAIN (blown-out audio, ear-verified). Raw 160 IS the 0dB reference on BOTH devices.
- WRONG #2: "digital volume direction is normal on the SP per its dB table" — ear test showed
  volume-up got quieter. The control is attenuation-coded (reversed) on BOTH devices.
- The REAL story: the card's saved volume was 0 (silent boot state) + keymon had been killed by a
  deploy and never restarted (launch.sh starts it once per boot — remember to restart it manually
  after killall). Stock/NextUI semantics were correct all along and are now restored verbatim,
  with comments warning future readers off both traps. Fixes that DID survive: proper sh redirects
  (">/dev/null 2>&1", not the ash-mangled "&>"), Aspect default in system.cfg (non-brick file was
  missed when the brick one was set), SP menu layout (D32), FN mute confirmed handled natively by
  trimui_inputd (nothing of ours in the path; gpio243 is NOT the FN switch on the SP).
Lesson enshrined: dB tables suggest; ears verify. Trust the fork lineage (stock == NextUI == ours
now) over a clever reading of sysfs.

## D34 — Smart Pro-specific rails: all probed, all closed (2026-07-04)
Recon of hardware the Brick lacks, looking for idle waste. Verdicts, all on-device:
- **Analog stick power rails (gpio110/114): EXACT drain tie** (200 charge units/25min with rails
  on AND off, menu idle). No win exists; rails stay stock-on. Nobody in the scene ever measured
  this — now it's measured. Don't re-chase.
- **HDMI: the RK628 bridge is devicetree-only** — never instantiated on I2C, no driver bound,
  nothing to power down (same class as the Brick's DRAM rail probe). Even NextUI's GetHDMI() is
  a hardcoded `return 0`.
- **trimui_inputd: event-driven at idle** (0 jiffies over both 25-min windows) — the "stick
  sampling cost" concern was unfounded.
Conclusion: the Smart Pro has no device-specific waste; its only real deltas vs the Brick are
the panel scanout (no GPU-dark, D-logged) and the DAC range (D33). Remaining SP data gap:
its own battery baseline (the 7.5h figure is Brick-measured).

## D35 — Dynamic rate control ships: sync stutter fixed by feedback, not measurement (2026-07-04)
The classic MinUI stutter (one duplicated frame every ~1.3s) is a clock mismatch: cores generate
60.0, the present path runs faster. Fix = retune the audio-paced core speed to the display, the
RetroArch-proven idea, adapted to MinUI's audio-blocking architecture as a FEEDBACK controller:
audio blocked during the window -> below the present rate, +150ppm; never blocked -> vsync is
binding, -150ppm. Equilibrium = the true present rate, self-tracking, no constants to trust.
Two attempts documented: (1) measuring flip intervals FAILED (the 60.0 pacer contaminates the
measurement — you measure the system's cadence, not the panel's); (2) the controller cannot be
fooled by definition. And it promptly proved the point: the Brick's LCD advertises 60.8Hz but the
GLES present path actually gates at ~60.2 — a wrong constant we WOULD have shipped. Cost at lock:
+0.33% speed, +6 cents pitch (imperceptible). Guards: ~60fps cores + strict vsync only, FF/menu
freeze it, heavy games self-disable (ratchet to 0 = stock), ZERO_NO_DRC kill switch. Foundation:
the D-resampler (linear interpolation, same commit series) — nearest-neighbor would have turned
the ppm adjustments into zipper noise. User-verified on Sonic 2: no stutter, no tears.
Pillar 3 (tear-free, stutter-free, drift-free pacing) is complete.

## D36 — Latency: swap chain shrunk to 2 buffers via driver hint, fence not needed (2026-07-04)
The PowerVR present queue held ~3 frames of input latency. Probed the driver before writing code:
libpvrNULL_WSEGL honors NULLWS_BUFFERS_COUNT (validated range starts at 2). setenv in minarch main
= one frame (~16ms) less input lag for zero CPU/heat — no glFinish/fence needed (that path risked
spin-waiting against race-to-idle and stays unbuilt). Verified on-device: governor, DRC lock, and
temps unchanged; user-approved feel on Sonic 2. This closes the NextUI-claims triage: resampling
(linear, D-resampler), sync stutter (D35 feedback DRC), latency (this) — all three shipped as
measured, lean adaptations instead of an engine rebuild.

## D37 — v1.1 complete: SP calibrated by the shipping tool; first production run caught two gen_table bugs (2026-07-05)
The Smart Pro ran the full Tune Voltage flow as its first real user: pitch -> disclaimer -> 90-min
campaign -> green check. Its map: 1800@1037.5, 1608@950, 1416@887.5, 1200@812.5 (all stress-fail
detections, no crash-reboots needed); gaming range never cracked at the 762.5 floor. Margin 125mV
(vs the Brick 137.5 — near-twin silicon, Brick slightly luckier). Dogfooding immediately paid:
(1) gen_table shipped the RAW tested floor for no-cliff OPPs (zero guardband on the gaming range,
the OPPs games actually use); now floor+GUARD, matching the cliff philosophy. (2) the margin
parser read awk field 4 ("stock", the word) instead of 5 (the number) — the tool would have
displayed "-138% less CPU power". Fixed + arithmetic hardened against non-numeric parses.
Validation methodology settled: pinned-clock A/B with PROOF-OF-HELD rail sampling (two earlier
attempts invalidated themselves — kernel re-stock + thermal throttle at 1800); clean result
@1416: stock +11C vs undervolt +8C for identical 60s stress = ~27% less heat, consistent with
the V^2 prediction (~19% for that pre-envelope row). D51 supersedes this as a production
claim: the corrected ceiling envelope uses 1075mV at 1800MHz, about 18%.
WoWLAN probed: impossible (wlan0 has no wakeup attribute); dev answer = the disable-deep-sleep
flag; "summonable sleep" (RTC-heartbeat wake windows) designed but unbuilt.

## D38 — The boot-loop incident: a never-booted minui shipped to both devices at once (2026-07-05)
The undervolt engine (platform.c) compiles into BOTH minarch and minui. For days the build
pipeline shipped a STALE pre-uv minui (77624 bytes) in every zip while minarch carried the
new code — so all testing exercised the new engine only in games. The first build containing
the new minui (86696 bytes) reached both devices in the same hour (live push + staged zips)
and dies in GFX_init before drawing a pixel — both devices boot-looped. Recovery: proven
minui restored via card; rescue asset -6 = full v1.1 system + proven menu binary, then
hardware-certified on BOTH devices through the real updater path. Root cause of the GFX_init
death: UNKNOWN — autopsy owed before ANY rebuilt minui ships. Policy from tonight:
(1) a binary's first boot happens on ONE device, with eyes on the screen;
(2) every device file push gets a receiving-end md5;
(3) the menu never needed the uv code — consider a compile guard excluding it permanently.
Haptic power cue reverted pending the autopsy (likely an innocent passenger on the doomed
binary; re-add cleanly after root cause).

## D39 — Boot-loop root cause FOUND + fixed: regulator sysfs read at early cold boot panics the BSP kernel (2026-07-05)
Panic-proof breadcrumbs (O_SYNC per-line file writes surviving kernel panics) + a self-healing
two-boot diag harness (auto.sh restores the proven binary on the boot after a diag run) cornered
it in four automated rounds: minui init all succeeds; the panic fires inside uv_init's DECODE
GATE — specifically the /sys/class/regulator scan cross-checking the PMIC voltage — when run
seconds into a cold boot, while the kernel power subsystem is still settling. Explains every
symptom: menu dies (runs at boot), minarch never dies (launches minutes later), warm respawns
fine (kernel settled), both devices identical (same BSP). TWO fixes: (1) the uv engine compiles
ONLY into minarch (-DZERO_UV_ENGINE; the menu carried ~9KB of engine it never used); (2) minarch
defers uv arming until 30s uptime (auto-resume can launch a game straight from boot into the
same window; uv_fd stays -1 so the governor tick retries until armed). Verified: fixed minui
cold-boots to menu (77728 bytes = proven size + the haptic cue); uv still arms in games
(hold thread @ 850mV observed post-fix). ALSO fixed forever: the stale-build trap that shipped
a days-old minui in every zip (D38) — the workspace makefile now cleans minui/minarch before
every build. The two incidents compound one lesson: the menu binary is boot-path code and gets
boot-path rigor.

## D40 — GPU clock cap: probed, all safe knobs absent, SHELVED (2026-07-05)
Mid-PS1 probe showed the GPU pinned at its top OPP (702MHz @ 1100mV; ladder 233@950 /
350@950 / 702@1100, driver dvfs:0 = dynamic scaling off) to do one blit per frame. Every
runtime control probed and dead: /sys/class/devfreq EMPTY (framework not exposed);
scenectrl/command = a vendor BOOST hint (useless at max); pvrsrvkm module params = stock IMG
plumbing, no freq knob; debugfs clk writes REJECTED (kernel lacks CLOCK_ALLOW_WRITE_DEBUGFS).
Remaining paths = raw CCU MMIO pokes (live PLL glitching = GPU hangs) or DT surgery (boot
flash — same risk class as the declined DTB undervolt). Win is also bounded smaller than the
702MHz headline: the GPU-dark-games A/B (GLES vs software scale = exact break-even) plus
EnableRDPowerIsland=2 indicate per-frame power-islanding already recovers much of the waste.
Risk >> bounded reward -> shelved beside the DE scaler. Same probe validated THPS2 governor
behavior as CORRECT: it sank 1800->1368, the game dropped to 48/60, it recovered and held —
with schedutil duty-cycling 1416<->1800 beneath the ceiling at 33C.

## D41 — PS1 battery measured + the fuel gauge caught distorting by charge region (2026-07-06)
Three-window drain campaign (THPS2 @95-80%: 300 units/h; Zelda DX @59-36%: 460/h; THPS2 again
@35-21%: 560/h — all dim brightness, discharging, game verified alive per sample). Two findings:
(1) the axp2202 gauge's units inflate ~85% from full to near-empty for the SAME true load
(voltage sag explains only ~14%) — single-window extrapolations are unreliable on this hardware;
all future drain claims come from full drains or adjacent windows. (2) The honest PS1 number:
interpolating THPS2 to Zelda's region gives PS1 = GB + ~3-15% — after the governor + undervolt,
the PANEL dominates the power budget and PlayStation costs about a Game Boy. Publishable: GB
~7.5h -> PS1 ~6.5-7h (dim). The earlier single-window "~10h PS1" figure is retracted as
top-region gauge flattery. Method note: attract/demo modes make honest unattended loads;
drain scripts must quit the game at the end (an unattended THPS2 kept running 2.7h post-test).

## D42 — Fast-forward retargets the governor (2026-07-07)
A Reddit question ("how does auto clock work in FF?") exposed a real gap: the governor only
raises on gen<target, and FF generates ABOVE target by definition — so FF ran clock-starved at
the settled floor (measured: Zelda DX 2.2x of the 4x cap at 408). Fix is one idea: FF is not an
exception, it is a different target — gov_target_fps = core.fps x (max_ff_speed+1); the loop
then finds the lowest clock that holds THAT. No sinking while FF is held (work measurement is
unreliable during skipped presentation). Measured: full 4x at 1008MHz/32C, clean return to the
408 floor on release. Cool Pokemon grinding, no pinned max.

## D43 — Thread-aware governor + mailbox threaded video (2026-07-07)
Stock MinUI ships core/render threading hidden as "Prioritize Audio" (double-locked away on
tg5040: system.cfg AND PS.pak). Its handoff was measured broken: main held core_mx through the
vsync wait, signals were lossy, the condvar was re-initialized per frame. Rebuilt as a
triple-buffer mailbox (core swaps under a brief lock, latest wins, main presents outside the
lock) + drift-free core cadence (bursty core.run reads as "behind" to pcsx's auto-frameskip:
15 real + 46 skipped frames/sec, in BOTH modes — that ratio is the game's internal render rate,
not a bug) + the governor judges the CORE thread's window utilization (per-frame budgets
misread internally-low-fps PSX games; util_next <= 0.85 gates the sink). DRC ppm is honored by
the core pacer so the sync-stutter fix survives threading. Validated: ceiling breathes
1008<->1440 with demo scenes at 32C, full gauntlet green (persisted-ON clean quit, FF round
trip, menu park/resume, sleep/wake with zero gov moves during sleep).
Audit trail: three passes + two independent reviewers = 15 findings, all fixed — headline
catches: startup thread creation skipped the liveness flag (clean exit = dlclose SIGSEGV,
caught only because the gauntlet tested the PERSISTED path, not just runtime toggling), and
the debug HUD's new "THR" label indexed NULL font entries (T and R glyphs never existed —
found by core-dump autopsy, fixed with pixel art). blitBitmapText also gained hard clipping:
its unclipped border writes were absorbed for years by over-allocated core buffers and
segfaulted on the exact-size mailbox buffer.
Option renamed conceptually (still "Prioritize Audio" in UI pending rename decision), unhidden
for PS1, still hidden for SUPA (supafaust pins its own threads). Default Off until hands-on +
gameplay floor A/B decide promotion.

## D44 — Auto-threading ships in v1.3 (2026-07-08; superseded by D51)
Dan's call: no per-system threading list, no visible option ("I'd hate to give an option then
take it away") — the machine decides, same charter as the clock. Implemented as measure/decide/
remember: launch single-threaded (safe for any core incl. sideloaded), trial threading when the
settled ceiling shows headroom pressure (>=1008 at a 60s check; floor-dwellers re-arm and never
trial), commit only if the ceiling verifiably sinks a step (slips raise the ceiling, so
instability self-fails the trial), persist the verdict in a per-game sidecar (game cfgs get
rewritten by the options menu). Explicit user cfg wins and disables auto. Validated on-device,
all five cells: BR2 honest-revert (its bottleneck needs 1800 regardless — also disproves the
"v1.2 runs BR2 worse" report on stock volts: 60/60 at 1800/35C mid-fight), DKC commit
(1200 -> 768 in trial, boots threaded at 600 thereafter), Zelda floor-dweller never trials,
both verdict polarities honored on relaunch. Threshold 1008 provisional pending the full
benchmark matrix.

## D45 — The smoothness dig: DRC was dormant in production (2026-07-08)
Dan's feel report ("threaded THPS not quite as smooth") triggered an instrumentation campaign
that went through THREE wrong sensors (waits!=dups: main normally waits every frame; flip
intervals: blind to internally-low-fps content AND to the panel beat; flip-block time: queued
swapchains always block) before unearthing the real finding: **DRC — the v1.1 sync-stutter
fix — has been ineligible in production the whole time.** Its gate required VSYNC_STRICT;
the tg5040 system.cfg locks prevent_tearing=Lenient. Both threading modes had the ~1.3s
panel-beat dup; threading was never a smoothness regression. Fix shipped: eligibility accepts
any vsync!=OFF (Lenient vsyncs every frame while the game holds rate = DRC's regime).
STILL OPEN: (1) on-device convergence verification of the revived single-thread DRC (needs a
ppm telemetry line; the only current print fires once at +6000ppm); (2) threaded-mode panel
lock — the correct sensor is a long-window precise flip-rate measurement (60.0 vs 60.8
distinguishable over ~10s; push ppm up until the flip rate plateaus at the panel ceiling =
locked). Both queued for a fresh session. New permanent instrumentation shipped along the
way: HUD D/S/U smoothness counters + per-minute thr-stats log lines in threaded mode.
Also today: live gameplay validation via forged-input navigation (Tony Hawk driven into a
real Hangar run by synthetic button presses; true-60fps delivery measured 0 dups / 0 skips /
0 underruns per minute — DELIVERY is clean; the panel beat is the remaining cosmetic item,
now equally present-or-absent in both modes pending the revival verification).

## D46 — Codex review round + panel-lock convergence (2026-07-08, late)
Dan ran the branch through Codex: 7 findings, 6 real, all fixed same-night. Headline: config
load was arming toggle_thread while thread_video was still false — persisted-On booted
threaded then tore itself down on the first main-loop pass. THAT was the unsolved ON-path
phantom (BR2 Threading=On death). Regression-proven: persisted-On now boots 11 threads and
holds. Also fixed: park_core() mandatory before menu/hdmi core access (500ms, logged), FF
None retargets to max (was floor-starved), trials abort on menu/FF interruption, On-Off-Auto
cycling cancels stale toggles, legacy minarch_thread_video honored as alias. Codex's
architecture note (replace thread_video/was_threaded/toggle_thread booleans with an explicit
lifecycle state machine) = the v1.4 refactor.
Panel-lock v2 (long-window flip-rate hill-climb, 1000ppm stride): converged in ~1 min and
held (ppm=850, dups=0, skips=0, underruns=0 across 3 min of THPS). Caveat: locked below the
panel's nominal 60.8 figure — either the swapchain drain differs from scanout or the beat is
not fully closed; instruments cannot distinguish, human eyes next session.
Bench honesty note: unattended benchmark arms ran with the 30s idle DIM active (both arms
equally — comparisons stand; absolute cc figures are dim-screen values).
Review roster for this feature, final: 3 self-audits, fork adversary, blind reviewer, a
16-arm benchmark campaign, Dan's ears (3 real bugs), Codex (6 real bugs). Every reviewer
found something all the others missed.

## D47 — The BR2 audio-chop investigation: a hardware-class boundary (2026-07-08, late)
Dan's ears reopened the case the counters had closed. Systematic exoneration ladder, each arm
measured on the exact logo->demo sequence (underruns): governor (30 at PINNED 1800 — not
clocks), revived DRC (chop survived the revert — not DRC; but the revival DID chop PS1
separately and was reverted, see D46), ring capacity 5->12 frames (33 — not buffering),
DAC prefill gate at 40% (23 — kept: right on principle, adapted from NextUI), pcsx Threaded
SPU (25 — not SPU contention). Invariance across every lever = structural: telemetry shows
42-60ms MDEC decode frames; during each, audio production halts beyond what any ring rides.
CONCLUSION: BR2's non-interactive sections exceed the A133P's stock-clock realtime capability
in pcsx. Gameplay is measured-flawless (60/60 fights, zero underruns). Others cover this class
with the 2GHz overclock; we do not, by charter (reaffirmed by Dan mid-investigation). The
original user report is hereby explained: their NextUI comparison ran Performance=2000.
Fixes kept from the dig: audio prefill gate (real, principled), audio-ring capacity note,
per-minute drc/thr telemetry. The reporter reply: gameplay receipts + the honest boundary.

## D47 addendum — replication closes it (2026-07-08, later still)
Dan rejected the first closure ("still sounds like shit") — correctly: the tuning sweep had
not run. It ran: psxclock=50+lighting-off scored 11 (hope!), psxclock=45 scored 30, and the
50-replicate scored 30. Full series: 30/23/33/25/11/30/30 = ~27±7, one lucky outlier, seven
configurations. NOTHING moves it. The MDEC-section boundary is now REPLICATED, not asserted.
Methodology lesson recorded: single short-sequence runs carry ±7 noise — the 11 fooled us for
one arm; conclusions need replicates (the 8-min benchmark pairs are long enough to be stable;
3-min sequence probes are not). BR2 final state: gameplay flawless (multi-day receipts),
non-interactive MDEC sections chop ~10 gaps/min on ANY stock-clock configuration; the only
cure is the 2GHz overclock, declined by charter, twice, with eyes open.

## D48 — D47 overturned: the "hardware boundary" was four software layers (2026-07-09)
Codex's profile-first roadmap cracked what seven invariant configurations couldn't: the MDEC
profiler split the 42-60ms frames into rl2blk+idct (~80ms/2s) vs yuv2rgb (~115ms/2s) and the
split counters caught BR2 decoding EXCLUSIVELY on the 24bpp path (blocks15=0) — the first
NEON port (yuv2rgb15) was dead code and only the counters could have said so. Four fixes,
each measured on-device, all at stock 1800:
(1) NEON yuv2rgb24 — 115→50ms/2s window; attract underruns 27±7/run → ~0-1/11min (the D47
    "boundary" itself). Ships in patches/pcsx_rearmed.patch, fresh-clone-proven.
(2) Crisp scaler's fixed 4x NN prescale made 480i menus into 2048x1920 GPU render targets
    (~1GB/s fill on the GE8300) — present blocked, machine slowed, CPU idle. Now: smallest
    integer prescale that reaches the panel (2x for 480-line; 240p unchanged at 4x).
(3) Governor limit-cycled on heavy screens (sink into a known-bad ceiling every FAIL_HOLD
    expiry = audible collapse ~every 60s). Now: repeat-offender holds escalate 60s→2m→4m→8m
    and a slip that survives one climb step bursts straight to f_max (race-to-idle: brief
    over-provisioning is inaudible; a crawling climb is not). Harness green.
(4) THE decisive layer: pcsx's async GPU thread (upstream default-on for multicore) —
    gpu_async's scanout-sync handshake serialized emu<->gpu threads on 480i screens (both
    half-idle, gen 41/60 at pinned max; raw work = 86% of ONE core). Config-only fix:
    pcsx_rearmed_gpu_thread_rendering=disabled, now the PS.pak default on both devices.
    Fights: HUD-verified 60/60 @1800/39C.
The no-OC charter survives with arithmetic teeth: the 2GHz OC is +11% against a 46% deficit —
NextUI/CrossMix users running this game overclocked are still degraded on these screens and
NEITHER fork touches any of the four causes (both ship async-GPU-on + brute-force clock).
Codex's speculative gpu_async scanout patch was reviewed and unwound (dormant once the thread
is off; preserved in .notes/upstream/ as an upstream PR candidate). Threading verdicts learned
under the old baseline are void — PS sidecars cleared, PS1 bench rows re-run before v1.3.
Lesson for the record: D47's replication was sound but its conclusion over-reached — we
replicated the SYMPTOM's invariance across knobs we had, not the absence of causes we hadn't
found. "Hardware boundary" claims need a profile, not just an exoneration ladder.

## D48 addendum — the fifth layer, and Dan's sign-off (2026-07-09, morning)
Dan's fresh ears found the residue the fixed stack still carried: "improved, still crunchy" —
and the HUD caught it live at 1008MHz/52-per-60 on character select. The crunch was the
GOVERNOR'S PROBE COST: sink to a too-low ceiling, several audible ticks of stepwise recovery,
repeat at every fail-hold expiry. Two refinements shipped (cbdec065, harness green):
(1) a slip arriving within ~8 ticks of a sink is CAUSED by that sink — restore the pre-sink
ceiling in one tick (thermal sinks deliberately excluded: temp always wins);
(2) GOV_SIGNAL_BIGSLIP (gen >=10% under target) jumps straight to f_max on the first tick.
Validation, 75s parked on char select: probe ladder 1584/1368/1152 all held 60/60 (the
GPU-thread fix lowered this screen's true floor from ~1584 to ~1152), the 1008 probe slipped
to 52.4, signal=3 recovered in ONE transition, ZERO ALSA underruns across the window
including the collapse — the ring cushion rode the entire dip. Dan: "Sounds pretty good!"
BR2 CLOSED at stock clocks, 35-40C. The Phase-3 480i render-skip was never needed.
Watch what happened in that log: the governor learned the screen's floor by touching it
once, briefly, inaudibly — the closed-loop thesis in one trace. Also caught during deploy:
per-game cfgs snapshot ALL core options at save time, so any pre-v1.3 saved PS game cfg pins
gpu_thread_rendering=auto forever — release notes must tell users to re-save or reset
per-game settings on PS titles (or minarch grows a migration; lean answer TBD).

## D48 second addendum — scene-change burst + Crisp restored (2026-07-09)
The last residue, ear-caught: brief crunch at TRANSITIONS (title->demo, VS card). Cause:
scene changes land on whatever clock the governor had settled for the previous scene; the
climb happened after the slip. Fix (35d941c7): gov_burst() — a video-mode/geometry switch is
an early-warning bell that fires BEFORE the new scene's cost, so the ceiling jumps to f_max
at the announcement and the sink ladder re-finds the floor afterward. Event-driven, no
polling. Hooked at the selectScaler trigger in minarch (fires only on real source-size change).
Crisp A/B: PASSED both judges — with the minimal-prescale fix, Crisp == Soft on the worst
480i screens (0 underruns/90s, same probe ladder, floor 1152) and the look was approved.
Crisp stays the shipped default; the Soft diagnostic line removed from the device cfg.
Ear-verified transitions clean. The v1.3 candidate stack is complete.

## D48 third addendum — SP bring-up: two more layers, both devices certified (2026-07-09)
The SP sounded "very crunchy" on the same screens the Brick had just passed. Two real causes:
(1) THE CFG-SHADOW TRAP BIT AGAIN, second device in hours: the SP console minarch.cfg
(written when sharpness was changed in its menu) snapshotted gpu_thread_rendering=auto,
silently overriding the new pak default — the GPU thread measured 51% busy while "disabled".
The v1.3 updater MUST ship a one-time cfg migration sweep (auto->disabled across saved PS
cfgs); release-notes-only was proven insufficient by our own two devices.
(2) SP-only supersample blowup: selectScaler oversized dst = MAX(ceil-cover) picked scale 3
for 512x480 on the 1280x720 panel -> a 2048x1440 padded dst the CPU scales into and uploads
EVERY frame (~3x the Brick cost for the same screen). Fix (045d04af): cap the supersample
at 2x panel area — every pre-existing Brick/SP case unchanged, only pathological combos
shrink (SP 480i: scale 3->2 = 1024x960). Upstream had this cap commented out as a TODO.
Also fixed in the same commit: GOV_SIGNAL_BIGSLIP now outranks the probe-undo restore (a
deep deficit restored to a too-low pre-sink ceiling paid two ticks; SP log caught it).
Auto-threading sidecars written under the broken baseline were cleared again — trials only
count when the environment they judged is the environment that ships.
Result: GPU thread verified dead on SP (0 jiffies), ear verdict "sounds way better."
BOTH devices now run the identical ear-certified v1.3 candidate.

## D49 — The hardcore regression campaign: five governor bugs, one myth, all floors (2026-07-09)
Dan called for hardcore testing after the BR2 stack landed; the grinder paid for itself.
GOVERNOR (all fixed same-day, each with a synthetic-harness regression test):
(1) escalating fail-hold; (2) burst-to-max on persistent slip; (3) fail memory must only
arm BELOW f_max (boot slips at max banned all sinking — the GBC 1008-pin, found by gate
telemetry showing signal=SLACK/p95 7.7ms with a frozen ceiling); (4) bursts only on TRUE
size changes (same-size SET_GEOMETRY resyncs re-fired selectScaler); (5) BUSY no longer
erases slack progress (sporadic ~20ms stall windows starved the 4-consecutive-slack rule).
Verdict after fixes, cross-device: GBA/FC/SUPA/MD at-or-below historic floors, PS1 cruising
1008 with correct scene bursts, GBC honestly holding ~1008 (gen craters to 20.7 at 408 —
the +2ms-vs-07-03 scene-cost audit is filed, it is NOT a governor defect).
THE SLEEP "CRASHES" WERE A MYTH: every mid-campaign reboot traced to api.c's designed
fallback (idle 2min -> deep sleep; 3 failed suspends OR the disable-deep-sleep flag ->
clean PWR_powerOff). The flag literally guarantees poweroff-after-idle — the Deep Sleep
tool should say so (task filed). Unattended harnesses need input pokes (L3; NOT L2 — L2
toggles FF and poisoned one run's floors).
THPS2 IN-LEVEL A/B (automated level-runner, recorded input sequence): threading Off vs On
both settle at the 1008 bracket floor, 60/60, 0 underruns. The GPU-thread-off baseline
moved the single-thread gameplay floor from ~1584 (thread-campaign estimate) to 1008 —
PS1 frontend threading is now moot for this class; its value concentrates on SuperFX SNES.
15BPP MDEC HUNT: probe core over the full 44-game PS library — every FMV that decoded
(BR2, Blood Omen, SotN, Wipeout XL at 14k blocks/2s) is 24bpp; zero 15bpp users found.
Ship decision: yuv2rgb15 routed back to upstream scalar (d7332124) — unverified vector
code does not ship hot; NEON15 returns if a verified specimen appears.
Reusable harness artifacts from the campaign: single-arm floor runner, keep-awake poker
daemon, and the visually-verified level-runner (press -> fb-capture -> confirm -> record).

## D50 — The floor brownout: undervolt vs light load, caught by variety testing (2026-07-09)
Every "GBC crash" in the campaign was one bug: a calibrated-undervolt device REBOOTS within
minutes when a light game dwells at the 408 floor. Dr. Mario never triggered it (its attract
scene pins ~1008); Donkey Kong sinks to 408 and died twice, heartbeat-documented (final
words: game=1 cur=408000, then power loss). Controlled A/B/A on the same scene:
UV on -> dead in ~2.5 min; ZERO_NO_UV=1 -> 12 min clean; UV on + floor guard -> 12 min clean.
ROOT CAUSE (physics, consistent with all data): the P2 calibration proved 762.5mV under
STRESS; a game idling at the floor puts the TCS4838 buck into light-load/PFM mode where the
same undervolted rail is not stable. Stress-proof != idle-proof — a calibration-methodology
gap, now recorded.
FIX (8c02bd31): PLAT_setCPUVoltForCeil stands down at or below an 816MHz ceiling. Idle
current at the floor is tiny (the delta saved uW), the measured UV wins live at the high
OPPs, so the guard costs ~nothing. Future calibrations must add idle-dwell arms per OPP.
Exposure: opt-in feature (calibrated devices only) — but OUR two devices are exactly that,
and any Tune Voltage user would have hit it. Ship-blocker caught before ship.
Credit where due: Dan's "test different games" call found in one afternoon what the
first-rom sweep design would never have hit.
Also shipped same evening: Stay Awake dev tool (workspace/tg5040/dev-tools/, never
packaged) — blocks all autosleep + WiFi power-save via the existing /tmp/stay_awake flag,
reboot-persistent; ends the harness sleep-roulette documented in D49. Codex audit round 2
verified NEON MDEC scalar-equivalence independently and yielded 5 fixes (0b0c76a5): hard
1.8GHz choke clamp, unconditional uv restore, clean-slate auto-thread trials, watchdog-gated
calibration, full-chain make targets; C11-atomics telemetry hardening deferred to v1.4
deliberately (post-soak sync rewrites invalidate certification).

## D51 — v1.3 release audit: frontend threading deferred; UV publication hardened (2026-07-11)
The final whole-branch audit supersedes D44's ship decision. The frontend thread invokes
scaler/SDL renderer mutation and governor bursts from the core callback while the main thread
presents and ticks the same state. Those are real ownership/data races, and no tested library
title needs the path after the PS1 GPU-thread fix (THPS2 was 1008 MHz either way, with the
threaded arm slightly warmer). v1.3 compiles frontend threading unavailable on tg5040, forces
legacy On/Auto configs to Off, and hides the option. The dormant implementation remains for a
future ownership redesign; core-internal worker threads are unaffected.

The same audit made calibration data fail closed: campaigns bind chip+model before the first
test and verify them on every resume; OPP pinning is ordered and read back; crash breadcrumbs,
stock rows, and exactly one numeric verdict per OPP are required; both VSEL writes require
readback; and table.conf publishes last only after eight validated rows. The generator now caps
each row at measured stock and emits the non-decreasing ceiling envelope. From the preserved
2026-07-11 log this means a 25 mV minimum applied high-OPP reduction and 112.5 mV at 1800 MHz
(about 18% CPU-rail dynamic power), distinct from the 75 mV minimum raw cliff headroom.

The post-audit verification pass found two more fail-closed requirements. Calibration now has
an atomic single-instance lock, and `DONE floor` requires either stock already at the floor or
a successful stress round there; a refused uvtool write or floor stress failure cannot become
a publishable success. Release builds also re-check every non-core pin, verify each core's
tracked source delta exactly equals its declared patches, and clean-rebuild all core outputs.
This prevents stale marker files or stale `.so` files from disagreeing with `commits.txt`.

## D52 — v1.3 disables the feature it was named after (2026-07-11)
The branch was born `feat/thread-aware-governor`; frontend multithreading was the
original thesis. The trial machinery built to prove it instead proved the workload was
the problem: once the FMV decoder went NEON and the serializing async-GPU thread was
turned off, one core covers the tested library at stock clocks (THPS2 threaded-vs-single
A/B: tie at 1008 MHz). The release audit then found the mailbox implementation mutates
renderer state across threads under `-O3 -flto` without a sound memory model. Decision:
ship v1.3 with `ZERO_DISABLE_FRONTEND_THREADING` (option locked Off, machinery
unreachable) — a whole class of latent races removed at no measured cost *on the PS1
titles that motivated the branch* (THPS2 tie; a matched BR2 A/B on the release binary:
both arms ~1800, threaded ran 3°C warmer). The honest cost is on SNES/supafaust, where
the receipts show threading was a real efficiency win: DKC mean 747→600 MHz with coulomb
delta 90→30, Yoshi (SP) mean 1212→741 MHz (docs/bench/2026-07-08-snes-*). That measured
opportunity is deferred to — and is the primary motivation for — the v1.4 thread-ownership
redesign, not denied. Re-enable only after that redesign. The legacy `minarch_thread_video`
migration still parses safely; it now lands on the locked-Off option. Emulator cores'
own internal worker threads are unaffected. Honest data does not care what the branch
is called.

## D53 — calibration freezes must self-recover (2026-07-12)
Dan's verdict after repeated marginal-voltage freezes (one 2026-07-11, two today) each
needing a manual POWER-hold: "It has to reboot on its own" — release blocker. The first deadman
(`sleep && reboot -f`, normal priority) never woke in the frozen state even though the
kernel reserves 5% CPU for non-RT tasks, which means those freezes were deeper than
scheduler starvation (partial core wedge while procd's RT feeder kept the hardware
watchdog fed). Redesign is layered, defense-in-depth: (1) a compiled deadman at
SCHED_FIFO max + mlockall firing the raw reboot(2) syscall — no exec, no sync at
trigger time (a wedged storage stack must not hang the reboot); (2) the kernel's
panic_on_rcu_stall + panic_on_oops armed per stress round with kernel.panic=10
auto-reboot (this BSP has no softlockup detector; RCU stalls are the kernel-visible
signature of a partial wedge); (3) /dev/watchdog0 exists as a possible true hardware
deadline but /sys/class/watchdog is absent on this BSP, so probing it blind (nowayout
unknown) was deemed riskier than shipping layers 1+2 — deferred. Acceptance on
hardware: SCHED_FIFO 99 verified, SIGTERM cancel clean, budget-expiry force-reboot
confirmed by uptime reset. Residual honesty: a wedge deeper than both layers still
needs POWER; the next real marginal-voltage freeze is the live-fire validation.

## D54 — the rail war ends: transition-gated voltage hold (2026-07-12, v1.4 opener)
v1.3's first field day found it: on calibrated devices, transition-heavy PS1 games (BR2
fights) dropped to gen 49/60 with choppy audio — both devices, while flat-clock games
stayed clean (why the uvab-thps2/zelda receipts never caught it). Root cause was not the
undervolt VALUES but the HOLD: the loop verified the rail over i2c every 5ms tick (400 bus
reads/sec under uv_lock), and that bus contention inflated DVFS transition latency exactly
in scenes that transition hardest. Fix: the kernel only re-stocks the rail on a DVFS
transition, and a transition is visible as a scaling_cur_freq change — a sysfs pread, no
i2c. The hold thread now polls cur_freq per tick and touches i2c only right after a
transition plus a 1s heartbeat; the per-flip PLAT_uvReassert takes one atomic load, never
the mutex (audit P2 closed). Failure direction is safe by construction: a missed
correction leaves the rail at stock, which is always >= the guarded value. Probed and
rejected alternatives: sysfs regulator constraints read-only; debugfs OPP u_volt
read-only; tcs4838 VSEL0/VSEL1 both driven so no free setpoint register. Validated: bot
fight harness, provably-new binary (log fingerprint), UV armed — one 53.3 slip at fight
onset (scene discovery, same as stock-volt sessions) then zero slips over ~3min of flat
1800, 0 underruns; vs continuous 49-57 collapses on the old hold. Deployment lesson
re-learned: the first test arm silently ran a stale platform.o (built via the platform
makefile instead of the always-clean workspace path, the D38 trap) — caught by log
fingerprint, not hash; fingerprint-verify test arms. Ships in v1.4; Dan's devices run it
now; ear-verdict pending, bench re-validation (UV BR2 fight cell) required before release.
Side intel from the probes: the kernel exposes 12 OPPs incl. 1320/1464/1512 never used by
the 8-step table (staircase task #10 material).

## D55 — BR2 "crunchy audio" root-caused: chronic ring starvation, never mitigated (2026-07-13)
The post-release crunch Dan heard in BR2 fight scenes (both devices) had TWO real mechanisms
found during one hunt. The first was the UV rail-war (D54) — real, fixed, but not the whole
story: crunch persisted at stock volts. The second is the root cause: BR2 fights run the
audio ring chronically at 45-48% occupancy — measured 289 presentation-drop engages in a
single 4-minute bot-fight cell at stock volts — and v1.3 had ZERO mitigation because its
audio catch-up path was a verified no-op (the SND_ringLow should_vsync flag feeds PLAT_flip,
which ignores it under SDL_RENDERER_PRESENTVSYNC; found in the release audit, wrongly
backlogged as dead-code-no-harm). Fix (feat/audio-catchup, api.c only): REAL presentation
frameskip — below 50% ring occupancy the entire present is skipped (no upload, no RenderCopy,
no RenderPresent, no PLAT_flip), emulation and audio production continue, presenting resumes
at 66%; occupancy is a torn-free atomic word published by producer and consumer; plus two
guards from in-repo receipts: a 100ms consecutive-drop cap (the 2026-07-08 receipt shows a
below-realtime game locks catch-up on forever — as presentation-drop that would freeze the
screen) and a 250ms producer-activity gate (the pause menu stops production and drains the
ring; ungated logic would throttle menu rendering). Governor sees gfx_flip_wait_us=0 on
skipped frames (reads as headroom — protective direction). Validation: bot cell zero
measured cost (crunch detector 0/0, one normal fight-onset gov slip, receipt
docs/bench/bench3-real-raw/zero-v14-catchup-br2-fightbot.txt at 99591c8d), then Dan's ears
on a real fight, 2026-07-13: "sounds awesome, 60fps, so much better." Credit: the
two-problem framing (frontend catch-up defect vs core decode cost) came from the Codex
audio plan (task #13). Phase 2 — RAM-based PCM instrumentation + MDEC/480i profiling —
remains open but is no longer release-gating; the presentation-drop defends the ring while
decode-side headroom is pursued on its own schedule. Lesson recorded: a mechanism verified
as dead code is a defect in the feature that needed it, not a curiosity — the "no measured
claim depended on it" framing hid a live user-facing bug for five days.

## D56 — FF with sound (2026-07-14, feat/ff-audio)
Fast-forward was silent since forever: `audio_sample*_callback` dropped audio when
`fast_forward` (the old `// sound must be disabled for fast forward to work` note). The
real reason is `SND_batchSamples` BLOCKS the emulation thread when the ring is full
(SDL_Delay retry) — that block is what audio-paces normal play to real time, so feeding
4x audio during FF throttled FF back to 1x. Fix (lean, no time-stretch): during FF the
ring feeds NON-BLOCKING — `SND_setFastForward(1)` makes `SND_batchSamples` drop-on-full
instead of block. The DAC plays the samples that land at 1x = the game audio temporally
compressed (the expected sped-up/chipmunk FF sound); FF speed stays governed by
`limitFF()`. On by default (`ff_audio=1`, no menu; set 0 for classic silent FF).
NextUI parity confirmed against their tree: `ma_audio.c` gates on `(!fast_forward ||
ff_audio)` and routes FF through `SND_batchSamples_fixed_rate` — an occupancy-adaptive
non-blocking resampler (ON_TIME/LATE/VERY_LATE mode machine). Ours is the minimal
equivalent: same non-blocking-drop principle, no adaptive resampler (chipmunk is the
desired FF cue, not hi-fi). Interaction with the v1.3.1 presentation-drop catch-up is
benign BY CONSTRUCTION: FF floods the ring, `SND_ringPct` rides high, catch-up (engages
< 50%) never fires during FF — FF is never audio-starved. Device ear-test + engage=0
confirmation pending (Brick asleep at implementation time).

## D57 — Cadence mechanisms are content-scoped, including fast-forward (2026-07-17)
The v1.3.1 PS1 presentation-drop thresholds were accidentally active for every core. Supafaust's
healthy ring naturally crossed the PS-tuned 50% threshold while Mario 3 scrolled, so the frontend
discarded valid presents and produced visible jitter. Presentation-drop is now enabled only for
`PS`; the six-system Brick matrix logged it disabled everywhere else. During PS fast-forward it is
temporarily disabled because deliberately outrunning presentation is not an audio delivery failure,
then restored on FF exit. The BR2 trace confirmed enabled -> disabled -> enabled and normal-play
catch-up resumed afterward.

D45's rate correction is revived under Lenient vsync only for non-PS 58-61fps cores. PS remains
excluded because the prior broad revival audibly chopped BR2 and THPS. Light systems converge at
their efficient ceiling (Brick receipts: GBC +10050ppm at 408MHz; Genesis +6900ppm); games at their
profile maximum remain ineligible and keep stock timing. Entering FF saves the learned ppm, runs at
zero correction, and restores it once normal-play headroom returns. `ZERO_NO_DRC` and VSYNC_OFF
remain kill switches. Automated transition/cadence coverage is green; the Mario gameplay eye-test
after convergence and FF audio ear-test remain release gates.

## D58 — Save publication is atomic through the directory entry (2026-07-17, v1.4)
The first atomic-save pass serialized to `*.tmp`, called `fflush`/`fsync`, and renamed, but
ignored every late error. A full buffered `fwrite` followed by ENOSPC/EIO from `fflush`,
`fsync`, or `fclose` could therefore replace the last good save with incomplete data. State
loading also used `state_size < fread(..., state_size)`, a condition that can never be true,
and SRAM/RTC reads mutated live core memory before knowing whether the read completed.

Decision: minarch's SRAM, RTC, state, and config writers share `save_io`: loop through short
writes/EINTR, sync and close the complete temp file, atomically rename, then sync the parent
directory. Every pre-rename failure preserves the old target and removes the temp. SRAM/RTC
loads stage into temporary memory before committing; legacy size mismatches remain accepted
for core/save compatibility. State files larger than the core's buffer are rejected, while a
smaller file is still zero-padded for the existing mGBA/Wario Land 4 compatibility path. The
crash handler remains async-signal-safe and now loops short writes, requires successful file
sync/close before rename, and syncs its pre-opened save directory after publication.

Callers also honor publication failure. Save & Quit exits only after the state is durable; menu
Save/Load stays open when state I/O fails; auto-resume is advertised only after its state succeeds.
Multi-disc manual saves use a durable `.txn` marker around the state + disc-sidecar pair, so a
power cut between those files hides the slot until a successful retry instead of loading a new
state against stale disc identity. Missing, empty, oversized, or unknown disc sidecars fail closed.
The emergency crash writer is disarmed and its directory fd closed after the final SRAM/RTC flush,
before `unload_game` invalidates its cached core pointers. Config reset changes in-memory values
only after durable removal of the active config succeeds.

No existing path, extension, or payload changed; `.txn` is an internal transient marker.
Original MinUI extras and existing raw `.sav`/`.rtc`/`.stN` files remain compatible. The host
ASan/UBSan fault harness covers partial I/O, EINTR, premature EOF,
open/write/fsync/close/rename/unlink failures, old-target
preservation, temp cleanup, and durable config deletion. The same harness passes on the
Brick's real vfat `/mnt/SDCARD`, confirming directory `fsync` support. This closes transport
and publication corruption; recognizing semantically corrupt legacy payloads remains a
separate user-facing recovery task.

## D59 — Measured-rate FF audio smoothing + the state-size compat decision (2026-07-17, v1.4 final review)
Two closing decisions from the v1.4 ship review:
1. **FF smoothing supersedes part of D56's rationale.** D56 fed FF audio by dropping arbitrary
full-ring chunks ("no adaptive resampler"); e1a5a6e5 replaces that with a measured production
rate (Q16 fixed-point multiplier on the existing linear resampler) so FF audio is evenly
decimated instead of chopped. D56's "the ring rides full so catch-up can never fire during FF"
guarantee is superseded — catch-up safety during FF now rests on D57's PS-only presentation-drop
scoping (drop disabled during PS FF, restored on exit). Line-level review: Q16 math bounded
(overflow/wrap/zero-guard verified, tick-wrap tested), estimator scoped to audible-FF windows,
stale windows (menu/sleep) discarded, non-FF path bit-identical to v1.3.1 except where the old
int32 resampler math overflowed (that was UB — the int64 cast is a fix). Device gate: the
smoothing commit was host-tested + cross-compiled but ships only after an on-device ear test.
2. **State_read keeps v1.3.1 compatibility (allow_larger=1).** D58's fail-closed read rejected
states larger than the core's current serialize_size(); review flagged this as the one place
v1.4 could refuse a save v1.3.1 accepted (cores with varying serialize_size — mgba). Decision:
prefix-load stays (bounded read into a state_size buffer, v1.3.1's de-facto semantics); D58's
fail-closed stance is kept for every other failure class (truncation, short reads, publish
failures). Also closed by review: test-save-io added to release-checks CI; the stale -8 release
zip (embedded pre-commit hash) discarded — release artifacts must embed the tagged HEAD's hash.

## D60 — Fractional fast-forward speeds: 1.25x / 1.5x / 1.75x (2026-07-17, v1.4)
FF speeds were integer-multiplier by construction (`index+1` in the pacer budget) — a harmless
simplification in the silent-FF era, when 1.25x video was indistinguishable from 1x. FF-with-sound
(D56) + measured-rate smoothing (D59) change the calculus twice over: (1) speech stays intelligible
at 1.25-1.75x, making them the "watchable" band for RPG/text play. Honest scope (Codex re-review):
Max FF Speed is a CEILING — a scene hardware-limited to ~1.1x ran at ~1.1x under the old 2x cap too,
and a fractional cap does not add speed there. What the fractional band demonstrably adds (device
traces 2026-07-17): (a) watchable caps — titles that would exceed 1.25-1.75x are held at a followable
speed instead of racing to 2-4x; (b) gentler audio pitch at those caps; (c) LOWER CLOCKS for titles
capable of exceeding the cap — Advance Wars at a 1.5x cap settles at 600-768MHz where the old 2x+
caps provisioned higher (the capped-target descent, below). Heavy-scene reality (BR2): intro reaches
1.5x, fights deliver ~1.1x best-effort under any cap. GOVERNOR: capped-FF targets get a generation-
rate-driven descent (SLACK when holding) — CONTAINED to the fractional band for v1.4.0 because the
governor tick runs per generated frame while the rate sampler is 1Hz wall: at <2x the sink dwell
(1.14-1.6s) stays >= the sample period (validated regime); at 2x-8x the dwell compresses to
0.25-1.0s and fail-holds to 7.5-30s at 60fps, with the stale-sample risk strongest at the higher
caps (multiple probes per stale sample = wobble), so integer caps
keep the previously-shipped BUSY hold. Wall-clock-invariant FF governor timing is a follow-up item
that lifts the containment. This was a v1.3.1
limitation, not a regression — audible FF merely exposed it. Implementation: a multiplier table
(`max_ff_mults`, index-aligned with the labels) replaces `index+1` at the two math sites (limitFF
budget, governor FF target); "None"=0 stays uncapped and divide-guarded. Config compatibility is
free by construction: cfgs persist the LABEL STRING and resolve by string match, so inserting
entries cannot remap a saved speed; the in-code default index moves 3->6 to keep the 4x default.
Device gate: pacing feel + FF-audio ear check at each fractional speed, PS1 (heavy title) included.

## D61 — Low-end burst headroom and transition-window hygiene (2026-07-18, v1.4.1)
v1.4 used 408 MHz as both the hardware idle floor and the minimum low-end gameplay ceiling. Those
are not equivalent under the hybrid controller: a low `scaling_max_freq` prevents schedutil from
servicing short GLES upload/submit bursts that the frontend's pure-work sensor does not see. The
full Pokémon Gold matrix reproduced 55-58 fps episodes at both 600 and 816 MHz ceilings, with DRC
enabled and disabled; 1008 recovered immediately. This matches the earlier pipeline finding that a
low ceiling starves bursty work despite modest average CPU time. GB/GBC/FC/SMS/GG/PCE therefore keep
the verified-stock 1008 MHz ceiling. This does not pin a frequency: schedutil remains authoritative
beneath the cap and the 816-ceiling trace sampled 408/600 MHz in 101 of 104 one-second windows. It
does stop the frontend from deliberately probing a ceiling now proven to miss realtime.

The same matrix invalidated D57's broad Lenient-vsync DRC revival. Against the enlarged 200 ms audio
ring, the audio-block signal has enough lag to wind the integrator beyond +6000 ppm; Pokémon then
fell to 55 fps and forced a governor recovery. That path was not human-validated after its Lenient
gate was revived. DRC is default-off again for v1.4.1 and remains available only through the
`ZERO_ENABLE_DRC=1` diagnostic environment variable pending an anti-windup controller and a full
cross-system gauntlet. Presentation-drop scoping from D57 is independent and remains enabled only
for PS1.

The first FC regression trace also exposed a separate upgrade trap: this device's persisted
`FC-fceumm` config still selected upstream's `High` sound-quality path, overriding the `Low` pak
default fixed in D25. That path previously measured roughly 400 MHz more expensive and seven times
the audio underruns. v1.4.1 performs a verified one-time `High` to `Low` migration across saved FC
configs; the completion marker is published only after every matching file was rewritten, so a
failed card write retries on the next boot.

The in-game menu is not the GPU-dark launcher. It composites a paused game frame, TTF text, and
state previews through GLES, so the 600 MHz menu ceiling made redraws visibly lag. It now uses the
existing 1200 MHz powersave ceiling; schedutil remains free to idle beneath it. State previews are
decoded only when the selected slot changes, and invalid images fail to the existing No Preview
state instead of reaching `SDL_ConvertSurface(NULL)`. On Brick, ordinary redraw latency improved
from ~129 ms to ~66 ms and a repeated Save/Load preview from ~135 ms to ~35 ms.

Finally, menu and sleep are explicit measurement boundaries. A sleep interval previously remained
inside the one-second generation-rate window: the Contra trace reported a synthetic 21/60 fps
sample after wake, promoted a healthy 600 MHz session to 1008 MHz, and armed failure memory against
the floor. Both boundaries now reset frame-rate, governor work-batch, process-use, and DRC baselines;
wake/menu exit also restore the controller's exact saved ceiling rather than the static CPU option.
Failure memory itself is retained, so opening a menu cannot force a known-bad clock to be re-probed.
These are serial-path defects present in v1.4.0; they are independent of threading v2.

## D62 — Threading v2 returns as a PS-only v1.5 candidate (2026-07-20)
The v1.3 mailbox implementation remains retired. The replacement is the reviewed v2.4
ownership model: when `ZERO_FTV2_DEPTH=2` is requested, one CORE thread registers every
libretro callback and owns every libretro call through unload/deinit; MAIN owns input polling,
menus, SDL/audio lifecycle, scaler/GLES state, and presentation. A credit ring allows CORE to
run epoch N+1 while MAIN presents N. Systems that do not request depth two use the existing
plain serial path and never initialize the engine. Only `PS.pak` requests depth two; its
governor bracket remains the verified-stock 1008-1800 MHz range, with no 2.0 GHz OC and no
title-derived hard cap.

The integration closes the implementation-specific ownership holes found after the paper
reviews. Save/load/reset, controller changes, SRAM/RTC flushes, and disc replacement run as
parked CORE services. Geometry/AV changes are immutable ordered events applied by MAIN before
the corresponding frame; a complete AV timing transaction ends in a synchronous barrier, and
rumble changes are persistent ordered events. The same MAIN dispatcher applies both run-epoch
commands and quiescent bootstrap/runtime-service products; this prevents an auto-resume,
load/reset, or disc AV barrier from releasing while its timing or geometry payload remains
unapplied. CORE copies transient
video into a bounded, credit-owned pool; published frames retire exactly once on normal,
discard, stop, and teardown paths, while a
true allocation failure exits with the canary armed rather than continuing with corrupt or
frozen video. Input and FF controls cross in per-epoch snapshots; FF transitions park at an
epoch boundary and serialize resampler/ring changes with the audio producer. Audio health and
occupancy telemetry are atomic snapshots, so CORE work timing never races the DAC callback.
Governor work and generation samples advance on `RUN_DONE`, never on non-progressing MAIN
polls. Depth-two FF applies its speed budget once per completed epoch and publishes visuals at
an achieved-rate cadence capped at the nominal display rate. This keeps the strict-vsync
presenter from capping emulation to normal speed without dropping extra visuals when a heavy
scene cannot reach the requested FF multiplier. The exact pinned pcsx_rearmed source
(`050981b`) was audited with the tg5040 patch applied: it emits one libretro video callback at
the end of each `retro_run`, performs geometry/AV and rumble callbacks on that same execution
path, and does not move frontend callbacks onto its GPU/SPU workers.

The per-game crash canary is keyed by a normalized content-path hash (the sibling `.m3u` path
when present), not a collision-prone basename. Creation/removal sync both file and parent
directory. After one unclean depth-two session, one serial session must reach a durable autosave
or clean gameplay exit before depth two retries. A second consecutive depth-two failure writes a
durable build-scoped disable; clean serial exits do not clear it, while a new build automatically
requalifies the game. The marker records whether the interrupted attempt was depth two or its
serial fallback, so a serial crash cannot be miscounted as a threaded failure. Canary or crash-
count persistence failure fails closed to serial.

Release status is deliberately **candidate, not device-approved**. The pure framering and
lifecycle engines must pass their plain/TSan/ASan harnesses, the current governor/audio/save
suites, forbidden-global audit, guard-on and guard-off tg5040 builds, and the Brick + Smart Pro
PS gauntlet before merge to a release branch. Hardware gates include boot/load failure, normal
play, 480i resolution churn, menu/save/load/reset, disc change, audible FF at fractional and
integer caps, repeated sleep/resume, quicksave-poweroff, crash-canary fallback/recovery, clean
exit, and artifact-hash verification. The same artifact must also pass serial-parity sessions
on GBC, SFC, and SUPA on both devices, with no v2 initialization in their logs; matched
guard-on/unset-depth versus guard-off runs must show no meaningful generation, audio, menu,
clock, or process-work regression on those light systems. Earlier BR2
measurements justify the candidate; they do not waive these composed-release gates.

## D63 — SNES frontend threading stays off pending a new energy A/B (2026-07-20)
Neither SNES launcher opts into frontend depth two. `SFC.pak` uses the pinned
`snes9x2005_plus` source at `b6035697`; it creates no emulation/render worker and emits video and
audio synchronously from `retro_run`. `SUPA.pak` uses the pinned Supafaust source at `2b93c0d7`,
whose libretro load path explicitly selects the `mt` renderer and whose config already separates
emulation (`0x3`) from PPU rendering (`0xc`).
Enabling frontend pipelining for SUPA would therefore stack a third active frontend/present
threading layer on top of the core's own PPU worker.

Historical DKC/Yoshi measurements used the retired mailbox implementation and are not a v2
release receipt. They showed lower reported ceilings in some scenes, but not a repeatable
total-device temperature/energy win across both devices. After PS is qualified, SFC and SUPA
may be tested separately with same-state, pinned-OPP and dynamic-governor A/Bs. Default-on needs
equal input/audio/save/sleep behavior plus lower charge drain or equilibrium temperature, not
merely a lower CPU ceiling. Until then both remain on the plain serial frontend path.

## D64 — Libretro bootstrap callback hardening (2026-07-20)
The final threading callback audit found two serial-path defects shared by every mode.
`RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL` lacked a `break`, fell through to
`GET_SYSTEM_DIRECTORY`, and wrote an eight-byte directory pointer through the core's integer
argument. `Input_init` also tested uninitialized availability entries for buttons omitted from
a core's descriptor list. Finally, the audio and frame-time registration stubs returned true
without retaining or invoking the supplied callbacks. The performance hint is now accepted
without fallthrough, the availability table is zero-initialized, and unsupported callback
registration returns false so cores retain their synchronous fallback. These are correctness
fixes, not threading policy.

## D61 — Every Miyoo emulator ran at the LOWEST scheduler priority for the life of the port (2026-07-27)
All eight `Emus/*.pak/launch.sh` invoked `nice -20 minarch.elf`, intending to raise priority. `nice
-NUM` is the obsolescent INCREMENT form: it means +20, clamped to 19 — the lowest priority the
scheduler offers. Verified on device: `nice -20` → 19, `nice -n -20` → −20, no nice → 0. So every
game ran BELOW `audioserver` and `keymon` (both 0). Worst possible placement: the MMP has no
schedutil, so the governor parks the clock near saturation, which is exactly when losing timeslices
costs frames — a plausible contributor to jitter and audio crackle across every system.
Inherited verbatim from upstream MinUI, and it survived a line-by-line firmware comparison that
marked it "identical, already have" — compared, but never checked for semantics.
Fix: no `nice` at all, matching tg5040 (which never used it). Verified on device: minarch nice = 0.
Lesson: the bug was not in the clever code. It was in an inherited primitive nobody re-derived.

## D65 — 8-bit systems drop the fixed 1008 MHz pin for a 600-1008 bracket (2026-09-14, supersedes D61 on the threaded present path)

D61 (v1.4.1) pinned GB/GBC/FC/SMS/GG/PCE at MINARCH_FMIN=FMAX=1008000 because, on the serial
present path, a ceiling of 600 or 816 starved the short GLES upload/submit bursts that the frontend's
pure-work sensor cannot see (Pokemon Gold: 55-58 fps episodes at both caps, 1008 recovered
immediately). D61 also assumed schedutil would idle at 408 beneath the cap. The 2026-09-14 NextUI
1:1 receipts showed the second half does not hold on this kernel: schedutil rides the cap, so the
six systems ran at 1008 in 98% of samples (Zelda at 7.5% use, Gradius at 14%) while GBA, MD and SNES
float on 600-1416 and hold 60 at 600 on the same present path. Threading v2 had meanwhile moved the
present off the frame-critical path, which was the burst D61 was working around.

A/B on the bench Brick (Tools > BracketAB, WiFi off, 8 min per run, balanced order bracket/pin/pin/
bracket, Zelda DX + Gradius, `.notes/2026-09-11-nextui-benchmark/data-zero-v2/bracketab/`):

    arm            game     clock (steady)   fps        under/s  dup/s  cpu C        irq/s
    pin 1008       zelda    997 (1008: 97%)  60.3       0.00     0.00   31.7 +/- 0.5  2054
    bracket 600    zelda    624 (600: 92%)   60.3       0.00     0.00   30.9 +/- 1.9  1738
    pin 1008       gradius  1002 (1008: 97%) 60.3       0.00     0.00   36.3 +/- 0.2  2946
    bracket 600    gradius  625 (600: 92%)   60.2       0.00     0.00   36.0 +/- 0.6  2470

The gate was D61's own failure signature on the bracket arm: no sub-60 episodes, under/s 0.00,
dup/s 0.00 (never present-starved), launch latency unchanged, present-skip unique-frame rate
unchanged. The closed loop sank the ceiling to 600 within the first samples and held it. So the
1008 floor is obsolete on the threaded path. Gains are modest and honest: 0.3-0.8 C cooler (inside
the run-to-run spread), 15-16% fewer interrupts, and consistency with the 16-bit brackets. Battery
in 8-min windows is inconclusive either way, consistent with D14 (race-to-idle) and with the
campaign-level finding that governor strategy barely moves gameplay drain on this SoC.

Decided: ship the bracket on all six 8-bit paks. The values are exported as
`MINARCH_FMIN="${MINARCH_FMIN:-600000}"` / `MINARCH_FMAX="${MINARCH_FMAX:-1008000}"` so a bench
harness can A/B the old pin from the environment without editing a pak; a normal launch sets
neither. Rejected: keeping the pin for thermal margin (the A/B shows none is needed), and 408 as
the floor (D21: no win below 600, and the loop already idles the ceiling at its floor).
Touches: the six pak launch.sh files only; no minarch change. Re-open if any 8-bit title shows
under/s > 0 at a 600 ceiling on hardware; the pin arm is one env export away for a repro.

## D66 — Hidden-Tools hatch moves to SELECT+START; L1+R1+SELECT is reserved for Focus Mode (2026-09-15)

The hide-tools escape hatch was L1+R1+SELECT at the root. Favorites (feat/favorites, unshipped) needs
a chord for Focus Mode, a persistent toggle that replaces the whole root with the Favorites list and
survives reboots. Dan wanted L1+R1+SELECT for it. The two were weighed on the cost of an accidental
press: an accidental Focus toggle strands the user in a five-game list until they find the chord
again, so it gets the deliberate three-button gesture (which MinUI users already read as reveal/hide);
an accidental Tools reveal is harmless and momentary, so it can take a two-button one.

MENU+SELECT was tried first and rejected the same day on the Brick: api.c raises the brightness HUD
whenever the MENU modifier is held for 250ms (MOD_DELAY) on tg5040, h700 and the MMP Plus, so the
hatch flashed the dimmer bar every time. The earlier reading of that code ("the HUD only appears on
PLUS/MINUS") was wrong. SELECT+START (either order, Dan's pick) is the final binding: on those three
platforms SELECT and START are plain buttons with no launcher meaning at the root, it avoids every
shoulder chord (L1+R1+SELECT Focus, L2+R2+SELECT screenshot), and it reads as the classic system
chord. Known cost: on the original Miyoo Mini SELECT and START ARE the volume/brightness modifiers,
so the hatch briefly shows a HUD there; accepted for a rare hatch on the secondary device.
Rejected: flipping the two (puts the persistent toggle on the easier chord); MENU+anything (HUD).

Touches: minui.c (the hatch condition), README.md and the card README.txt (one line each). The
Favorites branch binds SELECT = Clear Recents inside Recents only, and the hatch fires at the root
only, so they do not overlap; it must still drop its L2+R2+START chord when it lands. Existing
hide-tools users relearn one chord.

## D67: Audio: the loop is clocked by video and the ring is held at ~67 ms, as the reference firmwares do (2026-10-03, supersedes the 12-frame ring of ffee9935)

A Brick user reported GBA audio lagging the picture. Measured cause: game sound trailed by ~200 ms on every
system (274 ms on gpsp). Present-skip (ZERO_DUP_SKIP) returned from video_refresh with no wait, so through
every duplicate streak the core free-ran until SND_batchSamples blocked on a FULL 12-frame ring; the ring
sat 84-99% full and the occupancy servo, which skips windows where the producer blocked, never acted.
RetroArch (Onion, muOS, Knulli; spruce ships audio_latency 64 + rate control on the Brick), NextUI (8-frame
ring, DRC to the midpoint) and MyMinUI (~24 ms) all clock the loop by video and keep a short queue under rate
control. Zero now does the same:

- A skipped present sleeps (absolute CLOCK_MONOTONIC, no spin) to the slot its present would have taken;
  every real present re-anchors the slot. Serial loop only; the governor's work sample closes first.
  Present-skip stays: presenting every frame dropped Brick GBA to 57.8 fps (769 underruns / 3 min).
- Ring = 8 frame-periods at the OUTPUT rate, servo setpoint 50% (~67 ms), servo armed on all three
  platforms (h700 via tools/h700-strip/minui-frontend.sh, which is what the image runs). A 5-frame ring at
  75% left 21 ms of burst room and the Brick hit full/empty every second. DAC starts at 75% full, and also
  inside the full-ring wait (a 95% gate deadlocked every launch on-device).
- PS keeps its old ring via MINARCH_SND_RING_FRAMES (tg5040 12, MMP/h700 11): pcsx load stalls and
  presentation-drop's 50/66% hysteresis need it; frames, not ms, so 50 Hz discs keep theirs too.

Underruns, separately: gambatte's locked `sinc` resampler (inherited from upstream) could not hold 60 on the
MMP at its 1200 MHz cap and collapsed the Brick's D65 600 MHz floor; `cc` (Cosine) = 0 GBC underruns on all
three devices and 155/383 MHz lower average clocks (spruce keeps sinc but runs fixed clocks). The governor's
fail ladder retried a clock that had collapsed generation every 1-8 min, an audible burst each time: a
BIGSLIP within ~2 s of our own sink now marks that ceiling (GovState.audible_khz) as off-limits until the
next scene burst. The h700 sink gate is blind (frame work ~16.7 ms at every clock), so h700 GB/GBC get a
936-1512 bracket: 720 collapsed every time.

Results (`.notes/2026-10-02-gba-audio-delay/`): GBA/SNES/MD/GBC 0 underruns on Brick, MMP and H; FF clean
(H, 4.0x, three cycles); PS indistinguishable from the previous build (MMP BR2 intro is CPU-bound and swings
56-433 on either). Lag ~200 -> ~67 ms on the video-clocked platforms (occupancy-derived, not measured
end to end). Codex-reviewed; its four findings fixed. Corrected by D70: on TrimUI the ring in fact sat near full
until every frame kept its slot (2026-10-06).

Known, not fixed: the MMP (fb flips are handed off, nothing video-blocks), PAL cores and the Smart Pro (no
static rate match, servo ineligible) stay audio-paced at ring capacity (~133 ms, 160 ms at 50 Hz). mGBA is
too heavy on the MMP for demanding games and has one ~40 ms gap at a title transition everywhere. Rejected:
NextUI's never-block producer (drops audio on overshoot; our block stays a backstop), MyMinUI's 24 ms (no
stall margin on these SoCs), keeping sinc with a raised GBC clock (the MMP cannot hold 60 at its max).
Touches: api.c/api.h, minarch.c, audioservo.h, governor.c/h, GB/GBC default.cfg (3 platforms), PS and
MinUI.pak launch.sh (3 platforms), h700 GB/GBC launch.sh, minui-frontend.sh. Zero-Paks: re-vendor governor.c.

## D68: TrimUI turns WiFi off while a game runs (2026-10-05)

With WiFi up, about half of TrimUI boots crackled for the whole session: SDL_RenderPresent stalled 25-70 ms
about once a second, generation fell to ~58.6 fps against 60.2, and a 2-minute frozen GBA scene logged
200-560 underruns. Each boot was good or bad from launch to exit. It predates the beta (v1.8.2 split the
same way) and every dev card has WiFi on for SSH, which is why it dominated our own testing. Users who
opted into WiFi (wifi.txt) got it too.

Clean-boot A/B (golden slot 9, auto-resume, alternating arms, "bad" = 200+ underruns per 2 min):
- radio blocked by a test hook before launch: 0 bad of 8 boots (Brick); WiFi up: 4 of 8 bad;
- the shipped MinUI.pak mechanism against its own opt-out, Brick + Brick Pro: on 0 bad of 10 (every one
  0 underruns), opted out 7 of 10 bad (240-559). Six of those ten "on" boots ran the exact shipping build.
NextUI users hit the same thing on the Brick (LoveRetro/NextUI#408, "Turning off WiFi solved the issue
immediately") and asked for WiFi off in games; NextUI later cut in-game network polling (a937319a).

What it does: an emulator launch (`*/Emus/*`, built-in and card paks) with WiFi up kills a still-running
boot-time dev-net.sh first (auto-resume races it), then wpa_supplicant/udhcpc, takes wlan0 down and
rfkill-blocks the radio; after the game, rfkill unblock and dev-net.sh in the background (WiFi back
within the harness's first SSH probe). Tools keep the network. `.userdata/shared/keep-wifi-in-games`
opts out for mid-game SSH. Nothing in a game uses the network, so the only cost is the reconnect.
bin/suspend skips its wpa_supplicant restart while /tmp/game-wifi-off exists (checked with a no-sleep copy
of the script on the Brick Pro: stays dead with the marker, restarts without it). Its rfkill0 lines touch
Bluetooth, not WiFi (phy0 is rfkill1), so the WiFi block survives a sleep on its own.

Divergence (earned): the H showed no bad boots with WiFi up (4 of 4 clean reboots, plus the full audio
gate on 2026-10-03), so h700 does not get it; different radio (8821cs) and muOS's own connect/keepalive,
which would fight a mid-game shutdown. MMP unmeasured.

Rejected with data, same day: locking the clock to the governor ceiling (5 of 5 locked boots still bad;
the CPU-rail i2c traffic that tracked bad boots is a symptom of the governor hopping after slips), the
undervolt hold, MtpDaemon, ring cushion, a servo integral term, a measured rate match. Root cause inside
the xradio driver is not identified; the radio being up is enough.
Touches: skeleton/SYSTEM/tg5040/paks/MinUI.pak/launch.sh, skeleton/SYSTEM/tg5040/bin/suspend.

## D69: TrimUI gets File Transfer and night brightness; Bluetooth is never supported (2026-10-05)

Three owner calls the same day, two of them Reddit asks ("Display too bright"; FTP and USB transfer).

**Night brightness.** Brightness now runs -3..10 on TrimUI. The backlight's lowest raw step (1 on Brick/Pro,
4 on Smart Pro) was the old floor; the three new steps keep it there and dim the picture in the display engine
instead (`/sys/class/disp/disp/attr/enhance_bright`, 50 neutral; 35/20/10). Same node as NextUI's "Exposure"
and spruce's brightness; 10 is the floor the stock OS and NextUI keep. Existing saved levels do not move, so no
migration. A night step saves as brightness 0 plus `night` N (the struct's old unused[0]), never as a negative
brightness: older builds read the same file, had no case for -3 (an unset raw value reached the display) and
their keymon could not step back up, so a downgrade could leave a black screen. The node is only written when it must change, wake re-applies it (PLAT_enableBacklight), and the
charging screen never brightens a night step.
*Revised 2026-10-07 (tuned by eye on the Brick with Dan):* seven night steps, -1..-7: enhance_bright 35/20/12/6/3/2/1 with enhance_contrast 50/50/46/42/33/29/25. Below bright 10 the engine's brightness barely moves the picture, so the darkest steps lower contrast too, which dims the whites. The save format is unchanged (night N, 1..7).
*Miyoo Mini Plus, 2026-10-07 (by eye with Dan):* four night steps through the mi_disp colour stage (`csc` on /proc/mi_modules/mi_disp/mi_disp0): luma 36/30/25/20 with contrast 50/50/46/42, backlight held at level 0. The day values are saved to /tmp/day-csc on the first night step and put back when brightness returns to 0 or above. Divergence: 4 steps here vs 7 on TrimUI, picked by eye; the hardware's controls differ. The save format matches TrimUI's (night N in the old unused[0]).
*h700 (Anbernic), 2026-11-02: four night steps, tuned by eye with Dan on the H.* The October tries on the Plus found no working control: enhance_bright/enhance_contrast change nothing, even with enhance_mode 1; a backlight below raw 4 looks the same as 4; a separate layer alpha write was reset to 255 by the next frame. What works: the menu layer's global alpha rides every frame's commit (platform.c disp_commit), over a solid black COLOR layer on channel 0 that is enabled only during a night step. Without that layer the alpha did nothing (attr/sys showed a[globl 35], picture unchanged): ours was the only enabled layer, so the DE had nothing to blend with. Steps match the Miyoo ladder: alpha 190/160/133/107 (about 75/62/52/42% of normal). Rejected: seven steps down to alpha 35, the bottom ones too dark. The backlight holds at raw 4 under a night step, and the step saves in its own file (.userdata/h700/night), so brightness2 and older builds are untouched.

**File Transfer** (Tools > File Transfer), four ways (USB Drive, USB (MTP), FTP, Browser), each running only while
its screen is open:
- *USB Drive*: TrimUI's own recipe (the stock usb_storage app; CrossMix's usb_storage/launch.sh): stop
  everything holding the card, unmount it, `setusbconfig mass_storage`, then `fsck` and restart. Runs from a RAM
  copy, with the UI on a tmpfs at the card's own paths (RES_PATH is compile-time). A card that will not unmount,
  or is still mounted anywhere (/proc/mounts), is never shared; the device restarts instead. After sharing it
  confirms the gadget let go (no function link, no backing file) before anything writes the card, or restarts
  without the check. The firmware's block-hotplug automount (/etc/hotplug.d/block/10-mount) is masked for the
  session: closing a written device raised a hotplug event and remounted the card behind the script, once
  mid-teardown. Every exit leaves its log on internal storage (/mnt/UDISK/usb-drive-last.log). `fsck.fat -a`
  always saves orphaned chains as FSCK0000.REC... (no flag frees them), and they showed up in Finder after a day
  of hard power cuts; they are moved into a dated `.userdata/fsck-recovered/` folder, never deleted. Brick Pro, on-device: full cycle with the gadget bound to the
  card, then check, restart and a clean menu. The computer side still needs a cable test.
- *FTP* (named by the owner; first drafted as "WiFi Transfer"): busybox `tcpsvd` + `ftpd` (1_36_1, pinned
  commit), a 43.8 KB build of only ftpd/tcpsvd/ls. One patch: the login is FTPD_USER/FTPD_PASS from the
  environment (a new one-time code each time, user `minui`, shown on screen; 6 characters, see below) instead of the system accounts,
  and a wrong password costs 2 s. Chrooted to the card. Always listed (owner: so people learn it exists); without WiFi set up (connected by any
route, or wifi.txt / wifi.txt.off) its screen explains how to add wifi.txt. Checked from a
  Mac: list (standard `ls -l` columns), 5 MB up/down byte-identical in 6 s, mkdir/rename/delete, wrong
  password and wrong user refused, `../` cannot leave the card.
- *USB (MTP)*: the firmware's MtpDaemon was tried first and rejected: it shares only internal storage
  (/mnt/UDISK), and from a Mac no file transfer worked even on the stock setup (libmtp and OpenMTP: listing yes,
  reads/writes time out, the host resets the link); one Brick Pro reboot during that try. Shipped instead
  (owner: "make the MTP work with this release"): uMTP-Responder 1.8.1 (GPL-3.0, the MTP server muOS runs),
  106 KB, over FunctionFS the way muOS's usb_gadget.sh sets it up, sharing only the card, no restart. Two patches
  (other/patches/umtprd-minui.patch): run without POSIX message queues (TrimUI's kernel has none; stock umtprd
  exits), and send Android's MS OS "MTP" compatible-ID descriptor. Interface class 0xff + "MTP" as Android
  announces MTP, not muOS's 0x06: macOS's ptpcamerad claims 0x06 still-image devices and every Mac MTP app then
  failed to open it (libusb_claim_interface -3). From the Mac: storage "SD Card", 8 MB up and back byte-identical
  (5 s each), delete, folders; closing the screen restores USB (adb on dev cards) and the os_desc state. Windows
  recognition via the MS OS descriptor follows Android's layout and is untested (no Windows host here).
- *Browser* (owner: "2 options seem weak"): dufs 0.46.0 (Apache-2.0), web file manager + WebDAV, prebuilt aarch64 musl pinned by
  hash, 5 MB (~2.6 MB in the zip; the zip carries Tools twice, so ~13.6 MB total). Port 80, one login `minui` +
  the one-time code, read-write, with upload/delete/search/archive named one by one (`-A` would add symlink
  following, which relaxes dufs's root check). Checked from a Mac:
  no-auth and wrong password 401, upload 201, identical download, WebDAV PROPFIND 207, delete 204, `../` 400;
  closing the screen stops it. Second Codex review: dufs has no failed-login delay, so the one-time code is now
  6 characters from 32 easy-to-type ones (~10^9; FTP uses the same style; 4 digits could be walked in minutes from
  the same WiFi); the tool stops leftover servers, requires the new process to own the port (`netstat -p`), and
  stops its servers on any exit (trap); USB Drive refuses to start unless the automount mask is confirmed; the
  dufs binary hash is checked every build. Rejected for more ways: SFTP (a password patch for dropbear; FTP covers it),
  Samba (10+ MB), Syncthing (runs in the background).
- Rejected: fclairamb/ftpserver, the Go server the MinUI community pak wraps (shipped first, same day: 24.8 MB,
  the owner asked for smaller); SFTPGo (CrossMix, muOS; larger still); unpatched busybox ftpd (its auth is
  the system accounts, so it would mean editing /etc/passwd); dropbear SFTP (key setup); an always-on server.
- Menu: rows without a value draw only their label pill (settings.elf), so the action list reads like the
  main menu instead of an empty slider (owner, from a photo).

**Never Bluetooth** (owner): no Bluetooth audio, controllers or anything else; recorded in project-direction.md.
The radio is blocked at boot and stays blocked across sleep (424c5fa9).

Divergence: TrimUI only for now. MMP: no display-engine enhance node for night steps, no known USB gadget path,
and FTP (now 44 KB) waits for an armv7 build and an on-device test. h700: nodes
unverified (the H was offline) and its images release separately.
*File Transfer parity, 2026-10-08 (Dan approved):* FTP and Browser now ship on the Miyoo Mini Plus and the h700 too,
the same launch.sh on all three (Tools/<platform>/File Transfer.pak, duplicated; the USB rows are listed only when
the pak's folder is tg5040). Miyoo: busybox ftpd built for armv7 from the same pinned commit, with the patch and
config read from the tg5040 tree (one source), and dufs 0.46.0's own armv7 musl release, pinned by tarball and
binary hash. h700: the tg5040 aarch64 binaries as built (busybox needs glibc + libcrypt, both on the h700 rootfs;
dufs is static), staged by build-h700-stripped.sh and deploy-h700.sh. Same posture everywhere: only while the
screen is open, chroot to the card, user `minui` + a 6-character one-time code. Remaining divergence, earned by
hardware: USB Drive and USB (MTP) stay TrimUI only (TrimUI's gadget; none known on the MMP, unverified on the h700).
Touches: tg5040 msettings/keymon/platform.h, defines.h, minui.c (charging screen), File Transfer.pak,
tg5040 makefile + makefile.copy, README.md, skeleton/BASE/README.txt.

## D70: Every frame keeps its slot, and a full ring drains where video clocks the loop (2026-10-06, corrects D67)

D67's "~67 ms" did not hold on TrimUI. Measured 2026-10-05 (Bionic Commando, 73% byte-identical frames, both
the Brick and the Brick Pro, `.notes/2026-10-05-brick-wifi-crackle/servo-findings.md`): the audio ring sat at
74-99% with the producer blocked on a FULL ring 9-15 s of every minute, so the servo, which skips windows where
the producer blocked, never acted. The ring sat near its 133 ms capacity for whole sessions. The pre-review
build showed the same, so this was not from that day's fixes.

- **Cause: a present did not use up its own slot.** With room in the swap queue the GLES present returns in
  ~3.5 ms instead of waiting for vsync, and GFX_markFrameSlot anchored the next skipped frame at that return.
  At 73% dups the loop made 4 frames in ~3 periods and the full audio ring throttled the surplus. NULL (dupe)
  frames after an early present did the same with every frame presented. Fix: a present owns exactly one
  slot on the schedule (one fixed schedule, as MyMinUI's GFX_flip_fixed_rate keeps every frame), whether it
  returns early or up to a period late; only a stall (a period or more late) or a slot more than two periods
  ahead re-anchors. A first version re-anchored late presents at now, and ActRaiser (96% dups) then ran slow:
  ring 25-33%, servo -0.9% (~16 cents flat); fixed the same day. Result, both devices, GBC/GBA/NES/SNES/
  Genesis, present-skip on and off: blocking only in the first minute (the launch burst), then none; the
  servo holds 35-72% with trims mostly under 2,000 ppm and never past 4,100 (~7 cents); 0 underruns after
  the arming fix below.
- **A full ring may drain where video clocks the loop.** At equal video and audio rates a full ring stays
  full, and every window blocks. A blocked window now drains at RetroArch's rate-control delta (0.5%, never
  less than the trim in force) when PLAT_presentWaitsForVsync (TrimUI: PRESENTVSYNC; h700: synchronous pan;
  MMP: only with Strict vsync) and skipped-frame pacing are both on. Elsewhere audio may be the only clock
  and the servo holds as before. Forced trap (test build starting the DAC at a 100% ring, Brick, every frame
  presented): 3,337 ms blocked in the first minute without the drain, 390 ms with it.
  `ZERO_NO_FULL_DRAIN` (presence-only) restores the hold for A/B. Codex review 4 (2026-10-06): a blocked
  window that ENDS below the setpoint is a real low ring, so the cubic refills it; and the first tick after the
  servo (re)arms only takes its baseline. It used to count as blocked, so the "ring full ... draining" line
  that every launch logged was that tick, not a real block (the forced-trap numbers above still stand: only
  their drain-on side carried it).
- servo-stats now logs `blocked=Xms (max Y/tick)`: the time the producer waited on a full ring.
- **The undervolt table arms off the game loop.** It first arms at 30 s of uptime (an early-boot guard), so a
  game started soon after boot (boot-to-game resume) armed it mid-game, on MAIN, from the governor's ceiling
  write: card reads and a 32-regulator scan, 16-26 ms (measured). With the ring at ~67 ms instead of near full,
  that stall plus a governor slip at the 600 MHz floor underran ActRaiser 2 of 3 times (1-4 underruns, once).
  A one-shot thread arms it now; readiness is published only after the decode gate (the old fast path read
  uv_fd before that gate had passed); the stock voltage stays in charge until then. Cross-thread state is
  uv_ready/uv_arming/uv_closed only, and after a quit/power-off/crash restore a late arm is ignored (Codex
  review 4).
- The Brick Pro's display IRQ rate is 60.186/s, so its 60.180 match stands (`fps:60.8` in
  `/sys/class/disp/disp/attr/sys` is the advertised figure, not the scanout rate).

TrimUI SNES floor 600 -> 816 MHz (superseded the same day by D71, which put it back at 600). ActRaiser's attract demo sits at the floor through static scenes; when motion
resumes the governor slips and climbs within about a second, and at ~67 ms the ring does not always cover that: at
600, 3 of 9 runs had one episode (1-4 underruns), once with no undervolt arming nearby, so the arming stall above was
a contributor, not the cause. At 816 the slip is shallower and 4 of 4 runs (WiFi off, verified) had none. The
near-full ring hid it. GBC/GBA/NES/Genesis at their floors: none in any run. (A first 816 attempt ran with WiFi up,
because MinUI.pak only turns WiFi off for launchers under /Emus/, and showed the D68 present stalls instead.)
Unverified: the H (it dropped off the network mid-run, cause unknown) and the MMP (no SSH that night). On the
MMP the drain is off by default (lenient flips) and the slot rule only changes where a dup after a present
sleeps to. Touches: api.c/api.h, minarch.c, audioservo.h + test, tg5040/h700/miyoomini platform.c (tg5040: undervolt arming).

## D71: The governor climbs the moment the audio ring runs low (2026-10-06)

A second /code-review of the release branch called the 816 MHz SNES floor (D70) a patch over the real problem: the
governor learns of a slowdown from the generation rate, published about once a second and read at 2 Hz, and that
reaction no longer fits inside D70's ~67 ms ring. Floors per system and per SoC would follow, one by one, each raising
idle clocks against the thesis. The ring itself is the earliest signal that the core is falling behind, so:

- **Audio low-water climb.** minarch checks the ring every frame; under 20% (below the lowest healthy servo level seen,
  31%, and ~27 ms ahead of empty on the 8-frame ring) it calls `gov_audio_low`, which writes f_max at once and holds
  the current ceiling for the base 60 s. Not the session-long audible ban (Codex review 5): a low ring is not always
  CPU, since D72's once-per-session backend xrun refills the device from the ring at any clock. For the same reason the
  hold never escalates (a PS disc-load stall once walked it up the 2-8 min ladder), while a BIGSLIP that follows the
  climb still bans the probe that failed, and at the thermal ceiling the climb stands down: thermal always wins
  (code review 2026-10-06, all three unit-tested). Not during
  the prefill gate or fast-forward, and not when the producer is idle (`SND_getRingPct` returns -1 after 250 ms without
  a batch, presentation-drop's own gate), so a core that stops producing audio cannot pin the clock high. The vote
  window is dirtied and a pending fast-sink cancelled, as for a scene burst. Unit-tested.
- **Result:** ActRaiser at the old 600 MHz floor, 6 of 6 runs clean on Brick + Brick Pro (WiFi off, verified), against
  3 of 9 underrunning before; the climb fired in two of them, at the moments that used to underrun. GBC: it fired on
  real dips (ring 15-19%), 0 underruns. The TrimUI SNES floor is back at 600. The h700 GB/GBC 936 MHz floor stays: it
  exists because the h700 sink gate cannot see headroom (D67, "720 collapsed every time"), not for ring margin.

Same review, also fixed: the audible ban marked the ceiling a SLIP had already restored, not the probe that failed,
holding sessions one OPP high (now `probe_khz`; `test_audible_marks_the_probe` failed before); PS (serial on MMP/h700)
was being paced on pcsx_rearmed's NULL frames, defeating presentation-drop catch-up, so PS stays out of the skipped-frame
schedule; the servo now needs presents that wait for vsync (on the MMP's default lenient flips it could only hold a stale
trim, up to +2% and 35 cents sharp, between slowdowns; Strict still gets it); a blocked window drains at max(curve, 0.5%)
instead of holding a stale larger trim; `PLAT_supportsUndervolt` is a pure query; the slot pacer's time math is shared and
64-bit with the period capped at 100 ms; the h700 log-trim lock is a symlink whose target is its time (atomic, reclaimed
after 60 s with a rename-and-verify, race-tested); the h700 battery poll shares its reads; File Transfer's pak says why it
is TrimUI-only. Kept as is: GFX_sync's menu pacer stays separate from the frame-slot pacer (different job).
Touches: governor.c/h + test, minarch.c, api.c/api.h, audioservo.h + test, tg5040/h700 platform.c, MMP MinUI.pak,
tg5040 SUPA.pak, File Transfer.pak, minui-frontend.sh. Zero-Paks: re-vendor governor.c. Unverified: MMP and H.


## D72: TrimUI games send audio straight to the codec (2026-10-06)

Dan, after D70 brought MinUI's own ring to ~67 ms: "We need this TrimUI issue fixed." The rest of the delay was
TrimUI's ALSA default: softvol (at 100%) -> plug -> dmix with 2048-frame periods, which grants a game a 4096-frame
buffer, ~85 ms (`aplay -v` on device; an earlier "170 ms" was dmix's own 8192-frame ring, not the game's share).

- minarch now opens `hw:audiocodec,0` directly: MinUI.pak exports ZERO_AUDIO_DEVICE (with ZERO_AUDIO_SAMPLES=1024,
  ZERO_AUDIO_RT=1) in its /Emus/ branch and minarch makes it SDL's AUDIODEV inside its own process, so a standalone
  emulator pak under /Emus/ keeps the default device (PPSSPP inherited a plain AUDIODEV in the first cut and opened the
  bare codec at 256 x 2 = 11.6 ms with no RT thread; Codex review 5). SDL's two periods = 2048 frames, ~43 ms. Total ~150 -> ~110 ms. 512 x 2 (21 ms, ~90 total)
  was tight for SNES: refill near-misses every ~0.7 s on the Brick (157 in 3 min), 4 stream restarts and a 1.3 s
  callback gap on the Smart Pro; at 1024 all three TrimUIs were clean apart from the once-per-session event below. This is what the muOS-derived H image does (pcm.!default ->
  hw:0,0); NextUI, upstream and stock TrimUI go through dmix. The softvol it skips sits at 100% and MinUI's volume
  drives the codec's own controls; dmix only matters with two players and a game is the only one.
- The codec refuses odd rates (SNES 32044 Hz), so on the direct path tg5040's PLAT_pickSampleRate opens at 48 kHz
  and minarch's resampler converts, as for every core. A direct open that fails (busy, a model whose codec has another
  name) drops AUDIODEV and reopens the default, in SND_init and SND_resume. The opened device is logged.
- SDL's audio thread runs SCHED_FIFO 10 (ZERO_AUDIO_RT, set from inside the callback; SDL 2.30's own realtime hint did
  nothing on this build). Known residue: the producer holds SDL's audio lock while it resamples a batch into the ring,
  so the RT callback can wait behind a preempted producer (priority inversion); a lock-free ring (RetroArch/NextUI)
  is the follow-up that could allow 512 again. (Done: D73.)
- Measured: all three TrimUIs open directly; MinUI ring underruns 0 across GBC/GBA/SNES/PS. Not fixed, and NOT new:
  about once per session the audio stream recovers from an xrun. On the direct path it shows as a hardware stream
  restart (trigger_time); on the dmix path the same event recovers at the client (SDL refill bursts, 2 of 4 mixer runs
  vs 4 of 4 direct runs, with ring underruns only in a mixer run). Ruled out with measurements: SDL thread priority,
  callback lateness, CPU frequency switching (userspace-locked at 1008 MHz), the governor, undervolt, WiFi, SD writes,
  GPU runtime suspend, buffer depth (512/1024/2048 the same), and the 2-period DMA setup (aplay idle 120 s clean).
  Cause unknown; hunt continues (ZERO_AUDIO_TRACE logs callback gaps and refill bursts; ZERO_AUDIO_SAMPLES for A/B).
Touches: tg5040 MinUI.pak, api.c (SND_init/SND_resume/callback), tg5040 platform.c. Receipts:
.notes/2026-10-06-v190-release/trimui-direct-audio.md.

## D73: The audio callback reads the ring without a lock (2026-10-07)

Dan: "No let's fix the audio ring now." The residue D72 named: the producer (SND_batchSamples) held SDL's audio lock
for a whole batch, resampling included, and SDL holds that same lock around every callback. Since D72 the callback
runs SCHED_FIFO against a 43 ms hardware buffer, so a normal-priority emulator thread preempted mid-batch could hold
the real-time thread off it (priority inversion). Other frontends: RetroArch's sdl_audio and NextUI's api.c both
resample OUTSIDE the lock and hold it only to copy into the ring (NextUI with its own mutex); MyMinUI pushes through
SDL_QueueAudio (SDL's own locked queue, no callback); upstream MinUI has our old shape.

- The ring is now single-producer/single-consumer and lock-free on both sides (workspace/all/common/snd_ring.h): the
  producer owns the write index and publishes a free-running `written` count (release); the callback owns the read
  index and publishes `read`. Occupancy for presentation-drop, the low-water climb and SND_getStats is `written -
  read`, read on demand (clamped; it can over-count a racing read, never report a full ring as empty), replacing the
  snapshot word both sides republished under the lock.
- snd_prod_mx serializes the producer's own state with the control ops (FF toggle, reprime, resize, quit); ops that
  move both sides take it, then SDL's lock. The producer touches SDL's lock only inside SDL_PauseAudio at the prefill
  gate. It publishes once per 100-frame chunk, so the callback can play the start of a batch while the rest resamples.
- Space wake-up: the producer sleeps only on a full ring; the callback bumps a generation counter after each read and
  takes the wake-up mutex only while the producer has armed a `waiting` flag (seq_cst on both, so a wake-up cannot be
  lost). On the normal path the callback takes no lock at all, and when it does the ring is full (~133 ms queued).
- Tests: snd_ring_test.c (plain, TSan, ASan) covers wrap, publish visibility, drop, uint32 counter wrap, clamping,
  and threaded stress with api.c's lock shapes. The audio scenarios 4-9 moved there from wakeup_test.c, which mirrored
  the old locked ring. Checked by injecting bugs: a relaxed publish was caught (the consumer read stale frames) only
  after adding a starved-ring stress, because full-ring sleeps order memory as a side effect.
- Not claimed: the once-per-session stream restart (D72). ZERO_AUDIO_TRACE never saw a callback more than two periods
  late, which an xrun from lock waits would require, so this removes a risk rather than a measured cause. Device A/B
  of restart counts and underruns, and whether 512 x 2 now holds, pending.
Touches: api.c (SND_* ring paths), snd_ring.h, snd_ring_test.c, wakeup_test.c, makefile (test-snd-ring).

## D74: TrimUI games hold audio at 40 ms with a jitter guard (2026-10-09)

Dan: "Let's just focus on the audio delay to be perfect." Measured total delay on TrimUI (ring + 2 SDL periods,
probe-confirmed) was ~115 ms on the Brick and Brick Pro and 95-172 ms on the Smart Pro, which had no panel rate, so
its ring sat audio-paced at capacity. References: RetroArch ~32-40 ms, MyMinUI ~50-55, NextUI ~150.

- **Default on TrimUI models with a measured panel rate** (MinUI.pak /Emus/ branch): ZERO_AUDIO_SAMPLES=256,
  ZERO_AUDIO_TARGET_MS=40 (the servo holds the mean ring level each callback finds, not a main-loop sample),
  ZERO_AUDIO_WARM_MS=80 (jitter guard: 80 ms after every launch, resume and reprime, held 30 s, gliding 2 ms/s to
  40; a callback-side trough under 10 ms bumps it 10 ms and holds again), ZERO_AUDIO_PREFILL_MS=100. Result: ~55 ms
  on the Brick, Brick Pro and Smart Pro.
- **Why a guard, not a smaller target:** 25 ms underran in steady state (the ring dips 20-46 ms below its mean in
  some windows on both settings; not CPU-bound). 40 ms held in steady state, but DKC's intro ran 25-29 ms frames while
  the governor stepped its launch clocks down, which emptied a 40-50 ms ring. 512-sample periods were worse than 256.
  30 ms + guard underran once in DKC.
- **Smart Pro panel rate** 60.265 Hz from its display interrupt rate (fb0 reports 63.965 Hz for the GLES layer it
  does not scan out); the servo now arms there.
- **Receipts** (.notes/2026-10-08-audio-latency/, .notes/2026-10-09-lowlat-drain-ab/): Brick 10 runs, 0 ring
  underruns; Brick Pro 7 of 9 systems clean (DKC was the screen-effect stall, fixed in 5b498449; mGBA and snes9x2005
  underrun on every setting); Smart Pro 7 of 9 clean, same two cores. ALSA xruns (alsa-lib snd_pcm_recover lines)
  are the same 1-2 per run on both settings on all three TrimUIs. Clocks and CPU busy equal. Battery, 13 interleaved
  unplugged blocks, candidate minus current: GBC -6.6% +/- 9.4%, ActRaiser -5.8% +/- 5.3%; no detectable cost, a
  cost above ~10% ruled out. Dan's listening test on the Brick: "everything there sounds great".
- **Not on Miyoo and Anbernic (earned divergence):** on the Plus, SNES ALSA xruns rose from 1-2 to 7-10 per run with
  the candidate (GBC/GBA/NES/MD clean at ~60 ms); on the Miyoo, DKC underran 5 times and held 1200 MHz. Both keep the
  default servo path. PS keeps its own ring everywhere (MINARCH_SND_RING_FRAMES), ~200 ms, the biggest delay left.
  PAL (50 Hz) content has no rate match and stays audio-paced.
- **Open:** on the default path the audio low-water climb raised the ceiling to 1416 MHz in every current-arm drain
  block and on ActRaiser never sank back; the low-latency path's trough-based climb never fired.
Touches: tg5040 MinUI.pak, api.c/api.h (latency target, callback stats, seam counter), audioservo.h + test,
minarch.c (servo, jitter guard, low-water trough, latency log).

## D75: 640x480 draws the Brick layout, and Menu Hints can give a list one more row (2026-11-02)
- **Decision:** the 640x480 and 720x480 panels (the 3.5" h700 boards, the RG34XX family and the Miyoo Mini Plus) render the UI at 15/8 instead of upstream 2x (per board and model by panel size: the 4" RG40XX take the Brick Pro layout, 25/16 with the Brick Pro's row pitch 32; the 2.8" RG28XX, Miyoo Mini and Flip keep 2x). That is the Brick canvas: 1024x768 at 3x is 341x256, and 480 / 256 = 15/8. Lists go from 6 rows to 7 with everything (pills, text, icons) shrunk together through the fractional scale the Brick Pro already uses, with a per-sprite sheet (res/assets@1.875x.png) resampled from the 4x one. Padding 5, as on the Brick. The Cube and the Miyoo at 560p keep 2x: the Brick layout would enlarge them.
- **Decision:** Settings > Menu Hints (card flag `no-hints`, all platforms, default On). Off drops the button-hint footer from lists that have entries and gives its slot to one more row (MAIN_ROW_COUNT + 1, which always fits: the footer plus its gap is PILL_SIZE + PADDING). Dialogs, Tools and empty folders keep their hints. While the brightness/volume bar shows, the last row is not drawn so the bar has its slot.
- **Chosen on the H by eye (Dan):** stock 2x, the Brick layout and the Brick Pro layout (25/16) each with hints on and off, after real-code renders of six scales (1.5x to 2x) at 640x480 on the macOS platform. Both Bricks looked right; the Brick layout won as the smaller change from today.
- **Rejected:** shrinking PILL_SIZE alone (2026-08-13: 26 clipped, 24 looked worse) and shrinking only the font (2026-11-02: text 14 in 30-unit pills looked off); both break the text-to-pill ratio. Sharing the header slot with row 1, offered first, turned out to be what MinUI already does. A size setting: Menu Hints already gives the extra row, and a second size would double every screen to check on every device.
Touches: h700 + miyoomini platform.h/.c (scale, rows, padding), boards.txt, res/assets@1.875x.png, minui.c (row_count, footer), Settings.pak x3, README.

## D76: Miyoo and Anbernic turn WiFi off while a game runs too (2026-12-08)

- **Decision:** an emulator launch with WiFi on (`wifi.txt` present) takes the radio down on the Miyoo and on Anbernic (BaseOS), and it comes back when the game exits. Same rule and same opt-out (`.userdata/shared/keep-wifi-in-games`) as TrimUI (D68). Tools keep the network.
- **Why:** Dan expected WiFi off in games on every device, for battery. D68 left these two out because the reason there was a crackle the H did not have and the MMP was never measured for. Nothing in a game uses the network, so the only cost is the reconnect. The battery saving is NOT measured on either device.
- **How:** `/tmp/game-wifi-off` marks it. `bin/wifi-up.sh` (both platforms) does nothing while it exists, and the h700 reconnect monitor skips. Miyoo: supplicant and client killed, wlan0 down, and the radio rail cut on the Plus (`axp_test wifioff`, as boot does). Anbernic: `wifi-up.sh stop` plus `rfkill block wifi`. Not on the muOS layer, whose own keepalive would fight it.
- **Differs from TrimUI:** no dev-net.sh handling (TrimUI only).
- **Never on the launch path (same day, after Dan found games slow to open and close):** the first version turned the radio off before starting the game, which held the launch for 1.25 s on the Plus (1.0 s waiting for the supplicant to exit, 0.12 s scanning /proc, 0.1 s link down), and started it again in the same instant as the menu. Now the off runs in the background and the game starts at once, and the restore waits 3 s after the game exits, as on TrimUI. /tmp/wifi-restore-pending holds a job number: a game started in those 3 s removes it, and a job only acts on its own number, so exit, game, exit in quick succession restores once. A restore also waits for an off that is still running. The function logic is checked against stubs on the Mac (open returns in 25 ms against a 1 s stop); on-device open and close times are NOT re-measured yet.
- **Review fixes (same day):** the h700 boot-to-game shortcut runs outside the loop, so it now uses the same off/on functions. A launcher respawn clears a stale marker and starts the radio again. Game start also kills Device Sync's background `sync-net.sh restore-wifi`, which does not know the marker. TrimUI has that last gap too (a game started within about 40 s of leaving Device Sync can run with WiFi on) and is NOT changed here: its zip carries the kernel and was already built.
- **Never turns WiFi on:** everything is gated on `wifi.txt`. With WiFi off in Settings (`wifi.txt.off`) or no file at all, nothing is taken down and nothing is restored.
Touches: MinUI.pak launch.sh (miyoomini, h700), bin/wifi-up.sh (miyoomini, h700), tg5040 MinUI.pak launch.sh (comment).

## D77: Anbernic on BaseOS hands the slow audio and pad close to a helper process (2026-12-09)

- **Decision:** just before a frontend process closes the PCM or the pad devices, it forks a child that keeps only its `/dev/snd/*` and `/dev/input/*` descriptors, execs `/bin/cat` on a pipe and ends when the parent exits. The parent tears down as before. `DEV_deferClose()` in api.c, once per process, called from `SND_quit` and from the h700 `PLAT_quitInput`, gated by `PLAT_deferDeviceClose()` (weak default 0).
- **Why:** Dan found games slow to close on the Plus. Measured on the RG35XX Plus, BaseOS 1.5.5: the last close of the PCM cost about 290 ms and the last close of the three pad devices 250 to 300 ms, out of a 0.61 to 0.79 s game exit. With a second holder of the same open files the PCM close cost 42 ms and the pad close 0 ms, and a reopen right after did not fail.
- **Result (Plus, Dr. Mario GBC, quit from the in-game menu, 2 traced runs):** process gone 290 to 320 ms after the button (was 610 to 790); menu ready 550 to 560 ms (was 660 to 840). The menu now starts about 230 ms later after the game is gone than it did before (was 35 to 50 ms); cause not traced, most likely its first audio or mixer open waiting on the release still running in the helper, which a probe showed blocks about 240 ms. So about half of the saved time is moved, not removed.
- **Earned divergence:** only h700 turns it on, and only when `/etc/baseos-release` exists. TrimUI and Miyoo are unmeasured for this cost and unchanged.
- **Not addressed:** the 250 ms audio open at game start, and the audio close on sleep (`SND_pause`).
Touches: api.c, api.h, h700 platform.c.
