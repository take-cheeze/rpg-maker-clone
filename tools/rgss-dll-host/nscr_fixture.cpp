// Test DLL for NScripter's plugin functions (docs/nscr-dll.md), with the
// arguments NScripter gives them.
#include <windows.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>

static int step = 0;
static const char* layer_args = "";

extern "C" {
// exec_dll: the length of the arguments, and the arguments themselves.
__declspec(dllexport) int NScrPlugInMain(HINSTANCE,
                                         HWND,
                                         const char* args,
                                         int* number,
                                         char* text) {
  *number = -int(strlen(args)) + *number;
  strcpy(text, args);
  return 0;
}

// A layer: a square of the colour its arguments name, moving 8 pixels a step.
__declspec(dllexport) void Initialize(const char* args) {
  layer_args = args;
}

__declspec(dllexport) int Timer() {
  ++step;
  return 1;
}

__declspec(dllexport) int Message(const char* message,
                                  int* number,
                                  char* text) {
  *number = step;
  step = atoi(message);
  strcpy(text, layer_args);
  return 1;
}

__declspec(dllexport) void Draw(unsigned char* pixels, const RECT* rect) {
  const int width = rect->right + 1, height = rect->bottom + 1;
  const int stride = (width * 3 + 3) / 4 * 4;
  const int left = step * 8 % width;
  for (int y = 0; y < height && y < 40; ++y)
    for (int x = left; x < width && x < left + 40; ++x) {
      unsigned char* p = pixels + (height - 1 - y) * stride + x * 3;
      p[0] = p[1] = 0;
      p[2] = layer_args[0] == 'r' ? 255 : 0;
    }
}

// An effect: the new picture comes in from the left. "crash" faults.
__declspec(dllexport) void Effect(HDC screen,
                                  HDC,
                                  HDC after,
                                  const unsigned char*,
                                  const unsigned char*,
                                  const RECT* rect,
                                  const char* args,
                                  int ms) {
  if (!strcmp(args, "crash"))
    *reinterpret_cast<volatile int*>(0) = 1;
  const DWORD began = GetTickCount();
  for (;;) {
    const int passed = int(GetTickCount() - began);
    if (passed >= ms)
      return;
    BitBlt(screen, 0, 0, (rect->right + 1) * passed / ms, rect->bottom + 1,
           after, 0, 0, SRCCOPY);
    Sleep(5);
  }
}
}
