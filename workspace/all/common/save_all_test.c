// Save for console tests. See run-save-all-tests.sh: the code under test is extracted from
// minarch.c, never copied.
//
// What this protects: Save for console can rewrite saved cfgs of other consoles the player made for other
// reasons. Only the global-owned lines may change; a Controls binding, an Emulator option or the
// version stamp that comes out different is a setting lost on a console the player never opened.
// A locked value (NULL) must not spread, and one key must never end up on two shortcuts.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <errno.h>

#define BTN_ID_NONE -1
#define LOG_info(...) ((void)0)

#include "save_all_extracted.h"

static int failures = 0;
static void ck(int cond, const char* what) {
	printf("  %-4s %s\n", cond ? "ok" : "FAIL", what);
	if (!cond) failures++;
}

// rewrite src, returned as a NUL-terminated string the caller frees (NULL on failure)
static char* rewrite_n(const char* src, size_t len, const CfgLine* lines, int count) {
	ConfigBuffer out = {};
	Config_rewriteLines(src, len, lines, count, &out);
	if (out.failed) {
		free(out.data);
		return NULL;
	}
	ConfigBuffer_append(&out, "%s", ""); // a terminator even for empty output
	return out.data;
}
static char* rewrite(const char* src, const CfgLine* lines, int count) {
	return rewrite_n(src, strlen(src), lines, count);
}
static int value_is(char* cfg, const char* key, const char* want) {
	char value[256];
	return Config_getValue(cfg, key, value, NULL) && !strcmp(value, want);
}
static int count_of(const char* hay, const char* needle) {
	int n = 0;
	for (const char* p = hay; (p = strstr(p, needle)); p += strlen(needle)) n++;
	return n;
}

