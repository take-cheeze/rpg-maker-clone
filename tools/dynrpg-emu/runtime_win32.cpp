// The functions Visual C++'s own runtime calls to start, when it is linked into
// a DLL or comes as msvcrNN.dll and api-ms-win-crt-*, and files by handle. Most
// DLLs that RPG Maker XP, VX and VX Ace games call are built that way.
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <random>

#include "runtime.hpp"

namespace {

const uint32_t FAILED = uint32_t(-1);
const uint32_t STD_INPUT = 1, STD_OUTPUT = 2, STD_ERROR = 3;
// Where GetModuleHandle finds Windows' own DLLs. Nothing is mapped there.
const uint32_t SYSTEM_MODULE = 0x7FF00000;
enum { FILE_NOT_FOUND = 2, INVALID_HANDLE = 6, FILE_EXISTS = 80 };
enum { INVALID_PARAMETER = 87, NO_ROOM = 122, ALREADY_EXISTS = 183 };

uint16_t upper(uint16_t c) {
  return c >= 'a' && c <= 'z' ? c - 32 : c;
}

uint16_t lower(uint16_t c) {
  return c >= 'A' && c <= 'Z' ? c + 32 : c;
}

// GetStringType's CT_CTYPE1.
uint16_t character_type(uint32_t c) {
  if (c > 127)
    return 0;
  uint16_t bits = 0x200;
  if (c >= 'A' && c <= 'Z')
    bits |= 0x101;
  if (c >= 'a' && c <= 'z')
    bits |= 0x102;
  if (c >= '0' && c <= '9')
    bits |= 0x04;
  if (c == ' ' || (c >= 9 && c <= 13))
    bits |= 0x08;
  if (c < 32 || c == 127)
    bits |= 0x20;
  if (c == ' ' || c == 9)
    bits |= 0x40;
  if (isxdigit(int(c)))
    bits |= 0x80;
  if (c > 32 && c < 127 && !(bits & 0x104))
    bits |= 0x10;
  return bits;
}

std::string base_name(std::string path) {
  path.erase(0, path.find_last_of("\\/") + 1);
  for (char& c : path)
    c = char(lower(uint8_t(c)));
  if (path.size() > 4 && path.compare(path.size() - 4, 4, ".dll") == 0)
    path.resize(path.size() - 4);
  return path;
}

}  // namespace

std::string Runtime::wide_text(uint32_t at) {
  std::string out;
  for (uint32_t c; at && (c = machine_.r16(at)); at += 2) {
    const uint32_t low = c >= 0xD800 && c < 0xDC00 ? machine_.r16(at + 2) : 0;
    if (low >= 0xDC00 && low < 0xE000) {
      c = 0x10000 + ((c - 0xD800) << 10) + (low - 0xDC00);
      at += 2;
    }
    append_utf8(out, c);
    if (out.size() > (1u << 24))
      throw GuestError("unterminated wide string");
  }
  return out;
}

void Runtime::append_utf8(std::string& out, uint32_t c) {
  if (c < 0x80) {
    out.push_back(char(c));
  } else if (c < 0x800) {
    out.push_back(char(0xC0 | c >> 6));
    out.push_back(char(0x80 | (c & 63)));
  } else if (c < 0x10000) {
    out.push_back(char(0xE0 | c >> 12));
    out.push_back(char(0x80 | (c >> 6 & 63)));
    out.push_back(char(0x80 | (c & 63)));
  } else {
    out.push_back(char(0xF0 | c >> 18));
    out.push_back(char(0x80 | (c >> 12 & 63)));
    out.push_back(char(0x80 | (c >> 6 & 63)));
    out.push_back(char(0x80 | (c & 63)));
  }
}

