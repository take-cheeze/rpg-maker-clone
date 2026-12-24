#include "runtime.hpp"

#include <dirent.h>
#include <fnmatch.h>
#include <sys/stat.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <ctime>

namespace {

const uint32_t FILE_SIZE = 32;  // msvcrt's FILE; _iob holds stdin, out, err

std::string lower(std::string text) {
  for (char& c : text)
    c = c >= 'A' && c <= 'Z' ? c + 32 : c;
  return text;
}

std::string trim(const std::string& text) {
  const size_t first = text.find_first_not_of(" \t\r\n");
  if (first == std::string::npos)
    return "";
  return text.substr(first, text.find_last_not_of(" \t\r\n") - first + 1);
}

// CP932's lead bytes.
bool lead_byte(uint8_t c) {
  return (c >= 0x81 && c <= 0x9F) || (c >= 0xE0 && c <= 0xFC);
}

}  // namespace

std::string Runtime::sandbox(std::string path) {
  for (char& c : path)
    if (c == '\\')
      c = '/';
  if (lower(path.substr(0, 8)) == "c:/game/")
    path.erase(0, 8);
  while (path.compare(0, 2, "./") == 0)
    path.erase(0, 2);
  if (path.empty())
    return path;
  if (path[0] == '/' || path.find(':') != std::string::npos ||
      ("/" + path + "/").find("/../") != std::string::npos) {
    fprintf(stderr, "dynrpg-emu: refused path '%s'\n", path.c_str());
    return "";
  }
  return path;
}

std::vector<Runtime::Found> Runtime::find(const std::string& pattern) {
  std::vector<Found> found;
  const std::string path = sandbox(pattern);
  if (path.empty())
    return found;
  const size_t slash = path.rfind('/');
  const std::string folder =
      slash == std::string::npos ? "." : path.substr(0, slash);
  const std::string mask = lower(path.substr(slash + 1));
  DIR* dir = opendir(folder.c_str());
  if (!dir)
    return found;
  while (const dirent* entry = readdir(dir)) {
    const std::string name = entry->d_name;
    // DOS's *.* also matches names without a dot.
    if (name == "." || name == ".." ||
        (mask != "*.*" &&
         fnmatch(mask.c_str(), lower(name).c_str(), FNM_NOESCAPE)))
      continue;
    struct stat info;
    if (stat((folder + "/" + name).c_str(), &info))
      continue;
    found.push_back({name, uint32_t(info.st_size), S_ISDIR(info.st_mode)});
    if (found.size() >= 4096)
      break;
  }
  closedir(dir);
  std::sort(found.begin(), found.end(),
            [](const Found& a, const Found& b) { return a.name > b.name; });
  return found;  // taken from the back, so in name order
}

Runtime::Runtime(Machine& machine) : machine_(machine) {
  iob_ = machine_.alloc(3 * FILE_SIZE);
  errno_ = machine_.alloc(4);
  add_memory();
  add_stdio();
  add_kernel();
  add_user();
  add_text();
  add_time();
  add_files();
  add_answers();
}

Runtime::~Runtime() {
  for (auto& entry : files_)
    fclose(entry.second);
}

void Runtime::add(const std::string& name,
                  int stdcall_args,
                  std::function<uint32_t(Frame&)> call) {
  functions_[name] = {4 * stdcall_args, std::move(call), nullptr};
}

void Runtime::add_c(const std::string& name,
                    std::function<uint32_t(Frame&)> call) {
  functions_[name] = {0, std::move(call), nullptr};
}

