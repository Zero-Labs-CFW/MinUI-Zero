#!/bin/sh
# MinUI Zero launcher entry point for h700 (Anbernic RG35XX Plus / H).
#
# WHY THIS FILE EXISTS. tg5040 and miyoomini have always had a MinUI.pak/launch.sh; h700 did not,
# because our own image starts the launcher by patching muOS's startup.sh instead
# (tools/build-h700-stripped.sh swaps its FRONTEND line for /opt/minui-zero/minui-frontend.sh).
# That works, but it is the only platform where the entry point lives in the OS rather than on the
# card, which (a) breaks the MinUI pak contract every other platform honours and (b) makes the
# frontend un-runnable on any OS layer other than our own muOS strip.
#
# PORTABLE ON PURPOSE. Everything muOS-specific below is guarded by a file test, so this script
# runs unmodified on our own image and on any bare OS layer that merely mounts the card and execs
# this path.
# Things the OS layer owns and this script must NOT duplicate: wifi, ssh, kernel modules, mounts.

# BaseOS (pvaibhav/BaseOS) runs this as its generic frontend (card System/launch_frontend.sh). It owns the
# loader, kernel, display config, radio bring-up and the power cut; everything BaseOS-only below keys on this.
BASEOS=; [ -f /etc/baseos-release ] && BASEOS=1
export BASEOS # paks and tools key on it too (Settings, Device Sync, File Transfer)

# --- where is the card? muOS mounts it at /mnt/mmc; a bare OS layer may use /mnt/sdcard --------
if [ -d /mnt/mmc/.system/h700 ]; then
	SDCARD_PATH="/mnt/mmc"
elif [ -d /mnt/sdcard/.system/h700 ]; then
	SDCARD_PATH="/mnt/sdcard"
else
	# last resort: resolve from our own location, so an unknown mount point still works
	SDCARD_PATH="$(cd "$(dirname "$0")/../../../.." 2>/dev/null && pwd)"
fi
# The binaries are built for /mnt/SDCARD (platform.h), the scene's canonical card path that community paks
# hardcode too (NextUI HOOKS.md). BaseOS links it to its mount; elsewhere link it here, only when the name is free.
# Every path below then uses it, so a rom path handed to minarch matches the prefix it strips.
[ -e /mnt/SDCARD ] || ln -s "$SDCARD_PATH" /mnt/SDCARD 2>/dev/null
[ -d /mnt/SDCARD/.system/h700 ] && SDCARD_PATH="/mnt/SDCARD"
export SDCARD_PATH

export PLATFORM="h700"

# Respawn guard for the background jobs below. BaseOS's init starts this script again if it ever exits or dies, and a
# job left from the previous run must not start a second copy. /tmp/zero-<job>.pid holds a running job's pid.
_running() { _rp=$(cat "/tmp/zero-$1.pid" 2>/dev/null); [ -n "$_rp" ] && kill -0 "$_rp" 2>/dev/null; }

# devmode flag: accept both "devmode" and "devmode.txt" at the card root, matching every other
# card-root flag (flagExists in C does the same). Dev mode = stay-awake + SSH.
devmode() { [ -f "$SDCARD_PATH/devmode" ] || [ -f "$SDCARD_PATH/devmode.txt" ]; }
export SYSTEM_PATH="$SDCARD_PATH/.system/$PLATFORM"
export CORES_PATH="$SYSTEM_PATH/cores"
export BIOS_PATH="$SDCARD_PATH/Bios"
export ROMS_PATH="$SDCARD_PATH/Roms"
export SAVES_PATH="$SDCARD_PATH/Saves"
# macs and windows leave droppings on any card they mount (._* resource forks, .DS_Store, Thumbs.db,
# desktop.ini). MinUI hides them, Device Sync ignores them, and this sweeps them each boot so they do
# not accumulate; known junk names only, never a user file (parity with the Brick launcher, 2026-09-22).
# The Spotlight index, fsevents logs and no-index markers were missed in that port (.Spotlight-V100 left on
# the H after a Mac mount, 2026-11-02): the markers stop a Mac indexing the card at all.
rm -rf "$SDCARD_PATH/.Spotlight-V100" "$SDCARD_PATH/.Trashes" "$SDCARD_PATH/System Volume Information" 2>/dev/null
touch "$SDCARD_PATH/.metadata_never_index" 2>/dev/null
mkdir -p "$SDCARD_PATH/.fseventsd" && touch "$SDCARD_PATH/.fseventsd/no_log" 2>/dev/null
find "$SDCARD_PATH/.fseventsd" -type f ! -name no_log -exec rm -f {} + 2>/dev/null
rm -f "$SDCARD_PATH/.DS_Store" "$SDCARD_PATH"/._* 2>/dev/null
# the & belongs OUTSIDE the subshell: inside it backgrounded only the find, and the sleep 15 ran in the
# foreground of every boot (menu-ready 7 s -> 22 s on the Brick and Smart Pro, 2026-09-22)
_running sweep || { ( sleep 15; while grep -qsx minarch.elf /proc/[0-9]*/comm; do sleep 30; done; nice -n 19 find "$ROMS_PATH" "$BIOS_PATH" "$SAVES_PATH" "$SDCARD_PATH/Collections" \( -name "._*" -o -name ".DS_Store" -o -name "Thumbs.db" -o -name "ehthumbs.db" -o -name "desktop.ini" \) -exec rm -f {} + 2>/dev/null ) &
	echo $! > /tmp/zero-sweep.pid; }
export CHEATS_PATH="$SDCARD_PATH/Cheats"
export USERDATA_PATH="$SDCARD_PATH/.userdata/$PLATFORM"
export SHARED_USERDATA_PATH="$SDCARD_PATH/.userdata/shared"
export LOGS_PATH="$USERDATA_PATH/logs"
# BaseOS: HOME on the card, as NextUI does (nextui/main MinUI.pak/launch.sh:21) and every emu pak here already does
# for its own process, so anything that writes under HOME (an .asoundrc, a tool's dotfile) lands on the writable
# card. BaseOS's dropbear is its own process with its own HOME; Zero's card dropbear (/root/.ssh) never runs there.
[ -n "$BASEOS" ] && export HOME="$USERDATA_PATH"
# zero_rotate_prev_log, zero_rotate_prev_log_cmd and zero_boot_receipt: one copy for every platform. A card without
# it (a partial deploy) gets do-nothing stand-ins: no rotation or receipt, and no "not found" on every launch.
if [ -f "$SDCARD_PATH/.system/res/zero-log.sh" ]; then . "$SDCARD_PATH/.system/res/zero-log.sh"
else zero_rotate_prev_log() { :; }; zero_rotate_prev_log_cmd() { :; }; zero_boot_receipt() { :; }; fi
export DATETIME_PATH="$SHARED_USERDATA_PATH/datetime.txt"
# Time zone on BaseOS is BaseOS's own setting (timedatectl: /data/timezone, applied system-wide at every boot),
# picked in Settings > Date & Time. Nothing exports TZ here, so the menu, games and tools all read that one zone.
# A "timezone" file (or timezone.txt) at the card root is a SEED, the name tg5040 uses: a zone name such as
# America/New_York, handed to BaseOS once and then removed so it cannot overrule a later pick in Settings. A name
# BaseOS rejects stays on the card untouched.
if [ -n "$BASEOS" ]; then
	TZ_SEED="$SDCARD_PATH/timezone"
	[ -f "$TZ_SEED" ] || TZ_SEED="$SDCARD_PATH/timezone.txt"
	if [ -f "$TZ_SEED" ]; then
		timedatectl set-timezone "$(head -1 "$TZ_SEED" | tr -d ' \t\r\n')" 2>/dev/null && rm -f "$TZ_SEED"
	fi