// UTF-16 units; what is not UTF-8 becomes U+FFFD, a byte at a time.
std::vector<uint16_t> Runtime::to_units(const std::string& text) {
  std::vector<uint16_t> out;
  for (size_t i = 0; i < text.size();) {
    const uint8_t first = uint8_t(text[i++]);
    const int more = first < 0x80                    ? 0
                     : first >= 0xC2 && first < 0xE0 ? 1
                     : first >= 0xE0 && first < 0xF0 ? 2
                     : first >= 0xF0 && first < 0xF5 ? 3
                                                     : -1;
    uint32_t c = more <= 0 ? first : first & (0x3F >> more);
    bool good = more >= 0 && i + size_t(std::max(more, 0)) <= text.size();
    for (int k = 0; good && k < more; ++k) {
      const uint8_t next = uint8_t(text[i + k]);
      good = (next & 0xC0) == 0x80;
      c = c << 6 | (next & 63);
    }
    good = good && !(more == 2 && (c < 0x800 || (c >= 0xD800 && c < 0xE000))) &&
           !(more == 3 && (c < 0x10000 || c > 0x10FFFF));
    if (!good) {
      out.push_back(0xFFFD);
      continue;
    }
    i += size_t(more);
    if (c > 0xFFFF) {
      out.push_back(uint16_t(0xD800 + ((c - 0x10000) >> 10)));
      out.push_back(uint16_t(0xDC00 + ((c - 0x10000) & 0x3FF)));
    } else {
      out.push_back(uint16_t(c));
    }
  }
  return out;
}

// Runs each of a table's functions, so it has to be guest code. With `checked`
// (_initterm_e) the first that answers other than 0 ends it, with that answer.
uint32_t Runtime::table_runner(bool checked) {
  std::vector<uint8_t> code = {0x56,                    // push esi
                               0x8B, 0x74, 0x24, 0x08,  // mov esi, [esp+8]
                               0x31, 0xC0,              // next: xor eax, eax
                               0x3B, 0x74, 0x24, 0x0C,  // cmp esi, [esp+12]
                               0x73, 0x11,              // jae done
                               0x8B, 0x06,              // mov eax, [esi]
                               0x83, 0xC6, 0x04,        // add esi, 4
                               0x85, 0xC0,              // test eax, eax
                               0x74, 0xEF,              // je next
                               0xFF, 0xD0,              // call eax
                               0x85, 0xC0,              // test eax, eax
                               0x74, 0xE9,              // je next
                               0x90, 0x90,              // (jmp next)
                               0x5E,                    // done: pop esi
                               0xC3};                   // ret
  if (!checked) {
    code[28] = 0xEB;
    code[29] = 0xE7;
  }
  const uint32_t at = machine_.alloc(uint32_t(code.size()));
  machine_.write(at, code.data(), code.size());
  return at;
}

uint32_t Runtime::system_module(const std::string& name) {
  static const char* const known[] = {"kernel32", "user32", "gdi32",
                                      "ntdll",    "msvcrt", "advapi32",
                                      "winmm",    "shell32"};
  const std::string base = base_name(name);
  for (uint32_t i = 0; i < sizeof(known) / sizeof(known[0]); ++i)
    if (base == known[i])
      return SYSTEM_MODULE + 0x1000 * i;
  return 0;
}

uint32_t Runtime::system_function(uint32_t module, const std::string& name) {
  return module >= SYSTEM_MODULE && module < SYSTEM_MODULE + 0x8000 &&
                 (functions_.count(name) || name == "_initterm_e")
             ? resolve("", name)
             : 0;
}