uint32_t Runtime::resolve(const std::string& dll, const std::string& name) {
  if (name == "_iob")
    return iob_;
  if (name == "__mb_cur_max") {
    const uint32_t at = machine_.alloc(4);
    machine_.w32(at, 1);
    return at;
  }
  // Ordinals name different functions in each DLL.
  uint32_t& at = resolved_[name[0] == '#' ? dll + name : name];
  // Calls each of a table's functions, so it has to run as guest code.
  if (name == "_initterm" && !at) {
    const uint8_t code[] = {0x56,                    // push esi
                            0x8B, 0x74, 0x24, 0x08,  // mov esi, [esp+8]
                            0x3B, 0x74, 0x24, 0x0C,  // next: cmp esi, [esp+12]
                            0x73, 0x0D,              // jae done
                            0x8B, 0x06,              // mov eax, [esi]
                            0x85, 0xC0,              // test eax, eax
                            0x74, 0x02,              // je skip
                            0xFF, 0xD0,              // call eax
                            0x83, 0xC6, 0x04,        // skip: add esi, 4
                            0xEB, 0xED,              // jmp next
                            0x5E,                    // done: pop esi
                            0xC3};                   // ret
    at = machine_.alloc(sizeof(code));
    machine_.write(at, code, sizeof(code));
  }
  if (!at)
    at = data(name);
  if (at)
    return at;
  Trap trap;
  trap.name = name;
  auto it = functions_.find(name[0] == '#' ? dll + name : name);
  if (it == functions_.end()) {
    Machine* machine = &machine_;
    const std::string what = "unimplemented import " + dll + " " + name;
    trap.call = [machine, what](Frame&) {
      machine->stop(what);
      return 0u;
    };
  } else {
    trap.pop = it->second.pop;
    trap.call = it->second.call;
    trap.real = it->second.real;
  }
  return at = machine_.trap(std::move(trap));
}

// -- memory, strings and numbers ----------------------------------------------

