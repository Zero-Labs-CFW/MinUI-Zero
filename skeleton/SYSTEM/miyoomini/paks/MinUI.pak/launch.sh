#!/bin/sh
# MiniUI.pak

if [ -z "$LCD_INIT" ]; then
	# an update may have already initilized the LCD
	/mnt/SDCARD/.system/miyoomini/bin/blank.elf

	# init backlight
	echo 0 > /sys/class/pwm/pwmchip0/export
	echo 800 > /sys/class/pwm/pwmchip0/pwm0/period
	echo 6 > /sys/class/pwm/pwmchip0/pwm0/duty_cycle
	echo 1 > /sys/class/pwm/pwmchip0/pwm0/enable

	# init lcd
	cat /proc/ls
	sleep 0.5
fi

# init charger detection
if [ ! -f /sys/devices/gpiochip0/gpio/gpio59/direction ]; then
	echo 59 > /sys/class/gpio/export
	echo in > /sys/devices/gpiochip0/gpio/gpio59/direction
fi

# The SPI-NOR env read (fw_printenv, 10 ms measured warm, 2026-07-25) starts here, in the background, and is
# collected with `wait` where MIYOO_VERSION is set below; the card sweeps and checks in between overlap it.
# Same command, read fresh every boot; the /tmp file is a tmpfs hand-off inside this one boot, not a cache.
# Started after the LCD init on purpose, so nothing new runs while the panel comes up.
/etc/fw_printenv miyoo_version > /tmp/zero-miyoo-version &
_fwenv_pid=$!


#######################################

if [ -f /customer/app/axp_test ]; then
	IS_PLUS=true
else
	IS_PLUS=false
fi
export IS_PLUS

# IS_PLUS IS NOT "IS THE MINI PLUS". The Mini FLIP also ships /customer/app/axp_test — Allium routes
# the Flip and the Plus to the SAME AXP battery implementation (Miyoo285 | Miyoo354 =>
# Miyoo354Battery), and that implementation shells out to axp_test, so the file must be present on a
# Flip. IS_PLUS therefore means "has the AXP PMIC", which is what the battery code wants and is NOT
# a model identity.
#
# Anything keyed to the PLUS SPECIFICALLY must exclude the Flip, and the hall sensor is the test:
# it is the clamshell lid, present only on the Flip, and five independent sources agree on the path
# (ours, upstream MinUI, MyMinUI, spruceOS's MiyooMini.sh, Allium's evdev.rs).
#
# MY_MODEL would be the obvious discriminator but is not resolved until much later in this file.
if [ -e /sys/devices/soc0/soc/soc:hall-mh248/hallvalue ]; then
	IS_FLIP=true
else
	IS_FLIP=false
fi
export IS_FLIP

export PLATFORM="miyoomini"
export SDCARD_PATH="/mnt/SDCARD"

# devmode flag: accept both "devmode" and "devmode.txt" at the card root, matching every
# other card-root flag (flagExists in C does the same). Dev mode = stay-awake + SSH.
devmode() { [ -f "$SDCARD_PATH/devmode" ] || [ -f "$SDCARD_PATH/devmode.txt" ]; }

export BIOS_PATH="$SDCARD_PATH/Bios"
export SAVES_PATH="$SDCARD_PATH/Saves"
# macs and windows leave droppings on any card they mount (._* resource forks, .DS_Store, Thumbs.db,
# desktop.ini). MinUI hides them, Device Sync ignores them, and this sweeps them each boot so they do
# not accumulate; known junk names only, never a user file (parity with the Brick launcher, 2026-09-22).
# The Spotlight index, fsevents logs and no-index markers were missed in that port (.Spotlight-V100 left on
# the H after a Mac mount, 2026-11-02): the markers stop a Mac indexing the card at all.
# Each sweep below is guarded by a builtin existence test: on a card that is already clean (every boot after a
# sweep, until the next Mac or PC mount) the rm/touch/mkdir/find is a fork for nothing, about seven on this path.
# _any is true when any of its arguments exists (or is a link, which rm would also remove).
_any() { for _a; do [ -e "$_a" ] || [ -h "$_a" ] && return 0; done; return 1; }
_any "$SDCARD_PATH/.Spotlight-V100" "$SDCARD_PATH/.Trashes" "$SDCARD_PATH/System Volume Information" &&
	rm -rf "$SDCARD_PATH/.Spotlight-V100" "$SDCARD_PATH/.Trashes" "$SDCARD_PATH/System Volume Information" 2>/dev/null
[ -e "$SDCARD_PATH/.metadata_never_index" ] || touch "$SDCARD_PATH/.metadata_never_index" 2>/dev/null
{ [ -d "$SDCARD_PATH/.fseventsd" ] || mkdir -p "$SDCARD_PATH/.fseventsd"; } &&
	{ [ -e "$SDCARD_PATH/.fseventsd/no_log" ] || touch "$SDCARD_PATH/.fseventsd/no_log" 2>/dev/null; }