void Runtime::add_heap() {
  Machine& m = machine_;
  auto answer = [this](const char* name, int args, uint32_t value) {
    add(name, args, [value](Frame&) { return value; });
  };
  // One heap serves all.
  add("HeapCreate", 3, [this](Frame&) { return handle_ += 4; });
  answer("HeapDestroy", 1, 1);
  answer("GetProcessHeap", 0, 0x10);
  answer("HeapSetInformation", 4, 1);
  answer("HeapValidate", 3, 1);
  answer("HeapCompact", 2, 0x100000);
  add("HeapAlloc", 3, [&m](Frame& f) { return m.alloc(f.arg(2)); });
  add("HeapReAlloc", 4,
      [&m](Frame& f) { return f.arg(2) ? m.realloc(f.arg(2), f.arg(3)) : 0u; });
  add("HeapFree", 3, [&m](Frame& f) {
    m.free(f.arg(2));
    return 1u;
  });
  add("HeapSize", 3, [&m](Frame& f) { return m.block_size(f.arg(2)); });
  // Movable memory does not move: its handle is its address.
  for (const char* name : {"GlobalAlloc", "LocalAlloc"})
    add(name, 2, [&m](Frame& f) { return m.alloc(f.arg(1)); });
  for (const char* name : {"GlobalReAlloc", "LocalReAlloc"})
    add(name, 3, [&m](Frame& f) { return m.realloc(f.arg(0), f.arg(1)); });
  for (const char* name : {"GlobalFree", "LocalFree"})
    add(name, 1, [&m](Frame& f) {
      m.free(f.arg(0));
      return 0u;
    });
  for (const char* name : {"GlobalLock", "LocalLock", "GlobalHandle"})
    add(name, 1, [](Frame& f) { return f.arg(0); });
  for (const char* name : {"GlobalSize", "LocalSize"})
    add(name, 1, [&m](Frame& f) { return m.block_size(f.arg(0)); });
  answer("GlobalUnlock", 1, 1);
  answer("LocalUnlock", 1, 1);
  // Reserved memory is there at once; committing part of it changes nothing.
  add("VirtualAlloc", 4, [this, &m](Frame& f) {
    if (f.arg(0)) {
      auto it = virtual_.upper_bound(f.arg(0));
      if (it == virtual_.begin())
        return 0u;
      --it;
      const uint64_t end = uint64_t(f.arg(0)) + f.arg(1);
      return end <= uint64_t(it->first) + it->second.second ? f.arg(0) & ~0xFFFu
                                                            : 0u;
    }
    const uint64_t size = (uint64_t(f.arg(1)) + 0xFFF) & ~uint64_t(0xFFF);
    if (!size || size > (64u << 20))
      return 0u;
    const uint32_t block = m.alloc(uint32_t(size) + 0x10000);
    const uint32_t at = (block + 0xFFFF) & ~0xFFFFu;
    virtual_[at] = {block, uint32_t(size)};
    return at;
  });
  add("VirtualFree", 3, [this, &m](Frame& f) {
    auto it = virtual_.find(f.arg(0));
    if (f.arg(2) == 0x8000 && it != virtual_.end()) {  // MEM_RELEASE
      m.free(it->second.first);
      virtual_.erase(it);
    }
    return 1u;
  });
}

