#!/bin/sh
# MinUI Zero Settings: the device-wide toggles on one screen, drawn like the in-game Options
# (label, value, a description under the list; Dan, 2026-09-16: "similar to Frontend design").
# Every row is also a small file on the card (README > Flags): this pak only creates or removes
# those files, so the computer path keeps working and nothing on an existing card migrates.
# ONE script, duplicated per platform (parity rule: change one, diff the others); the
# device-specific lines are guarded. settings.elf draws and reports, this script applies.

CARD="$SDCARD_PATH"
SHARED="$SHARED_USERDATA_PATH"
NO_RECENTS="$CARD/no-recents"
NO_FAVORITES="$CARD/no-favorites"
FOCUS="$CARD/focus"
HIDE_TOOLS="$CARD/hide-tools"
NO_HINTS="$CARD/no-hints"
DEEP_SLEEP_OFF="$SHARED/disable-deep-sleep"
WTXT="$CARD/wifi.txt"
WOFF="$CARD/wifi.txt.off"

# a flag counts with or without .txt, exactly as the launcher reads it (flagExists): a Windows-made
# no-recents.txt showed On here and could never be cleared from the device (audit 2026-09-24)
has_flag() { [ -f "$1" ] || [ -f "$1.txt" ]; }
clear_flag() { rm -f "$1" "$1.txt"; }
flag_off() { if has_flag "$1"; then echo Off; else echo On; fi; } # file present = Off (the opt-out flags)

# WiFi: the card's wifi.txt stays the ONE source of truth (SSID:password, opt-in by existing). The
# row shows the real state and flips the file between wifi.txt and wifi.txt.off. No file, no row
# (Dan, 2026-09-16: "I don't think we should promote networking, it's mostly for dev tooling").
wifi_state() { # prints: up <ip> | joined | down
	S=$(cat /sys/class/net/wlan0/operstate 2>/dev/null)
	if [ "$S" = "up" ]; then
		IP=$(ip -4 addr show wlan0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p' | head -1)
		[ -n "$IP" ] || IP=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p') # busybox without ip (h700)
		[ -n "$IP" ] && echo "up $IP" || echo "joined"
	else
		echo "down"
	fi
}
wifi_ssid() { tr -d '\r' < "$1" | sed "1s/^$(printf '\357\273\277')//;/^#/d;/^[[:space:]]*\$/d" | head -1 | cut -d: -f1; }
# Anbernic boards without a radio (bin/board radio; empty on the platforms that have no bin/board): none = no row,
# missing = the driver loaded and no chip answered (the RG35XX 2024), said in the row so Off stays reachable
RADIO=$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)
wifi_row() { # sets WIFI_VALUES WIFI_CURRENT WIFI_DESC
	if [ -f "$WTXT" ]; then
		WIFI_VALUES="On|Off"; WIFI_CURRENT=On
		[ "$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)" = missing ] && { WIFI_DESC="No WiFi chip found on this handheld."; return; }
		case "$(wifi_state)" in
			up*)    WIFI_DESC="Connected to \"$(wifi_ssid "$WTXT")\", IP $(wifi_state | cut -d' ' -f2)." ;;
			joined) WIFI_DESC="Joining \"$(wifi_ssid "$WTXT")\"..." ;;
			*)      WIFI_DESC="Not connected to \"$(wifi_ssid "$WTXT")\" yet.\nTakes a minute, or the password is wrong." ;;
		esac
	else
		WIFI_VALUES="On|Off"; WIFI_CURRENT=Off
		WIFI_DESC="On: connects to \"$(wifi_ssid "$WOFF")\"."   # SSH only follows on TrimUI (audit 2026-09-24): not promised here
		# Off keeps the driver loaded, so a chip found missing stays missing (Codex review 2026-11-04)
		[ "$(sh "$SYSTEM_PATH/bin/board" radio 2>/dev/null)" = missing ] && WIFI_DESC="No WiFi chip found on this handheld."
	fi
}
wifi_off() {
	mv "$WTXT" "$WOFF"; sync
	# take the radio down NOW, not just at next boot
	# by pid: the Brick's busybox killall does nothing to applets, so udhcpc kept running (audit 2026-09-23)
	# Anbernic: muOS's connect also starts keepalive.sh (it reconnects on a failed ping) and dhcpcd, as
	# bin/suspend notes; both outlived Off (WiFi audit, 2026-11-30). keepalive first, so it cannot reconnect.
	# A script, so match its command line. Nothing matches elsewhere.
	# A bring-up still running (boot, a game exit, a quick On then Off) checked the toggle before this and would start
	# the radio again behind Off, so stop those first too (WiFi audit, 2026-11-30). TrimUI's delayed post-game restore
	# waits on /tmp/wifi-restore-pending.
	# TrimUI's net-keeper.sh restarts WiFi on a lost link; On runs dev-net.sh again, which starts a new one (Fable review).
	rm -f /tmp/wifi-restore-pending
	for c in /proc/[0-9]*/cmdline; do
		case "$(tr '\0' ' ' < "$c" 2>/dev/null)" in *keepalive.sh*|*net-keeper.sh*|*bin/dev-net.sh*|*bin/wifi-up.sh*|*system/network.sh\ connect*)
			p=${c#/proc/}; kill "${p%/cmdline}" 2>/dev/null ;; esac
	done
	# by comm, not pidof: the Anbernic own rootfs has no pidof, so its clients outlived Off (Fable review)
	for c in /proc/[0-9]*/comm; do
		read -r n < "$c" 2>/dev/null || continue
		case "$n" in wpa_supplicant|udhcpc|dhcpcd) p=${c#/proc/}; kill "${p%/comm}" 2>/dev/null ;; esac
	done
	ifconfig wlan0 down 2>/dev/null
	command -v rfkill >/dev/null 2>&1 && rfkill block wifi 2>/dev/null
	# Bluetooth too: muOS's connect runs `rfkill unblock all`, and an Off that cut it short left Bluetooth on (Fable
	# review). Through sysfs, which every platform has. Zero never uses Bluetooth.
	for r in /sys/class/rfkill/rfkill*; do
		[ "$(cat "$r/type" 2>/dev/null)" = bluetooth ] && echo 0 > "$r/state" 2>/dev/null
	done
	# Miyoo: the PMIC can cut the radio's power rail entirely (guarded no-op elsewhere)
	[ -x /customer/app/axp_test ] && /customer/app/axp_test wifioff >/dev/null 2>&1
	# Stay-awake that WiFi armed for SSH (/tmp/stay_awake.wifi) goes with it: nobody can reach SSH now, and it blocked
	# sleep until reboot (WiFi audit, 2026-11-30). Never on a dev card, where devmode or the Stay Awake tool own it.
	if [ -f /tmp/stay_awake.wifi ] && [ ! -f "$CARD/devmode" ] && [ ! -f "$CARD/devmode.txt" ] && [ ! -f "$SHARED/dev-stay-awake" ]; then
		rm -f /tmp/stay_awake
	fi
}
wifi_on() {
	mv "$WOFF" "$WTXT"; sync
	[ -f /tmp/stay_awake.wifi ] && touch /tmp/stay_awake # what Off lifted (above)
	# bring the radio up NOW: the same step the boot path runs, per platform
	sh "$SYSTEM_PATH/bin/wifi-up.sh" >/dev/null 2>&1 &
}

