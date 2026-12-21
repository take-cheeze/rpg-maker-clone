// Loads one DynRPG plugin DLL outside RPG_RT.exe and runs onStartup /
// onInitFinished, reporting every access to RPG_RT it makes. Standalone 32-bit
// Windows program (MinGW, run natively or under Wine); not part of the engine.
#include <windows.h>

#include <cstdio>
#include <cstring>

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

unsigned stubbed = 0, faults = 0;
void* recovery[5];
bool recovering = false;

__attribute__((noreturn)) void abandon() {
  __builtin_longjmp(recovery, 1);
}

LONG CALLBACK on_exception(EXCEPTION_POINTERS* info) {
  const EXCEPTION_RECORD* rec = info->ExceptionRecord;
  CONTEXT* ctx = info->ContextRecord;
  if (rec->ExceptionCode != EXCEPTION_ACCESS_VIOLATION)
    return EXCEPTION_CONTINUE_SEARCH;
  const DWORD target = rec->ExceptionInformation[1], at = ctx->Eip;

  if (at == target && at >= CODE_BEGIN && at < CODE_END) {
    // A call into RPG_RT: return 0 to the caller.
    for (const Stub& s : STUBS) {
      if (s.address != at)
        continue;
      const DWORD* stack = reinterpret_cast<const DWORD*>(ctx->Esp);
      printf("stub: %06lX %s (eax=%08lX edx=%08lX ecx=%08lX)\n", at, s.name,
             ctx->Eax, ctx->Edx, ctx->Ecx);
      ctx->Eip = stack[0];
      ctx->Esp += 4 + s.pop;
      ctx->Eax = ctx->Edx = 0;
      ++stubbed;
      return EXCEPTION_CONTINUE_EXECUTION;
    }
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
    return false;
  }
  recovering = true;
  call();
  recovering = false;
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

}  // namespace

// Exit status: 0 ran cleanly, 1 could not load, 2 the plugin refused to start,
// 3 ran but faulted.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  if (argc != 2) {
    fputs("usage: dynrpg-host <plugin.dll>\n", stderr);
    return 1;
  }
  if (!map_rpg_rt()) {
    fprintf(stderr,
            "dynrpg-host: cannot map RPG_RT's address range (error %lu)\n",
            GetLastError());
    return 1;
  }
  AddVectoredExceptionHandler(1, on_exception);

  // LoadLibrary searches the working directory for a bare name; pass a full
  // path instead.
  char path[MAX_PATH];
  if (!GetFullPathNameA(argv[1], MAX_PATH, path, nullptr))
    return 1;
  HMODULE plugin = LoadLibraryA(path);
  if (!plugin) {
    fprintf(stderr, "dynrpg-host: cannot load %s (error %lu)\n", path,
            GetLastError());
    return 1;
  }
  const int* version =
      reinterpret_cast<const int*>(GetProcAddress(plugin, "linkVersion"));
  if (!version || *version > LINK_VERSION) {
    fprintf(stderr,
            "dynrpg-host: %s is not a DynRPG plugin with link version <= %d\n",
            path, LINK_VERSION);
    return 1;
  }
  hook_import(plugin, "MessageBoxA", reinterpret_cast<void*>(&message_box));

  char* name = strrchr(path, '\\');
  name = name ? name + 1 : path;
  if (char* dot = strrchr(name, '.'))
    *dot = 0;

  bool refused = false;
  if (auto startup = reinterpret_cast<bool (*)(char*)>(
          GetProcAddress(plugin, "onStartup")))
    guarded("onStartup", [&] { refused = !startup(name); });
  if (!refused)
    if (auto init = reinterpret_cast<void (*)()>(
            GetProcAddress(plugin, "onInitFinished")))
      guarded("onInitFinished", [&] { init(); });

  printf("done: %u stubbed call(s), %u fault(s)%s\n", stubbed, faults,
         refused ? ", plugin refused to start" : "");
  // No FreeLibrary: a plugin's destructors would run against the fake objects.
  ExitProcess(refused ? 2 : faults ? 3 : 0);
}
