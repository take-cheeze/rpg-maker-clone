// rgss-dll-host without Wine: the DLLs run on dynrpg-emu's x86 machine and
// reach the host only through its runtime's imports and, for Ruby extensions,
// the Ruby C API of ruby_api.hpp.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "../dynrpg-emu/machine.hpp"
#include "../dynrpg-emu/runtime.hpp"
#include "protocol.hpp"
#include "ruby_api.hpp"

namespace {

struct Host : Peer {
  Machine m;
  Runtime runtime{m};
  Ruby ruby{m, runtime, *this};
  std::map<std::string, Module> modules;
  std::map<std::string, std::string> found;  // files to load once called
  uint32_t call_window_proc = 0;

  Host() {
    runtime.module_handle = [this](const char* name) {
      const auto it = name ? module(dll_key(name)) : modules.end();
      return it == modules.end() ? 0u : it->second.base;
    };
    runtime.proc_address = [this](uint32_t handle, const std::string& name) {
      for (const auto& m : modules)
        if (m.second.base == handle)
          return m.second.find(name);
      return 0u;
    };
  }

  bool load(const char* file) {
    try {
      Module module = m.load(
          file, [this](const std::string& dll, const std::string& symbol) {
            // An extension imports Ruby from msvcrt-ruby191.dll or the like.
            if (dll_key(dll).find("ruby") != std::string::npos) {
              ruby.choose(dll);
              if (const uint32_t at = ruby.resolve(symbol))
                return at;
            }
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

  std::map<std::string, Module>::iterator module(const std::string& dll) {
    auto it = found.find(dll);
    if (it != found.end()) {
      const std::string file = it->second;
      found.erase(it);
      load(file.c_str());
    }
    return modules.find(dll);
  }

  // Peer: the engine may send requests of its own before it answers.
  std::string ask(const std::string& line) override {
    printf("\n\x01Q %s\n\x01.\n", line.c_str());
    const auto begin = std::chrono::steady_clock::now();
    std::string in;
    while (read_line(in)) {
      if (in[0] == '=' || in[0] == '!') {
        m.waited(std::chrono::steady_clock::now() - begin);
        if (in[0] == '!')
          throw RubyRaise{in.substr(2)};
        return in.substr(2);
      }
      answer(*this, in);
    }
    throw GuestError("the engine went away");
  }

  bool other(const std::string& line) {
    const std::vector<std::string> words = Ruby::split(line);
    try {
      if (words[0] == "L" && words.size() == 3) {
        auto it = module(dll_key(from_hex(words[1])));
        const uint32_t init =
            it == modules.end() ? 0 : it->second.find(from_hex(words[2]));
        if (!init)
          return false;
        ruby.bind_globals();
        m.call(init, {});
        printf("\n\x01R t\n");
      } else if (words[0] == "M" && words.size() >= 5) {
        size_t at = 3;
        const VALUE self = ruby.decode(words, at);
        const VALUE block = ruby.decode(words, at);
        std::vector<VALUE> args;
        while (at < words.size())
          args.push_back(ruby.decode(words, at));
        std::vector<std::string> changed;
        const VALUE result =
            ruby.invoke(strtoul(words[1].c_str(), nullptr, 10),
                        atoi(words[2].c_str()), self, block, args, &changed);
        const std::string token = ruby.encode(result);
        for (const std::string& change : changed)
          printf(
              "\n\x01"
              "B %s\n",
              change.c_str());
        printf("\n\x01R %s\n", token.c_str());
      } else if (words[0] == "K" && words.size() >= 3) {
        size_t at = 2;
        const VALUE yielded = ruby.decode(words, at);
        const VALUE result =
            ruby.run_block(strtoul(words[1].c_str(), nullptr, 10), yielded);
        printf("\n\x01R %s\n", ruby.encode(result).c_str());
      } else if (words[0] == "A" && words.size() >= 2) {
        size_t at = 1;
        printf("\n\x01R i%u\n", unsigned(ruby.decode(words, at)));
      } else if (words[0] == "I" && words.size() == 2) {
        const VALUE v = strtoul(words[1].c_str(), nullptr, 10);
        if (!ruby.known(v))
          return false;
        printf("\n\x01R %s\n", ruby.encode(v).c_str());
      } else if (words[0] == "H") {
        if (words.size() > 1)
          ruby.choose(from_hex(words[1]));
        printf("\n\x01R i%u\n", unsigned(Ruby::RGSS_BASE));
      } else {
        return false;
      }
    } catch (const RubyRaise& e) {
      printf("\n\x01T %s\n", e.value.c_str());
    } catch (const GuestError& e) {
      printf(
          "\n\x01"
          "E %s\n",
          e.what());
    }
    return true;
  }

  uint32_t find(const std::string& dll, const std::string& function) {
    auto it = module(dll);
    if (it != modules.end())
      return it->second.find(function);
    const char* name = windows_function(dll, function);
    if (!name || dll == "kernel32")
      return name ? runtime.resolve(dll, name) : 0;
    // CallWindowProcA(function, a, b, c, d) is function(a, b, c, d): pop ecx;
    // pop eax; push ecx; jmp eax.
    if (!call_window_proc)
      call_window_proc = put("\x59\x58\x51\xFF\xE0");
    return call_window_proc;
  }
  uint32_t put(const std::string& bytes) {
    const uint32_t at = m.alloc(bytes.size());
    m.write(at, bytes.data(), bytes.size());
    return at;
  }
  void poke(uint32_t at, const std::string& bytes) {
    m.write(at, bytes.data(), bytes.size());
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
    } catch (const RubyRaise&) {
      error = "a Ruby exception left the function";
    }
    return false;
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

// Exit status: 0 ran until stdin ended, 1 could not start. --serve-found is for
// files nobody named one by one: each loads when the game first calls it.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  const bool found = argc > 1 && !strcmp(argv[1], "--serve-found");
  if (argc < 3 || (!found && strcmp(argv[1], "--serve"))) {
    fputs("usage: rgss-dll-emu --serve <plugin.dll>...\n", stderr);
    return 1;
  }
  try {
    Host host;
    for (int i = 2; i < argc; ++i)
      if (found)
        host.found[dll_key(argv[i])] = argv[i];
      else if (!host.load(argv[i]))
        return 1;
    answer_calls(host);
  } catch (const std::exception& e) {
    fprintf(stderr, "rgss-dll-emu: %s\n", e.what());
    return 1;
  }
  return 0;
}
