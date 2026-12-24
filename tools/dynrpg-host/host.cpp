// Loads one DynRPG plugin DLL outside RPG_RT.exe and runs its startup and
// requested callbacks, and reports every access to RPG_RT it makes. Standalone
// 32-bit Windows program (MinGW, run natively or under Wine); not part of the
// engine.
#include <windows.h>

#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <string>
#include <utility>
#include <vector>

// Reserves RPG_RT's range as the first section of this image, which the loader
// maps before any stack or heap can take it. The link puts .rpgrt at 0x401000
// and .text at CODE_END of an image based at 0x400000 (see test.bash).
asm(".section .rpgrt,\"bw\"\n\t.space 0xCF000\n\t.text");

#include "comment.hpp"
#include "drawing.hpp"
#include "layout.hpp"
#include "protocol.hpp"
#include "text.hpp"

namespace {

struct Music {
  DWORD vtable;
  char* filename;
  int fade, volume, speed, pan;
};
struct Sound {
  DWORD vtable;
  char* filename;
  int volume, speed, pan;
};
// RPG::DList, and the catalog that points at it.
struct List {
  void* vtable;
  void** items;
  int count;
};
struct Catalog {
  void* vtable;
  void* item_vtable;
  List* list;
};

void* party[MAX_PARTY];

HeroTotals totals;

// The plugin's memory is this process's.
struct Local {
  void read(DWORD at, void* out, size_t size) {
    memcpy(out, reinterpret_cast<const void*>(at), size);
  }
  void write(DWORD at, const void* data, size_t size) {
    memcpy(reinterpret_cast<void*>(at), data, size);
  }
  DWORD alloc(DWORD size) {
    return reinterpret_cast<DWORD>(
        HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, size));
  }
  void free(DWORD at) {
    HeapFree(GetProcessHeap(), 0, reinterpret_cast<void*>(at));
  }
} local;
Drawing<Local> drawing(local);

struct Loaded {
  HMODULE module;
  std::string name;
};

// The callbacks of every plugin (Hooks).
struct Callbacks {
  std::vector<Loaded> plugins;
  std::vector<std::pair<HMODULE, std::string>> faulted;
  FARPROC find(const Loaded& plugin, const char* name) const {
    for (const auto& entry : faulted)
      if (entry.first == plugin.module && entry.second == name)
        return nullptr;
    return GetProcAddress(plugin.module, name);
  }
  bool has(const char* name) const {
    for (const Loaded& p : plugins)
      if (find(p, name))
        return true;
    return false;
  }
  bool ask(const char* name, const std::vector<uint32_t>& arguments) {
    return call(name, arguments, true);
  }
  void tell(const char* name, const std::vector<uint32_t>& arguments) {
    call(name, arguments, false);
  }

 private:
  // Until one returns false, which is the answer then. One that faults is not
  // called again: some would every frame.
  bool call(const char* name, std::vector<uint32_t> arguments, bool asking);
} callbacks;
Hooks<Local, Callbacks> battlers(local, callbacks);
DWORD hero_methods[HERO_METHOD_COUNT];
bool in_frame = false;

const DWORD BLOCK = 0x10000;

// A Delphi AnsiString pointer addresses its characters, with the length at -4
// and the reference count at -8.
void release_string(char** slot) {
  if (char* str = *slot) {
    int* head = reinterpret_cast<int*>(str) - 2;
    if (head[0] > 0 && --head[0] == 0)
      HeapFree(GetProcessHeap(), 0, head);
    *slot = nullptr;
  }
}

void assign_string(char** slot, char* str) {
  if (str && reinterpret_cast<int*>(str)[-2] > 0)
    ++reinterpret_cast<int*>(str)[-2];
  release_string(slot);
  *slot = str;
}

void new_string(char** slot, const char* chars, int length) {
  char* str = nullptr;
  if (length > 0) {
    int* head = static_cast<int*>(
        HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, 9 + length));
    head[0] = 1;
    head[1] = length;
    str = reinterpret_cast<char*>(head + 2);
    memcpy(str, chars, length);
  }
  release_string(slot);
  *slot = str;
}

void reallocate(void** slot, int bytes) {
  HANDLE heap = GetProcessHeap();
  if (bytes <= 0) {
    if (*slot)
      HeapFree(heap, 0, *slot);
    *slot = nullptr;
  } else {
    *slot = *slot ? HeapReAlloc(heap, HEAP_ZERO_MEMORY, *slot, bytes)
                  : HeapAlloc(heap, HEAP_ZERO_MEMORY, bytes);
  }
}

// NamedCatalogPtr globals lead to A, whose first word is the catalog.
Catalog* catalog_at(DWORD global) {
  return **reinterpret_cast<Catalog***>(global);
}

const Catalog* named_catalogs[sizeof(KINDS) / sizeof(KINDS[0]) + 2];

void* from_list(const Catalog* catalog, int id) {
  for (const Catalog* built : named_catalogs)
    if (catalog == built)
      return id < 1 || id > catalog->list->count ? nullptr
                                                 : catalog->list->items[id - 1];
  return nullptr;
}