void Runtime::add_memory() {
  Machine& m = machine_;
  add_c("malloc", [&m](Frame& f) { return m.alloc(f.arg(0)); });
  add_c("calloc", [&m](Frame& f) {
    const uint64_t size = uint64_t(f.arg(0)) * f.arg(1);
    if (size > 0xFFFFFFFFu)
      throw GuestError("oversized calloc");
    return m.alloc(uint32_t(size));
  });
  add_c("realloc", [&m](Frame& f) { return m.realloc(f.arg(0), f.arg(1)); });
  add_c("free", [&m](Frame& f) {
    m.free(f.arg(0));
    return 0u;
  });
  auto copy = [&m](Frame& f) {
    const std::string from = m.bytes(f.arg(1), f.arg(2));
    m.write(f.arg(0), from.data(), from.size());
    return f.arg(0);
  };
  add_c("memcpy", copy);
  add_c("memmove", copy);
  add_c("memset", [&m](Frame& f) {
    const std::string fill(m.bytes(f.arg(0), f.arg(2)).size(), char(f.arg(1)));
    m.write(f.arg(0), fill.data(), fill.size());
    return f.arg(0);
  });
  add_c("memcmp", [&m](Frame& f) {
    const int r =
        m.bytes(f.arg(0), f.arg(2)).compare(m.bytes(f.arg(1), f.arg(2)));
    return uint32_t((r > 0) - (r < 0));
  });
  add_c("memchr", [&m](Frame& f) {
    const size_t at = m.bytes(f.arg(0), f.arg(2)).find(char(f.arg(1)));
    return at == std::string::npos ? 0u : uint32_t(f.arg(0) + at);
  });
  add_c("strlen", [&m](Frame& f) { return uint32_t(m.cstr(f.arg(0)).size()); });
  auto compare = [&m](Frame& f) {
    const int r = m.cstr(f.arg(0)).compare(m.cstr(f.arg(1)));
    return uint32_t((r > 0) - (r < 0));
  };
  add_c("strcmp", compare);
  add_c("strcoll", compare);
  add_c("strcpy", [&m](Frame& f) {
    const std::string from = m.cstr(f.arg(1));
    m.write(f.arg(0), from.c_str(), from.size() + 1);
    return f.arg(0);
  });
  add_c("strncmp", [&m](Frame& f) {
    const uint32_t size = f.arg(2);
    for (uint32_t i = 0; i < size && i < (1u << 24); ++i) {
      const uint8_t a = m.r8(f.arg(0) + i), b = m.r8(f.arg(1) + i);
      if (a != b)
        return uint32_t(a < b ? -1 : 1);
      if (!a)
        break;
    }
    return 0u;
  });
  add_c("strstr", [&m](Frame& f) {
    const size_t at = m.cstr(f.arg(0)).find(m.cstr(f.arg(1)));
    return at == std::string::npos ? 0u : uint32_t(f.arg(0) + at);
  });
  add_c("strchr", [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(0)) + '\0';
    const size_t at = text.find(char(f.arg(1)));
    return at == std::string::npos ? 0u : uint32_t(f.arg(0) + at);
  });
  add_c("strxfrm", [&m](Frame& f) {
    const std::string from = m.cstr(f.arg(1));
    if (from.size() < f.arg(2))
      m.write(f.arg(0), from.c_str(), from.size() + 1);
    return uint32_t(from.size());
  });
  add_c("strerror", [&m](Frame&) { return m.dup("error"); });
  add_c("atoi", [&m](Frame& f) {
    return uint32_t(strtol(m.cstr(f.arg(0)).c_str(), nullptr, 10));
  });
  add_c("toupper", [](Frame& f) {
    const uint32_t c = f.arg(0);
    return c >= 'a' && c <= 'z' ? c - 32 : c;
  });
  add_c("towlower", [](Frame& f) {
    const uint32_t c = f.arg(0) & 0xFFFF;
    return c >= 'A' && c <= 'Z' ? c + 32 : c;
  });
  add_c("towupper", [](Frame& f) {
    const uint32_t c = f.arg(0) & 0xFFFF;
    return c >= 'a' && c <= 'z' ? c - 32 : c;
  });
  add_c("iswctype", [](Frame&) { return 0u; });
  add_c("wcslen", [&m](Frame& f) {
    uint32_t n = 0;
    while (n < (1u << 20) && m.r16(f.arg(0) + 2 * n))
      ++n;
    return n;
  });
  add_c("setlocale", [&m](Frame&) { return m.dup("C"); });
  add_c("localeconv", [&m](Frame&) {
    const uint32_t at = m.alloc(64);
    m.w32(at, m.dup("."));
    for (int i = 1; i < 12; ++i)
      m.w32(at + 4 * i, m.dup(""));
    return at;
  });
  add_c("getenv", [](Frame&) { return 0u; });
  add_c("_errno", [this](Frame&) { return errno_; });
  add_c("time", [&m](Frame& f) {
    const uint32_t now = uint32_t(::time(nullptr));
    if (f.arg(0))
      m.w32(f.arg(0), now);
    return now;
  });
  add_c("_lock", [](Frame&) { return 0u; });
  add_c("_unlock", [](Frame&) { return 0u; });
  add_c("_amsg_exit", [&m](Frame&) {
    m.stop("the plugin's C runtime gave up");
    return 0u;
  });
  add_c("__dllonexit", [](Frame& f) { return f.arg(0); });
  add_c("abort", [&m](Frame&) {
    m.stop("the plugin called abort");
    return 0u;
  });
  add_c("exit", [&m](Frame&) {
    m.stop("the plugin called exit");
    return 0u;
  });
  auto real = [this](const char* name, std::function<double(Frame&)> call) {
    functions_[name] = {0, nullptr, std::move(call)};
  };
  auto argument = [](Frame& f, int index) {
    uint32_t words[2] = {f.arg(index), f.arg(index + 1)};
    double value;
    memcpy(&value, words, sizeof(value));
    return value;
  };
  real("sin", [argument](Frame& f) { return std::sin(argument(f, 0)); });
  real("cos", [argument](Frame& f) { return std::cos(argument(f, 0)); });
  real("sqrt", [argument](Frame& f) { return std::sqrt(argument(f, 0)); });
  real("atan2", [argument](Frame& f) {
    return std::atan2(argument(f, 0), argument(f, 2));
  });
  real("strtod", [&m](Frame& f) {
    const std::string text = m.cstr(f.arg(0));
    char* end = nullptr;
    const double value = strtod(text.c_str(), &end);
    if (f.arg(1))
      m.w32(f.arg(1), f.arg(0) + uint32_t(end - text.c_str()));
    return value;
  });
}

// -- formatted output and files -----------------------------------------------

