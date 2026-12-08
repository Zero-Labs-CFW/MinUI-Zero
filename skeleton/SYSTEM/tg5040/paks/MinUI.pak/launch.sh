#!/bin/sh
# MiniUI.pak

#######################################

export PLATFORM="tg5040"
export SDCARD_PATH="/mnt/SDCARD"

# devmode flag: accept both "devmode" and "devmode.txt" at the card root, matching every
# other card-root flag (flagExists in C does the same). Dev mode = stay-awake + SSH.
devmode() { [ -f "$SDCARD_PATH/devmode" ] || [ -f "$SDCARD_PATH/devmode.txt" ]; }

export BIOS_PATH="$SDCARD_PATH/Bios"
export ROMS_PATH="$SDCARD_PATH/Roms"
export SAVES_PATH="$SDCARD_PATH/Saves"
export SYSTEM_PATH="$SDCARD_PATH/.system/$PLATFORM"
export CORES_PATH="$SYSTEM_PATH/cores"
export USERDATA_PATH="$SDCARD_PATH/.userdata/$PLATFORM"
export SHARED_USERDATA_PATH="$SDCARD_PATH/.userdata/shared"
export LOGS_PATH="$USERDATA_PATH/logs"
# zero_rotate_prev_log, zero_rotate_prev_log_cmd and zero_boot_receipt: one copy for every platform. A card without
# it (a partial deploy) gets do-nothing stand-ins: no rotation or receipt, and no "not found" on every launch.
if [ -f "$SDCARD_PATH/.system/res/zero-log.sh" ]; then . "$SDCARD_PATH/.system/res/zero-log.sh"
else zero_rotate_prev_log() { :; }; zero_rotate_prev_log_cmd() { :; }; zero_boot_receipt() { :; }; fi
export DATETIME_PATH="$SHARED_USERDATA_PATH/datetime.txt"

# RTC sanity (the Onion/stock-MinUI trick, restore half): a fully dead battery resets the
# RTC to epoch. If the clock reads obvious nonsense, restore the last-known-good time that
# the launch loop already saves after every game — the clock loses only the time spent
# dead, not four decades.
if [ "$(date +%Y)" -lt 2025 ] && [ -f "$DATETIME_PATH" ]; then
	date -s "$(cat "$DATETIME_PATH")" >/dev/null 2>&1
	hwclock -w -u 2>/dev/null # -u: kernel reads the RTC as UTC at boot (busybox has no --utc)
fi

# TIMEZONE. The TrimUI firmware defaults to Asia/Shanghai (UTC+8) via /etc/localtime; the RTC is
# UTC. With no TZ of our own, a time set in the Clock tool reads back shifted by the vendor offset
# — for the Americas that is ~12h, i.e. the AM<->PM flip users reported (Brick Pro, 2026-09-03).
# Export TZ here so the menu AND the Clock tool (which inherit this env) agree, making what you set
# what you see, stable across reboot regardless of when the vendor restores /tmp/localtime.
# Drop a "timezone" file (or timezone.txt) at the card root: a zone name (America/New_York — 144
# US zones ship in /usr/share/zoneinfo) or a POSIX string (EST5EDT). No file = UTC, a plain wall
# clock you set once. (tg5040 only: this offset is a TrimUI-firmware default; other platforms
# carry their own clock handling — verify before copying.)
TZ_FILE="$SDCARD_PATH/timezone"
[ -f "$TZ_FILE" ] || TZ_FILE="$SDCARD_PATH/timezone.txt"
if [ -f "$TZ_FILE" ]; then
	export TZ="$(head -1 "$TZ_FILE" | tr -d ' \t\r\n')"
else
	export TZ="UTC"
fi

# Existence checks before mkdir/rm/touch here and below: every one of those is a fork (about 10 ms on the
# Brick) and on a normal boot there is nothing to do (mkdirs 50 -> 20 ms, hygiene 40 -> 10 ms, 2026-11-11).
for _d in "$BIOS_PATH" "$ROMS_PATH" "$SAVES_PATH" "$USERDATA_PATH" "$LOGS_PATH" "$SHARED_USERDATA_PATH/.minui"; do
	[ -d "$_d" ] || mkdir -p "$_d"
done

# MENU FIRST (2026-11-12). The late_* functions below hold boot work the menu does not need to start. They
# are only DEFINED where they used to run and are called from one background chain right before the menu
# loop (see "late boot work" there), so their bodies stay unindented and in their old place.
# macs and windows leave droppings on any card they mount (Spotlight index, fsevents logs,
# ._* resource forks, .DS_Store, System Volume Information). Sweep them each boot; the
# .metadata_never_index and .fseventsd/no_log markers shipped in the zip prevent most of it.
late_hygiene() {
for _d in "$SDCARD_PATH/.Spotlight-V100" "$SDCARD_PATH/.Trashes" "$SDCARD_PATH/System Volume Information"; do
	[ -e "$_d" ] && rm -rf "$_d" 2>/dev/null
done
[ -f "$SDCARD_PATH/.metadata_never_index" ] || touch "$SDCARD_PATH/.metadata_never_index" 2>/dev/null
[ -f "$SDCARD_PATH/.fseventsd/no_log" ] || { mkdir -p "$SDCARD_PATH/.fseventsd" && touch "$SDCARD_PATH/.fseventsd/no_log" 2>/dev/null; }
find "$SDCARD_PATH/.fseventsd" -type f ! -name no_log -exec rm -f {} + 2>/dev/null
for _d in "$SDCARD_PATH/.DS_Store" "$SDCARD_PATH"/._*; do
	[ -e "$_d" ] && rm -f "$_d" 2>/dev/null
done
}
# the & belongs OUTSIDE the subshell: inside it backgrounded only the find, and the sleep 15 ran in the
# foreground of every boot (menu-ready 7 s -> 22 s on the Brick and Smart Pro, 2026-09-22)
( sleep 15; while pidof minarch.elf >/dev/null 2>&1; do sleep 30; done; nice -n 19 find "$ROMS_PATH" "$BIOS_PATH" "$SAVES_PATH" "$SDCARD_PATH/Collections" \( -name "._*" -o -name ".DS_Store" -o -name "Thumbs.db" -o -name "ehthumbs.db" -o -name "desktop.ini" \) -exec rm -f {} + 2>/dev/null ) &   # + Windows droppings, Collections (2026-09-22)