void play_sound(const Sound* sound) {
  if (sound)
    printf("sound: play %s volume %d speed %d pan %d\n",
           sound->filename ? sound->filename : "", sound->volume, sound->speed,
           sound->pan);
}

void play_music(const Music* music) {
  if (music)
    printf("music: play %s fade %d volume %d speed %d pan %d\n",
           music->filename ? music->filename : "", music->fade, music->volume,
           music->speed, music->pan);
}

BYTE* actor_record(DWORD global, int id);
const char* actor_name(int id);

// What an actor's own routines answer; false if `actor` is not one.
bool hero_answer(DWORD address, BYTE* actor, char** name, DWORD& result) {
  const int total = hero_total(address);
  if (total < 0 && address != HERO_GET_NAME)
    return false;
  const int id = *reinterpret_cast<int*>(actor + ACTOR_ID_AT);
  if (actor_record(ACTORS_GLOBAL, id) != actor)
    return false;
  if (total >= 0) {
    result = totals.get(id, total,
                        *reinterpret_cast<int*>(
                            actor + HERO_FIELDS[HERO_DIFF_FIELD + total].at));
  } else {
    const char* text = actor_name(id);
    new_string(name, text, strlen(text));
  }
  return true;
}

// The RPG_RT routines that do real work; the rest only return 0.
bool implemented(DWORD address, CONTEXT* ctx, DWORD& result) {
  char** slot = reinterpret_cast<char**>(ctx->Eax);
  char* source = reinterpret_cast<char*>(ctx->Edx);
  if (hero_answer(address, reinterpret_cast<BYTE*>(ctx->Eax),
                  reinterpret_cast<char**>(ctx->Edx), result))
    return true;
  uint32_t total = 0;
  if (hero_total(address) >= 0 &&
      battlers.monster_total(ctx->Eax, hero_total(address), total)) {
    result = total;
    return true;
  }
  switch (address) {
    case 0x4027AC:
      reallocate(reinterpret_cast<void**>(ctx->Eax), ctx->Edx);
      return true;
    case 0x4044EC:
      release_string(slot);
      return true;
    case 0x404540:
      assign_string(slot, source);
      return true;
    case 0x4045DC:
      new_string(slot, source, ctx->Ecx);
      return true;
    case 0x471FBC:
      puts("sound: stop");
      return true;
    case 0x475740:
      result = reinterpret_cast<DWORD>(
          from_list(reinterpret_cast<const Catalog*>(ctx->Eax), ctx->Edx));
      return true;
    case 0x48B408:
      play_music(reinterpret_cast<const Music*>(ctx->Edx));
      return true;
    case 0x48B4E0:
      printf("music: fade out %d\n", static_cast<int>(ctx->Edx));
      return true;
    case 0x48B538:
      play_sound(reinterpret_cast<const Sound*>(ctx->Edx));
      return true;
    case 0x4A6014:
      result =
          ctx->Edx < MAX_PARTY ? reinterpret_cast<DWORD>(party[ctx->Edx]) : 0;
      return true;
    default: {
      uint32_t answer = 0;
      const bool done =
          drawing.call(address, ctx->Eax, ctx->Edx, ctx->Ecx,
                       reinterpret_cast<const uint32_t*>(ctx->Esp) + 1, answer);
      result = answer;
      return done;
    }
  }
}

// Plugins patch RPG_RT's code. Each access is let through for one instruction
// (trap flag), then the page is closed again. A patch is never executed here,
// so it is only recorded.
struct Range {
  DWORD begin, end;
  bool wrote;
};
Range patches[256];
unsigned patch_count = 0, patches_dropped = 0;
DWORD open_pages[4];
unsigned open_count = 0;

void record_patch(DWORD at, bool wrote) {
  for (unsigned i = 0; i < patch_count; ++i) {
    Range& r = patches[i];
    if (r.wrote != wrote || at + 4 < r.begin || at > r.end + 4)
      continue;
    if (at < r.begin)
      r.begin = at;
    if (at + 1 > r.end)
      r.end = at + 1;
    return;
  }
  if (patch_count == sizeof(patches) / sizeof(patches[0]))
    ++patches_dropped;
  else
    patches[patch_count++] = {at, at + 1, wrote};
}

// Only where each run of accesses starts is known, not its width.
void report_patches() {
  for (unsigned i = 0; i < patch_count; ++i)
    printf("patch: %s code at %06lX..%06lX\n",
           patches[i].wrote ? "wrote" : "read", patches[i].begin,
           patches[i].end - 1);
  if (patches_dropped)
    printf("patch: %u more accesses not listed\n", patches_dropped);
  patch_count = patches_dropped = 0;
}

unsigned stubbed = 0, faults = 0;
void* recovery[5];
bool recovering = false;

__attribute__((noreturn)) void abandon() {
  __builtin_longjmp(recovery, 1);
}

