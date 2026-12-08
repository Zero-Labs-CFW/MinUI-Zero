#!/bin/sh
# wifi-up.sh: the MMP wifi bring-up from wifi.txt, as one callable step. Runs at boot from
# MinUI.pak/launch.sh and from Tools > WiFi on TURN ON (Dan, 2026-09-16: no reboot to turn it on).
# The command sequence is not guessed: it is reconstructed from the old community pak's own set-x
# trace, which survived in .userdata/miyoomini/logs/Wifi.on-boot.txt (2026-08-31). Stock internal
# binaries do the work (/customer/app/*); only the 8188fu kernel module has no certain internal
# home, so the known candidates are tried and a probe is logged when all miss.
SD="${SDCARD_PATH:?}"
SYS="${SYSTEM_PATH:?}"
LOGS="${LOGS_PATH:?}"

[ -f "$SD/wifi.txt" ] || exit 0
# no AXP PMIC = the base Mini, which has no radio: a bring-up there loaded a driver for nothing and left Settings saying
# "connecting" forever (WiFi audit, 2026-11-30)
[ -x /customer/app/axp_test ] || exit 0
# a game is running with WiFi off (MinUI.pak/launch.sh): nothing brings it up until the game exits
[ -f /tmp/game-wifi-off ] && exit 0
_w=$(tr -d '\r' < "$SD/wifi.txt" | sed "1s/^$(printf '\357\273\277')//;/^#/d;/^[[:space:]]*\$/d" | head -1)
_ssid=${_w%%:*}; _psk=${_w#*:}
[ -n "$_ssid" ] && [ "$_ssid" != "$_w" ] || exit 0
mkdir -p "$LOGS"
# Bounded like tg5040's ssh-ip.txt (2026-10-11): every WiFi boot and every Settings turn-on appends here, on any
# user card with wifi.txt, and nothing trimmed it. Past 400 lines, keep the newest 200.
WL="$LOGS/wifi.txt.log"
if [ -f "$WL" ] && [ "$(wc -l < "$WL")" -gt 400 ]; then
	tail -n 200 "$WL" > "$WL.tmp" 2>/dev/null && mv -f "$WL.tmp" "$WL" || rm -f "$WL.tmp"
fi
{
echo "== wifi.txt bring-up $(date 2>/dev/null)"
# Our config lives in /tmp: writing the stock /appconfigs one rewrote internal flash on every WiFi boot and replaced the
# network stock or Onion had saved (WiFi audit, 2026-11-30). Device Sync relaunches from the running -c path.
# An empty password is an open network; 64 hex digits are a raw key, written unquoted.
CONF=/tmp/wpa_supplicant.conf
case "$_psk" in
	"") _key='key_mgmt=NONE' ;;
	????????????????????????????????????????????????????????????????)
		case "$_psk" in *[!0-9a-fA-F]*) _key="psk=\"$_psk\"" ;; *) _key="psk=$_psk" ;; esac ;;
	*) _key="psk=\"$_psk\"" ;;
esac
printf 'ctrl_interface=/var/run/wpa_supplicant\nupdate_config=1\nnetwork={\n\tssid="%s"\n\t%s\n}\n' "$_ssid" "$_key" > "$CONF"
# driver module: card ship first (if we ever bundle one), then stock candidates
if ! grep -q 8188fu /proc/modules 2>/dev/null; then
	for KO in "$SYS/lib/modules/8188fu.ko" /config/wifi/8188fu.ko /customer/wifi/8188fu.ko /lib/modules/8188fu.ko; do
		[ -f "$KO" ] && { insmod "$KO"; echo "insmod $KO rc=$?"; break; }
	done
fi
if ! grep -q 8188fu /proc/modules 2>/dev/null; then
	echo "PROBE: no 8188fu.ko found; candidates on this console:"
	find /config /customer /lib -name "*8188*" 2>/dev/null
fi
# Tools > WiFi blocks the radio on TURN OFF; undo that first (no-op at boot)
command -v rfkill >/dev/null 2>&1 && rfkill unblock wifi 2>/dev/null
# power + interface + supplicant, straight from the old pak's trace
ifconfig lo up 2>/dev/null
# wifion only while wlan0 is absent (tools/device-probe.sh: never on a live radio), then wait for the USB radio to
# enumerate: a flat 2 s could start the supplicant on no interface after Settings Off then On (WiFi audit, 2026-11-30)
if [ ! -e /sys/class/net/wlan0 ]; then
	/customer/app/axp_test wifion
	i=0; while [ ! -e /sys/class/net/wlan0 ] && [ $i -lt 15 ]; do sleep 1; i=$((i + 1)); done
	[ -e /sys/class/net/wlan0 ] || echo "wlan0 did not appear 15 s after wifion"
fi
[ -f /tmp/game-wifi-off ] && exit 0 # a game started during the wait above
ifconfig wlan0 up
# by pid: busybox killall skips applets, so a second udhcpc started beside the first (WiFi audit, 2026-11-30)
for p in $(pidof wpa_supplicant udhcpc 2>/dev/null); do kill "$p" 2>/dev/null; done
/customer/app/wpa_supplicant -B -D nl80211 -iwlan0 -c "$CONF"
# -s: this rootfs has no default udhcpc script, so without ours the lease is never applied (issue #9)
udhcpc -i wlan0 -t 8 -T 3 -b -s "$SYS/bin/udhcpc.script" 2>/dev/null &
command -v iw >/dev/null 2>&1 && iw dev wlan0 set power_save off 2>/dev/null
} >> "$LOGS/wifi.txt.log" 2>&1