# v1.3 migration: saved PS cfgs snapshot ALL core options, so pre-v1.3 saves pin
# pcsx_rearmed_gpu_thread_rendering=auto forever, silently overriding the new disabled
# default (the async GPU thread serializes on the A133P; DECISIONS D48 — this trap bit
# both dev devices within hours). Run once per card; do not keep rewriting user config
# after the migration has completed successfully.
_gpu_migration="$SHARED_USERDATA_PATH/.minui/migrated-v13-gpu-thread-disabled"
if [ ! -f "$_gpu_migration" ]; then
	_gpu_migration_failed=0
	for _cfg in "$USERDATA_PATH/PS-pcsx_rearmed"/*.cfg; do
		[ -f "$_cfg" ] || continue
		if grep -q "pcsx_rearmed_gpu_thread_rendering = auto" "$_cfg"; then
			sed -i "s/pcsx_rearmed_gpu_thread_rendering = auto/pcsx_rearmed_gpu_thread_rendering = disabled/" "$_cfg" || _gpu_migration_failed=1
			grep -q "pcsx_rearmed_gpu_thread_rendering = auto" "$_cfg" && _gpu_migration_failed=1
		fi
	done 2>/dev/null
	if [ "$_gpu_migration_failed" = "0" ]; then
		: > "$_gpu_migration.tmp" && mv "$_gpu_migration.tmp" "$_gpu_migration"
		sync
	fi
fi
unset _cfg _gpu_migration _gpu_migration_failed

# v1.4.1 migration: old FC configs retain upstream's fceumm High sound-quality
# setting even though the pak default moved to Low. High costs roughly 400 MHz and
# measured substantially more underruns; saved configs otherwise override the fix.
_fc_migration="$SHARED_USERDATA_PATH/.minui/migrated-v141-fceumm-low"
if [ ! -f "$_fc_migration" ]; then
	_fc_migration_failed=0
	for _cfg in "$USERDATA_PATH/FC-fceumm"/*.cfg; do
		[ -f "$_cfg" ] || continue
		if grep -q "fceumm_sndquality = High" "$_cfg"; then
			_fc_tmp="$_cfg.v141.tmp"
			_fc_has_low=1
			_fc_has_high=2
			if sed "s/fceumm_sndquality = High/fceumm_sndquality = Low/" "$_cfg" > "$_fc_tmp"; then
				grep -q "fceumm_sndquality = Low" "$_fc_tmp"; _fc_has_low=$?
				grep -q "fceumm_sndquality = High" "$_fc_tmp"; _fc_has_high=$?
			fi
			if [ "$_fc_has_low" = "0" ] && [ "$_fc_has_high" = "1" ] && mv "$_fc_tmp" "$_cfg"; then
				:
			else
				rm -f "$_fc_tmp"
				_fc_migration_failed=1
			fi
		fi
	done 2>/dev/null
	if [ "$_fc_migration_failed" = "0" ]; then
		sync
		: > "$_fc_migration.tmp" && mv "$_fc_migration.tmp" "$_fc_migration"
		sync
	fi
fi
unset _cfg _fc_tmp _fc_has_low _fc_has_high _fc_migration _fc_migration_failed

# dev: Stay Awake tool persistence (workspace/tg5040/dev-tools/, never shipped) — the
# /tmp flag resets each boot, so re-arm from the shared flag. Inert unless a dev armed it.
if [ -f "$SHARED_USERDATA_PATH/dev-stay-awake" ]; then
	touch /tmp/stay_awake
	iw dev wlan0 set power_save off 2>/dev/null
	iwconfig wlan0 power off 2>/dev/null
	# net-keeper self-heals a wedged wifi driver (dev tool file; absent on shipped cards)
	NK="$SDCARD_PATH/Tools/$PLATFORM/Stay Awake.pak/net-keeper.sh"
	[ -f "$NK" ] && ( /bin/sh "$NK" </dev/null >/dev/null 2>&1 ) &
fi

# model detection: NO caching — the SD card can move between a Brick and a Smart Pro
# (same tg5040 platform), and a cached model would misdetect after the swap (wrong pad
# init, wrong LED/keymon handling). The MainUI binary lives on the DEVICE, not the card,
# so it must be read fresh each boot. (A cache shipped briefly on 2026-07-02 — reverted.)
export TRIMUI_MODEL=`strings /usr/trimui/bin/MainUI | grep ^Trimui`
# PANEL RATE, per model, MEASURED — feeds minarch's Zero_applyRateMatch so audio production is
# resampled to the panel's true rate. Unset = rate match inert (the pre-2026-08-31 behavior).
# The +0.4% surplus of an unmatched 60.18Hz panel over a 59.94 core slowly PINNED the audio
# ring full, and ring-full backpressure stalling the threaded pipeline was the PS1 sustained
# judder (~14s onset). Brick Pro: fb0 timings read on-device (D 57.003MHz -> V 60.180 Hz).
# A model not listed here stays unset rather than guessed.
if [ "$TRIMUI_MODEL" = "Trimui Brick Pro" ]; then
	export MINARCH_PANEL_FPS=60.180
elif [ "$TRIMUI_MODEL" = "Trimui Brick" ]; then
	# Brick panel measured 2026-08-31 off its live fb0 scanout timings (D 51.002MHz -> V 60.235 Hz).
	export MINARCH_PANEL_FPS=60.235
elif [ "$TRIMUI_MODEL" = "Trimui Smart Pro" ]; then
	# Smart Pro panel measured 2026-10-09 by its display interrupt rate ("dispaly" in /proc/interrupts), not fb0:
	# fb0 reports 63.965 Hz (D 70.004MHz) but the SP scans out the GLES layer, so those timings are not the panel's.
	# In-game, 39 four-minute windows: 60.258-60.269, median 60.265; at the menu 60.257-60.260. The same count on
	# the Brick Pro reads 60.178 against its 60.180 timings. With it the servo arms and the ring drops from
	# 95-172 ms (audio-paced at capacity) to ~110-124 ms, ~55 ms with the low-latency flag
	# (.notes/2026-10-08-audio-latency/smartpro/).
	export MINARCH_PANEL_FPS=60.265
fi
# Audio ring occupancy servo: a +-0.5% trim on top of the static rate match that refills the
# ring after a stall drains it (nothing else does). Only acts where a static match is live, so
# a model with no panel rate above stays on the audio-paced fallback at the 8-frame ring. Miyoo
# and Anbernic export it too since 2026-10-03. ZERO_AUDIO_SERVO=0 kills it for an A/B.
export ZERO_AUDIO_SERVO=1
# The Brick Pro reports "Trimui Brick Pro". An exact test for "Trimui Brick" left DEVICE empty and
# platform.h is_brick then picked Smart Pro geometry: 1280x720 at @2x with 10 menu rows, which is
# the squashed menu Dan photographed (2026-08-28). It gets its OWN device rather than being called
# a Brick: same 1024x768 panel and @3x assets, but a lower rumble drive voltage. See is_brickpro.
case "$TRIMUI_MODEL" in
	"Trimui Brick Pro") export DEVICE="brickpro" ;;
	"Trimui Brick")     export DEVICE="brick" ;;
esac
rm -f "$SHARED_USERDATA_PATH/.minui/model" # clean up the briefly-shipped cache
# HARDWARE DIAGNOSTIC. The model test above is exact, so a TrimUI whose string we have never seen
# leaves DEVICE unset and is treated as a Smart Pro. That is now a real third-model risk rather
# than a hypothetical: the Brick Pro reports "Trimui Brick Pro" and was mis-sized exactly that way
# until it got its own branch (2026-08-30, panel since measured at 1024x768). Keep recording what
# the device ACTUALLY reports so the NEXT unknown model is diagnosable from the card instead of
# guessed. Rather than guess its panel, record what the device ACTUALLY said plus the real fb0
# geometry, so first boot on new hardware is diagnosable from the card. One line per boot.
# virtual_size alone is NOT enough: on the Brick Pro it read "1024,16384", where 16384 is the
# virtual scrollback height, not the visible one (2026-08-28). Record the visible mode too.
late_modeltxt() {
printf 'model=%s\ndevice=%s\nvirtual_size=%s\nmodes=%s\nstride=%s\n' \
	"${TRIMUI_MODEL:-<none>}" "${DEVICE:-<unset, using Smart Pro geometry>}" \
	"$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || echo '<unreadable>')" \
	"$(m=$(cat /sys/class/graphics/fb0/modes 2>/dev/null) && [ -n "$m" ] && printf '%s' "$m" | tr '\n' ' ' || echo '<unreadable>')" \
	"$(cat /sys/class/graphics/fb0/stride 2>/dev/null || echo '<unreadable>')" \
	> "$LOGS_PATH/model.txt" 2>/dev/null
}

#######################################

#rumble motor PH3
echo 227 > /sys/class/gpio/export
echo -n out > /sys/class/gpio/gpio227/direction
echo -n 0 > /sys/class/gpio/gpio227/value

if [ "$TRIMUI_MODEL" = "Trimui Smart Pro" ]; then
	#Left/Right Pad PD14/PD18
	echo 110 > /sys/class/gpio/export
	echo -n out > /sys/class/gpio/gpio110/direction
	echo -n 1 > /sys/class/gpio/gpio110/value

	echo 114 > /sys/class/gpio/export
	echo -n out > /sys/class/gpio/gpio114/direction
	echo -n 1 > /sys/class/gpio/gpio114/value
fi

#DIP Switch PH19
echo 243 > /sys/class/gpio/export
echo -n in > /sys/class/gpio/gpio243/direction

#######################################

export LD_LIBRARY_PATH=$SYSTEM_PATH/lib:/usr/trimui/lib:$LD_LIBRARY_PATH
# SDL opens the pad by scanning /dev/input instead of asking udev: about 75 ms less per menu, game and
# tool start (menu PAD_init 116 -> 42 ms, Brick, 2026-11-11). Same joystick and button numbering; the
# pads are built in, so udev hotplug buys nothing here. Buttons checked on the Brick, Brick Pro (F1/F2) and
# Smart Pro (2026-12-01). TrimUI only: the MMP pad is keyboard input and h700 skips the SDL joystick.
export SDL_JOYSTICK_DISABLE_UDEV=1
export PATH=$SYSTEM_PATH/bin:/usr/trimui/bin:$PATH

#######################################

# leds_off
echo 0 > /sys/class/led_anim/max_scale
if [ "$DEVICE" = "brick" ] || [ "$DEVICE" = "brickpro" ]; then
	echo 0 > /sys/class/led_anim/max_scale_lr
	echo 0 > /sys/class/led_anim/max_scale_f1f2
	# The Brick Pro has a FOURTH zone the Brick does not: max_scale_rear, the shoulder LEDs, which
	# ship lit at 40 and stayed on through every other zone being zeroed (read off the device
	# 2026-08-30). Absent on the Brick, where the write simply fails and costs nothing.
	echo 0 > /sys/class/led_anim/max_scale_rear 2>/dev/null
fi
# ...and keep them off: trimui_inputd re-arms the scales from /mnt/UDISK/system.json on every
# button press (verified on-device 2026-07-01 — first keypress after boot relit the LEDs at
# scale 60). Zero the stock config too, BEFORE inputd starts, so it reads "off" at startup.
STOCK_JSON=/mnt/UDISK/system.json
if [ -f "$STOCK_JSON" ]; then
	sed -i -e "s/\"topled\":[[:space:]]*[0-9]*/\"topled\":\t0/" \
	       -e "s/\"shoulderled\":[[:space:]]*[0-9]*/\"shoulderled\":\t0/" \
	       -e "s/\"f1f2led\":[[:space:]]*[0-9]*/\"f1f2led\":\t0/" \
	       -e "s/\"joystickled\":[[:space:]]*[0-9]*/\"joystickled\":\t0/" \
	       -e "s/\"ledswitch\":[[:space:]]*[0-9]*/\"ledswitch\":\t0/" "$STOCK_JSON"
