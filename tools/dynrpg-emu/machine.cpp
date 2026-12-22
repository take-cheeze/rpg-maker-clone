#include "machine.hpp"

#include <unicorn/x86.h>

#include <cstdio>
#include <cstring>

namespace {

const uint32_t HEAP = 0x10000000, HEAP_SIZE = 0x4000000;
const uint32_t STACK = 0x20000000, STACK_SIZE = 0x200000;
const uint32_t TEB = 0x30000000;
// trap n lives at TRAPS + 16 * (n + 1); TRAPS itself is where calls return to.
const uint32_t TRAPS = 0x70000000, TRAPS_SIZE = 0x20000;
const uint32_t REAL_VALUE = TRAPS + TRAPS_SIZE - 16;  // a double
const uint32_t REAL_RETURN = REAL_VALUE - 16;  // fld qword [REAL_VALUE]; ret
const uint32_t MAX_IMAGE = 0x4000000;
// A runaway callback is abandoned after this long.
const uint64_t CALL_TIMEOUT_US = 10 * 1000 * 1000;

void check(uc_err error, const char* what) {
  if (error != UC_ERR_OK)
    throw GuestError(std::string(what) + ": " + uc_strerror(error));
}

uint32_t round_up(uint32_t value, uint32_t to) {
  return (value + to - 1) & ~(to - 1);
}

}  // namespace

uint32_t Frame::arg(int index) const {
  return machine.r32(machine.reg(UC_X86_REG_ESP) + 4 + 4 * index);
}

uint32_t Frame::reg(int uc_register) const {
  return machine.reg(uc_register);
}

Machine::Machine() : next_(HEAP) {
  check(uc_open(UC_ARCH_X86, UC_MODE_32, &uc_), "cannot start the emulator");
  map(HEAP, HEAP_SIZE);
  map(STACK, STACK_SIZE);
  map(TEB, 0x1000);
  map(TRAPS, TRAPS_SIZE);

  const uint8_t fld_ret[] = {0xDD, 0x05, 0, 0, 0, 0, 0xC3};
  write(REAL_RETURN, fld_ret, sizeof(fld_ret));
  w32(REAL_RETURN + 2, REAL_VALUE);

  // fs: addresses the thread block through a descriptor, and loading a table
  // needs flat ones for the other segments.
  auto entry = [](uint32_t base, uint32_t limit, uint64_t flags) {
    return uint64_t(limit & 0xFFFF) | uint64_t(base & 0xFFFFFF) << 16 |
           uint64_t(0x93) << 40 | uint64_t(limit >> 16 & 0xF) << 48 |
           flags << 52 | uint64_t(base >> 24) << 56;
  };
  const uint64_t table[] = {0, entry(TEB, 0xFFF, 0x4), entry(0, 0xFFFFF, 0xC)};
  write(TEB + 0x800, table, sizeof(table));
  uc_x86_mmr gdtr = {0, TEB + 0x800, sizeof(table) - 1, 0};
  check(uc_reg_write(uc_, UC_X86_REG_GDTR, &gdtr), "cannot set the GDT");
  for (int segment : {UC_X86_REG_SS, UC_X86_REG_DS, UC_X86_REG_ES})
    set(segment, 16);
  set(UC_X86_REG_FS, 8);
  w32(TEB, 0xFFFFFFFF);  // empty SEH chain
  w32(TEB + 0x18, TEB);

  uc_hook hook;
  check(uc_hook_add(uc_, &hook, UC_HOOK_MEM_INVALID,
                    reinterpret_cast<void*>(&on_invalid), this, 1, 0),
        "cannot hook");
  trap_range(TRAPS + 16, REAL_RETURN - 1, [this](uint32_t at) {
    const uint32_t index = (at - TRAPS) / 16 - 1;
    return at % 16 == 0 && index < traps_.size() ? &traps_[index] : nullptr;
  });
}

Machine::~Machine() {
  uc_close(uc_);
  for (Range* range : ranges_)
    delete range;
}

void Machine::map(uint32_t at, uint32_t size) {
  check(uc_mem_map(uc_, at, round_up(size, 0x1000), UC_PROT_ALL), "cannot map");
}

void Machine::read(uint32_t at, void* out, size_t size) {
  if (size && uc_mem_read(uc_, at, out, size) != UC_ERR_OK) {
    char text[48];
    snprintf(text, sizeof(text), "read of %08X", at);
    throw GuestError(text);
  }
}

