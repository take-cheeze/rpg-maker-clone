// A DynRPG plugin that calls the runtime's functions and prints the answers.
// Under Wine they come from Wine's, so the test compares the two.
#define __USE_MINGW_ANSI_STDIO 0
#define __CRT__NO_INLINE
#include <fcntl.h>
#include <io.h>
#include <malloc.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/timeb.h>
#include <time.h>
#include <windows.h>

__declspec(dllexport) int linkVersion = 1;

static void show(const char* name, const char* text) {
  printf("%s: '%s'\n", name, text ? text : "(null)");
}

static void show_file(const char* path) {
  FILE* f = fopen(path, "rb");
  int c;
  printf("%s:", path);
  while ((c = fgetc(f)) != EOF)
    printf(c < 32 ? " %02x" : "%c", c);
  printf(" end %d\n", !!feof(f));
  fclose(f);
}

static void text(void) {
  char buffer[64], *end;
  printf("strtol: %ld", strtol(" -0x1fz", &end, 16));
  printf(" '%s' %ld %ld %ld\n", end, strtol("077", 0, 0),
         strtol("99999999999", 0, 10), strtol("zz", 0, 36));
  printf("strtoul: %lu %lu %lu\n", strtoul("4294967295", 0, 10),
         strtoul("99999999999", 0, 10), strtoul("-1", 0, 10));
  strcpy(buffer, ",a,,bc;d");
  for (end = strtok(buffer, ",;"); end; end = strtok(0, ",;"))
    show("strtok", end);
  show("strrchr", strrchr("a/b/c", '/'));
  show("strrchr", strrchr("abc", '/'));
  memset(buffer, '#', sizeof(buffer));
  strncpy(buffer, "abc", 6);
  buffer[8] = 0;
  printf("strncpy: '%s' %d '%s'\n", buffer, buffer[5], buffer + 6);
  strcat(buffer, "de");
  show("strncat", strncat(buffer, "fghi", 2));
  printf("_stricmp: %d %d %d\n", _stricmp("AbC", "aBc") == 0,
         _stricmp("a", "B") < 0, _strnicmp("abX", "ABy", 2));
  end = _strdup("copy");
  printf("_strdup: %s %d\n", end, (int)_msize(end));
  free(end);
  memset(buffer, 0, sizeof(buffer));
  end = _memccpy(buffer, "abcdef", 'c', 6);
  printf("_memccpy: %s %d\n", buffer, (int)(end - buffer));
  printf("_itoa: %s", _itoa(-42, buffer, 10));
  printf(" %s", _itoa(-1, buffer, 16));
  printf(" %s\n", _ultoa(4000000000u, buffer, 10));
  for (int c = 0; c < 128; ++c)
    printf("%x%x%x%x%x%x%x%x%x%s", !!isupper(c), !!islower(c), !!isdigit(c),
           !!isspace(c), !!ispunct(c), !!iscntrl(c), !!isxdigit(c),
           !!isalpha(c), !!isprint(c), c % 8 == 7 ? "\n" : " ");
  printf("tolower: %c%c\n", tolower('Q'), tolower('['));
}

static void numbers(void) {
  double whole, part = modf(-3.25, &whole);
  srand(7);
  printf("rand: %d", rand());
  printf(" %d %d\n", rand(), abs(-5));
  printf("floor: %g %g %g %g\n", floor(-1.5), ceil(-1.5), pow(2, 10),
         log10(1000));
  printf("modf: %g %g fmod: %g atof: %g\n", part, whole, fmod(7.5, 2),
         atof(" 1.5e2x"));
}

static void times(void) {
  time_t when = 86400 * 45 + 3661;
  struct tm t = *gmtime(&when);
  char buffer[64];
  printf("gmtime: %d %d %d %d:%d:%d %d %d\n", t.tm_year, t.tm_mon, t.tm_mday,
         t.tm_hour, t.tm_min, t.tm_sec, t.tm_wday, t.tm_yday);
  printf("strftime: %d",
         (int)strftime(buffer, sizeof(buffer), "%Y-%m-%d %H:%M:%S %A %B", &t));
  printf(" %s", buffer);
  printf(" %d", (int)strftime(buffer, 4, "%Y", &t));
  printf(" '%s'\n", buffer);
  t = *localtime(&when);
  printf("mktime: %d\n", (int)(mktime(&t) - when));
  // Four clocks that must agree.
  struct _timeb now;
  FILETIME file_time;
  SYSTEMTIME system_time;
  _ftime(&now);
  GetSystemTimeAsFileTime(&file_time);
  GetSystemTime(&system_time);
  ULARGE_INTEGER ticks = {{file_time.dwLowDateTime, file_time.dwHighDateTime}};
  const long long unix_time =
      (long long)(ticks.QuadPart / 10000000) - 11644473600LL;
  printf("clocks: %d %d %d\n", llabs(unix_time - now.time) < 3,
         llabs(time(0) - now.time) < 3,
         system_time.wYear == 1900 + gmtime(&now.time)->tm_year);
  LARGE_INTEGER rate, before, after;
  QueryPerformanceFrequency(&rate);
  QueryPerformanceCounter(&before);
  QueryPerformanceCounter(&after);
  printf("counter: %d %d\n", rate.QuadPart > 1000,
         after.QuadPart >= before.QuadPart);
}