LONG CALLBACK on_exception(EXCEPTION_POINTERS* info) {
  const EXCEPTION_RECORD* rec = info->ExceptionRecord;
  CONTEXT* ctx = info->ContextRecord;
  if (rec->ExceptionCode == EXCEPTION_SINGLE_STEP && open_count) {
    DWORD old;
    while (open_count)
      VirtualProtect(reinterpret_cast<void*>(open_pages[--open_count]), 1,
                     PAGE_NOACCESS, &old);
    ctx->EFlags &= ~0x100u;
    return EXCEPTION_CONTINUE_EXECUTION;
  }
  if (rec->ExceptionCode != EXCEPTION_ACCESS_VIOLATION)
    return EXCEPTION_CONTINUE_SEARCH;
  const DWORD target = rec->ExceptionInformation[1], at = ctx->Eip;

  if (at == target && at >= CODE_BEGIN && at < CODE_END) {
    // A call into RPG_RT: return 0 to the caller.
    for (const Stub& s : STUBS) {
      if (s.address != at)
        continue;
      const DWORD* stack = reinterpret_cast<const DWORD*>(ctx->Esp);
      DWORD result = 0;
      if (!implemented(at, ctx, result)) {
        // A frame repeats its calls 60 times a second.
        static bool told[sizeof(STUBS) / sizeof(STUBS[0])];
        bool& known = told[&s - STUBS];
        if (!in_frame || !known)
          printf("stub: %06lX %s (eax=%08lX edx=%08lX ecx=%08lX)\n", at, s.name,
                 ctx->Eax, ctx->Edx, ctx->Ecx);
        known = known || in_frame;
        ++stubbed;
      }
      ctx->Eip = stack[0];
      ctx->Esp += 4 + s.pop;
      ctx->Eax = result;
      ctx->Edx = 0;
      return EXCEPTION_CONTINUE_EXECUTION;
    }
  }

  if (at != target && target >= CODE_BEGIN && target < CODE_END &&
      open_count < 4) {
    DWORD old;
    record_patch(target, rec->ExceptionInformation[0] == 1);
    open_pages[open_count] = target & ~0xFFFu;
    VirtualProtect(reinterpret_cast<void*>(open_pages[open_count++]), 1,
                   PAGE_READWRITE, &old);
    ctx->EFlags |= 0x100;
    return EXCEPTION_CONTINUE_EXECUTION;
  }

  ++faults;
  const char* kind = rec->ExceptionInformation[0] == 1 ? "write"
                     : at == target                    ? "call"
                                                       : "read";
  printf("fault: %s of %08lX from %08lX\n", kind, target, at);
  if (!recovering)
    return EXCEPTION_CONTINUE_SEARCH;
  recovering = false;
  ctx->Eip = reinterpret_cast<DWORD>(&abandon);
  return EXCEPTION_CONTINUE_EXECUTION;
}

// Runs one plugin callback; false if it faulted and was abandoned.
template <class F>
bool guarded(const char* name, F call, bool quiet = false) {
  if (!quiet)
    printf("call: %s\n", name);
  if (__builtin_setjmp(recovery)) {
    printf("abandoned: %s\n", name);
    report_patches();
    return false;
  }
  recovering = true;
  call();
  recovering = false;
  report_patches();
  return true;
}

bool Callbacks::call(const char* name,
                     std::vector<uint32_t> arguments,
                     bool asking) {
  arguments.resize(6);  // the most a callback takes; more do no harm
  in_frame = true;
  bool go_on = true;
  for (const Loaded& p : plugins) {
    auto callback =
        reinterpret_cast<uint32_t (*)(uint32_t, uint32_t, uint32_t, uint32_t,
                                      uint32_t, uint32_t)>(find(p, name));
    if (!callback || !go_on)
      continue;
    uint32_t result = 1;
    const uint32_t* a = arguments.data();
    if (!guarded(
            name,
            [&] { result = callback(a[0], a[1], a[2], a[3], a[4], a[5]); },
            true))
      faulted.emplace_back(p.module, name);
    else if (asking && !(result & 0xFF))
      go_on = false;
  }
  in_frame = false;
  return go_on;
}

