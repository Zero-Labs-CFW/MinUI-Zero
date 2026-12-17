#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <msettings.h>
#include <sys/types.h>
#include <dirent.h>
#include <ctype.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/stat.h>

#include <math.h>
#include <time.h>
#include "defines.h"
#include "api.h"
#include "utils.h"

///////////////////////////////////////

typedef struct Array {
	int count;
	int capacity;
	void** items;
} Array;

static Array* Array_new(void) {
	Array* self = malloc(sizeof(Array));
	self->count = 0;
	self->capacity = 8;
	self->items = malloc(sizeof(void*) * self->capacity);
	return self;
}
static void Array_push(Array* self, void* item) {
	if (self->count>=self->capacity) {
		self->capacity *= 2;
		self->items = realloc(self->items, sizeof(void*) * self->capacity);
	}
	self->items[self->count++] = item;
}
static void Array_unshift(Array* self, void* item) {
	if (self->count==0) return Array_push(self, item);
	Array_push(self, NULL); // ensures we have enough capacity
	for (int i=self->count-2; i>=0; i--) {
		self->items[i+1] = self->items[i];
	}
	self->items[0] = item;
}
static void* Array_pop(Array* self) {
	if (self->count==0) return NULL;
	return self->items[--self->count];
}
static void Array_reverse(Array* self) {
	int end = self->count-1;
	int mid = self->count/2;
	for (int i=0; i<mid; i++) {
		void* item = self->items[i];
		self->items[i] = self->items[end-i];
		self->items[end-i] = item;
	}
}
static void Array_free(Array* self) {
	free(self->items); 
	free(self);
}

static int StringArray_indexOf(Array* self, char* str) {
	for (int i=0; i<self->count; i++) {
		if (exactMatch(self->items[i], str)) return i;
	}
	return -1;
}
static void StringArray_free(Array* self) {
	for (int i=0; i<self->count; i++) {
		free(self->items[i]);
	}
	Array_free(self);
}

///////////////////////////////////////

typedef struct Hash {
	Array* keys;
	Array* values;
} Hash; // not really a hash

static Hash* Hash_new(void) {
	Hash* self = malloc(sizeof(Hash));
	self->keys = Array_new();
	self->values = Array_new();
	return self;
}
static void Hash_free(Hash* self) {
	StringArray_free(self->keys);
	StringArray_free(self->values);
	free(self);
}
static void Hash_set(Hash* self, char* key, char* value) {
	Array_push(self->keys, strdup(key));
	Array_push(self->values, strdup(value));
}
static char* Hash_get(Hash* self, char* key) {
	int i = StringArray_indexOf(self->keys, key);
	if (i==-1) return NULL;
	return self->values->items[i];
}

///////////////////////////////////////

enum EntryType {
	ENTRY_DIR,
	ENTRY_PAK,
	ENTRY_ROM,
};
typedef struct Entry {
	char* path;
	char* name;
	char* unique;
	int type;
	int alpha; // index in parent Directory's alphas Array, which points to the index of an Entry in its entries Array :sweat_smile:
} Entry;

static Entry* Entry_new(char* path, int type) {
	char display_name[256];
	getDisplayName(path, display_name);
	Entry* self = malloc(sizeof(Entry));
	self->path = strdup(path);
	self->name = strdup(display_name);
	self->unique = NULL;
	self->type = type;
	self->alpha = 0;
	return self;
}
static void Entry_free(Entry* self) {
	free(self->path);
	free(self->name);
	if (self->unique) free(self->unique);
	free(self);
}

static int EntryArray_indexOf(Array* self, char* path) {
	for (int i=0; i<self->count; i++) {
		Entry* entry = self->items[i];
		if (exactMatch(entry->path, path)) return i;
	}
	return -1;
}
static int EntryArray_sortEntry(const void* a, const void* b) {
	Entry* item1 = *(Entry**)a;
	Entry* item2 = *(Entry**)b;
	return strcasecmp(item1->name, item2->name);
}
static void EntryArray_sort(Array* self) {
	qsort(self->items, self->count, sizeof(void*), EntryArray_sortEntry);
}

static void EntryArray_free(Array* self) {
	for (int i=0; i<self->count; i++) {
		Entry_free(self->items[i]);
	}
	Array_free(self);
}

///////////////////////////////////////

#define INT_ARRAY_MAX 27
typedef struct IntArray {
	int count;
	int items[INT_ARRAY_MAX];
} IntArray;
static IntArray* IntArray_new(void) {
	IntArray* self = malloc(sizeof(IntArray));
	self->count = 0;
	memset(self->items, 0, sizeof(int) * INT_ARRAY_MAX);
	return self;
}
static void IntArray_push(IntArray* self, int i) {
	self->items[self->count++] = i;
}
static void IntArray_free(IntArray* self) {
	free(self);
}

///////////////////////////////////////

typedef struct Directory {
	char* path;
	char* name;
	Array* entries;
	IntArray* alphas;
	// rendering
	int selected;
	int start;
	int end;
} Directory;

static int getIndexChar(char* str) {
	char i = 0;
	char c = tolower(str[0]);
	if (c>='a' && c<='z') i = (c-'a')+1;
	return i;
}

static void getUniqueName(Entry* entry, char* out_name) {
	char* filename = strrchr(entry->path, '/')+1;
	char emu_tag[MAX_PATH];
	getEmuName(entry->path, emu_tag);
	
	snprintf(out_name, 256, "%s (%s)", entry->name, emu_tag); // out_name is char[256]
}

static void Directory_index(Directory* self) {
	int is_collection = prefixMatch(COLLECTIONS_PATH, self->path);
	int skip_index = exactMatch(FAUX_RECENT_PATH, self->path) || is_collection; // not alphabetized (Favorites IS sorted, so it keeps its index)
	
	Hash* map = NULL;
	char map_path[MAX_PATH];
	snprintf(map_path, sizeof(map_path), "%s/map.txt", is_collection ? COLLECTIONS_PATH : self->path);
	if (exists(map_path)) {
		FILE* file = fopen(map_path, "r");
		if (file) {
			map = Hash_new();
			char line[MAX_PATH];
			while (fgets(line,256,file)!=NULL) {
				normalizeNewline(line);
				trimTrailingNewlines(line);
				if (strlen(line)==0) continue; // skip empty lines

				char* tmp = strchr(line,'\t');
				if (tmp) {
					tmp[0] = '\0';
					char* key = line;
					char* value = tmp+1;
					Hash_set(map, key, value);
				}
			}
			fclose(file);
			
			int resort = 0;
			int filter = 0;
			for (int i=0; i<self->entries->count; i++) {
				Entry* entry = self->entries->items[i];
				char* filename = strrchr(entry->path, '/')+1;
				char* alias = Hash_get(map, filename);
				if (alias) {
					free(entry->name);
					entry->name = strdup(alias);
					resort = 1;
					if (!filter && hide(entry->name)) filter = 1;
				}
			}
			
			if (filter) {
				Array* entries = Array_new();
				for (int i=0; i<self->entries->count; i++) {
					Entry* entry = self->entries->items[i];
					if (hide(entry->name)) {
						Entry_free(entry);
					}
					else {
						Array_push(entries, entry);
					}
				}
				Array_free(self->entries); // not EntryArray_free because we've just moved the entries from the original to the filtered one!
				self->entries = entries;
			}
			if (resort) EntryArray_sort(self->entries);
		}
	}
	
	Entry* prior = NULL;
	int alpha = -1;
	int index = 0;
	for (int i=0; i<self->entries->count; i++) {
		Entry* entry = self->entries->items[i];
		if (map) {
			char* filename = strrchr(entry->path, '/')+1;
			char* alias = Hash_get(map, filename);
			if (alias) {
				free(entry->name);
				entry->name = strdup(alias);
			}
		}
		
		if (prior!=NULL && exactMatch(prior->name, entry->name)) {
			if (prior->unique) free(prior->unique);
			if (entry->unique) free(entry->unique);
			
			char* prior_filename = strrchr(prior->path, '/')+1;
			char* entry_filename = strrchr(entry->path, '/')+1;
			if (exactMatch(prior_filename, entry_filename)) {
				char prior_unique[256];
				char entry_unique[256];
				getUniqueName(prior, prior_unique);
				getUniqueName(entry, entry_unique);
				
				prior->unique = strdup(prior_unique);
				entry->unique = strdup(entry_unique);
			}
			else {
				prior->unique = strdup(prior_filename);
				entry->unique = strdup(entry_filename);
			}
		}

		if (!skip_index) {
			int a = getIndexChar(entry->name);
			if (a!=alpha) {
				index = self->alphas->count;
				IntArray_push(self->alphas, i);
				alpha = a;
			}
			entry->alpha = index;
		}
		
		prior = entry;
	}
	
	if (map) Hash_free(map);
}

static Array* getRoot(void);
static Array* getRecents(void);
static Array* getFavorites(void);
static int hasFavorites(void);
static Array* getCollection(char* path);
static Array* getDiscs(char* path);
static Array* getEntries(char* path);

static Directory* Directory_new(char* path, int selected) {
	char display_name[256];
	getDisplayName(path, display_name);
	
	Directory* self = malloc(sizeof(Directory));
	self->path = strdup(path);
	self->name = strdup(display_name);
	if (exactMatch(path, SDCARD_PATH)) {
		self->entries = getRoot();
	}
	else if (exactMatch(path, FAUX_RECENT_PATH)) {
		self->entries = getRecents();
	}
	else if (exactMatch(path, FAUX_FAVORITE_PATH)) {
		self->entries = getFavorites();
	}
	else if (!exactMatch(path, COLLECTIONS_PATH) && prefixMatch(COLLECTIONS_PATH, path) && suffixMatch(".txt", path)) {
		self->entries = getCollection(path);
	}
	else if (suffixMatch(".m3u", path)) {
		self->entries = getDiscs(path);
	}
	else {
		self->entries = getEntries(path);
	}
	self->alphas = IntArray_new();
	self->selected = selected;
	Directory_index(self);
	return self;
}
static void Directory_free(Directory* self) {
	free(self->path);
	free(self->name);
	EntryArray_free(self->entries);
	IntArray_free(self->alphas);
	free(self);
}

static void DirectoryArray_pop(Array* self) {
	Directory_free(Array_pop(self));
}
static void DirectoryArray_free(Array* self) {
	for (int i=0; i<self->count; i++) {
		Directory_free(self->items[i]);
	}
	Array_free(self);
}

///////////////////////////////////////

typedef struct Recent {
	char* path; // NOTE: this is without the SDCARD_PATH prefix!
	char* alias;
	int available;
} Recent;
 // yiiikes
static char* recent_alias = NULL;

static int hasEmu(char* emu_name);
static Recent* Recent_new(char* path, char* alias) {
	Recent* self = malloc(sizeof(Recent));

	char sd_path[MAX_PATH]; // only need to get emu name
	sprintf(sd_path, "%s%s", SDCARD_PATH, path);

	char emu_name[MAX_PATH];
	getEmuName(sd_path, emu_name);
	
	self->path = strdup(path);
	self->alias = alias ? strdup(alias) : NULL;
	self->available = hasEmu(emu_name);
	return self;
}
static void Recent_free(Recent* self) {
	free(self->path);
	if (self->alias) free(self->alias);
	free(self);
}

static int RecentArray_indexOf(Array* self, char* str) {
	for (int i=0; i<self->count; i++) {
		Recent* item = self->items[i];
		if (exactMatch(item->path, str)) return i;
	}
	return -1;
}
static void RecentArray_free(Array* self) {
	for (int i=0; i<self->count; i++) {
		Recent_free(self->items[i]);
	}
	Array_free(self);
}

///////////////////////////////////////

static Directory* top;
static Array* stack; // DirectoryArray
static Array* recents; // RecentArray

static int quit = 0;
static int can_resume = 0;
static int should_resume = 0; // set to 1 on BTN_RESUME but only if can_resume==1
static int resume_slot = -1; // the state picker's choice; -1 resumes the slot in slot_path
static int simple_mode = 0;
// Rows a list shows. no-hints (Settings > Menu Hints Off) gives the footer's slot to one more row. That
// fits wherever ROW_PITCH <= PILL_SIZE + PADDING, the footer plus the gap above it (every platform: the widest
// pitch is the Brick Pro layout, 32 against 30 + 7). Set in
// main after GFX_init, since MAIN_ROW_COUNT reads the device the platform detects there.
static int menu_hints = 1;
enum { PICKER_HOLD, PICKER_TAP, PICKER_OFF };
static int picker_mode = PICKER_HOLD; // Settings > Quick Load Menu: hold X, tap X, or none
static int row_count = 6;
static char slot_path[MAX_PATH];

static int restore_depth = -1;
static int restore_relative = -1;
static int restore_selected = 0;
static int restore_start = 0;
static int restore_end = 0;

///////////////////////////////////////

#define MAX_RECENTS 24 // a multiple of all menu rows
static int recentFooterCompact(int width) {
	// Two two-button pills plus a gap. Keep the new shortcut visible on narrow panels.
	return GFX_getButtonWidth("CLEAR", "Y") + GFX_getButtonWidth("RESUME", "X")
		+ GFX_getButtonWidth("BACK", "B") + GFX_getButtonWidth("OPEN", "A")
		+ SCALE1(BUTTON_MARGIN)*7 + SCALE1(PADDING)*2 > width;
}

static void openDirectory(char* path, int auto_launch); // defined below; clearRecents rebuilds the root
static int clearRecents(void) {
	if (!exactMatch(top->path, FAUX_RECENT_PATH)) return 0;
	// Only forget history after the on-card operation succeeds. Never touch ROMs or saves.
	if (unlink(RECENT_PATH) != 0 && errno != ENOENT) return 0;
	while (recents->count) Recent_free(Array_pop(recents));
	recent_alias = NULL;
	can_resume = should_resume = 0;
	restore_depth = restore_relative = -1;
	restore_selected = restore_start = restore_end = 0;
	// Return to a FRESHLY BUILT main menu rather than sitting in an empty history list: getRoot()
	// omits Recently Played now that hasRecents() is false, so the row disappears immediately
	// instead of lingering until the next ordinary root rebuild (Dan, 2026-09-07).
	// Drop the whole stack (DirectoryArray_pop frees each Directory) and re-open the root; top is
	// cleared first because openDirectory reads it when deciding whether to restore a selection.
	while (stack->count>0) DirectoryArray_pop(stack);
	top = NULL;
	openDirectory(SDCARD_PATH, 0);
	return 1;
}