fi

# plus vs h are near-twins and the board name is how we tell them apart. Resolution order matters:
#   1. .system/h700/board, written into the payload by the image build. The image is per-device, so
#      this is the only source that is actually authoritative.
#   2. muOS's own board file, for a rootfs that still has muOS under it.
#   3. plus, as a last resort.
# There is deliberately NO device-tree fallback: this board reports "sun50iw9" for both models, so
# any match against it is a coin flip that reads as certainty (2026-08-27).
# On BaseOS none of those exist and one payload serves every board, so BaseOS's own target id (BASEOS_TARGET,
# exported from /etc/baseos-release by its frontend-session) is the only source. bin/board takes it as is and names
# its row, whose id (without "rg35xx-", as gen-boards.sh writes it) is what platform.c matches exactly. No guess and
# no Plus fallback there: an unknown target keeps its own name, and the check after the log is open says so loudly.
# BaseOS boots each board's stock device tree, not our image's panel timings, so the boards.txt hz column (measured
# on our image) does not apply: the rate is NextUI's per-target table instead (nextui/main
# workspace/h700/platform/platform.c:202-212, DTB-derived or measured on stock timings). The Plus agrees with
# gate 0: fbset 59.257 against NextUI 59.256. An unknown target paces at the boards.txt default below.
DEVICE=""
_bhz=
if [ -n "$BASEOS" ]; then
	_bt=${BASEOS_TARGET:-$(sed -n 's/^BASEOS_TARGET=//p' /etc/baseos-release 2>/dev/null)}
	_bt=$(echo "$_bt" | tr -d '"' | tr 'A-Z' 'a-z')
	DEVICE=$(sh "$SYSTEM_PATH/bin/board" id "$_bt" 2>/dev/null)
	DEVICE=${DEVICE#rg35xx-}
	[ -n "$DEVICE" ] || DEVICE=${_bt:-unknown}
	case "$_bt" in   # nextui/main workspace/h700/platform/platform.c line per value
		rg28xx)     _bhz=57.7317 ;;   # :202
		rg34xx)     _bhz=59.155 ;;    # :203
		rg34xxsp)   _bhz=59.5691 ;;   # :204
		rg35xxplus) _bhz=59.256 ;;    # :205
		rg35xxh)    _bhz=59.032 ;;    # :206
		rg35xxpro)  _bhz=59.032 ;;    # :207
		rg35xxsp)   _bhz=59.524 ;;    # :208
		rg40xxh)    _bhz=59.710 ;;    # :209
		rg40xxv)    _bhz=59.7104 ;;   # :210
		rgcubexx)   _bhz=59.593 ;;    # :211
		rgsp)       _bhz=59.5691 ;;   # :212
	esac
else
	[ -f "$SYSTEM_PATH/board" ] && DEVICE=$(cat "$SYSTEM_PATH/board" 2>/dev/null | tr -d ' \n')
	if [ -z "$DEVICE" ] && [ -f /opt/muos/device/config/board/name ]; then
		DEVICE=$(sed 's/^rg35xx-//' /opt/muos/device/config/board/name 2>/dev/null)
	fi
	[ -n "$DEVICE" ] || DEVICE=plus
fi
export DEVICE

export LD_LIBRARY_PATH="$SYSTEM_PATH/lib:/usr/lib:/lib:$LD_LIBRARY_PATH"
export PATH="$SYSTEM_PATH/bin:$PATH"
# SDL2 here has exactly one video driver ("mali"); the launcher presents through the DE layer, so
# the dummy driver is correct and keeps SDL from initialising a GL context we never use.
export SDL_VIDEODRIVER=dummy
# BaseOS: present through fb0 (platform.c's fbdev path), the interface BaseOS itself draws with, so Zero sends
# no display-engine config to a host that owns it. The DE layer is an A/B for later, on measurement.
[ -n "$BASEOS" ] && export ZERO_H700_FB=1
# DEVICE properties, so they live here rather than being repeated by all 15 emu paks (2026-08-26).
# Panel refresh per board: the hz column of boards.txt (rates and their provenance live there), or on BaseOS the
# per-target rate set with DEVICE above.
_hz=$_bhz
[ -n "$_hz" ] || _hz=$(sh "$SYSTEM_PATH/bin/board" hz 2>/dev/null)
export MINARCH_PANEL_FPS=${_hz:-59.9777}   # an unknown board paces as the Plus
# Occupancy servo (DRC on ring fill, as RetroArch/NextUI do): required on every platform since the
# ring was resized and the loop became video-clocked (2026-10-03). Without it a few ppm of
# match error walks the ring to empty (underruns) or full (blocking = lag). =0 kills it for an A/B.
export ZERO_AUDIO_SERVO=1
# ALSA-direct: pipewire is stripped, and asound.conf routes "default" straight to the codec
# (plug -> hw:0,0). SDL must not go looking for a sound server that is not there.
export SDL_AUDIODRIVER=alsa

mkdir -p "$LOGS_PATH" "$SAVES_PATH" "$SHARED_USERDATA_PATH/.minui" "$USERDATA_PATH" 2>/dev/null
LOG="$LOGS_PATH/launch.txt"
true > "$LOG" 2>/dev/null
# Loud on purpose: a DEVICE no boards.txt row matches runs the Plus layout and flags (no lid, no deep sleep) in
# every binary (platform.c h700_board). bin/board also accepts the "rg35xx-" form, which the C lookup does not.
if [ -z "$(sh "$SYSTEM_PATH/bin/board" id "$DEVICE" 2>/dev/null)" ] || [ "${DEVICE#rg35xx-}" != "$DEVICE" ]; then
	echo "!!! BOARD UNKNOWN: DEVICE=$DEVICE (BASEOS_TARGET=${BASEOS_TARGET:-none}) matches no boards.txt row; running with the Plus defaults !!!" >> "$LOG"
	echo "!!! BOARD UNKNOWN: DEVICE=$DEVICE (BASEOS_TARGET=${BASEOS_TARGET:-none}) !!!" >&2
