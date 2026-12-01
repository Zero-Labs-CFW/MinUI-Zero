#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
#include <string.h>
#include <fcntl.h>
#include <dirent.h>
#include <linux/input.h>
#include <sys/ioctl.h>
#include <pthread.h>
#include <signal.h>
#include <poll.h>
#include <errno.h>

#include <msettings.h>

#include <sys/types.h>
#include <sys/stat.h>
#include <sys/ioctl.h>

// #include "defines.h"

#define VOLUME_MIN 		0
#define VOLUME_MAX 		20
#define BRIGHTNESS_MIN 	-7 // night steps, = platform.h (msettings.c SetBrightness maps them)
#define BRIGHTNESS_MAX 	10

#define CODE_MENU0		314
#define CODE_MENU1		315
#define CODE_MENU2		316
#define CODE_PLUS		115
#define CODE_MINUS		114
#define CODE_MUTE		1
#define CODE_JACK		2

// keymon and api might need different codes

//	for ev.value
#define RELEASED	0
#define PRESSED		1
#define REPEAT		2

#define MUTE_STATE_PATH "/sys/class/gpio/gpio243/value"
#define MENU_PID_PATH "/tmp/minui-fkeys" // = FKEYS_PID_PATH (platform.h): minui's pid while the menu is up

#define INPUT_COUNT 4
static int inputs[INPUT_COUNT] = {};
static struct input_event ev;

static volatile int quit = 0;
static void on_term(int sig) { quit = 1; }

static int getInt(char* path) {
	int i = 0;
	FILE *file = fopen(path, "r");
	if (file!=NULL) {
		fscanf(file, "%i", &i);
		fclose(file);
	}
	return i;
}

// MENU+Vol and the Brick's F1/F2 both land here. Clamped rather than refused, so a stored value
// outside the range moves back into it; no write at a limit.
static void brightness_step(int dir) {
	int b = GetBrightness(); // signed: night steps go below 0
	int to = b + dir;
	if (to<BRIGHTNESS_MIN) to = BRIGHTNESS_MIN;
	if (to>BRIGHTNESS_MAX) to = BRIGHTNESS_MAX;
	if (to!=b) SetBrightness(to);
}

// F1/F2 only step brightness while the menu is in front. In a game they are a minarch Shortcut
// (bindable, yields to other bindings), and in Tools/ports they stay plain keys. Read on a press
// only, never polled. A crashed minui leaves the file behind: its pid is dead (no step), or reused
// by another program, which the comm check catches.
static int menu_is_up(void) {
	int pid = getInt(MENU_PID_PATH);
	if (pid<=0) return 0;
	if (kill(pid, 0)!=0 && errno!=EPERM) return 0;
	char path[32];
	char comm[16] = {0};
	sprintf(path, "/proc/%i/comm", pid);
	FILE* file = fopen(path, "r");
	if (!file) return 0;
	if (!fgets(comm, sizeof(comm), file)) comm[0] = '\0';
	fclose(file);
	return strncmp(comm, "minui.elf", 9)==0;
}

static pthread_t mute_pt;
static int mute_pt_running = 0;
static void* watchMute(void *arg) {
	int is_muted,was_muted;
	
	is_muted = was_muted = getInt(MUTE_STATE_PATH);
	SetMute(is_muted);
	
	while(!quit) {
		usleep(200000); // 5 times per second
		
		is_muted = getInt(MUTE_STATE_PATH);
		if (was_muted!=is_muted) {
			was_muted = is_muted;
			SetMute(is_muted);
		}
	}
	
	return NULL;
}