while :; do
	set --
	set -- "$@" recents   "Recents"   "On|Off" "$(flag_off "$NO_RECENTS")"   "On: Recently Played on the main menu.\nOff: hidden, and plays are not recorded."
	# Favorites and Focus are ONE row with three values (Dan, 2026-09-16: two rows made Focus depend
	# on Favorites in a way the user had to manage). Focus with nothing favorited just waits: the
	# launcher shows the normal menu until the first favorite exists.
	if has_flag "$NO_FAVORITES"; then FAV=Off; elif has_flag "$FOCUS"; then FAV=Focus; else FAV=On; fi
	set -- "$@" favorites "Favorites" "Off|On|Focus" "$FAV" "Y in a game's menu makes it a favorite.\nOn: Favorites appears on the main menu.\nFocus: the main menu is only your favorites."
	if has_flag "$HIDE_TOOLS"; then TOOLS=Hidden; else TOOLS=Shown; fi
	set -- "$@" tools "Tools" "Shown|Hidden" "$TOOLS" "Hidden: SELECT + START at the main menu\nstill opens Tools."
	set -- "$@" hints "Menu Hints" "On|Off" "$(flag_off "$NO_HINTS")" "On: button hints under each list.\nOff: hidden, and lists show one more row."
	# deep sleep exists on TrimUI and Anbernic; the Miyoo cannot (its bin/suspend is the faux sleep). On h700 only
	# the boards that carry the sleep flag (bin/board; PLAT_supportsDeepSleep reads the same table) suspend.
	if [ "$PLATFORM" != "miyoomini" ] && { [ "$PLATFORM" != "h700" ] || sh "$SDCARD_PATH/.system/h700/bin/board" has sleep; }; then
		set -- "$@" deepsleep "Deep Sleep" "On|Off" "$(if [ -f "$DEEP_SLEEP_OFF" ]; then echo Off; else echo On; fi)" "On: suspends to RAM when idle. Near-zero\npower, wakes instantly. Off: sleeps like stock."
	fi
	# Optimize CPU (TrimUI only; Dan, 2026-09-16: "saying it's been optimized or not"). The pak
	# keeps its own reviewed state machine; this row only READS this chip's result and hands off
	# to the pak on A. Same slot layout as the pak: undervolt/chips/<serial>/.
	UV_PAK="$SYSTEM_PATH/paks/Optimize CPU.pak/launch.sh"
	if [ -f "$UV_PAK" ]; then
		UV_DIR="$USERDATA_PATH/undervolt"
		UV_CHIP=$(grep sunxi_serial /sys/class/sunxi_info/sys_info 2>/dev/null | awk -F: '{print $2}' | tr -d ' \t\r\n')
		UV_SLOT="$UV_DIR/chips/$UV_CHIP"
		if [ -f "$UV_DIR/ARMED" ]; then
			UV_N=$(grep -cE '^[0-9]+ (CLIFF|DONE)' "$UV_SLOT/margins.log" 2>/dev/null)
			# uvmap.sh holds this lock while it measures; armed without it = paused until a restart
			if [ -d /tmp/uvmap.lock ]; then
				UV_VALUE="Measuring"
				UV_DESC="${UV_N:-0} of 8 steps done. Keep it charging.\nPress A for details."
			else
				UV_VALUE="Paused"
				UV_DESC="${UV_N:-0} of 8 steps done. Plug in, then restart.\nPress A for details."
			fi
		elif [ -n "$UV_CHIP" ] && [ -f "$UV_SLOT/table.conf" ] && [ -f "$UV_SLOT/calibration" ] && [ "$(tr -d ' \t\r\n' < "$UV_SLOT/table.chip" 2>/dev/null)" = "$UV_CHIP" ]; then
			UV_VALUE="Optimized"
			UV_DESC="Undervolted to this chip's measured minimum.\nPress A to manage."
		elif [ -n "$UV_CHIP" ] && [ -f "$UV_SLOT/table.conf.reverted" ] && [ -f "$UV_SLOT/calibration" ]; then
			UV_VALUE="Stock"
			UV_DESC="Saved tuning available, factory voltage now.\nPress A to re-enable."
		else
			UV_VALUE="Stock"
			UV_DESC="Finds this chip's lowest safe voltage.\nCooler, longer battery, same speed. Press A."
		fi
		set -- "$@" optimize "Optimize CPU" "" "$UV_VALUE" "$UV_DESC"
	fi
	# TrimUI: a dev card on WiFi without wifi.txt gets one first, or it had no row (bin/wifi-adopt.sh; absent elsewhere,
	# where WiFi comes from wifi.txt alone)
	[ -f "$SYSTEM_PATH/bin/wifi-adopt.sh" ] && sh "$SYSTEM_PATH/bin/wifi-adopt.sh" 2>/dev/null
	if { [ -f "$WTXT" ] || [ -f "$WOFF" ]; } && [ "$RADIO" != none ]; then
		wifi_row
		set -- "$@" wifi "WiFi" "$WIFI_VALUES" "$WIFI_CURRENT" "$WIFI_DESC"
	fi
	# same 12/24 h choice as the clock tool and the menu clock (clock.elf keeps it in show_24hour)
	if [ -f "$USERDATA_PATH/show_24hour" ]; then NOW=$(date '+%H:%M'); else NOW=$(date '+%l:%M %p' | sed 's/^ *//'); fi
	set -- "$@" datetime "Date & Time" "" "$NOW" "Press A to set. The clock can also\nshow on the main menu."

	OUT=$(settings.elf --title "Settings" "$@")
	AGAIN=0
	for line in $OUT; do # KEY=VALUE tokens; a value never contains a space
		case "$line" in
			recents=On)    clear_flag "$NO_RECENTS" ;;
			recents=Off)   touch "$NO_RECENTS" ;;
			favorites=Off)   touch "$NO_FAVORITES"; clear_flag "$FOCUS" ;;
			favorites=On)    clear_flag "$NO_FAVORITES"; clear_flag "$FOCUS" ;;
			favorites=Focus) clear_flag "$NO_FAVORITES"; touch "$FOCUS"
				# Focus with nothing favorited shows the normal menu until the first favorite: say so once, here
				grep -q . "$SHARED/.minui/favorites.txt" 2>/dev/null || say.elf "No favorites yet.

Press Y in a game's menu to add one.
Focus starts with your first favorite." ;;
			tools=Shown)   clear_flag "$HIDE_TOOLS" ;;
			tools=Hidden)
				if confirm.elf "Hide Tools?

SELECT + START at the main menu
opens Tools anyway." "HIDE" "BACK"; then touch "$HIDE_TOOLS"; else AGAIN=1; fi ;;
			hints=On)      clear_flag "$NO_HINTS" ;;
			hints=Off)     touch "$NO_HINTS" ;;
			deepsleep=On)  rm -f "$DEEP_SLEEP_OFF" ;;
			deepsleep=Off) touch "$DEEP_SLEEP_OFF" ;;
			wifi=On)       [ -f "$WOFF" ] && wifi_on ;; # B leaves Settings: reopening it to show the new state needed a second B (Dan, 2026-11-19)
			wifi=Off)      [ -f "$WTXT" ] && wifi_off ;;
			OPEN=datetime) clock.elf; AGAIN=1 ;;
			OPEN=optimize) sh "$UV_PAK"; AGAIN=1 ;;
		esac
	done
	sync
	[ "$AGAIN" = "1" ] || break
done