else
	echo "board: $DEVICE${BASEOS:+ (BaseOS target ${BASEOS_TARGET:-?})}" >> "$LOG"
fi

# --- board pins the Plus kernel does not own -------------------------------------------------------
# Same block as tools/h700-strip/minui-frontend.sh (keep them in sync; the full register citations live
# there). Each line reproduces what that board's OWN muOS kernel does at probe (research 2026-09-25):
#  RG40XX H/V: LED MCU power PE5 (gpio 133) + PI7 (263) driven LOW, so the RGB LEDs are dark. 40XX only:
#   on the RG35XX H the same two pins are USB power.
#  RG35XX SP: WiFi enable PG18 (gpio 210) driven HIGH; muOS's SP tree dropped the wlan_regon entry.
# sysfs first; these kernels have no GPIO_SYSFS, so the fallback is busybox devmem on the PIO registers
# (base 0x0300b000, bank n at +n*0x24, 4-bit CFG field per pin at (pin/8)*4, DAT at +0x10). It changes
# one field and one bit, and on any doubt (a sysfs that refuses the pin, no pio node, no devmem, a pin a
# peripheral owns, a readback mismatch) leaves the pin as it was and logs why. Not device-tested.
PIO_BASE=0x0300b000
PIO_DT=/proc/device-tree/soc@03000000/pinctrl@0300b000
_devmem() { if command -v devmem >/dev/null 2>&1; then devmem "$@"; else busybox devmem "$@"; fi; }
_pin() { # <gpio> <low|high>
	if [ -e /sys/class/gpio/export ]; then
		[ -e /sys/class/gpio/gpio$1 ] || echo $1 2>/dev/null > /sys/class/gpio/export   # 2> first: a failed > still prints
		echo $2 2>/dev/null > /sys/class/gpio/gpio$1/direction && { echo "pin $1 $2: sysfs" >> "$LOG"; return 0; }
		# a kernel WITH gpio sysfs that refuses the pin has a driver owning it: never override that via devmem
		echo "pin $1 $2: NOT driven (sysfs refused it)" >> "$LOG"; return 1
	fi
	grep -q sun50iw9p1-pinctrl "$PIO_DT/compatible" 2>/dev/null || { echo "pin $1 $2: NOT driven (no pio at $PIO_BASE)" >> "$LOG"; return 1; }
	_pb=$(( PIO_BASE + ($1 / 32) * 0x24 )); _pn=$(( $1 % 32 )); _pw=0; [ "$2" = high ] && _pw=1
	_pcfg=$(( _pb + (_pn / 8) * 4 )); _psh=$(( (_pn % 8) * 4 )); _pdat=$(( _pb + 0x10 ))
	# every devmem answer is format-checked BEFORE any arithmetic: a bad value in $(( )) aborts this shell
	_pc=$(_devmem $_pcfg 32 2>/dev/null); _pd=$(_devmem $_pdat 32 2>/dev/null)
	case "$_pc:$_pd" in 0x*:0x*) ;; *) echo "pin $1 $2: NOT driven (devmem unavailable)" >> "$LOG"; return 1 ;; esac
	case $(( ($_pc >> _psh) & 15 )) in 0|1|7) ;; *) echo "pin $1 $2: NOT driven (owned by a peripheral, cfg $_pc)" >> "$LOG"; return 1 ;; esac
	_devmem $_pdat 32 $(( ($_pd & ~(1 << _pn)) | (_pw << _pn) )) 2>/dev/null && \
		_devmem $_pcfg 32 $(( ($_pc & ~(15 << _psh)) | (1 << _psh) )) 2>/dev/null
	_pc=$(_devmem $_pcfg 32 2>/dev/null); _pd=$(_devmem $_pdat 32 2>/dev/null)
	case "$_pc:$_pd" in 0x*:0x*) ;; *) _pc=0x0; _pd=0x0 ;; esac
	if [ $(( ($_pc >> _psh) & 15 )) = 1 ] && [ $(( ($_pd >> _pn) & 1 )) = $_pw ]; then
		echo "pin $1 $2: devmem (cfg $(printf 0x%08x $_pcfg) = $_pc, dat $(printf 0x%08x $_pdat) = $_pd)" >> "$LOG"
	else
		echo "pin $1 $2: devmem write NOT confirmed (cfg $_pc, dat $_pd)" >> "$LOG"; return 1
	fi
}
# the board's pins column in boards.txt (RG40XX H/V: 133 and 263 low; RG35XX SP: 210 high)
# Not on BaseOS: it boots each board's own stock kernel and device tree, which set these pins themselves (the reason
# this block exists is that our image runs the Plus kernel on every board). Unverified per board there.
[ -n "$BASEOS" ] || for _p in $(sh "$SYSTEM_PATH/bin/board" pins 2>/dev/null | tr , ' '); do
	[ "$_p" = - ] || _pin "${_p%%:*}" "${_p#*:}"
done
# BaseOS, RGB LED boards: the stock kernel leaves the LED MCU powered, so drop its rail (axp2202 mcu_pwr) and the
# LEDs stay dark, the LEDs-off default. 0 is off: NextUI's bin/suspend cuts the same rail with 0 so the LEDs go
# dark in sleep (nextui/main skeleton/SYSTEM/h700/bin/suspend:22-24). The Plus has no such node (gate 0).
_mcu=/sys/class/power_supply/axp2202-battery/mcu_pwr
[ -n "$BASEOS" ] && [ -e "$_mcu" ] && { echo 0 > "$_mcu" 2>/dev/null; echo "leds: mcu_pwr $(cat "$_mcu" 2>/dev/null)" >> "$LOG"; }

# --- clock: the board has no battery-backed RTC, so a cold boot starts in 1970 ----------------
if [ "$(date +%Y)" -lt 2025 ] && [ -f "$DATETIME_PATH" ]; then
	date -s "$(cat "$DATETIME_PATH")" >/dev/null 2>&1
fi

# --- audio codec: unmute + restore the mixer baseline BEFORE the launcher reads it ------------
# minui reads the codec volume exactly once at startup. muOS restores the mixer in a BACKGROUNDED
# pipewire.sh, which races that read and loses often enough to boot dead silent (found live
# 2026-08-06). Do it here, synchronously, before anything reads. Absent on a non-muOS OS layer,
# which is fine: alsactl restore with no state file is a no-op.
# BaseOS sets no mixer and has no state file: route by control name instead (bin/codec-route; the speaker
# switch stays BaseOS's), then apply_volume below sets the level.
if [ -n "$BASEOS" ]; then
	sh "$SYSTEM_PATH/bin/codec-route"
else
	for _st in /opt/muos/device/control/asound.state /var/lib/alsa/asound.state; do
		[ -f "$_st" ] && { alsactl -U -f "$_st" restore >/dev/null 2>&1; break; }
	done
