// h700 — Anbernic RG35XX Plus / RG35XX-H (Allwinner sun50iw9)
//
// Input is RAW EVDEV on every OS this runs on (muOS, Zero's image, BaseOS): platform.c reads the nodes itself
// (evdev_scan, ev_translate) and never takes a key from SDL. The CODE_* values below are those evdev codes, the
// same table as NextUI's h700 platform.h and as MEASURED on the Plus under BaseOS 1.5.4 (ANBERNIC-keys: A304 B305
// X307 Y306 L1 308 R1 309 L2 314 R2 315 Select310 Start311 Menu312; axp2202-pek: POWER 116; vol 115/114). The
// d-pad is a hat (ABS 16/17), so CODE_UP..RIGHT only name the KEY_ arrows. Nothing compares raw codes against
// these here; shared code only tests them against CODE_NA (minput pills, HAS_POWER_BUTTON/HAS_MENU_BUTTON).

#ifndef PLATFORM_H
#define PLATFORM_H

// Night steps: brightness -1..-4 sit below the backlight floor and dim the picture with the display layer's
// alpha instead (libmsettings SetBrightness, platform.c disp_commit).
#define BRIGHTNESS_MIN -4

///////////////////////////////

#include "sdl.h"

///////////////////////////////

#define BUTTON_UP		BUTTON_NA
#define BUTTON_DOWN		BUTTON_NA
#define BUTTON_LEFT		BUTTON_NA
#define BUTTON_RIGHT	BUTTON_NA

#define BUTTON_SELECT	BUTTON_NA
#define BUTTON_START	BUTTON_NA

#define BUTTON_A		BUTTON_NA
#define BUTTON_B		BUTTON_NA
#define BUTTON_X		BUTTON_NA
#define BUTTON_Y		BUTTON_NA

#define BUTTON_L1		BUTTON_NA
#define BUTTON_R1		BUTTON_NA
#define BUTTON_L2		BUTTON_NA
#define BUTTON_R2		BUTTON_NA
#define BUTTON_L3		BUTTON_NA
#define BUTTON_R3		BUTTON_NA

#define BUTTON_MENU		BUTTON_NA
#define BUTTON_MENU_ALT	BUTTON_NA
#define	BUTTON_POWER	BUTTON_NA
#define	BUTTON_PLUS		BUTTON_NA
#define	BUTTON_MINUS	BUTTON_NA

///////////////////////////////
// evdev key codes (see header note).

#define CODE_UP			103	// KEY_UP (the pad sends a hat instead)
#define CODE_DOWN		108	// KEY_DOWN
#define CODE_LEFT		105	// KEY_LEFT
#define CODE_RIGHT		106	// KEY_RIGHT

#define CODE_SELECT		310
#define CODE_START		311

#define CODE_A			304
#define CODE_B			305
#define CODE_X			307
#define CODE_Y			306

#define CODE_L1			308
#define CODE_R1			309
#define CODE_L2			314
#define CODE_R2			315
// L3/R3 ARE mapped on the stick boards (not yet device-tested) by ev_translate (313/316). What reads these is
// minput's presence check, so they are the evdev code when a device node advertises it (h700_has_l3/r3, set
// by PLAT_initInput from EVIOCGBIT: only the H, Pro and RG40XX trees declare keyL3/keyR3), else NA and minput
// hides the pills. Same shape as NextUI h700-rc11 platform.h:74-75. Runtime values: never use them as case labels.
extern int h700_has_l3, h700_has_r3;
#define CODE_L3			(h700_has_l3 ? 313 : CODE_NA)
#define CODE_R3			(h700_has_r3 ? 316 : CODE_NA)

// No CODE_MENU_ALT: 354 is a fixed ~180 ms pulse at MENU's release, not a second button (ev_translate drops it),
// and the shared fallback input path would map CODE_MENU_ALT to a second MENU press.
#define CODE_MENU		312
#define CODE_POWER		116

#define CODE_PLUS		115	// KEY_VOLUMEUP
#define CODE_MINUS		114	// KEY_VOLUMEDOWN

///////////////////////////////
// SDL joystick is not an input source here (PLAT_initInput).

#define JOY_UP			JOY_NA
#define JOY_DOWN		JOY_NA
#define JOY_LEFT		JOY_NA
#define JOY_RIGHT		JOY_NA

#define JOY_SELECT		JOY_NA
#define JOY_START		JOY_NA

#define JOY_A			JOY_NA
#define JOY_B			JOY_NA
#define JOY_X			JOY_NA
#define JOY_Y			JOY_NA

#define JOY_L1			JOY_NA
#define JOY_R1			JOY_NA
#define JOY_L2			JOY_NA
#define JOY_R2			JOY_NA
#define JOY_L3			JOY_NA
#define JOY_R3			JOY_NA

#define JOY_MENU		JOY_NA
#define JOY_POWER		JOY_NA
#define JOY_PLUS		JOY_NA
#define JOY_MINUS		JOY_NA

///////////////////////////////

#define AXIS_L2			AXIS_NA
#define AXIS_R2			AXIS_NA
#define AXIS_LX			0
#define AXIS_LY			1
#define AXIS_RX			2
#define AXIS_RY			3

///////////////////////////////

#define BTN_RESUME			BTN_X
#define BTN_SLEEP 			BTN_POWER
#define BTN_WAKE 			BTN_POWER
#define BTN_MOD_VOLUME 		BTN_NONE
#define BTN_MOD_BRIGHTNESS 	BTN_MENU
#define BTN_MOD_PLUS 		BTN_PLUS
#define BTN_MOD_MINUS 		BTN_MINUS

///////////////////////////////
// Panel: 640x480 MEASURED at 59.9777 Hz (see workspace/h700/README-BRINGUP.md). The render
// surface is RGB565 like every other platform; the fb is ARGB8888 and platform.c converts on flip.