std::string Runtime::format(uint32_t format_at, uint32_t args) {
  const std::string text = machine_.cstr(format_at);
  std::string out;
  auto word = [&] {
    const uint32_t value = machine_.r32(args);
    args += 4;
    return value;
  };
  for (size_t i = 0; i < text.size(); ++i) {
    if (text[i] != '%') {
      out.push_back(text[i]);
      continue;
    }
    std::string spec = "%";
    bool wide = false;
    char conversion = 0;
    for (++i; i < text.size(); ++i) {
      const char c = text[i];
      if (strchr("-+ #0123456789.", c)) {
        spec.push_back(c);
      } else if (c == '*') {
        spec += std::to_string(int(word()));
      } else if (strchr("hlzjt", c)) {
        wide = wide || (c == 'l' && i + 1 < text.size() && text[i + 1] == 'l');
      } else if (c == 'I' && text.compare(i, 3, "I64") == 0) {
        wide = true;
        i += 2;
      } else {
        conversion = c;
        break;
      }
    }
    // Bounded, so a hostile width cannot exhaust the host.
    if (spec.size() > 8 || out.size() > (1u << 20))
      throw GuestError("unreasonable format");
    char buffer[1024];
    if (conversion == '%') {
      out.push_back('%');
    } else if (conversion == 's') {
      const uint32_t at = word();
      const std::string value = at ? machine_.cstr(at) : "(null)";
      if (spec == "%") {
        out += value;
      } else {
        snprintf(buffer, sizeof(buffer), (spec + "s").c_str(), value.c_str());
        out += buffer;
      }
    } else if (conversion && strchr("diuoxXc", conversion)) {
      uint64_t value = word();
      if (wide)
        value |= uint64_t(word()) << 32;
      else if (conversion == 'd' || conversion == 'i')
        value = uint64_t(int64_t(int32_t(value)));
      if (conversion == 'c')
        snprintf(buffer, sizeof(buffer), (spec + "c").c_str(), int(value));
      else
        snprintf(buffer, sizeof(buffer), (spec + "ll" + conversion).c_str(),
                 static_cast<unsigned long long>(value));
      out += buffer;
    } else if (conversion && strchr("fFeEgGaA", conversion)) {
      uint32_t words[2];
      words[0] = word();
      words[1] = word();
      double value;
      memcpy(&value, words, sizeof(value));
      snprintf(buffer, sizeof(buffer), (spec + conversion).c_str(), value);
      out += buffer;
    } else if (conversion == 'p') {
      snprintf(buffer, sizeof(buffer), "%08X", word());
      out += buffer;
    }
  }
  return out;
}

FILE* Runtime::file(uint32_t handle) {
  if (handle == iob_ + FILE_SIZE || handle == iob_ + 2 * FILE_SIZE)
    return stdout;  // the report goes to stdout, as with dynrpg-host
  auto it = files_.find(handle);
  return it == files_.end() ? nullptr : it->second;
}

uint32_t Runtime::emit(uint32_t handle, const std::string& text) {
  if (FILE* out = file(handle))
    return uint32_t(fwrite(text.data(), 1, text.size(), out));
  return 0;
}