fi

# Re-assert the USER's saved volume over that baseline, at every process boundary below. The only
# muter is PWR_enterSleep (raw 0) and its un-mute lives in the SAME process; if that process is
# replaced while muted (faux-sleep then relaunch, a crash, a dev deploy) nobody writes the level
# back and the codec stays at 0 into the next game. Captured live 2026-08-10.
VOL_FILE="$USERDATA_PATH/volume"   # UI 0-20, written by libmsettings SetVolume
apply_volume() {
	[ -f "$VOL_FILE" ] || return 0
	_ui=$(cat "$VOL_FILE" 2>/dev/null)
	case "$_ui" in ''|*[!0-9]*) return 0 ;; esac   # ignore a garbage or partial file
	[ "$_ui" -gt 20 ] && _ui=20
	# The codec by card id, as libmsettings opens it (hw:audiocodec, then hw:0): index 0 is not promised to be it.
	_ac=audiocodec; [ -e /proc/asound/audiocodec ] || _ac=0
	if [ -n "$BASEOS" ]; then
		# BaseOS pins and locks 'digital volume' while a PCM is open (its asound.conf), so the level is the
		# lineout stage there, as in libmsettings (VOL_CTL).
		amixer -c "$_ac" sset 'lineout volume' $(( (_ui * 31 + 10) / 20 )) >/dev/null 2>&1   # UI 0-20 -> raw 0-31
	else
		amixer -c "$_ac" sset 'digital volume' $(( _ui * 63 / 20 )) >/dev/null 2>&1   # UI 0-20 -> raw 0-63
	fi
}
apply_volume

# --- the thesis: own the governor. schedutil, and minui/minarch write the ceiling on top -------
echo schedutil > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null
echo "governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)" >> "$LOG"
# BaseOS: keep the cores out of cpu-sleep-0. That state stops a core's own timer and leans on the sun4i_tick
# broadcast timer to wake it; on the Plus the wake-up is eventually lost and every timer in the system stops
# (frozen frame, buzzing audio, "rcu_sched kthread starved" in the kernel log). Measured 2026-12-04: five stalls
# 5 to 20 min in with the state on (four in Contra, one with no game), none in 55 min with it off. WFI stays.
# Only measured under BaseOS's kernel, so only applied there.
if [ -n "$BASEOS" ]; then
	for _s in /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state[1-9]*; do
		[ "$(cat "$_s/name" 2>/dev/null)" = cpu-sleep-0 ] && echo 1 > "$_s/disable" 2>/dev/null
	done
	echo "cpuidle: cpu-sleep-0 disable $(cat /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state1/disable 2>/dev/null | tr '\n' ' ')" >> "$LOG"
fi
# Cap at 1512 MHz, the highest step the Plus/H trees list and our game brackets use. The SP, Pro
# and 40XX device trees add 1608/1704 MHz steps, and nothing else capped the menu, tools or boot, so
# those boards could run past verified stock (the no-overclock rule). minarch writes lower ceilings
# per game on top of this (audit 2026-09-25). The cap is the kernel's own top step when that is lower (BaseOS
# runs the stock device trees, whose tables are not read yet): min(top, 1512000), from the table at runtime.
_cap=1512000
for _f in $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null); do
	case "$_f" in ''|*[!0-9]*) continue ;; esac
	[ "${_top:-0}" -lt "$_f" ] && _top=$_f
	{ [ -z "$_low" ] || [ "$_low" -gt "$_f" ]; } && _low=$_f
done
[ -n "$_top" ] && [ "$_top" -lt "$_cap" ] && _cap=$_top
# BaseOS boots on the performance governor (gate 0, the Plus: OPP 480000..1512000), so the floor is not known to be
# the lowest step: put it there, as NextUI's governor.sh does, so schedutil can idle all the way down.
# Also run after every game: it leaves its last ceiling behind (as low as the floor) and a raised floor
# (ZERO_GAME_FLOOR, or the ceiling itself once a slip pinned it). The menu gets the full range back.
_cpu_restore() {
	[ -n "$BASEOS" ] && [ -n "$_low" ] && echo $_low > /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq 2>/dev/null
	echo $_cap > /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null
}
_cpu_restore
# In-game clock floor (platform.c PLAT_setCPUMaxFreq): the highest step that runs at the lowest step voltage, read
# from the kernel OPP table, so holding it costs nothing per cycle (the Plus: 480/720/936 MHz all at 900 mV, MEASURED
# 2026-12-04). Without it schedutil sits at 480-720 under a vblank-locked game and never climbs out of 30 fps.
# No table (debugfs not mounted) = no floor exported, and the platform leaves scaling_min_freq alone.
_v0=$(cat /sys/kernel/debug/opp/cpu0/opp:${_low}000/u_volt_target 2>/dev/null)
if [ -n "$BASEOS" ] && [ -n "$_v0" ]; then
	_free=$_low
	for _f in $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null); do
		case "$_f" in ''|*[!0-9]*) continue ;; esac
		[ "$_f" -gt "$_free" ] && [ "$_f" -le "$_cap" ] && [ "$(cat /sys/kernel/debug/opp/cpu0/opp:${_f}000/u_volt_target 2>/dev/null)" = "$_v0" ] && _free=$_f
	done
	export ZERO_GAME_FLOOR=$_free
	echo "game clock floor: $_free kHz at $_v0 uV" >> "$LOG"