// Written on every launch, so written crash-safe: a temp file, flushed to the card, then renamed over the old list.
// Truncating in place left an empty Recently Played after a crash at that moment (the Brick Pro's stock kernel
// panics on its controller i2c bus under WiFi load, r/trimui 2026-11-01).
// Skipped when the file already holds the same list: every menu start reads the list and saves it back, and that
// tmp file, fsync and rename sat in front of the first frame at boot.
static int recentsUnchanged(const char* text, size_t len) {
	FILE* file = fopen(RECENT_PATH, "r");
	if (!file) return 0;
	int same = 1;
	char buf[4096];
	size_t off = 0, n;
	while (same && (n = fread(buf, 1, sizeof(buf), file)) > 0) {
		if (off + n > len || memcmp(text + off, buf, n)) same = 0;
		off += n;
	}
	fclose(file);
	return same && off == len;
}
static void saveRecents(void) {
	char* text = NULL;
	size_t len = 0;
	FILE* mem = open_memstream(&text, &len);
	if (!mem) return; // keep the old list rather than write a partial one
	for (int i=0; i<recents->count; i++) {
		Recent* recent = recents->items[i];
		fputs(recent->path, mem);
		if (recent->alias) {
			fputs("\t", mem);
			fputs(recent->alias, mem);
		}
		putc('\n', mem);
	}
	if (fclose(mem) != 0 || !text) { free(text); return; }
	if (recentsUnchanged(text, len)) { free(text); return; }

	char tmp[MAX_PATH];
	snprintf(tmp, sizeof(tmp), "%s.tmp", RECENT_PATH);
	FILE* file = fopen(tmp, "w");
	if (file) {
		int ok = fwrite(text, 1, len, file) == len;
		if (fflush(file) != 0 || fsync(fileno(file)) != 0) ok = 0;
		if (fclose(file) != 0) ok = 0;
		if (ok) rename(tmp, RECENT_PATH);
		else unlink(tmp);
	}
	free(text);
}
static void addRecent(char* path, char* alias) {
	if (flagExists(NO_RECENTS_PATH)) return; // opted out: permanent means we stop recording, not just hiding
	path += strlen(SDCARD_PATH); // makes paths platform agnostic
	int id = RecentArray_indexOf(recents, path);
	if (id==-1) { // add
		while (recents->count>=MAX_RECENTS) {
			Recent_free(Array_pop(recents));
		}
		Array_unshift(recents, Recent_new(path, alias));
	}
	else if (id>0) { // bump to top
		for (int i=id; i>0; i--) {
			void* tmp = recents->items[i-1];
			recents->items[i-1] = recents->items[i];
			recents->items[i] = tmp;
		}
	}
	saveRecents();
}

static int hasEmu(char* emu_name) {
	char pak_path[MAX_PATH];
	snprintf(pak_path, sizeof(pak_path), "%s/Emus/%s.pak/launch.sh", PAKS_PATH, emu_name);
	if (exists(pak_path)) return 1;

	snprintf(pak_path, sizeof(pak_path), "%s/Emus/%s/%s.pak/launch.sh", SDCARD_PATH, PLATFORM, emu_name);
	if (exists(pak_path)) return 1;
#ifdef PLATFORM_ALIAS
	// see getEmuPath (utils.c): also honour the platform folder name the community publishes under
	snprintf(pak_path, sizeof(pak_path), "%s/Emus/%s/%s.pak/launch.sh", SDCARD_PATH, PLATFORM_ALIAS, emu_name);
	if (exists(pak_path)) return 1;
#endif
	return 0;
}
// A folder listing appends each name at tail in a char[MAX_PATH] full_path: skip a name that would make a path past
// PATH_ROOM, so a listed path plus what's built from it (a cue or m3u named after its own folder, inside it) always
// fits MAX_PATH. A deep folder of long names used to overrun the old char[256] buffers.
#define PATH_ROOM (MAX_PATH/2)
static int fitsPath(char* full_path, char* tail, char* name) {
	return (size_t)(tail - full_path) + strlen(name) < PATH_ROOM;
}
// cue_path and m3u_path are MAX_PATH, and every write into them is bounded: a path that doesn't fit is a file that
// isn't there
static int hasCue(char* dir_path, char* cue_path) { // NOTE: dir_path not rom_path
	char* tmp = strrchr(dir_path, '/') + 1; // folder name
	if (snprintf(cue_path, MAX_PATH, "%s/%s.cue", dir_path, tmp) >= MAX_PATH) return 0;
	return exists(cue_path);
}
static int hasM3u(char* rom_path, char* m3u_path) { // NOTE: rom_path not dir_path
	// the m3u is named after the rom's folder, inside it: .../Game/Game.m3u
	char dir_path[MAX_PATH];
	snprintf(dir_path, sizeof(dir_path), "%s", rom_path);
	char* tmp = strrchr(dir_path, '/');
	if (!tmp) return 0;
	tmp[0] = '\0';
	char* dir_name = strrchr(dir_path, '/'); // with its slash
	if (!dir_name) return 0;
	if (snprintf(m3u_path, MAX_PATH, "%s%s.m3u", dir_path, dir_name) >= MAX_PATH) return 0;
	return exists(m3u_path);
}

static int hasRecents(void) {
	if (flagExists(NO_RECENTS_PATH)) return 0; // opted out: no entry, and nothing is ever read
	LOG_info("hasRecents %s\n", RECENT_PATH);
	int has = 0;
	
	Array* parent_paths = Array_new();
	if (exists(CHANGE_DISC_PATH)) {
		char sd_path[MAX_PATH];
		getFile(CHANGE_DISC_PATH, sd_path, 256);
		if (exists(sd_path)) {
			char* disc_path = sd_path + strlen(SDCARD_PATH); // makes path platform agnostic
			Recent* recent = Recent_new(disc_path, NULL);
			if (recent->available) has += 1;
			Array_push(recents, recent);
		
			char parent_path[MAX_PATH];
			snprintf(parent_path, sizeof(parent_path), "%s", disc_path);
			char* tmp = strrchr(parent_path, '/') + 1;
			tmp[0] = '\0';
			Array_push(parent_paths, strdup(parent_path));
		}
		unlink(CHANGE_DISC_PATH);
	}
	
	FILE* file = fopen(RECENT_PATH, "r"); // newest at top
	if (file) {
		char line[MAX_PATH];
		while (fgets(line,256,file)!=NULL) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (strlen(line)==0) continue; // skip empty lines
			
			// LOG_info("line: %s\n", line);
			
			char* path = line;
			char* alias = NULL;
			char* tmp = strchr(line,'\t');
			if (tmp) {
				tmp[0] = '\0';
				alias = tmp+1;
			}
			
			char sd_path[MAX_PATH];
			sprintf(sd_path, "%s%s", SDCARD_PATH, path);
			if (exists(sd_path)) {
				if (recents->count<MAX_RECENTS) {
					// this logic replaces an existing disc from a multi-disc game with the last used
					char m3u_path[MAX_PATH];
					if (hasM3u(sd_path, m3u_path)) { // TODO: this might tank launch speed
						char parent_path[MAX_PATH];
						snprintf(parent_path, sizeof(parent_path), "%s", path);
						char* tmp = strrchr(parent_path, '/') + 1;
						tmp[0] = '\0';
						
						int found = 0;
						for (int i=0; i<parent_paths->count; i++) {
							char* path = parent_paths->items[i];
							if (prefixMatch(path, parent_path)) {
								found = 1;
								break;
							}
						}
						if (found) continue;
						
						Array_push(parent_paths, strdup(parent_path));
					}
					
					// LOG_info("path:%s alias:%s\n", path, alias);
					
					Recent* recent = Recent_new(path, alias);
					if (recent->available) has += 1;
					Array_push(recents, recent);
				}
			}
		}
		fclose(file);
	}
	
	saveRecents();
	
	StringArray_free(parent_paths);
	return has>0;
}
static int hasCollections(void) {
	int has = 0;
	if (!exists(COLLECTIONS_PATH)) return has;
	
	DIR *dh = opendir(COLLECTIONS_PATH);
	struct dirent *dp;
	while((dp = readdir(dh)) != NULL) {
		if (hide(dp->d_name)) continue;
		has = 1;
		break;
	}
	closedir(dh);
	return has;
}
static int hasRoms(char* dir_name) {
	int has = 0;
	char emu_name[MAX_PATH];
	char rom_path[MAX_PATH];

	getEmuName(dir_name, emu_name);
	
	// check for emu pak
	if (!hasEmu(emu_name)) return has;
	
	// check for at least one non-hidden file (we're going to assume it's a rom)
	snprintf(rom_path, sizeof(rom_path), "%s/%s/", ROMS_PATH, dir_name);
	DIR *dh = opendir(rom_path);
	if (dh!=NULL) {
		struct dirent *dp;
		while((dp = readdir(dh)) != NULL) {
			if (hide(dp->d_name)) continue;
			has = 1;
			break;
		}
		closedir(dh);
	}
	// if (!has) printf("No roms for %s!\n", dir_name);
	return has;
}
// Tools row, shared by the normal root and Focus Mode. hide-tools hides it but leaves the owner
// escape hatch (SELECT+START at root opens Tools directly, handled in the main loop); simple mode
// hides it with no hatch.
static void addTools(Array* root) {
	int hide_tools = flagExists(HIDE_TOOLS_PATH);
	char* tools_path = SDCARD_PATH "/Tools/" PLATFORM;
	if (exists(tools_path) && !simple_mode && !hide_tools) Array_push(root, Entry_new(tools_path, ENTRY_DIR));
#ifdef PLATFORM_ALIAS
	// community Tools paks publish under the scene's platform name (see getEmuPath, utils.c)
	char* tools_alias_path = SDCARD_PATH "/Tools/" PLATFORM_ALIAS;
	if (exists(tools_alias_path) && !simple_mode && !hide_tools) Array_push(root, Entry_new(tools_alias_path, ENTRY_DIR));
#endif
}
static Array* getRoot(void) {
	Array* root = Array_new();

	int no_favorites = flagExists(NO_FAVORITES_PATH); // card-root opt-out, same pattern as no-recents

	// Focus Mode ("Five Game Handheld", after Retro Game Corps): with the focus flag set, the systems
	// and Collections are replaced by the Favorites list. Recents and Tools keep their own switches
	// (Dan, 2026-09-16: "allow showing Recents within Focus, because you can turn it off in settings"),
	// so the pure five-game screen is Focus + Recents off + Tools hidden, and Settings stays reachable
	// until the user hides Tools (its hatch still applies). A card-root FLAG, set by Settings > Favorites
	// > Focus. Gated on hasFavorites() so an empty list falls through to the normal root, not a dead end.
	if (!no_favorites && flagExists(FOCUS_PATH) && hasFavorites()) {
		if (hasRecents()) Array_push(root, Entry_new(FAUX_RECENT_PATH, ENTRY_DIR));
		Array* favorites = getFavorites();
		for (int i=0; i<favorites->count; i++) Array_push(root, favorites->items[i]);
		Array_free(favorites); // the entries now belong to root
		addTools(root);
		return root;
	}

	if (hasRecents()) Array_push(root, Entry_new(FAUX_RECENT_PATH, ENTRY_DIR));
	if (!no_favorites && hasFavorites()) Array_push(root, Entry_new(FAUX_FAVORITE_PATH, ENTRY_DIR)); // Favorites row, under Recents

	Array* entries = Array_new();
	DIR* dh = opendir(ROMS_PATH);
	if (dh!=NULL) {
		struct dirent *dp;
		char* tmp;
		char full_path[MAX_PATH];
		snprintf(full_path, sizeof(full_path), "%s/", ROMS_PATH);
		tmp = full_path + strlen(full_path);
		Array* emus = Array_new();
		while((dp = readdir(dh)) != NULL) {
			if (hide(dp->d_name)) continue;
			if (!fitsPath(full_path, tmp, dp->d_name)) continue;
			if (hasRoms(dp->d_name)) {
				strcpy(tmp, dp->d_name);
				Array_push(emus, Entry_new(full_path, ENTRY_DIR));
			}
		}
		EntryArray_sort(emus);
		Entry* prev_entry = NULL;
		for (int i=0; i<emus->count; i++) {
			Entry* entry = emus->items[i];
			if (prev_entry!=NULL) {
				if (exactMatch(prev_entry->name, entry->name)) {
					Entry_free(entry);
					continue;
				}
			}
			Array_push(entries, entry);
			prev_entry = entry;
		}
		Array_free(emus); // just free the array part, entries now owns emus entries
		closedir(dh);
	}
	
	// copied/modded from Directory_index
	// we don't support hidden remaps here
	char map_path[MAX_PATH];
	snprintf(map_path, sizeof(map_path), "%s/map.txt", ROMS_PATH);
	if (entries->count>0 && exists(map_path)) {
		FILE* file = fopen(map_path, "r");
		if (file) {
			Hash* map = Hash_new();
			char line[MAX_PATH];
			while (fgets(line,256,file)!=NULL) {
				normalizeNewline(line);
				trimTrailingNewlines(line);
				if (strlen(line)==0) continue; // skip empty lines

				char* tmp = strchr(line,'\t');
				if (tmp) {
					tmp[0] = '\0';
					char* key = line;
					char* value = tmp+1;
					Hash_set(map, key, value);
				}
			}
			fclose(file);
			
			int resort = 0;
			for (int i=0; i<entries->count; i++) {
				Entry* entry = entries->items[i];
				char* filename = strrchr(entry->path, '/')+1;
				char* alias = Hash_get(map, filename);
				if (alias) {
					free(entry->name);
					entry->name = strdup(alias);
					resort = 1;
				}
			} 
			if (resort) EntryArray_sort(entries);
			Hash_free(map);
		}
	}
	
	if (hasCollections()) {
		if (entries->count) Array_push(root, Entry_new(COLLECTIONS_PATH, ENTRY_DIR));
		else { // no visible systems, promote collections to root
			dh = opendir(COLLECTIONS_PATH);
			if (dh!=NULL) {
				struct dirent *dp;
				char* tmp;
				char full_path[MAX_PATH];
				snprintf(full_path, sizeof(full_path), "%s/", COLLECTIONS_PATH);
				tmp = full_path + strlen(full_path);
				Array* collections = Array_new();
				while((dp = readdir(dh)) != NULL) {
					if (hide(dp->d_name)) continue;
					if (!fitsPath(full_path, tmp, dp->d_name)) continue;
					strcpy(tmp, dp->d_name);
					Array_push(collections, Entry_new(full_path, ENTRY_DIR)); // yes, collections are fake directories
				}
				EntryArray_sort(collections);
				for (int i=0; i<collections->count; i++) {
					Array_push(entries, collections->items[i]);
				}
				Array_free(collections); // just free the array part, entries now owns collections entries
				closedir(dh);
			}
		}
	}
	
	// add systems to root
	for (int i=0; i<entries->count; i++) {
		Array_push(root, entries->items[i]);
	}
	Array_free(entries); // root now owns entries' entries
	
	addTools(root);
	return root;
}
static Array* getRecents(void) {
	Array* entries = Array_new();
	for (int i=0; i<recents->count; i++) {
		Recent* recent = recents->items[i];
		if (!recent->available) continue;
		
		char sd_path[MAX_PATH];
		sprintf(sd_path, "%s%s", SDCARD_PATH, recent->path);
		int type = suffixMatch(".pak", sd_path) ? ENTRY_PAK : ENTRY_ROM; // ???
		Entry* entry = Entry_new(sd_path, type);
		if (recent->alias) {
			free(entry->name);
			entry->name = strdup(recent->alias);
		}
		Array_push(entries, entry);
	}
	return entries;
}

