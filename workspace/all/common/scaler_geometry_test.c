#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "scaler.h"
#include "geometry-types.inc"

typedef struct { int w, h, pitch; void* pixels; } SDL_Surface;
static GFX_Renderer renderer;
static struct { double aspect_ratio; } core;
static int DEVICE_WIDTH = 640, DEVICE_HEIGHT = 480, DEVICE_PITCH = 1280;
static int screen_scaling, screen_effect, next_effect, fit, downsample;
static SDL_Surface surface, *screen = &surface;
#define HDMI_WIDTH 1280
#define FIXED_BPP 2
#define LOG_info(...) ((void)0)
#define scale1x1_n16 scale1x1_c16
#define scale2x2_n16 scale2x2_c16
#define scale3x3_n16 scale3x3_c16
#define scale4x4_n16 scale4x4_c16
#define scale5x5_n16 scale5x5_c16
#define scale6x6_n16 scale6x6_c16
static void buffer_realloc(int w, int h, int p) { (void)w; (void)h; (void)p; }
static SDL_Surface* GFX_resize(int w, int h, int p) {
	assert(w > 0 && h > 0 && p >= w * 2);
	free(surface.pixels);
	surface = (SDL_Surface){w, h, p, calloc(h, p)};
	assert(surface.pixels);
	return &surface;
}
// miyoomini composites the Screen Effect with MI_GFX instead of drawing it in the CPU scaler, and
// PLAT_getScaler asks fx_wanted() whether that overlay is available. Model both answers: 0 keeps the
// software effect scalers (the fallback when MMA allocation fails), 1 is the shipping path.
static int fx_overlay_available = 0;
static int fx_wanted(void) { return fx_overlay_available && next_effect > EFFECT_NONE; }
// h700 only: 0 is the DE layer (scales any surface to the panel), 1 is the fbdev present (BaseOS), which cannot.
static int present_unscaled = 0;
int PLAT_presentIsUnscaled(void) { return present_unscaled; }
#include "platform-scaler.inc"
#define GFX_getScaler PLAT_getScaler
// These are extracted verbatim at test time, never copied implementations.
#include "select-scaler.inc"
#include "menu-scale.inc"

static void run(int w, int h, double aspect, int mode, int effect) {
	core.aspect_ratio = aspect;
	screen_scaling = mode;
	screen_effect = next_effect = effect;
	selectScaler(w, h, w * 2);
}

static void check_menu(int sw, int sh) {
	SDL_Surface src = {sw, sh, sw * 2, malloc(sw * sh * 2)};
	assert(src.pixels);
	for (int i = 0; i < sw * sh; i++) ((uint16_t*)src.pixels)[i] = 0xffff;
	for (int divisor = 1; divisor <= 2; divisor++) {
		int w = DEVICE_WIDTH / divisor, h = DEVICE_HEIGHT / divisor;
		SDL_Surface dst = {w, h, w * 2, calloc(w * h, 2)};
		assert(dst.pixels);
		Menu_scale(&src, &dst);
		for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
			int rx = renderer.dst_x / divisor, ry = renderer.dst_y / divisor;
			int rw = renderer.dst_w / divisor, rh = renderer.dst_h / divisor;
			uint16_t expected = x >= rx && x < rx + rw && y >= ry && y < ry + rh ? 0xffff : 0;
			assert(((uint16_t*)dst.pixels)[y * w + x] == expected);
		}
		free(dst.pixels);
	}
	free(src.pixels);
}