# The find only when .fseventsd holds anything besides no_log (a file, or a folder a file could be in), or is
# itself a file, which the find removes.
if [ -d "$SDCARD_PATH/.fseventsd" ]; then
	for _f in "$SDCARD_PATH/.fseventsd"/* "$SDCARD_PATH/.fseventsd"/.[!.]* "$SDCARD_PATH/.fseventsd"/..?*; do
		[ "$_f" = "$SDCARD_PATH/.fseventsd/no_log" ] && continue
		_any "$_f" && { find "$SDCARD_PATH/.fseventsd" -type f ! -name no_log -exec rm -f {} + 2>/dev/null; break; }
	done
elif _any "$SDCARD_PATH/.fseventsd"; then
	find "$SDCARD_PATH/.fseventsd" -type f ! -name no_log -exec rm -f {} + 2>/dev/null
fi
_any "$SDCARD_PATH/.DS_Store" "$SDCARD_PATH"/._* && rm -f "$SDCARD_PATH/.DS_Store" "$SDCARD_PATH"/._* 2>/dev/null
# the & belongs OUTSIDE the subshell: inside it backgrounded only the find, and the sleep 15 ran in the
# foreground of every boot (menu-ready 7 s -> 22 s on the Brick and Smart Pro, 2026-09-22)
( sleep 15; while pidof minarch.elf >/dev/null 2>&1; do sleep 30; done; nice -n 19 find "$SDCARD_PATH/Roms" "$BIOS_PATH" "$SAVES_PATH" "$SDCARD_PATH/Collections" \( -name "._*" -o -name ".DS_Store" -o -name "Thumbs.db" -o -name "ehthumbs.db" -o -name "desktop.ini" \) -exec rm -f {} + 2>/dev/null ) &
export SYSTEM_PATH="$SDCARD_PATH/.system/$PLATFORM"
export CORES_PATH="$SYSTEM_PATH/cores"

# PANEL REFRESH — PER MODEL, and only ever a MEASURED one.
#
# The Mini Plus panel's true refresh is 59.6720 Hz. MEASURED DIRECTLY with tools/panelprobe.c (tight
# page-flip loop, no emulator/audio/scaler, CLOCK_MONOTONIC in-process; three runs agreed to four
# decimals). Corroborated at 59.6873 Hz by timing 120 FBIO_WAITFORVSYNC calls. minarch derives a
# per-core correction from it: NES/SNES -7102ppm, GB/GBC/GBA -929, Genesis -4184, PS1 -4471.
#
# THIS REQUIRES the page-ownership state machine in platform.c (flip_front/active/pending/rendering).
# Enabling the rate match without it caused visible TEARING, twice: matching the producer to the
# panel stops the phase drifting, so the front-page race went from rare to every frame. The producer
# used to guard only against `active` and `pending` — nothing tracked the page being scanned out.
#
# WHY THIS IS GATED. The value above is a property of ONE panel, on the one model we own. The
# original Mini and the Mini Flip ship the same binaries but nobody has measured their panels, and
# an unmeasured rate is worse than none: minarch would pull every core toward a number we invented.
# Leaving it unset costs those models nothing they had before — no rate match is exactly the
# pre-v1.5.4 behaviour. To add a model, run tools/panelprobe.c ON IT and put the result here; do not
# copy the Plus's figure across on the assumption that one SSD202D panel is another.
# Gated on the PLUS specifically, not merely on having an AXP: the Flip sets IS_PLUS too (see the
# note where IS_FLIP is derived), and handing a Flip the Plus's measured figure is exactly the
# invented-number hazard this gate exists to prevent. Its panel has never been measured.
if [ "$IS_PLUS" = "true" ] && [ "$IS_FLIP" != "true" ]; then
	export MINARCH_PANEL_FPS=59.6720
	# Occupancy servo (DRC on ring fill, as RetroArch/NextUI do). It needs a static panel match (here) AND presents
	# that wait for vsync: only Prevent Tearing = Strict does that on this panel. With the default lenient flips audio
	# paces the loop and the servo stands down (minarch, PLAT_presentWaitsForVsync; code review 2026-10-06: the old
	# comment called this loop video-clocked, which it is not). =0 kills it for an A/B.
	export ZERO_AUDIO_SERVO=1
fi
export USERDATA_PATH="$SDCARD_PATH/.userdata/$PLATFORM"
export SHARED_USERDATA_PATH="$SDCARD_PATH/.userdata/shared"
export LOGS_PATH="$USERDATA_PATH/logs"
# zero_rotate_prev_log, zero_rotate_prev_log_cmd and zero_boot_receipt: one copy for every platform. A card without
# it (a partial deploy) gets do-nothing stand-ins: no rotation or receipt, and no "not found" on every launch.
if [ -f "$SDCARD_PATH/.system/res/zero-log.sh" ]; then . "$SDCARD_PATH/.system/res/zero-log.sh"
else zero_rotate_prev_log() { :; }; zero_rotate_prev_log_cmd() { :; }; zero_boot_receipt() { :; }; fi
export DATETIME_PATH="$SHARED_USERDATA_PATH/datetime.txt" # used by bin/shutdown

# guarded: these exist on every boot after the first, and each bare mkdir -p is a fork
[ -d "$USERDATA_PATH" ] || mkdir -p "$USERDATA_PATH"
[ -d "$LOGS_PATH" ] || mkdir -p "$LOGS_PATH"
[ -d "$SHARED_USERDATA_PATH/.minui" ] || mkdir -p "$SHARED_USERDATA_PATH/.minui"

#######################################

# The closed-loop governor owns the clock during gameplay (userspace + scaling_setspeed).
# These stay for the menu//tmp/next path, but note 1296/1488 exceed the top STOCK OPP (1200) --
# overclock.elf reaches them by poking the MPLL directly, which we do not do. Menu runs at a
# real OPP instead.
# OPT-IN shell-side boot timing (ZERO_BOOT_TIMING=1), same switch minui.elf uses for its own
# startup probes. /proc/uptime is monotonic seconds since kernel start, so these stamps line up
# with the kernel's own clock and cost one read each. Off by default: this writes to the SD card.
bt() { [ "$ZERO_BOOT_TIMING" = "1" ] && echo "$(cut -d' ' -f1 /proc/uptime) $1" >> /mnt/SDCARD/boot-timing.txt; }
bt "launch.sh start"
# Boot receipt, DEV CARDS ONLY (devmode.txt at the card root): kernel seconds at menu launch,
# one ~40-byte line per boot. Measured the fleet for the README table (2026-08-31); stays as a
# regression canary on dev cards and costs users nothing.
devmode && zero_boot_receipt

# WIFI OPT-IN — the same one visible wifi.txt at the card root as TrimUI and Anbernic.
# PORTED 2026-08-31 after learning the hard way: the MMP's wifi previously came from an ad-hoc
# community pak that lived ONLY on the card, so the first clean update deleted it and the device
# silently lost networking (Dan's card, tonight). This block is the in-repo replacement. The
# command sequence is not guessed: it is reconstructed from the old pak's own set-x trace, which
# survived in .userdata/miyoomini/logs/Wifi.on-boot.txt on that card.
# The sequence itself lives in bin/wifi-up.sh (moved 2026-09-16 so Tools > WiFi can run the same
# step on TURN ON without a reboot); it parses wifi.txt, logs to logs/wifi.txt.log, and is a no-op
# when wifi.txt is absent or malformed.
if [ -f "$SDCARD_PATH/wifi.txt" ]; then
	sh "$SYSTEM_PATH/bin/wifi-up.sh" &
elif [ "$IS_PLUS" = true ] && [ "$IS_FLIP" != true ]; then
	# WiFi off or never set up: cut the radio rail, as Settings > WiFi Off does. TrimUI rfkill-blocks at boot and h700
	# never loads the driver; this boot did nothing (WiFi audit, 2026-11-30). Whether stock leaves the rail on is
	# unmeasured, so this may be a no-op. Plus only: the Flip has axp_test too and its radio is unchecked.
	/customer/app/axp_test wifioff >/dev/null 2>&1 &
fi

# DEV-ONLY SSH (Dan, 2026-09-07). Gated on devmode.txt at the card root, exactly like the boot
# receipt above, so a user card NEVER starts a daemon — this fork stays runs-cold and radio-quiet.
# WHY THIS EXISTS: the MMP's ssh used to come from an ad-hoc community pak that lived only on the
# card (same pak as the old wifi bring-up). The first clean update deleted it, wifi survived because
# 2026-08-31 absorbed that half into this file, and ssh did not because we never absorbed this half.
# The result was a device that could be updated ONLY by card reader, which cost a whole evening.
# Requires wifi.txt too: without a network there is nothing to listen on.
# Host keys live on the CARD (.userdata/miyoomini/SSH), so they survive updates and the device keeps
# one identity — the orphaned keys the old pak left there are reused rather than regenerated.
# INSTRUMENTATION (2026-09-08): on the first boot of this block it produced NO output whatsoever —
# not even its own first line — with both gate files verified present on the card afterwards. The
# block re-runs correctly under real busybox ash, so the failure is in reaching it, not in it. This
# one line fires on the SAME gate as the boot receipt above (which demonstrably does fire), so the
# next boot separates the three cases instead of costing another evening: line present + "devmode
# ssh" present = the block ran; line present, no "devmode ssh" = a gate was false and it names
# which; NEITHER line = the launcher that ran is not the file on the card.
# Bounded like tg5040's ssh-ip.txt (2026-10-11): every devmode boot appends here and nothing trimmed it.
_sb="$LOGS_PATH/ssh-boot.txt"
if devmode && [ -f "$_sb" ] && [ "$(wc -l < "$_sb")" -gt 400 ]; then
	tail -n 200 "$_sb" > "$_sb.tmp" 2>/dev/null && mv -f "$_sb.tmp" "$_sb" || rm -f "$_sb.tmp"
fi
unset _sb
devmode && echo "reached ssh gate $(date 2>/dev/null) devmode=y wifi=$([ -f "$SDCARD_PATH/wifi.txt" ] && echo y || echo n)" >> "$LOGS_PATH/ssh-boot.txt"
if devmode && [ -f "$SDCARD_PATH/wifi.txt" ]; then
	SSH_DIR="$USERDATA_PATH/SSH"
	# NOT "ssh.txt": the old community pak left an SSH.txt in this same directory, and vfat lookups
	# are case-insensitive, so the two names are ONE file on the device — which made the old pak's
	# 2025 trace look like ours and cost real time to untangle. A distinct name keeps them apart.
	SSH_LOG="$LOGS_PATH/ssh-boot.txt"
	mkdir -p "$SSH_DIR" "$LOGS_PATH" 2>/dev/null
	HK="$SSH_DIR/dropbear_ed25519_host_key"
	{
	echo "== devmode ssh $(date 2>/dev/null)"
	# THE ROOT CAUSE (found on-device 2026-09-08): dropbear needs libutil.so.1, which this firmware's
	# stripped glibc 2.28 does not ship anywhere. We now bundle the ABI-matched armhf lib in
	# .system/miyoomini/lib and point the loader at it. Without this every dropbear died instantly
	# with "libutil.so.1: cannot open shared object file" — and this block swallowed it silently.
	export LD_LIBRARY_PATH="$SYSTEM_PATH/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
	# KEY AUTH on a read-only rootfs: /home is squashfs and /home/root does not exist, and root has a
	# real password so blank login does not work. tmpfs over /home lets us place authorized_keys.
	for AK in "$SDCARD_PATH/authorized_keys" "$SSH_DIR/authorized_keys"; do
		[ -f "$AK" ] || continue
		if ! { [ -d /home/root/.ssh ] && touch /home/root/.ssh/.wt 2>/dev/null && rm -f /home/root/.ssh/.wt; }; then
			mount -t tmpfs tmpfs /home 2>/dev/null
		fi
		mkdir -p /home/root/.ssh 2>/dev/null
		cp "$AK" /home/root/.ssh/authorized_keys 2>/dev/null \
			&& { chmod 700 /home/root/.ssh; chmod 600 /home/root/.ssh/authorized_keys; echo "key auth ready from $AK"; } \
			|| echo "authorized_keys FAILED to install from $AK"
		break
	done
	_db_up() { awk 'NR>1{split($2,a,":"); if (a[2]=="0016" && $4=="0A") f=1} END{exit !f}' /proc/net/tcp 2>/dev/null || pgrep dropbear >/dev/null 2>&1; }
	# our shipped binary, host key on the CARD so identity is stable across updates. Detached so a
	# dying daemon never holds the console.
	DBM="$SYSTEM_PATH/bin/dropbearmulti"
	if [ -x "$DBM" ] && ! _db_up; then
		[ -f "$HK" ] || "$DBM" dropbearkey -t ed25519 -f "$HK" 2>&1
		setsid "$DBM" dropbear -s -r "$HK" -p 22 </dev/null >>"$SSH_LOG" 2>&1 & # -s: key-only (was -B, which allowed BLANK-password root logins; 2026-09-24)
		sleep 1
	fi
	# console's own dropbear as a fallback, at the paths stock firmwares use.
	if ! _db_up; then
		for DB in /customer/app/dropbear /usr/sbin/dropbear /usr/bin/dropbear /bin/dropbear; do
			[ -x "$DB" ] || continue
			if [ -f "$HK" ]; then setsid "$DB" -B -r "$HK" -p 22 </dev/null >>"$SSH_LOG" 2>&1 &
			else setsid "$DB" -B -R -p 22 </dev/null >>"$SSH_LOG" 2>&1 & fi
			sleep 1; _db_up && break
		done
	fi
	_db_up && echo "RUNNING on $(ip -4 addr show wlan0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p' | head -1):22" \
	       || echo "NO SSH DAEMON STARTED — see the error above"
	} >> "$SSH_LOG" 2>&1 &
fi

# Tools folded into Settings (Dan, 2026-09-16): Clock, Focus Mode and WiFi are rows of
# Settings.pak now. Drop the old paks from cards that had them. Clock and Focus Mode are ours by
# name; the WiFi copy is marker-guarded because FAT32 folds case, so "WiFi.pak" is also the
# community Wifi.pak, which we must never delete.
# Existence-guarded (builtin tests): on a card already cleaned these were four forks every boot.
for _p in "Clock.pak" "Focus Mode.pak" "WiFi Toggle.pak"; do
	_any "$SDCARD_PATH/Tools/miyoomini/$_p" && rm -rf "$SDCARD_PATH/Tools/miyoomini/$_p" 2>/dev/null
done
[ -f "$SDCARD_PATH/Tools/miyoomini/WiFi.pak/launch.sh" ] &&
	grep -q 'styled like Deep Sleep.pak' "$SDCARD_PATH/Tools/miyoomini/WiFi.pak/launch.sh" 2>/dev/null && rm -rf "$SDCARD_PATH/Tools/miyoomini/WiFi.pak" 2>/dev/null

# SSH visibility, DEV CARDS ONLY (Dan, 2026-09-08: "We should do that and enable with devmode").
# The pak ships stashed in .system and this block owns the Tools copy, gated on devmode.txt so a user card never gets
# a way to start a daemon. This is the on-demand twin of the boot block earlier in this file, and
# it follows Onion's shape (SSH as a toggle you press, wifi-gated) rather than inventing one — see
# the pak's own header. A dev card that has never had devmode.txt simply never sees it.
SSH_PAK_SRC="$SYSTEM_PATH/paks/tools-stash/SSH.pak"
SSH_PAK_DST="$SDCARD_PATH/Tools/miyoomini/SSH.pak"
if devmode; then
	[ -d "$SSH_PAK_DST" ] || cp -r "$SSH_PAK_SRC" "$SSH_PAK_DST" 2>/dev/null
elif [ -f "$SSH_PAK_DST/launch.sh" ] && grep -q 'DEV CARDS ONLY' "$SSH_PAK_DST/launch.sh" 2>/dev/null; then
	# Remove only OUR copy. "SSH.pak" is exactly the name of the community pak that used to give
	# this device its ssh (review, 2026-09-08): an unconditional rm here would silently delete a
	# user's own tool on their first boot without devmode.txt. The marker string is ours alone.
	rm -rf "$SSH_PAK_DST" 2>/dev/null
fi


export CPU_SPEED_MENU=600000
export CPU_SPEED_GAME=1200000
export CPU_SPEED_PERF=1200000
echo userspace > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
echo $CPU_SPEED_MENU > /sys/devices/system/cpu/cpufreq/policy0/scaling_setspeed 2>/dev/null

# `strings` over the 1.4MB vendor MainUI binary costs a MEASURED 130ms on every single boot, and
# the answer cannot change without a firmware reflash. Cache it. (Same fix as the tg5040
# model-detect cache.) Delete $USERDATA_PATH/model.txt to force a re-probe.
MODEL_CACHE="$USERDATA_PATH/model.txt"
# _one_word FILE: builtin read, true (value in $_ow) only when FILE is one line of plain characters, and only
# then is the value certain to equal `cat` in backticks however this ash treats export. Anything else (several
# lines, spaces, CR) returns false and the caller takes the original fork.
_one_word() {
	_ow=; _ow_x=
	{ IFS= read -r _ow; while IFS= read -r _ow_l || [ -n "$_ow_l" ]; do _ow_x="$_ow_x$_ow_l"; done; } 2>/dev/null < "$1"
	[ -n "$_ow" ] && [ -z "$_ow_x" ] || return 1
	case "$_ow" in *[!A-Za-z0-9_.=-]*) return 1 ;; esac
	return 0
}
if [ -s "$MODEL_CACHE" ]; then
	if _one_word "$MODEL_CACHE"; then export MY_MODEL="$_ow" # builtin read, no cat fork
	else export MY_MODEL=`cat "$MODEL_CACHE"`; fi
else
	export MY_MODEL=`strings -n 5 /customer/app/MainUI | grep MY`
	[ -n "$MY_MODEL" ] && echo "$MY_MODEL" > "$MODEL_CACHE"   # never cache a failed probe: it stuck forever (audit 2026-09-23)
fi

# Collect the fw_printenv started at the top of this file. A missing hand-off file falls back to the in-line read.
wait $_fwenv_pid
if [ -f /tmp/zero-miyoo-version ]; then
	if _one_word /tmp/zero-miyoo-version; then MIYOO_VERSION=$_ow
	else MIYOO_VERSION=`cat /tmp/zero-miyoo-version`; fi
else
	MIYOO_VERSION=`/etc/fw_printenv miyoo_version`
fi
export MIYOO_VERSION=${MIYOO_VERSION#miyoo_version=}

#######################################

# killall tee # NOTE: killing tee is somehow responsible for audioserver crashes
rm -f "$SDCARD_PATH/update.log"

#######################################

export LD_LIBRARY_PATH=$SYSTEM_PATH/lib:$LD_LIBRARY_PATH
export PATH=$SYSTEM_PATH/bin:$PATH

#######################################

# AUDIO: one system-lifetime codec owner.
#
# Every pop on this device is an MI_AO power transition -- boot enable, per-game enable/disable,
# poweroff. Muting cannot hide one: MI_AO_SETMUTE gates the DATA path only (proven on device --
# muting never fixed the exit pop; not calling MI_AO_Disable did). One long-lived owner means the
# codec powers up once and never cycles, so the game-boundary pops have nothing to fire on.
#
# SDL2 uses its STOCK OSS backend (src/audio/dsp), selected per-game with SDL_AUDIODRIVER=dsp,
# and libpadsp redirects /dev/dsp into audioserver. This is what MyMinUI actually ships; their
# other/sdl2.patch is an unused draft and applying it here broke game launch.
# The Mini PLUS uses the STOCK /customer/app/audioserver (audioserver.mod is the non-Plus path).
AUDIO_SHIM=/customer/lib/libpadsp.so
AUDIO_FIFO=/tmp/audio_fifo_server

# Is the daemon USABLE right now? Every condition is checked at the moment of use, never cached:
# a boot-time verdict goes stale the instant the daemon dies, and acting on a stale one forces
# games onto a dead OSS path, which is silence.
audio_daemon_ok() {
	# Plus ONLY. The stock /customer/app/audioserver is the qualified path for THIS model; other
	# Miyoo models use audioserver.mod, which is not qualified here. Testing for the binary is not
	# enough -- keep everything else on explicit direct MMIYOO.
	#
	# The Flip must be EXCLUDED explicitly: it ships /customer/app/axp_test too, so IS_PLUS is true
	# there. IS_PLUS means "has the AXP PMIC", not "is the Plus" — see where IS_FLIP is derived.
	# Without this a Flip that happens to have the daemon, shim and FIFO would be routed through an
	# audio path nobody has qualified on that hardware.
	[ "$IS_PLUS" = "true" ] || return 1
	[ "$IS_FLIP" != "true" ] || return 1
	[ -x /customer/app/audioserver ] || return 1
	# The client shim is what actually routes /dev/dsp into the daemon. Without it, selecting the
	# OSS driver just opens the raw device and the game is silent.
	[ -f "$AUDIO_SHIM" ] || return 1
	pgrep audioserver >/dev/null 2>&1 || return 1
	[ -e "$AUDIO_FIFO" ] || return 1
	return 0
}

# Bring the daemon up and WAIT until it is genuinely serving. Bounded (~5s) so a broken daemon can
# never hang the launcher; returns non-zero instead, and the caller falls back.
audio_daemon_start() {
	[ "$IS_PLUS" = "true" ] || return 1
	[ "$IS_FLIP" != "true" ] || return 1   # Flip has axp_test too; see audio_daemon_ok
	[ -x /customer/app/audioserver ] || return 1
	# Check the CLIENT SHIM *before* spawning anything. Without libpadsp we cannot route games to
	# the daemon — but a spawned daemon would still CLAIM MI_AO, and then the direct-MMIYOO fallback
	# could not open the codec and the game would be silent. Never start an owner we cannot use.
	[ -f "$AUDIO_SHIM" ] || return 1
	if ! pgrep audioserver >/dev/null 2>&1; then
		# The FIFOs OUTLIVE the daemon (measured: SIGKILL it and /tmp/audio_fifo_server is still
		# there). A leftover would make readiness pass instantly against a daemon that has not
		# started serving yet. Safe to remove -- nothing owns them when no daemon is running.
		rm -f /tmp/audio_fifo_server /tmp/audio_fifo_ioctl_req /tmp/audio_fifo_ioctl_res
		# idempotent: this branch only runs when no owner exists, so we never stack a second one
		/customer/app/audioserver -60 &
	fi
	i=0
	while [ $i -lt 50 ]; do
		audio_daemon_ok && return 0
		sleep 0.1
		i=$((i+1))
	done
	return 1
}

# Release the codec from a daemon we are NOT going to use. A daemon that is alive but not serving
# (no FIFO, or no shim to reach it with) still OWNS MI_AO, so handing the device to a direct-MMIYOO
# game would leave that game unable to open the codec — silent, with nothing in the logs to say why.
# Stop it and confirm it is gone before selecting direct audio.
audio_daemon_release() {
	pgrep audioserver >/dev/null 2>&1 || return 0
	killall audioserver 2>/dev/null
	i=0
	while [ $i -lt 20 ]; do
		pgrep audioserver >/dev/null 2>&1 || break
		sleep 0.1
		i=$((i+1))
	done
	pgrep audioserver >/dev/null 2>&1 && killall -9 audioserver 2>/dev/null
	sleep 0.3
	# its FIFOs outlive it; leave nothing that could later look like readiness
	rm -f /tmp/audio_fifo_server /tmp/audio_fifo_ioctl_req /tmp/audio_fifo_ioctl_res
	pgrep audioserver >/dev/null 2>&1 && return 1
	return 0
}

#######################################

bt "lumon"
lumon.elf & # adjust lcd luma and saturation

# Restore the USER's brightness before the charge screen.
#
# LCD init above parks the backlight at duty 6 — the value SetBrightness(0) maps to, i.e. the
# dimmest step — and the saved level is only applied later by keymon's InitSettings(). batmon runs
# in between, so it both DREW and RESTORED at duty 6: plugging in a powered-off device showed the
# battery screen as dim as the panel goes, whatever the user had set.
#
# Brightness only, deliberately: syncsettings.elf would do this but also calls SetVolume(), which
# touches MI_AO — and audioserver has not claimed the codec yet at this point. Enabling MI_AO here
# would risk the 0xa0052009 "cannot reconfigure an enabled device" wall that stops the daemon
# starting at all. This is pure PWM sysfs and cannot interfere.
#
# msettings.bin is a struct of ints: version, brightness, headphones, speaker, jack.
# Brightness is the second, at byte offset 4. Mapping matches msettings.c SetBrightness():
# 0 -> duty 6, otherwise value*10.
MSETTINGS="$USERDATA_PATH/msettings.bin"
if [ -s "$MSETTINGS" ]; then
	# od alone, and the `tr -d ' '` done with builtins: drop every space, then the newlines that end up trailing
	# (the $(...) of the old pipeline stripped those after tr). Same string, one process instead of a pipeline.
	B=$(od -An -tu4 -j4 -N4 "$MSETTINGS" 2>/dev/null)
	while :; do case "$B" in *" "*) B=${B%%" "*}${B#*" "} ;; *) break ;; esac; done
	while :; do case "$B" in *"
") B=${B%"
"} ;; *) break ;; esac; done
	case "$B" in
		''|*[!0-9]*) B="" ;;
		*) [ "$B" -gt 10 ] && B="" ;;   # out of range: leave the boot default alone
	esac
	if [ -n "$B" ]; then
		[ "$B" = "0" ] && DUTY=6 || DUTY=$((B * 10))
		echo $DUTY > /sys/class/pwm/pwmchip0/pwm0/duty_cycle 2>/dev/null
	fi
fi

# CHARGE-ONLY MODE — deliberately the FIRST thing after backlight setup, and ahead of audioserver,
# keymon, minui, the governor and any core. Plugging in a powered-off device should light a battery
# screen, not boot a games console in the dark: nothing below this line has any business running
# while the user is only charging.
#
# Behaviour (matches the Brick/SP screen this renders):
#   POWER          -> exits, boot continues (exactly once)
#   charger pulled -> exits, boot continues  (the old one ran `shutdown` here, so unplugging
#                     powered the device off)
#   idle           -> dims only, stays responsive  (the old one blanked after 3s and blocked,
#                     which was indistinguishable from a hang and got reported as a crash twice)
#
# ONE predicate, and it lives in batmon. The launcher used to gate on `axp_test` field 7 == 3,
# which is AXP reg 0x00 BIT 2 — battery current direction. That bit CLEARS when the battery is
# full, so a plugged-in device at 100% read as "not charging" and booted straight to the menu,
# while batmon (which gates on ACIN/VBUS presence) would have stayed. Two notions of "charging" in
# two places is how that divergence survived. batmon now decides, and exits immediately when the
# device is not externally powered.
# batmon owns the decision on AXP hardware: its preflight reads the PMIC once and returns
# immediately unless external power is actually present (measured: 20 invocations on battery in 0s).
#
# But batmon is AXP-ONLY -- isPowered() is a raw i2c read with no gpio path. On the original Mini
# (no AXP) that read always fails, so "one predicate in batmon" silently meant NO CHARGE SCREEN AT
# ALL on that model, even though platform.c and keymon both read gpio59 there correctly. The gate
# below is therefore not a duplicate hardware rule, it is the non-AXP branch batmon does not have.
# Select on the AXP PMIC ITSELF, not on the presence of an i2c bus. batmon does a raw AXP read, and
# an i2c ADAPTER NODE DOES NOT PROVE THE AXP SLAVE IS PRESENT — it is a proxy for the question, not
# the question. (I have no device evidence that a Mini actually exposes /dev/i2c-1, so this is a
# correctness change on the predicate, not a fix for an observed failure.) IS_PLUS is derived from
# /customer/app/axp_test and means exactly "has the AXP", which is what is being asked here — the
# one place where its literal meaning is the right one. The Flip is deliberately NOT excluded: it
# has an AXP and wants the AXP path.
if [ "$IS_PLUS" = "true" ]; then
	batmon.elf
else
	CHARGING=`cat /sys/devices/gpiochip0/gpio/gpio59/value 2>/dev/null`
	[ "$CHARGING" = "1" ] && batmon.elf
fi

#######################################

# Audio comes up AFTER charge mode exits: a charging device needs no codec, and starting the daemon
# first would have it hold MI_AO through the whole charging session for nothing.
# Still before minui.elf, and that ordering is load-bearing: the daemon must claim MI_AO before
# anything else opens it, or MI_AO_SetPubAttr fails with 0xa0052009 and it dies. This is the only
# moment in the session when it can win the codec.
bt "audio daemon start"
audio_daemon_start
bt "audio daemon ready"
AUDIO_DAEMON=0
if audio_daemon_ok; then
	AUDIO_DAEMON=1
	AUDIO_RETRY=1   # one revival attempt is allowed if it later dies; see the launch site
else
	# Same reasoning as the per-launch fallback below, and it has to be here too: a daemon that
	# SPAWNED but never became ready is still a live process HOLDING MI_AO. Leaving it alive and
	# quietly selecting direct MMIYOO gave every game of the session a codec it could not open --
	# silence, with a healthy-looking log. Take the device back before anyone else asks for it.
	#
	# audio_daemon_release returns non-zero when the process SURVIVED even SIGKILL (or respawned).
	# Ignoring that lands us in exactly the silent-fallback state this block exists to prevent, so
	# say so loudly rather than booting into a session where no game can make a sound.
	if ! audio_daemon_release; then
		echo "ZERO: audioserver survived release — MI_AO is still held, games will be SILENT" >&2
		say.elf "audio error" 2>/dev/null || true
	fi
	# It never won the codec at boot, which is the only moment it can (see the launch site); a
	# revival attempt would stall each launch for the readiness timeout and still fail.
	AUDIO_RETRY=0
fi

# Do NOT export the shim globally. libpadsp is fragile for non-SDL clients -- a program that
# actually drives /dev/dsp segfaults under it (measured) -- and keymon, the shutdown helper and
# every other child inherit whatever is exported here. The menu plays no audio and does not need
# it; only the game process tree does (applied at the launch site below).
unset LD_PRELOAD
export AUDIO_DAEMON

bt "keymon"
keymon.elf & # &> /mnt/SDCARD/keymon.txt &

#######################################

# init datetime — RTC-FIRST on this device (inverted vs upstream, which restores from a file
# unless `enable-rtc` exists).
#
# MEASURED 2026-07-25: this board has a working battery-backed RTC and it is ACCURATE.
#   /sys/class/rtc/rtc0/time  22:16:18     <- correct to the second
#   system clock              22:11:19     <- 5 minutes behind
#   datetime.txt              22:08:32     <- what upstream's restore had written back
# Restoring from datetime.txt therefore OVERWRITES a good clock with the timestamp of the last
# shutdown, so the clock walks backwards every boot. Verified after inverting: system, RTC and
# wall clock all read 22:18:03.
#
# IMPORTANT — this must stay safe on the OTHER models in this family. The Plus has an RTC; the
# original Miyoo Mini is widely reported not to (and any unit's backup cell can die). Trusting the
# RTC unconditionally would leave such a device sitting at the kernel's 1970 epoch with the
# file-restore fallback disabled — a worse clock than before.
#
# So this does NOT assume an RTC exists: it asks whether the clock the kernel came up with is
# PLAUSIBLE. The kernel seeds the system clock from the RTC at boot when one is present, so a
# sane year means a working RTC, and 1970 means there isn't one (or it lost power).
#   RTC present + sane  -> keep it (correct time, no rewind)
#   no RTC / dead cell  -> fall back to datetime.txt exactly as upstream does
# `disable-rtc` forces the file-restore path regardless.
RTC_SANE=0
[ "$(date +%Y)" -ge 2024 ] 2>/dev/null && RTC_SANE=1
if [ -f "$DATETIME_PATH" ] && { [ "$RTC_SANE" = "0" ] || [ -f "$USERDATA_PATH/disable-rtc" ]; }; then
	DATETIME=`cat "$DATETIME_PATH"`
	date +'%F %T' -s "$DATETIME"
	DATETIME=`date +'%s'`
	date -u -s "@$DATETIME"
fi

#######################################

AUTO_PATH=$USERDATA_PATH/auto.sh
if [ -f "$AUTO_PATH" ]; then
	"$AUTO_PATH"
fi

case "$0" in */*) cd "${0%/*}" ;; esac # dirname without the fork

