// rgss-dll-host without Wine: the DLLs run on dynrpg-emu's x86 machine and
// reach the host only through its runtime's imports.
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "../dynrpg-emu/machine.hpp"
#include "../dynrpg-emu/runtime.hpp"
#include "protocol.hpp"

namespace {

struct Host {
  Machine m;
  Runtime runtime{m};
  std::map<std::string, Module> modules;

  bool load(const char* file) {
    try {
      Module module = m.load(
          file, [this](const std::string& dll, const std::string& symbol) {
            return runtime.resolve(dll, symbol);
          });
      if (module.entry != module.base)
        m.call(module.entry, {module.base, 1, 0});  // DLL_PROCESS_ATTACH
      modules[dll_key(file)] = module;
      return true;
    } catch (const GuestError& e) {
      fprintf(stderr, "rgss-dll-emu: cannot load %s: %s\n", file, e.what());
      return false;
    }
  }

  uint32_t find(const std::string& dll, const std::string& function) {
    auto it = modules.find(dll);
    return it == modules.end() ? 0 : it->second.find(function);
  }
  uint32_t put(const std::string& bytes) {
    const uint32_t at = m.alloc(bytes.size());
    m.write(at, bytes.data(), bytes.size());
    return at;
  }
  bool get(uint32_t at, size_t size, std::string& out) {
    return guarded([&] { out = m.bytes(at, size); });
  }
  void drop(uint32_t at) { m.free(at); }
  bool cstr(uint32_t at, std::string& out) {
    return guarded([&] { out = m.cstr(at); });
  }
  bool call(uint32_t address,
            const std::vector<uint32_t>& args,
            uint32_t& result,
            std::string& error) {
    try {
      result = m.call(address, args);
      return true;
    } catch (const GuestError& e) {
      error = e.what();
      return false;
    }
  }

  template <class F>
  bool guarded(F body) {
    try {
      body();
      return true;
    } catch (const GuestError&) {
      return false;
    }
  }
};

}  // namespace

// Exit status: 0 ran until stdin ended, 1 could not start.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  if (argc < 3 || strcmp(argv[1], "--serve")) {
    fputs("usage: rgss-dll-emu --serve <plugin.dll>...\n", stderr);
    return 1;
  }
  try {
    Host host;
    for (int i = 2; i < argc; ++i)
      if (!host.load(argv[i]))
        return 1;
    answer_calls(host);
  } catch (const std::exception& e) {
    fprintf(stderr, "rgss-dll-emu: %s\n", e.what());
    return 1;
  }
  return 0;
}