int main(void) {
	for (int effect = EFFECT_LINE; effect < EFFECT_COUNT; effect++) {
		run(160, 144, 10.0 / 9, SCALE_NATIVE, effect);
		assert(renderer.scale == 3 && screen->w == 640 && screen->h == 480);
		assert(renderer.dst_x == 80 && renderer.dst_y == 24);
		run(160, 144, 10.0 / 9, SCALE_ASPECT, effect);
#if defined(GOV_PLATFORM_MIYOOMINI)
		// MIYOOMINI: the effect is composited by MI_GFX AFTER the present scale, so an effect must
		// NOT change the geometry any more — it takes the same cheap oversized path as effects-off.
		// Forcing a panel-sized surface here is what made the CPU scale every pixel in software
		// (~45% vs ~25% CPU, choppy audio; measured 2026-09-08).
		assert(renderer.scale == 4 && screen->w == 768 && screen->h == 576);
		assert(renderer.blit != NULL);
		// and with the overlay available the scaler must be a PLAIN one, not an effect scaler,
		// or the pattern would be drawn twice — once in software, once in hardware.
		fx_overlay_available = 1;
		run(160, 144, 10.0 / 9, SCALE_ASPECT, effect);
		assert(renderer.blit == (void*)scale4x4_c16);
		fx_overlay_available = 0;
		run(160, 144, 10.0 / 9, SCALE_ASPECT, effect);
		assert(renderer.blit != (void*)scale4x4_c16); // fallback still draws the effect in software
#elif defined(GOV_PLATFORM_H700)
		assert(screen->w == 640 && screen->h == 480 && renderer.scale == -1);
		assert(renderer.dst_w == 533 && renderer.dst_h == 480);
		assert(renderer.dst_x == 53 && renderer.dst_y == 0);
		assert(renderer.blit != NULL);
		check_menu(160, 144);
		run(240, 160, 1.5, SCALE_ASPECT, effect);
		assert(renderer.dst_w == 640 && renderer.dst_h == 426 && renderer.dst_y == 27);
		check_menu(240, 160);
		run(256, 224, 4.0 / 3, SCALE_ASPECT, effect);
		assert(renderer.dst_w == 640 && renderer.dst_h == 480);
		check_menu(256, 224);
		run(160, 144, 10.0 / 9, SCALE_FULLSCREEN, effect);
		assert(renderer.dst_w == 640 && renderer.dst_h == 480 && renderer.scale == -1);
		check_menu(160, 144);
#else
		// tg5040 never opts into the new software path.
		assert(renderer.scale == 4 && screen->w == 768 && screen->h == 576);
#endif
		// Toggling off returns to the original oversized path; toggling back to Native
		// must restore its integer scaler rather than retain a stale fractional pointer.
		run(160, 144, 10.0 / 9, SCALE_ASPECT, EFFECT_NONE);
		assert(renderer.scale == 4 && screen->w == 768 && screen->h == 576);
		run(160, 144, 10.0 / 9, SCALE_NATIVE, effect);
		assert(renderer.scale == 3 && screen->w == 640 && screen->h == 480);
	}
#if defined(GOV_PLATFORM_H700)
	// The fbdev present copies pixel for pixel, so with NO effect every scaled mode must still land on a
	// panel-sized surface through the plain fit scaler. An oversized one loses its right and bottom edges.
	present_unscaled = 1;
	run(160, 144, 10.0 / 9, SCALE_ASPECT, EFFECT_NONE);
	assert(screen->w == 640 && screen->h == 480 && renderer.scale == -1);
	assert(renderer.dst_w == 533 && renderer.dst_h == 480 && renderer.dst_x == 53);
	assert(renderer.blit == (void*)scaler_fit());
	check_menu(160, 144);
	run(256, 240, 64.0 / 49, SCALE_ASPECT, EFFECT_NONE); // the NES case measured on the Plus
	assert(screen->w == 640 && screen->h == 480 && renderer.dst_w <= 640 && renderer.dst_h == 480);
	assert(renderer.blit == (void*)scaler_fit());
	check_menu(256, 240);
	run(240, 160, 1.5, SCALE_ASPECT, EFFECT_NONE);
	assert(screen->w == 640 && screen->h == 480 && renderer.dst_w == 640 && renderer.dst_h == 426);
	run(256, 224, 4.0 / 3, SCALE_FULLSCREEN, EFFECT_NONE);
	assert(screen->w == 640 && screen->h == 480 && renderer.dst_w == 640 && renderer.dst_h == 480);
	assert(renderer.blit == (void*)scaler_fit());
	run(160, 144, 10.0 / 9, SCALE_NATIVE, EFFECT_NONE); // Native stays an integer scaler
	assert(renderer.scale == 3 && screen->w == 640 && screen->h == 480);
	assert(renderer.blit != (void*)scaler_fit());
	present_unscaled = 0;
#endif
	free(surface.pixels);
	puts("scaler integration: Native/Aspect/Fullscreen, toggles, menu + thumbnail passed");
	return 0;
}