void Runtime::add_startup() {
  Machine& m = machine_;
  auto answer = [this](const char* name, int args, uint32_t value) {
    add(name, args, [value](Frame&) { return value; });
  };
  const uint32_t command = m.dup("\"C:\\Game\\Game.exe\"");
  add("GetCommandLineA", 0, [command](Frame&) { return command; });
  const uint32_t wide_command = m.alloc(64);
  const std::string program = m.cstr(command);
  for (uint32_t i = 0; i < program.size(); ++i)
    m.w16(wide_command + 2 * i, uint8_t(program[i]));
  add("GetCommandLineW", 0, [wide_command](Frame&) { return wide_command; });
  // An empty environment: two NULs.
  const uint32_t nothing = m.alloc(4);
  for (const char* name : {"GetEnvironmentStrings", "GetEnvironmentStringsA",
                           "GetEnvironmentStringsW"})
    answer(name, 0, nothing);
  answer("FreeEnvironmentStringsA", 1, 1);
  answer("FreeEnvironmentStringsW", 1, 1);
  for (const char* name :
       {"GetEnvironmentVariableA", "GetEnvironmentVariableW"})
    add(name, 3, [this](Frame&) {
      last_error_ = 203;  // ERROR_ENVVAR_NOT_FOUND
      return 0u;
    });
  for (const char* name : {"GetStartupInfoA", "GetStartupInfoW"})
    add(name, 1, [&m](Frame& f) {
      const std::string empty(64, '\0');
      m.write(f.arg(0) + 4, empty.data(), empty.size());
      m.w32(f.arg(0), 68);
      return 0u;
    });
  answer("SetHandleCount", 1, 32);
  answer("SetStdHandle", 2, 1);
  answer("SetConsoleCtrlHandler", 2, 1);
  answer("GetConsoleOutputCP", 0, 1252);
  answer("DisableThreadLibraryCalls", 1, 1);
  answer("FlushInstructionCache", 3, 1);
  answer("SetErrorMode", 1, 0);
  answer("GetVersion", 0, 0x0A280105);  // XP, as GetVersionExA
  answer("InitializeCriticalSectionEx", 3, 1);
  answer("SwitchToThread", 0, 0);
  answer("SleepEx", 2, 0);
  answer("WaitForSingleObjectEx", 3, 0);
  answer("CreateThread", 6, 0);
  answer("timeBeginPeriod", 1, 0);
  answer("timeEndPeriod", 1, 0);
  add("timeGetTime", 0, [](Frame&) {
    return uint32_t(std::chrono::duration_cast<std::chrono::milliseconds>(
                        std::chrono::steady_clock::now().time_since_epoch())
                        .count());
  });
  for (const char* name : {"CreateEventW", "CreateMutexW"})
    add(name, name[6] == 'E' ? 4 : 3, [this](Frame&) { return handle_ += 4; });
  add("GetStdHandle", 1, [](Frame& f) {
    const uint32_t which = uint32_t(-9) - f.arg(0);  // -10, -11, -12
    return which >= STD_INPUT && which <= STD_ERROR ? which : FAILED;
  });
  for (const char* name : {"EncodePointer", "DecodePointer",
                           "EncodeSystemPointer", "DecodeSystemPointer"})
    add(name, 1, [](Frame& f) { return f.arg(0); });
  for (const char* name : {"GetVersionExW"})
    add(name, 1, [&m](Frame& f) {
      const uint32_t xp[4] = {5, 1, 2600, 2};
      m.write(f.arg(0) + 4, xp, sizeof(xp));
      m.w16(f.arg(0) + 20, 0);
      return 1u;
    });

  // One thread, so its fiber's storage is the thread's.
  add("FlsAlloc", 1, [this](Frame&) {
    tls_.push_back(0);
    return uint32_t(tls_.size() - 1);
  });
  answer("FlsFree", 1, 1);
  add("FlsGetValue", 1, [this](Frame& f) {
    return f.arg(0) < tls_.size() ? tls_[f.arg(0)] : 0u;
  });
  add("FlsSetValue", 2, [this](Frame& f) {
    if (f.arg(0) >= tls_.size())
      return 0u;
    tls_[f.arg(0)] = f.arg(1);
    return 1u;
  });
  add("InterlockedFlushSList", 1, [&m](Frame& f) {
    const uint32_t first = m.r32(f.arg(0));
    m.w32(f.arg(0), 0);
    m.w32(f.arg(0) + 4, 0);
    return first;
  });

  // RtlGenRandom, under the only name it is exported by.
  add("SystemFunction036", 2, [&m](Frame& f) {
    std::random_device device;
    for (uint32_t i = 0; i < f.arg(1) && i < (1u << 20); ++i)
      m.w8(f.arg(0) + i, uint8_t(device()));
    return 1u;
  });

  // Handles of Windows' own DLLs. LoadLibraryEx finds only those.
  auto wide_handle = [this](uint32_t at) {
    if (at)
      return system_module(wide_text(at));
    return module_handle ? module_handle(nullptr) : 0u;
  };
  add("GetModuleHandleW", 1,
      [wide_handle](Frame& f) { return wide_handle(f.arg(0)); });
  add("LoadLibraryW", 1, [wide_handle](Frame& f) {
    return f.arg(0) ? wide_handle(f.arg(0)) : 0u;
  });
  add("LoadLibraryExW", 3, [this, wide_handle](Frame& f) {
    const uint32_t found = f.arg(0) ? wide_handle(f.arg(0)) : 0u;
    if (!found)
      last_error_ = 126;  // ERROR_MOD_NOT_FOUND
    return found;
  });
  for (const char* name : {"GetModuleHandleExW", "GetModuleHandleExA"})
    add(name, 3, [&m](Frame& f) {
      m.w32(f.arg(2), 0);
      return 0u;
    });

  // Case and classes of ASCII, as the rest of the emulator has them.
  answer("GetACP", 0, 1252);
  answer("GetOEMCP", 0, 437);
  add("IsValidCodePage", 1, [](Frame& f) {
    return uint32_t(f.arg(0) == 1252 || f.arg(0) == 437 || f.arg(0) == 932 ||
                    f.arg(0) == 65001);
  });
  add("IsDBCSLeadByte", 1, [](Frame&) { return 0u; });
  answer("GetUserDefaultLCID", 0, 0x409);
  answer("GetSystemDefaultLCID", 0, 0x409);
  answer("GetThreadLocale", 0, 0x409);
  answer("GetUserDefaultLangID", 0, 0x409);
  answer("GetSystemDefaultLangID", 0, 0x409);
  add("IsValidLocale", 2, [](Frame& f) { return uint32_t(f.arg(0) == 0x409); });
  answer("EnumSystemLocalesA", 2, 1);
  answer("EnumSystemLocalesW", 2, 1);
  auto locale = [this, &m](Frame& f, uint32_t width) {
    const uint32_t type = f.arg(1) & 0xFFFF;
    const char* text = type == 0x1004   ? "1252"  // LOCALE_IDEFAULTANSICODEPAGE
                       : type == 0x0B   ? "437"   // LOCALE_IDEFAULTCODEPAGE
                       : type == 0x0E   ? "."     // LOCALE_SDECIMAL
                       : type == 0x0F   ? ","     // LOCALE_STHOUSAND
                       : type == 0x1001 ? "English"
                       : type == 0x59   ? "en"
                       : type == 0x5A   ? "US"
                                        : nullptr;
    if (!text) {
      last_error_ = INVALID_PARAMETER;
      return 0u;
    }
    const uint32_t size = uint32_t(strlen(text)) + 1;
    if (f.arg(1) & 0x20000000 && type == 0x1004) {  // LOCALE_RETURN_NUMBER
      m.w32(f.arg(2), 1252);
      return 4 / width;
    }
    if (!f.arg(3))
      return size;
    if (f.arg(3) < size) {
      last_error_ = NO_ROOM;
      return 0u;
    }
    for (uint32_t i = 0; i < size; ++i)
      width == 2 ? m.w16(f.arg(2) + 2 * i, uint8_t(text[i]))
                 : m.w8(f.arg(2) + i, uint8_t(text[i]));
    return size;
  };
  add("GetLocaleInfoA", 4, [locale](Frame& f) { return locale(f, 1); });
  add("GetLocaleInfoW", 4, [locale](Frame& f) { return locale(f, 2); });
  auto map_case = [this, &m](Frame& f, uint32_t width) {
    const uint32_t flags = f.arg(1), from = f.arg(2), to = f.arg(4);
    uint32_t count = f.arg(3);
    if (int32_t(count) < 0)
      for (count = 1;
           width == 2 ? m.r16(from + 2 * count - 2) : m.r8(from + count - 1);)
        ++count;
    if (!f.arg(5))
      return count;
    if (f.arg(5) < count) {
      last_error_ = NO_ROOM;
      return 0u;
    }
    for (uint32_t i = 0; i < count; ++i) {
      uint16_t c = width == 2 ? m.r16(from + 2 * i) : m.r8(from + i);
      c = flags & 0x100 ? lower(c) : flags & 0x200 ? upper(c) : c;
      width == 2 ? m.w16(to + 2 * i, c) : m.w8(to + i, uint8_t(c));
    }
    return count;
  };
  add("LCMapStringA", 6, [map_case](Frame& f) { return map_case(f, 1); });
  add("LCMapStringW", 6, [map_case](Frame& f) { return map_case(f, 2); });
  auto types = [&m](uint32_t from, uint32_t count, uint32_t to,
                    uint32_t width) {
    if (int32_t(count) < 0)
      for (count = 1;
           width == 2 ? m.r16(from + 2 * count - 2) : m.r8(from + count - 1);)
        ++count;
    for (uint32_t i = 0; i < count; ++i)
      m.w16(to + 2 * i,
            character_type(width == 2 ? m.r16(from + 2 * i) : m.r8(from + i)));
    return 1u;
  };
  add("GetStringTypeA", 5, [types](Frame& f) {
    return f.arg(1) == 1 ? types(f.arg(2), f.arg(3), f.arg(4), 1) : 0u;
  });
  add("GetStringTypeW", 4, [types](Frame& f) {
    return f.arg(0) == 1 ? types(f.arg(1), f.arg(2), f.arg(3), 2) : 0u;
  });
  add("lstrlenA", 1, [&m](Frame& f) {
    return f.arg(0) ? uint32_t(m.cstr(f.arg(0)).size()) : 0u;
  });
  add("lstrcpyA", 2, [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(1));
    m.write(f.arg(0), text.c_str(), text.size() + 1);
    return f.arg(0);
  });
  add("lstrcatA", 2, [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(1));
    m.write(f.arg(0) + uint32_t(m.cstr(f.arg(0)).size()), text.c_str(),
            text.size() + 1);
    return f.arg(0);
  });
  auto length = [&m](uint32_t at) {
    uint32_t n = 0;
    while (at && m.r16(at + 2 * n))
      ++n;
    return n;
  };
  add("lstrlenW", 1, [length](Frame& f) { return length(f.arg(0)); });
  auto copy = [&m, length](uint32_t to, uint32_t from) {
    const std::string text = m.bytes(from, 2 * length(from) + 2);
    m.write(to, text.data(), text.size());
  };
  add("lstrcpyW", 2, [copy](Frame& f) {
    copy(f.arg(0), f.arg(1));
    return f.arg(0);
  });
  add("lstrcatW", 2, [copy, length](Frame& f) {
    copy(f.arg(0) + 2 * length(f.arg(0)), f.arg(1));
    return f.arg(0);
  });
}

