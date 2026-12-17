#define _GNU_SOURCE // for strcasestr
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <math.h>
#include <ctype.h>
#include <sys/time.h>
#include <time.h>
#include <sys/stat.h>
#include "defines.h"
#include "utils.h"

#define AGE_CLOCK_SET 1704067200 // 2024-01-01: a clock or file time before this was never set (an original Miyoo Mini has no RTC, a backup cell can die)
int formatAge(time_t t, time_t now, char* out, size_t size) {
	if (now<AGE_CLOCK_SET || t<AGE_CLOCK_SET || t>now+60) return 0;
	struct tm then, today;
	localtime_r(&t, &then);
	localtime_r(&now, &today);
	struct tm a = then, b = today; // calendar days apart, counted between midnights
	a.tm_hour = a.tm_min = a.tm_sec = 0; a.tm_isdst = -1;
	b.tm_hour = b.tm_min = b.tm_sec = 0; b.tm_isdst = -1;
	long days = (long)((difftime(mktime(&b), mktime(&a)) + 43200) / 86400);
	long age = (long)(now - t);
	if (age<60) snprintf(out, size, "Just now");
	else if (age<3600) snprintf(out, size, "%ld min ago", age/60);
	else if (days==0 || age<6*3600) snprintf(out, size, "%ld hr ago", age/3600);
	else if (days==1) snprintf(out, size, "Yesterday");
	else if (days<7) snprintf(out, size, "%ld days ago", days);
	else {
		char month[8];
		strftime(month, sizeof(month), "%b", &then);
		if (then.tm_year==today.tm_year) snprintf(out, size, "%s %d", month, then.tm_mday);
		else snprintf(out, size, "%s %d, %d", month, then.tm_mday, then.tm_year+1900);
	}
	return 1;
}

///////////////////////////////////////

int prefixMatch(char* pre, char* str) {
	return (strncasecmp(pre,str,strlen(pre))==0);
}
int suffixMatch(char* suf, char* str) {
	int len = strlen(suf);
	int offset = strlen(str)-len;
	return (offset>=0 && strncasecmp(suf, str+offset, len)==0);
}
int exactMatch(char* str1, char* str2) {
	if (!str1 || !str2) return 0; // NULL isn't safe here
	int len1 = strlen(str1);
	if (len1!=strlen(str2)) return 0;
	return (strncmp(str1,str2,len1)==0);
}
int containsString(char* haystack, char* needle) {
	return strcasestr(haystack, needle) != NULL;
}
int hide(char* file_name) {
	return file_name[0]=='.' || suffixMatch(".disabled", file_name) || exactMatch("map.txt", file_name);
}

