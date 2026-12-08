#!/bin/sh
# wifi-up.sh: the h700 wifi connect from wifi.txt, as one callable step. Runs at boot from
# MinUI.pak/launch.sh (which keeps the reconnect monitor and SSH) and from Tools > WiFi on TURN ON
# (Dan, 2026-09-16: no reboot to turn it on). Credentials are USER-SUPPLIED and never baked into an
# image: wifi.txt at the card root, one "SSID:password" line, # comments.
#   wifi-up.sh [start]   the connect (every existing caller, no argument)
#   wifi-up.sh stop      the bare layer's teardown, for bin/suspend on BaseOS (NextUI's wifi_init.sh start/stop
#                        shape): supplicant and client gone, wlan0 down. No rfkill: start brings it straight back.
# Supplicant and client gone, and waited for: a supplicant still in its exit cleanup races the next one's control
# socket (BaseOS systemctl stop_supplicant waits for the same reason). TERM, up to about 2 s, then KILL.
# By comm: this rootfs has no pidof. udhcpc too, which the suspend teardown used to leave running.
_netkill() {
	# the last start's DHCP waiter first: until the link is up it is a subshell of this script, not a udhcpc, and
	# would start a client on a radio that was just stopped
	_w=$(cat /tmp/zero-dhcpwait.pid 2>/dev/null)
	case "$(cat "/proc/${_w:-x}/cmdline" 2>/dev/null | tr '\0' ' ')" in *wifi-up.sh*) kill "$_w" 2>/dev/null ;; esac
	_p=
	for _c in /proc/[0-9]*/comm; do
		{ read -r _n < "$_c"; } 2>/dev/null || continue
		case "$_n" in wpa_supplicant|udhcpc) _k=${_c#/proc/}; _p="$_p ${_k%/comm}" ;; esac
	done
	[ -n "$_p" ] || return 0
	kill $_p 2>/dev/null
	_i=0
	while [ "$_i" -lt 10 ]; do
		_a=; for _k in $_p; do kill -0 "$_k" 2>/dev/null && _a="$_a $_k"; done
		_p=$_a; [ -n "$_p" ] || return 0
		sleep 0.2 2>/dev/null || sleep 1
		_i=$((_i + 1))
	done
	kill -9 $_p 2>/dev/null
}
case "${1:-start}" in
	start) ;;
	stop)
		_netkill
		ip link set wlan0 down 2>/dev/null || ifconfig wlan0 down 2>/dev/null
		exit 0 ;;
	*) echo "usage: wifi-up.sh [start|stop]" >&2; exit 2 ;;
esac
SD="${SDCARD_PATH:?}"
LOG="${LOGS_PATH:?}/launch.txt"

[ -f "$SD/wifi.txt" ] || exit 0
# a game is running with WiFi off (MinUI.pak/launch.sh): nothing brings it up until the game exits, not the
# reconnect monitor and not a wake from sleep
[ -f /tmp/game-wifi-off ] && exit 0
# a board with no radio (the RG28XX) has nothing to bring up
[ "$(sh "$(dirname "$0")/board" radio 2>/dev/null)" = none ] && exit 0
_line=$(tr -d '\r' < "$SD/wifi.txt" | sed "1s/^$(printf '\357\273\277')//;/^#/d;/^[[:space:]]*\$/d" | head -1)
_ssid=${_line%%:*}; _psk=${_line#*:}
[ -n "$_ssid" ] && [ "$_ssid" != "$_line" ] || exit 0
# Tools > WiFi blocks the radio on TURN OFF; undo that first (no-op at boot)
command -v rfkill >/dev/null 2>&1 && rfkill unblock wifi 2>/dev/null
if [ -x /opt/muos/script/system/network.sh ] && [ -f /opt/muos/script/var/func.sh ]; then
	# muOS layer: delegate to its proven bring-up (driver load, scan, wpa_passphrase, dhcp,
	# validate, keepalive with the rtw_power_mgnt=0 idle-drop fix). Hand-rolling this is what
	# broke wifi repeatedly, so on that layer we do not.
	( . /opt/muos/script/var/func.sh
	  SET_VAR "config" "network/ssid"   "$_ssid"
	  SET_VAR "config" "network/pass"   "$_psk"
	  SET_VAR "config" "network/hidden" "0"
	  SET_VAR "config" "network/type"   "0"
	  SET_VAR "config" "settings/network/con_retry"  "3"
	  # The boot path's values (minui-frontend.sh): compat 1 makes device/network.sh wait for the SDIO card
	  # after the modprobe and wait_timer 10 gives wlan0 10 s instead of the image's 5. Settings WiFi On
	  # always loads the driver cold (the image no longer loads it at boot), so it needs them most.
	  SET_VAR "config" "settings/network/compat"     "1"
	  SET_VAR "config" "settings/network/wait_timer" "10"
	  SET_VAR "config" "settings/network/monitor"    "1" )
	# then Bluetooth off again: muOS's connect runs `rfkill unblock all` (WiFi audit, 2026-11-30)
	( /opt/muos/script/system/network.sh connect >> "$LOG" 2>&1
	  for _r in /sys/class/rfkill/rfkill*; do [ "$(cat "$_r/type" 2>/dev/null)" = bluetooth ] && echo 0 > "$_r/state" 2>/dev/null; done ) &
else
	# Bare OS layer: wpa_supplicant directly. rcS loads the module, on our image when wifi.txt exists and on
	# BaseOS in the background, where a slow radio is powered off 5 s and retried: wlan0 can be about 20 s late.
	# Wait up to 40 s, as launch.sh does before it turns the radio off; this returns at once when wlan0 is there.
	_i=0
	while [ ! -d /sys/class/net/wlan0 ] && [ "$_i" -lt 40 ]; do
		sleep 1; _i=$((_i + 1))
	done
	[ -f /tmp/game-wifi-off ] && exit 0 # a game started during the wait above
	ifconfig wlan0 up 2>/dev/null
	_conf=/tmp/wpa.conf
	{ echo "ctrl_interface=/var/run/wpa_supplicant"
	  echo "network={"
	  echo "	ssid=\"$_ssid\""
	  if [ -n "$_psk" ]; then echo "	psk=\"$_psk\""; else echo "	key_mgmt=NONE"; fi   # empty password: open network
	  echo "}"; } > "$_conf"
	chmod 600 "$_conf"
	# one supplicant and one client: Off cannot always stop them here, so On started a second of each (Fable review).
	_netkill
	wpa_supplicant -B -i wlan0 -c "$_conf" >> "$LOG" 2>&1
	# udhcpc, not dhcpcd: busybox provides it and it is already in the rootfs. No -q: it stays and renews the lease.
	# After the join, not alongside it: a discover sent before the link is up is lost, and the client then waits
	# out its 3 s retry timer (Plus, 2026-12-04: three lost discovers, WiFi back 12 s after a wake). Up to 10 s for
	# operstate "up" (it reads "dormant" until the handshake is done), then the client either way.
	( _i=0
	  while [ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" != up ] && [ "$_i" -lt 50 ]; do
		sleep 0.2 2>/dev/null || sleep 1
		_i=$((_i + 1))
	  done
	  exec udhcpc -i wlan0 -b >> "$LOG" 2>&1 ) &
	echo $! > /tmp/zero-dhcpwait.pid
fi