void Runtime::add_stdio() {
  Machine& m = machine_;
  const Register esp = ESP;
  add_c("printf", [this, &m, esp](Frame& f) {
    const uint32_t out = iob_ + FILE_SIZE;
    return emit(out, format(f.arg(0), m.reg(esp) + 8));
  });
  add_c("fprintf", [this, &m, esp](Frame& f) {
    return emit(f.arg(0), format(f.arg(1), m.reg(esp) + 12));
  });
  add_c("vfprintf", [this](Frame& f) {
    return emit(f.arg(0), format(f.arg(1), f.arg(2)));
  });
  add_c("sprintf", [this, &m, esp](Frame& f) {
    const std::string text = format(f.arg(1), m.reg(esp) + 12);
    m.write(f.arg(0), text.c_str(), text.size() + 1);
    return uint32_t(text.size());
  });
  add_c("fputs", [this, &m](Frame& f) {
    emit(f.arg(1), m.cstr(f.arg(0)));
    return 0u;
  });
  auto put = [this](Frame& f) {
    emit(f.arg(1), std::string(1, char(f.arg(0))));
    return f.arg(0);
  };
  add_c("fputc", put);
  add_c("putc", put);
  add_c("fwrite", [this, &m](Frame& f) {
    const uint32_t size = f.arg(1), count = f.arg(2);
    if (!size || count > (1u << 26) / size)
      return 0u;
    return emit(f.arg(3), m.bytes(f.arg(0), size * count)) / size;
  });
  add_c("_write", [this, &m](Frame& f) {
    const std::string text = m.bytes(f.arg(1), f.arg(2));
    if (FILE* out = descriptor(f.arg(0)))
      return uint32_t(fwrite(text.data(), 1, text.size(), out));
    return uint32_t(text.size());
  });
  add_c("fopen", [this, &m](Frame& f) {
    const std::string path = sandbox(m.cstr(f.arg(0)));
    const std::string mode = m.cstr(f.arg(1));
    FILE* opened = path.empty() ? nullptr : fopen(path.c_str(), mode.c_str());
    if (!opened)
      return 0u;
    const uint32_t handle = m.alloc(FILE_SIZE);
    files_[handle] = opened;
    this->opened(handle);
    return handle;
  });
  // A plugin's debug console would take stdout, and the report with it.
  add_c("freopen", [](Frame& f) { return f.arg(2); });
  add_c("fclose", [this, &m](Frame& f) {
    auto it = files_.find(f.arg(0));
    if (it == files_.end())
      return uint32_t(-1);
    fclose(it->second);
    files_.erase(it);
    m.free(f.arg(0));
    return 0u;
  });
  add_c("fread", [this, &m](Frame& f) {
    FILE* in = file(f.arg(3));
    const uint32_t size = f.arg(1), count = f.arg(2);
    if (!in || !size || count > (1u << 24) / size)
      return 0u;
    std::string data(size * count, 0);
    const size_t n = fread(&data[0], 1, data.size(), in);
    m.write(f.arg(0), data.data(), n);
    note_end(f.arg(3));
    return uint32_t(n / size);
  });
  auto get = [this](Frame& f) {
    FILE* in = file(f.arg(0));
    const int c = in ? fgetc(in) : EOF;
    note_end(f.arg(0));
    return uint32_t(c);
  };
  add_c("getc", get);
  add_c("fgetc", get);
  add_c("ungetc", [this](Frame& f) {
    FILE* in = file(f.arg(1));
    return uint32_t(in ? ungetc(int(f.arg(0)), in) : EOF);
  });
  add_c("fflush", [this](Frame& f) {
    if (FILE* out = file(f.arg(0)))
      fflush(out);
    return 0u;
  });
  add_c("setvbuf", [](Frame&) { return 0u; });
  add_c("fgetpos", [this, &m](Frame& f) {
    FILE* in = file(f.arg(0));
    if (!in)
      return uint32_t(-1);
    const long at = ftell(in);
    m.w32(f.arg(1), uint32_t(at));
    m.w32(f.arg(1) + 4, 0);
    return at < 0 ? uint32_t(-1) : 0u;
  });
  add_c("fsetpos", [this, &m](Frame& f) {
    FILE* in = file(f.arg(0));
    return uint32_t(in ? fseek(in, long(m.r32(f.arg(1))), SEEK_SET) : -1);
  });
  add_c("remove", [&m](Frame& f) {
    const std::string path = sandbox(m.cstr(f.arg(0)));
    return uint32_t(path.empty() ? -1 : ::remove(path.c_str()));
  });
}

// -- KERNEL32
// ------------------------------------------------------------------

Runtime::Ini Runtime::read_ini(uint32_t path_at) {
  Ini ini;
  const std::string path = sandbox(machine_.cstr(path_at));
  FILE* in = path.empty() ? nullptr : fopen(path.c_str(), "rb");
  if (!in)
    return ini;
  std::string line;
  for (int c = 0; c != EOF;) {
    c = fgetc(in);
    if (c != EOF && c != '\n') {
      if (line.size() < 4096)
        line.push_back(char(c));
      continue;
    }
    const std::string text = trim(line);
    line.clear();
    if (text.size() > 1 && text.front() == '[' && text.back() == ']') {
      ini.push_back({text.substr(1, text.size() - 2), {}});
    } else if (!ini.empty() && !text.empty() && text[0] != ';') {
      const size_t equals = text.find('=');
      if (equals != std::string::npos)
        ini.back().second.push_back(
            {trim(text.substr(0, equals)), trim(text.substr(equals + 1))});
    }
    if (ini.size() > 1000)
      break;
  }
  fclose(in);
  return ini;
}