#######################################

EXEC_PATH=/tmp/minui_exec
NEXT_PATH="/tmp/next"
# `true` is a regular ash builtin, so a failed redirect returns false as touch did, rather than ending the shell
# the way it would on the special builtin `:`. The sync stays: it also commits this boot's card writes.
true > "$EXEC_PATH" && sync
while [ -f "$EXEC_PATH" ]; do
	minui.elf &> $LOGS_PATH/minui.txt
	
	echo `date +'%F %T'` > "$DATETIME_PATH"
	sync
	
	if [ -f $NEXT_PATH ]; then
		CMD=`cat $NEXT_PATH`
		# Re-decide ownership at EVERY launch. The daemon can die between games, and a verdict
		# computed at boot would keep routing games to an OSS endpoint that no longer exists — the
		# game would run silently while looking perfectly healthy.
		#
		# Revival is attempted AT MOST ONCE per session, and usually cannot work. MEASURED: once
		# minui.elf has the codec open, a restarted daemon dies immediately with
		#     MI_AO_SetPubAttr[3364]: Dev0 failed to set pub attr!!! error number:0xa0052009
		# the same "cannot reconfigure an ENABLED device" wall this project keeps hitting. The
		# daemon only wins the codec at boot, before the menu opens it. So retrying on every launch
		# would stall each one for the full readiness timeout and still fail; after one failure we
		# stay on direct MMIYOO for the rest of the session and recover at the next boot.
		if audio_daemon_ok || { [ "$AUDIO_RETRY" = "1" ] && audio_daemon_start; }; then
			AUDIO_DAEMON=1
			export SDL_AUDIODRIVER=dsp
			# NOT exported. Exporting put the shim on every helper the pak spawns -- needs-swap,
			# dd, mkswap, say.elf -- and this file states two screens up that libpadsp segfaults
			# non-SDL clients that drive /dev/dsp. Applied to the minarch process ALONE, at its
			# exec, via MINARCH_PRELOAD (see the pak launch.sh invocation).
			MINARCH_PRELOAD=$AUDIO_SHIM
		else
			# EXPLICIT fallback, and it must name the driver. Merely unsetting SDL_AUDIODRIVER is
			# not enough: OSS is registered BEFORE MMIYOO in SDL2 bootstrap[] (src/audio/SDL_audio.c
			# -- DSP at 114, MMIYOO at 126), so SDL would auto-pick dsp again and route into
			# nothing. The pop returns on this path; silence would be the worse failure.
			# Take the codec back first. Reaching here with a daemon still running means it is
			# wedged or unreachable; it would keep MI_AO and this game would open nothing.
			audio_daemon_release
			AUDIO_DAEMON=0
			AUDIO_RETRY=0   # do not stall every later launch on a revival that cannot succeed
			export SDL_AUDIODRIVER=MMIYOO
			MINARCH_PRELOAD=
		fi
		# The game needs its OWN ownership mode: in daemon mode minarch is only an OSS client and
		# must NOT disable the codec on exit/crash (PLAT_resetAudio honours this).
		export AUDIO_DAEMON MINARCH_PRELOAD
		# WIFI OFF DURING GAMES (D76, 2026-12-08), as TrimUI does (D68). There it fixed a crackle; here it is for
		# battery and one rule on every device (Dan), and the saving is unmeasured. Only emulators: Tools (Device Sync,
		# File Transfer) keep the network. .userdata/shared/keep-wifi-in-games opts out (SSH debugging mid-game).
		# The marker keeps bin/wifi-up.sh from starting the radio again until the game exits. Only with wifi.txt
		# present: WiFi off in Settings (wifi.txt.off) or never set up is left alone.
		GAME_WIFI_OFF=0
		case "$CMD" in *"/Emus/"*)
			if [ -f "$SDCARD_PATH/wifi.txt" ] && [ -x /customer/app/axp_test ] && [ ! -f "$SHARED_USERDATA_PATH/keep-wifi-in-games" ]; then
				GAME_WIFI_OFF=1
				touch /tmp/game-wifi-off
				rm -f /tmp/wifi-restore-pending # the previous game's restore has not run yet: it never will
				# NEVER ON THE LAUNCH PATH (Dan, 2026-12-08: the first version made opening and closing games slow):
				# the off runs in the background so the game starts at once, and the restore below waits until the
				# menu is up, as on Anbernic and TrimUI.
				# a bring-up still running (boot, or the previous game exit) dies first, or it starts the supplicant
				# again behind us. Device Sync's background reconnect too (up to 40 s after the pak exits, and it does
				# not know the marker); the restore at game exit brings the home network back instead.
				( for _c in /proc/[0-9]*/cmdline; do
					case "$(tr '\0' ' ' < "$_c" 2>/dev/null)" in *bin/wifi-up.sh*|*"sync-net.sh restore-wifi"*) _k=${_c#/proc/}; kill "${_k%/cmdline}" 2>/dev/null ;; esac
				  done
				  for p in $(pidof wpa_supplicant udhcpc 2>/dev/null); do kill "$p" 2>/dev/null; done # by pid: busybox killall skips applets
				  ifconfig wlan0 down 2>/dev/null
				  # the radio rail too, where boot cuts it (above): Plus only, the Flip radio is unchecked
				  if [ "$IS_PLUS" = true ] && [ "$IS_FLIP" != true ]; then /customer/app/axp_test wifioff; fi ) >/dev/null 2>&1 &
				GAME_WIFI_OFF_PID=$!
			fi ;;
		esac
		zero_rotate_prev_log_cmd "$CMD" # previous game log (functions above)
		eval $CMD
		unset SDL_AUDIODRIVER MINARCH_PRELOAD
		if [ "$GAME_WIFI_OFF" = 1 ]; then
			rm -f /tmp/game-wifi-off
			# Back on a few seconds after the menu is up, not in the instant it starts (radio power-up, USB
			# enumeration and the supplicant land on the menu start otherwise); not when the loop is about to shut
			# down. /tmp/wifi-restore-pending holds the job's number: a game started meanwhile removes it (above),
			# and the job only acts on its own number.
			if [ -f "$EXEC_PATH" ]; then
				GAME_WIFI_SEQ=$((${GAME_WIFI_SEQ:-0} + 1))
				echo "$GAME_WIFI_SEQ" > /tmp/wifi-restore-pending
				( sleep 3
				  { read -r _t < /tmp/wifi-restore-pending; } 2>/dev/null && [ "$_t" = "$GAME_WIFI_SEQ" ] && [ -f "$EXEC_PATH" ] || exit 0
				  rm -f /tmp/wifi-restore-pending
				  # a game that lasted under a second: let its off finish first (bounded, 5 s)
				  _i=0; while kill -0 "$GAME_WIFI_OFF_PID" 2>/dev/null && [ "$_i" -lt 5 ]; do sleep 1; _i=$((_i + 1)); done
				  exec sh "$SYSTEM_PATH/bin/wifi-up.sh" ) &
			fi
		fi
		rm -f $NEXT_PATH
		if [ -f "/tmp/using-swap" ]; then
			swapoff $USERDATA_PATH/swapfile
			rm -f "/tmp/using-swap"
		fi
		
		echo `date +'%F %T'` > "$DATETIME_PATH"
		sync
	fi
done

shutdown # just in case
