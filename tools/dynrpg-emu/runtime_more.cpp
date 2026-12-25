// The functions only released plugins turned out to call; runtime.cpp has the
// ones every plugin's C++ library needs.
#include <strings.h>
#include <sys/stat.h>

#include <chrono>
#include <climits>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <ctime>

#include "runtime.hpp"

namespace {

// msvcrt's character classes, the bits _pctype and _isctype use.
uint32_t character_class(int c) {
  if (c < 0 || c > 127)
    return 0;
  uint32_t bits = 0;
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
  if (c == ' ')
    bits |= 0x40;
  if (isxdigit(c))
    bits |= 0x80;
  if (c > 32 && c < 127 && !(bits & 0x107))
    bits |= 0x10;
  return bits;
}

const uint32_t MARK_EOF =
    0x10;  // FILE._flag, which mingw's feof() reads itself

uint32_t clamp(long long value, long long low, long long high) {
  return uint32_t(value < low ? low : value > high ? high : value);
}

}  // namespace

uint32_t Runtime::data(const std::string& name) {
  Machine& m = machine_;
  if (name == "_pctype" || name == "__lc_codepage") {
    const uint32_t at = m.alloc(4);
    if (name == "_pctype") {
      const uint32_t table = m.alloc(2 * 257);  // from EOF, -1
      for (int c = 0; c < 256; ++c)
        m.w16(table + 2 + 2 * c, uint16_t(character_class(c)));
      m.w32(at, table + 2);
    }
    return at;
  }
  return 0;
}