void* block() {
  return VirtualAlloc(nullptr, BLOCK, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
}

bool map_rpg_rt() {
  MEMORY_BASIC_INFORMATION here;
  VirtualQuery(reinterpret_cast<void*>(CODE_BEGIN), &here, sizeof(here));
  DWORD old;
  // Elsewhere than 0x400000 the range is not ours: the image must be linked as
  // described at .rpgrt.
  if (here.AllocationBase != GetModuleHandleA(nullptr) ||
      reinterpret_cast<DWORD>(here.AllocationBase) != 0x400000)
    return false;
  for (int i = 0; i < HERO_METHOD_COUNT; ++i)
    reinterpret_cast<DWORD*>(MONSTER_METHODS)[i] = hero_method(i);
  if (!VirtualProtect(reinterpret_cast<void*>(CODE_BEGIN),
                      CODE_END - CODE_BEGIN, PAGE_NOACCESS, &old))
    return false;
  // Object globals: global -> A, A's first word -> zeroed B. That satisfies
  // both `T *&` and catalog references.
  for (DWORD address : OBJECT_GLOBALS) {
    void** a = static_cast<void**>(block());
    if (!a || !(a[0] = block()))
      return false;
    *reinterpret_cast<void**>(address) = a;
  }
  drawing.build(
      reinterpret_cast<DWORD>(**reinterpret_cast<void***>(SCREEN_GLOBAL)));
  *reinterpret_cast<DWORD*>(**reinterpret_cast<BYTE***>(SYSTEM_GLOBAL) +
                            SYSTEM_GRAPHIC_AT) = drawing.build_system();
  for (DWORD address : BOOL_GLOBALS) {
    void* a = block();
    if (!a)
      return false;
    *reinterpret_cast<void**>(address) = a;
  }
  return true;
}

// A real message box would block, or vanish under a headless Wine.
int WINAPI message_box(HWND, const char* text, const char* title, UINT) {
  printf("MessageBox: [%s] %s\n", title ? title : "", text ? text : "");
  return IDYES;
}

// A plugin's debug console would take stdout, and the report with it.
FILE* __cdecl reopen(const char* path, const char* mode, FILE* stream) {
  return !strcmp(path, "CON") ? stream : freopen(path, mode, stream);
}

// A plugin unprotecting code before patching it must not open the range for
// good.
BOOL WINAPI virtual_protect(void* address,
                            SIZE_T size,
                            DWORD protect,
                            DWORD* old) {
  const DWORD at = reinterpret_cast<DWORD>(address);
  if (at < CODE_BEGIN || at >= CODE_END)
    return VirtualProtect(address, size, protect, old);
  if (old)
    *old = PAGE_EXECUTE_READ;
  return TRUE;
}

BYTE* game_system() {
  return **reinterpret_cast<BYTE***>(SYSTEM_GLOBAL);
}
template <class T>
T& field(DWORD offset) {
  return *reinterpret_cast<T*>(game_system() + offset);
}

int variable(int id) {
  if (id < 1 || id > field<int>(VARIABLES_AT))
    return 0;
  return field<int*>(VARIABLES_AT + 4)[id - 1];
}

void set_variable(int id, int value) {
  if (id < 1 || id > 1000000)
    return;
  int*& items = field<int*>(VARIABLES_AT + 4);
  if (id > field<int>(VARIABLES_AT)) {
    reallocate(reinterpret_cast<void**>(&items), id * sizeof(int));
    field<int>(VARIABLES_AT) = id;
  }
  items[id - 1] = value;
}

void set_switch(int id, bool value) {
  if (id < 1 || id > 1000000)
    return;
  int& size = field<int>(SWITCHES_AT);
  bool*& items = field<bool*>(SWITCHES_AT + 4);
  if (id > size) {
    reallocate(reinterpret_cast<void**>(&items), id);
    size = id;
  }
  items[id - 1] = value;
}

BYTE* hero() {
  return **reinterpret_cast<BYTE***>(HERO_GLOBAL);
}

struct Conditions {
  int size;
  short* items;
};
Conditions& conditions_of(void* battler) {
  return *reinterpret_cast<Conditions*>(static_cast<BYTE*>(battler) +
                                        BATTLER_CONDITIONS_AT);
}

void print_battler(const char* kind, int number, void* battler) {
  const Conditions& conditions = conditions_of(battler);
  for (int i = 0; i < conditions.size; ++i)
    if (conditions.items[i])
      printf("%s %d condition %d = %d\n", kind, number, i + 1,
             conditions.items[i]);
}

void print_objects() {
  const List* actors = catalog_at(ACTORS_GLOBAL)->list;
  for (int id = 1; id <= actors->count; ++id) {
    BYTE* actor = static_cast<BYTE*>(actors->items[id - 1]);
    if (!actor)
      continue;
    print_battler("actor", id, actor);
    const BYTE* flags = actor + ACTOR_FLAGS_AT;
    if (flags[0] || flags[1] || flags[2] || flags[3])
      printf(
          "actor %d twoWeapons=%d lockEquipment=%d aiControl=%d "
          "mightyGuard=%d\n",
          id, flags[0], flags[1], flags[2], flags[3]);
  }
  const List* monsters = catalog_at(MONSTERS_GLOBAL)->list;
  for (int i = 0; i < monsters->count; ++i)
    if (monsters->items[i])
      print_battler("monster", i + 1, monsters->items[i]);
  const int map = *reinterpret_cast<int*>(hero() + HERO_MAP_AT),
            speed = *reinterpret_cast<int*>(hero() + HERO_SPEED_AT);
  const char* charset = *reinterpret_cast<char**>(hero() + HERO_CHARSET_AT);
  if (map || speed || charset)
    printf("hero map %d speed %d charset %s\n", map, speed,
           charset ? charset : "");
}

// --message's lines, in the order the plugin walks them.
BYTE* message_lines[MESSAGE_LINES];
int message_count = 0;

void print_messages() {
  for (int i = 0; i < message_count; ++i) {
    const char* text =
        *reinterpret_cast<char**>(message_lines[i] + LINE_TEXT_AT);
    printf("message %d: %s\n", i + 1, text ? text : "");
  }
}

void print_state() {
  print_messages();
  print_objects();
  for (int i = 0; i < field<int>(SWITCHES_AT); ++i)
    if (field<bool*>(SWITCHES_AT + 4)[i])
      printf("switch %d = on\n", i + 1);
  for (int id = 1; id <= field<int>(VARIABLES_AT); ++id)
    if (variable(id))
      printf("variable %d = %d\n", id, variable(id));
}

void set_string(void* at, const char* text) {
  new_string(static_cast<char**>(at), text, strlen(text));
}

// system-> and dbSystem->...SE. The system's own are empty, so the SDK's
// accessors fall back to the database's, named after their slot.
bool build_sounds() {
  BYTE* db = **reinterpret_cast<BYTE***>(DB_SYSTEM_GLOBAL);
  for (int i = 0; i < 2 * SOUND_COUNT; ++i) {
    const bool database = i >= SOUND_COUNT;
    Sound* sound = static_cast<Sound*>(block());
    if (!sound)
      return false;
    *sound = {0x475E14, nullptr, 100, 100, 50};
    if (database)
      set_string(&sound->filename, SOUND_NAMES[i - SOUND_COUNT]);
    reinterpret_cast<Sound**>(
        database ? db + DB_SOUNDS_AT
                 : game_system() + SYSTEM_SOUNDS_AT)[i % SOUND_COUNT] = sound;
  }
  // Like the sounds: empty in the system, so the database's (named after their
  // slot) is what an accessor returns.
  for (int i = 0; i < 2 * MUSIC_COUNT; ++i) {
    const bool database = i >= MUSIC_COUNT;
    Music* music = static_cast<Music*>(block());
    if (!music)
      return false;
    *music = {0x475E98, nullptr, 0, 100, 100, 50};
    if (database)
      set_string(&music->filename, MUSIC_NAMES[i - MUSIC_COUNT]);
    reinterpret_cast<Music**>(
        database ? db + DB_MUSIC_AT
                 : game_system() + SYSTEM_MUSIC_AT)[i % MUSIC_COUNT] = music;
  }
  return true;
}

List* build_list(DWORD global) {
  Catalog* catalog = catalog_at(global);
  catalog->list = static_cast<List*>(block());
  if (!catalog->list || !(catalog->list->items = static_cast<void**>(block())))
    return nullptr;
  return catalog->list;
}

bool build_catalogs() {
  unsigned n = 0;
  for (const Kind& kind : KINDS) {
    if (!build_list(kind.global))
      return false;
    named_catalogs[n++] = catalog_at(kind.global);
  }
  for (DWORD global : {DB_ACTORS_GLOBAL, ACTORS_GLOBAL}) {
    if (!build_list(global))
      return false;
    named_catalogs[n++] = catalog_at(global);
  }
  // Indexed from 0 without GetFromList; an empty slot reads as no monster.
  List* monsters = build_list(MONSTERS_GLOBAL);
  if (!monsters)
    return false;
  monsters->count = MAX_MONSTERS;
  return true;
}

bool set_sound(const char* slot, const char* file) {
  BYTE* db = **reinterpret_cast<BYTE***>(DB_SYSTEM_GLOBAL);
  for (int i = 0; i < SOUND_COUNT; ++i) {
    if (strcmp(slot, SOUND_NAMES[i]))
      continue;
    set_string(&reinterpret_cast<Sound**>(db + DB_SOUNDS_AT)[i]->filename,
               file);
    return true;
  }
  return false;
}

// Adds a database hero and its in-game actor, who joins the party if there is
// room.
BYTE* actor_record(DWORD global, int id) {
  const List* list = catalog_at(global)->list;
  return id >= 1 && id <= list->count ? static_cast<BYTE*>(list->items[id - 1])
                                      : nullptr;
}

// `name` is the database name. The live name and degree hold "\x01", "as in the
// database", until the actor is renamed; plugins read them through the SDK's
// getName().
bool define_actor(int id, const char* name) {
  if (id < 1 || id > MAX_ACTORS)
    return false;
  List* database = catalog_at(DB_ACTORS_GLOBAL)->list;
  List* actors = catalog_at(ACTORS_GLOBAL)->list;
  BYTE* entry = static_cast<BYTE*>(calloc(1, DB_ACTOR_SIZE));
  BYTE* actor = static_cast<BYTE*>(calloc(1, ACTOR_SIZE));
  for (int i = 0; i < HERO_METHOD_COUNT; ++i)
    hero_methods[i] = hero_method(i);
  *reinterpret_cast<DWORD**>(actor) = hero_methods;
  *reinterpret_cast<int*>(actor + ACTOR_ID_AT) = id;
  set_string(entry + DB_ACTOR_NAME_AT, name);
  set_string(actor + ACTOR_NAME_AT, "\x01");
  set_string(actor + ACTOR_DEGREE_AT, "\x01");
  database->items[id - 1] = entry;
  actors->items[id - 1] = actor;
  battlers.give_action(reinterpret_cast<DWORD>(actor));
  if (id > database->count)
    database->count = actors->count = id;
  return true;
}

void set_actor_name(int id, const char* name) {
  BYTE* actor = actor_record(ACTORS_GLOBAL, id);
  if (!actor)
    return;
  const char* database = *reinterpret_cast<char**>(
      actor_record(DB_ACTORS_GLOBAL, id) + DB_ACTOR_NAME_AT);
  const bool changed = strcmp(name, database ? database : "");
  set_string(actor + ACTOR_NAME_AT, changed ? name : "\x01");
}

void join_party(int id) {
  BYTE* actor = actor_record(ACTORS_GLOBAL, id);
  if (!actor)
    return;
  for (void*& member : party) {
    if (member)
      continue;
    member = actor;
    break;
  }
}

// `--actor`: a hero in the database who is also in the party.
bool set_actor(int id, const char* name) {
  if (!define_actor(id, name))
    return false;
  join_party(id);
  return true;
}

bool set_music(const char* slot, const char* file) {
  BYTE* db = **reinterpret_cast<BYTE***>(DB_SYSTEM_GLOBAL);
  for (int i = 0; i < MUSIC_COUNT; ++i) {
    if (strcmp(slot, MUSIC_NAMES[i]))
      continue;
    set_string(&reinterpret_cast<Music**>(db + DB_MUSIC_AT)[i]->filename, file);
    return true;
  }
  return false;
}

// `KIND:ID=NAME[|SECOND]`: names a database record, adding it if needed.
bool set_record(const char* kind, int id, const char* text) {
  if (!strcmp(kind, "term")) {
    char** terms = **reinterpret_cast<char****>(VOCABULARY_GLOBAL);
    set_string(&terms[id], text);
    return true;
  }
  if (!strcmp(kind, "degree")) {
    List* actors = catalog_at(ACTORS_GLOBAL)->list;
    if (id > actors->count || !actors->items[id - 1])
      return false;
    set_string(static_cast<BYTE*>(actors->items[id - 1]) + ACTOR_DEGREE_AT,
               text);
    return true;
  }
  for (const Kind& k : KINDS) {
    if (strcmp(kind, k.name))
      continue;
    List* list = catalog_at(k.global)->list;
    BYTE*& record = reinterpret_cast<BYTE**>(list->items)[id - 1];
    if (!record)
      record = static_cast<BYTE*>(calloc(1, RECORD_SIZE));
    if (id > list->count)
      list->count = id;
    const char* bar = strchr(text, '|');
    char* name = strdup(text);
    if (bar)
      name[bar - text] = 0;
    set_string(record + RECORD_NAME_AT, name);
    free(name);
    if (bar && k.extra_at) {
      if (k.extra_number)
        *reinterpret_cast<int*>(record + k.extra_at) = atoi(bar + 1);
      else
        set_string(record + k.extra_at, bar + 1);
    }
    return true;
  }
  return false;
}

bool set_monster(int slot, int database_id) {
  if (slot < 1 || slot > MAX_MONSTERS)
    return false;
  BYTE* monster = static_cast<BYTE*>(calloc(1, MONSTER_SIZE));
  *reinterpret_cast<int*>(monster + BATTLER_ID_AT) = slot;
  *reinterpret_cast<int*>(monster + MONSTER_DATABASE_ID_AT) = database_id;
  catalog_at(MONSTERS_GLOBAL)->list->items[slot - 1] = monster;
  return true;
}

// `actor:ID=CONDITION` or `monster:SLOT=CONDITION`: inflicts it for one turn.
bool set_condition(const char* kind, int number, int condition) {
  const bool monster = !strcmp(kind, "monster");
  if (!monster && strcmp(kind, "actor"))
    return false;
  const List* list =
      catalog_at(monster ? MONSTERS_GLOBAL : ACTORS_GLOBAL)->list;
  if (number < 1 || number > list->count || !list->items[number - 1] ||
      condition < 1 || condition > MAX_ACTORS)
    return false;
  Conditions& conditions = conditions_of(list->items[number - 1]);
  if (condition > conditions.size) {
    reallocate(reinterpret_cast<void**>(&conditions.items),
               condition * sizeof(short));
    conditions.size = condition;
  }
  conditions.items[condition - 1] = 1;
  return true;
}

bool set_hero(const char* what, const char* value) {
  if (!strcmp(what, "map"))
    *reinterpret_cast<int*>(hero() + HERO_MAP_AT) = atoi(value);
  else if (!strcmp(what, "speed"))
    *reinterpret_cast<int*>(hero() + HERO_SPEED_AT) = atoi(value);
  else if (!strcmp(what, "charset"))
    set_string(hero() + HERO_CHARSET_AT, value);
  else
    return false;
  return true;
}

// The next line of the message that follows the comment. The first is the
// comment callback's next script line; `data` leads the plugin to all of them.
bool add_message(const char* text, BYTE* next_line, BYTE* data) {
  static void* items[2 + MESSAGE_LINES];
  // Plugins read the line after the last one, as an event always has one.
  static BYTE end[LINE_SIZE];
  static BYTE rest[MESSAGE_LINES][LINE_SIZE];
  static List list = {nullptr, items, 1};
  static void* lines[2] = {nullptr, &list};
  if (message_count == MESSAGE_LINES)
    return false;
  BYTE* line = message_count ? rest[message_count] : next_line;
  *reinterpret_cast<int*>(line + LINE_COMMAND_AT) =
      message_count ? ADD_MESSAGE_LINE : SHOW_MESSAGE;
  set_string(line + LINE_TEXT_AT, text);
  message_lines[message_count++] = line;
  // items[0] stands for the comment itself.
  items[message_count] = line;
  items[message_count + 1] = end;
  list.count = message_count + 2;
  *reinterpret_cast<void***>(data + SCRIPT_LINES_AT) = lines;
  return true;
}

// The options that only set up objects; false if `option` is not one or its
// value does not fit.
bool data_option(const char* option,
                 const char* value,
                 BYTE* next_line,
                 BYTE* data) {
  if (!strcmp(option, "--message"))
    return add_message(value, next_line, data);
  char* key = strdup(value);
  char* rest = strchr(key, '=');
  bool ok = false;
  if (rest) {
    *rest++ = 0;
    char* colon = strchr(key, ':');
    if (colon)
      *colon++ = 0;
    const int id = atoi(colon ? colon : key);
    const bool in_range = id >= 1 && id <= MAX_ACTORS;
    if (!strcmp(option, "--switch") && in_range) {
      set_switch(id, atoi(rest) != 0);
      ok = true;
    } else if (!strcmp(option, "--db") && colon && in_range) {
      ok = set_record(key, id, rest);
    } else if (!strcmp(option, "--monster")) {
      ok = set_monster(id, atoi(rest));
    } else if (!strcmp(option, "--condition") && colon) {
      ok = set_condition(key, id, atoi(rest));
    } else if (!strcmp(option, "--hero")) {
      ok = set_hero(key, rest);
    } else if (!strcmp(option, "--music")) {
      ok = set_music(key, rest);
    }
  }
  free(key);
  return ok;
}

// The SDK's RPG::ParsedCommentData.

// `@name p1, p2`: DynRPG's event-comment rules, as in mruby-rpg2k's
// Game::DynRPG.parse (without actor names).
// The database's name stands in until the actor is renamed (SDK getName()).
const char* actor_name(int id) {
  const List* actors = catalog_at(ACTORS_GLOBAL)->list;
  const List* database = catalog_at(DB_ACTORS_GLOBAL)->list;
  if (id < 1 || id > actors->count || !actors->items[id - 1])
    return "";
  const char* name = *reinterpret_cast<char**>(
      static_cast<BYTE*>(actors->items[id - 1]) + ACTOR_NAME_AT);
  if (name && !strcmp(name, "\x01"))
    name = *reinterpret_cast<char**>(
        static_cast<BYTE*>(database->items[id - 1]) + DB_ACTOR_NAME_AT);
  return name ? name : "";
}

typedef bool (
    *OnComment)(const char*, const Comment*, void*, void*, int, int, int, int*);

// Runs the actions after the plugin path, in order; false on a bad one.
bool run_actions(HMODULE plugin, int argc, char** argv) {
  static Comment parsed;
  static BYTE script_line[LINE_SIZE], script_data[BLOCK];
  for (int i = 2; i < argc; ++i) {
    int id, value;
    if (!strcmp(argv[i], "--new-game")) {
      if (auto new_game =
              reinterpret_cast<void (*)()>(GetProcAddress(plugin, "onNewGame")))
        guarded("onNewGame", [&] { new_game(); });
      else
        puts("new game: the plugin has no onNewGame");
    } else if (!strcmp(argv[i], "--set") && i + 1 < argc &&
               sscanf(argv[i + 1], "%d=%d", &id, &value) == 2) {
      set_variable(id, value);
      ++i;
    } else if (!strcmp(argv[i], "--actor") && i + 1 < argc &&
               strchr(argv[i + 1], '=') &&
               set_actor(atoi(argv[i + 1]), strchr(argv[i + 1], '=') + 1)) {
      ++i;
    } else if (!strcmp(argv[i], "--sound") && i + 1 < argc &&
               strchr(argv[i + 1], '=')) {
      char* slot = argv[++i];
      char* file = strchr(slot, '=');
      *file++ = 0;
      if (!set_sound(slot, file)) {
        fprintf(stderr, "dynrpg-host: no system sound %s\n", slot);
        return false;
      }
    } else if (!strcmp(argv[i], "--comment") && i + 1 < argc) {
      const char* text = argv[++i];
      parse_comment(text, parsed, variable, actor_name);
      printf("comment: %s\n", text);
      if (auto comment = reinterpret_cast<OnComment>(
              GetProcAddress(plugin, "onComment"))) {
        int next = -1;
        guarded("onComment", [&] {
          comment(text, &parsed, script_line, script_data, 1, 1, 0, &next);
        });
      } else {
        puts("comment: the plugin has no onComment");
      }
    } else if (i + 1 < argc &&
               data_option(argv[i], argv[i + 1], script_line, script_data)) {
      ++i;
    } else {
      fprintf(stderr, "dynrpg-host: bad argument %s\n", argv[i]);
      return false;
    }
  }
  return true;
}

void hook_import(HMODULE module, const char* function, void* replacement) {
  BYTE* base = reinterpret_cast<BYTE*>(module);
  auto* nt = reinterpret_cast<IMAGE_NT_HEADERS*>(
      base + reinterpret_cast<IMAGE_DOS_HEADER*>(base)->e_lfanew);
  const DWORD rva =
      nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT]
          .VirtualAddress;
  if (!rva)
    return;
  for (auto* d = reinterpret_cast<IMAGE_IMPORT_DESCRIPTOR*>(base + rva);
       d->Name; ++d) {
    if (!d->OriginalFirstThunk)
      continue;
    auto* names =
        reinterpret_cast<IMAGE_THUNK_DATA*>(base + d->OriginalFirstThunk);
    auto* slots = reinterpret_cast<IMAGE_THUNK_DATA*>(base + d->FirstThunk);
    for (; names->u1.AddressOfData; ++names, ++slots) {
      if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal))
        continue;
      auto* by_name = reinterpret_cast<IMAGE_IMPORT_BY_NAME*>(
          base + names->u1.AddressOfData);
      if (strcmp(reinterpret_cast<const char*>(by_name->Name), function))
        continue;
      DWORD old;
      VirtualProtect(&slots->u1.Function, sizeof(DWORD), PAGE_READWRITE, &old);
      slots->u1.Function = reinterpret_cast<DWORD>(replacement);
      VirtualProtect(&slots->u1.Function, sizeof(DWORD), old, &old);
    }
  }
}

