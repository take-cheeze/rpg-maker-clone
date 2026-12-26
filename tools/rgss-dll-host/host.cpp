// Calls functions of Windows DLLs for the engine's Win32API (protocol.hpp).
// Standalone 32-bit Windows program (MinGW, run natively or under Wine); not
// part of the engine.
#include <windows.h>

#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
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

DWORD effect_thread = 0;

__attribute__((noreturn)) void leave_effect() {
  ExitThread(1);
}

LONG CALLBACK on_exception(EXCEPTION_POINTERS* info) {
  if (GetCurrentThreadId() == effect_thread &&
      (info->ExceptionRecord->ExceptionCode & 0xC0000000) == 0xC0000000) {
    fprintf(stderr, "rgss-dll-host: the effect faulted (%08lX at %p)\n",
            info->ExceptionRecord->ExceptionCode,
            info->ExceptionRecord->ExceptionAddress);
    info->ContextRecord->Eip = reinterpret_cast<DWORD>(&leave_effect);
    return EXCEPTION_CONTINUE_EXECUTION;
  }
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

// A 24-bit picture with a device context, as NScripter keeps its own.
struct Picture {
  HDC dc = CreateCompatibleDC(nullptr);
  HBITMAP bitmap = nullptr;
  HGDIOBJ before = nullptr;
  void* bits = nullptr;

  Picture(int width, int height, const std::string& pixels) {
    BITMAPINFO info = {};
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 24;
    bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!bitmap)
      return;
    before = SelectObject(dc, bitmap);
    memcpy(bits, pixels.data(), pixels.size());
  }
  ~Picture() {
    if (bitmap) {
      SelectObject(dc, before);
      DeleteObject(bitmap);
    }
    DeleteDC(dc);
  }
};

// An NScripter effect: it draws on the "screen" in a loop of its own until its
// time is up, so it runs on a thread and the engine asks how far it is.
struct Effect {
  uint32_t function, width, height, ms;
  std::string args, shown;
  Picture screen, before, after;
  RECT rect;
  HANDLE thread = nullptr;
  DWORD began = GetTickCount();

  Effect(uint32_t function,
         const std::string& args,
         uint32_t width,
         uint32_t height,
         uint32_t ms,
         const std::string& old_pixels,
         const std::string& new_pixels)
      : function(function),
        width(width),
        height(height),
        ms(ms),
        args(args),
        shown(old_pixels),
        screen(width, height, old_pixels),
        before(width, height, old_pixels),
        after(width, height, new_pixels),
        rect{0, 0, LONG(width) - 1, LONG(height) - 1} {}

  static DWORD WINAPI run(void* self) {
    Effect& e = *static_cast<Effect*>(self);
    const auto word = [](const void* p) {
      return uint32_t(reinterpret_cast<uintptr_t>(p));
    };
    const uint32_t args[] = {word(e.screen.dc),   word(e.before.dc),
                             word(e.after.dc),    word(e.before.bits),
                             word(e.after.bits),  word(&e.rect),
                             word(e.args.data()), e.ms};
    invoke(e.function, args, 8);
    GdiFlush();
    return 0;
  }

  bool start() {
    if (!screen.bitmap || !before.bitmap || !after.bitmap)
      return false;
    thread = CreateThread(nullptr, 0, run, this, CREATE_SUSPENDED,
                          &effect_thread);
    return thread && ResumeThread(thread) != DWORD(-1);
  }

  // Whether it still draws; one far over its time is stopped.
  bool running() {
    if (WaitForSingleObject(thread, 0) == WAIT_OBJECT_0)
      return false;
    if (GetTickCount() - began < ms + 10000)
      return true;
    fputs("rgss-dll-host: the effect does not end; stopped\n", stderr);
    TerminateThread(thread, 1);
    WaitForSingleObject(thread, 1000);
    return false;
  }

  ~Effect() {
    if (thread)
      CloseHandle(thread);
    effect_thread = 0;
  }
};

struct Host {
  std::unique_ptr<Effect> effect;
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
  // Ruby extensions run only in rgss-dll-emu, effects only here.
  bool other(const std::string& line) {
    if (line == "S")
      return effect_frame();
    char name[256];
    unsigned width = 0, height = 0, ms = 0;
    int args = 0, args_end = 0, at = 0;
    if (effect ||
        sscanf(line.c_str(), "S %255s %n%*s%n %u %u %u %n", name, &args,
               &args_end, &width, &height, &ms, &at) != 4)
      return false;
    const uint32_t function = find(dll_key(unescape(name)), "Effect");
    const size_t size = size_t(width) * height * 8;
    if (!function || !picture_size(width, height) ||
        line.size() != at + 2 * size + 1)
      return false;
    const auto picture = [&](size_t from) {
      return rgba_to_dib24(from_hex(line.substr(from, size)), width, height);
    };
    effect.reset(new Effect(
        function, from_hex(line.substr(args, args_end - args)), width, height,
        ms, picture(at), picture(at + size + 1)));
    if (!effect->start()) {
      effect.reset();
      return false;
    }
    printf("\n\x01R 1\n");
    return true;
  }
  bool effect_frame() {
    if (effect && effect->running()) {
      std::string now(static_cast<const char*>(effect->screen.bits),
                      effect->shown.size());
      if (now == effect->shown) {
        printf("\n\x01R u\n");
      } else {
        effect->shown = now;
        reply_picture(dib24_to_rgba(now, effect->width, effect->height));
      }
      return true;
    }
    effect.reset();
    printf("\n\x01R n\n");
    return true;
  }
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