void Runtime::add_text() {
  Machine& m = machine_;
  auto integer = [&m](Frame& f, bool is_signed) {
    const std::string text = m.cstr(f.arg(0));
    const int base = int(f.arg(2));
    char* end = nullptr;
    const long long value = base == 1 || base < 0 || base > 36
                                ? 0
                                : strtoll(text.c_str(), &end, base);
    if (f.arg(1))
      m.w32(f.arg(1), f.arg(0) + uint32_t(end ? end - text.c_str() : 0));
    return is_signed ? clamp(value, INT32_MIN, INT32_MAX)
                     : clamp(value, -(1LL << 32) + 1, UINT32_MAX);
  };
  add_c("strtol", [integer](Frame& f) { return integer(f, true); });
  add_c("strtoul", [integer](Frame& f) { return integer(f, false); });
  add_c("atol", [&m](Frame& f) {
    return clamp(strtoll(m.cstr(f.arg(0)).c_str(), nullptr, 10), INT32_MIN,
                 INT32_MAX);
  });
  add_c("tolower", [](Frame& f) {
    const uint32_t c = f.arg(0);
    return c >= 'A' && c <= 'Z' ? c + 32 : c;
  });
  const std::pair<const char*, uint32_t> classes[] = {
      {"isupper", 0x01},  {"islower", 0x02},  {"isdigit", 0x04},
      {"isspace", 0x08},  {"ispunct", 0x10},  {"iscntrl", 0x20},
      {"isxdigit", 0x80}, {"isalpha", 0x100}, {"isalnum", 0x104},
      {"isgraph", 0x114}, {"isprint", 0x154}};
  for (const auto& entry : classes) {
    const uint32_t bits = entry.second;
    add_c(entry.first,
          [bits](Frame& f) { return character_class(int(f.arg(0))) & bits; });
  }
  add_c("_isctype",
        [](Frame& f) { return character_class(int(f.arg(0))) & f.arg(1); });
  add_c("strrchr", [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(0)) + '\0';
    const size_t at = text.rfind(char(f.arg(1)));
    return at == std::string::npos ? 0u : uint32_t(f.arg(0) + at);
  });
  add_c("strcat", [&m](Frame& f) {
    const std::string more = m.cstr(f.arg(1));
    m.write(f.arg(0) + uint32_t(m.cstr(f.arg(0)).size()), more.c_str(),
            more.size() + 1);
    return f.arg(0);
  });
  add_c("strncat", [&m](Frame& f) {
    const std::string more = m.cstr(f.arg(1)).substr(0, f.arg(2));
    m.write(f.arg(0) + uint32_t(m.cstr(f.arg(0)).size()), more.c_str(),
            more.size() + 1);
    return f.arg(0);
  });
  add_c("strncpy", [&m](Frame& f) {
    const uint32_t size = f.arg(2);
    if (size > (1u << 26))
      throw GuestError("oversized strncpy");
    std::string text = m.cstr(f.arg(1));
    text.resize(size);
    m.write(f.arg(0), text.data(), size);
    return f.arg(0);
  });
  auto folded = [&m](Frame& f, size_t size) {
    const int r = strcasecmp(m.cstr(f.arg(0)).substr(0, size).c_str(),
                             m.cstr(f.arg(1)).substr(0, size).c_str());
    return uint32_t((r > 0) - (r < 0));
  };
  for (const char* name : {"_stricmp", "stricmp", "_strcmpi"})
    add_c(name, [folded](Frame& f) { return folded(f, std::string::npos); });
  for (const char* name : {"_strnicmp", "strnicmp"})
    add_c(name, [folded](Frame& f) { return folded(f, f.arg(2)); });
  for (const char* name : {"_strdup", "strdup"})
    add_c(name, [&m](Frame& f) { return m.dup(m.cstr(f.arg(0))); });
  add_c("strtok", [this, &m](Frame& f) {
    uint32_t at = f.arg(0) ? f.arg(0) : token_;
    if (!at)
      return 0u;
    const std::string stops = m.cstr(f.arg(1));
    const std::string text = m.cstr(at);
    const size_t begin = text.find_first_not_of(stops);
    if (begin == std::string::npos) {
      token_ = 0;
      return 0u;
    }
    const size_t end = text.find_first_of(stops, begin);
    token_ = end == std::string::npos ? 0 : at + uint32_t(end) + 1;
    if (token_)
      m.w8(token_ - 1, 0);
    return at + uint32_t(begin);
  });
  add_c("_memccpy", [&m](Frame& f) {
    for (uint32_t i = 0; i < f.arg(3); ++i) {
      const uint8_t c = m.r8(f.arg(1) + i);
      m.w8(f.arg(0) + i, c);
      if (c == uint8_t(f.arg(2)))
        return f.arg(0) + i + 1;
    }
    return 0u;
  });
  add_c("_msize", [&m](Frame& f) { return m.block_size(f.arg(0)); });
  auto digits = [&m](Frame& f, bool is_signed) {
    const uint32_t base = f.arg(2);
    uint32_t value = f.arg(0);
    const bool minus = is_signed && base == 10 && int32_t(value) < 0;
    if (minus)
      value = 0 - value;
    std::string out;
    if (base >= 2 && base <= 36) {
      do {
        out.insert(out.begin(),
                   "0123456789abcdefghijklmnopqrstuvwxyz"[value % base]);
        value /= base;
      } while (value);
    }
    if (minus)
      out.insert(out.begin(), '-');
    m.write(f.arg(1), out.c_str(), out.size() + 1);
    return f.arg(1);
  };
  for (const char* name : {"_itoa", "itoa", "_ltoa"})
    add_c(name, [digits](Frame& f) { return digits(f, true); });
  add_c("_ultoa", [digits](Frame& f) { return digits(f, false); });
  add_c("mbstowcs", [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(1));
    uint32_t n = 0;
    for (; f.arg(0) && n < f.arg(2) && n <= text.size(); ++n)
      m.w16(f.arg(0) + 2 * n, uint8_t(text.c_str()[n]));
    return uint32_t(text.size() < n || !f.arg(0) ? text.size() : n);
  });

  // msvcrt's generator, so that a seed gives what it gives on Windows.
  add_c("srand", [this](Frame& f) {
    random_ = f.arg(0);
    return 0u;
  });
  add_c("rand", [this](Frame&) {
    random_ = random_ * 214013 + 2531011;
    return (random_ >> 16) & 0x7FFF;
  });
  add_c("abs", [](Frame& f) {
    return int32_t(f.arg(0)) < 0 ? 0 - f.arg(0) : f.arg(0);
  });

  auto argument = [](Frame& f, int index) {
    const uint32_t words[2] = {f.arg(index), f.arg(index + 1)};
    double value;
    memcpy(&value, words, sizeof(value));
    return value;
  };
  const std::pair<const char*, double (*)(double)> functions[] = {
      {"floor", std::floor}, {"ceil", std::ceil}, {"fabs", std::fabs},
      {"exp", std::exp},     {"log", std::log},   {"log10", std::log10},
      {"tan", std::tan},     {"asin", std::asin}, {"acos", std::acos},
      {"atan", std::atan},   {"sinh", std::sinh}, {"cosh", std::cosh},
      {"tanh", std::tanh}};
  for (const auto& entry : functions) {
    double (*call)(double) = entry.second;
    functions_[entry.first] = {0, nullptr, [argument, call](Frame& f) {
                                 return call(argument(f, 0));
                               }};
  }
  functions_["pow"] = {0, nullptr, [argument](Frame& f) {
                         return std::pow(argument(f, 0), argument(f, 2));
                       }};
  functions_["fmod"] = {0, nullptr, [argument](Frame& f) {
                          return std::fmod(argument(f, 0), argument(f, 2));
                        }};
  functions_["modf"] = {0, nullptr, [&m, argument](Frame& f) {
                          double whole;
                          const double part = std::modf(argument(f, 0), &whole);
                          m.write(f.arg(2), &whole, sizeof(whole));
                          return part;
                        }};
  functions_["atof"] = {0, nullptr, [&m](Frame& f) {
                          return strtod(m.cstr(f.arg(0)).c_str(), nullptr);
                        }};
}