// --- Favorites: auto-managed "Five Game" list, one SD-relative rom path per line (like recent.txt).
// WRITTEN ONLY by minarch (Y in the in-game menu -> Favorites_toggle in utils.c); the launcher just
// reads it and shows the row. No launcher-side toggle by design (Dan, 2026-09-16). ---
static int hasFavorites(void) {
	FILE* file = fopen(FAVORITE_PATH, "r");
	if (!file) return 0;
	int has = 0;
	char line[MAX_PATH];
	while (fgets(line,sizeof(line),file)!=NULL) {
		normalizeNewline(line);
		trimTrailingNewlines(line);
		if (strlen(line)==0) continue;
		char sd_path[MAX_PATH];
		sprintf(sd_path, "%s%s", SDCARD_PATH, line);
		if (exists(sd_path)) { has = 1; break; }
	}
	fclose(file);
	return has;
}
static Array* getFavorites(void) {
	Array* entries = Array_new();
	FILE* file = fopen(FAVORITE_PATH, "r");
	if (file) {
		char line[MAX_PATH];
		while (fgets(line,sizeof(line),file)!=NULL) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (strlen(line)==0) continue;
			char sd_path[MAX_PATH];
			sprintf(sd_path, "%s%s", SDCARD_PATH, line);
			if (exists(sd_path)) {
				int type = suffixMatch(".pak", sd_path) ? ENTRY_PAK : ENTRY_ROM;
				Array_push(entries, Entry_new(sd_path, type));
			}
		}
		fclose(file);
	}
	EntryArray_sort(entries); // alphabetical, so the L1/R1 alpha index is valid in the row and the Focus root
	return entries;
}
static Array* getCollection(char* path) {
	Array* entries = Array_new();
	FILE* file = fopen(path, "r");
	if (file) {
		char line[MAX_PATH];
		while (fgets(line,256,file)!=NULL) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (strlen(line)==0) continue; // skip empty lines
			
			char sd_path[MAX_PATH];
			sprintf(sd_path, "%s%s", SDCARD_PATH, line);
			if (exists(sd_path)) {
				int type = suffixMatch(".pak", sd_path) ? ENTRY_PAK : ENTRY_ROM; // ???
				Array_push(entries, Entry_new(sd_path, type));
				
				// char emu_name[256];
				// getEmuName(sd_path, emu_name);
				// if (hasEmu(emu_name)) {
					// Array_push(entries, Entry_new(sd_path, ENTRY_ROM));
				// }
			}
		}
		fclose(file);
	}
	return entries;
}
static Array* getDiscs(char* path){
	
	// TODO: does path have SDCARD_PATH prefix?
	
	Array* entries = Array_new();
	
	char base_path[MAX_PATH];
	snprintf(base_path, sizeof(base_path), "%s", path);
	char* tmp = strrchr(base_path, '/') + 1;
	tmp[0] = '\0';
	
	// TODO: limit number of discs supported (to 9?)
	FILE* file = fopen(path, "r");
	if (file) {
		char line[MAX_PATH];
		int disc = 0;
		while (fgets(line,256,file)!=NULL) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (strlen(line)==0) continue; // skip empty lines
			
			char disc_path[MAX_PATH];
			if (snprintf(disc_path, sizeof(disc_path), "%s%s", base_path, line) >= (int)sizeof(disc_path)) continue;
						
			if (exists(disc_path)) {
				disc += 1;
				Entry* entry = Entry_new(disc_path, ENTRY_ROM);
				free(entry->name);
				char name[16];
				sprintf(name, "Disc %i", disc);
				entry->name = strdup(name);
				Array_push(entries, entry);
			}
		}
		fclose(file);
	}
	return entries;
}
static int getFirstDisc(char* m3u_path, char* disc_path) { // based on getDiscs() natch; disc_path needs MAX_PATH
	int found = 0;

	char base_path[MAX_PATH];
	snprintf(base_path, sizeof(base_path), "%s", m3u_path);
	char* tmp = strrchr(base_path, '/') + 1;
	tmp[0] = '\0';
	
	FILE* file = fopen(m3u_path, "r");
	if (file) {
		char line[MAX_PATH];
		while (fgets(line,256,file)!=NULL) {
			normalizeNewline(line);
			trimTrailingNewlines(line);
			if (strlen(line)==0) continue; // skip empty lines
			
			if (snprintf(disc_path, MAX_PATH, "%s%s", base_path, line) < MAX_PATH && exists(disc_path)) found = 1;
			break;
		}
		fclose(file);
	}
	return found;
}

static void addEntries(Array* entries, char* path) {
	DIR *dh = opendir(path);
	if (dh!=NULL) {
		struct dirent *dp;
		char* tmp;
		char full_path[MAX_PATH];
		snprintf(full_path, sizeof(full_path), "%s/", path);
		tmp = full_path + strlen(full_path);
		while((dp = readdir(dh)) != NULL) {
			if (hide(dp->d_name)) continue;
			if (!fitsPath(full_path, tmp, dp->d_name)) continue;
			// Input is a button tester, a diagnostic: dev cards only (Dan, 2026-09-16, "Tools is getting messy")
			if (exactMatch(dp->d_name, "Input.pak") && !flagExists(DEVMODE_PATH)) continue;
			strcpy(tmp, dp->d_name);
			int is_dir = dp->d_type==DT_DIR;
			int type;
			if (is_dir) {
				// TODO: this should make sure launch.sh exists
				if (suffixMatch(".pak", dp->d_name)) {
					type = ENTRY_PAK;
				}
				else {
					type = ENTRY_DIR;
				}
			}
			else {
				if (prefixMatch(COLLECTIONS_PATH, full_path)) {
					type = ENTRY_DIR; // :shrug:
				}
				else {
					type = ENTRY_ROM;
				}
			}
			Array_push(entries, Entry_new(full_path, type));
		}
		closedir(dh);
	}
}

static int isConsoleDir(char* path) {
	char* tmp;
	char parent_dir[MAX_PATH];
	snprintf(parent_dir, sizeof(parent_dir), "%s", path);
	tmp = strrchr(parent_dir, '/');
	tmp[0] = '\0';
	
	return exactMatch(parent_dir, ROMS_PATH);
}

static Array* getEntries(char* path){
	Array* entries = Array_new();

	if (isConsoleDir(path)) { // top-level console folder, might collate
		char collated_path[MAX_PATH];
		snprintf(collated_path, sizeof(collated_path), "%s", path);
		char* tmp = strrchr(collated_path, '(');
		// 1 because we want to keep the opening parenthesis to avoid collating "Game Boy Color" and "Game Boy Advance" into "Game Boy"
		// but conditional so we can continue to support a bare tag name as a folder name
		if (tmp) tmp[1] = '\0';
		// A bare tag has no '(' to stop the prefix, so "GB" would swallow "GBA" and "GBC" (and not the
		// reverse). Reported on the RG35XX H (2026-09-15), where muOS-style bare-tag folders are common.
		// A bare-tag folder collates nothing but itself.
		int bare_tag = (tmp == NULL);
		
		DIR *dh = opendir(ROMS_PATH);
		if (dh!=NULL) {
			struct dirent *dp;
			char full_path[MAX_PATH];
			snprintf(full_path, sizeof(full_path), "%s/", ROMS_PATH);
			tmp = full_path + strlen(full_path);
			// while loop so we can collate paths, see above
			while((dp = readdir(dh)) != NULL) {
				if (hide(dp->d_name)) continue;
				if (dp->d_type!=DT_DIR) continue;
				if (!fitsPath(full_path, tmp, dp->d_name)) continue;
				strcpy(tmp, dp->d_name);
			
				if (bare_tag ? !exactMatch(collated_path, full_path) : !prefixMatch(collated_path, full_path)) continue;
				addEntries(entries, full_path);
			}
			closedir(dh);
		}
	}
	else addEntries(entries, path); // just a subfolder
	
	EntryArray_sort(entries);
	return entries;
}

///////////////////////////////////////

// Set once in main() after GFX_init. queueNext lives far from main and still needs to put a
// frame on the panel before the process hands over to the emulator.
static SDL_Surface* ui_screen = NULL;
// Warm the emulator core into the page cache as soon as we know which system the user is looking
// at, so the bytes are already in RAM when they press A. MEASURED on h700 2026-08-10: the same
// game launches in 707ms warm vs 4348ms cold, and core_open alone is 513ms cold vs 216ms warm.
// This is pure readahead: no process stays resident and the kernel can evict it under pressure,
// so it costs nothing the thesis cares about (power, heat, resident memory).
// The core is named in the pak: either `EMU_EXE=<core>` (standard boilerplate) or an inline
// `<core>_libretro.so` argument (the h700 paks). Accept both. core needs 128 bytes; "" when unknown.
static void getCoreName(char* emu_name, char* core) {
	core[0] = '\0';
	char pak_path[MAX_PATH];
	getEmuPath(emu_name, pak_path);
	FILE* f = fopen(pak_path, "r");
	if (!f) return;
	char line[512];
	while (fgets(line, sizeof(line), f)) {
		char* m = strstr(line, "_libretro.so");
		if (m) {
			char* start = m;
			while (start > line && (isalnum((unsigned char)start[-1]) || start[-1]=='_' || start[-1]=='-')) start--;
			size_t n = (size_t)(m - start);
			if (n && n < 128-16) { memcpy(core, start, n); core[n] = '\0'; }
			break;
		}
		if (!strncmp(line, "EMU_EXE=", 8)) {
			char* v = line + 8;
			char* nl = strpbrk(v, " \t\r\n");
			if (nl) *nl = '\0';
			if (v[0]) snprintf(core, 128, "%s", v);
		}
	}
	fclose(f);
}
static void prefetchCore(char* emu_name) {
	static char last[64] = "";
	if (!emu_name || !emu_name[0]) return;
	if (exactMatch(last, emu_name)) return;   // already warmed this one
	strncpy(last, emu_name, sizeof(last)-1); last[sizeof(last)-1] = '\0';

	char core[128];
	getCoreName(emu_name, core);
	if (!core[0]) return;

	// CORES_PATH is an environment variable (set by the frontend/pak), not a compile-time define.
	const char* cores_dir = getenv("CORES_PATH");
	if (!cores_dir || !cores_dir[0]) cores_dir = SYSTEM_PATH "/cores";
	char core_path[512];
	snprintf(core_path, sizeof(core_path), "%s/%s_libretro.so", cores_dir, core);
	// Read it in the background: a plain read is what actually populates the page cache, and doing
	// it inline would stall the UI for the very time we are trying to hide.
	char cmd[640];
	snprintf(cmd, sizeof(cmd), "(cat '%s' > /dev/null 2>&1 &) &", core_path);
	if (exists(core_path)) system(cmd);
}
static void queueNext(char* cmd) {
	LOG_info("cmd: %s\n", cmd);
	// NOTE: no transition frame here on purpose. This briefly cleared the panel (and before that
	// printed "Loading") to prove the button had registered, which was right when a launch cost
	// over a second. Removing the real cost changed the answer: the launcher is now ~57ms and a
	// game arrives in roughly half a second, so blanking the screen IS the artifact -- it reads as
	// a flash between two frames that would otherwise follow each other closely (Dan 2026-08-10).
	// Leave the menu on screen; the game's first frame replaces it.
	putFile("/tmp/next", cmd);
	zero_trace("ui.next_queued");
	// the selection belongs to this menu process; the next one writes its own on its first draw
	if (zero_trace_on()) unlink("/tmp/zero-trace-sel");
	quit = 1;
}

// Wrap a string in single quotes for /bin/sh, rewriting each embedded apostrophe as '\''.
// Writes to a SEPARATE destination and returns 0 rather than overrunning it.
//
// This replaces an in-place expansion that could corrupt the stack. The old escapeSingleQuotes()
// grew the string where it sat — one apostrophe became four characters, shifting the tail RIGHT —
// inside a fixed char[256] path buffer that knew nothing about the growth. The result was then
// sprintf'd as "'%s' '%s'" into ANOTHER char[256], so two long paths overflowed it on their own,
// apostrophes or not. Both are reachable from ordinary ROM names: a deep folder plus something
// like "Tony Hawk's Pro Skater (USA).bin" is a long path that also contains apostrophes.
//
// Callers MUST check the return value. Refusing to launch is the correct failure here — the
// alternative is a corrupted command string, or smashed stack, at the moment we hand control off.
static int shellQuote(const char* in, char* out, size_t out_sz) {
	size_t o = 0;
	if (out_sz < 3) return 0;
	out[o++] = '\'';
	for (const char* p = in; *p; p++) {
		if (*p == '\'') {
			// close quote, escaped literal apostrophe, reopen quote
			if (o + 4 + 1 > out_sz) return 0;
			out[o++] = '\''; out[o++] = '\\'; out[o++] = '\''; out[o++] = '\'';
		}
		else {
			if (o + 1 + 1 > out_sz) return 0;
			out[o++] = *p;
		}
	}
	if (o + 1 + 1 > out_sz) return 0;
	out[o++] = '\'';
	out[o] = '\0';
	return 1;
}

// Worst case: every character of a MAX_PATH path is an apostrophe (4x) plus the two wrapping
// quotes. Sized so shellQuote never fails on any path that fits the char[MAX_PATH] buffers used here.
#define QUOTED_MAX ((MAX_PATH-1) * 4 + 3)
#define CMD_MAX    (QUOTED_MAX * 2 + 2)

///////////////////////////////////////

static void readyResumePath(char* rom_path, int type) {
	char* tmp;
	can_resume = 0;
	char path[MAX_PATH];
	snprintf(path, sizeof(path), "%s", rom_path);
	
	if (!prefixMatch(ROMS_PATH, path)) return;
	
	char auto_path[MAX_PATH];
	if (type==ENTRY_DIR) {
		if (!hasCue(path, auto_path)) { // no cue?
			if (!suffixMatch(".cue", auto_path)) return; // (the cue path didn't fit, so neither does the m3u's)
			tmp = strrchr(auto_path, '.') + 1; // extension
			strcpy(tmp, "m3u"); // replace with m3u
			if (!exists(auto_path)) return; // no m3u
		}
		strcpy(path, auto_path); // cue or m3u if one exists
	}
	
	if (!suffixMatch(".m3u", path)) {
		char m3u_path[MAX_PATH];
		if (hasM3u(path, m3u_path)) {
			// change path to m3u path
			strcpy(path, m3u_path);
		}
	}
	
	char emu_name[MAX_PATH];
	getEmuName(path, emu_name);
	
	char* rom_file = strrchr(path, '/') + 1;
	
	if (snprintf(slot_path, sizeof(slot_path), "%s/.minui/%s/%s.txt", SHARED_USERDATA_PATH, emu_name, rom_file) >= (int)sizeof(slot_path)) return; // /.userdata/.minui/<EMU>/<romname>.ext.txt
	
	can_resume = exists(slot_path);
}
static void readyResume(Entry* entry) {
	readyResumePath(entry->path, entry->type);
}