fi

# USB: charge-only unless dev mode. Stock "data" mode enumerates MTP + adb when plugged into a
# computer — MtpDaemon then indexes the whole SD while games stream from it (measured 2026-07-02:
# the I/O contention visibly stretches frame times), plus two resident daemons of pure waste.
# MinUI has no USB-data feature, so a plugged-in Zero should just charge. The enable-ssh dev flag
# keeps stock "data" mode (adb as a wifi-less fallback for development).
if [ ! -f "$SHARED_USERDATA_PATH/enable-ssh" ] && [ -f "$STOCK_JSON" ]; then
	sed -i -e "s/\"usbmode\":[[:space:]]*\"[a-z]*\"/\"usbmode\":\t\"charge\"/" "$STOCK_JSON"
fi
# set default usb mode (reads usbmode from the stock config). Backgrounded: the final
# kernel-attribute read blocks ~2.3s while the USB stack initializes — measured as the
# single biggest cost in our whole boot path, and nothing before the menu depends on it.
usb_device.sh &

# First-boot polish (baked in from the old Bootlogo + Remove Loading tools — see git history).
# Runs once, guarded by a flag; every step is non-fatal so a failure never blocks boot.
# SCOPED PER MODEL, deliberately. The flag lives on the CARD but everything it guards is written
# to the DEVICE (/etc/init.d/runtrimui, the eMMC boot partition), so a single unscoped flag meant
# the first machine a card touched consumed the polish for every later one. The Brick Pro hit this
# exactly: its first boot spent the flag while the model was still unrecognised and LOGO was empty,
# so it could never get a boot logo afterwards no matter how many times it booted (2026-08-30).
# ---- once per model: edits to the DEVICE rootfs that only ever need doing once ---------------
# Scoped per model on purpose. The flag lives on the CARD but what it guards is written to the
# DEVICE, so a single unscoped flag meant the first machine a card touched consumed the work for
# every later one. The Brick Pro hit exactly that.
FIRSTRUN="$SHARED_USERDATA_PATH/.minui/zero-firstrun-${DEVICE:-smartpro}"
rm -f "$SHARED_USERDATA_PATH/.minui/zero-firstrun-done" # retire the old unscoped flag
if [ ! -f "$FIRSTRUN" ]; then
	# Remove Loading: drop the stock splash line so boot goes straight to MinUI (no flash).
	# A failure must block the marker, or a read-only/full rootfs is recorded as done and the
	# splash is never removed on any later boot.
	POLISH_OK=1
	if [ -f /etc/init.d/runtrimui ]; then
		sed -i '/^\/usr\/sbin\/pic2fb \/etc\/splash.png/d' /etc/init.d/runtrimui 2>/dev/null || POLISH_OK=0
	fi
	if [ "$POLISH_OK" = "1" ]; then
		touch "$FIRSTRUN"
		sync
	fi