void Runtime::add_time() {
  Machine& m = machine_;
  auto broken_down = [this, &m](Frame& f, bool local) {
    const time_t when = time_t(int32_t(m.r32(f.arg(0))));
    const tm* t = local ? ::localtime(&when) : ::gmtime(&when);
    if (!t)
      return 0u;
    if (!tm_)
      tm_ = m.alloc(36);
    const int fields[9] = {t->tm_sec,  t->tm_min,  t->tm_hour,
                           t->tm_mday, t->tm_mon,  t->tm_year,
                           t->tm_wday, t->tm_yday, t->tm_isdst};
    m.write(tm_, fields, sizeof(fields));
    return tm_;
  };
  auto read_tm = [&m](uint32_t at) {
    int fields[9];
    m.read(at, fields, sizeof(fields));
    tm t = {};
    t.tm_sec = fields[0], t.tm_min = fields[1], t.tm_hour = fields[2];
    t.tm_mday = fields[3], t.tm_mon = fields[4], t.tm_year = fields[5];
    t.tm_wday = fields[6], t.tm_yday = fields[7], t.tm_isdst = fields[8];
    return t;
  };
  add_c("localtime", [broken_down](Frame& f) { return broken_down(f, true); });
  add_c("gmtime", [broken_down](Frame& f) { return broken_down(f, false); });
  add_c("mktime", [read_tm](Frame& f) {
    tm t = read_tm(f.arg(0));
    return uint32_t(::mktime(&t));
  });
  add_c("strftime", [&m, read_tm](Frame& f) {
    const tm t = read_tm(f.arg(3));
    // strftime indexes its names with these.
    if (t.tm_wday < 0 || t.tm_wday > 6 || t.tm_mon < 0 || t.tm_mon > 11)
      return 0u;
    char out[1024];
    const size_t size =
        ::strftime(out, sizeof(out), m.cstr(f.arg(2)).c_str(), &t);
    if (!size || size >= f.arg(1)) {
      if (f.arg(1))
        m.w8(f.arg(0), 0);
      return 0u;
    }
    m.write(f.arg(0), out, size + 1);
    return uint32_t(size);
  });
  add_c("clock", [](Frame&) {
    return uint32_t(double(::clock()) * 1000 / CLOCKS_PER_SEC);
  });
  auto milliseconds = [] {
    return uint64_t(std::chrono::duration_cast<std::chrono::milliseconds>(
                        std::chrono::system_clock::now().time_since_epoch())
                        .count());
  };
  add_c("_ftime", [&m, milliseconds](Frame& f) {
    const uint64_t now = milliseconds();
    m.w32(f.arg(0), uint32_t(now / 1000));
    m.w16(f.arg(0) + 4, uint16_t(now % 1000));
    m.w32(f.arg(0) + 6, 0);  // time zone, daylight saving
    return 0u;
  });
  add("GetSystemTimeAsFileTime", 1, [&m, milliseconds](Frame& f) {
    const uint64_t ticks = (milliseconds() + 11644473600000u) * 10000;
    m.write(f.arg(0), &ticks, sizeof(ticks));
    return 0u;
  });
  add("QueryPerformanceFrequency", 1, [&m](Frame& f) {
    const uint64_t rate = 1000000;
    m.write(f.arg(0), &rate, sizeof(rate));
    return 1u;
  });
  add("QueryPerformanceCounter", 1, [&m](Frame& f) {
    const uint64_t now =
        std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now().time_since_epoch())
            .count();
    m.write(f.arg(0), &now, sizeof(now));
    return 1u;
  });
  auto system_time = [&m](Frame& f, bool local) {
    timespec now;
    clock_gettime(CLOCK_REALTIME, &now);
    const tm* t = local ? ::localtime(&now.tv_sec) : ::gmtime(&now.tv_sec);
    const uint16_t out[8] = {
        uint16_t(t->tm_year + 1900), uint16_t(t->tm_mon + 1),
        uint16_t(t->tm_wday),        uint16_t(t->tm_mday),
        uint16_t(t->tm_hour),        uint16_t(t->tm_min),
        uint16_t(t->tm_sec),         uint16_t(now.tv_nsec / 1000000)};
    m.write(f.arg(0), out, sizeof(out));
    return 0u;
  };
  add("GetLocalTime", 1,
      [system_time](Frame& f) { return system_time(f, true); });
  add("GetSystemTime", 1,
      [system_time](Frame& f) { return system_time(f, false); });
}