// Save state picker: hold X on a resumable game to choose which slot to resume (issue #6). Reads the
// same files minarch's Save/Load menu writes: the state is <tag>-<core>/<rom>.st<N> under
// SHARED_USERDATA_PATH (hidden while a <state>.txn marker says a multi-disc save is incomplete) and its
// preview is .minui/<EMU>/<rom>.<N>.bmp, usually a raw core frame (a card that came from another firmware
// can hold a full screen PNG under that name). Left/right to choose, A loads, B goes back. The neighbors
// peek in from the sides, a row of dots shows how many states there are, and the ends do not wrap.
// Opening has to feel instant: the shown preview loads while X is still on its way to a hold, the others
// one per idle pass of the menu loop, and all of them stay scaled in memory until the picker closes.
#define STATE_SLOT_COUNT 8 // minarch's MENU_SLOT_COUNT
#define RESUME_HOLD_MS 250 // X held this long opens the picker; a tap still resumes on release
#define PICKER_PRELOAD_MS 100 // X held this long is probably not a tap: start on the shown preview
#define PICKER_RADIUS 4 // the window matches minarch's in-game Save/Load preview
#define PICKER_GAP 8 // between the window and its neighbors
#define PICKER_DOTS_H 6 // the current slot's dot, ASSET_PAGE
static struct {
	int ready; // scanned for the selected game
	int open;
	int slot; // the slot shown
	int has[STATE_SLOT_COUNT];
	int loaded[STATE_SLOT_COUNT]; // preview tried, it may still be NULL
	char base[MAX_PATH]; // .minui/<EMU>/<rom>, slot_path without ".txt"
	SDL_Surface* previews[STATE_SLOT_COUNT]; // scaled to fit the window
	time_t mtime[STATE_SLOT_COUNT]; // when the state was saved, 0 when that cannot be shown
	SDL_Surface* labels[STATE_SLOT_COUNT]; // its age as text, drawn once
	int mixed; // the saved frames differ in size (PS1 switches video modes): scale them all smoothly to one size
	int mix_aw, mix_h; // that one size's shape: the first saved frame's display width and height
} picker;

static void Picker_close(void) {
	for (int i=0; i<STATE_SLOT_COUNT; i++) {
		if (picker.previews[i]) SDL_FreeSurface(picker.previews[i]);
		if (picker.labels[i]) SDL_FreeSurface(picker.labels[i]);
	}
	memset(&picker, 0, sizeof(picker));
}
static SDL_Rect Picker_content(SDL_Surface* s) { // the opaque part: a full screen PNG from another firmware has clear bars around the game
	SDL_Rect r = {0,0,s->w,s->h};
	if (s->format->BytesPerPixel!=4 || !s->format->Amask) return r;
	uint32_t a = s->format->Amask;
	int top = -1, bottom = 0, left = s->w, right = 0;
	for (int y=0; y<s->h; y++) {
		uint32_t* row = (uint32_t*)((uint8_t*)s->pixels + y * s->pitch);
		int x = 0;
		while (x<left && !(row[x]&a)) x++; // only as far as the edge found so far
		int opaque = x<left || (x<s->w && (row[x]&a)); // stopped on an opaque pixel
		if (x<left) left = x;
		x = s->w - 1;
		while (x>=right && !(row[x]&a)) x--;
		if (x>=right) { right = x + 1; opaque = 1; }
		if (!opaque && left<s->w && right>left) { // both scans stopped at the edges found so far: look between them
			for (x=left; x<right && !opaque; x++) opaque = (row[x]&a)!=0;
		}
		if (opaque) { if (top<0) top = y; bottom = y + 1; }
	}
	if (top<0) return r; // all clear: keep the whole frame
	return (SDL_Rect){left,top,right-left,bottom-top};
}
// Taps for one axis of a smooth scale, src_n pixels to dst_n: an area average when shrinking (each output
// pixel covers several source pixels) and a two-tap blend when enlarging. Weights sum to 256.
#define PICKER_TAPS 17
static int Picker_taps(int src_n, int dst_n, int* first, int* count, int* wt) {
	float scale = (float)src_n / dst_n;
	if (scale > PICKER_TAPS-1) return 0; // a 16x shrink covers a 4K screenshot
	for (int i=0; i<dst_n; i++) {
		float w[PICKER_TAPS] = {0};
		int j0, n;
		if (scale <= 1) {
			float c = (i + 0.5f) * scale - 0.5f;
			if (c < 0) c = 0;
			j0 = (int)c;
			float f = c - j0;
			if (j0 >= src_n-1) { j0 = src_n-1; f = 0; }
			n = f>0 ? 2 : 1;
			w[0] = 1 - f; w[1] = f;
		}
		else {
			float x0 = i * scale, x1 = (i + 1) * scale;
			j0 = (int)x0;
			n = 0;
			for (int j=j0; j<x1 && j<src_n && n<PICKER_TAPS; j++, n++) {
				float a = j < x0 ? x0 : j, b = j+1 > x1 ? x1 : j+1;
				w[n] = b - a;
			}
		}
		float sum = 0, acc = 0;
		for (int t=0; t<n; t++) sum += w[t];
		int prev = 0; // round the running total, not each weight: the weights then sum to 256 and none goes negative
		for (int t=0; t<n; t++) {
			acc += w[t];
			int cum = t==n-1 ? 256 : (int)(acc / sum * 256 + 0.5f);
			if (cum > 256) cum = 256;
			wt[i*PICKER_TAPS+t] = cum - prev;
			prev = cum;
		}
		first[i] = j0;
		count[i] = n;
	}
	return 1;
}
static int Picker_smoothScale(SDL_Surface* src, SDL_Rect c, SDL_Surface* dst) { // both ARGB8888; 0 on failure
	int w = dst->w, h = dst->h;
	int* xf = malloc(sizeof(int) * (w + h) * (2 + PICKER_TAPS));
	uint32_t* tmp = malloc(sizeof(uint32_t) * w * c.h);
	if (!xf || !tmp) { free(xf); free(tmp); return 0; }
	int *xc = xf + w, *xw = xc + w, *yf = xw + w*PICKER_TAPS, *yc = yf + h, *yw = yc + h;
	if (!Picker_taps(c.w, w, xf, xc, xw) || !Picker_taps(c.h, h, yf, yc, yw)) { free(xf); free(tmp); return 0; }
	for (int y=0; y<c.h; y++) { // across, into tmp
		uint32_t* s = (uint32_t*)((uint8_t*)src->pixels + (c.y + y) * src->pitch) + c.x;
		for (int x=0; x<w; x++) {
			uint32_t r=0, g=0, b=0;
			for (int t=0; t<xc[x]; t++) {
				uint32_t p = s[xf[x]+t], k = xw[x*PICKER_TAPS+t];
				r += (p>>16 & 0xff) * k; g += (p>>8 & 0xff) * k; b += (p & 0xff) * k;
			}
			tmp[y*w+x] = 0xff000000 | (r>>8)<<16 | (g>>8)<<8 | (b>>8);
		}
	}
	for (int y=0; y<h; y++) { // down, into dst
		uint32_t* d = (uint32_t*)((uint8_t*)dst->pixels + y * dst->pitch);
		for (int x=0; x<w; x++) {
			uint32_t r=0, g=0, b=0;
			for (int t=0; t<yc[y]; t++) {
				uint32_t p = tmp[(yf[y]+t)*w+x], k = yw[y*PICKER_TAPS+t];
				r += (p>>16 & 0xff) * k; g += (p>>8 & 0xff) * k; b += (p & 0xff) * k;
			}
			d[x] = 0xff000000 | (r>>8)<<16 | (g>>8)<<8 | (b>>8);
		}
	}
	free(xf);
	free(tmp);
	return 1;
}
static void Picker_pixelAspect(const char* path, int* xp, int* yp) { // minarch's biX/YPelsPerMeter, 0 if unset
	uint8_t h[46];
	FILE* f = fopen(path, "rb");
	if (!f) return;
	if (fread(h, 1, sizeof(h), f)==sizeof(h) && h[0]=='B' && h[1]=='M' && h[14]>=40) { // not an old 12-byte OS/2 header
		*xp = (int32_t)(h[38] | h[39]<<8 | h[40]<<16 | (uint32_t)h[41]<<24);
		*yp = (int32_t)(h[42] | h[43]<<8 | h[44]<<16 | (uint32_t)h[45]<<24);
	}
	fclose(f);
}
#define PICKER_MAX_FRAME 4096
static int Picker_aspectWidth(const char* path, int cw, int ch) { // the frame's display width in rows of ch; 0 if it cannot be shown
	// minarch records the core's aspect in the BMP header. A preview saved before it did is guessed: a frame
	// 256 or more wide is a TV console (NES/SNES 256x224, Genesis 320x224, PS1 512x240) shown at 4:3, and a
	// narrower one is a handheld (GB, GBA, Game Gear, NGP, PICO-8) whose pixels are square.
	if (cw<=0 || ch<=0 || cw>PICKER_MAX_FRAME || ch>PICKER_MAX_FRAME) return 0;
	int xp = 0, yp = 0, aw;
	Picker_pixelAspect(path, &xp, &yp);
	if (xp>0 && yp>0 && xp<=(int64_t)yp*4 && yp<=(int64_t)xp*4) aw = (int)((int64_t)cw * yp / xp);
	else aw = cw >= 256 ? ch * 4 / 3 : cw;
	// Only rounding error snaps to square (or double-width) pixels so the frame can scale by a whole number.
	// Every real shape is kept, as the game shows it: NES 8:7 is 14% off square, and drawing it square made
	// the preview visibly narrower than the same frame in the in-game Load.
	if (abs(aw - cw) * 100 < aw * 3) aw = cw;
	else if (abs(aw - cw/2) * 100 < aw * 3) aw = cw / 2;
	return aw>0 ? aw : 0;
}
static void Picker_maxSize(SDL_Surface* screen, int* max_w, int* max_h) {
	// the room between the top pill and the footer (the window chrome and the age line come off that)
	// and 5/8 of the width, so the neighbors still show
	*max_w = screen->w * 5 / 8;
	*max_h = screen->h - SCALE1(PADDING+PILL_SIZE)*2 - SCALE1(PICKER_RADIUS*3 + PICKER_DOTS_H + 4 + 4) - TTF_FontHeight(font.small);
	if (*max_h > screen->h * 3 / 5) *max_h = screen->h * 3 / 5;
}
static void Picker_fit(SDL_Surface* screen, int aw, int ch, int* w, int* h) { // a frame aw wide (display) and ch tall, fit keeping its shape
	int max_w, max_h;
	Picker_maxSize(screen, &max_w, &max_h);
	*w = max_w;
	*h = (int)((int64_t)max_w * ch / aw);
	if (*h>max_h) { *h = max_h; *w = (int)((int64_t)max_h * aw / ch); }
}
static void Picker_load(int slot, SDL_Surface* screen) {
	if (picker.loaded[slot]) return;
	picker.loaded[slot] = 1;

	char bmp_path[MAX_PATH];
	if (snprintf(bmp_path, sizeof(bmp_path), "%s.%d.bmp", picker.base, slot) >= (int)sizeof(bmp_path)) return;
	if (!exists(bmp_path)) return;
	SDL_Surface* src = IMG_Load(bmp_path);
	if (src && src->format->BytesPerPixel<2) { // indexed: the scaled copy below would have no palette
		SDL_Surface* tmp = SDL_ConvertSurface(src, screen->format, 0);
		SDL_FreeSurface(src);
		src = tmp;
	}
	if (!src) return;
	SDL_Rect c = Picker_content(src);

	int aw = Picker_aspectWidth(bmp_path, c.w, c.h);
	if (!aw) { SDL_FreeSurface(src); return; }
	int half = aw*2 == c.w;
	int max_w, max_h, w, h;
	Picker_maxSize(screen, &max_w, &max_h);
	// frames of different sizes all take the first one's shape, so the window keeps one size as you scroll
	if (picker.mixed) Picker_fit(screen, picker.mix_aw, picker.mix_h, &w, &h);
	else Picker_fit(screen, aw, c.h, &w, &h);
	if (w<1 || h<1) { SDL_FreeSurface(src); return; }
	// A whole-number scale keeps every game pixel the same size. Use it only when it nearly fills the
	// fit (7/8): a smaller crisp frame loses to a smooth one, and PS1 slots in different video modes (320x240
	// at 1x beside 512x240 smoothed) would change size as you scroll. An uneven factor (1.71x for NES on the
	// Brick) copies some pixels once and some twice, which is what made the previews look jagged.
	int k = aw==c.w || half ? MIN(max_w / aw, max_h / c.h) : 0; // any other shape scales unevenly across
	if (half && k%2) k--; // a double-width frame scales its width by k/2
	int crisp = !picker.mixed && k>=1 && k*c.h*8 >= h*7;
	if (crisp) { w = k * aw; h = k * c.h; }
	SDL_Surface* dst = NULL;
	if (crisp) {
		dst = SDL_CreateRGBSurface(0, w, h, src->format->BitsPerPixel,
			src->format->Rmask, src->format->Gmask, src->format->Bmask, src->format->Amask);
		if (dst) { // nearest neighbor at a whole-number scale, then convert: fewer pixels to convert
			int bpp = src->format->BytesPerPixel;
			for (int y=0; y<h; y++) {
				uint8_t* d = (uint8_t*)dst->pixels + y * dst->pitch;
				uint8_t* r = (uint8_t*)src->pixels + (c.y + y * c.h / h) * src->pitch;
				for (int x=0; x<w; x++) memcpy(d + x*bpp, r + (c.x + x * c.w / w) * bpp, bpp);
			}
		}
	}
	else {
		dst = SDL_CreateRGBSurface(0, w, h, 32, 0x00ff0000, 0x0000ff00, 0x000000ff, 0xff000000);
		SDL_Surface* s32 = dst ? SDL_ConvertSurface(src, dst->format, 0) : NULL;
		if (!s32 || !Picker_smoothScale(s32, c, dst)) { if (dst) SDL_FreeSurface(dst); dst = NULL; }
		if (s32) SDL_FreeSurface(s32);
	}
	if (dst) {
		picker.previews[slot] = SDL_ConvertSurface(dst, screen->format, 0);
		SDL_FreeSurface(dst);
	}
	SDL_FreeSurface(src);
}
static int Picker_neighbor(int slot, int dir) { // the next slot that has a state, or -1 at the end
	do slot += dir; while (slot>=0 && slot<STATE_SLOT_COUNT && !picker.has[slot]);
	return slot>=0 && slot<STATE_SLOT_COUNT ? slot : -1;
}
static int Picker_loadNext(SDL_Surface* screen) { // one preview: the shown slot and both neighbors, then the rest nearest
	// first. 2 when the one loaded is on screen, 1 when it is not, 0 when all are loaded
	int shown[3] = {picker.slot, Picker_neighbor(picker.slot, -1), Picker_neighbor(picker.slot, 1)};
	for (int i=0; i<3; i++) {
		if (shown[i]<0 || picker.loaded[shown[i]]) continue;
		Picker_load(shown[i], screen);
		return 2;
	}
	for (int d=2; d<STATE_SLOT_COUNT; d++) {
		for (int dir=-1; dir<=1; dir+=2) {
			int slot = picker.slot + d*dir;
			if (slot<0 || slot>=STATE_SLOT_COUNT || !picker.has[slot] || picker.loaded[slot]) continue;
			Picker_load(slot, screen);
			return 1;
		}
	}
	return 0;
}
static int Picker_frameSize(const char* path, int* w, int* h) { // from the BMP or PNG header, without decoding
	uint8_t b[26];
	FILE* f = fopen(path, "rb");
	if (!f) return 0;
	int n = fread(b, 1, sizeof(b), f);
	fclose(f);
	if (n>=26 && b[0]=='B' && b[1]=='M' && b[14]>=40) { // not an old 12-byte OS/2 header
		*w = (int32_t)(b[18] | b[19]<<8 | b[20]<<16 | (uint32_t)b[21]<<24);
		*h = abs((int32_t)(b[22] | b[23]<<8 | b[24]<<16 | (uint32_t)b[25]<<24)); // negative when top-down
		return 1;
	}
	if (n>=24 && b[0]==0x89 && b[1]=='P' && b[2]=='N' && b[3]=='G') {
		*w = (int)((uint32_t)b[16]<<24 | b[17]<<16 | b[18]<<8 | b[19]);
		*h = (int)((uint32_t)b[20]<<24 | b[21]<<16 | b[22]<<8 | b[23]);
		return 1;
	}
	return 0;
}
static void Picker_scan(Entry* entry) { // find the game's states; picker.slot is -1 when it has none
	Picker_close();
	picker.ready = 1;
	picker.slot = -1;
	char emu_name[MAX_PATH], core[128];
	getEmuName(entry->path, emu_name);
	getCoreName(emu_name, core);
	size_t len = strlen(slot_path);
	if (!core[0] || len<5) return;
	snprintf(picker.base, sizeof(picker.base), "%.*s", (int)len-4, slot_path);
	char* rom_file = strrchr(picker.base, '/') + 1;

	for (int i=0; i<STATE_SLOT_COUNT; i++) {
		char state_path[MAX_PATH], txn_path[MAX_PATH+8];
		snprintf(state_path, sizeof(state_path), "%s/%s-%s/%s.st%d", SHARED_USERDATA_PATH, emu_name, core, rom_file, i);
		snprintf(txn_path, sizeof(txn_path), "%s.txn", state_path);
		picker.has[i] = exists(state_path) && !exists(txn_path);
		struct stat st;
		if (picker.has[i] && stat(state_path, &st)==0) picker.mtime[i] = st.st_mtime;
	}

	// saved frames of different sizes (PS1 320x240 beside 512x240) cannot all scale by a whole number to
	// one size, so they all scale smoothly to it: the window keeps its size as you scroll
	int fw0 = 0, fh0 = 0, aw0 = 0, shaped = 0;
	for (int i=0; i<STATE_SLOT_COUNT; i++) {
		char bmp_path[MAX_PATH];
		int fw, fh;
		if (!picker.has[i] || snprintf(bmp_path, sizeof(bmp_path), "%s.%d.bmp", picker.base, i) >= (int)sizeof(bmp_path)) continue;
		if (!Picker_frameSize(bmp_path, &fw, &fh)) continue;
		int aw = Picker_aspectWidth(bmp_path, fw, fh), xp = 0, yp = 0;
		Picker_pixelAspect(bmp_path, &xp, &yp);
		if (!fw0) { fw0 = fw; fh0 = fh; picker.mix_aw = aw; picker.mix_h = fh; }
		else if (fw!=fw0 || fh!=fh0 || aw!=aw0) picker.mixed = 1;
		// a frame that recorded its shape sets it over one saved before minarch recorded shapes
		if (aw && xp>0 && yp>0 && !shaped) { shaped = 1; picker.mix_aw = aw; picker.mix_h = fh; }
		if (!aw0) aw0 = aw;
	}
	if (!picker.mix_aw) picker.mixed = 0; // the first frame cannot be shown, so it cannot set the shape

	// start on the slot a tap would resume
	int slot = getInt(slot_path);
	if (slot<0 || slot>=STATE_SLOT_COUNT || !picker.has[slot]) slot = Picker_neighbor(-1, 1);
	picker.slot = slot;
}
static void Picker_blankSize(SDL_Surface* screen, int* w, int* h) { // a state without a preview takes the shape of the others
	for (int i=0; i<STATE_SLOT_COUNT; i++) {
		if (!picker.previews[i]) continue;
		*w = picker.previews[i]->w;
		*h = picker.previews[i]->h;
		return;
	}
	if (picker.mixed) { Picker_fit(screen, picker.mix_aw, picker.mix_h, w, h); return; } // the size every preview will have
	*w = screen->w / 2; // none loaded (yet): half the screen
	*h = screen->h / 2;
}
static int Picker_blankShown(void) { // 1 when the window or a neighbor is showing a blank
	int shown[3] = {picker.slot, Picker_neighbor(picker.slot, -1), Picker_neighbor(picker.slot, 1)};
	for (int i=0; i<3; i++) if (shown[i]>=0 && picker.loaded[shown[i]] && !picker.previews[shown[i]]) return 1;
	return 0;
}
static void Picker_drawNeighbor(SDL_Surface* screen, int slot, int x, int cy, int dir) { // x is the edge facing the window, cy its preview's middle
	if (slot<0 || !picker.loaded[slot]) return;
	SDL_Surface* preview = picker.previews[slot];
	if (!preview) { // a state without a preview still shows that it is there
		int w, h;
		Picker_blankSize(screen, &w, &h);
		SDL_FillRect(screen, &(SDL_Rect){dir>0?x:x-w,cy-h/2,w,h}, RGB_DARK_GRAY);
		return;
	}
	SDL_Rect rect = {dir>0?x:x-preview->w,cy-preview->h/2};
	SDL_BlitSurface(preview, NULL, screen, &rect); // leaves the part on screen in rect
	// dim to 3/4 on the RGB565 screen: SDL_SetSurfaceColorMod took 25 ms here on the Miyoo, this takes 1
	for (int y=0; y<rect.h; y++) {
		uint16_t* px = (uint16_t*)((uint8_t*)screen->pixels + (rect.y+y) * screen->pitch) + rect.x;
		for (int i=0; i<rect.w; i++) px[i] = ((px[i]>>1) & 0x7bef) + ((px[i]>>2) & 0x39e7);
	}
}
static SDL_Surface* Picker_label(int slot) { // how long ago the state was saved; NULL when the clock cannot say
	if (picker.labels[slot] || !picker.mtime[slot]) return picker.labels[slot];
	char text[32];
	if (!formatAge(picker.mtime[slot], time(NULL), text, sizeof(text))) { picker.mtime[slot] = 0; return NULL; }
	picker.labels[slot] = TTF_RenderUTF8_Blended(font.small, text, COLOR_WHITE);
	if (!picker.labels[slot]) picker.mtime[slot] = 0;
	return picker.labels[slot];
}
static void Picker_draw(SDL_Surface* screen) {
	// the window hugs the preview, so its white edge has the game's shape and no black bars inside;
	// below the preview is one dot per saved state, as in minarch's in-game Save/Load window
	SDL_Surface* preview = picker.previews[picker.slot];
	int saved = 0;
	for (int i=0; i<STATE_SLOT_COUNT; i++) saved += picker.has[i];
	int bw, bh;
	if (preview) { bw = preview->w; bh = preview->h; }
	else Picker_blankSize(screen, &bw, &bh);
	int r = SCALE1(PICKER_RADIUS);
	int pw = (MAX(bw, SCALE1(15*saved))) + r*2; // MAX has no outer parentheses
	int ph = bh + SCALE1(PICKER_RADIUS*3 + PICKER_DOTS_H);
	int ox = (screen->w - pw) / 2;
	int oy = (screen->h - ph - SCALE1(4) - TTF_FontHeight(font.small)) / 2; // centered with the age line under it, shown or not
	int cy = oy + r + bh/2;
	Picker_drawNeighbor(screen, Picker_neighbor(picker.slot, -1), ox-SCALE1(PICKER_GAP), cy, -1);
	Picker_drawNeighbor(screen, Picker_neighbor(picker.slot, 1), ox+pw+SCALE1(PICKER_GAP), cy, 1);

	GFX_blitRect(ASSET_STATE_BG, screen, &(SDL_Rect){ox,oy,pw,ph});
	SDL_Surface* label = Picker_label(picker.slot); // under the window, kept clear of the footer pills
	if (label) {
		int ly = oy + ph + SCALE1(4);
		int lmax = screen->h - SCALE1(PADDING + PILL_SIZE) - SCALE1(2) - label->h;
		SDL_BlitSurface(label, NULL, screen, &(SDL_Rect){(screen->w-label->w)/2, MIN(ly, lmax)});
	}
	SDL_Rect box = {ox+(pw-bw)/2,oy+r,bw,bh};
	if (preview) SDL_BlitSurface(preview, NULL, screen, &(SDL_Rect){box.x,box.y});
	else {
		SDL_FillRect(screen, &box, 0);
		if (picker.loaded[picker.slot]) GFX_blitMessage(font.large, "No Preview", screen, &box);
	}
	int dx = ox + (pw - SCALE1(15*saved)) / 2 + SCALE1(15-6)/2; // each dot centered in its 15 wide cell
	int dy = box.y + bh + r;
	for (int i=0, n=0; i<STATE_SLOT_COUNT; i++) {
		if (!picker.has[i]) continue;
		if (i==picker.slot) GFX_blitAsset(ASSET_PAGE, NULL, screen, &(SDL_Rect){dx+SCALE1(n*15),dy});
		else GFX_blitAsset(ASSET_DOT, NULL, screen, &(SDL_Rect){dx+SCALE1(n*15+2),dy+SCALE1(2)});
		n++;
	}
	GFX_blitButtonGroup((char*[]){ "B","BACK", "A","LOAD", NULL }, 1, screen, 1);
}

