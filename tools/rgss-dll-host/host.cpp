// Calls functions of Windows DLLs for the engine's Win32API (protocol.hpp).
// Standalone 32-bit Windows program (MinGW, run natively or under Wine); not
// part of the engine.
#include <windows.h>

#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "protocol.hpp"

namespace {

void* recovery[5];
bool recovering = false;
DWORD fault_code = 0;
void* fault_at = nullptr;

__attribute__((noreturn)) void abandon() {
  __builtin_longjmp(recovery, 1);
}

LONG CALLBACK on_exception(EXCEPTION_POINTERS* info) {
  // Only faults; C++ exceptions and debug output pass by here too.
  if (!recovering || !(info->ExceptionRecord->ExceptionCode & 0x80000000) ||
      !(info->ExceptionRecord->ExceptionCode & 0x40000000))
    return EXCEPTION_CONTINUE_SEARCH;
  recovering = false;
  fault_code = info->ExceptionRecord->ExceptionCode;
  fault_at = info->ExceptionRecord->ExceptionAddress;
  info->ContextRecord->Eip = reinterpret_cast<DWORD>(&abandon);
  return EXCEPTION_CONTINUE_EXECUTION;
}

// Restores the stack itself, so stdcall and cdecl functions both work.
__attribute__((noinline)) uint32_t invoke(uint32_t address,
                                          const uint32_t* args,
                                          uint32_t count) {
  uint32_t result, c, d;
  asm volatile(
      "movl %%esp, %%esi\n"
      "1: testl %%ecx, %%ecx\n"
      "jz 2f\n"
      "decl %%ecx\n"
      "pushl (%%edx,%%ecx,4)\n"
      "jmp 1b\n"
      "2: call *%%eax\n"
      "movl %%esi, %%esp\n"
      : "=a"(result), "=c"(c), "=d"(d)
      : "a"(address), "c"(count), "d"(args)
      : "esi", "cc", "memory");
  return result;
}

struct Host {
  std::map<std::string, HMODULE> modules;
  const HANDLE heap = HeapCreate(HEAP_CREATE_ENABLE_EXECUTE, 0, 0);

  uint32_t find(const std::string& dll, const std::string& function) {
    auto it = modules.find(dll);
    if (it != modules.end())
      return reinterpret_cast<uint32_t>(
          GetProcAddress(it->second, function.c_str()));
    const char* name = windows_function(dll, function);
    return name ? reinterpret_cast<uint32_t>(
                      GetProcAddress(LoadLibraryA(dll.c_str()), name))
                : 0;
  }
  // Ruby extensions run only in rgss-dll-emu.
  bool other(const std::string&) { return false; }
  uint32_t put(const std::string& bytes) {
    // Scripts put machine code in strings and have it called.
    char* copy = static_cast<char*>(HeapAlloc(heap, 0, bytes.size()));
    if (!copy)
      return 0;
    memcpy(copy, bytes.data(), bytes.size());
    return reinterpret_cast<uint32_t>(copy);
  }
  void poke(uint32_t at, const std::string& bytes) {
    memcpy(reinterpret_cast<void*>(at), bytes.data(), bytes.size());
  }
  bool get(uint32_t at, size_t size, std::string& out) {
    if (__builtin_setjmp(recovery))
      return false;
    recovering = true;
    out.assign(reinterpret_cast<const char*>(at), size);
    recovering = false;
    return true;
  }
  void drop(uint32_t at) { HeapFree(heap, 0, reinterpret_cast<void*>(at)); }
  bool cstr(uint32_t at, std::string& out) {
    if (__builtin_setjmp(recovery))
      return false;
    recovering = true;
    out = reinterpret_cast<const char*>(at);
    recovering = false;
    return true;
  }
  bool call(uint32_t address,
            const std::vector<uint32_t>& args,
            uint32_t& result,
            std::string& error) {
    if (__builtin_setjmp(recovery)) {
      char text[64];
      snprintf(text, sizeof(text), "fault %08lX at %p", fault_code, fault_at);
      error = text;
      return false;
    }
    recovering = true;
    result = invoke(address, args.data(), args.size());
    recovering = false;
    return true;
  }
};

}  // namespace

// Exit status: 0 ran until stdin ended, 1 could not start.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  if (argc < 3 || strcmp(argv[1], "--serve")) {
    fputs("usage: rgss-dll-host --serve <plugin.dll>...\n", stderr);
    return 1;
  }
  // A DLL that cannot load must fail here, not behind a dialog.
  SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
  AddVectoredExceptionHandler(1, on_exception);
  Host host;
  for (int i = 2; i < argc; ++i) {
    // LoadLibrary searches the working directory for a bare name; pass a full
    // path instead.
    char path[MAX_PATH];
    HMODULE module = nullptr;
    if (GetFullPathNameA(argv[i], MAX_PATH, path, nullptr))
      module = LoadLibraryA(path);
    if (!module) {
      fprintf(stderr, "rgss-dll-host: cannot load %s (error %lu)\n", argv[i],
              GetLastError());
      return 1;
    }
    host.modules[dll_key(argv[i])] = module;
  }
  answer_calls(host);
  ExitProcess(0);
}