// -- files by handle ----------------------------------------------------------

void Runtime::add_handles() {
  Machine& m = machine_;
  auto open = [this](Frame& f, const std::string& name) {
    const std::string path = sandbox(name);
    const uint32_t access = f.arg(1), how = f.arg(4);
    struct stat info;
    const bool there = !path.empty() && stat(path.c_str(), &info) == 0;
    if (path.empty() || (there && S_ISDIR(info.st_mode))) {
      last_error_ = 5;  // ERROR_ACCESS_DENIED
      return FAILED;
    }
    if (there && how == 1) {  // CREATE_NEW
      last_error_ = FILE_EXISTS;
      return FAILED;
    }
    if (!there && (how == 3 || how == 5)) {  // OPEN_EXISTING, TRUNCATE_EXISTING
      last_error_ = FILE_NOT_FOUND;
      return FAILED;
    }
    if (how < 1 || how > 5) {
      last_error_ = INVALID_PARAMETER;
      return FAILED;
    }
    const bool fresh = !there || how == 2 || how == 5;
    // GENERIC_WRITE, GENERIC_ALL, FILE_WRITE_DATA or FILE_APPEND_DATA
    const bool writes = (access & 0x50000006) != 0;
    FILE* opened = fopen(path.c_str(), fresh ? "w+b" : writes ? "r+b" : "rb");
    if (!opened) {
      last_error_ = 5;
      return FAILED;
    }
    last_error_ = there && (how == 2 || how == 4) ? ALREADY_EXISTS : 0;
    const uint32_t handle = handle_ += 4;
    handles_[handle] = opened;
    return handle;
  };
  add("CreateFileA", 7,
      [&m, open](Frame& f) { return open(f, m.cstr(f.arg(0))); });
  add("CreateFileW", 7,
      [this, open](Frame& f) { return open(f, wide_text(f.arg(0))); });
  auto find = [this](uint32_t handle) -> FILE* {
    auto it = handles_.find(handle);
    if (it != handles_.end())
      return it->second;
    last_error_ = INVALID_HANDLE;
    return nullptr;
  };
  auto done = [&m](uint32_t at, size_t count) {
    if (at)
      m.w32(at, uint32_t(count));
    return 1u;
  };
  add("ReadFile", 5, [&m, find, done](Frame& f) {
    if (f.arg(0) == STD_INPUT)
      return done(f.arg(3), 0);
    FILE* in = find(f.arg(0));
    if (!in || f.arg(2) > (1u << 28))
      return 0u;
    // stdio wants a seek between a write and a read.
    fseek(in, 0, SEEK_CUR);
    std::string data(f.arg(2), 0);
    const size_t n = fread(&data[0], 1, data.size(), in);
    m.write(f.arg(1), data.data(), n);
    return done(f.arg(3), n);
  });
  add("WriteFile", 5, [&m, find, done](Frame& f) {
    const std::string data = m.bytes(f.arg(1), f.arg(2));
    const bool standard = f.arg(0) == STD_OUTPUT || f.arg(0) == STD_ERROR;
    FILE* out = standard ? stdout : find(f.arg(0));
    if (!out)
      return 0u;
    if (!standard)
      fseek(out, 0, SEEK_CUR);
    return done(f.arg(3), fwrite(data.data(), 1, data.size(), out));
  });
  auto console = [&m, done](Frame& f, uint32_t width) {
    std::string text;
    for (uint32_t i = 0; i < f.arg(2); ++i) {
      if (width == 2)
        append_utf8(text, m.r16(f.arg(1) + 2 * i));
      else
        text.push_back(char(m.r8(f.arg(1) + i)));
    }
    fwrite(text.data(), 1, text.size(), stdout);
    return done(f.arg(3), f.arg(2));
  };
  add("WriteConsoleA", 5, [console](Frame& f) { return console(f, 1); });
  add("WriteConsoleW", 5, [console](Frame& f) { return console(f, 2); });
  auto seek = [this, find](uint32_t handle, long long by, uint32_t whence) {
    FILE* at = find(handle);
    if (!at)
      return -1LL;
    if (whence > 2 || fseek(at, long(by), int(whence))) {
      last_error_ = 131;  // ERROR_NEGATIVE_SEEK
      return -1LL;
    }
    last_error_ = 0;
    return (long long)(ftell(at));
  };
  add("SetFilePointer", 4, [&m, seek](Frame& f) {
    const long long by =
        f.arg(2) ? (long long)(f.arg(1) | uint64_t(m.r32(f.arg(2))) << 32)
                 : (long long)(int32_t(f.arg(1)));
    const long long at = seek(f.arg(0), by, f.arg(3));
    if (at >= 0 && f.arg(2))
      m.w32(f.arg(2), uint32_t(uint64_t(at) >> 32));
    return uint32_t(at);
  });
  add("SetFilePointerEx", 5, [&m, seek](Frame& f) {
    const long long at = seek(
        f.arg(0), (long long)(f.arg(1) | uint64_t(f.arg(2)) << 32), f.arg(4));
    if (at >= 0 && f.arg(3))
      m.write(f.arg(3), &at, sizeof(at));
    return uint32_t(at >= 0);
  });
  add("SetEndOfFile", 1, [find](Frame& f) {
    FILE* out = find(f.arg(0));
    if (!out)
      return 0u;
    fflush(out);
    return uint32_t(ftruncate(fileno(out), ftell(out)) == 0);
  });
  auto size_of = [find](uint32_t handle) {
    FILE* in = find(handle);
    struct stat info;
    if (!in || fflush(in) || fstat(fileno(in), &info))
      return -1LL;
    return (long long)(info.st_size);
  };
  add("GetFileSize", 2, [&m, size_of](Frame& f) {
    const long long size = size_of(f.arg(0));
    if (size >= 0 && f.arg(1))
      m.w32(f.arg(1), uint32_t(uint64_t(size) >> 32));
    return uint32_t(size);
  });
  add("GetFileSizeEx", 2, [&m, size_of](Frame& f) {
    const long long size = size_of(f.arg(0));
    if (size >= 0)
      m.write(f.arg(1), &size, sizeof(size));
    return uint32_t(size >= 0);
  });
  add("FlushFileBuffers", 1, [find](Frame& f) {
    FILE* out = find(f.arg(0));
    return uint32_t(out && fflush(out) == 0);
  });
  add("GetFileType", 1, [this, find](Frame& f) {
    if (f.arg(0) >= STD_INPUT && f.arg(0) <= STD_ERROR)
      return 2u;  // FILE_TYPE_CHAR
    return find(f.arg(0)) ? 1u : 0u;
  });
  add("CloseHandle", 1, [this](Frame& f) {
    auto it = handles_.find(f.arg(0));
    if (it != handles_.end()) {
      fclose(it->second);
      handles_.erase(it);
    }
    finds_.erase(f.arg(0));
    return 1u;
  });
  auto place = [&m](uint32_t at, uint32_t size, const std::string& path) {
    if (path.size() + 1 > size)
      return uint32_t(path.size() + 1);
    for (size_t i = 0; i <= path.size(); ++i)
      m.w16(at + uint32_t(2 * i), uint8_t(path.c_str()[i]));
    return uint32_t(path.size());
  };
  add("GetCurrentDirectoryW", 2,
      [place](Frame& f) { return place(f.arg(1), f.arg(0), GAME_FOLDER); });
  add("GetModuleFileNameW", 3, [place](Frame& f) {
    return place(f.arg(1), f.arg(2), std::string(GAME_FOLDER) + "\\Game.exe");
  });
  add("DeleteFileW", 1, [this](Frame& f) {
    const std::string path = sandbox(wide_text(f.arg(0)));
    return uint32_t(!path.empty() && ::remove(path.c_str()) == 0);
  });
  add("CreateDirectoryW", 2, [this](Frame& f) {
    const std::string path = sandbox(wide_text(f.arg(0)));
    if (!path.empty() && mkdir(path.c_str(), 0777) == 0)
      return 1u;
    struct stat info;
    last_error_ = path.empty()                     ? 5
                  : stat(path.c_str(), &info) == 0 ? ALREADY_EXISTS
                                                   : 3;  // ERROR_PATH_NOT_FOUND
    return 0u;
  });
  add("GetFileInformationByHandle", 2, [&m, size_of](Frame& f) {
    const long long size = size_of(f.arg(0));
    if (size < 0)
      return 0u;
    // Attributes, three times, volume, size, links and index.
    const uint32_t info[13] = {
        0x80,           0, 0, 0, 0, 0, 0, 0, uint32_t(uint64_t(size) >> 32),
        uint32_t(size), 1};
    m.write(f.arg(1), info, sizeof(info));
    return 1u;
  });
  add("GetFileAttributesW", 1, [this](Frame& f) {
    const std::string path = sandbox(wide_text(f.arg(0)));
    struct stat info;
    if (path.empty() || stat(path.c_str(), &info)) {
      last_error_ = FILE_NOT_FOUND;
      return FAILED;
    }
    return S_ISDIR(info.st_mode) ? 0x10u : 0x80u;
  });
}