// Loads a DynRPG plugin and hooks its imports; `name` is what onStartup gets.
bool load_plugin(const char* file, HMODULE& plugin, std::string& name) {
  // LoadLibrary searches the working directory for a bare name; pass a full
  // path instead.
  char path[MAX_PATH];
  if (!GetFullPathNameA(file, MAX_PATH, path, nullptr))
    return false;
  plugin = LoadLibraryA(path);
  if (!plugin) {
    fprintf(stderr, "dynrpg-host: cannot load %s (error %lu)\n", path,
            GetLastError());
    return false;
  }
  const int* version =
      reinterpret_cast<const int*>(GetProcAddress(plugin, "linkVersion"));
  if (!version || *version > LINK_VERSION) {
    fprintf(stderr,
            "dynrpg-host: %s is not a DynRPG plugin with link version <= %d\n",
            path, LINK_VERSION);
    return false;
  }
  hook_import(plugin, "MessageBoxA", reinterpret_cast<void*>(&message_box));
  hook_import(plugin, "freopen", reinterpret_cast<void*>(&reopen));

  hook_import(plugin, "VirtualProtect",
              reinterpret_cast<void*>(&virtual_protect));

  char* base = strrchr(path, '\\');
  base = base ? base + 1 : path;
  if (char* dot = strrchr(base, '.'))
    *dot = 0;
  name = base;
  return true;
}