// Descriptors: a FILE's _file member, which mingw's _fileno() reads itself.
FILE* Runtime::descriptor(uint32_t fd) {
  if (fd == 1 || fd == 2)
    return stdout;
  for (const auto& entry : files_)
    if (machine_.r32(entry.first + 16) == fd)
      return entry.second;
  return nullptr;
}

void Runtime::opened(uint32_t handle) {
  machine_.w32(handle + 16, next_descriptor_++);
}

void Runtime::note_end(uint32_t handle) {
  auto it = files_.find(handle);
  if (it != files_.end())
    machine_.w32(handle + 12, feof(it->second) ? MARK_EOF : 0);
}

void Runtime::add_files() {
  Machine& m = machine_;
  const uint32_t failed = uint32_t(-1);
  // 64-bit results come back in edx:eax.
  auto wide = [&m](long long value) {
    m.set(EDX, uint32_t(uint64_t(value) >> 32));
    return uint32_t(value);
  };
  add_c("_fileno", [&m](Frame& f) { return m.r32(f.arg(0) + 16); });
  add_c("_get_osfhandle", [](Frame& f) { return f.arg(0); });
  add_c("_fdopen", [this, &m](Frame& f) {
    for (const auto& entry : files_)
      if (m.r32(entry.first + 16) == f.arg(0))
        return entry.first;
    return 0u;
  });
  add_c("_read", [this, &m, failed](Frame& f) {
    FILE* in = descriptor(f.arg(0));
    if (!in || in == stdout || f.arg(2) > (1u << 24))
      return failed;
    std::string data(f.arg(2), 0);
    const size_t n = fread(&data[0], 1, data.size(), in);
    m.write(f.arg(1), data.data(), n);
    return uint32_t(n);
  });
  add_c("_close", [this, failed](Frame& f) {
    for (auto it = files_.begin(); it != files_.end(); ++it)
      if (machine_.r32(it->first + 16) == f.arg(0)) {
        fclose(it->second);
        files_.erase(it);
        return 0u;
      }
    return failed;
  });
  add_c("_lseeki64", [this, wide](Frame& f) {
    FILE* in = descriptor(f.arg(0));
    const long long to = (long long)(f.arg(1) | uint64_t(f.arg(2)) << 32);
    if (!in || in == stdout || f.arg(3) > 2 || to < LONG_MIN || to > LONG_MAX ||
        fseek(in, long(to), int(f.arg(3))))
      return wide(-1);
    return wide(ftell(in));
  });
  add_c("_telli64", [this, wide](Frame& f) {
    FILE* in = descriptor(f.arg(0));
    return wide(in && in != stdout ? ftell(in) : -1);
  });
  auto size_of = [](FILE* in) {
    struct stat info;
    fflush(in);
    return fstat(fileno(in), &info) ? -1LL : (long long)(info.st_size);
  };
  add_c("_filelengthi64", [this, wide, size_of](Frame& f) {
    FILE* in = descriptor(f.arg(0));
    return wide(in && in != stdout ? size_of(in) : -1);
  });
  add_c("_fstati64", [this, &m, size_of, failed](Frame& f) {
    FILE* in = descriptor(f.arg(0));
    if (!in)
      return failed;
    std::string out(48, 0);
    const uint16_t mode = in == stdout ? 0x2180 : 0x8180;  // console or file
    const long long size = in == stdout ? 0 : size_of(in);
    memcpy(&out[6], &mode, 2);
    memcpy(&out[24], &size, 8);
    m.write(f.arg(1), out.data(), out.size());
    return 0u;
  });
  add_c("ftell", [this, failed](Frame& f) {
    auto it = files_.find(f.arg(0));
    return it == files_.end() ? failed : uint32_t(ftell(it->second));
  });
  add_c("fseek", [this, failed](Frame& f) {
    auto it = files_.find(f.arg(0));
    if (it == files_.end() || f.arg(2) > 2)
      return failed;
    const int r = fseek(it->second, int32_t(f.arg(1)), int(f.arg(2)));
    note_end(f.arg(0));
    return uint32_t(r);
  });
  add_c("rewind", [this](Frame& f) {
    auto it = files_.find(f.arg(0));
    if (it != files_.end())
      rewind(it->second);
    note_end(f.arg(0));
    return 0u;
  });
  add_c("fgets", [this, &m](Frame& f) {
    auto it = files_.find(f.arg(2));
    if (it == files_.end() || int32_t(f.arg(1)) < 1)
      return 0u;
    std::string line;
    int c = 0;
    while (line.size() + 1 < f.arg(1) && line.size() < (1u << 24) &&
           (c = fgetc(it->second)) != EOF) {
      line.push_back(char(c));
      if (c == '\n')
        break;
    }
    note_end(f.arg(2));
    if (line.empty() && c == EOF)
      return 0u;
    m.write(f.arg(0), line.c_str(), line.size() + 1);
    return f.arg(0);
  });
  add_c("feof", [&m](Frame& f) { return m.r32(f.arg(0) + 12) & MARK_EOF; });
  add_c("ferror", [](Frame&) { return 0u; });
  add("CreateDirectoryA", 2, [&m](Frame& f) {
    const std::string path = sandbox(m.cstr(f.arg(0)));
    return uint32_t(!path.empty() && mkdir(path.c_str(), 0777) == 0);
  });
  add("GetFileAttributesA", 1, [&m, failed](Frame& f) {
    const std::string path = sandbox(m.cstr(f.arg(0)));
    struct stat info;
    if (path.empty() || stat(path.c_str(), &info))
      return failed;
    return S_ISDIR(info.st_mode) ? 0x10u : 0x80u;
  });

  // Rewrites the one line, leaving the rest of the file as the game's author
  // wrote it.
  add("WritePrivateProfileStringA", 4, [this, &m](Frame& f) {
    if (!f.arg(0))
      return 1u;  // flushes Windows' cache
    const std::string path = sandbox(f.arg(3) ? m.cstr(f.arg(3)) : "");
    if (path.empty())
      return 0u;
    const std::string section = m.cstr(f.arg(0));
    const std::string key = f.arg(1) ? m.cstr(f.arg(1)) : "";
    std::vector<std::string> lines;
    if (FILE* in = fopen(path.c_str(), "rb")) {
      std::string line;
      for (int c; (c = fgetc(in)) != EOF;) {
        if (c == '\n') {
          lines.push_back(line);
          line.clear();
        } else if (c != '\r') {
          line.push_back(char(c));
        }
      }
      if (!line.empty())
        lines.push_back(line);
      fclose(in);
    }
    auto trimmed = [](const std::string& text) {
      const size_t first = text.find_first_not_of(" \t");
      return first == std::string::npos
                 ? std::string()
                 : text.substr(first, text.find_last_not_of(" \t") - first + 1);
    };
    size_t begin = 0;
    const std::string header = "[" + section + "]";
    while (begin < lines.size() &&
           strcasecmp(trimmed(lines[begin]).c_str(), header.c_str()))
      ++begin;
    size_t end = begin + 1;
    while (end < lines.size() && trimmed(lines[end])[0] != '[')
      ++end;
    const std::string entry =
        f.arg(1) && f.arg(2) ? key + "=" + m.cstr(f.arg(2)) : "";
    if (begin == lines.size()) {
      if (!entry.empty()) {
        lines.push_back(header);
        lines.push_back(entry);
      }
    } else if (!f.arg(1)) {
      lines.erase(lines.begin() + begin, lines.begin() + end);
    } else {
      size_t at = begin + 1;
      while (
          at < end &&
          strcasecmp(trimmed(lines[at].substr(0, lines[at].find('='))).c_str(),
                     key.c_str()))
        ++at;
      if (at < end && entry.empty()) {
        lines.erase(lines.begin() + at);
      } else if (at < end) {
        lines[at] = entry;
      } else if (!entry.empty()) {
        while (end > begin + 1 && trimmed(lines[end - 1]).empty())
          --end;
        lines.insert(lines.begin() + end, entry);
      }
    }
    FILE* out = fopen(path.c_str(), "wb");
    if (!out)
      return 0u;
    for (const std::string& line : lines)
      fputs((line + "\r\n").c_str(), out);
    return uint32_t(fclose(out) == 0);
  });
}