void Machine::write(uint32_t at, const void* data, size_t size) {
  if (size && uc_mem_write(uc_, at, data, size) != UC_ERR_OK) {
    char text[48];
    snprintf(text, sizeof(text), "write of %08X", at);
    throw GuestError(text);
  }
}

// The guest is little-endian, as are the hosts this builds for.
uint32_t Machine::r32(uint32_t at) {
  uint32_t value;
  read(at, &value, 4);
  return value;
}
uint16_t Machine::r16(uint32_t at) {
  uint16_t value;
  read(at, &value, 2);
  return value;
}
uint8_t Machine::r8(uint32_t at) {
  uint8_t value;
  read(at, &value, 1);
  return value;
}
void Machine::w32(uint32_t at, uint32_t value) {
  write(at, &value, 4);
}
void Machine::w16(uint32_t at, uint16_t value) {
  write(at, &value, 2);
}
void Machine::w8(uint32_t at, uint8_t value) {
  write(at, &value, 1);
}

std::string Machine::bytes(uint32_t at, size_t size) {
  if (size > HEAP_SIZE)
    throw GuestError("oversized read");
  std::string out(size, 0);
  read(at, &out[0], size);
  return out;
}

std::string Machine::cstr(uint32_t at) {
  std::string out;
  for (; at; ++at) {
    const char c = static_cast<char>(r8(at));
    if (!c)
      break;
    if (out.size() >= (1u << 20))
      throw GuestError("unterminated string");
    out.push_back(c);
  }
  return out;
}

uint32_t Machine::alloc(uint32_t size) {
  if (size > HEAP_SIZE)
    throw GuestError("emulated heap exhausted");
  const uint32_t rounded = round_up(size ? size : 1, 16);
  uint32_t at;
  auto& reuse = freed_[rounded];
  if (!reuse.empty()) {
    at = reuse.back();
    reuse.pop_back();
    const std::string zero(rounded, 0);
    write(at, zero.data(), zero.size());
  } else {
    if (rounded > HEAP + HEAP_SIZE - next_)
      throw GuestError("emulated heap exhausted");
    at = next_;
    next_ += rounded;
  }
  used_[at] = size;
  return at;
}

uint32_t Machine::block_size(uint32_t at) const {
  auto it = used_.find(at);
  return it == used_.end() ? 0 : it->second;
}

void Machine::free(uint32_t at) {
  auto it = used_.find(at);
  if (it == used_.end())
    return;  // null, or not ours
  freed_[round_up(it->second ? it->second : 1, 16)].push_back(at);
  used_.erase(it);
}

uint32_t Machine::realloc(uint32_t at, uint32_t size) {
  const uint32_t to = alloc(size);
  const uint32_t old = block_size(at);
  const std::string kept = bytes(at, old < size ? old : size);
  write(to, kept.data(), kept.size());
  free(at);
  return to;
}

uint32_t Machine::dup(const std::string& text) {
  const uint32_t at = alloc(text.size() + 1);
  write(at, text.data(), text.size());
  return at;
}

uint32_t Machine::reg(int uc_register) const {
  uint32_t value = 0;
  uc_reg_read(uc_, uc_register, &value);
  return value;
}

void Machine::set(int uc_register, uint32_t value) {
  check(uc_reg_write(uc_, uc_register, &value), "cannot set a register");
}

void Machine::stop(const std::string& why) {
  if (error_.empty())
    error_ = why;
  uc_emu_stop(uc_);
}

uint32_t Machine::trap(Trap trap) {
  const uint32_t at = TRAPS + 16 * (traps_.size() + 1);
  if (at >= REAL_RETURN)
    throw GuestError("too many imports");
  traps_.push_back(std::move(trap));
  return at;
}

void Machine::trap_range(uint32_t begin,
                         uint32_t end,
                         std::function<const Trap*(uint32_t)> find) {
  Range* range = new Range{begin, end, std::move(find)};
  ranges_.push_back(range);
  uc_hook hook;
  check(uc_hook_add(uc_, &hook, UC_HOOK_CODE, reinterpret_cast<void*>(&on_code),
                    this, begin, end),
        "cannot hook");
}