fi

# ---- every boot, but a no-op unless the SHIPPED LOGO CHANGED ----------------------------------
# This deliberately does NOT sit behind the first-run flag. It used to, and that made a shipped
# asset unreachable: once a device had booted once, redrawing the boot logo could never reach it
# again. Exactly what happened on the Brick Pro (2026-08-30) - the card carried the new wordmark
# while the eMMC kept the first, too-small one, and no amount of rebooting could fix it.
#
# The gate is the ASSET's own content instead, so a redraw re-arms this automatically and an
# unchanged logo costs one md5sum and one file test per boot, never an eMMC remount.
#
# MODEL-SPECIFIC assets: each bootloader expects its own BMP geometry and writing the wrong one
# renders garbled. Dimensions are MEASURED, not assumed:
#   Brick 216x237x24   Smart Pro 128x128x32   Brick Pro 396x66x24
if [ "$TRIMUI_MODEL" = "Trimui Brick" ]; then
	LOGO="$SYSTEM_PATH/dat/bootlogo.bmp"
elif [ "$TRIMUI_MODEL" = "Trimui Brick Pro" ]; then
	# Shares the BRICK's asset, deliberately. The Brick Pro's vendor logo is a 396x66 banner, and
	# a purpose-made 396x66 file was tried first on the assumption that the bootloader demanded
	# those dimensions. It does not: writing the Brick's own 216x237 mark to this device's boot
	# partition renders correctly (tested on hardware 2026-08-30). So the bootloader parses the
	# BMP header and there is no reason to carry a second, smaller, differently-drawn asset.
	LOGO="$SYSTEM_PATH/dat/bootlogo.bmp"
elif [ "$TRIMUI_MODEL" = "Trimui Smart Pro" ]; then
	LOGO="$SYSTEM_PATH/dat/bootlogo-smartpro.bmp"
else
	LOGO="" # unknown model: leave the vendor logo alone
fi
if [ -n "$LOGO" ] && [ -f "$LOGO" ]; then
	LOGO_STAMP="$SHARED_USERDATA_PATH/.minui/zero-bootlogo-$(md5sum "$LOGO" 2>/dev/null | cut -c1-8)"
	if [ ! -f "$LOGO_STAMP" ]; then
		BOOTMNT=/tmp/zero-boot
		mkdir -p "$BOOTMNT"
		if mount -t vfat /dev/mmcblk0p1 "$BOOTMNT" 2>/dev/null; then
			# Temp name + rename so a failed copy cannot truncate a good logo. Sync the finished
			# temp BEFORE the rename and again after: VFAT has no journal, so this is the best
			# this filesystem offers, not a crash guarantee.
			if cp "$LOGO" "$BOOTMNT/bootlogo.bmp.new" 2>/dev/null && sync &&
			   mv "$BOOTMNT/bootlogo.bmp.new" "$BOOTMNT/bootlogo.bmp" 2>/dev/null; then
				sync
				rm -f "$SHARED_USERDATA_PATH/.minui/zero-bootlogo-"* 2>/dev/null
				touch "$LOGO_STAMP"
				sync
			else
				rm -f "$BOOTMNT/bootlogo.bmp.new" 2>/dev/null
			fi
			umount "$BOOTMNT" 2>/dev/null
		fi
		rmdir "$BOOTMNT" 2>/dev/null
	fi
fi

# match stock audio
tinymix set 9 1
tinymix set 1 0

# start stock gpio input daemon
mkdir -p /tmp/trimui_inputd
trimui_inputd &

# Hybrid CPU control (see boot.sh): prefer schedutil + a scaling_max_freq cap; fall back to
# known-good userspace at a non-OC clock if schedutil is unavailable. Never 2.0GHz (OC).
GOV=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
echo schedutil > "$GOV" 2>/dev/null
if [ "$(cat "$GOV" 2>/dev/null)" = "schedutil" ]; then
	CPU_PATH=/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq
	CPU_SPEED_PERF=1800000
else
	echo userspace > "$GOV" 2>/dev/null || true
	CPU_PATH=/sys/devices/system/cpu/cpu0/cpufreq/scaling_setspeed
	CPU_SPEED_PERF=1608000
fi
echo $CPU_SPEED_PERF > $CPU_PATH 2>/dev/null || true

