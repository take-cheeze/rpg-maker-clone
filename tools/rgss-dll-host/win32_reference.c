// What Windows answers to the calls that the engine's Ruby stand-ins take over
// (mruby-rpgxp/mrblib/gdi32.rb, win32_system.rb, win32_user.rb). test.bash runs
// it under Wine against win32_reference.txt, and scripts/rpgxp/win32_check.rb
// makes the same calls of the stand-ins and compares with the same file. GDI
// leaves a pixel's fourth byte undefined, so it is left out.
#include <windows.h>

#include <stdio.h>
#include <string.h>

static void hex(const void* bytes, int count) {
  for (int i = 0; i < count; ++i)
    printf("%02x", ((const BYTE*)bytes)[i]);
  putchar('\n');
}

static void write_file(const char* name, const char* text) {
  FILE* file = fopen(name, "wb");
  fputs(text, file);
  fclose(file);
}

static void keys(void) {
  // Shift, Ctrl, Caps Lock. Not Shift with Caps Lock: Windows types a small
  // letter then, Wine a capital one.
  static const BYTE held[5][3] = {
      {0, 0, 0}, {0x80, 0, 0}, {0, 0, 1}, {0, 0x80, 0}, {0x80, 0x80, 0}};
  // The keys of a US keyboard that type something, the arrows and F1 to F12.
  for (int key = 0; key < 256; ++key) {
    if (!(key == 8 || key == 9 || key == 13 || key == 27 || key == 32 ||
          (key >= 0x21 && key <= 0x28) || (key >= 0x30 && key <= 0x39) ||
          (key >= 0x41 && key <= 0x5A) || (key >= 0x60 && key <= 0x7B) ||
          key >= 0xBA))
      continue;
    if (key >= 0xE3 || (key >= 0xC1 && key <= 0xDA))
      continue;
    const UINT scan = MapVirtualKeyA(key, 0);
    printf("key %02x: %x %x", key, scan, MapVirtualKeyA(key, 2));
    for (int i = 0; i < 5; ++i) {
      BYTE state[256] = {0};
      WCHAR wide[4] = {0};
      WORD narrow = 0;
      state[VK_SHIFT] = held[i][0];
      state[VK_CONTROL] = held[i][1];
      state[VK_CAPITAL] = held[i][2];
      printf(" %d", ToUnicode(key, scan, state, wide, 4, 0));
      printf(":%x", wide[0]);
      printf(" %d", ToAscii(key, scan, state, &narrow, 0));
      printf(":%x", narrow);
    }
    putchar('\n');
  }
  printf("layout: %x\n", (unsigned)(ULONG_PTR)GetKeyboardLayout(0));
}

static void sections(void) {
  static const char* const file = ".\\reference.ini";
  char buffer[32];
  WCHAR wide[16];
  write_file("reference.ini",
             "[A]\r\nx = 1 \r\n;c=2\r\nplain\r\n\r\ny=\"q\"\r\n[B b]\r\n"
             "[C]\r\nz=3\r\n");
#define ASK(call)                \
  memset(buffer, 0x7E, 32);      \
  printf("section: %lu ", call); \
  hex(buffer, 32)
  ASK(GetPrivateProfileSectionNamesA(buffer, 32, file));
  ASK(GetPrivateProfileSectionA("a", buffer, 32, file));
  ASK(GetPrivateProfileSectionA("A", buffer, 6, file));
  ASK(GetPrivateProfileSectionA("B b", buffer, 32, file));
  ASK(GetPrivateProfileSectionA("none", buffer, 32, file));
  printf("write: %d", WritePrivateProfileSectionA("A", "k=1\0l = 2\0", file));
  printf(" %d", WritePrivateProfileSectionA("New", "n=5\0", file));
  printf(" %d\n", WritePrivateProfileSectionA("C", NULL, file));
  ASK(GetPrivateProfileSectionNamesA(buffer, 32, file));
  ASK(GetPrivateProfileSectionA("A", buffer, 32, file));
#define ASK_WIDE(call)        \
  memset(wide, 0x7E, 32);     \
  printf("wide: %lu ", call); \
  hex(wide, 32)
  ASK_WIDE(GetPrivateProfileStringW(L"A", L"k", L"d", wide, 16,
                                    L".\\reference.ini"));
  ASK_WIDE(GetPrivateProfileStringW(L"A", L"q", L"def", wide, 3,
                                    L".\\reference.ini"));
}

static void searches(void) {
  static const char* const masks[] = {
      "found\\*",     "found\\*.*", "found\\*.txt", "found/?.txt",
      "found\\SUB.D", "found",      "found\\",      "found\\zz*",
      "nodir\\*",     "found\\*.",  "found\\no?xt"};
  CreateDirectoryA("found", NULL);
  CreateDirectoryA("found\\Sub.d", NULL);
  write_file("found\\b.txt", "hello");
  write_file("found\\A.TXT", "");
  write_file("found\\noext", "");
  for (int i = 0; i < 11; ++i) {
    WIN32_FIND_DATAA data;
    printf("find %s:", masks[i]);
    HANDLE search = FindFirstFileA(masks[i], &data);
    if (search == INVALID_HANDLE_VALUE) {
      printf(" none %lu\n", GetLastError());
      continue;
    }
    do
      printf(" %s,%lx,%lu", data.cFileName, data.dwFileAttributes,
             data.nFileSizeLow);
    while (FindNextFileA(search, &data));
    printf(" end %lu", GetLastError());
    printf(" %d\n", FindClose(search));
  }
}

