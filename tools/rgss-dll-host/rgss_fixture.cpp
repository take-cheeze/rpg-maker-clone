// Test DLL for rgss-dll-emu of the other kind: called through Win32API with
// `object_id * 2` for objects, it reaches Ruby at fixed offsets inside
// RGSS301.dll, whose module handle the script hands it.
#include <windows.h>

typedef unsigned long VALUE;

static VALUE (*ivar_get)(VALUE, VALUE);
static VALUE (*ivar_set)(VALUE, VALUE, VALUE);
static VALUE (*ary_entry)(VALUE, long);
static VALUE (*str_new_cstr)(const char*);

extern "C" {
__declspec(dllexport) void Initialize(HMODULE rgss) {
  char* base = reinterpret_cast<char*>(rgss);
  ivar_get = reinterpret_cast<VALUE (*)(VALUE, VALUE)>(base + 0x341F0);
  ivar_set = reinterpret_cast<VALUE (*)(VALUE, VALUE, VALUE)>(base + 0x34230);
  ary_entry = reinterpret_cast<VALUE (*)(VALUE, long)>(base + 0x89CC0);
  str_new_cstr = reinterpret_cast<VALUE (*)(const char*)>(base + 0x365B0);
}

__declspec(dllexport) VALUE Hello() {
  return str_new_cstr("hello from the DLL");
}

// Sums @x of each object and marks the last one.
__declspec(dllexport) int SumX(int count, VALUE objects) {
  int sum = 0;
  for (int i = 0; i < count; ++i) {
    VALUE object = ary_entry(objects, i);
    sum += long(ivar_get(object, str_new_cstr("@x"))) >> 1;
    if (i == count - 1)
      ivar_set(object, str_new_cstr("@last"), 2 /* true */);
  }
  return sum;
}
}