fi
echo "cpu ceiling: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null) of $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null)" >> "$LOG"
# Same rule for the GPU: 648 MHz, the Plus tree's top. The H/Pro/SP/40XX trees add 756 MHz at 1.000 V
# (stock tops at 696). Mirrors minui-frontend.sh (2026-09-28).
for _g in /sys/class/devfreq/*gpu*; do
	[ -w "$_g/max_freq" ] && echo 648000000 > "$_g/max_freq" 2>/dev/null
	echo "gpu ceiling: $_g $(cat "$_g/max_freq" 2>/dev/null) of $(cat "$_g/available_frequencies" 2>/dev/null)" >> "$LOG"
done

# --- wifi + ssh, opt-in, and portable across OS layers -------------------------------------------
# THIS LIVES HERE, NOT IN THE OS LAYER. It used to sit in the OS-side minui-frontend.sh, which meant
# a rootfs that did not ship that script had no networking at all and, worse, no ssh, which is the
# only diagnostic when a boot fails on a device whose kernel has no framebuffer console. Keeping it
# on the card also means it works unchanged on any OS layer, since wifi.txt lives on the card too.
#
# Credentials are USER-SUPPLIED and never baked into an image: wifi.txt at the card root, one
# "SSID:password" line, # comments. No wifi.txt means none of this runs and the radio stays down,
# which is the efficient default MinUI wants anyway.
WIFI_TXT="$SDCARD_PATH/wifi.txt"
# BaseOS: Bluetooth off, the radios-off default. rcS loads rtl_btlpm (v1.5.4 rcS:189) and never blocks it, and Zero
# has no Bluetooth use. Run by its own job below once the radio has settled (wlan0 up, rcS's radio steps done), with
# or without wifi.txt. A board with no Bluetooth rfkill entry makes it a no-op. An A/B for the idle drain, not yet measured.
_bt_off() {
	if command -v rfkill >/dev/null 2>&1; then rfkill block bluetooth 2>/dev/null
	else for _r in /sys/class/rfkill/rfkill*; do [ "$(cat "$_r/type" 2>/dev/null)" = bluetooth ] && echo 0 > "$_r/state" 2>/dev/null; done; fi
	echo "radio: bluetooth blocked" >> "$LOG"
}
# a board with no radio (bin/board radio: the RG28XX) skips the bring-up and the monitor, as minui-frontend.sh does
# Not again on a respawn while the previous run's bring-up or reconnect monitor is alive.
# A launcher that died in a game left the D76 marker (and the rfkill block) behind, and every bring-up would exit on
# it until a reboot. No game is ours here, so drop it. When the previous run's bring-up or monitor is still alive
# the block below is skipped, so start the radio from here.
if [ -f /tmp/game-wifi-off ]; then
	rm -f /tmp/game-wifi-off
	{ _running wifi || _running wifimon; } && sh "$SYSTEM_PATH/bin/wifi-up.sh" >/dev/null 2>&1 &
fi
_running wifi || _running wifimon || { ( if [ -f "$WIFI_TXT" ] && [ "$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)" != none ]; then
	_line=$(tr -d '\r' < "$WIFI_TXT" | sed "1s/^$(printf '\357\273\277')//;/^#/d;/^[[:space:]]*\$/d" | head -1)
	_ssid=${_line%%:*}; _psk=${_line#*:}
	if [ -n "$_ssid" ] && [ "$_ssid" != "$_line" ]; then
		# The connect itself (muOS network.sh, or wpa_supplicant + udhcpc on a bare layer) lives in
		# bin/wifi-up.sh, moved 2026-09-16 so Tools > WiFi can run the same step on TURN ON without a
		# reboot. The monitor below stays here: it is per boot, and it already stops when wifi.txt goes.
		sh "$SYSTEM_PATH/bin/wifi-up.sh"
		# RECONNECT MONITOR. The bring-up is one-shot on both layers, and one bad roll on early boot
		# left the device offline until the next reboot (seen live 2026-08-10). NOTE: ifconfig, not
		# `ip`: this busybox has no ip applet (verified 2026-08-27), so the old check silently
		# succeeded forever and the monitor never fired.
		( _down=0
		  while : ; do
			sleep 45
			[ -f "$WIFI_TXT" ] || continue
			[ -f /tmp/game-wifi-off ] && { _down=0; continue; } # off on purpose while a game runs (below)
			# Online = carrier AND an address. The address alone stays on wlan0 after `ifconfig wlan0 down` (seen on
			# the Plus 2026-12-04: radio down, no supplicant, "inet addr" still listed), so this never retried.
			if [ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" = up ] && ifconfig wlan0 2>/dev/null | grep -q "inet addr"; then _down=0; continue; fi
			_down=$((_down + 1))
			if [ "$_down" -ge 2 ]; then
				echo "wifi monitor: offline, retrying" >> "$LOG"
				if [ -x /opt/muos/script/system/network.sh ]; then
					/opt/muos/script/system/network.sh connect >> "$LOG" 2>&1
				elif ! pgrep wpa_supplicant >/dev/null 2>&1; then
					# no supplicant at all (a sleep teardown whose wake bring-up did not run): a new lease cannot
					# help, so the whole bring-up again. It kills any leftover client itself.
					sh "$SYSTEM_PATH/bin/wifi-up.sh" start
				else
					# one client: -b left a new one in the background on every retry that got no lease (WiFi audit,
					# 2026-11-30). By comm: this rootfs has no pidof.
					for _c in /proc/[0-9]*/comm; do
						{ read -r _n < "$_c"; } 2>/dev/null && [ "$_n" = udhcpc ] && { _k=${_c#/proc/}; kill "${_k%/comm}" 2>/dev/null; }
					done
					udhcpc -i wlan0 -b >> "$LOG" 2>&1 # no -q: stays and renews the lease (Fable review)
				fi
				_down=0
			fi
		  done ) &
		echo $! > /tmp/zero-wifimon.pid
	fi
  fi
  # BaseOS: no card dropbear. BaseOS runs its own SSH, and its root filesystem is read-only, so /root/.ssh
  # below could not take the key anyway.
  if [ -z "$BASEOS" ]; then
  # SSH via dropbear, key-auth only. A release image ships no key, so this is opt-in exactly like
  # wifi: drop your public key at the card root as authorized_keys. The card is the only writable
  # surface a user has before ssh works, so requiring them to edit /root/.ssh first is a
  # chicken-and-egg. No key means no daemon at all rather than an idle listening port.
  mkdir -p /root/.ssh 2>/dev/null
  [ -s "$SDCARD_PATH/authorized_keys" ] && cp "$SDCARD_PATH/authorized_keys" /root/.ssh/authorized_keys 2>/dev/null
  chmod 700 /root/.ssh 2>/dev/null; chmod 600 /root/.ssh/authorized_keys 2>/dev/null
  DBM="$SYSTEM_PATH/bin/dropbearmulti"
  DBKEY="$USERDATA_PATH/dropbear_ed25519_host_key"
  if [ -x "$DBM" ] && [ -s /root/.ssh/authorized_keys ] && ! pgrep dropbearmulti >/dev/null 2>&1; then
	[ -f "$DBKEY" ] || "$DBM" dropbearkey -t ed25519 -f "$DBKEY" 2>/dev/null
	"$DBM" dropbear -s -r "$DBKEY" -p 22 2>/dev/null   # -s: key-only, never a password (2026-09-24)
	# STAY AWAKE while SSH is up (Dan, 2026-09-08). The h700 has no deep sleep, so MinUI's idle
	# escalation POWERS IT OFF after ~2 min, which killed every remote debug session. STAY_AWAKE_PATH
	# is honored by PWR_preventAutosleep (shared api.c), and blocking autosleep also blocks that
	# power-off. Only reached when a key is present, i.e. the user opted into SSH; a release image
	# ships no key and never touches this. Only with wifi.txt, and marked for Settings > WiFi Off, as in
	# minui-frontend.sh (the image entry point; this one is the own rootfs's, WiFi audit 2026-11-30).
	touch /tmp/stay_awake.wifi 2>/dev/null
	[ -f "$WIFI_TXT" ] && touch /tmp/stay_awake 2>/dev/null
  fi
  fi
  # The connect above returns before the lease: give it up to 30 s so the line carries the address. "dropbear" also
  # matches our dropbearmulti; BaseOS's own daemon is plain dropbear, and this read ssh=down with SSH up.
  _n=0
  while [ -f "$WIFI_TXT" ] && [ "$_n" -lt 15 ] && ! ifconfig wlan0 2>/dev/null | grep -q "inet addr"; do sleep 2; _n=$((_n + 1)); done
  echo "net: $(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p') ssh=$(pgrep dropbear >/dev/null && echo up || echo down) awake=$([ -f /tmp/stay_awake ] && echo y || echo n)" >> "$LOG"
) &
	echo $! > /tmp/zero-wifi.pid; }