// NO hardware scaler in the present path (deliberate, 2026-08-28). The DE window is programmed
// ONCE at init to the full surface and never reprogrammed, so the render surface maps 1:1 to the
// panel and render-space geometry IS what the panel shows, exactly like every other software
// platform. This is why there is no PLAT_PRESENT_SCALER define here any more: shared code must
// use its ordinary upstream math, unmodified. Letting the DE aspect-fit per frame type cost this
// port a week of menu-open jitter and silently defeated minarch_screen_scaling on top of it.

// Platform folder name the wider pak scene publishes under for this hardware. MinUI/NextUI pak
// authors have shipped "rg35xxplus" paks for years; our internal name is h700 (upstream-merge
// cleanliness — internal identifiers are never renamed for branding). Honouring both means those
// paks install drop-in. See getEmuPath (utils.c) and hasEmu/Tools scan (minui.c).
#define PLATFORM_ALIAS "rg35xxplus"

// @2x UI assets, matching the miyoomini — the SAME 640x480 panel geometry. At 1 the whole
// launcher rendered half-size ("the resolution is off, everything is tiny", Dan 2026-08-05).
// SCREEN SIZE IS PER BOARD, read at process start (h700_geometry_init, platform.c), as upstream MinUI's
// rg35xxplus platform did for the same family: 640x480 (Plus, H, Pro, SP, 40XX, 2024), 720x480 (RG34XX,
// RG34XX SP, RG SP), 720x720 (RG CubeXX). The RG28XX panel is physically portrait; it runs as 640x480 and
// the present rotates the frame (h700_rotate). Nothing uses these in #if or array sizes, so runtime is safe.
extern int h700_fixed_w, h700_fixed_h, h700_row_count, h700_padding;
#define FIXED_SCALE		2
// UI SCALE IS PER BOARD too (boards.txt flags). The 3.5" 480-tall panels draw the Brick layout: its 1024x768
// at 3x is a 341x256 canvas, and 480 / 256 = 15/8 gives these panels that same canvas (7 rows, padding 5).
// Upstream's 2x gave them 6 rows with nothing to spare (Dan chose the Brick layout on the H, 2026-11-02, over
// 2x and the Brick Pro's 25/16). The 4" RG40XX panels draw the Brick Pro layout (25/16, 8 rows) so text lands
// near the H's physical size; the 2.8" RG28XX and the Cube keep upstream's 2x. Sheets: res/assets@<name>x.png.
extern int h700_scale_num, h700_scale_den; extern const char* h700_scale_name;
#define SCALE_NUM		h700_scale_num
#define SCALE_DEN		h700_scale_den
#define SCALE_NAME		h700_scale_name
#define FIXED_WIDTH		h700_fixed_w
#define FIXED_HEIGHT	h700_fixed_h
#define FIXED_BPP		2
#define FIXED_DEPTH		(FIXED_BPP * 8)
#define FIXED_PITCH		(FIXED_WIDTH * FIXED_BPP)
// One DE render page (platform.c disp_init): minarch keeps every scaled game buffer inside it.
#define PLAT_RENDER_MAX_BYTES	(1024 * 768 * FIXED_BPP)
#define FIXED_SIZE		(FIXED_PITCH * FIXED_HEIGHT)
// HDMI as upstream rg35xxplus declares it. There is no HDMI output here (GetHDMI is 0); without these defines.h
// sets HDMI_WIDTH to FIXED_WIDTH, and minarch turns Cropped into Native whenever DEVICE_WIDTH == HDMI_WIDTH,
// so the CubeXX's Cropped option (PLAT_supportsOverscan) would be Native in disguise.
#define HAS_HDMI		1
#define HDMI_WIDTH		1280
#define HDMI_HEIGHT		720
#define HDMI_PITCH		(HDMI_WIDTH * FIXED_BPP)
#define HDMI_SIZE		(HDMI_PITCH * HDMI_HEIGHT)

#define H700_PANEL_HZ	59.9777	// measured 2026-08-04, 3x600-pan probe runs

///////////////////////////////

// Rows: 7 at the Brick layout, 8 at the Brick Pro layout and on the Cube, 6 on the RG28XX (one more each with
// Menu Hints Off).
// History: at 2x these panels gave exactly 480/(30*2) = 8.00 slots, all spent on 6 rows plus chrome, and
// shrinking PILL_SIZE alone for a 7th row was tried and rejected on-device (2026-08-13: 26 clipped, 24 looked
// worse). The fractional scale shrinks pills, text and icons together instead, which is what the Brick does.
// Debug HUD strip scale. The shared default is 3, which on this 640x480 panel gives a 213px strip,
// about 34 characters, and renders the text large enough that longer lines run to the screen edge.
// 2 gives a 320px strip (about 53 characters, close to the Brick 1024/3 = 341px) and draws the text
// smaller, which is what it should look like here (Dan, on-device 2026-08-14).
#define DBG_OVERLAY_SCALE 2

#define MAIN_ROW_COUNT h700_row_count // per board (boards.txt rows)
extern int h700_row_pitch;
#define ROW_PITCH h700_row_pitch // 30 (PILL_SIZE), or 32 at the Brick Pro layout, as on the Brick Pro (tg5040 platform.h)
#define PADDING h700_padding            // per board (boards.txt pad)

///////////////////////////////

// /mnt/SDCARD, the scene's canonical card path. BaseOS links it to its /mnt/sdcard mount; on our own
// image (card at /mnt/mmc) tools/h700-strip/minui-frontend.sh creates the same link before any binary runs.
#define SDCARD_PATH "/mnt/SDCARD"
#define MUTE_VOLUME_RAW 0

///////////////////////////////

#endif
