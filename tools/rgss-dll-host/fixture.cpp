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

// A Bitmap by its `object_id`, found the way tktk_bitmap.dll finds one: twice
// the id is the object, whose data leads to the rows. Inverts the top-left
// pixel's colour and returns the width, or -1 if that is no Bitmap.
__declspec(dllexport) int __stdcall InvertCorner(unsigned id) {
  unsigned* object = reinterpret_cast<unsigned*>(id * 2);
  if (object[0] != 0x222)
    return -1;
  unsigned* info = reinterpret_cast<unsigned**>(object[4])[2];
  BITMAPINFOHEADER* header = reinterpret_cast<BITMAPINFOHEADER*>(info[2]);
  unsigned char* top = reinterpret_cast<unsigned char*>(info[3]);
  for (int i = 0; i < 3; ++i)
    top[i] = 255 - top[i];
  return header->biWidth;
}

// A struct with a string's address in it, as [length, buffer].pack('Lp') makes.
__declspec(dllexport) int __stdcall FillName(unsigned* record) {
  return snprintf(reinterpret_cast<char*>(record[1]), record[0], "name %u",
                  record[0]);
}

__declspec(dllexport) int __stdcall Twice(int a) {
  return 2 * a;
}

// Calls the function it is given.
__declspec(dllexport) int __stdcall Apply(int(__stdcall* function)(int),
                                          int a) {
  return function(a) + 1;
}

__declspec(dllexport) int __stdcall Crash() {
  return *reinterpret_cast<volatile int*>(0);
}
}