# networking: DEV MODE (wifi + SSH for testing) only if the opt-in flag exists,
# otherwise block all radios (default runs-cold behavior).
# WIFI OPT-IN, one visible file at the card root, matching h700: "SSID:password" in wifi.txt.
# The old way needed TWO files inside the hidden .userdata/shared folder (an empty enable-ssh
# flag plus a shell-syntax wifi.conf), which is a lot to ask of someone who just wants ssh, and
# it diverged from the Anbernic build for no reason (Dan, 2026-08-28). wifi.txt is translated to
# the existing pair here, so dev-net.sh and everything downstream are untouched, and the old
# files keep working for anyone already set up.
# A dev card that joins WiFi without wifi.txt (devmode, or the old enable-ssh + wifi.conf pair) gets one written from
# the network it already uses, so Settings can show its On/Off row (bin/wifi-adopt.sh; no-op on every other card).
late_wifi_cfg() {
sh "$SYSTEM_PATH/bin/wifi-adopt.sh" 2>/dev/null
if [ -f "$SDCARD_PATH/wifi.txt" ]; then
	_w=$(tr -d '\r' < "$SDCARD_PATH/wifi.txt" | sed "1s/^$(printf '\357\273\277')//;/^#/d;/^[[:space:]]*\$/d" | head -1)
	_ssid=${_w%%:*}; _psk=${_w#*:}
	if [ -n "$_ssid" ] && [ "$_ssid" != "$_w" ]; then
		mkdir -p "$SHARED_USERDATA_PATH"
		# single-quoted: dev-net.sh sources this file, so a space or shell character in the name or password must
		# not split or run (Codex review, 2026-10-07: "My Home" set nothing and ran "Home")
		_q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
		printf 'SSID=%s\nPSK=%s\n' "$(_q "$_ssid")" "$(_q "$_psk")" > "$SHARED_USERDATA_PATH/wifi.conf"
		touch "$SHARED_USERDATA_PATH/enable-ssh" "$SHARED_USERDATA_PATH/wifi.derived" # marks the pair as ours: below
	fi
elif [ -f "$SDCARD_PATH/wifi.txt.off" ]; then
	# WiFi Toggle turned it off: drop the pair we DERIVED from wifi.txt (above). Left behind, they
	# make dev-net.sh reassociate from the stale wifi.conf on the next boot while the WiFi Toggle
	# still reads .off, so the radio comes up (operstate "up", icon on) behind a UI that says off
	# (Dan, on-device 2026-09-08). wifi.txt is the source of truth; the derived files must not
	# outlive it. Keyed on wifi.txt.off (our toggle's own marker) so a LEGACY manual setup
	# (enable-ssh + wifi.conf, no wifi.txt*) is untouched: it has neither wifi.txt nor wifi.txt.off.
	rm -f "$SHARED_USERDATA_PATH/wifi.conf" "$SHARED_USERDATA_PATH/enable-ssh" "$SHARED_USERDATA_PATH/wifi.derived"
elif [ -f "$SHARED_USERDATA_PATH/wifi.derived" ]; then
	# wifi.txt deleted on a computer: also off. The pair came from it (wifi.derived), so it goes too; wifi-adopt.sh
	# used to write wifi.txt back from it, password and all (WiFi audit, 2026-11-30). A legacy manual pair has no marker.
	rm -f "$SHARED_USERDATA_PATH/wifi.conf" "$SHARED_USERDATA_PATH/enable-ssh" "$SHARED_USERDATA_PATH/wifi.derived"
fi
}
# MtpDaemon and ntpd are USB/clock daemons with NOTHING to do with wifi or SSH, and they used to
# sit in the else branch below, so turning on wifi left them running for the whole session.
# MtpDaemon is the expensive one, indexing the entire card while games stream from it. Those two
# die in BOTH modes. adbd does NOT: dev mode keeps stock USB "data" mode on purpose so adb is a
# wifi-less fallback, so it is killed only in the non-dev branch below.
# (Found on the Brick Pro with wifi enabled, 2026-08-30; adbd carve-out added in review.)
# ntpd is a procd service with "respawn": killed by pid alone it was back within about 6 s, with no network event
# (measured on the Brick, 2026-11-11). Stopping the service removes it; the kill stays for firmware without the script.
# The firmware starts both daemons AFTER it starts this script (S98mtp and S98sysntpd run behind the S99 hook: on the
# Brick the service registered at 4.45 s and ntpd appeared at 4.8 s, 2026-11-12), so one stop made here can run before
# the service exists and do nothing. The single pass used to win that race by about 0.25 s and lost it on every boot
# once the menu started sooner. So wait for ntpd in the background, bounded (firmware with NTP off never starts it).
# MinUI keeps its own clock. One builtin pass over /proc for both names: killall and pidof each rescan /proc
# (about 50 ms per name on the Brick; 110 -> 70 ms for this block, 2026-11-11), and comm finds busybox applets,
# which killall skips.
(
	_w=0
	while [ $_w -lt 40 ]; do
		_f=
		for _c in /proc/[0-9]*/comm; do
			read -r _n 2>/dev/null < "$_c" || continue
			[ "$_n" = ntpd ] && { _f=1; break; }
		done
		[ -n "$_f" ] && break
		sleep 0.25
		_w=$((_w + 1))
	done
	[ -x /etc/init.d/sysntpd ] && /etc/init.d/sysntpd stop >/dev/null 2>&1
	for _c in /proc/[0-9]*/comm; do
		read -r _n 2>/dev/null < "$_c" || continue
		case "$_n" in MtpDaemon|ntpd) _k=${_c#/proc/}; kill "${_k%/comm}" 2>/dev/null ;; esac
	done
) &
# DEV MODE is now unified on devmode.txt (Dan, 2026-09-08: "stay awake should just be Dev Mode ...
# add it to all the devices when devmode is active"). devmode.txt at the card root already arms
# stay-awake in C (PWR_init), so gating SSH on the SAME flag is what stops the reconnect rodeo: the
# device stays awake AND reachable together, the way the Miyoo already works. enable-ssh (which
# wifi.txt still creates above) stays a valid trigger so existing dev cards keep working.
# The FIRMWARE's SSH servers accept a root password (Brick Pro: OpenSSH on :22 started by
# /etc/rc.d/S50sshd at every boot; Brick: dropbear), so turning WiFi on put a password login on
# the network (checked on-device 2026-09-24). Stop them on every non-dev card; SSH is then only
# ours, key-only (dev-net.sh). devmode keeps them, so a dev card's access never changes.
# Late since 2026-11-12, and still ordered: this stop runs before OUR WiFi bring-up below in the same chain,
# a few tenths of a second after the menu starts, seconds before the radio can associate (5.8 s at best).
late_net() {
if ! devmode; then
	[ -x /etc/init.d/sshd ] && /etc/init.d/sshd stop >/dev/null 2>&1
	[ -x /etc/init.d/dropbear ] && /etc/init.d/dropbear stop >/dev/null 2>&1
	# by pid (busybox killall skips applets), and never OUR dropbearmulti: pidof dropbear matches it too
	# (it dropped a live session in the on-device test, 2026-09-24)
	for p in $(pidof sshd dropbear 2>/dev/null); do
		case "$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)" in *dropbearmulti*) ;; *) kill "$p" 2>/dev/null ;; esac
	done