static void saveLast(char* path);
static void loadLast(void);

static int autoResume(void) {
	// NOTE: bypasses recents

	if (!exists(AUTO_RESUME_PATH)) return 0;
	
	char path[256];
	getFile(AUTO_RESUME_PATH, path, 256);
	unlink(AUTO_RESUME_PATH);
	sync();
	
	// make sure rom still exists
	char sd_path[MAX_PATH];
	sprintf(sd_path, "%s%s", SDCARD_PATH, path);
	if (!exists(sd_path)) return 0;
	
	// make sure emu still exists
	char emu_name[MAX_PATH];
	getEmuName(sd_path, emu_name);
	
	char emu_path[MAX_PATH];
	getEmuPath(emu_name, emu_path);
	
	if (!exists(emu_path)) return 0;
	
	// putFile(LAST_PATH, FAUX_RECENT_PATH); // saveLast() will crash here because top is NULL
	
	char q_emu[QUOTED_MAX], q_rom[QUOTED_MAX];
	if (!shellQuote(emu_path, q_emu, sizeof(q_emu)) || !shellQuote(sd_path, q_rom, sizeof(q_rom))) {
		LOG_info("autoResume: path too long to quote, refusing to launch: %s\n", sd_path);
		return 0;
	}
	char cmd[CMD_MAX];
	snprintf(cmd, sizeof(cmd), "%s %s", q_emu, q_rom);
	putInt(RESUME_SLOT_PATH, AUTO_RESUME_SLOT);
	queueNext(cmd);
	return 1;
}

static void openPak(char* path) {
	if (prefixMatch(ROMS_PATH, path)) {
		addRecent(path, NULL);
	}
	saveLast(path);

	// Quote the FULL launcher path, not the directory with "/launch.sh" appended outside the
	// quotes — otherwise the suffix sits outside the escaping the rest of the path relies on.
	char full[512];
	snprintf(full, sizeof(full), "%s/launch.sh", path);
	char cmd[QUOTED_MAX];
	if (!shellQuote(full, cmd, sizeof(cmd))) {
		LOG_info("openPak: path too long to quote, refusing to launch: %s\n", path);
		return;
	}
	queueNext(cmd);
}
static void openRom(char* path, char* last) {
	LOG_info("openRom(%s,%s)\n", path, last);
	
	char sd_path[MAX_PATH];
	strcpy(sd_path, path);
	
	char m3u_path[MAX_PATH];
	int has_m3u = hasM3u(sd_path, m3u_path);
	
	char recent_path[MAX_PATH];
	strcpy(recent_path, has_m3u ? m3u_path : sd_path);
	
	if (has_m3u && suffixMatch(".m3u", sd_path)) {
		getFirstDisc(m3u_path, sd_path);
	}

	char emu_name[MAX_PATH];
	getEmuName(sd_path, emu_name);
	
	if (should_resume) {
		char slot[16];
		if (resume_slot>=0) { // the picker's choice becomes the game's current slot, as the in-game Load does
			snprintf(slot, sizeof(slot), "%d", resume_slot);
			putFile(slot_path, slot);
			resume_slot = -1;
		}
		else getFile(slot_path, slot, 16);
		putFile(RESUME_SLOT_PATH, slot);
		should_resume = 0;

		if (has_m3u) {
			char* rom_file = strrchr(m3u_path, '/') + 1;
			
			// get disc for state
			char disc_path_path[MAX_PATH];
			snprintf(disc_path_path, sizeof(disc_path_path), "%s/.minui/%s/%s.%s.txt", SHARED_USERDATA_PATH, emu_name, rom_file, slot); // /.userdata/arm-480/.minui/<EMU>/<romname>.ext.0.txt
			
			if (exists(disc_path_path)) {
				// switch to disc path
				char disc_path[256];
				getFile(disc_path_path, disc_path, 256);
				if (disc_path[0]=='/') strcpy(sd_path, disc_path); // absolute
				else { // relative: in the m3u's folder
					int dir_len = (int)(rom_file - m3u_path);
					snprintf(sd_path, sizeof(sd_path), "%.*s%s", dir_len, m3u_path, disc_path);
				}
			}
		}
	}
	else putInt(RESUME_SLOT_PATH,8); // resume hidden default state
	
	char emu_path[MAX_PATH];
	getEmuPath(emu_name, emu_path);
	
	addRecent(recent_path, recent_alias); // yiiikes
	saveLast(last==NULL ? sd_path : last);

	char q_emu[QUOTED_MAX], q_rom[QUOTED_MAX];
	if (!shellQuote(emu_path, q_emu, sizeof(q_emu)) || !shellQuote(sd_path, q_rom, sizeof(q_rom))) {
		LOG_info("openRom: path too long to quote, refusing to launch: %s\n", sd_path);
		return;
	}
	char cmd[CMD_MAX];
	snprintf(cmd, sizeof(cmd), "%s %s", q_emu, q_rom);
	queueNext(cmd);
}
static void openDirectory(char* path, int auto_launch) {
	{ // warm this system's core while the user browses (see prefetchCore)
		char emu_tag[MAX_PATH]; getEmuName(path, emu_tag);
		if (emu_tag[0]) prefetchCore(emu_tag);
	}
	char auto_path[MAX_PATH];
	if (hasCue(path, auto_path) && auto_launch) {
		openRom(auto_path, path);
		return;
	}
	
	char m3u_path[MAX_PATH];
	strcpy(m3u_path, auto_path);
	char* tmp = strrchr(m3u_path, '.') + 1; // extension
	if (suffixMatch(".cue", m3u_path)) strcpy(tmp, "m3u"); // replace with m3u
	else m3u_path[0] = '\0'; // (the cue path didn't fit, so neither does the m3u's)
	if (m3u_path[0] && exists(m3u_path) && auto_launch) {
		auto_path[0] = '\0';
		if (getFirstDisc(m3u_path, auto_path)) {
			openRom(auto_path, path);
			return;
		}
		// TODO: doesn't handle empty m3u files
	}
	
	// nothing launched (a folder without a playable first disc, or a plain browse): a resume armed for it ends here
	should_resume = 0;
	resume_slot = -1;

	int selected = 0;
	int start = selected;
	int end = 0;
	if (top && top->entries->count>0) {
		if (restore_depth==stack->count && top->selected==restore_relative) {
			selected = restore_selected;
			start = restore_start;
			end = restore_end;
		}
	}
	
	top = Directory_new(path, selected);
	top->start = start;
	top->end = end ? end : ((top->entries->count<row_count) ? top->entries->count : row_count);

	Array_push(stack, top);
}
static void closeDirectory(void) {
	restore_selected = top->selected;
	restore_start = top->start;
	restore_end = top->end;
	DirectoryArray_pop(stack);
	restore_depth = stack->count;
	top = stack->items[stack->count-1];
	restore_relative = top->selected;
}