void getDisplayName(const char* in_name, char* out_name) {
	char* tmp;
	// in_name is a full path (up to MAX_PATH); out_name is 256 at every caller. Both used to be strcpy'd whole into
	// 256-byte buffers, so a deep path with long names overran the stack (upstream has the same code)
	char work_name[MAX_PATH];
	snprintf(work_name, sizeof(work_name), "%s", in_name);
	
	if (suffixMatch("/" PLATFORM, work_name)) { // hide platform from Tools path...
		tmp = strrchr(work_name, '/');
		tmp[0] = '\0';
	}
	
	// extract just the filename if necessary
	tmp = strrchr(work_name, '/');
	snprintf(out_name, 256, "%s", tmp ? tmp+1 : work_name);
	
	// remove extension(s), eg. .p8.png
	while ((tmp = strrchr(out_name, '.'))!=NULL) {
		int len = strlen(tmp);
		// a real extension has no space: "Super Mario Bros. 3" and "Mr. Do!" kept their ". 3" / ". Do!" as an
		// extension and showed as "Super Mario Bros" and "Mr" (2026-10-15)
		if (len>2 && len<=5 && !strchr(tmp, ' ')) tmp[0] = '\0'; // 1-4 letter extension plus dot (was 1-3, extended for .doom files)
		else break;
	}
	
	// remove trailing parens (round and square)
	strcpy(work_name, out_name);
	while ((tmp=strrchr(out_name, '('))!=NULL || (tmp=strrchr(out_name, '['))!=NULL) {
		if (tmp==out_name) break;
		tmp[0] = '\0';
		tmp = out_name;
	}
	
	// make sure we haven't nuked the entire name
	if (out_name[0]=='\0') strcpy(out_name, work_name);
	
	// remove trailing whitespace
	tmp = out_name + strlen(out_name) - 1;
    while(tmp>out_name && isspace((unsigned char)*tmp)) tmp--;
    tmp[1] = '\0';
}
void getEmuName(const char* in_name, char* out_name) { // NOTE: out_name needs MAX_PATH length!
	char* tmp;
	snprintf(out_name, MAX_PATH, "%s", in_name); // (bounded: callers passed char[256] for MAX_PATH paths)
	tmp = out_name;
	
	// printf("--------\n  in_name: %s\n",in_name); fflush(stdout);
	
	// extract just the Roms folder name if necessary
	if (prefixMatch(ROMS_PATH, tmp) && tmp[strlen(ROMS_PATH)]=='/') { // (ROMS_PATH itself stepped past the terminator)
		tmp += strlen(ROMS_PATH) + 1;
		char* tmp2 = strchr(tmp, '/');
		if (tmp2) tmp2[0] = '\0';
		// printf("    tmp1: %s\n", tmp);
		memmove(out_name, tmp, strlen(tmp)+1); // (overlapping, so not strcpy)
		tmp = out_name;
	}

	// finally extract pak name from parenths if present
	tmp = strrchr(tmp, '(');
	if (tmp) {
		tmp += 1;
		// printf("    tmp2: %s\n", tmp);
		memmove(out_name, tmp, strlen(tmp)+1);
		tmp = strchr(out_name,')');
		if (tmp) tmp[0] = '\0'; // ("Game Boy (GB" has no closing paren)
	}
	
	// printf(" out_name: %s\n", out_name); fflush(stdout);
}
void getEmuPath(char* emu_name, char* pak_path) { // NOTE: pak_path needs MAX_PATH length!
	// Shipped paks win: copying a whole community Emus folder (NextUI's extras carry SUPA, GG, PCE...)
	// must add systems, not silently swap our tuned cores and governor brackets for untuned ones.
	// Upstream MinUI lets the card override; a different core for a shipped system goes under its own tag.
	snprintf(pak_path, MAX_PATH, "%s/Emus/%s.pak/launch.sh", PAKS_PATH, emu_name);
	if (exists(pak_path)) return;
	snprintf(pak_path, MAX_PATH, "%s/Emus/%s/%s.pak/launch.sh", SDCARD_PATH, PLATFORM, emu_name);
	if (exists(pak_path)) return;
#ifdef PLATFORM_ALIAS
	// Community paks are published under the platform folder name the wider scene uses, which is
	// not always ours (h700 == "rg35xxplus" to NextUI/MinUI pak authors). Honour that name too so
	// third-party paks install drop-in — the compat rail for "lean core, opt-in features from the
	// community that exists today" (Dan 2026-08-10). Our own name wins when both exist.
	snprintf(pak_path, MAX_PATH, "%s/Emus/%s/%s.pak/launch.sh", SDCARD_PATH, PLATFORM_ALIAS, emu_name);
	if (exists(pak_path)) return;
#endif
	snprintf(pak_path, MAX_PATH, "%s/Emus/%s.pak/launch.sh", PAKS_PATH, emu_name);
}

void normalizeNewline(char* line) {
	int len = strlen(line);
	if (len>1 && line[len-1]=='\n' && line[len-2]=='\r') { // windows!
		line[len-2] = '\n';
		line[len-1] = '\0';
	}
}
void trimTrailingNewlines(char* line) {
	int len = strlen(line);
	while (len>0 && line[len-1]=='\n') {
		line[len-1] = '\0'; // trim newline
		len -= 1;
	}
}
void trimSortingMeta(char** str) { // eg. `001) `
	// TODO: this code is suss
	char* safe = *str;
	while(isdigit(**str)) *str += 1; // ignore leading numbers

	if (*str[0]==')') { // then match a closing parenthesis
		*str += 1;
	}
	else { //  or bail, restoring the string to its original value
		*str = safe;
		return;
	}
	
	while(isblank(**str)) *str += 1; // ignore leading space
}

///////////////////////////////////////

int exists(char* path) {
	return access(path, F_OK)==0;
}
// Card-root opt-in/opt-out flags: accept the bare name OR a "<name>.txt" form, so the file works
// whether the user's OS added an extension or not. Pass the bare base (upstream's convention,
// e.g. "enable-simple-mode"); this also matches "<base>.txt".
int flagExists(char* base) {
	if (exists(base)) return 1;
	char with_txt[512];
	snprintf(with_txt, sizeof(with_txt), "%s.txt", base);
	return exists(with_txt);
}
void touch(char* path) {
	close(open(path, O_RDWR|O_CREAT, 0777));
}
void putFile(char* path, char* contents) {
	FILE* file = fopen(path, "w");
	if (file) {
		fputs(contents, file);
		fclose(file);
	}
}
void getFile(char* path, char* buffer, size_t buffer_size) {
	FILE *file = fopen(path, "r");
	if (file) {
		fseek(file, 0L, SEEK_END);
		size_t size = ftell(file);
		if (size>buffer_size-1) size = buffer_size - 1;
		rewind(file);
		fread(buffer, sizeof(char), size, file);
		fclose(file);
		buffer[size] = '\0';
	}
}
char* allocFile(char* path) { // caller must free!
	char* contents = NULL;
	FILE *file = fopen(path, "r");
	if (file) {
		fseek(file, 0L, SEEK_END);
		size_t size = ftell(file);
		contents = calloc(size+1, sizeof(char));
		fseek(file, 0L, SEEK_SET);
		fread(contents, sizeof(char), size, file);
		fclose(file);
		contents[size] = '\0';
	}
	return contents;
}
// One reader for the boot guards that wait out early boot (tg5040 undervolt arming, h700 battery check): three
// hand-rolled copies had drifted in how they treated a failed read (code review 2026-10-06). 0 when unreadable, which
// every caller treats as "too early", the safe side.
double uptime_seconds(void) {
	double up = 0;
	FILE* f = fopen("/proc/uptime", "r");
	if (f) { if (fscanf(f, "%lf", &up) != 1) up = 0; fclose(f); }
	return up;
}

