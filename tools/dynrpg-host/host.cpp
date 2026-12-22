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
#include <vector>

// Reserves RPG_RT's range as the first section of this image, which the loader
// maps before any stack or heap can take it. The link puts .rpgrt at 0x401000
// and .text at CODE_END of an image based at 0x400000 (see test.bash).
asm(".section .rpgrt,\"bw\"\n\t.space 0xCF000\n\t.text");

namespace {

// RPG_RT 1.08 layout as the DynRPG SDK addresses it. Code (and its in-code
// constants) is left inaccessible so every use traps; the pointer globals are
// real memory.
const DWORD CODE_BEGIN = 0x401000, CODE_END = 0x4CD000, GLOBALS_END = 0x4D0000;
const int LINK_VERSION = 3;

// RPG::System's `DArray<bool, 1> switches` and `DArray<int, 1> variables`, each
// {int size; T *items}.
const DWORD SYSTEM_GLOBAL = 0x4CDC7C, SWITCHES_AT = 0x1C, VARIABLES_AT = 0x24;

// The database and party. Offsets are the SDK's offsetof values.
const DWORD DB_SYSTEM_GLOBAL = 0x4CDC0C, DB_ACTORS_GLOBAL = 0x4CDD54,
            ACTORS_GLOBAL = 0x4CDDC8;
const DWORD SYSTEM_SOUNDS_AT = 0x80, DB_SOUNDS_AT = 0x50;
const DWORD DB_ACTOR_SIZE = 1340, DB_ACTOR_NAME_AT = 0x8;
const DWORD ACTOR_SIZE = 336, ACTOR_ID_AT = 0x4, ACTOR_NAME_AT = 0xD8;
const char* const SOUND_NAMES[] = {
    "cursor",       "decision", "cancel",       "buzzer",
    "battle_start", "flee",     "enemy_attack", "enemy_damage",
    "hero_damage",  "evasion",  "enemy_death",  "item"};
const int SOUND_COUNT = 12, MAX_ACTORS = 5000, MAX_PARTY = 4;

// Music objects are pointer arrays in this order, ahead of the sounds.
const DWORD SYSTEM_MUSIC_AT = 0x60, DB_MUSIC_AT = 0x30;
const char* const MUSIC_NAMES[] = {"title", "battle", "victory", "inn",
                                   "skiff", "ship",   "airship", "gameover"};
const int MUSIC_COUNT = 8;

const DWORD HERO_GLOBAL = 0x4CDE54, HERO_MAP_AT = 0x10, HERO_SPEED_AT = 0x38,
            HERO_CHARSET_AT = 0x6C;
// DArray<short, 1>, at the same offset in actors and monsters (Battler).
const DWORD BATTLER_CONDITIONS_AT = 0x34, BATTLER_ID_AT = 0x4;
const DWORD ACTOR_DEGREE_AT = 0xDC, ACTOR_FLAGS_AT = 0x126;
const DWORD MONSTERS_GLOBAL = 0x4CDE64, MONSTER_SIZE = 232,
            MONSTER_DATABASE_ID_AT = 0xD8;
const int MAX_MONSTERS = 8;

// An array of Delphi strings, read as global -> A -> B, B[id].
const DWORD VOCABULARY_GLOBAL = 0x4CDCB4;
// Catalogs whose records the host fills: name, then for some a second field.
// Those beyond the SDK headers come from the released plugins' code.
struct Kind {
  const char* name;
  DWORD global;
  DWORD extra_at;  // 0: none
  bool extra_number;
};
const DWORD RECORD_SIZE = 256, RECORD_NAME_AT = 0x8;
const Kind KINDS[] = {
    {"item", 0x4CDB14, 0xC, false},    {"skill", 0x4CDBC4, 0xC, false},
    {"condition", 0x4CDE84, 0, false}, {"attribute", 0x4CDE44, 0, false},
    {"terrain", 0x4CDD80, 0, false},   {"monster", 0x4CDE0C, 0x38, true},
};

// The SDK's RPG::EventScriptLine and the lists behind RPG::EventScriptData.
const DWORD LINE_SIZE = 24, LINE_COMMAND_AT = 0x4, LINE_TEXT_AT = 0xC,
            SCRIPT_LINES_AT = 0x14;
const int SHOW_MESSAGE = 10110, ADD_MESSAGE_LINE = 20110, MESSAGE_LINES = 4;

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

// `pop`: bytes of stack arguments the Delphi callee removes; a stub that gets
// this wrong corrupts the caller.
struct Stub {
  DWORD address;
  int pop;
  const char* name;
};
const Stub STUBS[] = {
    {0x4027AC, 0, "DArray reallocate"},
    {0x4044EC, 0, "LStrClr"},
    {0x404540, 0, "LStrAsg"},
    {0x4045DC, 0, "LStrFromPCharLen"},
    {0x4228CC, 0, "TFont::SetName"},
    {0x4280F8, 0, ""},
    {0x428140, 0, ""},
    {0x45CDF4, 0, "ExecuteBattlerAction (DynRPG)"},
    {0x466D3C, 0, "TAuroraSheet_Constructor"},
    {0x466DB4, 0, "TAuroraSheet_Destructor"},
    {0x466DEC, 0, "CreateImage"},
    {0x466E70, 0, "FreeImage"},
    {0x467384, 0, "FlushPalette"},
    {0x467ABC, 0, ""},
    {0x4680CC, 0, "GetBoardBitmapWidth"},
    {0x4680D8, 0, "GetBoardBitmapHeight"},
    {0x4683AC, 0, "GetCanvas"},
    {0x4683B8, 0, "GetAuroraBoardPixelLineAddress"},
    {0x4684C0, 8, ""},
    {0x4688B0, 4, ""},
    {0x471FBC, 0, "CallHarmonyStopSound"},
    {0x475740, 0, "GetFromList"},
    {0x47A0D0, 0, ""},
    {0x4892AC, 12, "DrawText"},
    {0x48B408, 0, "CallHarmonyPlayMusic"},
    {0x48B4E0, 0, "CallHarmonyFadeOutMusic"},
    {0x48B538, 0, "CallHarmonyPlaySound"},
    {0x48CD40, 0, ""},
    {0x497244, 0, ""},
    {0x4974F4, 0, ""},
    {0x499800, 0, ""},
    {0x49A04C, 0, "ExecuteBattlerAction"},
    {0x4A6014, 0, "GetPartyMember"},
    {0x4AB8B4, 0, ""},
    {0x4BF550, 0, ""},
    {0x4BF5E4, 0, "ShowDamage"},
    {0x4BFB28, 0, "GetATK"},
    {0x4BFBF4, 0, "GetDEF"},
    {0x4BFCC0, 0, "GetINT"},
    {0x4BFD5C, 0, "GetAGI"},
    {0x4C1964, 48, ""},
    {0x4C1AD8, 40, ""},
    {0x4C1C20, 0, ""},
    {0x4C1E6C, 0, ""},
    {0x4C43EC, 12, ""},
    {0x4C445C, 0, ""},
    {0x4C46E8, 0, ""},
    {0x4C47C4, 0, ""},
};

const DWORD OBJECT_GLOBALS[] = {
    0x4CDAEC, 0x4CDB14, 0x4CDB24, 0x4CDB74, 0x4CDB94, 0x4CDBC4,
    0x4CDBF4, 0x4CDC0C, 0x4CDC1C, 0x4CDC60, 0x4CDC7C, 0x4CDD14,
    0x4CDD38, 0x4CDD4C, 0x4CDD54, 0x4CDD60, 0x4CDD74, 0x4CDDC8,
    0x4CDE4C, 0x4CDE54, 0x4CDE64, 0x4CDE84, 0x4CDF3C, 0x4CDFCC,
    0x4CE008, 0x4CE048, 0x4CDCB4, 0x4CDD80, 0x4CDE0C, 0x4CDE44,
};
// isBattleTest, isTestPlay, showTitle: one level of indirection fewer, and they
// must read false.
const DWORD BOOL_GLOBALS[] = {0x4CDCB8, 0x4CDD50, 0x4CDF90};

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

// The RPG_RT routines that do real work; the rest only return 0.
bool implemented(DWORD address, CONTEXT* ctx, DWORD& result) {
  char** slot = reinterpret_cast<char**>(ctx->Eax);
  char* source = reinterpret_cast<char*>(ctx->Edx);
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
    default:
      return false;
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
        printf("stub: %06lX %s (eax=%08lX edx=%08lX ecx=%08lX)\n", at, s.name,
               ctx->Eax, ctx->Edx, ctx->Ecx);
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
bool guarded(const char* name, F call) {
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
      reinterpret_cast<DWORD>(here.AllocationBase) != 0x400000 ||
      !VirtualProtect(reinterpret_cast<void*>(CODE_BEGIN),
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
  *reinterpret_cast<int*>(actor + ACTOR_ID_AT) = id;
  set_string(entry + DB_ACTOR_NAME_AT, name);
  set_string(actor + ACTOR_NAME_AT, "\x01");
  set_string(actor + ACTOR_DEGREE_AT, "\x01");
  database->items[id - 1] = entry;
  actors->items[id - 1] = actor;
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
struct Parameter {
  int type;
  double number;
  char text[200];
};
struct Comment {
  char command[200];
  int count;
  Parameter parameters[100];
};
static_assert(sizeof(Parameter) == 216 && sizeof(Comment) == 21808,
              "layout differs from the SDK's");
enum { PARAM_NUMBER, PARAM_STRING, PARAM_TOKEN };

// `@name p1, p2`: DynRPG's event-comment rules, as in mruby-rpg2k's
// Game::DynRPG.parse (without actor names).
// FreeBASIC's Val(): the leading decimal number, 0 if there is none.
double val(const char* s) {
  const char* digits = s + (*s == '-');
  if (!isdigit((unsigned char)*digits) && *digits != '.')
    return 0;
  if (*digits == '0' && (digits[1] == 'x' || digits[1] == 'X'))
    return 0;
  return strtod(s, nullptr);
}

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

// DynRPG 0.20's ParseComment (loader/dynloader.bas): bytewise, ASCII-only
// lowercasing, spaces and line breaks ignored outside the command.
void parse_comment(const char* text, Comment& out) {
  memset(&out, 0, sizeof(out));
  if (*text != '@')
    return;
  auto lower = [](char c) { return c >= 'A' && c <= 'Z' ? char(c + 32) : c; };
  auto blank = [](char c) { return c == ' ' || c == '\r' || c == '\n'; };
  const char* p = text + 1;
  for (unsigned n = 0; *p && *p != ' '; ++p)
    if (n + 1 < sizeof(out.command))
      out.command[n++] = lower(*p);
  if (!*p)
    return;
  int derefs = 0;
  bool hero = false;
  while (out.count < 100 && *++p) {
    if (blank(*p))
      continue;
    if (*p == 'v' || *p == 'V') {
      ++derefs;
      continue;
    }
    if ((*p == 'n' || *p == 'N') && !derefs && !hero) {
      hero = true;
      continue;
    }
    Parameter& param = out.parameters[out.count++];
    const size_t room = sizeof(param.text) - 1;
    size_t n = 0;
    if (isdigit((unsigned char)*p) || *p == '.' || *p == '-') {
      std::string digits;
      for (; *p && *p != ','; ++p)
        if (!blank(*p))
          digits.push_back(*p);
      double number = val(digits.c_str());
      for (; derefs; --derefs)
        number = variable(static_cast<int>(number));
      if (hero) {
        param.type = PARAM_STRING;
        strncpy(param.text, actor_name(static_cast<int>(number)), room);
      } else {
        param.type = PARAM_NUMBER;
        param.number = number;
      }
      hero = false;
    } else if (*p == '"') {
      param.type = PARAM_STRING;
      for (++p; *p; ++p) {
        if (*p == '\r' || *p == '\n')
          continue;
        if (*p == '"' && p[1] != '"') {
          while (*p && *p != ',')
            ++p;
          break;
        }
        if (*p == '"')
          ++p;
        if (n < room)
          param.text[n++] = *p;
      }
      derefs = 0;
      hero = false;
    } else {
      param.type = PARAM_TOKEN;
      if (hero)
        param.text[n++] = 'n';
      for (int i = 0; i < derefs && n < room; ++i)
        param.text[n++] = 'v';
      for (; *p && *p != ','; ++p)
        if (!blank(*p) && n < room)
          param.text[n++] = lower(*p);
      derefs = 0;
      hero = false;
    }
    if (!*p)
      break;
  }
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
      parse_comment(text, parsed);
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