typedef struct {
  BITMAPINFOHEADER header;
  DWORD masks[4];
} Info;

static void get(HDC dc,
                HBITMAP bitmap,
                int start,
                int lines,
                LONG width,
                LONG height,
                int bits) {
  Info info = {{40, width, height, 1, bits}};
  BYTE out[128];
  const int depth = bits / 8, stride = (width * depth + 3) / 4 * 4;
  memset(out, 0x7E, sizeof(out));
  const int got =
      GetDIBits(dc, bitmap, start, lines, out, (BITMAPINFO*)&info, 0);
  printf("bits: %d", got);
  for (int y = 0; y < got; ++y)
    for (int x = 0; x < width; ++x) {
      const BYTE* pixel = out + y * stride + x * depth;
      printf(" %02x%02x%02x", pixel[2], pixel[1], pixel[0]);
    }
  putchar('\n');
}

static void drawing(void) {
  static const DWORD pixels[6] = {0x112233, 0x445566, 0x778899,
                                  0xAABBCC, 0xDDEEFF, 0x010203};
  Info info = {{40, 3, 2, 1, 32}};
  HDC window = GetDC(NULL);
  HDC from = CreateCompatibleDC(window), to = CreateCompatibleDC(window);
  HBITMAP small = CreateCompatibleBitmap(window, 3, 2);
  HBITMAP large = CreateCompatibleBitmap(window, 6, 4);
  printf("set: %d\n",
         SetDIBits(window, small, 0, 2, pixels, (BITMAPINFO*)&info, 0));
  get(window, small, 0, 2, 3, 2, 32);
  get(window, small, 1, 1, 3, 2, 32);
  get(window, small, 0, 2, 3, -2, 32);
  get(window, small, 0, 1, 3, -2, 32);
  get(window, small, 0, 2, 3, 2, 24);
  HGDIOBJ first = SelectObject(from, small);
  printf("select: %d", first != NULL);
  printf(" %d", SelectObject(from, small) == small);
  SelectObject(to, large);
  printf(" %d\n", SelectObject(to, (HGDIOBJ)0x1230) != NULL);
  BitBlt(to, 0, 0, 6, 4, NULL, 0, 0, BLACKNESS);
  printf("blt: %d", BitBlt(to, 1, 1, 3, 2, from, 0, 0, SRCCOPY));
  printf(" %d\n", BitBlt(to, 4, 0, 3, 2, from, 1, 0, SRCCOPY));
  get(window, large, 0, 4, 6, -4, 32);
  printf("invert: %d\n", BitBlt(to, 0, 1, 3, 2, from, 0, 0, SRCINVERT));
  get(window, large, 0, 4, 6, -4, 32);
  BitBlt(to, 0, 0, 6, 4, NULL, 0, 0, WHITENESS);
  SetStretchBltMode(to, COLORONCOLOR);
  printf("stretch: %d\n",
         StretchBlt(to, 0, 0, 6, 4, from, 0, 0, 3, 2, SRCCOPY));
  get(window, large, 0, 4, 6, -4, 32);
  BitBlt(to, 0, 0, 6, 4, NULL, 0, 0, BLACKNESS);
  printf("draw: %d", StretchDIBits(to, 1, 0, 3, 2, 0, 0, 3, 2, pixels,
                                   (BITMAPINFO*)&info, 0, SRCCOPY));
  printf(" %d\n", StretchDIBits(to, 0, 3, 2, 1, 1, 0, 2, 1, pixels,
                                (BITMAPINFO*)&info, 0, SRCCOPY));
  get(window, large, 0, 4, 6, -4, 32);
  memset(&info, 0, sizeof(info));
  info.header.biSize = 40;
  printf("header: %d ",
         GetDIBits(window, large, 0, 0, NULL, (BITMAPINFO*)&info, 0));
  hex(&info, 24);
  printf("delete: %d", DeleteDC(to));
  printf(" %d", DeleteObject(large));
  printf(" %d\n", DeleteObject((HGDIOBJ)0x1230));
}

static void uuids(void) {
  UUID id;
  const char* texts[] = {"557cf406-1a04-11d3-9a73-0000f81ef32e", "557cf406"};
  for (int i = 0; i < 2; ++i) {
    memset(&id, 0, sizeof(id));
    printf("uuid: %ld ", UuidFromStringA((RPC_CSTR)texts[i], &id));
    hex(&id, 16);
  }
  const WCHAR* classes[] = {L"{557cf406-1a04-11d3-9a73-0000f81ef32e}",
                            L"{557cf406}"};
  for (int i = 0; i < 2; ++i) {
    memset(&id, 0, sizeof(id));
    printf("class: %ld ", CLSIDFromString(classes[i], &id));
    // What a refused text leaves there is not looked at.
    if (i == 1)
      memset(&id, 0, sizeof(id));
    hex(&id, 16);
  }
}

static void registry(void) {
  HKEY key;
  DWORD size = 0;
  printf("registry: %ld ",
         RegOpenKeyExA(HKEY_LOCAL_MACHINE, "SOFTWARE\\No such key", 0, KEY_READ,
                       &key));
  printf("%ld ",
         RegQueryValueExA(NULL, "No such value", NULL, NULL, NULL, &size));
  printf("%ld\n", RegCloseKey(NULL));
}

int main(void) {
  keys();
  sections();
  searches();
  drawing();
  uuids();
  registry();
  return 0;
}
