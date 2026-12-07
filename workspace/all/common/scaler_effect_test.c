#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "scaler.h"

static unsigned cases;
static const uint16_t guard = 0xf81f;

static uint16_t dim(uint16_t p, unsigned keep) {
	return (((((p >> 11) & 31) * keep) >> 8) << 11) |
	       (((((p >> 5) & 63) * keep) >> 8) << 5) |
	       (((p & 31) * keep) >> 8);
}

static void line1_bounds(void) {
	for (unsigned strength = 0; strength < 3; strength++) {
		for (unsigned h = 1; h <= 7; h++) {
			for (unsigned pad = 0; pad <= 3; pad++) {
				unsigned w = 5, stride = w + pad;
				uint16_t* src = malloc(stride * h * 2);
				uint16_t* dst = malloc(stride * h * 2);
				assert(src && dst);
				for (unsigned i = 0; i < stride * h; i++) {
					src[i] = (uint16_t)(0xffff - i * 101);
					dst[i] = guard;
				}
				scaler_effect(1, 0, strength)(src, dst, w, h, stride * 2, w, h, stride * 2);
				for (unsigned y = 0; y < h; y++) {
					for (unsigned x = 0; x < stride; x++) {
						uint16_t expected = x >= w ? guard : src[y * stride + x];
						if (x < w && (y & 1)) expected = dim(expected, 256 - (64 >> strength));
						assert(dst[y * stride + x] == expected);
					}
				}
				memset(dst, 0, stride * h * 2);
				scaler_effect(1, 0, strength)(src, dst, w, h, stride * 2, 2, 1, stride * 2);
				assert(dst[0] == src[0] && dst[1] == src[1]);
				for (unsigned i = 2; i < stride * h; i++) assert(dst[i] == 0);
				free(src); free(dst); cases++;
			}
		}
	}
}

static void supported_scales(void) {
	assert(!scaler_effect(1, 1, 0));
	assert(!scaler_effect(7, 0, 0));
	assert(!scaler_effect(-2, 0, 0));
	assert(!scaler_effect(2, 0, 3));
	assert(scaler_effect(0, 0, 0) == scale1x_line);
	assert(scaler_effect(3, 1, 0) == scale3x_grid);
	assert(scaler_effect(4, 0, 0) == scale4x_line);
	for (unsigned scale = 2; scale <= 6; scale++) {
		for (unsigned grid = 0; grid < 2; grid++) {
			uint64_t last_sum = 0;
			for (unsigned strength = 0; strength < 3; strength++) {
				unsigned w = 5 * scale, h = 3 * scale, stride = w + 2;
				uint16_t src[5 * 3];
				uint16_t* dst = malloc(stride * h * 2);
				assert(dst);
				for (unsigned i = 0; i < 15; i++) src[i] = 0xffff;
				for (unsigned i = 0; i < stride * h; i++) dst[i] = guard;
				scaler_t fn = scaler_effect(scale, grid, strength);
				assert(fn);
				fn(src, dst, 5, 3, 10, w, h, stride * 2);
				uint64_t sum = 0;
				unsigned dark = 0;
				for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < stride; x++) {
					uint16_t p = dst[y * stride + x];
					if (x >= w) assert(p == guard);
					else { assert(p != guard); sum += p; dark += p != 0xffff; }
				}
				assert(dark && dark < w * h);
				assert(sum > last_sum); last_sum = sum;
				free(dst); cases++;
			}
		}
	}
}

static void fractional_pattern(unsigned sw, unsigned sh, unsigned w, unsigned h) {
	unsigned sp = sw + 3, dp = w + 5;
	uint16_t* src = malloc(sp * sh * 2);
	uint16_t* dst = malloc(dp * h * 2);
	assert(src && dst);
	for (unsigned i = 0; i < sp * sh; i++) src[i] = 0xffff;
	unsigned px = (w + sw - 1) / sw, py = (h + sh - 1) / sh;
	unsigned period = px < py ? px : py;
	if (period < 2) period = 2;
	for (unsigned grid = 0; grid < 2; grid++) for (unsigned strength = 0; strength < 3; strength++) {
		for (unsigned i = 0; i < dp * h; i++) dst[i] = guard;
		scaler_effect(-1, grid, strength)(src, dst, sw, sh, sp * 2, w, h, dp * 2);
		for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < dp; x++) {
			uint16_t expected = guard;
			if (x < w) {
				int line = y % period == period - 1, column = grid && x % period == 0;
				unsigned amount = line && column ? 154 : (line || column ? 102 : 0);
				expected = dim(0xffff, 256 - (amount >> strength));
			}
			if (dst[y * dp + x] != expected) fprintf(stderr,
				"%ux%u -> %ux%u grid=%u strength=%u at %u,%u: %04x != %04x\n",
				sw, sh, w, h, grid, strength, x, y, dst[y * dp + x], expected);
			assert(dst[y * dp + x] == expected);
		}
		cases++;
	}
	free(src); free(dst);
}