#include "serve.hpp"

}  // namespace

// Exit status: 0 ran cleanly, 1 could not load, 2 the plugin refused to start,
// 3 ran but faulted.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  const bool serving = argc > 1 && !strcmp(argv[1], "--serve");
  if (argc < (serving ? 3 : 2)) {
    fputs(
        "usage: dynrpg-host <plugin.dll> [--set ID=VALUE | --switch ID=0|1 | "
        "--actor ID=NAME | --monster SLOT=ID | --condition actor:ID=N | "
        "--db KIND:ID=NAME | --hero map|speed|charset=V | --sound SLOT=FILE | "
        "--music SLOT=FILE | --message TEXT | --new-game | --comment "
        "TEXT]...\n",
        stderr);
    return 1;
  }
  if (!map_rpg_rt() || !build_sounds() || !build_catalogs()) {
    fprintf(stderr,
            "dynrpg-host: cannot map RPG_RT's address range (error %lu)\n",
            GetLastError());
    return 1;
  }
  AddVectoredExceptionHandler(1, on_exception);
  if (serving)
    ExitProcess(serve(argc - 2, argv + 2));

  HMODULE plugin;
  std::string name;
  if (!load_plugin(argv[1], plugin, name))
    return 1;

  bool refused = false;
  if (auto startup = reinterpret_cast<bool (*)(char*)>(
          GetProcAddress(plugin, "onStartup")))
    guarded("onStartup", [&] { refused = !startup(&name[0]); });
  if (!refused)
    if (auto init = reinterpret_cast<void (*)()>(
            GetProcAddress(plugin, "onInitFinished")))
      guarded("onInitFinished", [&] { init(); });

  if (!refused) {
    if (!run_actions(plugin, argc, argv))
      ExitProcess(1);
    print_state();
  }

  printf("done: %u stubbed call(s), %u fault(s)%s\n", stubbed, faults,
         refused ? ", plugin refused to start" : "");
  // No FreeLibrary: a plugin's destructors would run against the fake objects.
  ExitProcess(refused ? 2 : faults ? 3 : 0);
}