# --- radio off by default on BaseOS ------------------------------------------------------------------
# With no wifi.txt the radio should be off, but BaseOS brings it up itself, in the background and after this script
# starts: rcS loads 8821cs no earlier than 2.25 s of uptime (v1.5.4; 3.8 s on main), retries once after a 5 s
# power-off on a slow radio, and ends with `rfkill unblock wifi; ip link set wlan0 up`. Blocking now would be undone,
# so wait for that last step (wlan0 present and up, or 40 s), then take it down. No rmmod: Settings > WiFi On and
# Device Sync bring it back with rfkill unblock and an up, which an unloaded module would not survive.
if [ -n "$BASEOS" ] && [ ! -f "$WIFI_TXT" ] && [ "$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)" != none ] \
	&& ! _running radiooff; then
	( _n=0
	  while [ "$_n" -lt 80 ]; do
		[ -f "$WIFI_TXT" ] && exit 0   # turned on meanwhile (Settings > WiFi)
		_fl=$(cat /sys/class/net/wlan0/flags 2>/dev/null)
		case "$_fl" in 0x*) [ $(( _fl & 1 )) = 1 ] && break ;; esac   # IFF_UP
		sleep 0.5 2>/dev/null || sleep 1
		_n=$((_n + 1))
	  done
	  sleep 1   # BaseOS's step ends right after the up
	  [ -f "$WIFI_TXT" ] && exit 0
	  [ -d /sys/class/net/wlan0 ] || { echo "radio: no wlan0 after 40 s, nothing to turn off" >> "$LOG"; exit 0; }
	  ip link set wlan0 down 2>/dev/null || ifconfig wlan0 down 2>/dev/null
	  if command -v rfkill >/dev/null 2>&1; then rfkill block wifi 2>/dev/null
	  else for _r in /sys/class/rfkill/rfkill*; do [ "$(cat "$_r/type" 2>/dev/null)" = wlan ] && echo 0 > "$_r/state" 2>/dev/null; done; fi
	  echo "radio: wifi off (no wifi.txt)" >> "$LOG" ) &
	echo $! > /tmp/zero-radiooff.pid
fi
# Bluetooth off on BaseOS, on its own so no wifi.txt state can skip it (a wifi.txt with no usable line, or Settings >
# WiFi On during the wait above). Same wait as above: wlan0 up or 40 s, then rcS's radio steps are done.
if [ -n "$BASEOS" ] && [ "$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)" != none ] && ! _running btoff; then
	( _n=0
	  while [ "$_n" -lt 80 ]; do
		_fl=$(cat /sys/class/net/wlan0/flags 2>/dev/null)
		case "$_fl" in 0x*) [ $(( _fl & 1 )) = 1 ] && break ;; esac   # IFF_UP
		sleep 0.5 2>/dev/null || sleep 1
		_n=$((_n + 1))
	  done
	  sleep 1
	  _bt_off ) &
	echo $! > /tmp/zero-btoff.pid
fi
# Zero's boot logo, once per BaseOS card (bin/bootlogo has the rules). After the menu is up, at idle priority: the
# first boot shows the stock logo and every later one shows ours.
if [ -n "$BASEOS" ] && [ ! -f "$USERDATA_PATH/bootlogo-done" ] && ! _running bootlogo; then
	( sleep 20; nice -n 19 sh "$SYSTEM_PATH/bin/bootlogo" >> "$LOG" 2>&1 ) &
	echo $! > /tmp/zero-bootlogo.pid
fi