static void Entry_open(Entry* self) {
	if (self->type!=ENTRY_DIR) zero_trace("ui.open"); // the launch press, before recents/last-path writes
	recent_alias = self->name;  // yiiikes
	if (self->type==ENTRY_ROM) {
		char *last = NULL;
		if (prefixMatch(COLLECTIONS_PATH, top->path)) {
			char* tmp;
			tmp = strrchr(self->path, '/');
			char* filename = tmp ? tmp+1 : self->path;
			
			char last_path[MAX_PATH];
			snprintf(last_path, sizeof(last_path), "%s/%s", top->path, filename);
			last = last_path;
		}
		openRom(self->path, last);
	}
	else if (self->type==ENTRY_PAK) {
		openPak(self->path);
	}
	else if (self->type==ENTRY_DIR) {
		openDirectory(self->path, 1);
	}
}

///////////////////////////////////////

static void saveLast(char* path) {
	// special case for recently played, and for Favorites (Dan, 2026-09-16: quitting a game opened
	// from Favorites returns to Favorites, exactly like Recents)
	if (exactMatch(top->path, FAUX_RECENT_PATH) || exactMatch(top->path, FAUX_FAVORITE_PATH)) {
		// NOTE: that we don't have to save the file because
		// your most recently played game will always be at
		// the top which is also the default selection
		path = top->path;
	}
	putFile(LAST_PATH, path);
}
static void loadLast(void) { // call after loading root directory
	if (!exists(LAST_PATH)) return;

	char last_path[256];
	getFile(LAST_PATH, last_path, 256);
	
	char full_path[256];
	strcpy(full_path, last_path);
	
	char* tmp;
	char filename[256];
	tmp = strrchr(last_path, '/');
	if (tmp) strcpy(filename, tmp);
	
	Array* last = Array_new();
	while (!exactMatch(last_path, SDCARD_PATH)) {
		Array_push(last, strdup(last_path));
		
		char* slash = strrchr(last_path, '/');
		last_path[(slash-last_path)] = '\0';
	}
	
	while (last->count>0) {
		char* path = Array_pop(last);
		if (!exactMatch(path, ROMS_PATH)) { // romsDir is effectively root as far as restoring state after a game
			char collated_path[256];
			collated_path[0] = '\0';
			if (suffixMatch(")", path) && isConsoleDir(path)) {
				strcpy(collated_path, path);
				tmp = strrchr(collated_path, '(');
				if (tmp) tmp[1] = '\0'; // 1 because we want to keep the opening parenthesis to avoid collating "Game Boy Color" and "Game Boy Advance" into "Game Boy"
			}
			
			for (int i=0; i<top->entries->count; i++) {
				Entry* entry = top->entries->items[i];
			
				// NOTE: strlen() is required for collated_path, '\0' wasn't reading as NULL for some reason
				if (exactMatch(entry->path, path) || (strlen(collated_path) && prefixMatch(collated_path, entry->path)) || (prefixMatch(COLLECTIONS_PATH, full_path) && suffixMatch(filename, entry->path))) {
					top->selected = i;
					if (i>=top->end) {
						top->start = i;
						top->end = top->start + row_count;
						if (top->end>top->entries->count) {
							top->end = top->entries->count;
							top->start = top->end - row_count;
						}
					}
					if (last->count==0 && !exactMatch(entry->path, FAUX_RECENT_PATH) && !exactMatch(entry->path, FAUX_FAVORITE_PATH) && !(!exactMatch(entry->path, COLLECTIONS_PATH) && prefixMatch(COLLECTIONS_PATH, entry->path))) break; // don't show contents of auto-launch dirs (the faux lists ARE the destination)
				
					if (entry->type==ENTRY_DIR) {
						openDirectory(entry->path, 0);
						break;
					}
				}
			}
		}
		free(path); // we took ownership when we popped it
	}
	
	StringArray_free(last);
}

///////////////////////////////////////

static void Menu_init(void) {
	stack = Array_new(); // array of open Directories
	recents = Array_new();

	openDirectory(SDCARD_PATH, 0);
	loadLast(); // restore state when available
}
static void Menu_quit(void) {
	RecentArray_free(recents);
	DirectoryArray_free(stack);
}

///////////////////////////////////////

// blend c over one pixel by a/16 (16 = opaque); 16- and 32-bit surfaces
static void blend_px(SDL_Surface* dst, int x, int y, SDL_Color c, int a) {
	if (a <= 0 || x < 0 || y < 0 || x >= dst->w || y >= dst->h) return;
	int bpp = dst->format->BytesPerPixel;
	if (bpp != 2 && bpp != 4) { // other depths: no blend, just the pixels at least half covered
		if (a >= 8) SDL_FillRect(dst, &(SDL_Rect){x, y, 1, 1}, SDL_MapRGB(dst->format, c.r, c.g, c.b));
		return;
	}
	Uint8* p = (Uint8*)dst->pixels + y * dst->pitch + x * bpp;
	Uint32 v = bpp == 2 ? *(Uint16*)p : *(Uint32*)p;
	Uint8 r, g, b;
	SDL_GetRGB(v, dst->format, &r, &g, &b);
	v = SDL_MapRGB(dst->format, r + (c.r - r) * a / 16, g + (c.g - g) * a / 16, b + (c.b - b) * a / 16);
	if (bpp == 2) *(Uint16*)p = v;
	else *(Uint32*)p = v;
}

// filled rounded rectangle with anti-aliased corners: solid spans, then each corner pixel blended by how much
// of it (4x4 samples) lies inside the corner circle. The per-row-span version stepped visibly on the panel
// (Dan 2026-11-03).
static void fill_rrect(SDL_Surface* dst, int x, int y, int w, int h, int r, SDL_Color c) {
	if (r > h/2) r = h/2;
	if (r > w/2) r = w/2;
	if (r < 0) r = 0;
	uint32_t full = SDL_MapRGB(dst->format, c.r, c.g, c.b);
	SDL_FillRect(dst, &(SDL_Rect){x, y+r, w, h-2*r}, full);
	SDL_FillRect(dst, &(SDL_Rect){x+r, y, w-2*r, r}, full);
	SDL_FillRect(dst, &(SDL_Rect){x+r, y+h-r, w-2*r, r}, full);
	if (SDL_MUSTLOCK(dst)) SDL_LockSurface(dst);
	for (int j=0; j<r; j++) {
		for (int i=0; i<r; i++) {
			int a = 0; // samples inside the circle centered on the corner square's inner corner
			for (int sj=0; sj<4; sj++) for (int si=0; si<4; si++) {
				float dx = r - (i + (si + 0.5f) / 4), dy = r - (j + (sj + 0.5f) / 4);
				if (dx*dx + dy*dy <= (float)r*r) a++;
			}
			blend_px(dst, x+i, y+j, c, a);
			blend_px(dst, x+w-1-i, y+j, c, a);
			blend_px(dst, x+i, y+h-1-j, c, a);
			blend_px(dst, x+w-1-i, y+h-1-j, c, a);
		}
	}
	if (SDL_MUSTLOCK(dst)) SDL_UnlockSurface(dst);
}

// Charging screen: while idle on the charger the menu would otherwise stay lit for the
// whole charge (autosleep is disabled while charging). Instead: near-dark screen, big
// battery percentage, refreshed once a minute. Any button (or unplugging) returns.
static void ChargingScreen(SDL_Surface* screen) {
#ifdef FKEYS_PID_PATH
	unlink(FKEYS_PID_PATH); // keymon must not step under us: any press here exits and restores brightness
#endif
	int old_brightness = GetBrightness();
	SetBrightness(old_brightness < 0 ? old_brightness : 0); // dim, never brighter than a night step; restored on exit
	uint32_t rendered_at = 0;
	uint32_t entered_at = SDL_GetTicks();
	while (PWR_isCharging()) {
		PAD_poll();
		// NOTE: this loop CONSUMES the button down-edge. PWR_update's manual-sleep test requires
		// having seen POWER go down, so leaving through here used to swallow it and the user had to
		// press POWER twice to sleep. Hand the press back by re-arming the sleep request.
		//
		// On the RELEASE, though, never the press. PLAT_shouldWake wakes on POWER key-UP
		// (api.c, SDL_KEYUP/SDL_JOYBUTTONUP), so requesting sleep while the button is still held
		// means PWR_sleep starts, and the release of that very same press wakes it straight back
		// up. PWR_update's own manual-sleep test keys on `power_released` for exactly this reason.
		// So: swallow the POWER press, then act on its release.
		if (PAD_justReleased(BTN_POWER)) { PWR_requestSleep(); break; }
		// Held: wait for the release above. Delay explicitly — the loop's own SDL_Delay is at the
		// BOTTOM, so a bare `continue` would spin hot for as long as the button is down.
		if (PAD_isPressed(BTN_POWER)) { SDL_Delay(100); continue; }
		if (PAD_anyJustPressed()) break;
		uint32_t now = SDL_GetTicks();
		// after 5 minutes of showing the charge state, hand the device to sleep: charging
		// continues (cooler, and the charger can actually terminate -> green LED); any
		// button wakes back to the menu, and idling there returns here.
		if (now-entered_at >= 300000) { PWR_requestSleep(); break; }
		if (!rendered_at || now-rendered_at>=60000) {
			// The platform answers this. This function used to read axp2202 sysfs paths DIRECTLY
			// — tg5040 hardware detail sitting in shared menu code — so it was correct on the
			// Brick and rendered "..." on every other device. -1 means "no reading available".
			int pct = PLAT_getChargePercent();
			GFX_clear(screen);
			char msg[16];
			if (pct>=0) snprintf(msg, sizeof(msg), "%d%%", pct);
			else snprintf(msg, sizeof(msg), "...");

			// rounded battery (reference: iOS-style): outline ring + rounded nub +
			// proportional rounded fill with a clear gap
			SDL_Color white = COLOR_WHITE, black = COLOR_BLACK;
			int bw = SCALE1(92), bh = SCALE1(44);
			int t  = SCALE1(4);            // stroke
			int r  = bh/5;                 // a touch less rounded
			int bx = (screen->w - bw) / 2;
			int by = (screen->h - bh) / 2 - SCALE1(24);
			fill_rrect(screen, bx, by, bw, bh, r, white);                 // outer
			fill_rrect(screen, bx+t, by+t, bw-2*t, bh-2*t, r-t, black);   // punch the ring
			int nw = SCALE1(5), nh = bh*5/12;
			fill_rrect(screen, bx+bw-SCALE1(1), by+(bh-nh)/2, nw+SCALE1(1), nh, nw/2, white); // nub, attached
			if (pct > 0) {
				int gap = t + SCALE1(3);
				int fw = (bw - 2*gap) * pct / 100;
				int fr = (r-t-SCALE1(1)); if (fr < SCALE1(3)) fr = SCALE1(3);
				if (fw < 2*fr) fw = 2*fr; // keep the fill's corners round at low %
				fill_rrect(screen, bx+gap, by+gap, fw, bh-2*gap, fr, white);
			}
			SDL_Surface* txt = TTF_RenderUTF8_Blended(font.large, msg, COLOR_WHITE);
			if (txt) {
				SDL_BlitSurface(txt, NULL, screen, &(SDL_Rect){(screen->w - txt->w)/2, by + bh + SCALE1(16)});
				SDL_FreeSurface(txt);
			}
			GFX_flip(screen);
			rendered_at = now;
		}
		SDL_Delay(100);
	}
	SetBrightness(old_brightness);
#ifdef FKEYS_PID_PATH
	putInt(FKEYS_PID_PATH, getpid());
#endif
}

int main (int argc, char *argv[]) {
	uint64_t t_ui0 = getMicroseconds();
#define UIMARK(what) do { const char* _e = getenv("ZERO_BOOT_TIMING"); \
		if (_e && _e[0] && _e[0] != '0') LOG_info("ui-timing: %-12s +%llums\n", (what), \
			(unsigned long long)((getMicroseconds()-t_ui0)/1000)); \
		zero_trace("ui." what); \
	} while (0)
	UIMARK("main");
	// OPT-IN boot timing (ZERO_BOOT_TIMING=1). These probes are shared with tg5040 and stdout is
	// redirected to a file on the SD card by MinUI.pak/launch.sh, so shipping them enabled would
	// add SD writes to every launch on the primary platform. Left available, not on.
	const char* bt_env = getenv("ZERO_BOOT_TIMING");
	int boot_timing = (bt_env && bt_env[0] && bt_env[0] != '0');
	if (boot_timing) LOG_info("time from launch to:\n");
	unsigned long main_begin = SDL_GetTicks();
	unsigned long first_draw = 0;
	int menu_presented = 0; // the first menu frame is on screen (and PLAT_menuPresented has run)
	
	if (autoResume()) return 0; // nothing to do
	
	simple_mode = exists(SIMPLE_MODE_PATH);