fi
if devmode || [ -f "$SHARED_USERDATA_PATH/enable-ssh" ]; then
	# adbd SURVIVES in dev mode on purpose: the USB block above keeps stock "data" mode precisely
	# so adb is available as a wifi-less fallback when ssh cannot be reached. Killing it here too
	# quietly removed that escape hatch (caught in review, 2026-08-30). MtpDaemon still dies either
	# way; it is the one that indexes the whole card while games stream from it.
	sh "$SYSTEM_PATH/bin/dev-net.sh" &
else
	killall adbd 2>/dev/null
	for p in $(pidof wpa_supplicant udhcpc 2>/dev/null); do kill "$p"; done   # by pid: busybox killall skips applets
	rfkill block bluetooth
	rfkill block wifi
fi
}

keymon.elf & # &> $SDCARD_PATH/keymon.txt &

# Faster boot through two values in the vendor U-Boot env (bin/bootenv.sh: guards, undo, measurements), and the
# Zero kernel's one-shot re-arm (bin/zerokernel.sh: boot from recovery with stock as the automatic fallback). Both
# read-modify-write the same env and check the whole env after every write, so they run in ONE background chain,
# bootenv first (design-boot.md section 7). Builtin tests in this shell, so a stock device that is done, skipped or
# stopped pays no process spawn here; a boot on our kernel always spawns (the re-arm is required, or the next
# power-on is stock). restore-boot-env.txt at the card root undoes both, zerokernel first. enable-zero-kernel.txt
# turns both back on after an undo (zerokernel.sh enable), then runs the usual chain at the same start; with both
# files on the card the undo wins and sets the enable file aside (Dan, 2026-11-19).
read -r _cl < /proc/cmdline
_sn=${_cl##*androidboot.serialno=}; _sn=${_sn%% *}
[ "$_sn" = "$_cl" ] && _sn=unknown # same rule as bootenv.sh and zerokernel.sh
_zd="$SHARED_USERDATA_PATH/.minui/zerokernel"
if [ -f "$SDCARD_PATH/restore-boot-env.txt" ]; then
	( sh "$SYSTEM_PATH/bin/zerokernel.sh" revert; sh "$SYSTEM_PATH/bin/bootenv.sh" revert ) &
elif [ -f "$_zd/revert-pending-$_sn" ]; then
	sh "$SYSTEM_PATH/bin/zerokernel.sh" revert & # an undo whose env write failed: retried until it lands
elif [ -f "$SDCARD_PATH/enable-zero-kernel.txt" ] || [ -f "$_zd/enable-pending-$_sn" ]; then
	# bootenv.sh apply checks its own markers, but only runs while the kernel booted with loglevel=8, as below. A failed
	# enable stops the chain (nothing arms; retried at the next start).
	_be=0; case " $_cl " in *" loglevel=8 "*) _be=1 ;; esac
	( sh "$SYSTEM_PATH/bin/zerokernel.sh" enable && { [ $_be = 1 ] && sh "$SYSTEM_PATH/bin/bootenv.sh" apply; sh "$SYSTEM_PATH/bin/zerokernel.sh" boot; } ) &
else
	_be=0
	case " $_cl " in
	*" loglevel=8 "*)
		_bd="$SHARED_USERDATA_PATH/.minui/bootenv"
		[ ! -f "$_bd/done-$_sn" ] && [ ! -f "$_bd/skip-$_sn" ] && [ ! -f "$_bd/stop-$_sn" ] && _be=1
	;;
	esac
	_zk=0; _osr=; read -r _osr < /proc/sys/kernel/osrelease
	if [ "$_osr" = 4.9.191-zero ]; then
		_zk=1
	elif [ -f "$SYSTEM_PATH/kernel/VERSION" ]; then
		_zv=; read -r _zv < "$SYSTEM_PATH/kernel/VERSION"
		[ -n "$_zv" ] && [ ! -f "$_zd/off-$_sn" ] && [ ! -f "$_zd/skip-$_sn-$_zv" ] && [ ! -f "$_zd/stop-$_sn-$_zv" ] && _zk=1
	fi
	if [ $_be = 1 ] || [ $_zk = 1 ]; then
		( [ $_be = 1 ] && sh "$SYSTEM_PATH/bin/bootenv.sh" apply; [ $_zk = 1 ] && sh "$SYSTEM_PATH/bin/zerokernel.sh" boot ) &
	fi
fi

#######################################

# An armed calibration resumes from auto.sh below. Refresh its persistent harness from
# the just-installed pak first; otherwise an update can reboot into the older campaign
# code before the user opens Optimize CPU. Copy failure disarms and marks the campaign
# invalid rather than running mixed versions.
_uv_dir="$USERDATA_PATH/undervolt"
_uv_pak="$SYSTEM_PATH/paks/Optimize CPU.pak/bin" # moved out of Tools/ 2026-09-16 (Settings > Optimize CPU is the entry)
if [ -f "$_uv_dir/ARMED" ]; then
	_uv_refresh_failed=0
	for _uv_file in uvtool stress uvmap.sh; do
		if [ ! -f "$_uv_pak/$_uv_file" ]; then
			_uv_refresh_failed=1
		elif [ ! -f "$_uv_dir/$_uv_file" ] || ! cmp -s "$_uv_pak/$_uv_file" "$_uv_dir/$_uv_file"; then
			cp "$_uv_pak/$_uv_file" "$_uv_dir/$_uv_file" 2>/dev/null && chmod +x "$_uv_dir/$_uv_file" || _uv_refresh_failed=1
		fi
		[ -f "$_uv_dir/$_uv_file" ] && chmod +x "$_uv_dir/$_uv_file" 2>/dev/null || _uv_refresh_failed=1
	done
	if [ "$_uv_refresh_failed" != "0" ]; then
		rm -f "$_uv_dir/ARMED" "$_uv_dir/state"
		touch "$_uv_dir/INVALID"
		sync
	fi