// What there is only one answer to here: no debugger, console, second thread,
// other program or network.
void Runtime::add_answers() {
  Machine& m = machine_;
  auto answer = [this](const char* name, int args, uint32_t value) {
    add(name, args, [value](Frame&) { return value; });
  };
  answer("IsDebuggerPresent", 0, 0);
  answer("AddVectoredExceptionHandler", 2, 1);
  answer("RemoveVectoredExceptionHandler", 1, 1);
  answer("SetUnhandledExceptionFilter", 1, 0);
  answer("UnhandledExceptionFilter", 1, 1);
  answer("LocalFree", 1, 0);
  answer("DeleteAtom", 1, 0);
  answer("FormatMessageA", 7, 0);
  answer("AllocConsole", 0, 1);
  answer("AttachConsole", 1, 0);
  answer("FreeConsole", 0, 1);
  answer("SetConsoleTitleA", 1, 1);
  answer("GetStdHandle", 1, 1);
  answer("GetConsoleMode", 2, 0);
  answer("GetConsoleCP", 0, 1252);
  answer("Beep", 2, 1);
  answer("OpenProcess", 3, 0);
  answer("IsProcessorFeaturePresent", 1, 1);
  answer("InitializeCriticalSectionAndSpinCount", 2, 1);
  answer("ShowWindow", 2, 1);
  answer("SetWindowPos", 7, 1);
  answer("SetWindowTextA", 2, 1);
  answer("GetForegroundWindow", 0, 0);
  answer("GetActiveWindow", 0, 0);
  answer("FindWindowA", 2, 0);
  answer("GetParent", 1, 0);
  answer("GetCapture", 0, 0);
  answer("SetCursor", 1, 0);
  answer("ShowCursor", 1, 0);
  answer("LoadCursorA", 2, 0);
  answer("LoadIconA", 2, 0);
  answer("ShellExecuteA", 6, 5);  // SE_ERR_ACCESSDENIED
  add_c("system", [](Frame&) { return uint32_t(-1); });
  add_c("_fpreset", [](Frame&) { return 0u; });
  add_c("_invalid_parameter", [](Frame&) { return 0u; });
  add_c("_assert", [&m](Frame& f) {
    m.stop("assertion failed: " + m.cstr(f.arg(0)));
    return 0u;
  });
  add("TerminateProcess", 2, [&m](Frame&) {
    m.stop("the plugin ended the process");
    return 0u;
  });
  add("ExitProcess", 1, [&m](Frame&) {
    m.stop("the plugin ended the process");
    return 0u;
  });
  add("RaiseException", 4, [&m](Frame& f) {
    if (f.arg(0) != 0x406D1388)  // names a thread for the debugger
      m.stop("the plugin raised an exception");
    return 0u;
  });
  add("OutputDebugStringA", 1, [&m](Frame& f) {
    printf("debug: %s\n", m.cstr(f.arg(0)).c_str());
    return 0u;
  });
  add("GetSystemMetrics", 1, [](Frame& f) {
    return f.arg(0) == 0 ? 640u : f.arg(0) == 1 ? 480u : 0u;
  });
  add("GetClientRect", 2, [&m](Frame& f) {
    const uint32_t screen[4] = {0, 0, 640, 480};
    m.write(f.arg(1), screen, sizeof(screen));
    return 1u;
  });
  add("GetCursorPos", 1, [&m](Frame& f) {
    const uint32_t point[2] = {0, 0};
    m.write(f.arg(0), point, sizeof(point));
    return 1u;
  });
  add("ScreenToClient", 2, [](Frame&) { return 1u; });
  add("GetProcessAffinityMask", 3, [&m](Frame& f) {
    m.w32(f.arg(1), 1);
    m.w32(f.arg(2), 1);
    return 1u;
  });
  add("InterlockedCompareExchange", 3, [&m](Frame& f) {
    const uint32_t old = m.r32(f.arg(0));
    if (old == f.arg(2))
      m.w32(f.arg(0), f.arg(1));
    return old;
  });
  add("InitializeSListHead", 1, [&m](Frame& f) {
    const uint32_t empty[2] = {0, 0};
    m.write(f.arg(0), empty, sizeof(empty));
    return 0u;
  });
  add("GetCPInfo", 2, [&m](Frame& f) {
    const uint8_t info[20] = {1, 0, 0, 0, '?'};  // one byte per character
    m.write(f.arg(1), info, sizeof(info));
    return 1u;
  });
  add("GetVersionExA", 1, [&m](Frame& f) {
    const uint32_t xp[4] = {5, 1, 2600, 2};
    m.write(f.arg(0) + 4, xp, sizeof(xp));
    m.w8(f.arg(0) + 20, 0);
    return 1u;
  });
  // The game's folder under a name plugins can build paths from (sandbox()).
  auto place = [&m](uint32_t at, uint32_t size, const std::string& path) {
    if (path.size() + 1 > size)
      return uint32_t(path.size() + 1);
    m.write(at, path.c_str(), path.size() + 1);
    return uint32_t(path.size());
  };
  add("GetCurrentDirectoryA", 2,
      [place](Frame& f) { return place(f.arg(1), f.arg(0), GAME_FOLDER); });
  add("GetModuleFileNameA", 3, [place](Frame& f) {
    return place(f.arg(1), f.arg(2), std::string(GAME_FOLDER) + "\\RPG_RT.exe");
  });

  // gcc's shared runtime, for as long as nothing throws.
  add_c("__register_frame_info", [](Frame&) { return 0u; });
  add_c("__deregister_frame_info", [](Frame&) { return 0u; });
  add_c("_Unwind_SjLj_Register", [this, &m](Frame& f) {
    m.w32(f.arg(0), unwind_);
    unwind_ = f.arg(0);
    return 0u;
  });
  add_c("_Unwind_SjLj_Unregister", [this, &m](Frame& f) {
    unwind_ = m.r32(f.arg(0));
    return 0u;
  });

  // libcurl on a machine that is offline.
  for (const char* name :
       {"curl_easy_cleanup", "curl_global_cleanup", "curl_slist_free_all",
        "curl_easy_init", "curl_easy_setopt", "curl_easy_getinfo",
        "curl_multi_init", "curl_slist_append"})
    add_c(name, [](Frame&) { return 0u; });
  add_c("curl_global_init", [](Frame&) { return 0u; });
  add_c("curl_easy_perform", [](Frame&) { return 7u; });  // no connection
  add_c("curl_easy_strerror",
        [&m](Frame&) { return m.dup("Couldn't connect to server"); });
}