# --- boot-time readahead ----------------------------------------------------------------------
# The FIRST launch after a boot is the slow one: everything it touches is cold on a ~10MB/s card.
# MEASURED 2026-08-10: 4348ms cold vs 707ms warm. Pull that fixed cost into the seconds after boot
# while the user is reading the menu. Page cache only: nothing stays resident, the kernel evicts
# under pressure, and it costs nothing the thesis measures.
#
# NOT libmali.so (42.5MB): it was in this list on the assumption SDL dlopens it, but we run with
# SDL_VIDEODRIVER=dummy, that driver is absent from this SDL build, video init fails and we present
# through the DE hardware scaler. VERIFIED on-device 2026-08-26 in both the menu and a running game:
# no libmali/EGL/GLES mapping, no /dev/mali0 fd. Reading it was pure waste at every boot.
# BaseOS has no SDL2 of its own: the payload bundles it in $SYSTEM_PATH/lib, so warm those copies there.
_running readahead || { ( LOG="$LOG" nice -n 19 sh -c '
	sleep 3
	N=0; L=/usr/lib; [ -f /etc/baseos-release ] && L="$SYSTEM_PATH/lib"
	for f in "$L/libSDL2-2.0.so.0" "$L/libSDL2_image-2.0.so.0" \
	         "$L/libSDL2_ttf-2.0.so.0" "$SYSTEM_PATH/bin/minarch.elf" \
	         "$SYSTEM_PATH/lib/libmsettings.so"; do
		[ -f "$f" ] && cat "$f" > /dev/null 2>&1 && N=$((N + 1))
	done
	echo "readahead: $N of 5 files warm, SDL from $L" >> "$LOG"
	R="$SHARED_USERDATA_PATH/.minui/recent.txt"
	if [ -f "$R" ]; then
		T=$(sed -n "1p" "$R" | sed -n "s/.*(\([A-Z0-9]*\)).*/\1/p")
		[ -n "$T" ] && [ -f "$SYSTEM_PATH/paks/Emus/$T.pak/launch.sh" ] && \
			C=$(grep -o "[a-z0-9_-]*_libretro\.so" "$SYSTEM_PATH/paks/Emus/$T.pak/launch.sh" | head -1) && \
			[ -n "$C" ] && [ -f "$CORES_PATH/$C" ] && cat "$CORES_PATH/$C" > /dev/null 2>&1
	fi
' >/dev/null 2>&1 ) &
	echo $! > /tmp/zero-readahead.pid; }

# --- power off ---------------------------------------------------------------------------------
# The AXP register write is how this board actually powers down; a plain poweroff reboots it.
# Nothing may still be writable when the power goes (H700 sweep 2026-09-28, muOS HEAD halt.sh order, same as
# minui-frontend.sh): save the clock, sync, then per writable block filesystem, cards first and root last, kill
# every process still using it except this shell, which runs from the card (never done for root), and remount it
# read-only; a mount that refuses stays as it was, and a 15 s backstop cuts power if a remount hangs. cd / first:
# this script runs from its pak folder, and that cwd alone would hold the card.
# BaseOS is different: its poweroff records the request and init's shutdown (rcK) runs axp-off, which cuts power at
# the PMIC once every persistent filesystem is read-only. `poweroff -f` skips init, so rcK never runs and the device
# restarts instead; there it is a bare poweroff (the backstop too), with no register write and no halt.sh. Only the
# card is remounted here on BaseOS: / and /data are its own, rcK still writes /data/random-seed, and axp-off remounts
# what is left. Our stderr may be a card file (BaseOS entry, System/launch_frontend.sh), and a file open for writing
# refuses the read-only remount: drop it before anything forks.
power_off() {
	[ "$(date +%Y)" -ge 2025 ] && date +'%F %T' > "$DATETIME_PATH" 2>/dev/null
	sync
	cd /
	exec >/dev/null 2>&1
	if [ -n "$BASEOS" ]; then
		( sleep 15; poweroff ) >/dev/null 2>&1 &
	else
		( sleep 15; echo 0x1801 > /sys/class/axp/axp_reg; poweroff -f ) >/dev/null 2>&1 &
	fi
	_bs=$!
	# The backstop forks from this card-run shell and inherits its open script fd, so fuser lists it (and its
	# sleep) as a card user: spare both. Killing the subshell left a hung remount with no power cut; killing
	# only its sleep would cut power AT ONCE, before the remount (code review, 2026-10-05).
	_spare() { [ "$1" = "$$" ] || [ "$1" = "$_bs" ] || [ "$(awk '{print $4}' "/proc/$1/stat" 2>/dev/null)" = "$_bs" ]; }
	for _m in $(awk '$1 ~ /^\/dev\// && $3 ~ /^(ext2|ext3|ext4|vfat|msdos|exfat)$/ && $4 !~ /^ro(,|$)/ {
			if (!($1 in t) || length($2) < length(t[$1])) t[$1] = $2 }
		END { for (d in t) if (t[d] != "/") print t[d]; for (d in t) if (t[d] == "/") print t[d] }' /proc/mounts 2>/dev/null); do
		[ -n "$BASEOS" ] && { [ "$_m" = / ] || [ "$_m" = /data ]; } && continue
		[ "$_m" = / ] || for _p in $(fuser -m "$_m" 2>/dev/null); do _spare "$_p" || kill -9 "$_p" 2>/dev/null; done
		for _t in 1 2 3; do mount -o remount,ro "$_m" 2>/dev/null && break; sleep 1; done   # a killed writer exits a moment later
	done
	sync
	if [ -n "$BASEOS" ]; then
		# PLAT_powerOff blanks fb0 before it exits; again here for a power-off that did not come through it, so the
		# last frame is not left on the panel while init shuts down.
		cat /dev/zero > /dev/fb0
		poweroff
		sleep 30   # init's shutdown kills this shell long before this ends
		poweroff -f   # only when init never took the request: a restart beats a menu on a read-only card
	fi
	echo 0x1801 > /sys/class/axp/axp_reg 2>/dev/null
	[ -x /opt/muos/script/system/halt.sh ] && /opt/muos/script/system/halt.sh poweroff 2>/dev/null
	poweroff -f
}

# Boot receipt, DEV CARDS ONLY (devmode.txt at the card root): kernel seconds at menu launch, one ~40-byte line
# per boot, costs users nothing. Taken before boot-to-game, as minui-frontend.sh does, so a resumed game's play
# time never lands in it. (It sat inside the WiFi monitor's subshell until 2026-10-30, so it only ran with WiFi on.)
devmode && zero_boot_receipt

# WIFI OFF DURING GAMES (D76, 2026-12-08), as TrimUI does (D68). There it fixed a crackle; here it is for
# battery and one rule on every device (Dan), and the saving is unmeasured. Only emulators: Tools (Device Sync,
# File Transfer) keep the network. Bare layer only (BaseOS): muOS runs its own keepalive, which would fight
# it. .userdata/shared/keep-wifi-in-games opts out (SSH debugging mid-game). The marker keeps bin/wifi-up.sh
# and the reconnect monitor from starting the radio again; bin/suspend only restores a supplicant that was
# running, so a sleep in a game wakes with WiFi still off. Only with wifi.txt present: WiFi off in Settings
# (wifi.txt.off) or never set up is left alone, and nothing is restored that this did not turn off.
# NEVER ON THE LAUNCH PATH (Dan, 2026-12-08: the first version made opening and closing games slow). Turning the
# radio off took 1.25 s on the Plus before the game could start (1.0 s of it waiting for the supplicant to exit),
# so it runs in the background now and the game starts at once. Back on is TrimUI's shape (D68): a few seconds
# after the menu is up, not in the same instant it starts; /tmp/wifi-restore-pending holds the job's number, a
# game started meanwhile removes it, and the job only acts on its own number.
GAME_WIFI_OFF=0
GAME_WIFI_SEQ=0
GAME_WIFI_OFF_PID=
game_wifi_off() { # $1 = the command (or pak) about to run
	GAME_WIFI_OFF=0
	case "$1" in *"/Emus/"*) ;; *) return 0 ;; esac
	[ -f "$WIFI_TXT" ] && [ ! -f "$SHARED_USERDATA_PATH/keep-wifi-in-games" ] && [ ! -x /opt/muos/script/system/network.sh ] || return 0
	GAME_WIFI_OFF=1
	touch /tmp/game-wifi-off
	rm -f /tmp/wifi-restore-pending # the previous game's restore has not run yet: it never will
	# a bring-up still running (boot with auto-resume, or the previous game exit) dies first, or it starts the
	# supplicant again behind us. Device Sync's background reconnect too (it runs for up to 40 s after the pak
	# exits and does not know the marker); the restore at game exit brings the home network back instead.
	( for _c in /proc/[0-9]*/cmdline; do
		case "$(tr '\0' ' ' < "$_c" 2>/dev/null)" in *bin/wifi-up.sh*|*"sync-net.sh restore-wifi"*) _k=${_c#/proc/}; kill "${_k%/cmdline}" 2>/dev/null ;; esac
	  done
	  sh "$SYSTEM_PATH/bin/wifi-up.sh" stop
	  command -v rfkill >/dev/null 2>&1 && rfkill block wifi 2>/dev/null # wifi-up.sh unblocks it
	  echo "wifi: off for the game" >> "$LOG" ) >/dev/null 2>&1 &
	GAME_WIFI_OFF_PID=$!
}
game_wifi_on() {
	[ "$GAME_WIFI_OFF" = 1 ] || return 0
	GAME_WIFI_OFF=0
	rm -f /tmp/game-wifi-off
	[ -f /tmp/poweroff ] && return 0 # the game asked for power off
	GAME_WIFI_SEQ=$((GAME_WIFI_SEQ + 1))
	echo "$GAME_WIFI_SEQ" > /tmp/wifi-restore-pending
	( sleep 3
	  { read -r _t < /tmp/wifi-restore-pending; } 2>/dev/null && [ "$_t" = "$GAME_WIFI_SEQ" ] && [ ! -f /tmp/poweroff ] || exit 0
	  rm -f /tmp/wifi-restore-pending
	  # a game that lasted under a second: let its off finish first (bounded, 5 s)
	  _i=0; while kill -0 "$GAME_WIFI_OFF_PID" 2>/dev/null && [ "$_i" -lt 25 ]; do sleep 0.2 2>/dev/null || sleep 1; _i=$((_i + 1)); done
	  exec sh "$SYSTEM_PATH/bin/wifi-up.sh" >/dev/null 2>&1 ) &
}