void Runtime::add_kernel() {
  Machine& m = machine_;
  // Writes `text` into a `size`-byte buffer, NUL included; the length written.
  auto reply = [&m](uint32_t at, uint32_t size, const std::string& text) {
    if (!size)
      return 0u;
    const std::string cut = text.substr(0, size - 1);
    m.write(at, cut.c_str(), cut.size() + 1);
    return uint32_t(cut.size());
  };
  auto value_of = [this, &m](uint32_t path_at, uint32_t section_at,
                             uint32_t key_at, std::string& value) {
    const std::string section = lower(m.cstr(section_at)),
                      key = lower(m.cstr(key_at));
    for (const auto& part : read_ini(path_at))
      if (lower(part.first) == section)
        for (const auto& entry : part.second)
          if (lower(entry.first) == key) {
            value = entry.second;
            return true;
          }
    return false;
  };
  add("GetPrivateProfileStringA", 6, [&m, reply, value_of](Frame& f) {
    std::string value = f.arg(2) ? m.cstr(f.arg(2)) : "";
    value_of(f.arg(5), f.arg(0), f.arg(1), value);
    return reply(f.arg(3), f.arg(4), value);
  });
  add("GetPrivateProfileIntA", 4, [value_of](Frame& f) {
    std::string value;
    return value_of(f.arg(3), f.arg(0), f.arg(1), value)
               ? uint32_t(strtol(value.c_str(), nullptr, 10))
               : f.arg(2);
  });
  add("GetPrivateProfileSectionA", 4, [this, &m](Frame& f) {
    const std::string section = lower(m.cstr(f.arg(0)));
    const uint32_t size = f.arg(2);
    std::string out;
    for (const auto& part : read_ini(f.arg(3)))
      if (lower(part.first) == section) {
        for (const auto& entry : part.second)
          out += entry.first + "=" + entry.second + '\0';
        break;
      }
    // "key=value\0...\0\0"; the count excludes the last NUL.
    if (size < 2)
      return 0u;
    if (out.size() > size - 2)
      out.resize(size - 2);
    m.write(f.arg(1), (out + std::string(2, '\0')).data(), out.size() + 2);
    return uint32_t(out.size());
  });

  const auto handle = [this, &m](Frame& f) {
    const std::string name = f.arg(0) ? m.cstr(f.arg(0)) : "";
    return module_handle ? module_handle(f.arg(0) ? name.c_str() : nullptr)
                         : 0u;
  };
  add("GetModuleHandleA", 1, handle);
  add("GetSystemDirectoryA", 2, [reply](Frame& f) {
    return reply(f.arg(0), f.arg(1), "C:\\windows\\system32");
  });
  add("GetModuleHandleW", 1, [](Frame&) { return 0u; });
  add("FreeLibrary", 1, [](Frame&) { return 1u; });
  add("LoadLibraryA", 1, handle);
  add("GetProcAddress", 2, [this, &m](Frame& f) {
    // An ordinal takes the place of the name's address.
    return proc_address && f.arg(1) > 0xFFFF
               ? proc_address(f.arg(0), m.cstr(f.arg(1)))
               : 0u;
  });
  const auto move = [&m](Frame& f) {
    const std::string bytes = m.bytes(f.arg(1), f.arg(2));
    m.write(f.arg(0), bytes.data(), bytes.size());
    return f.arg(0);
  };
  add("RtlMoveMemory", 3, move);
  add("RtlCopyMemory", 3, move);
  const auto fill = [&m](uint32_t at, uint32_t size, char byte) {
    const std::string bytes(m.bytes(at, size).size(), byte);
    m.write(at, bytes.data(), bytes.size());
    return at;
  };
  add("RtlZeroMemory", 2,
      [fill](Frame& f) { return fill(f.arg(0), f.arg(1), 0); });
  add("RtlFillMemory", 3,
      [fill](Frame& f) { return fill(f.arg(0), f.arg(1), char(f.arg(2))); });
  add("VirtualProtect", 4, [&m](Frame& f) {
    if (f.arg(3))
      m.w32(f.arg(3), 0x20);  // PAGE_EXECUTE_READ; all memory is writable
    return 1u;
  });
  add("VirtualQuery", 3, [&m](Frame& f) {
    if (f.arg(2) < 28)
      return 0u;
    const uint32_t page = f.arg(0) & ~0xFFFu;
    const uint32_t info[7] = {page, page, 0x40, 0x1000, 0x1000, 0x40, 0x20000};
    m.write(f.arg(1), info, sizeof(info));
    return 28u;
  });

  add("GetLastError", 0, [this](Frame&) { return last_error_; });
  add("SetLastError", 1, [this](Frame& f) {
    last_error_ = f.arg(0);
    return 0u;
  });
  add("GetCurrentThreadId", 0, [](Frame&) { return 1u; });
  add("GetCurrentProcessId", 0, [](Frame&) { return 1u; });
  add("GetCurrentProcess", 0, [](Frame&) { return uint32_t(-1); });
  add("GetCurrentThread", 0, [](Frame&) { return uint32_t(-2); });
  add("GetTickCount", 0,
      [](Frame&) { return uint32_t(double(clock()) * 1000 / CLOCKS_PER_SEC); });
  add("Sleep", 1, [](Frame&) { return 0u; });

  // One thread: synchronisation objects only need to exist.
  auto object = [this](Frame&) { return handle_ += 4; };
  add("CreateMutexA", 3, object);
  add("CreateSemaphoreA", 4, object);
  add("CreateEventA", 4, object);
  auto yes = [](Frame&) { return 1u; };
  auto zero = [](Frame&) { return 0u; };
  add("CloseHandle", 1, [this](Frame& f) {
    finds_.erase(f.arg(0));
    return 1u;
  });
  add("DuplicateHandle", 7, [this, &m](Frame& f) {
    if (f.arg(3))
      m.w32(f.arg(3), handle_ += 4);
    return 1u;
  });
  add("GetHandleInformation", 2, [&m](Frame& f) {
    m.w32(f.arg(1), 0);
    return 1u;
  });
  add("GetThreadPriority", 1, [](Frame&) { return 0u; });
  add("SetThreadPriority", 2, yes);
  add("ReleaseMutex", 1, yes);
  add("ReleaseSemaphore", 3, yes);
  add("SetEvent", 1, yes);
  add("ResetEvent", 1, yes);
  add("WaitForSingleObject", 2, zero);
  for (const char* name : {"InitializeCriticalSection", "EnterCriticalSection",
                           "LeaveCriticalSection", "DeleteCriticalSection"})
    add(name, 1, zero);
  add("TryEnterCriticalSection", 1, yes);
  add("SetCriticalSectionSpinCount", 2, [](Frame&) { return 0u; });

  auto step = [&m](uint32_t at, uint32_t by) {
    const uint32_t value = m.r32(at) + by;
    m.w32(at, value);
    return value;
  };
  add("InterlockedIncrement", 1,
      [step](Frame& f) { return step(f.arg(0), 1); });
  add("InterlockedDecrement", 1,
      [step](Frame& f) { return step(f.arg(0), uint32_t(-1)); });
  add("InterlockedExchangeAdd", 2,
      [step](Frame& f) { return step(f.arg(0), f.arg(1)) - f.arg(1); });
  add("InterlockedExchange", 2, [&m](Frame& f) {
    const uint32_t old = m.r32(f.arg(0));
    m.w32(f.arg(0), f.arg(1));
    return old;
  });

  add("TlsAlloc", 0, [this](Frame&) {
    tls_.push_back(0);
    return uint32_t(tls_.size() - 1);
  });
  add("TlsFree", 1, yes);
  add("TlsGetValue", 1, [this](Frame& f) {
    return f.arg(0) < tls_.size() ? tls_[f.arg(0)] : 0u;
  });
  add("TlsSetValue", 2, [this](Frame& f) {
    if (f.arg(0) >= tls_.size())
      return 0u;
    tls_[f.arg(0)] = f.arg(1);
    return 1u;
  });

  add("AddAtomA", 1, [this, &m](Frame& f) {
    const std::string name = m.cstr(f.arg(0));
    auto it = atoms_.find(name);
    if (it == atoms_.end())
      it = atoms_.insert({name, uint32_t(0xC000 + atoms_.size())}).first;
    return it->second;
  });
  add("FindAtomA", 1, [this, &m](Frame& f) {
    auto it = atoms_.find(m.cstr(f.arg(0)));
    return it == atoms_.end() ? 0u : it->second;
  });
  add("GetAtomNameA", 3, [this, reply](Frame& f) {
    for (const auto& atom : atoms_)
      if (atom.second == f.arg(0))
        return reply(f.arg(1), f.arg(2), atom.first);
    return 0u;
  });

  // Code pages: text is passed through byte for byte, which is exact for ASCII.
  add("IsDBCSLeadByteEx", 2,
      [](Frame& f) { return uint32_t(lead_byte(uint8_t(f.arg(1)))); });
  add("MultiByteToWideChar", 6, [&m](Frame& f) {
    const std::string from = int32_t(f.arg(3)) < 0
                                 ? m.cstr(f.arg(2)) + '\0'
                                 : m.bytes(f.arg(2), f.arg(3));
    if (f.arg(5)) {
      if (from.size() > f.arg(5))
        return 0u;
      for (size_t i = 0; i < from.size(); ++i)
        m.w16(f.arg(4) + 2 * i, uint8_t(from[i]));
    }
    return uint32_t(from.size());
  });
  add("WideCharToMultiByte", 8, [&m](Frame& f) {
    const bool terminated = int32_t(f.arg(3)) < 0;
    std::string out;
    for (uint32_t i = 0; terminated || i < f.arg(3); ++i) {
      const uint16_t c = m.r16(f.arg(2) + 2 * i);
      out.push_back(c < 256 ? char(c) : '?');
      if ((terminated && !c) || out.size() > (1u << 20))
        break;
    }
    if (f.arg(5)) {
      if (out.size() > f.arg(5))
        return 0u;
      m.write(f.arg(4), out.data(), out.size());
    }
    if (f.arg(7))
      m.w32(f.arg(7), 0);
    return uint32_t(out.size());
  });
  // Listing is as confined as opening. WIN32_FIND_DATAA is 320 bytes, with the
  // size at 32 and the name at 44.
  auto next = [this, &m](uint32_t handle, uint32_t data) {
    auto it = finds_.find(handle);
    if (it == finds_.end() || it->second.empty()) {
      last_error_ = 18;  // ERROR_NO_MORE_FILES
      return 0u;
    }
    const Found found = it->second.back();
    it->second.pop_back();
    std::string out(320, 0);
    const uint32_t attributes = found.directory ? 0x10 : 0x80;
    memcpy(&out[0], &attributes, 4);
    memcpy(&out[32], &found.size, 4);
    memcpy(&out[44], found.name.data(),
           std::min<size_t>(found.name.size(), 259));
    m.write(data, out.data(), out.size());
    return 1u;
  };
  add("FindFirstFileA", 2, [this, &m, next](Frame& f) {
    const uint32_t handle = handle_ += 4;
    finds_[handle] = find(m.cstr(f.arg(0)));
    if (next(handle, f.arg(1)))
      return handle;
    finds_.erase(handle);
    last_error_ = 2;  // ERROR_FILE_NOT_FOUND
    return uint32_t(-1);
  });
  add("FindNextFileA", 2,
      [next](Frame& f) { return next(f.arg(0), f.arg(1)); });
  add("FindClose", 1, [this](Frame& f) {
    finds_.erase(f.arg(0));
    return 1u;
  });
  add("DeleteFileA", 1, [&m](Frame& f) {
    const std::string path = sandbox(m.cstr(f.arg(0)));
    return uint32_t(!path.empty() && ::remove(path.c_str()) == 0);
  });
}

