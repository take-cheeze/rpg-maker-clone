// A 32-bit x86 process just large enough for a DynRPG plugin: memory, a heap, a
// PE loader, and traps where guest code calls out to the host.
#pragma once
#include <unicorn/unicorn.h>

#include <cstdint>
#include <functional>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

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

// What a trap sees: the arguments on the guest stack and the registers.
struct Frame {
  Machine& machine;
  uint32_t arg(int index) const;
  uint32_t reg(int uc_register) const;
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
  // Calls to these addresses run the given trap; anything else executed in the
  // range is reported through `unknown`.
  void trap_range(uint32_t begin,
                  uint32_t end,
                  std::function<const Trap*(uint32_t)> find);

  // Tells `seen` of the guest's own reads and writes in a range.
  void watch(uint32_t begin,
             uint32_t end,
             std::function<void(uint32_t at, uint32_t size, bool wrote)> seen);

  // Loads a PE32 DLL, moving it if its preferred range is taken. `resolve`
  // returns the address an import slot gets.
  Module load(
      const std::string& path,
      std::function<uint32_t(const std::string&, const std::string&)> resolve);

  // Runs a cdecl or stdcall guest function to its return; throws GuestError.
  uint32_t call(uint32_t address, const std::vector<uint32_t>& args);

  uint32_t reg(int uc_register) const;
  void set(int uc_register, uint32_t value);
  void stop(const std::string& why);  // from a trap: abandons the callback

 private:
  struct Range {
    uint32_t begin, end;
    std::function<const Trap*(uint32_t)> find;
  };
  static void on_access(uc_engine*,
                        uc_mem_type type,
                        uint64_t address,
                        int size,
                        int64_t value,
                        void* self);
  static bool on_invalid(uc_engine*,
                         uc_mem_type type,
                         uint64_t address,
                         int size,
                         int64_t value,
                         void* self);
  static void on_code(uc_engine*, uint64_t address, uint32_t size, void* self);
  void enter(const Trap& trap);

  uc_engine* uc_ = nullptr;
  std::vector<Trap> traps_;
  std::vector<Range*> ranges_;
  std::map<uint32_t, uint32_t> used_;                // block -> size asked for
  std::map<uint32_t, std::vector<uint32_t>> freed_;  // rounded size -> blocks
  std::vector<std::pair<uint32_t, uint32_t>> images_;
  uint32_t next_;
  std::function<void(uint32_t, uint32_t, bool)> seen_;
  std::string error_;
};