int main(void) {
	printf("save for console:\n");

	// A console cfg as Config_write dumps it, trimmed.
	const char* console =
		"minarch_cfg_version = 1\n"
		"minarch_screen_scaling = Native\n"
		"minarch_screen_effect = None\n"
		"minarch_cpu_speed = Normal\n"
		"gambatte_gb_colorization = auto\n"
		"bind Up = UP\n"
		"bind A = A\n"
		"bind Save State = NONE\n"
		"bind Hold FF = R2\n";
	CfgLine push[] = {
		{ "minarch_screen_scaling", "Aspect" },
		{ "minarch_screen_effect", "Grid" },
		{ "minarch_max_ff_speed", "4x" },   // not in the file: added
		{ "bind Save State", "L2" },
		{ "bind Hold FF", "NONE" },
		{ "bind Brightness Up", "F2" },     // an older save without this row: added
	};
	int n = sizeof(push) / sizeof(push[0]);

	// ---- replace and add ----
	char* r = rewrite(console, push, n);
	ck(r != NULL, "rewrite succeeds");
	ck(value_is(r, "minarch_screen_scaling", "Aspect"), "existing global line replaced (scaling)");
	ck(value_is(r, "minarch_screen_effect", "Grid"), "existing global line replaced (effect)");
	ck(value_is(r, "minarch_max_ff_speed", "4x"), "missing global line added");
	ck(value_is(r, "bind Save State", "L2"), "existing shortcut line replaced");
	ck(value_is(r, "bind Hold FF", "NONE"), "shortcut cleared to NONE");
	ck(value_is(r, "bind Brightness Up", "F2"), "missing shortcut line added");
	ck(count_of(r, "minarch_screen_scaling = ") == 1, "replaced key appears once");
	const char* expect =
		"minarch_cfg_version = 1\n"
		"minarch_screen_scaling = Aspect\n"
		"minarch_screen_effect = Grid\n"
		"minarch_cpu_speed = Normal\n"
		"gambatte_gb_colorization = auto\n"
		"bind Up = UP\n"
		"bind A = A\n"
		"bind Save State = L2\n"
		"bind Hold FF = NONE\n"
		"minarch_max_ff_speed = 4x\n"
		"bind Brightness Up = F2\n";
	ck(r && !strcmp(r, expect), "whole output exact: other lines byte-identical and in place, additions at the end");
	ck(value_is(r, "minarch_cfg_version", "1"), "version stamp untouched");
	ck(value_is(r, "bind A", "A") && value_is(r, "bind Up", "UP"), "Controls untouched");
	ck(value_is(r, "gambatte_gb_colorization", "auto"), "Emulator option untouched");
	free(r);

	// ---- idempotent: pushing the same values again changes nothing ----
	r = rewrite(console, push, n);
	char* r2 = r ? rewrite(r, push, n) : NULL;
	ck(r && r2 && !strcmp(r, r2), "second push of the same values is byte-identical");
	free(r); free(r2);

	// ---- locked: NULL value leaves the line alone and adds nothing ----
	CfgLine locked[] = {
		{ "minarch_screen_scaling", NULL },
		{ "minarch_screen_sharpness", NULL },
		{ "minarch_screen_effect", "Line" },
	};
	r = rewrite(console, locked, 3);
	ck(value_is(r, "minarch_screen_scaling", "Native"), "locked key: existing line kept");
	ck(!strstr(r, "minarch_screen_sharpness"), "locked key: missing line NOT added");
	ck(value_is(r, "minarch_screen_effect", "Line"), "unlocked key beside it still pushed");
	free(r);

	// ---- shortcut key collision in the rewrite: every row is pushed, so the result is the pushed set ----
	const char* collide_src = "bind Save State = X\nbind Hold FF = Y\nbind Toggle FF = A\n";
	CfgLine collide[] = {
		{ "bind Save State", "Y" },
		{ "bind Hold FF", "NONE" },
		{ "bind Toggle FF", "A" },
	};
	r = rewrite(collide_src, collide, 3);
	ck(r && count_of(r, "= Y\n") == 1, "rewrite: the key moved to Save State is on one row only");
	ck(value_is(r, "bind Hold FF", "NONE"), "rewrite: the old holder of the key is cleared");
	free(r);

	// ---- empty file: everything added, no stray leading newline ----
	r = rewrite("", push, 2);
	ck(r && !strcmp(r, "minarch_screen_scaling = Aspect\nminarch_screen_effect = Grid\n"), "empty file: lines added, nothing else");
	free(r);
	r = rewrite("", NULL, 0);
	ck(r && !strcmp(r, ""), "empty file, nothing to push: stays empty");
	free(r);

	// ---- no trailing newline ----
	r = rewrite("bind A = A\nbind B = B", push, 1);
	ck(r && !strcmp(r, "bind A = A\nbind B = B\nminarch_screen_scaling = Aspect\n"), "no final newline: kept line intact, newline added before the new line");
	free(r);
	r = rewrite("bind A = A\nminarch_screen_scaling = Native", push, 1);
	ck(r && !strcmp(r, "bind A = A\nminarch_screen_scaling = Aspect\n"), "no final newline on a replaced last line");
	free(r);
	r = rewrite("bind A = A", NULL, 0);
	ck(r && !strcmp(r, "bind A = A"), "no final newline, nothing pushed: byte-identical");
	free(r);

	// ---- line endings and near-miss keys stay as they are ----
	const char* odd =
		"bind A = A\r\n"                          // CRLF kept byte for byte
		"minarch_screen_effect = None\r\n"        // a CRLF global line is still found
		"minarch_screen_scaling_extra = Native\n" // a longer key is not this key
		"xminarch_screen_scaling = Native\n"      // nor a key with a prefix
		"-minarch_screen_sharpness = Soft\n"      // nor a locked shipped-style line
		"minarch_screen_scaling=Native\n"         // no ` = `: not a line minarch reads
		"# comment\n"
		"\n";
	CfgLine odd_push[] = {
		{ "minarch_screen_effect", "Grid" },
		{ "minarch_screen_scaling", "Aspect" },
		{ "minarch_screen_sharpness", "Sharp" },
	};
	r = rewrite(odd, odd_push, 3);
	const char* odd_expect =
		"bind A = A\r\n"
		"minarch_screen_effect = Grid\n"
		"minarch_screen_scaling_extra = Native\n"
		"xminarch_screen_scaling = Native\n"
		"-minarch_screen_sharpness = Soft\n"
		"minarch_screen_scaling=Native\n"
		"# comment\n"
		"\n"
		"minarch_screen_scaling = Aspect\n"
		"minarch_screen_sharpness = Sharp\n";
	ck(r && !strcmp(r, odd_expect), "CRLF, near-miss keys, comments and blank lines kept; exact keys only");
	free(r);

	// ---- very long lines ----
	size_t big = 200000;
	char* longsrc = malloc(big + 64);
	strcpy(longsrc, "core_blob = ");
	memset(longsrc + 12, 'x', big);
	strcpy(longsrc + 12 + big, "\nminarch_screen_effect = None\n");
	r = rewrite(longsrc, push, 2);
	ck(r && !strncmp(r, longsrc, 12 + big + 1), "200 KB line copied byte for byte");
	ck(r && value_is(r, "minarch_screen_effect", "Grid"), "line after the long one still replaced");
	ck(r && value_is(r, "minarch_screen_scaling", "Aspect"), "missing line still added after a long one");
	free(r);
	// a long line that IS a global key (eg. a corrupt value): replaced whole
	memcpy(longsrc, "minarch_screen_effect = ", 24);
	memset(longsrc + 24, 'y', big);
	strcpy(longsrc + 24 + big, "\nbind A = A\n");
	r = rewrite(longsrc, push, 2);
	ck(r && !strcmp(r, "minarch_screen_effect = Grid\nbind A = A\nminarch_screen_scaling = Aspect\n"), "long global line replaced whole, next line intact");
	free(r);
	// a long key with no ` = ` at all
	memset(longsrc, 'z', big);
	longsrc[big] = '\0';
	r = rewrite(longsrc, push, 1);
	ck(r && strlen(r) == big + strlen("\nminarch_screen_scaling = Aspect\n") && !strncmp(r, longsrc, big), "200 KB line with no newline and no ` = `");
	free(r);
	free(longsrc);

	// ---- bounded src: only len bytes are read (minarch passes the file's size) ----
	const char* tail = "bind A = A\nGARBAGE";
	r = rewrite_n(tail, 11, push, 1);
	ck(r && !strcmp(r, "bind A = A\nminarch_screen_scaling = Aspect\n"), "reads len bytes, not to the terminator");
	free(r);

	// ---- too many lines: refuses rather than overrun its bookkeeping ----
	CfgLine many[65];
	for (int i=0; i<65; i++) many[i] = (CfgLine){ "k", "v" };
	r = rewrite("a = b\n", many, 65);
	ck(r == NULL, "more than 64 lines: fails, no partial output");

	// ---- a shortcut never lands on a button the target console plays with ----
	{
		const char* target =
			"bind B Button = B\n"
			"bind L2 Button = L2\n"
			"bind R2 Button = MENU+R2:artifact\r\n"
			"bind Save State = L2\n"      // the pushed shortcut line itself is not a control
			"bind Load State = NONE\n";
		CfgLine sc[] = {
			{ "minarch_screen_scaling", "Aspect" },
			{ "bind Save State", "L2" },       // L2 is a PS control there: skipped
			{ "bind Load State", "R1" },       // free: pushed
			{ "bind Reset Game", "MENU+R2" },  // a control behind the artifact and CRLF: skipped
			{ "bind Toggle FF", "NONE" },      // NONE is never a collision
		};
		Config_skipCollisions(target, strlen(target), sc, 5);
		ck(sc[0].value && !strcmp(sc[0].value, "Aspect"), "collision: a non-bind line is untouched");
		ck(sc[1].value == NULL, "collision: a shortcut on a control button is not pushed");
		ck(sc[2].value && !strcmp(sc[2].value, "R1"), "collision: a free button is pushed");
		ck(sc[3].value == NULL, "collision: a control value with an artifact and CRLF still matches");
		ck(sc[4].value && !strcmp(sc[4].value, "NONE"), "collision: NONE is pushed as is");

		CfgLine fresh[] = { { "bind Save State", "L2" }, { "bind Load State", "MENU+L1" } };
		Config_skipCollisions("", 0, fresh, 2);
		ck(fresh[0].value == NULL, "never saved console: a bare button shortcut is not pushed");
		ck(fresh[1].value && !strcmp(fresh[1].value, "MENU+L1"), "never saved console: a MENU+ shortcut is pushed");
	}

	printf("\n=== save for console: %s ===\n", failures ? "FAILURES" : "ALL PASS");
	return failures ? 1 : 0;
}
