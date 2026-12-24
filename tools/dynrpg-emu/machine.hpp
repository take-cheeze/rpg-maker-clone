// A 32-bit x86 process just large enough for a DynRPG plugin: memory, a heap, a
// PE loader, and traps where guest code calls out to the host. The CPU is
// tiny386 (3rd/tiny386).
#pragma once
#include <chrono>
#include <cstdint>
#include <functional>
#include <map>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

#include "aot.h"

// Anything the guest did that ends the current callback.
struct GuestError : std::runtime_error {
  using std::runtime_error::runtime_error;
};

struct Module {
  uint32_t base = 0, entry = 0;
  std::map<std::string, uint32_t> exports;
  uint32_t find(const std::string& name) const {
    auto it = exports.find(name);
    return it == exports.end() ? 0 : it->second;
  }
};

class Machine;
struct CPUI386;

// Numbered as the CPU numbers them.
enum Register { EAX, ECX, EDX, EBX, ESP, EBP, ESI, EDI, EIP };

// What a trap sees: the arguments on the guest stack and the registers.
struct Frame {
  Machine& machine;
  uint32_t arg(int index) const;
  uint32_t reg(Register which) const;
};

struct Trap {
  std::string name;
  int pop = 0;  // bytes of arguments the callee removes (stdcall, Delphi)
  // The result goes to eax. A trap returning a double sets `real` instead,
  // which the caller finds in st0.
  std::function<uint32_t(Frame&)> call;
  std::function<double(Frame&)> real;
};

class Machine {
 public:
  Machine();
  ~Machine();
  Machine(const Machine&) = delete;
  Machine& operator=(const Machine&) = delete;

  // Memory. Every access throws GuestError outside what is mapped.
  void read(uint32_t at, void* out, size_t size);
  // Whether the page at `at` was stored to since the last call for it.
  bool take_written(uint32_t at);
  // Whether guest memory there equals `data`, without copying it out.
  bool holds(uint32_t at, const void* data, size_t size) const;
  void write(uint32_t at, const void* data, size_t size);
  uint32_t r32(uint32_t at);
  uint16_t r16(uint32_t at);
  uint8_t r8(uint32_t at);
  void w32(uint32_t at, uint32_t value);
  void w16(uint32_t at, uint16_t value);
  void w8(uint32_t at, uint8_t value);
  std::string cstr(uint32_t at);
  std::string bytes(uint32_t at, size_t size);
  void map(uint32_t at, uint32_t size);

  // Zeroed guest heap blocks.
  uint32_t alloc(uint32_t size);
  uint32_t realloc(uint32_t at, uint32_t size);
  void free(uint32_t at);
  uint32_t block_size(uint32_t at) const;
  uint32_t dup(const std::string& text);  // with its NUL

  // A guest function pointer that runs `trap`.
  uint32_t trap(Trap trap);
  // Maps the range so that running anywhere in it asks `find` for a trap;
  // without one it is a bad call.
  void trap_range(uint32_t begin,
                  uint32_t end,
                  std::function<const Trap*(uint32_t)> find);

  // Loads a PE32 DLL, moving it if its preferred range is taken. `resolve`
  // returns the address an import slot gets.
  Module load(
      const std::string& path,
      std::function<uint32_t(const std::string&, const std::string&)> resolve);

  // Runs a cdecl or stdcall guest function to its return; throws GuestError.
  uint32_t call(uint32_t address, const std::vector<uint32_t>& args);

  uint32_t reg(Register which) const;
  void set(Register which, uint32_t value);
  void stop(const std::string& why);  // from a trap: abandons the callback
  // From a trap: time that does not count towards the callback's limit.
  void waited(std::chrono::steady_clock::duration time) { waited_ += time; }

 private:
  struct Range {
    uint32_t begin, end;
    std::function<const Trap*(uint32_t)> find;
  };
  void enter(const Trap& trap);
  // The host pointer for a mapped guest address, or null.
  uint8_t* at_physical(uint32_t address) const;
  // Runs from `address` until it returns to the sentinel.
  void run(uint32_t address);
  std::string describe_fault();
  // Runs translated blocks from the current address for as long as there are
  // any, then one instruction on the interpreter; false if that one raised.
  bool step();
  // Runs one block on both and complains where they differ.
  struct Compiled {
    uint32_t (*run)(Aot*, uint32_t);
    uint32_t entry, delta;
    uint32_t begin, end;  // all the code of `run`
  };
  void check(uint32_t at, const Compiled& block, Aot& aot);

  CPUI386* cpu_ = nullptr;
  uint8_t* physical_ = nullptr;
  uint32_t used_pages_;  // physical pages handed out
  std::vector<uint32_t> pages_;
  // Stores by the host and translated code, by physical page; the core's are
  // in the page tables' dirty bits.
  std::vector<uint8_t> written_;  // guest page -> physical page, 0 if unmapped
  std::unordered_map<uint32_t, Compiled> compiled_;  // by guest address
  // For translated code, once there is any (aot.h).
  std::vector<uintptr_t> loads_, stores_;
  uintptr_t offset(uint32_t page) const;
  void use_translated(const AotModule& module,
                      uint32_t base,
                      uint32_t preferred);
  // Write-protects the pages translated code came from.
  void protect(uint32_t begin, uint32_t end);
  // Lets the page be written, by dropping what was translated from it.
  void unprotect(uint32_t at);
  uint32_t& page_entry(uint32_t at);
  uint64_t translated_ = 0, interpreted_ = 0;  // instructions
  bool checking_ = false;
  std::vector<Trap> traps_;
  std::vector<Range*> ranges_;
  std::map<uint32_t, uint32_t> used_;                // block -> size asked for
  std::map<uint32_t, std::vector<uint32_t>> freed_;  // rounded size -> blocks
  std::vector<std::pair<uint32_t, uint32_t>> images_;
  uint32_t next_;
  std::string error_;
  int depth_ = 0;  // nested call()s
  std::chrono::steady_clock::duration waited_{};
};