int getInt(char* path) {
	int i = 0;
	FILE *file = fopen(path, "r");
	if (file!=NULL) {
		fscanf(file, "%i", &i);
		fclose(file);
	}
	return i;
}
void putInt(char* path, int value) {
	char buffer[8];
	sprintf(buffer, "%d", value);
	putFile(path, buffer);
}

uint64_t getMicroseconds(void) {
    uint64_t ret;
    struct timeval tv;

    gettimeofday(&tv, NULL);

    ret = (uint64_t)tv.tv_sec * 1000000;
    ret += (uint64_t)tv.tv_usec;

    return ret;
}

// Opt-in launch/exit trace (issue #7): does nothing unless /tmp/zero-trace-on exists, checked once
// per process (create the flag before the menu starts, or a running menu writes no ui.* marks). Appends "<mark> <seconds>" to /tmp/zero-trace.log (tmpfs, no SD writes) on
// CLOCK_BOOTTIME, the clock /proc/uptime reads, so launch.sh marks line up with C marks across
// the minui -> shell -> minarch handoff. getMicroseconds is wall time and can step, so not that.
int zero_trace_on(void) {
	static int on = -1;
	if (on < 0) on = access("/tmp/zero-trace-on", F_OK) == 0;
	return on;
}
void zero_trace(const char* mark) {
	if (!zero_trace_on()) return;
	struct timespec ts;
#ifdef CLOCK_BOOTTIME
	clock_gettime(CLOCK_BOOTTIME, &ts);
#else
	clock_gettime(CLOCK_MONOTONIC, &ts);
#endif
	char line[96];
	int n = snprintf(line, sizeof(line), "%s %ld.%06ld\n", mark, (long)ts.tv_sec, (long)(ts.tv_nsec / 1000));
	int fd = open("/tmp/zero-trace.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
	if (fd < 0) return;
	if (n > 0) write(fd, line, n < (int)sizeof(line) ? n : (int)sizeof(line) - 1);
	close(fd);
}

///////////////////////////////////////
// Favorites: FAVORITE_PATH holds one SD-relative rom path per line, like recent.txt. WRITTEN by
// minarch (Y in the in-game menu toggles the running game) and READ by the launcher (the Favorites
// row). Shared here so both binaries agree on the format and the toggle semantics.

static const char* Favorites_rel(char* sd_path) {
	// SD-relative like recent.txt ("/Roms/GB/game.gb"); a path outside the card is stored as-is
	if (!strncmp(sd_path, SDCARD_PATH, strlen(SDCARD_PATH))) return sd_path + strlen(SDCARD_PATH);
	return sd_path;
}
int Favorites_has(char* sd_path) {
	const char* rel = Favorites_rel(sd_path);
	FILE* file = fopen(FAVORITE_PATH, "r");
	if (!file) return 0;
	int found = 0;
	char line[MAX_PATH];
	while (fgets(line, sizeof(line), file)) {
		normalizeNewline(line);
		trimTrailingNewlines(line);
		if (!strcmp(line, rel)) { found = 1; break; }
	}
	fclose(file);
	return found;
}
void Favorites_toggle(char* sd_path) {
	const char* rel = Favorites_rel(sd_path);
	mkdir(SHARED_USERDATA_PATH "/.minui", 0755); // where recent.txt lives; a no-op once it exists
	char tmp_path[MAX_PATH];
	snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", FAVORITE_PATH);
	FILE* out = fopen(tmp_path, "w");
	if (!out) return;
	int was = 0;
	FILE* file = fopen(FAVORITE_PATH, "r");
	if (file) {
		char line[MAX_PATH];
		while (fgets(line, sizeof(line), file)) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (!line[0]) continue;
			if (!strcmp(line, rel)) { was = 1; continue; } // present: drop it (unfavorite)
			fputs(line, out); fputc('\n', out);
		}
		fclose(file);
	}
	if (!was) { fputs(rel, out); fputc('\n', out); } // absent: append (favorite); order stays stable
	fclose(out);
	rename(tmp_path, FAVORITE_PATH); // atomic swap, same discipline as the crash-safe save writes
}