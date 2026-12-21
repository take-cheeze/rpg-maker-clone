// Test plugin for host.cpp, written without the DynRPG SDK: it touches RPG_RT
// the way an SDK plugin does.
#include <windows.h>

#include <cstdio>

// As in the SDK headers: a reference bound through two globals during static
// initialisation.
static void*& fake_system = (**reinterpret_cast<void***>(0x4CDC7C));
static bool& fake_test_play = (**reinterpret_cast<bool**>(0x4CDD50));

extern "C" {
__declspec(dllexport) int linkVersion = 3;

__declspec(dllexport) bool onStartup(char* name) {
  printf("fixture: onStartup %s system=%d testPlay=%d\n", name,
         fake_system != nullptr, fake_test_play);
  // Delphi register call with two stack arguments the callee pops; a wrong pop
  // count shows up as a changed ESP.
  unsigned before, after, a, d, c;
  asm volatile("movl %%esp, %0; pushl $1; pushl $2; call *%%esi; movl %%esp, %1"
               : "=&D"(before), "=&b"(after), "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4684C0)
               : "cc", "memory");
  printf("fixture: stack balanced=%d result=%u\n", before == after, a);
  MessageBoxA(nullptr, "hello", "fixture", MB_OK);
  return true;
}

__declspec(dllexport) void onInitFinished() {
  int* volatile missing = nullptr;
  printf("fixture: read %d\n", *missing);
}
}