# --- boot straight into the game ---------------------------------------------------------------
# MinUI quicksaves on power-off and resumes on the next boot, but the resume normally goes through
# the launcher: it starts, reads the marker, writes /tmp/next and exits, so a resume pays a full
# launcher startup and a menu frame the user never wanted. Do it here instead.
#
# The contract is the launcher's own (minui.c autoResume): the marker holds a card-relative rom
# path, it is consumed EXACTLY ONCE (unlink before launching, so a crash cannot resume-loop), and
# slot 9 tells minarch to load the auto-save. Every failure falls through to the normal path.
AUTO_RESUME="$SHARED_USERDATA_PATH/.minui/auto_resume.txt"
if [ -f "$AUTO_RESUME" ]; then
	_rel=$(head -1 "$AUTO_RESUME" 2>/dev/null)
	_rom="$SDCARD_PATH$_rel"
	# The tag as getEmuName (utils.c) reads it: the first folder under Roms, the part inside its last
	# "(...)", else the whole name (bare "Roms/GB/"). Never the rom's own subfolder: a game in
	# "Roms/Game Boy Advance (GBA)/Hacks (GB)/" belongs to GBA.
	_top=${_rel#/Roms/}
	[ "$_top" != "$_rel" ] && _top=${_top%%/*} || _top=""
	_tag=$(echo "$_top" | sed 's/.*(//; s/).*//')
	_pak="$SYSTEM_PATH/paks/Emus/$_tag.pak/launch.sh"
	# Only a shipped pak takes this shortcut, and only then is the marker consumed here. Anything else
	# (a community pak on the card) keeps the marker for the launcher's autoResume, which resolves it
	# through getEmuPath and consumes it there.
	if [ -n "$_rel" ] && [ -f "$_rom" ] && [ -n "$_tag" ] && [ -f "$_pak" ]; then
		rm -f "$AUTO_RESUME"; sync
		echo "boot-to-game: $_tag <- $_rel" >> "$LOG"
		echo 9 > /tmp/resume_slot.txt
		apply_volume
		zero_rotate_prev_log "$_pak"
		game_wifi_off "$_pak" # the boot bring-up above may be mid-connect: this stops it
		sh "$_pak" "$_rom" >> "$LOG" 2>&1
		game_wifi_on
		_cpu_restore
		[ -f /tmp/poweroff ] && { echo "poweroff requested (boot-to-game)" >> "$LOG"; power_off; }
	fi
fi

AUTO_PATH="$USERDATA_PATH/auto.sh"
[ -f "$AUTO_PATH" ] && "$AUTO_PATH"

cd "$(dirname "$0")"

#######################################

# THE LAUNCH LOOP. Ported verbatim from the h700 frontend script rather than from tg5040, because
# the two platforms genuinely differ and the h700 semantics are the audited ones:
#   - tg5040 ends the loop by unlinking /tmp/minui_exec in PLAT_powerOff.
#   - h700 PLAT_powerOff drops /tmp/poweroff instead, so the loop can tell a real power-off request
#     from an ordinary game or menu exit. Without that distinction an in-game power-off looked like
#     a quit and relaunched the same game (audit 2026-08-07).
# A first draft of this file used the tg5040 marker, which would have left the power-off path
# working only by accident and dropped the fail-retry below entirely (caught 2026-08-26).
FAILS=0
# Tools folded into Settings (Dan, 2026-09-16): Deep Sleep, Clock, Focus Mode and WiFi are rows
# of Settings.pak now. Drop the old paks from cards that had them. Deep Sleep, Clock and Focus
# Mode are ours by name; the WiFi copy is marker-guarded because FAT32 folds case, so "WiFi.pak"
# is also the community Wifi.pak, which we must never delete.
for _p in "Deep Sleep.pak" "Clock.pak" "Focus Mode.pak" "WiFi Toggle.pak"; do
	rm -rf "$SDCARD_PATH/Tools/h700/$_p" 2>/dev/null
done
grep -q 'styled like Deep Sleep.pak' "$SDCARD_PATH/Tools/h700/WiFi.pak/launch.sh" 2>/dev/null && rm -rf "$SDCARD_PATH/Tools/h700/WiFi.pak" 2>/dev/null
while : ; do
	rm -f /tmp/next /tmp/poweroff
	minui.elf >> "$LOG" 2>&1
	RC=$?
	[ -f /tmp/poweroff ] && { echo "poweroff requested" >> "$LOG"; power_off; }
	if [ -f /tmp/next ]; then
		FAILS=0
		CMD=$(cat /tmp/next)
		echo "launch: $CMD" >> "$LOG"
		apply_volume   # a mute left behind by the menu process must not follow us into the game
		game_wifi_off "$CMD" # WiFi off during games (D76, functions above)
		zero_rotate_prev_log_cmd "$CMD" # previous game log (functions above)
		sh -c "$CMD"
		echo "game exited rc=$?" >> "$LOG"
		game_wifi_on
		_cpu_restore
		apply_volume   # ...nor back into the menu if the game was killed while muted
		[ -f /tmp/poweroff ] && { echo "poweroff requested (in-game)" >> "$LOG"; power_off; }
		echo "$(date +'%F %T')" > "$DATETIME_PATH"
		sync
	elif [ "$RC" = "0" ]; then
		echo "clean exit, power off" >> "$LOG"
		power_off
	else
		FAILS=$((FAILS+1))
		echo "minui exited rc=$RC (fail $FAILS)" >> "$LOG"
		# Retry so transient faults self-heal; persistent failure powers OFF rather than parking in
		# an infinite sleep, which left a black, draining, unrecoverable device (audit).
		[ $FAILS -ge 5 ] && { echo "$FAILS consecutive fails, powering off" >> "$LOG"; power_off; }
		sleep 2
	fi
done