void Machine::watch(uint32_t begin,
                    uint32_t end,
                    std::function<void(uint32_t, uint32_t, bool)> seen) {
  seen_ = std::move(seen);
  uc_hook hook;
  check(uc_hook_add(uc_, &hook, UC_HOOK_MEM_READ | UC_HOOK_MEM_WRITE,
                    reinterpret_cast<void*>(&on_access), this, begin, end),
        "cannot hook");
}

void Machine::on_access(uc_engine*,
                        uc_mem_type type,
                        uint64_t address,
                        int size,
                        int64_t,
                        void* self) {
  static_cast<Machine*>(self)->seen_(static_cast<uint32_t>(address), size,
                                     type == UC_MEM_WRITE);
}

bool Machine::on_invalid(uc_engine*,
                         uc_mem_type type,
                         uint64_t address,
                         int,
                         int64_t,
                         void* self) {
  Machine& machine = *static_cast<Machine*>(self);
  const char* kind = type == UC_MEM_WRITE_UNMAPPED   ? "write"
                     : type == UC_MEM_FETCH_UNMAPPED ? "call"
                                                     : "read";
  char text[48];
  snprintf(text, sizeof(text), "%s of %08X from %08X", kind,
           static_cast<uint32_t>(address), machine.reg(UC_X86_REG_EIP));
  machine.stop(text);
  return false;
}

void Machine::on_code(uc_engine*, uint64_t address, uint32_t, void* self) {
  Machine& machine = *static_cast<Machine*>(self);
  const uint32_t at = static_cast<uint32_t>(address);
  // Nothing may unwind through Unicorn.
  try {
    for (const Range* range : machine.ranges_) {
      if (at < range->begin || at > range->end)
        continue;
      if (const Trap* trap = range->find(at)) {
        machine.enter(*trap);
      } else {
        char text[48];
        snprintf(text, sizeof(text), "call of %08X", at);
        machine.stop(text);
      }
      return;
    }
  } catch (const std::exception& e) {
    machine.stop(e.what());
  }
}

void Machine::enter(const Trap& trap) {
  Frame frame{*this};
  const uint32_t esp = reg(UC_X86_REG_ESP);
  if (trap.real) {
    const double value = trap.real(frame);
    write(REAL_VALUE, &value, sizeof(value));
    set(UC_X86_REG_EIP, REAL_RETURN);
    return;
  }
  const uint32_t result = trap.call(frame);
  set(UC_X86_REG_EIP, r32(esp));
  set(UC_X86_REG_ESP, esp + 4 + trap.pop);
  set(UC_X86_REG_EAX, result);
}

uint32_t Machine::call(uint32_t address, const std::vector<uint32_t>& args) {
  const uint32_t esp = STACK + STACK_SIZE - 0x1000 - 4 * (args.size() + 1);
  w32(esp, TRAPS);
  for (size_t i = 0; i < args.size(); ++i)
    w32(esp + 4 + 4 * i, args[i]);
  set(UC_X86_REG_ESP, esp);
  set(UC_X86_REG_EBP, 0);
  error_.clear();
  const uc_err result = uc_emu_start(uc_, address, TRAPS, CALL_TIMEOUT_US, 0);
  if (!error_.empty())
    throw GuestError(error_);
  const uint32_t at = reg(UC_X86_REG_EIP);
  char text[96];
  if (result != UC_ERR_OK) {
    snprintf(text, sizeof(text), "%s at %08X", uc_strerror(result), at);
    throw GuestError(text);
  }
  if (at != TRAPS)
    throw GuestError("did not return in time");
  return reg(UC_X86_REG_EAX);
}