int main (int argc, char *argv[]) {
	struct sigaction sa = {0};
	sa.sa_handler = on_term;
	sigaction(SIGTERM, &sa, NULL);
	
	InitSettings();
	// The Brick's mute slider is a HARDWARE mute (verified on-device 2026-07-01: flipping it mutes
	// with no evdev event and no claimed-GPIO change; PH19/gpio243 never toggles). The 5Hz poll
	// thread only serves devices where PH19 is a live software-mute line — skip it on the Brick
	// (launcher exports DEVICE=brick) so idle keymon schedules zero wakeups.
	//
	// The Brick Pro skips it too (2026-08-30). Both readings of that hardware lead to the same
	// answer, which is why this is safe without a mute-flip receipt:
	//   * it advertises an evdev mute switch (/proc/bus/input/devices "TRIMUI Player1" B: SW=2,
	//     i.e. bit 1 = CODE_MUTE), and the poll() loop below already handles EV_SW/CODE_MUTE at
	//     zero extra wakeup cost, so a live switch is delivered without polling; or
	//   * it is a hardware mute like the Brick, in which case there is nothing to poll: gpio243
	//     read a stable 0 across repeated samples on the device.
	// Either way the 5Hz thread observes nothing and costs a permanent +5 wakeups/sec, the exact
	// class the D21/D22 sweep drove to zero. If mute ever stops responding on a Brick Pro, this
	// gate is the first thing to revert.
	char* device = getenv("DEVICE");
	int is_brickpro = device && strcmp(device, "brickpro")==0;
	int is_brick = device && strcmp(device, "brick")==0;
	// F1/F2 = brightness down/up. The Brick sends them as BTN_THUMBL/THUMBR (platform.h JOY_L3/R3);
	// on the Brick Pro those are real stick clicks and its F keys are KEY_F1/KEY_F2. 0 never arrives.
	int fkey_down = 0, fkey_up = 0;
	if (is_brickpro) { fkey_down = KEY_F1; fkey_up = KEY_F2; }
	else if (is_brick) { fkey_down = BTN_THUMBL; fkey_up = BTN_THUMBR; }
	if (is_brick || is_brickpro) {
		// The BRICK reads its boot state from the GPIO, which is the truth there (hardware mute).
		// The BRICK PRO must NOT: gpio243 reads a permanent 0 on it, so trusting it would boot
		// muted-as-unmuted whenever the switch is already engaged at power-on. Input events are
		// edge-delivered, so the poll() loop below only ever sees LATER changes; the current state
		// has to be queried once with EVIOCGSW. Deferred until after the devices are open, just
		// below. (Caught in review 2026-08-30.)
		if (!is_brickpro) SetMute(getInt(MUTE_STATE_PATH));
	}
	else {
		pthread_create(&mute_pt, NULL, &watchMute, NULL);
		mute_pt_running = 1;
	}
	
	char path[32];
	for (int i=0; i<INPUT_COUNT; i++) {
		sprintf(path, "/dev/input/event%i", i);
		inputs[i] = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	}

	// Brick Pro: seed mute from the CURRENT evdev switch state, once, at zero ongoing cost.
	// Input events are edge-delivered, so a switch already engaged before we opened the device is
	// never announced; EVIOCGSW is the only way to learn it.
	//
	// CAPABILITY FIRST, then state. EVIOCGSW SUCCEEDS on a device that supports no switches at
	// all: the kernel just hands back that device's all-zero current-state bitmap. So testing the
	// state ioctl's return value identifies "first node we could open", NOT "the node that owns
	// the mute switch", and on this hardware event0 is a plain keyboard that would answer first,
	// seed mute=0 and stop the scan. EVIOCGBIT(EV_SW, ...) is the ownership question.
	// (Both this file's author and an independent review walked into the same trap, 2026-08-30.)
	if (is_brickpro) {
		#define SW_LONGS ((SW_CNT + (8 * sizeof(long)) - 1) / (8 * sizeof(long)))
		#define SW_HAS(bits, code) \
			((bits[(code) / (8 * sizeof(long))] >> ((code) % (8 * sizeof(long)))) & 1)
		unsigned long swcaps[SW_LONGS], swbits[SW_LONGS];
		for (int i=0; i<INPUT_COUNT; i++) {
			if (inputs[i] < 0) continue;
			memset(swcaps, 0, sizeof(swcaps));
			if (ioctl(inputs[i], EVIOCGBIT(EV_SW, sizeof(swcaps)), swcaps) < 0) continue;
			if (!SW_HAS(swcaps, CODE_MUTE)) continue; // this node does not own the mute switch
			memset(swbits, 0, sizeof(swbits));
			if (ioctl(inputs[i], EVIOCGSW(sizeof(swbits)), swbits) < 0) continue;
			int muted = SW_HAS(swbits, CODE_MUTE);
			printf("mute: initial evdev state %i (event%i)\n", muted, i); fflush(stdout);
			SetMute(muted);
			break;
		}
	}
	
	uint32_t input;
	uint32_t val;
	uint32_t menu_pressed = 0;
	uint32_t mode_pressed = 0; // MENU alone (CODE_MENU2), = BTN_MENU in PWR_update; menu_pressed also has SELECT/START
	
	uint32_t up_pressed = 0;
	uint32_t up_just_pressed = 0;
	uint32_t up_repeat_at = 0;
	
	uint32_t down_pressed = 0;
	uint32_t down_just_pressed = 0;
	uint32_t down_repeat_at = 0;

	int fkey_dir = 0; // held F key: -1 down, 1 up, 0 none
	int fkey_held = 0; // physically down: bit 0 = down key, bit 1 = up key
	uint32_t fkey_repeat_at = 0;
	
	uint32_t now;   // `then` is gone: nothing reads a loop-cadence timestamp any more (see the note below)
	uint32_t ev_ms;
	struct timeval tod;

	struct pollfd fds[INPUT_COUNT];
	for (int i=0; i<INPUT_COUNT; i++) {
		fds[i].fd = inputs[i]; // a missing node stays -1, which poll() skips
		fds[i].events = POLLIN;
	}

	// trimui_inputd creates the gamepad node (event3, which carries MENU and the volume keys on the Smart Pro)
	// a moment after it starts, and launch.sh starts keymon right behind it. Once the menu started sooner, keymon
	// opened its inputs before that node existed and never had the keys: brightness bar shown, MENU + volume did
	// nothing (Smart Pro, v1.10.0 RC, 2026-11-17). So retry missing nodes for a few seconds after start, then go
	// back to blocking with no timeout.
	gettimeofday(&tod, NULL);
	uint32_t reopen_until = tod.tv_sec * 1000 + tod.tv_usec / 1000 + 5000;
	int reopening = 1;

	while (!quit) {
		// block until input arrives; wake early only to drive key-repeat
		// (was a 60hz usleep busy-wait — ~60 wakeups/sec forever, kept a core out of deep idle)
		int timeout = -1;
		if (up_pressed || down_pressed || fkey_dir) {
			gettimeofday(&tod, NULL);
			now = tod.tv_sec * 1000 + tod.tv_usec / 1000;
			uint32_t at = up_pressed ? up_repeat_at : down_pressed ? down_repeat_at : fkey_repeat_at;
			if (down_pressed && down_repeat_at<at) at = down_repeat_at;
			if (fkey_dir && fkey_repeat_at<at) at = fkey_repeat_at;
			timeout = (at>now) ? (int)(at-now) : 0;
			if (timeout>100) timeout = 100;
		}
		if (reopening && (timeout<0 || timeout>100)) timeout = 100;
		poll(fds, INPUT_COUNT, timeout);

		gettimeofday(&tod, NULL);
		now = tod.tv_sec * 1000 + tod.tv_usec / 1000;
		if (reopening) {
			int missing = 0;
			for (int i=0; i<INPUT_COUNT; i++) {
				if (inputs[i] >= 0) continue;
				sprintf(path, "/dev/input/event%i", i);
				inputs[i] = fds[i].fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
				if (inputs[i] < 0) missing = 1;
				else { printf("input: opened event%i late\n", i); fflush(stdout); }
			}
			if (!missing || (int32_t)(now - reopen_until) >= 0) reopening = 0;
		}
		// NO idle-based "we must have slept" reset here. It used to clear the held keys whenever
		// now-then>1000, which was safe only while this loop spun at 60fps (upstream/NextUI still do).
		// Since b8f15298 made poll() BLOCK, sitting idle for minutes is normal and says nothing about
		// sleeping -- so merely HOLDING the MENU/logo button for over a second cleared menu_pressed,
		// and the volume press that followed adjusted volume instead of brightness. That is the
		// "brightness bar shows but the volume keys do nothing" report (r/trimui, Brick Pro, v1.7.4;
		// reproduced on device 2026-09-07: hold logo >1s then press volume = no brightness change,
		// press immediately = works). A real sleep is detected below by STALE EVENTS instead, which
		// is the actual signal the reset always wanted.

		for (int i=0; i<INPUT_COUNT; i++) {
			input = inputs[i];
			while(read(input, &ev, sizeof(ev))==sizeof(ev)) {
				ev_ms = ev.time.tv_sec * 1000 + ev.time.tv_usec / 1000;
				if (now-ev_ms>1000) { // arrived before/during a sleep
					// Its matching release may never come, so forget held keys HERE -- where we have
					// evidence of the gap -- then drop the stale event. Fresh events later in this
					// same batch still register normally against the cleared state.
					menu_pressed = 0;
					mode_pressed = 0;
					up_pressed = up_just_pressed = 0;
					down_pressed = down_just_pressed = 0;
					up_repeat_at = 0;
					down_repeat_at = 0;
					fkey_dir = 0;
					fkey_held = 0;
					fkey_repeat_at = 0;
					continue;
				}
				val = ev.value;
				if (ev.type==EV_SW) {
					printf("switch: %i\n", ev.code);
					if (ev.code==CODE_JACK) {
					printf("jack: %i\n", val);
					SetJack(val);
				}
					else if (ev.code==CODE_MUTE) {
						printf("mute: %i\n", val);
						SetMute(val);
					}
				}
				if (( ev.type != EV_KEY ) || ( val > REPEAT )) continue;
				printf("code: %i (%i)\n", ev.code, val); fflush(stdout);
				if (fkey_down && (ev.code==fkey_down || ev.code==fkey_up) && val!=REPEAT) {
					int dir = ev.code==fkey_down ? -1 : 1;
					int bit = dir<0 ? 1 : 2;
					if (val==PRESSED) {
						fkey_held |= bit;
						// Only at the menu, and the hold repeats only if this press was taken.
						// MENU+F1/F2 stays free: MENU gates each step, never the hold, so pressing
						// or releasing MENU mid-hold matches the slider check in PWR_update
						if (menu_is_up()) {
							if (!mode_pressed) brightness_step(dir);
							fkey_dir = dir;
							fkey_repeat_at = now + 300;
						}
						else fkey_dir = 0;
					}
					else {
						fkey_held &= ~bit;
						// the other F key still down takes the hold back (the repeat tick re-checks the menu)
						if (fkey_dir==dir) fkey_dir = (fkey_held & (3^bit)) ? -dir : 0;
					}
				}
				switch (ev.code) {
					case CODE_MENU0:
					case CODE_MENU1:
					case CODE_MENU2:
						menu_pressed = val;
						if (ev.code==CODE_MENU2) mode_pressed = val;
					break;
					break;
					case CODE_PLUS:
						up_pressed = up_just_pressed = val;
						if (val) up_repeat_at = now + 300;
					break;
					case CODE_MINUS:
						down_pressed = down_just_pressed = val;
						if (val) down_repeat_at = now + 300;
					break;
					default:
					break;
				}
			}
		}
		
		if (up_just_pressed || (up_pressed && now>=up_repeat_at)) {
			if (menu_pressed) {
				printf("brightness up\n"); fflush(stdout);
				brightness_step(1);
			}
			else {
				printf("volume up\n"); fflush(stdout);
				val = GetVolume();
				if (val<VOLUME_MAX) SetVolume(++val);
			}
			
			if (up_just_pressed) up_just_pressed = 0;
			else up_repeat_at += 100;
		}
		
		if (down_just_pressed || (down_pressed && now>=down_repeat_at)) {
			if (menu_pressed) {
				printf("brightness down\n"); fflush(stdout);
				brightness_step(-1);
			}
			else {
				printf("volume down\n"); fflush(stdout);
				val = GetVolume();
				if (val>VOLUME_MIN) SetVolume(--val);
			}
			
			if (down_just_pressed) down_just_pressed = 0;
			else down_repeat_at += 100;
		}

		if (fkey_dir && now>=fkey_repeat_at) {
			if (!menu_is_up()) fkey_dir = 0; // the menu launched something mid-hold
			else if (!mode_pressed) brightness_step(fkey_dir);
			fkey_repeat_at = now + 100; // re-based, not +=: a hold across sleep must not burst on wake
		}
	}
	
	for (int i=0; i<INPUT_COUNT; i++) {
		close(inputs[i]);
	}
	
	if (mute_pt_running) {
		pthread_cancel(mute_pt);
		pthread_join(mute_pt, NULL);
	}
}