// -- the C runtime's own DLLs -------------------------------------------------

void Runtime::add_visual_c() {
  Machine& m = machine_;
  auto zero = [](Frame&) { return 0u; };
  for (const char* name :
       {"_initialize_onexit_table", "_register_onexit_function", "_crt_atexit",
        "_execute_onexit_table", "_initialize_narrow_environment",
        "_configure_narrow_argv", "_seh_filter_dll", "_cexit", "_c_exit",
        "_callnewh", "__CppXcptFilter", "_crt_debugger_hook",
        "__clean_type_info_names_internal", "_set_invalid_parameter_handler",
        "_controlfp_s", "setbuf", "signal", "__telemetry_main_invoke_trigger",
        "__telemetry_main_return_trigger"})
    add_c(name, zero);
  // What the DLL registers for its unloading never runs.
  add_c("_onexit", [](Frame& f) { return f.arg(0); });
  add_c("_encoded_null", zero);
  add_c("_malloc_crt", [&m](Frame& f) { return m.alloc(f.arg(0)); });
  add_c("_except_handler4_common", [](Frame&) { return 1u; });
  // Operators new and delete, by Visual C++'s names.
  for (const char* name : {"??2@YAPAXI@Z", "??_U@YAPAXI@Z"})
    add_c(name, [&m](Frame& f) { return m.alloc(f.arg(0)); });
  for (const char* name : {"??3@YAXPAX@Z", "??_V@YAXPAX@Z"})
    add_c(name, [&m](Frame& f) {
      m.free(f.arg(0));
      return 0u;
    });
  add_c("__acrt_iob_func", [this](Frame& f) { return iob_ + 32 * f.arg(0); });
  // The formatted functions of the Universal C Runtime: 64 bits of options come
  // first, a locale before the arguments.
  add_c("__stdio_common_vfprintf", [this](Frame& f) {
    return emit(f.arg(2), format(f.arg(3), f.arg(5)));
  });
  auto print = [&m](uint32_t at, uint32_t size, const std::string& text) {
    if (at && size) {
      const std::string cut = text.substr(0, size - 1);
      m.write(at, cut.c_str(), cut.size() + 1);
    }
    return text.size() < size || !at ? uint32_t(text.size()) : FAILED;
  };
  for (const char* name :
       {"__stdio_common_vsprintf", "__stdio_common_vsprintf_s"})
    add_c(name, [this, print](Frame& f) {
      return print(f.arg(2), f.arg(3), format(f.arg(4), f.arg(6)));
    });
  // Without room for the NUL there is none, unlike with the above.
  add_c("_vsnprintf", [this, &m](Frame& f) {
    const std::string text = format(f.arg(2), f.arg(3));
    m.write(f.arg(0), text.c_str(),
            std::min<size_t>(text.size() + 1, f.arg(1)));
    return text.size() <= f.arg(1) ? uint32_t(text.size()) : FAILED;
  });
  add_c("_open_osfhandle", [](Frame& f) {
    return f.arg(0) >= STD_INPUT && f.arg(0) <= STD_ERROR ? f.arg(0) - 1
                                                          : FAILED;
  });
  // COM is there, but no object is.
  add("CoInitialize", 1, zero);
  add("CoInitializeEx", 2, zero);
  add("CoUninitialize", 0, zero);
  add("CoCreateInstance", 5, [&m](Frame& f) {
    m.w32(f.arg(4), 0);
    return 0x80040154u;  // REGDB_E_CLASSNOTREG
  });
  add_c("_isnan", [&m](Frame& f) {
    const uint32_t high = f.arg(1) & 0x7FFFFFFF;
    return uint32_t(high > 0x7FF00000 || (high == 0x7FF00000 && f.arg(0)));
  });
}
