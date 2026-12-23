// Test DLL for host.cpp and emu.cpp: what a script's Win32API calls reach.
#include <windows.h>

#include <cstdio>
#include <cstring>

static int counter = 0;

extern "C" {
// stdcall, as Win32API expects; test.bash links with --kill-at for the plain
// names.
__declspec(dllexport) int __stdcall Add(int a, int b) {
  return a + b;
}

// Writes into the caller's buffer and returns the length.
__declspec(dllexport) int __stdcall Upcase(char* text, int size) {
  int n = 0;
  for (; n < size && text[n]; ++n)
    if (text[n] >= 'a' && text[n] <= 'z')
      text[n] -= 'a' - 'A';
  return n;
}

// State kept between calls, and a pointer handed back for a later call.
__declspec(dllexport) const char* __stdcall Count() {
  static char text[32];
  snprintf(text, sizeof(text), "count %d", ++counter);
  return text;
}

__declspec(dllexport) int __stdcall Length(const char* text) {
  return text ? int(strlen(text)) : -1;
}

// cdecl: the caller's stack must survive either convention.
__declspec(dllexport) int Negate(int a) {
  printf("fixture: negate %d\n", a);
  return -a;
}

__declspec(dllexport) int __stdcall Crash() {
  return *reinterpret_cast<volatile int*>(0);
}
}