// The per-pixel implementation scaler.c shipped through v1.10.1, kept as the oracle: the row-cached one in
// scaler.c must match it bit for bit.
// A virtual integer prescale followed by linear sampling keeps fractional game pixels
// crisp without an oversized intermediate image. The effect is applied AFTER sampling,
// in destination pixels, so hardware must present this surface without further scaling.
typedef struct {
	uint32_t first;
	unsigned mix;
} ref_EffectSample;

static ref_EffectSample ref_effect_sample(uint32_t pos, uint32_t src, uint32_t dst, uint32_t prescale) {
	int64_t v = (int64_t)(((uint64_t)pos * 2 + 1) * src * prescale * 256 / (2 * (uint64_t)dst)) - 128;
	if (v < 0) v = 0;
	uint64_t last = ((uint64_t)src * prescale - 1) * 256;
	if ((uint64_t)v > last) v = (int64_t)last;
	uint32_t pixel = (uint64_t)v >> 8;
	ref_EffectSample s = { pixel / prescale, 0 };
	if (pixel % prescale == prescale - 1 && s.first + 1 < src) s.mix = v & 255;
	return s;
}

static uint16_t ref_effect_mix(uint16_t a, uint16_t b, unsigned mix) {
	unsigned inv = 256 - mix;
	// Separate red and blue by 16 bits: RGB565's six-bit gap cannot hold an
	// eight-bit blend fraction without red leaking into the blue channel.
	unsigned rb = (((((a & 0xf800) << 5) | (a & 31)) * inv +
	                (((b & 0xf800) << 5) | (b & 31)) * mix) >> 8);
	return ((rb >> 5) & 0xf800) | (rb & 31) |
	       ((((a & 0x07e0) * inv + (b & 0x07e0) * mix) >> 8) & 0x07e0);
}

static uint16_t ref_effect_dim(uint16_t pixel, unsigned keep) {
	unsigned rb = (((((pixel & 0xf800) << 5) | (pixel & 31)) * keep) >> 8);
	return ((rb >> 5) & 0xf800) | (rb & 31) |
	       ((((pixel & 0x07e0) * keep) >> 8) & 0x07e0);
}

static void ref_scale_effect_output(void* src, void* dst, uint32_t sw, uint32_t sh,
		uint32_t sp, uint32_t dw, uint32_t dh, uint32_t dp,
		unsigned integer_scale, int grid, unsigned strength) {
	// Bound the stack map and all coordinate products even for malformed core geometry.
	if (!src || !dst || !sw || !sh || !dw || !dh ||
	    sw > 4096 || sh > 4096 || dw > 4096 || dh > 4096) return;
	if (!sp) sp = sw * 2;
	if (!dp) dp = dw * 2;
	if ((sp | dp) & 1 || sp / 2 < sw || dp / 2 < dw) return;
	if ((size_t)(sh - 1) > (SIZE_MAX - sw * 2) / sp ||
	    (size_t)(dh - 1) > (SIZE_MAX - dw * 2) / dp) return;
	if (integer_scale) {
		uint32_t w = sw * integer_scale, h = sh * integer_scale;
		dw = dw < w ? dw : w;
		dh = dh < h ? dh : h;
	}
	uint32_t px = integer_scale ? integer_scale : (dw + sw - 1) / sw;
	uint32_t py = integer_scale ? integer_scale : (dh + sh - 1) / sh;
	uint32_t prescale = px > py ? px : py;
	uint32_t period = px < py ? px : py;
	if (period < 2) period = 2;
	ref_EffectSample xmap[dw];
	for (uint32_t x = 0; x < dw; x++) {
		if (integer_scale) xmap[x] = (ref_EffectSample){x / integer_scale, 0};
		else xmap[x] = ref_effect_sample(x, sw, dw, prescale);
	}
	unsigned edge = 256 - (102 >> strength);
	unsigned corner = 256 - (154 >> strength);
	for (uint32_t y = 0; y < dh; y++) {
		ref_EffectSample sy = integer_scale ? (ref_EffectSample){y / integer_scale, 0} :
		                                      ref_effect_sample(y, sh, dh, prescale);
		const uint16_t* a = (const void*)((const uint8_t*)src + (size_t)sy.first * sp);
		const uint16_t* b = sy.mix ? (const void*)((const uint8_t*)a + sp) : a;
		uint16_t* d = (void*)((uint8_t*)dst + (size_t)y * dp);
		int line = (y % period == period - 1);
		uint32_t column = 0;
		for (uint32_t x = 0; x < dw; x++) {
			ref_EffectSample sx = xmap[x];
			uint16_t p = a[sx.first];
			if (sx.mix) p = ref_effect_mix(p, a[sx.first + 1], sx.mix);
			if (sy.mix) {
				uint16_t q = b[sx.first];
				if (sx.mix) q = ref_effect_mix(q, b[sx.first + 1], sx.mix);
				p = ref_effect_mix(p, q, sy.mix);
			}
			int vertical = grid && column == 0;
			if (line || vertical) p = ref_effect_dim(p, line && vertical ? corner : edge);
			d[x] = p;
			if (++column == period) column = 0;
		}
	}
}