fi
unset _uv_dir _uv_pak _uv_file _uv_refresh_failed

AUTO_PATH=$USERDATA_PATH/auto.sh
if [ -f "$AUTO_PATH" ]; then
	"$AUTO_PATH"
fi

cd $(dirname "$0")

#######################################

# Tools folded into Settings (Dan, 2026-09-16): Deep Sleep, Clock, Focus Mode, WiFi and Optimize
# CPU are rows of Settings.pak now (Optimize CPU's pak moved to .system/tg5040/paks, refreshed
# above). Drop the old paks from cards that had them. Those five are ours by name; the WiFi copy
# is marker-guarded because FAT32 folds case, so "WiFi.pak" is also the community Wifi.pak, which
# we must never delete.
late_pakclean() {
for _p in "Deep Sleep.pak" "Clock.pak" "Focus Mode.pak" "WiFi Toggle.pak" "Optimize CPU.pak"; do
	[ -e "$SDCARD_PATH/Tools/tg5040/$_p" ] && rm -rf "$SDCARD_PATH/Tools/tg5040/$_p" 2>/dev/null
done
[ -f "$SDCARD_PATH/Tools/tg5040/WiFi.pak/launch.sh" ] && grep -q 'styled like Deep Sleep.pak' "$SDCARD_PATH/Tools/tg5040/WiFi.pak/launch.sh" 2>/dev/null && rm -rf "$SDCARD_PATH/Tools/tg5040/WiFi.pak" 2>/dev/null
}
# Boot receipt, DEV CARDS ONLY (devmode.txt at the card root): kernel seconds at menu launch,
# one ~40-byte line per boot. Measured the fleet for the README table (2026-08-31); stays as a
# regression canary on dev cards and costs users nothing.
devmode && zero_boot_receipt
# Late boot work: one ordered background chain, started here so the menu starts first. Brick, 8 vs 8 warm
# boots (2026-11-12): hook handoff to menu start 0.95 -> 0.675 s median, ranges do not overlap. Network
# first, so the marker clears early; a game launch waits for it (below). Everything else in this file stays
# in line, including the boot logo write (internal storage, never concurrent with a power-off).
# tg5040 only, Brick-measured; the Miyoo and Anbernic launchers are unchanged.
: > /tmp/zero-boot-net # builtin, tmpfs
( late_wifi_cfg; late_net; rm -f /tmp/zero-boot-net; late_hygiene; late_modeltxt; late_pakclean ) &
EXEC_PATH="/tmp/minui_exec"
NEXT_PATH="/tmp/next"
# Opt-in launch/exit trace (issue #7), the shell half of zero_trace() in utils.c: off unless
# /tmp/zero-trace-on exists. Builtins only, so it costs no fork; /proc/uptime is CLOCK_BOOTTIME.
# /proc/uptime has 10 ms resolution, so sh.* marks only bound spans to +-10 ms; time launch and
# exit between C marks. tg5040 only: issue #7 is TrimUI, and other platforms get just the C marks.
# A dev card can keep the trace on across reboots (the /tmp flag is gone by then): one file test.
[ -f "$USERDATA_PATH/zero-trace-on" ] && : > /tmp/zero-trace-on
ztrace() { [ -f /tmp/zero-trace-on ] || return 0; read _up _ < /proc/uptime; echo "sh.$1 $_up" >> /tmp/zero-trace.log; }
touch "$EXEC_PATH" # tmpfs; a sync here would flush every filesystem for a file that never touches disk
: > /tmp/zero-menu-start # builtin, tmpfs: zerokernel.sh re-arms our kernel only once the menu loop is reached
while [ -f $EXEC_PATH ]; do
	if [ "$DEVICE" = "brick" ]; then
		# GPU-dark menu is BRICK-ONLY, for real (re-verified 2026-07-03 after a bad ungate):
		# writing fb0 produces correct CONTENTS on both devices, but only the Brick panel
		# SCANS OUT fb0 — the Smart Pro display pipeline shows the GLES layer, so fb-present
		# there = black screen while fb0 quietly holds a perfect menu. Do not ungate again
		# unless the SP scanout is actually rebound to fb0.
		ZERO_FB_PRESENT=1 minui.elf &> $LOGS_PATH/minui.txt
	else
		minui.elf &> $LOGS_PATH/minui.txt
	fi
	ztrace ui_done
	[ -f $EXEC_PATH ] && echo $CPU_SPEED_PERF > $CPU_PATH
	echo `date +'%F %T'` > "$DATETIME_PATH"
	sync
	ztrace synced
	
	if [ -f $NEXT_PATH ]; then
		CMD=`cat $NEXT_PATH`
		# WIFI OFF DURING GAMES (2026-10-05). With WiFi up, about half of boots crackle through the whole
		# session (SDL_RenderPresent stalls 25-70 ms ~once a second); with the radio blocked, 0 of 8 frozen-scene
		# boots did (Brick, 8 vs 8 alternating). NextUI users found the same on the Brick and asked for exactly
		# this (LoveRetro/NextUI#408). Only emulators: Tools (Device Sync, Files) keep the network. Back on via
		# the boot path when the game exits, in the background so the menu is not held up.
		# .userdata/shared/keep-wifi-in-games opts out (SSH debugging mid-game).
		# dev-net.sh counts as "on": an auto-resumed game launches while the boot copy is still bringing
		# WiFi up, so it dies FIRST or it starts wpa_supplicant again behind us. /Emus/ matches the
		# built-in paks and the card's community ones (getEmuPath).
		# The stalls are this radio's (XR829/xradio): the H passed the full audio gate with WiFi up (2026-10-03).
		# Miyoo and Anbernic turn WiFi off in games too since D76 (2026-12-08), for battery, not for crackle.
		GAME_WIFI_OFF=0
		case "$CMD" in *"/Emus/"*)
			# AUDIO STRAIGHT TO THE CODEC (D72, 2026-10-06). TrimUI's ALSA default is softvol -> dmix with 2048-frame
			# periods, which grants the game a 4096-frame buffer: ~85 ms on top of minarch's own ~67 ms ring
			# (aplay -v on device). The codec opened directly, as the muOS-derived H image does (pcm.!default ->
			# hw:0,0), takes SDL's two periods of ZERO_AUDIO_SAMPLES: 1024 x 2 = 43 ms. 512 x 2 (21 ms) was tight for
			# SNES (near-misses every ~0.7 s on the Brick, 4 restarts on the Smart Pro); 1024 cleared both. The softvol
			# it skips sits at 100% and MinUI's volume drives the codec's own controls; the mixer only matters with two
			# players, and a game is the only one. minarch ONLY: these are MinUI's own variables, which minarch turns into
			# SDL's AUDIODEV inside its own process (api.c). A standalone emulator pak under /Emus/ (PPSSPP) inherited a
			# plain AUDIODEV and opened the bare codec with its own 256 x 2 = 11.6 ms buffer and no RT thread, or would go
			# silent on a rate the codec refuses: no minarch fallback there (Codex review 5, 2026-10-06). minarch falls
			# back to the default if the codec will not open; a command prefixed AUDIODEV=default overrides it (A/B).
			export ZERO_AUDIO_DEVICE=hw:audiocodec,0
			export ZERO_AUDIO_SAMPLES=1024
			# ...and keep SDL's audio thread on time for that buffer: minarch moves it to SCHED_FIFO (api.c).
			export ZERO_AUDIO_RT=1
			# LOW-LATENCY AUDIO (D74, 2026-10-09): ~55 ms instead of ~115-170 on the Brick, Brick Pro and Smart Pro
			# (latency matrices, .notes/2026-10-08-audio-latency/): 256-sample periods, the ring held at 40 ms, and a jitter
			# guard that starts at 80 ms after every launch, menu close or wake. Needs a measured panel rate: the servo that
			# holds the target only runs on a static rate match, so a model with no MINARCH_PANEL_FPS keeps the audio-paced
			# ring (Codex review 2026-10-09). PAL (50 Hz) content has no match either and keeps it too. Miyoo and Anbernic
			# are not on this yet (D74 says why).
			if [ -n "$MINARCH_PANEL_FPS" ]; then
				export ZERO_AUDIO_SAMPLES=256 ZERO_AUDIO_TARGET_MS=40 ZERO_AUDIO_WARM_MS=80 ZERO_AUDIO_PREFILL_MS=100
			fi
			# The late boot chain (above the loop) may not have settled enable-ssh or started dev-net.sh yet when
			# an auto-resumed game gets here; reading either too early would let WiFi come up mid-game. Bounded
			# (about 6 s), and a stuck marker is dropped so it can cost that only once.
			_bw=0
			while [ -f /tmp/zero-boot-net ] && [ $_bw -lt 100 ]; do sleep 0.05; _bw=$((_bw + 1)); done
			[ -f /tmp/zero-boot-net ] && rm -f /tmp/zero-boot-net
			_dn=$(pgrep -f "bin/dev-net[.]sh" 2>/dev/null) # [.]: never matches a shell whose command line merely quotes it
			# Only on a card that opted into WiFi, the SAME test boot uses to run dev-net.sh at all. Without it, the
			# firmware's late S96 wpa_supplicant (running behind a blocked radio on a WiFi-off card) made this look
			# "on", and the restore below then raised the radio, joined a network, started SSH and armed
			# stay-awake (no deep sleep) for someone who never enabled WiFi (code review, 2026-10-05).
			# /tmp/wifi-restore-pending: the previous game's delayed restore (below) has not brought WiFi back yet,
			# so neither dev-net.sh nor wpa_supplicant is running, yet WiFi IS "on" and must come back after this
			# game too; removing the marker cancels that pending job (code review, 2026-10-07)
			if [ ! -f "$SHARED_USERDATA_PATH/keep-wifi-in-games" ] && { devmode || [ -f "$SHARED_USERDATA_PATH/enable-ssh" ]; } &&
				{ [ -n "$_dn" ] || pidof wpa_supplicant >/dev/null 2>&1 || [ -f /tmp/wifi-restore-pending ]; }; then
				rm -f /tmp/wifi-restore-pending
				GAME_WIFI_OFF=1
				touch /tmp/game-wifi-off # bin/suspend keeps the radio down on wake while this exists
				for p in $_dn; do kill "$p" 2>/dev/null; done
				for p in $(pidof wpa_supplicant udhcpc 2>/dev/null); do kill "$p" 2>/dev/null; done # by pid: busybox killall skips applets
				ifconfig wlan0 down 2>/dev/null
				rfkill block wifi 2>/dev/null
			fi ;;
		esac
		zero_rotate_prev_log_cmd "$CMD" # previous game log (functions above)
		ztrace pre_eval
		eval $CMD
		ztrace game_done
		unset ZERO_AUDIO_DEVICE ZERO_AUDIO_SAMPLES ZERO_AUDIO_RT ZERO_AUDIO_TARGET_MS ZERO_AUDIO_WARM_MS ZERO_AUDIO_PREFILL_MS
		if [ "$GAME_WIFI_OFF" = 1 ]; then
			rm -f /tmp/game-wifi-off
			# back on only when returning to the menu: a power-off from inside the game removed $EXEC_PATH
			# and the loop is about to exec shutdown, which must not race dev-net.sh writing its log to the
			# card (Codex review, 2026-10-05)
			# A few seconds after the menu is back, not in the same instant the CPU ceiling jumps to the top OPP and
			# the menu starts: radio power-up, wpa_supplicant and DHCP on top of that load step is the leading
			# suspect for a Brick Pro reset right after leaving a SNES game (Codex review, 2026-10-07; unproven).
			# The exec-path check repeats after the wait, so a power-off started meanwhile still wins.
			# The pending marker makes a game started within those seconds count as "WiFi on" (above) and cancels
			# this job, so WiFi cannot come back in the middle of that game.
			if [ -f $EXEC_PATH ]; then
				touch /tmp/wifi-restore-pending
				( sleep 3; [ -f $EXEC_PATH ] && [ -f /tmp/wifi-restore-pending ] || exit 0
				  rm -f /tmp/wifi-restore-pending
				  rfkill unblock wifi 2>/dev/null
				  exec sh "$SYSTEM_PATH/bin/dev-net.sh" >/dev/null 2>&1 ) &
			fi
		fi
		rm -f $NEXT_PATH
		[ -f $EXEC_PATH ] && echo $CPU_SPEED_PERF > $CPU_PATH
		echo `date +'%F %T'` > "$DATETIME_PATH"
		sync
		ztrace post_sync
	fi
done

exec shutdown