#ifdef FKEYS_PID_PATH
	putInt(FKEYS_PID_PATH, getpid()); // keymon steps brightness on F1/F2 only while this names us
#endif

	LOG_info("MinUI\n");
	InitSettings();
	UIMARK("settings");
	
	SDL_Surface* screen = GFX_init(MODE_MAIN);
	ui_screen = screen;
	menu_hints = !flagExists(NO_HINTS_PATH);
	picker_mode = flagExists(NO_PICKER_PATH) ? PICKER_OFF : flagExists(PICKER_TAP_PATH) ? PICKER_TAP : PICKER_HOLD;
	row_count = MAIN_ROW_COUNT + !menu_hints;
	UIMARK("gfx_init");
	if (boot_timing) LOG_info("- graphics init: %lu\n", SDL_GetTicks() - main_begin);
	
	PAD_init();
	if (boot_timing) LOG_info("- input init: %lu\n", SDL_GetTicks() - main_begin);
	
	PWR_init();
	PWR_setBrightnessKeys(BTN_BRIGHTNESS_KEYS); // after GFX_init: tg5040 reads the model there
	if (!HAS_POWER_BUTTON && !simple_mode) PWR_disableSleep();
	if (boot_timing) LOG_info("- power init: %lu\n", SDL_GetTicks() - main_begin);
	
	SDL_Surface* version = NULL;
	
	Menu_init();
	if (boot_timing) LOG_info("- menu init: %lu\n", SDL_GetTicks() - main_begin);
	
	UIMARK("pre_scan");
	GFX_setVsync(VSYNC_STRICT);

	PAD_reset();
	int dirty = 1;
	int show_version = 0;
	int show_clear = 0; // 1=confirmation, 2=write error
	int show_setting = 0; // 1=brightness,2=volume
	uint32_t resume_held_at = 0; // when X went down on a resumable game, 0 when not held
	int was_online = PLAT_isOnline();
	
	if (boot_timing) LOG_info("- loop start: %lu\n", SDL_GetTicks() - main_begin);
	while (!quit) {
		GFX_startFrame();
		unsigned long now = SDL_GetTicks();
		
		PAD_poll();

		int selected = top->selected;
		int total = top->entries->count;
		
		PWR_update(&dirty, &show_setting, NULL, NULL);

		// charging screen: 30s of no input while on the charger
		{
			static uint32_t charge_idle_at = 0;
			static uint32_t charge_last_tick = 0;
			uint32_t charge_now = SDL_GetTicks();
			// Restart the idle countdown across a sleep/resume. PWR_update above can sleep for
			// minutes or hours, and SDL_GetTicks advances by the WHOLE sleep — so on wake the idle
			// timer reads as long expired and the charge screen re-opens before the menu is ever
			// drawn. The user then has to press a SECOND time to reach the menu, which is the
			// opposite of this block's contract ("any button wakes back to the menu, and idling
			// there returns here"). Reported on-device 2026-07-31 while charging.
			// The wake press cannot serve as the reset: PAD_anyPressed is level-triggered and wake
			// fires on key-UP, so by the time we get here nothing is held. A gap this large is only
			// ever sleep — a normal menu iteration is tens of milliseconds.
			if (charge_last_tick && charge_now - charge_last_tick > 5000) charge_idle_at = charge_now;
			charge_last_tick = charge_now;
			if (PAD_anyPressed() || !charge_idle_at) charge_idle_at = charge_now;
			if (PWR_isCharging() && charge_now-charge_idle_at>=30000) {
				ChargingScreen(screen);
				charge_idle_at = SDL_GetTicks();
				dirty = 1;
			}
		}

		// menu clock: refresh the header once a minute while enabled (near-zero cost;
		// the menu autosleeps in 30s anyway, so this rarely fires)
		{
			static int clock_last_min = -1;
			time_t clock_time = time(NULL);
			struct tm* clock_tm = localtime(&clock_time);
			if (clock_tm->tm_min != clock_last_min) {
				if (clock_last_min >= 0 && exists(SHOW_CLOCK_PATH)) dirty = 1;
				clock_last_min = clock_tm->tm_min;
			}
		}
		
		int is_online = PLAT_isOnline();
		if (was_online!=is_online) dirty = 1;
		was_online = is_online;
		
		if (picker.open) {
			if (PAD_justPressed(BTN_B) || PAD_tappedMenu(now)) {
				Picker_close();
				dirty = 1;
			}
			else if (PAD_justPressed(BTN_A)) {
				resume_slot = picker.slot;
				should_resume = 1;
				Picker_close();
				Entry_open(top->entries->items[top->selected]);
				dirty = 1;
			}
			else if (PAD_justRepeated(BTN_LEFT) || PAD_justRepeated(BTN_RIGHT)) {
				int slot = Picker_neighbor(picker.slot, PAD_justRepeated(BTN_LEFT) ? -1 : 1);
				if (slot>=0) {
					picker.slot = slot;
					dirty = 1;
				}
			}
			else if (!dirty) { // a press is drawn first, then the loading goes on: what is on screen in one go, the rest one per pass
				int r;
				while ((r = Picker_loadNext(screen))==2) dirty = 1;
				if (r==1 && Picker_blankShown()) dirty = 1; // a blank may now take the shape of the one just loaded
			}
		}
		else if (show_version) {
			if (PAD_justPressed(BTN_B) || PAD_tappedMenu(now)) {
				show_version = 0;
				dirty = 1;
				if (!HAS_POWER_BUTTON && !simple_mode) PWR_disableSleep();
			}
		}
		else if (show_clear) {
			if (PAD_justPressed(BTN_B) || PAD_tappedMenu(now)) {
				show_clear = 0;
				dirty = 1;
			}
			else if (PAD_justPressed(BTN_A)) {
				show_clear = clearRecents() ? 0 : 2;
				total = top->entries->count;
				dirty = 1;
			}
		}
		else if (total>0 && exactMatch(top->path, FAUX_RECENT_PATH)
			&& PAD_justPressed(BTN_Y) && (!show_setting || GetHDMI())) {
			show_clear = 1;
			dirty = 1;
		}
		else {
			if (PAD_tappedMenu(now)) {
				show_version = 1;
				dirty = 1;
				if (!HAS_POWER_BUTTON && !simple_mode) PWR_enableSleep();
			}
			else if (total>0) {
				if (PAD_justRepeated(BTN_UP)) {
					if (selected==0 && !PAD_justPressed(BTN_UP)) {
						// stop at top
					}
					else {
						selected -= 1;
						if (selected<0) {
							selected = total-1;
							int start = total - row_count;
							top->start = (start<0) ? 0 : start;
							top->end = total; 
						}
						else if (selected<top->start) {
							top->start -= 1;
							top->end -= 1;
						}
					}
				}
				else if (PAD_justRepeated(BTN_DOWN)) {
					if (selected==total-1 && !PAD_justPressed(BTN_DOWN)) {
						// stop at bottom
					}
					else {
						selected += 1;
						if (selected>=total) {
							selected = 0;
							top->start = 0;
							top->end = (total<row_count) ? total : row_count;
						}
						else if (selected>=top->end) {
							top->start += 1;
							top->end += 1;
						}
					}
				}
				// a held UP/DOWN owns the list: on a soft d-pad (Miyoo Mini Plus) the thumb also closes
				// LEFT/RIGHT, and a page jump then fights the row step (bottom, top, bottom)
				if (PAD_isPressed(BTN_UP|BTN_DOWN)) {
					// no paging
				}
				else if (PAD_justRepeated(BTN_LEFT)) {
					selected -= row_count;
					if (selected<0) {
						selected = 0;
						top->start = 0;
						top->end = (total<row_count) ? total : row_count;
					}
					else if (selected<top->start) {
						top->start -= row_count;
						if (top->start<0) top->start = 0;
						top->end = top->start + row_count;
					}
				}
				else if (PAD_justRepeated(BTN_RIGHT)) {
					selected += row_count;
					if (selected>=total) {
						selected = total-1;
						int start = total - row_count;
						top->start = (start<0) ? 0 : start;
						top->end = total;
					}
					else if (selected>=top->end) {
						top->end += row_count;
						if (top->end>total) top->end = total;
						top->start = top->end - row_count;
					}
				}
			}

			// hide-tools escape hatch: SELECT+START (either order) at the root opens Tools even when
			// hidden by hide-tools.txt. Was L1+R1+SELECT; moved 2026-09-15 so the shoulder chord can
			// go to Favorites' Focus Mode (a persistent, screen-changing toggle deserves the deliberate
			// three-button chord; revealing Tools is harmless if hit by accident). MENU+SELECT was tried
			// first and rejected on-device: api.c shows the brightness HUD whenever the MENU modifier
			// is held 250ms (tg5040/h700/MMP Plus). SELECT and START are plain buttons there; only the
			// original Miyoo Mini uses them as modifiers, where this flashes its HUD briefly (D66).
			if (exactMatch(top->path, SDCARD_PATH) && !simple_mode // simple mode is the lockdown: no hatch (D66)
				&& flagExists(HIDE_TOOLS_PATH)
				&& ((PAD_isPressed(BTN_SELECT) && PAD_justPressed(BTN_START)) || (PAD_isPressed(BTN_START) && PAD_justPressed(BTN_SELECT)))) {
				char* tp = SDCARD_PATH "/Tools/" PLATFORM;
				if (exists(tp)) {
					openDirectory(tp, 0);
					total = top->entries->count;
					selected = 0;
					dirty = 1;
				}
			}

			if (total>0 && PAD_justRepeated(BTN_L1) && !PAD_isPressed(BTN_R1) && !PWR_ignoreSettingInput(BTN_L1, show_setting)) { // previous alpha
				Entry* entry = top->entries->items[selected];
				int i = entry->alpha-1;
				if (i>=0) {
					selected = top->alphas->items[i];
					if (total>row_count) {
						top->start = selected;
						top->end = top->start + row_count;
						if (top->end>total) top->end = total;
						top->start = top->end - row_count;
					}
				}
			}
			else if (total>0 && PAD_justRepeated(BTN_R1) && !PAD_isPressed(BTN_L1) && !PWR_ignoreSettingInput(BTN_R1, show_setting)) { // next alpha
				Entry* entry = top->entries->items[selected];
				int i = entry->alpha+1;
				if (i<top->alphas->count) {
					selected = top->alphas->items[i];
					if (total>row_count) {
						top->start = selected;
						top->end = top->start + row_count;
						if (top->end>total) top->end = total;
						top->start = top->end - row_count;
					}
				}
			}
	
			if (selected!=top->selected) {
				top->selected = selected;
				resume_held_at = 0; // a press belongs to the game it started on
				Picker_close();
				dirty = 1;
			}
	
			if (dirty && total>0) readyResume(top->entries->items[top->selected]);

			// X resumes on release, so telling a hold from a tap costs a tap nothing. A press only
			// counts when it started here, so one that began in the picker resumes nothing.
			// Settings > Quick Load Menu: Off resumes on the press, Tap opens the picker on it (nothing saved: resumes)
			if (total>0 && can_resume && PAD_justPressed(BTN_RESUME) && picker_mode!=PICKER_HOLD) {
				if (picker_mode==PICKER_TAP) {
					Picker_scan(top->entries->items[top->selected]);
					// no hold to hide the loading behind: the window and both neighbors before the first draw
					if (picker.slot>=0) while (Picker_loadNext(screen)==2);
				}
				if (picker_mode==PICKER_TAP && picker.slot>=0) picker.open = 1;
				else {
					Picker_close();
					should_resume = 1;
					Entry_open(top->entries->items[top->selected]);
				}
				dirty = 1;
			}
			else if (total>0 && can_resume && PAD_justPressed(BTN_RESUME)) resume_held_at = now ? now : 1;
			if (!can_resume) resume_held_at = 0;
			if (resume_held_at && PAD_isPressed(BTN_RESUME)) {
				uint32_t held = now - resume_held_at;
				if (held>=PICKER_PRELOAD_MS && !picker.ready) {
					Picker_scan(top->entries->items[top->selected]);
					if (picker.slot>=0) Picker_load(picker.slot, screen);
				}
				else if (held<RESUME_HOLD_MS) { // the neighbors next, one per frame, so they are there when it opens
					if (picker.ready && picker.slot>=0) Picker_loadNext(screen);
				}
				else {
					resume_held_at = 0;
					if (picker.slot>=0) picker.open = 1;
					else { // nothing to pick: resume as a tap would
						Picker_close();
						should_resume = 1;
						Entry_open(top->entries->items[top->selected]);
					}
					dirty = 1;
				}
			}
			else if (total>0 && resume_held_at && PAD_justReleased(BTN_RESUME) && picker.ready && picker.slot>=0
					&& now-resume_held_at>=RESUME_HOLD_MS) { // held long enough, but a slow preview load hid the moment
				resume_held_at = 0;
				picker.open = 1;
				dirty = 1;
			}
			else if (total>0 && resume_held_at && PAD_justReleased(BTN_RESUME)) {
				resume_held_at = 0;
				Picker_close();
				should_resume = 1;
				Entry_open(top->entries->items[top->selected]);
				dirty = 1;
			}
			else if (total>0 && PAD_justPressed(BTN_A)) {
				Entry_open(top->entries->items[top->selected]);
				total = top->entries->count;
				dirty = 1;

				if (total>0) readyResume(top->entries->items[top->selected]);
			}
			else if (PAD_justPressed(BTN_B) && stack->count>1) {
				closeDirectory();
				total = top->entries->count;
				dirty = 1;
				// can_resume = 0;
				if (total>0) readyResume(top->entries->items[top->selected]);
			}
		}
		
		// A game or pak was just queued: leave now instead of drawing one more menu frame nobody sees
		// (the game's first frame replaces this one). Only once the first frame is out: the tg5040 Zero
		// kernel's health check waits for PLAT_menuPresented on that first frame.
		if (quit && menu_presented) break;
		
		if (dirty) {
			// opt-in trace: the selected entry, so a test driver can confirm where it is before it presses A
			if (zero_trace_on() && !quit) putFile("/tmp/zero-trace-sel", total>0 ? ((Entry*)top->entries->items[top->selected])->path : top->path);
			GFX_clear(screen);
			
			int ox;
			int oy;
			
			// simple thumbnail support a thumbnail for a file or folder named NAME.EXT needs a corresponding /.res/NAME.EXT.png 
			// that is no bigger than platform FIXED_HEIGHT x FIXED_HEIGHT
			int had_thumb = 0;
			if (!show_version && !show_clear && !picker.open && total>0) {
				Entry* entry = top->entries->items[top->selected];
				char res_path[MAX_PATH];
				
				char res_root[MAX_PATH];
				strcpy(res_root, entry->path);
				
				char tmp_path[MAX_PATH];
				strcpy(tmp_path, entry->path);
				char* res_name = strrchr(tmp_path, '/') + 1;

				char* tmp = strrchr(res_root, '/');
				tmp[0] = '\0';
				
				sprintf(res_path, "%s/.res/%s.png", res_root, res_name);
				// A disc game is a folder (PS/Game/Game.cue) listed and drawn by the folder's art
				// (PS/.res/Game.png), but Favorites and Recently Played hold the cue or m3u inside it
				// (#15). When that file is named after its folder, fall back to the folder's art.
				if (entry->type==ENTRY_ROM && !exists(res_path)) {
					char* dir_name = strrchr(res_root, '/');
					char* dot = strrchr(res_name, '.');
					size_t stem = dot ? (size_t)(dot - res_name) : strlen(res_name);
					if (dir_name && dir_name > res_root && strlen(dir_name+1)==stem && !strncmp(dir_name+1, res_name, stem)) {
						dir_name[0] = '\0';
						snprintf(res_path, sizeof(res_path), "%s/.res/%s.png", res_root, dir_name+1);
					}
				}
				// NO logging here: this runs on every menu redraw (i.e. every button press), and
				// stdout is redirected to a file ON THE SD CARD by MinUI.pak/launch.sh — so a
				// debug line here is an SD write per keypress, for a path that usually does not
				// even exist. Card wear and I/O for nothing.
				if (exists(res_path)) {
					// IMG_Load returns NULL on a corrupt/unsupported file, and the old code
					// dereferenced it immediately (thumb->w) — a guaranteed crash on any bad PNG.
					SDL_Surface* thumb = IMG_Load(res_path);
					if (thumb) {
						had_thumb = 1;
						ox = MAX(FIXED_WIDTH - FIXED_HEIGHT, (FIXED_WIDTH - thumb->w));
						oy = (FIXED_HEIGHT - thumb->h) / 2;
						SDL_BlitSurface(thumb, NULL, screen, &(SDL_Rect){ox,oy});
						SDL_FreeSurface(thumb);
					}
					else LOG_info("thumbnail: IMG_Load failed for %s: %s\n", res_path, IMG_GetError());
				}
			}
			
			int ow = GFX_blitHardwareGroup(screen, show_setting);

			if (picker.open) Picker_draw(screen);
			else if (show_clear) {
				char* message = show_clear==1 ? "Clear Recently Played?\nGames and saves will stay."
					: "Couldn't clear history.\nPlease check your SD card.";
				GFX_blitMessage(font.large, message, screen, &(SDL_Rect){
					0,0,screen->w,screen->h-SCALE1(PADDING + PILL_SIZE + PADDING)});
				GFX_blitButtonGroup((char*[]){ "B","CANCEL", NULL }, 0, screen, 0);
				GFX_blitButtonGroup((char*[]){ "A",show_clear==1 ? "CLEAR" : "RETRY", NULL }, 0, screen, 1);
			}
			else if (show_version) {
				if (!version) {
					char release[256] = {0};
					getFile(ROOT_SYSTEM_PATH "/version.txt", release, 256);

					char *commit;
					// version.txt is "release\ncommit\n". A MISSING or malformed file (no newline)
					// made strrchr return NULL and the next deref crashed minui — pressing MENU on
					// the home screen looked like a no-op because minui died + respawned (h700, no
					// version.txt shipped, 2026-08-06). Guard every strrchr/strchr.
					char* nl = strrchr(release, '\n'); // trailing newline
					if (!nl) { strcpy(release, "unknown\n?\n"); nl = strrchr(release, '\n'); }
					nl[0] = '\0';                      // strip the trailing newline
					char* mid = strrchr(release, '\n');// the newline between release and commit
					commit = mid ? mid + 1 : "?";      // commit = the second line
					if (mid) mid[0] = '\0';            // strip -> release = the first line
					
					// TODO: not sure if I want bare PLAT_* calls here
					char* extra_key = "Model";
					char* extra_val = PLAT_getModel(); 
					
					SDL_Surface* fw_key_txt = TTF_RenderUTF8_Blended(font.large, "Firmware", COLOR_DARK_TEXT);
					SDL_Surface* fw_val_txt = TTF_RenderUTF8_Blended(font.large, "MinUI Zero", COLOR_WHITE);
					SDL_Surface* release_txt = TTF_RenderUTF8_Blended(font.large, "Release", COLOR_DARK_TEXT);
					SDL_Surface* version_txt = TTF_RenderUTF8_Blended(font.large, release, COLOR_WHITE);
					SDL_Surface* commit_txt = TTF_RenderUTF8_Blended(font.large, "Commit", COLOR_DARK_TEXT);
					SDL_Surface* hash_txt = TTF_RenderUTF8_Blended(font.large, commit, COLOR_WHITE);
					
					SDL_Surface* key_txt = TTF_RenderUTF8_Blended(font.large, extra_key, COLOR_DARK_TEXT);
					SDL_Surface* val_txt = TTF_RenderUTF8_Blended(font.large, extra_val, COLOR_WHITE);
					
					int l_width = 0;
					int r_width = 0;
					
					if (fw_key_txt->w>l_width) l_width = fw_key_txt->w;
					if (release_txt->w>l_width) l_width = release_txt->w;
					if (commit_txt->w>l_width) l_width = commit_txt->w;
					if (key_txt->w>l_width) l_width = commit_txt->w;

					if (fw_val_txt->w>r_width) r_width = fw_val_txt->w;
					if (version_txt->w>r_width) r_width = version_txt->w;
					if (hash_txt->w>r_width) r_width = hash_txt->w;
					if (val_txt->w>r_width) r_width = val_txt->w;
					
					#define VERSION_LINE_HEIGHT 24
					int x = l_width + SCALE1(8);
					int w = x + r_width;
					int h = SCALE1(VERSION_LINE_HEIGHT*5);
					version = SDL_CreateRGBSurface(0,w,h,16,0,0,0,0);
					
					SDL_BlitSurface(fw_key_txt, NULL, version, &(SDL_Rect){0, 0});
					SDL_BlitSurface(fw_val_txt, NULL, version, &(SDL_Rect){x, 0});
					SDL_BlitSurface(release_txt, NULL, version, &(SDL_Rect){0,SCALE1(VERSION_LINE_HEIGHT)});
					SDL_BlitSurface(version_txt, NULL, version, &(SDL_Rect){x,SCALE1(VERSION_LINE_HEIGHT)});
					SDL_BlitSurface(commit_txt, NULL, version, &(SDL_Rect){0,SCALE1(VERSION_LINE_HEIGHT*2)});
					SDL_BlitSurface(hash_txt, NULL, version, &(SDL_Rect){x,SCALE1(VERSION_LINE_HEIGHT*2)});
					
					SDL_BlitSurface(key_txt, NULL, version, &(SDL_Rect){0,SCALE1(VERSION_LINE_HEIGHT*4)});
					SDL_BlitSurface(val_txt, NULL, version, &(SDL_Rect){x,SCALE1(VERSION_LINE_HEIGHT*4)});
					
					SDL_FreeSurface(fw_key_txt);
					SDL_FreeSurface(fw_val_txt);
					SDL_FreeSurface(release_txt);
					SDL_FreeSurface(version_txt);
					SDL_FreeSurface(commit_txt);
					SDL_FreeSurface(hash_txt);
					SDL_FreeSurface(key_txt);
					SDL_FreeSurface(val_txt);
				}
				SDL_BlitSurface(version, NULL, screen, &(SDL_Rect){(screen->w-version->w)/2,(screen->h-version->h)/2});
				
				// buttons (duped and trimmed from below)
				if (show_setting && !GetHDMI()) GFX_blitHardwareHints(screen, show_setting);
				else GFX_blitButtonGroup((char*[]){ BTN_SLEEP==BTN_POWER?"POWER":"MENU","SLEEP",  NULL }, 0, screen, 0);
				
				GFX_blitButtonGroup((char*[]){ "B","BACK",  NULL }, 0, screen, 1);
			}
			else {
				// list
				if (total>0) {
					int selected_row = top->selected - top->start;
					for (int i=top->start,j=0; i<top->end; i++,j++) {
						// without hints the brightness/volume bar draws in the last row's slot while it shows (even when
						// that row is selected: its pill and the bar would draw over each other)
						if (show_setting && !menu_hints && j==row_count-1) continue;
						Entry* entry = top->entries->items[i];
						char* entry_name = entry->name;
						char* entry_unique = entry->unique;
						int available_width = (had_thumb && j!=selected_row ? ox : screen->w) - SCALE1(PADDING * 2);
						if (i==top->start && !(had_thumb && j!=selected_row)) available_width -= ow; // 
					
						SDL_Color text_color = COLOR_WHITE;
					
						trimSortingMeta(&entry_name);
					
						char display_name[256];
						int text_width = GFX_truncateText(font.large, entry_unique ? entry_unique : entry_name, display_name, available_width, SCALE1(BUTTON_PADDING*2));
						int max_width = MIN(available_width, text_width);
						if (j==selected_row) {
							GFX_blitPill(ASSET_WHITE_PILL, screen, &(SDL_Rect){
								SCALE1(PADDING),
								SCALE1(PADDING+(j*ROW_PITCH)),
								max_width,
								SCALE1(PILL_SIZE)
							});
							text_color = COLOR_BLACK;
						}
						else if (entry->unique) {
							trimSortingMeta(&entry_unique);
							char unique_name[256];
							GFX_truncateText(font.large, entry_unique, unique_name, available_width, SCALE1(BUTTON_PADDING*2));
						
							SDL_Surface* text = TTF_RenderUTF8_Blended(font.large, unique_name, COLOR_DARK_TEXT);
							SDL_BlitSurface(text, &(SDL_Rect){
								0,
								0,
								max_width-SCALE1(BUTTON_PADDING*2),
								text->h
							}, screen, &(SDL_Rect){
								SCALE1(PADDING+BUTTON_PADDING),
								SCALE1(PADDING+(j*ROW_PITCH)+4)
							});
						
							GFX_truncateText(font.large, entry_name, display_name, available_width, SCALE1(BUTTON_PADDING*2));
						}
						SDL_Surface* text = TTF_RenderUTF8_Blended(font.large, display_name, text_color);
						SDL_BlitSurface(text, &(SDL_Rect){
							0,
							0,
							max_width-SCALE1(BUTTON_PADDING*2),
							text->h
						}, screen, &(SDL_Rect){
							SCALE1(PADDING+BUTTON_PADDING),
							SCALE1(PADDING+(j*ROW_PITCH)+4)
						});
						SDL_FreeSurface(text);
					}
				}
				else {
					// TODO: for some reason screen's dimensions end up being 0x0 in GFX_blitMessage...
					GFX_blitMessage(font.large, exactMatch(top->path, FAUX_RECENT_PATH) ? "No recently played games" : exactMatch(top->path, FAUX_FAVORITE_PATH) ? "No favorites" : "Empty folder", screen, &(SDL_Rect){0,0,screen->w,screen->h});
				}
			
				// buttons
				if (show_setting && !GetHDMI()) GFX_blitHardwareHints(screen, show_setting);
				else if (total>0 && !menu_hints) ; // Menu Hints Off: the footer's slot is a row
				else if (total>0 && exactMatch(top->path, FAUX_RECENT_PATH)) {
					if (can_resume) GFX_blitButtonGroup((char*[]){ "Y","CLEAR", "X",picker_mode==PICKER_TAP?"LOAD":"RESUME", NULL }, 0, screen, 0);
					else GFX_blitButtonGroup((char*[]){ "Y","CLEAR", NULL }, 0, screen, 0);
				}
				// Tap: X opens the save picker, so it reads LOAD like the picker's own A
				else if (can_resume) GFX_blitButtonGroup((char*[]){ "X",picker_mode==PICKER_TAP?"LOAD":"RESUME",  NULL }, 0, screen, 0);
				else GFX_blitButtonGroup((char*[]){
					BTN_SLEEP==BTN_POWER?"POWER":"MENU",
					BTN_SLEEP==BTN_POWER||simple_mode?"SLEEP":"INFO",
					NULL }, 0, screen, 0);
			
				if (total==0) {
					if (stack->count>1) {
						GFX_blitButtonGroup((char*[]){ "B","BACK",  NULL }, 0, screen, 1);
					}
				}
				else if (menu_hints) {
					if (stack->count>1) {
						if (can_resume && exactMatch(top->path, FAUX_RECENT_PATH)
							&& recentFooterCompact(screen->w))
							GFX_blitButtonGroup((char*[]){ "A","OPEN", NULL }, 0, screen, 1);
						else GFX_blitButtonGroup((char*[]){ "B","BACK", "A","OPEN", NULL }, 1, screen, 1);
					}
					else {
						GFX_blitButtonGroup((char*[]){ "A","OPEN", NULL }, 0, screen, 1);
					}
				}
			}

			GFX_flip(screen);
			if (!menu_presented) { menu_presented = 1; UIMARK("first_frame");
#ifdef HAS_MENU_PRESENTED
				PLAT_menuPresented(); // tg5040: GLES-present marker for the Zero kernel's health check
#endif
				// now that the heavy lifting is done, take a load off. After the first frame, not before it: the
				// menu clock caps the whole cluster, so it slowed the first draw and every boot job beside it.
				PWR_setCPUSpeed(CPU_SPEED_MENU); }
			dirty = 0;
		}
		else GFX_sync();
		
		if (!first_draw) {
			first_draw = SDL_GetTicks();
			if (boot_timing) LOG_info("- first draw: %lu\n", first_draw - main_begin);
		}
		
		// handle HDMI change
		static int had_hdmi = -1;
		int has_hdmi = GetHDMI();
		if (had_hdmi==-1) had_hdmi = has_hdmi;
		if (has_hdmi!=had_hdmi) {
			had_hdmi = has_hdmi;

			char* path = total>0 ? ((Entry*)top->entries->items[top->selected])->path : top->path;
			LOG_info("restarting after HDMI change... (%s)\n", path);
			saveLast(path); // NOTE: doesn't work in Recents (by design)
			sleep(4);
			quit = 1;
		}
	}
	
	zero_trace("ui.loop_exit");
	if (version) SDL_FreeSurface(version);
	Picker_close();

#ifdef FKEYS_PID_PATH
	unlink(FKEYS_PID_PATH);
#endif
	Menu_quit();
	PWR_quit();
	PAD_quit();
	zero_trace("ui.pad_quit");
	GFX_quit();
	QuitSettings();
	zero_trace("ui.exit");
}