static void files(void) {
  char buffer[64];
  FILE* f = fopen("runtime.txt", "wb");
  fputs("first\nsecond", f);
  fclose(f);
  f = fopen("runtime.txt", "rb");
  while (fgets(buffer, sizeof(buffer), f))
    printf("fgets: %d %d\n", (int)strlen(buffer), !!feof(f));
  printf("fseek: %d", fseek(f, -6, SEEK_END));
  printf(" %ld %d", ftell(f), !!feof(f));
  printf(" %c\n", fgetc(f));
  fclose(f);
  f = fopen("runtime.txt", "rb");
  const int fd = _fileno(f);
  struct _stati64 info;
  printf("_fstati64: %d", _fstati64(fd, &info));
  printf(" %d %d\n", (int)info.st_size, (info.st_mode & _S_IFMT) == _S_IFREG);
  printf("_lseeki64: %d", (int)_lseeki64(fd, 3, SEEK_SET));
  printf(" %d", _read(fd, buffer, 2));
  printf(" %c%c %d %d\n", buffer[0], buffer[1], (int)_telli64(fd),
         (int)_filelengthi64(fd));
  fclose(f);
  printf("CreateDirectory: %d", CreateDirectoryA("runtime.dir", 0));
  printf(" %d %d\n",
         (int)GetFileAttributesA("runtime.dir") & FILE_ATTRIBUTE_DIRECTORY,
         GetFileAttributesA("none") == INVALID_FILE_ATTRIBUTES);
  // In the game's folder by its absolute path.
  char path[MAX_PATH + 32];
  GetCurrentDirectoryA(MAX_PATH, path);
  strcat(path, "\\runtime.txt");
  f = fopen(path, "rb");
  printf("absolute: %d\n", f != 0);
  if (f)
    fclose(f);

  f = fopen("runtime.ini", "wb");
  fputs("; kept\r\n[One]\r\nA=1\r\nB = 2\r\n\r\n[Two]\r\nA=3\r\n", f);
  fclose(f);
  const char* ini = ".\\runtime.ini";
  printf("WritePrivateProfileString: %d",
         WritePrivateProfileStringA("one", "b", "22", ini));
  printf(" %d", WritePrivateProfileStringA("One", "C", "new", ini));
  printf(" %d", WritePrivateProfileStringA("Two", "A", 0, ini));
  printf(" %d\n", WritePrivateProfileStringA("Three", "D", "4", ini));
  WritePrivateProfileStringA(0, 0, 0, ini);
  GetPrivateProfileStringA("One", "B", "", buffer, sizeof(buffer), ini);
  printf("ini: %s", buffer);
  GetPrivateProfileStringA("One", "C", "", buffer, sizeof(buffer), ini);
  printf(" %s", buffer);
  GetPrivateProfileStringA("Two", "A", "gone", buffer, sizeof(buffer), ini);
  printf(" %s %d %d\n", buffer, GetPrivateProfileIntA("One", "A", 0, ini),
         GetPrivateProfileIntA("Three", "D", 0, ini));
  show_file("runtime.txt");
}

typedef int(__cdecl* Step)(void);
static int __cdecl fine(void) {
  printf(" fine");
  return 0;
}
static int __cdecl wrong(void) {
  printf(" wrong");
  return 9;
}

