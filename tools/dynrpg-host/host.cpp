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
    0x4CDAEC, 0x4CDB14, 0x4CDB24, 0x4CDB74, 0x4CDB94, 0x4CDBC4, 0x4CDBF4,
    0x4CDC0C, 0x4CDC1C, 0x4CDC60, 0x4CDC7C, 0x4CDD14, 0x4CDD38, 0x4CDD4C,
    0x4CDD54, 0x4CDD60, 0x4CDD74, 0x4CDDC8, 0x4CDE4C, 0x4CDE54, 0x4CDE64,
    0x4CDE84, 0x4CDF3C, 0x4CDFCC, 0x4CE008, 0x4CE048,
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

void* from_list(const Catalog* catalog, int id) {
  if ((catalog != catalog_at(DB_ACTORS_GLOBAL) &&
       catalog != catalog_at(ACTORS_GLOBAL)) ||
      id < 1 || id > catalog->list->count)
    return nullptr;
  return catalog->list->items[id - 1];
}

void play_sound(const Sound* sound) {
  if (sound)
    printf("sound: play %s volume %d speed %d pan %d\n",
           sound->filename ? sound->filename : "", sound->volume, sound->speed,
           sound->pan);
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

void print_state() {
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
  return true;
}

bool build_catalogs() {
  for (DWORD global : {DB_ACTORS_GLOBAL, ACTORS_GLOBAL}) {
    Catalog* catalog = catalog_at(global);
    catalog->list = static_cast<List*>(block());
    if (!catalog->list ||
        !(catalog->list->items = static_cast<void**>(block())))
      return false;
  }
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
bool set_actor(int id, const char* name) {
  if (id < 1 || id > MAX_ACTORS)
    return false;
  List* database = catalog_at(DB_ACTORS_GLOBAL)->list;
  List* actors = catalog_at(ACTORS_GLOBAL)->list;
  BYTE* entry = static_cast<BYTE*>(calloc(1, DB_ACTOR_SIZE));
  BYTE* actor = static_cast<BYTE*>(calloc(1, ACTOR_SIZE));
  *reinterpret_cast<int*>(actor + ACTOR_ID_AT) = id;
  set_string(entry + DB_ACTOR_NAME_AT, name);
  set_string(actor + ACTOR_NAME_AT, name);
  database->items[id - 1] = entry;
  actors->items[id - 1] = actor;
  if (id > database->count)
    database->count = actors->count = id;
  for (void*& member : party) {
    if (member)
      continue;
    member = actor;
    break;
  }
  return true;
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

bool space(char c) {
  return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

// `@name p1, p2`: DynRPG's event-comment rules, as in mruby-rpg2k's
// Game::DynRPG.parse (without actor names).
void parse_comment(const char* text, Comment& out) {
  memset(&out, 0, sizeof(out));
  if (*text != '@')
    return;
  const char* p = text + 1;
  for (unsigned n = 0; *p && !space(*p); ++p)
    if (n + 1 < sizeof(out.command))
      out.command[n++] = tolower(*p);
  while (space(*p))
    ++p;
  while (*p && out.count < 100) {
    Parameter& param = out.parameters[out.count++];
    while (space(*p))
      ++p;
    unsigned n = 0;
    if (*p == '"') {
      param.type = PARAM_STRING;
      for (++p; *p; ++p) {
        if (*p == '"' && *++p != '"')
          break;
        if (n + 1 < sizeof(param.text))
          param.text[n++] = *p;
      }
      while (*p && *p != ',')
        ++p;
    } else {
      for (; *p && *p != ','; ++p)
        if (!space(*p) && n + 1 < sizeof(param.text))
          param.text[n++] = tolower(*p);
      char* end;
      param.number = strtod(param.text, &end);
      unsigned v = 0;
      while (param.text[v] == 'v')
        ++v;
      if (n && !*end) {
        param.type = PARAM_NUMBER;
      } else if (v && isdigit(param.text[v])) {
        int id = atoi(param.text + v);
        while (v--)
          id = variable(id);
        param.type = PARAM_NUMBER;
        param.number = id;
      } else {
        param.type = PARAM_TOKEN;
      }
    }
    if (*p == ',')
      ++p;
  }
}

typedef bool (
    *OnComment)(const char*, const Comment*, void*, void*, int, int, int, int*);

// Runs the actions after the plugin path, in order; false on a bad one.
bool run_actions(HMODULE plugin, int argc, char** argv) {
  static Comment parsed;
  static BYTE script_line[24], script_data[BLOCK];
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
        "usage: dynrpg-host <plugin.dll> [--set ID=VALUE | --actor ID=NAME | "
        "--sound SLOT=FILE | --new-game | --comment TEXT]...\n",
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