Module Machine::load(
    const std::string& path,
    std::function<uint32_t(const std::string&, const std::string&)> resolve) {
  FILE* file = fopen(path.c_str(), "rb");
  if (!file)
    throw GuestError("cannot open the file");
  std::string data;
  char buffer[65536];
  size_t n;
  while (data.size() <= MAX_IMAGE &&
         (n = fread(buffer, 1, sizeof(buffer), file)) > 0)
    data.append(buffer, n);
  fclose(file);

  // The file is untrusted: every field is bounds-checked before use.
  auto at = [&](size_t offset, size_t size) -> const char* {
    if (offset > data.size() || size > data.size() - offset)
      throw GuestError("truncated DLL");
    return data.data() + offset;
  };
  auto u16 = [&](size_t offset) {
    uint16_t v;
    memcpy(&v, at(offset, 2), 2);
    return v;
  };
  auto u32 = [&](size_t offset) {
    uint32_t v;
    memcpy(&v, at(offset, 4), 4);
    return v;
  };

  const uint32_t pe = u32(0x3C);
  if (memcmp(at(0, 2), "MZ", 2) || memcmp(at(pe, 4), "PE\0\0", 4) ||
      u16(pe + 4) != 0x14C || u16(pe + 24) != 0x10B)
    throw GuestError("not a 32-bit x86 DLL");
  const uint32_t optional = pe + 24, sections = u16(pe + 6),
                 table = optional + u16(pe + 20);
  const uint32_t preferred = u32(optional + 28), size = u32(optional + 56),
                 headers = u32(optional + 60);
  if (!size || size > MAX_IMAGE || headers > size)
    throw GuestError("bad image size");

  auto taken = [&](uint32_t base) {
    for (const auto& image : images_)
      if (base < image.second && base + size > image.first)
        return true;
    return false;
  };
  uint32_t base = preferred;
  if (base < 0x40000000 || base > 0x6F000000 || (base & 0xFFF) || taken(base))
    for (base = 0x50000000; taken(base);)
      base += 0x100000;
  Module module;
  module.base = base;
  module.entry = base + u32(optional + 16);
  map(base, size);
  images_.push_back({base, base + round_up(size, 0x1000)});

  auto inside = [&](uint32_t rva, uint32_t length) {
    if (rva > size || length > size - rva)
      throw GuestError("address outside the image");
    return base + rva;
  };
  write(base, at(0, headers), headers);
  for (uint32_t i = 0; i < sections; ++i) {
    const uint32_t header = table + 40 * i;
    const uint32_t virtual_size = u32(header + 8), rva = u32(header + 12),
                   offset = u32(header + 20);
    uint32_t length = u32(header + 16);
    if (virtual_size && virtual_size < length)
      length = virtual_size;
    if (length)
      write(inside(rva, length), at(offset, length), length);
  }

  auto directory = [&](int index) {
    return std::make_pair(u32(optional + 96 + 8 * index),
                          u32(optional + 100 + 8 * index));
  };

  const auto relocations = directory(5);
  if (base != preferred) {
    if (!relocations.first)
      throw GuestError("cannot be moved and its address is taken");
    for (uint32_t block = 0; block + 8 <= relocations.second;) {
      const uint32_t here = inside(relocations.first + block, 8);
      const uint32_t page = r32(here), length = r32(here + 4);
      if (length < 8 || length > relocations.second - block)
        break;
      for (uint32_t i = 8; i + 2 <= length; i += 2) {
        const uint16_t entry = r16(here + i);
        if (entry >> 12 != 3)  // HIGHLOW
          continue;
        const uint32_t target = inside(page + (entry & 0xFFF), 4);
        w32(target, r32(target) + base - preferred);
      }
      block += length;
    }
  }

  const auto imports = directory(1);
  if (imports.first) {
    for (uint32_t d = inside(imports.first, 20); r32(d + 12); d += 20) {
      std::string dll = cstr(inside(r32(d + 12), 1));
      for (char& c : dll)
        c = c >= 'A' && c <= 'Z' ? c + 32 : c;
      const uint32_t names = r32(d) ? r32(d) : r32(d + 16), slots = r32(d + 16);
      for (uint32_t i = 0;; ++i) {
        const uint32_t hint = r32(inside(names + 4 * i, 4));
        if (!hint)
          break;
        const std::string name = hint & 0x80000000
                                     ? "#" + std::to_string(hint & 0xFFFF)
                                     : cstr(inside(hint + 2, 1));
        w32(inside(slots + 4 * i, 4), resolve(dll, name));
      }
    }
  }

  const auto exports = directory(0);
  if (exports.first) {
    const uint32_t d = inside(exports.first, 40);
    const uint32_t count = r32(d + 24), functions = r32(d + 28),
                   names = r32(d + 32), ordinals = r32(d + 36);
    if (count > 4096)
      throw GuestError("too many exports");
    for (uint32_t i = 0; i < count; ++i) {
      const uint16_t ordinal = r16(inside(ordinals + 2 * i, 2));
      module.exports[cstr(inside(r32(inside(names + 4 * i, 4)), 1))] =
          base + r32(inside(functions + 4 * ordinal, 4));
    }
  }
  return module;
}