// -- USER32: there is no window and no keyboard
// --------------------------------

void Runtime::add_user() {
  Machine& m = machine_;
  add("MessageBoxA", 4, [&m](Frame& f) {
    printf("MessageBox: [%s] %s\n", f.arg(2) ? m.cstr(f.arg(2)).c_str() : "",
           f.arg(1) ? m.cstr(f.arg(1)).c_str() : "");
    return 6u;  // IDYES
  });
  auto zero = [](Frame&) { return 0u; };
  // The state's high bit is set for a key held down; the low one, for one
  // pressed since the last call, is not kept.
  for (const char* name : {"GetKeyState", "GetAsyncKeyState"})
    add(name, 1, [this](Frame& f) {
      return keys_.count(int(f.arg(0))) ? 0xFFFF8000u : 0u;
    });
  add("GetAncestor", 2, zero);
  add("GetDesktopWindow", 0, zero);
  add("GetWindowLongA", 2, zero);
  add("IsWindow", 1, zero);
  add("PostMessageA", 4, zero);
  add("keybd_event", 4, zero);
  add("MapVirtualKeyA", 2, zero);
  add("ChangeDisplaySettingsA", 2, zero);
  add("GetWindowRect", 2, [&m](Frame& f) {
    const uint32_t screen[4] = {0, 0, 640, 480};
    m.write(f.arg(1), screen, sizeof(screen));
    return 1u;
  });
  // XInputGetState, SetState, GetCapabilities and Enable: no controller.
  auto unplugged = [](Frame&) { return 1167u; };
  add("xinput1_3.dll#2", 2, unplugged);
  add("xinput1_3.dll#3", 2, unplugged);
  add("xinput1_3.dll#4", 3, unplugged);
  add("xinput1_3.dll#5", 1, zero);
  add("GetKeyboardState", 1, [this, &m](Frame& f) {
    std::string all(256, 0);
    for (int key : keys_)
      if (key >= 0 && key < 256)
        all[key] = char(0x80);
    m.write(f.arg(0), all.data(), all.size());
    return 1u;
  });
}