// What Visual C++'s runtime needs of Windows, and files by handle.
static void windows(void) {
  char buffer[64];
  WCHAR wide[64];
  WORD types[8];
  DWORD count = 0;
  HANDLE heap = HeapCreate(0, 0, 0);
  char* block = HeapAlloc(heap, HEAP_ZERO_MEMORY, 10);
  printf("heap: %d %d", block[9], (int)HeapSize(heap, 0, block));
  strcpy(block, "kept");
  block = HeapReAlloc(heap, HEAP_ZERO_MEMORY, block, 5000);
  printf(" %s %d %d", block, block[4999], (int)HeapSize(heap, 0, block));
  printf(" %d", HeapFree(heap, 0, block));
  printf(" %d\n", HeapDestroy(heap));
  HGLOBAL global = GlobalAlloc(GPTR, 12);
  printf("global: %d", (int)GlobalSize(global));
  printf(" %d\n", GlobalFree(global) == 0);
  char* pages = VirtualAlloc(0, 5000, MEM_RESERVE, PAGE_READWRITE);
  printf("virtual: %d %d", (int)((ULONG_PTR)pages & 0xFFFF),
         VirtualAlloc(pages + 4096, 10, MEM_COMMIT, PAGE_READWRITE) ==
             pages + 4096);
  pages[4100] = 7;
  printf(" %d", pages[4097]);
  printf(" %d\n", VirtualFree(pages, 0, MEM_RELEASE));

  printf("LCMapString: %d",
         LCMapStringA(0x409, LCMAP_UPPERCASE, "aZ[1", -1, buffer, 64));
  printf(" %s", buffer);
  printf(" %d", LCMapStringW(0x409, LCMAP_LOWERCASE, L"QzX", 3, wide, 64));
  printf(" %c%c%c", wide[0], wide[1], wide[2]);
  printf(" %d\n", LCMapStringW(0x409, LCMAP_LOWERCASE, L"QzX", 3, 0, 0));
  GetStringTypeW(CT_CTYPE1, L"aG7 \t!\x7f_", 8, types);
  printf("GetStringType:");
  for (int i = 0; i < 8; ++i)
    printf(" %x", types[i] & 0x1FF);
  printf("\nUTF-8: %d",
         MultiByteToWideChar(CP_UTF8, 0, "\xe3\x81\x82\xf0\x9f\x98\x80", -1,
                             wide, 64));
  printf(" %x %x %x %x", wide[0], wide[1], wide[2], wide[3]);
  printf(" %d", WideCharToMultiByte(CP_UTF8, 0, wide, -1, 0, 0, 0, 0));
  printf(" %d", WideCharToMultiByte(CP_UTF8, 0, wide, -1, buffer, 64, 0, 0));
  printf(" %d\n", strcmp(buffer, "\xe3\x81\x82\xf0\x9f\x98\x80"));
  lstrcpyW(wide, L"ab");
  lstrcatW(wide, L"cde");
  printf("lstrlen: %d %d\n", lstrlenW(wide), lstrlenA("four"));
  printf("pointer: %d %d\n", DecodePointer(EncodePointer(buffer)) == buffer,
         GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "HeapAlloc") != 0);
  printf("none: %d %d\n", GetModuleHandleW(L"nosuch.dll") == 0,
         LoadLibraryExW(L"nosuch.dll", 0, 0) == 0);

  Step steps[] = {fine, 0, fine, wrong, fine};
  int(__cdecl * run)(Step*, Step*) =
      (int(__cdecl*)(Step*, Step*))GetProcAddress(
          GetModuleHandleA("msvcrt.dll"), "_initterm_e");
  printf("_initterm_e:");
  printf(" %d", run(steps, steps + 3));
  printf(" %d\n", run(steps, steps + 5));

  const char* name = "runtime.bin";
  HANDLE file = CreateFileA(name, GENERIC_READ, 0, 0, OPEN_EXISTING, 0, 0);
  printf("CreateFile: %d %lu", file == INVALID_HANDLE_VALUE, GetLastError());
  file = CreateFileW(L"runtime.bin", GENERIC_READ | GENERIC_WRITE, 0, 0,
                     CREATE_NEW, 0, 0);
  printf(" %d", file != INVALID_HANDLE_VALUE);
  printf(" %d", WriteFile(file, "0123456789", 10, &count, 0));
  printf(" %lu %lu", count, SetFilePointer(file, -4, 0, FILE_CURRENT));
  printf(" %d", ReadFile(file, buffer, 64, &count, 0));
  printf(" %lu %.4s", count, buffer);
  printf(" %d", ReadFile(file, buffer, 64, &count, 0));
  printf(" %lu %lu\n", count, GetFileSize(file, 0));
  SetFilePointer(file, 3, 0, FILE_BEGIN);
  printf("SetEndOfFile: %d", SetEndOfFile(file));
  LARGE_INTEGER by = {{0, 0}}, at;
  printf(" %d", SetFilePointerEx(file, by, &at, FILE_END));
  printf(" %d %lu", (int)at.QuadPart, GetFileType(file));
  printf(" %d\n", CloseHandle(file));
  file = CreateFileA(name, GENERIC_WRITE, 0, 0, CREATE_NEW, 0, 0);
  printf("exists: %d %lu", file == INVALID_HANDLE_VALUE, GetLastError());
  file = CreateFileA(name, GENERIC_WRITE, 0, 0, OPEN_ALWAYS, 0, 0);
  printf(" %lu", GetLastError());
  printf(" %lu", GetFileSize(file, 0));
  CloseHandle(file);
  file = CreateFileA(name, GENERIC_WRITE, 0, 0, CREATE_ALWAYS, 0, 0);
  printf(" %lu", GetLastError());
  printf(" %lu\n", GetFileSize(file, 0));
  CloseHandle(file);
  printf("DeleteFile: %d", DeleteFileW(L"runtime.bin"));
  printf(" %d\n",
         GetFileAttributesW(L"runtime.bin") == INVALID_FILE_ATTRIBUTES);
  printf("CreateDirectory: %d", CreateDirectoryW(L"runtime.dir", 0));
  printf(" %lu\n", GetLastError());
}

__declspec(dllexport) unsigned char onStartup(char* name) {
  (void)name;
  setvbuf(stdout, 0, _IONBF, 0);
  text();
  numbers();
  times();
  files();
  windows();
  LONG value = 5;
  printf("exchange: %ld", InterlockedCompareExchange(&value, 6, 5));
  printf(" %ld %ld\n", InterlockedCompareExchange(&value, 7, 5), value);
  printf("startup done\n");
  return 1;
}