static void matches_reference(unsigned sw, unsigned sh, unsigned w, unsigned h, int scale) {
	unsigned sp = sw + 3, dp = w + 5;
	uint16_t* src = malloc(sp * sh * 2);
	uint16_t* got = malloc(dp * h * 2);
	uint16_t* want = malloc(dp * h * 2);
	assert(src && got && want);
	uint32_t seed = sw * 2654435761u + h;
	for (unsigned i = 0; i < sp * sh; i++) { seed = seed * 1664525u + 1013904223u; src[i] = seed >> 13; }
	for (unsigned grid = 0; grid < 2; grid++) for (unsigned strength = 0; strength < 3; strength++) {
		scaler_t fn = scaler_effect(scale, grid, strength);
		if (!fn) continue;
		// 1x to 4x line and 2x/3x grid are older hand-written scalers with their own dimming, not this function.
		if (scale > 0 && scale < (grid ? 4 : 5)) continue;
		for (unsigned i = 0; i < dp * h; i++) got[i] = want[i] = guard;
		fn(src, got, sw, sh, sp * 2, w, h, dp * 2);
		ref_scale_effect_output(src, want, sw, sh, sp * 2, w, h, dp * 2, scale < 0 ? 0 : scale, grid, strength);
		for (unsigned i = 0; i < dp * h; i++) if (got[i] != want[i]) {
			fprintf(stderr, "%ux%u -> %ux%u scale=%d grid=%u strength=%u at %u,%u: %04x != %04x\n",
				sw, sh, w, h, scale, grid, strength, i % dp, i / dp, got[i], want[i]);
			assert(0);
		}
		cases++;
	}
	free(src); free(got); free(want);
}

// The plain fit scaler is the line scaler minus the lines: equal on every other row, and each line row is the
// plain row dimmed.
static void plain_fit(unsigned sw, unsigned sh, unsigned w, unsigned h) {
	unsigned sp = sw + 2, dp = w + 3;
	uint16_t* src = malloc(sp * sh * 2);
	uint16_t* got = malloc(dp * h * 2);
	uint16_t* lined = malloc(dp * h * 2);
	assert(src && got && lined);
	for (unsigned i = 0; i < sp * sh; i++) src[i] = (uint16_t)(i * 2654435761u >> 13);
	for (unsigned i = 0; i < dp * h; i++) got[i] = lined[i] = guard;
	scaler_fit()(src, got, sw, sh, sp * 2, w, h, dp * 2);
	scaler_effect(-1, 0, 0)(src, lined, sw, sh, sp * 2, w, h, dp * 2);
	unsigned px = (w + sw - 1) / sw, py = (h + sh - 1) / sh;
	unsigned period = px < py ? px : py;
	if (period < 2) period = 2;
	for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < dp; x++) {
		uint16_t p = got[y * dp + x];
		uint16_t want = x >= w ? guard : (y % period == period - 1 ? dim(p, 256 - 102) : p);
		if (lined[y * dp + x] != want || (x >= w && p != guard)) {
			fprintf(stderr, "plain %ux%u -> %ux%u at %u,%u: %04x vs line %04x\n", sw, sh, w, h, x, y, p, lined[y * dp + x]);
			abort();
		}
	}
	// an exact integer fit is plain pixel repetition
	if (w % sw == 0 && h % sh == 0 && w / sw == h / sh) {
		unsigned k = w / sw;
		for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < w; x++) assert(got[y * dp + x] == src[(y / k) * sp + x / k]);
	}
	free(src); free(got); free(lined);
	cases++;
}

static void colored_edges(void) {
	uint16_t src[2] = {0xf800, 0x001f};
	uint16_t dst[13 * 3];
	scaler_effect(-1, 0, 0)(src, dst, 2, 1, 4, 13, 3, 26);
	assert(dst[0] == 0xf800 && dst[12] == 0x001f);
	for (unsigned i = 0; i < 13 * 3; i++) assert(!(dst[i] & 0x07e0));
	assert(dst[6] != src[0] && dst[6] != src[1]); // interpolation survives; not raw nearest
	uint16_t exact[1] = {0xffff};
	scaler_effect(-1, 1, 0)(exact, exact, 0, 1, 2, 1, 1, 2); // zero width rejects before access
	assert(exact[0] == 0xffff);
	cases++;
}

static void invalid_inputs(void) {
	uint16_t src[4] = {1, 2, 3, 4}, dst[4] = {9, 9, 9, 9};
	scaler_t fn = scaler_effect(-1, 1, 0);
	fn(src, dst, 2, 2, 2, 2, 2, 4); // short input pitch
	fn(src, dst, 2, 2, 4, 2, 2, 2); // short output pitch
	fn(src, dst, 2, 2, 5, 2, 2, 4); // unaligned pitch
	fn(src, dst, 2, 2, 4, 4097, 2, 4);
	fn(NULL, dst, 2, 2, 4, 2, 2, 4);
	fn(src, dst, 2, 0, 4, 2, 2, 4);
	for (unsigned i = 0; i < 4; i++) assert(dst[i] == 9);
	cases++;
}

int main(void) {
	line1_bounds(); supported_scales(); colored_edges(); invalid_inputs();
	matches_reference(160, 144, 533, 480, -1); // GB/GBC Aspect, 640x480
	matches_reference(160, 144, 640, 480, -1); // Fullscreen, unequal axes
	matches_reference(240, 160, 640, 426, -1); // GBA Aspect
	matches_reference(256, 224, 640, 480, -1); // SNES/NES 4:3
	matches_reference(256, 240, 627, 480, -1);
	matches_reference(320, 224, 640, 448, -1); // MD, exact 2x through the fit path
	matches_reference(320, 240, 640, 480, -1);
	matches_reference(512, 448, 640, 480, -1); // downscale-ish: under 2x on both axes
	matches_reference(640, 480, 640, 480, -1); // 1:1
	matches_reference(720, 576, 640, 480, -1); // minify
	matches_reference(1, 1, 640, 480, -1);
	matches_reference(3, 2, 7, 5, -1);
	matches_reference(256, 224, 720, 720, -1); // CubeXX
	plain_fit(256, 240, 627, 480); // NES Aspect on a present path with no scaler (h700 fbdev)
	plain_fit(256, 224, 640, 480);
	plain_fit(240, 160, 640, 426);
	plain_fit(320, 224, 640, 448); // exact 2x
	plain_fit(160, 144, 480, 432); // exact 3x
	plain_fit(512, 448, 640, 480);
	plain_fit(720, 576, 640, 480);
	plain_fit(3, 2, 7, 5);
	for (int scale = 2; scale <= 6; scale++) {
		matches_reference(160, 144, 160 * scale, 144 * scale, scale);
		matches_reference(160, 144, 160 * scale - 3, 144 * scale - 2, scale); // clipped surface
		matches_reference(160, 144, 160 * scale + 9, 144 * scale + 7, scale); // oversized surface
	}
	fractional_pattern(160, 144, 533, 480); // GB/GBC Aspect
	fractional_pattern(160, 144, 640, 480); // Fullscreen, unequal axes
	fractional_pattern(240, 160, 640, 426); // GBA Aspect
	fractional_pattern(256, 224, 640, 480); // SNES non-square pixels
	fractional_pattern(320, 239, 640, 478); // odd source height
	fractional_pattern(512, 480, 640, 480); // PS1 high resolution
	fractional_pattern(1, 1, 3, 5);
	fractional_pattern(11, 9, 5, 4); // reduction
	printf("scaler effects: %u cases passed\n", cases);
	return 0;
}
