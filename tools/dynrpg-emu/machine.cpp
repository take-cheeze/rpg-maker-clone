#include "machine.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

extern "C" {
#include "i386.h"
}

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
const std::chrono::seconds CALL_TIMEOUT(10);
const int SLICE = 10000;  // instructions or blocks between looks at the clock
const int BLOCKS = 1000000;  // the same for translated ones

// Guest addresses are sparse, so they are paged onto this much host memory.
#ifdef PLUGIN_HOST_PAGE
const uint32_t PHYSICAL_SIZE = 0x8000000;
#else
const uint32_t PHYSICAL_SIZE = 0x10000000;
#endif
const uint32_t PAGE = 0x1000, DIRECTORY = PAGE;  // physical address of the PD
const int PENTIUM = 6;
const uint32_t CR0_PE = 1, CR0_MP = 2, CR0_NE = 0x20, CR0_WP = 0x10000,
               CR0_PG = 0x80000000;
const int EX_UD = 6, EX_PF = 14;
const uint16_t FS_SELECTOR = 8, FLAT_SELECTOR = 16;

// Port I/O leads nowhere.
u8 no_read8(void*, int) {
  return 0xFF;
}
u16 no_read16(void*, int) {
  return 0xFFFF;
}
u32 no_read32(void*, int) {
  return 0xFFFFFFFF;
}
void no_write8(void*, int, u8) {}
void no_write16(void*, int, u16) {}
void no_write32(void*, int, u32) {}
int no_string(void*, int, uint8_t*, int, int) {
  return 0;
}

uint32_t round_up(uint32_t value, uint32_t to) {
  return (value + to - 1) & ~(to - 1);
}

}  // namespace

uint32_t Frame::arg(int index) const {
  return machine.r32(machine.reg(ESP) + 4 + 4 * index);
}

uint32_t Frame::reg(Register which) const {
  return machine.reg(which);
}

Machine::Machine() : used_pages_(DIRECTORY / PAGE + 1), next_(HEAP) {
  // The core reads up to a word past an address it has checked.
  physical_ = static_cast<uint8_t*>(calloc(1, PHYSICAL_SIZE + PAGE));
  if (!physical_)
    throw GuestError("out of memory");
  pages_.resize(1 << 20);
  written_.resize(PHYSICAL_SIZE / PAGE);
  checking_ = getenv("DYNRPG_AOT_CHECK") != nullptr;
  CPU_CB* callbacks = nullptr;
  cpu_ = cpui386_new(PENTIUM, reinterpret_cast<char*>(physical_), PHYSICAL_SIZE,
                     &callbacks);
  cpui386_enable_fpu(cpu_);
  callbacks->io_read8 = no_read8;
  callbacks->io_read16 = no_read16;
  callbacks->io_read32 = no_read32;
  callbacks->io_write8 = no_write8;
  callbacks->io_write16 = no_write16;
  callbacks->io_write32 = no_write32;
  callbacks->io_read_string = no_string;
  callbacks->io_write_string = no_string;

  map(HEAP, HEAP_SIZE);
  map(STACK, STACK_SIZE);
  map(TEB, 0x1000);
  map(TRAPS, TRAPS_SIZE);
  // 0xFF 0xFF is an invalid instruction, so running any of this range stops.
  const std::string invalid(TRAPS_SIZE, '\xFF');
  write(TRAPS, invalid.data(), invalid.size());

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

  CPUI386_State state = {};
  for (u32& selector : state.seg)
    selector = FLAT_SELECTOR;
  state.seg[1] = 0;  // cs, whose low bits are the privilege level
  state.flags = 2;
  state.gdt_base = TEB + 0x800;
  state.gdt_limit = sizeof(table) - 1;
  state.cr0 = CR0_PE | CR0_MP | CR0_NE | CR0_WP | CR0_PG;
  state.cr3 = DIRECTORY;
  cpui386_set_state(cpu_, &state);
  if (!cpui386_load_seg(cpu_, 4, FS_SELECTOR))
    throw GuestError("cannot set fs");
  w32(TEB, 0xFFFFFFFF);  // empty SEH chain
  w32(TEB + 0x18, TEB);

  trap_range(TRAPS + 16, REAL_RETURN - 1, [this](uint32_t at) {
    const uint32_t index = (at - TRAPS) / 16 - 1;
    return at % 16 == 0 && index < traps_.size() ? &traps_[index] : nullptr;
  });
}

Machine::~Machine() {
  if (getenv("DYNRPG_AOT_STATS"))
    fprintf(stderr, "dynrpg-emu: %llu instructions translated, %llu %s\n",
            static_cast<unsigned long long>(translated_),
            static_cast<unsigned long long>(interpreted_),
            compiled_.empty() ? "slices interpreted" : "interpreted");
  cpui386_delete(cpu_);
  ::free(physical_);
  for (Range* range : ranges_)
    delete range;
}

// The host keeps its own copy of the mapping: the guest can change the CPU's.
void Machine::map(uint32_t at, uint32_t size) {
  if (at % PAGE || size > PHYSICAL_SIZE)
    throw GuestError("cannot map");
  auto entry = [this](uint32_t physical) {
    return reinterpret_cast<uint32_t*>(physical_ + physical);
  };
  auto page = [this] {
    if (used_pages_ >= PHYSICAL_SIZE / PAGE)
      throw GuestError("emulated memory exhausted");
    return used_pages_++ * PAGE;
  };
  for (uint32_t done = 0; done < round_up(size, PAGE); done += PAGE) {
    const uint32_t address = at + done;
    uint32_t& physical = pages_[address / PAGE];
    if (physical)
      throw GuestError("cannot map: already in use");
    uint32_t& directory = entry(DIRECTORY)[address >> 22];
    if (!directory)
      directory = page() | 7;  // present, writable, user
    physical = page() / PAGE;
    if (!loads_.empty())
      loads_[address / PAGE] = stores_[address / PAGE] = offset(address / PAGE);
    entry(directory & ~0xFFFu)[address >> 12 & 0x3FF] = physical * PAGE | 7;
  }
}

uint8_t* Machine::at_physical(uint32_t address) const {
  const uint32_t page = pages_[address / PAGE];
  return page ? physical_ + page * PAGE + address % PAGE : nullptr;
}

void Machine::read(uint32_t at, void* out, size_t size) {
  uint8_t* to = static_cast<uint8_t*>(out);
  while (size) {
    const uint8_t* from = at_physical(at);
    if (!from) {
      char text[48];
      snprintf(text, sizeof(text), "read of %08X", at);
      throw GuestError(text);
    }
    const size_t n = std::min<size_t>(size, PAGE - at % PAGE);
    memcpy(to, from, n);
    to += n;
    at += n;
    size -= n;
  }
}

uint32_t& Machine::page_entry(uint32_t at) {
  const uint32_t* directory =
      reinterpret_cast<uint32_t*>(physical_ + DIRECTORY);
  return reinterpret_cast<uint32_t*>(
      physical_ + (directory[at >> 22] & ~0xFFFu))[at >> 12 & 0x3FF];
}

uintptr_t Machine::offset(uint32_t page) const {
  return reinterpret_cast<uintptr_t>(physical_) +
         (uintptr_t(pages_[page]) - page) * PAGE;
}

void Machine::protect(uint32_t begin, uint32_t end) {
  for (uint32_t page = begin / PAGE; page <= (end - 1) / PAGE; ++page) {
    page_entry(page * PAGE) &= ~2u;
    stores_[page] = AOT_NONE;
  }
}

void Machine::unprotect(uint32_t at) {
  const uint32_t page = at / PAGE;
  page_entry(at) |= 2;
  stores_[page] = loads_[page];
  for (auto i = compiled_.begin(); i != compiled_.end();)
    if (i->second.begin / PAGE <= page && (i->second.end - 1) / PAGE >= page)
      i = compiled_.erase(i);
    else
      ++i;
}

void Machine::use_translated(const AotModule& module,
                             uint32_t base,
                             uint32_t preferred) {
  if (loads_.empty()) {
    loads_.assign(pages_.size(), AOT_NONE);
    for (uint32_t page = 0; page < pages_.size(); ++page)
      if (pages_[page])
        loads_[page] = offset(page);
    stores_ = loads_;
  }
  // A function's blocks go together: it jumps between them by itself.
  std::map<uint32_t (*)(Aot*, uint32_t), std::pair<uint32_t, uint32_t>> code;
  for (uint32_t i = 0; i < module.count; ++i) {
    const AotBlock& block = module.blocks[i];
    const uint32_t begin = base + block.rva, end = begin + block.size;
    auto& range = code.insert({block.run, {begin, end}}).first->second;
    range = {std::min(range.first, begin), std::max(range.second, end)};
    protect(begin, end);
  }
  for (uint32_t i = 0; i < module.count; ++i) {
    const AotBlock& block = module.blocks[i];
    const auto& range = code[block.run];
    compiled_[base + block.rva] = {block.run, block.entry, base - preferred,
                                   range.first, range.second};
  }
}

bool Machine::take_written(uint32_t at) {
  const uint32_t page = pages_[at / PAGE];
  if (!page)
    return false;
  uint32_t& entry = page_entry(at);
  const bool written = written_[page] || (entry & 0x40);
  written_[page] = 0;
  entry &= ~0x40u;
  return written;
}

bool Machine::holds(uint32_t at, const void* data, size_t size) const {
  const uint8_t* expected = static_cast<const uint8_t*>(data);
  while (size) {
    const uint8_t* from = at_physical(at);
    const size_t n = std::min<size_t>(size, PAGE - at % PAGE);
    if (!from || memcmp(from, expected, n))
      return false;
    expected += n;
    at += n;
    size -= n;
  }
  return true;
}

void Machine::write(uint32_t at, const void* data, size_t size) {
  const uint8_t* from = static_cast<const uint8_t*>(data);
  while (size) {
    uint8_t* to = at_physical(at);
    if (!to) {
      char text[48];
      snprintf(text, sizeof(text), "write of %08X", at);
      throw GuestError(text);
    }
    const size_t n = std::min<size_t>(size, PAGE - at % PAGE);
    if (!loads_.empty() && stores_[at / PAGE] == AOT_NONE)
      unprotect(at);
    memcpy(to, from, n);
    written_[pages_[at / PAGE]] = 1;
    from += n;
    at += n;
    size -= n;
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

uint32_t Machine::reg(Register which) const {
  return which == EIP ? aot_fault_ip(cpu_) : aot_registers(cpu_)[which];
}

void Machine::set(Register which, uint32_t value) {
  if (which == EIP)
    aot_set_ip(cpu_, value);
  else
    cpui386_set_gpr(cpu_, which, value);
}

void Machine::stop(const std::string& why) {
  if (error_.empty())
    error_ = why;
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
  ranges_.push_back(new Range{begin, end, std::move(find)});
}

void Machine::enter(const Trap& trap) {
  Frame frame{*this};
  const uint32_t esp = reg(ESP);
  if (trap.real) {
    const double value = trap.real(frame);
    write(REAL_VALUE, &value, sizeof(value));
    set(EIP, REAL_RETURN);
    return;
  }
  const uint32_t result = trap.call(frame);
  set(EIP, r32(esp));
  set(ESP, esp + 4 + trap.pop);
  set(EAX, result);
}

std::string Machine::describe_fault() {
  CPUI386_State state;
  cpui386_get_state(cpu_, &state);
  const int number = cpui386_get_excno(cpu_);
  char text[64];
  if (number == EX_PF) {
    const char* kind = state.cr2 == state.ip          ? "call"
                       : cpui386_get_excerr(cpu_) & 2 ? "write"
                                                      : "read";
    snprintf(text, sizeof(text), "%s of %08X from %08X", kind, state.cr2,
             state.ip);
  } else if (number == EX_UD) {
    snprintf(text, sizeof(text), "invalid instruction at %08X", state.ip);
  } else {
    snprintf(text, sizeof(text), "CPU exception %d at %08X", number, state.ip);
  }
  return text;
}

bool Machine::step() {
  uint32_t at = aot_ip(cpu_);
  Aot aot = {};
  aot.r = aot_registers(cpu_);
  aot.physical = physical_;
  aot.loads = loads_.data();
  aot.stores = stores_.data();
  aot.written = written_.data();
  // Kept here from block to block; the core has them only between runs.
  aot.eflags = aot_flags(cpu_);
  aot.core_fpu = aot_core_fpu(cpu_);
  // A bound, so that a loop of blocks still looks at the clock.
  aot.budget = BLOCKS;
  while (aot.budget-- > 0) {
    const auto found = compiled_.find(at);
    if (found == compiled_.end())
      break;
    aot.delta = found->second.delta;
    if (checking_) {
      aot_set_flags(cpu_, aot.eflags);
      check(at, found->second, aot);
      at = aot_ip(cpu_);
      aot.eflags = aot_flags(cpu_);
    } else {
      at = found->second.run(&aot, found->second.entry);
    }
    translated_ += aot.count;
    if (!aot.count)
      break;  // it could not even start: the interpreter's turn
  }
  if (aot.fpu_loaded)
    aot_fpu_store(aot.core_fpu, &aot.fpu);
  aot_set_flags(cpu_, aot.eflags);
  aot_set_ip(cpu_, at);
  if (aot.budget < 0)
    return true;
  ++interpreted_;
  return cpui386_exec(cpu_, 1);
}

void Machine::check(uint32_t at, const Compiled& block, Aot& aot) {
  AotWrite log[256];
  uint32_t registers[8], expected[8], written[256];
  memcpy(registers, aot.r, sizeof(registers));
  const uint32_t flags = aot.eflags;
  aot.log = log;
  aot.logged = 0;
  const int32_t budget = aot.budget;
  aot.budget = 1;  // no further than this block
  uint8_t fpu[AOT_FPU_STATE];
  aot_fpu_save(aot.core_fpu, fpu);
  const uint32_t next = block.run(&aot, block.entry);
  aot.budget = budget;
  const bool x87 = aot.fpu_loaded;
  AotFpu expected_fpu, fpu_after;
  if (x87) {
    aot_fpu_store(aot.core_fpu, &aot.fpu);
    aot_fpu_load(aot.core_fpu, &expected_fpu);
    aot_fpu_restore(aot.core_fpu, fpu);
    aot.fpu_loaded = 0;
  }
  memcpy(expected, aot.r, sizeof(expected));
  for (uint32_t i = 0; i < aot.logged; ++i)
    written[i] = aot_load(log[i].at, log[i].size);
  // Undo, newest first, and let the interpreter do the same instructions.
  for (uint32_t i = aot.logged; i-- > 0;)
    memcpy(log[i].at, &log[i].old, log[i].size);
  memcpy(aot.r, registers, sizeof(registers));
  aot_set_flags(cpu_, flags);
  aot_set_ip(cpu_, at);
  bool ran = true;
  for (uint32_t i = 0; i + 1 < aot.count && ran; ++i)
    ran = cpui386_exec(cpu_, 1);
  // The core takes a compare and the branch after it as one step.
  if (ran && aot_ip(cpu_) != next)
    ran = cpui386_exec(cpu_, 1);
  const uint32_t compared = 0x8C5u | 0x10u;
  bool same = ran && aot_ip(cpu_) == next &&
              !memcmp(aot.r, expected, sizeof(expected)) &&
              !((aot_flags(cpu_) ^ aot.eflags) & compared & ~aot.undefined);
  for (uint32_t i = 0; i < aot.logged; ++i)
    same = same && aot_load(log[i].at, log[i].size) == written[i];
  if (x87) {
    aot_fpu_load(aot.core_fpu, &fpu_after);
    same = same && fpu_after.top == expected_fpu.top &&
           fpu_after.sw == expected_fpu.sw && fpu_after.cw == expected_fpu.cw;
    for (int i = 0; i < 8; ++i)
      same = same &&
             (!memcmp(&fpu_after.st[i], &expected_fpu.st[i], 8) ||
              (std::isnan(fpu_after.st[i]) && std::isnan(expected_fpu.st[i])));
  }
  if (!same) {
    fprintf(stderr,
            "dynrpg-emu: translation differs in the block at %08X (next "
            "%08X/%08X, flags %08X/%08X)\n",
            at, aot_ip(cpu_), next, aot_flags(cpu_), aot.eflags);
    for (int i = 0; i < 8; ++i)
      fprintf(stderr, "  r%d %08X/%08X\n", i, aot.r[i], expected[i]);
    abort();
  }
  aot.log = nullptr;
}

void Machine::run(uint32_t address) {
  set(EIP, address);
  const auto begin = std::chrono::steady_clock::now();
  const auto waited = waited_;
  // Time a trap spent waiting for the host's peer is not the guest's.
  auto late = [&] {
    return std::chrono::steady_clock::now() - begin - (waited_ - waited) >
           CALL_TIMEOUT;
  };
  while (error_.empty()) {
    const bool went_on = compiled_.empty()
                             ? (++interpreted_, cpui386_exec(cpu_, SLICE))
                             : step();
    if (went_on) {
      if (late())
        stop("did not return in time");
      continue;
    }
    // A write to a protected page: go on without what was translated from it.
    if (cpui386_get_excno(cpu_) == EX_PF &&
        (cpui386_get_excerr(cpu_) & 3) == 3 && !loads_.empty()) {
      CPUI386_State state;
      cpui386_get_state(cpu_, &state);
      unprotect(state.cr2);
      aot_set_ip(cpu_, aot_fault_ip(cpu_));
      continue;
    }
    // An exception: either a trap, the return, or the plugin's own fault.
    const uint32_t at = reg(EIP);
    const bool invalid = cpui386_get_excno(cpu_) == EX_UD;
    if (invalid && at == TRAPS)
      return;
    const Range* in = nullptr;
    for (const Range* range : ranges_)
      if (at >= range->begin && at <= range->end)
        in = range;
    if (!invalid || !in) {
      stop(describe_fault());
    } else if (const Trap* trap = in->find(at)) {
      enter(*trap);
      if (late())
        stop("did not return in time");
    } else {
      char text[48];
      snprintf(text, sizeof(text), "call of %08X", at);
      stop(text);
    }
  }
}

uint32_t Machine::call(uint32_t address, const std::vector<uint32_t>& args) {
  // A call from inside a trap runs below the frame that trapped and hands the
  // registers back, so that trap returns as if nothing ran.
  struct Saved {
    Machine& m;
    uint32_t registers[EIP + 1];
    explicit Saved(Machine& m) : m(m) {
      for (int i = 0; i <= EIP; ++i)
        registers[i] = m.reg(Register(i));
      ++m.depth_;
    }
    ~Saved() {
      if (--m.depth_)
        for (int i = 0; i <= EIP; ++i)
          m.set(Register(i), registers[i]);
    }
  } saved(*this);
  const uint32_t top = depth_ > 1 ? (saved.registers[ESP] & ~15u) - 0x100
                                  : STACK + STACK_SIZE - 0x1000;
  const uint32_t esp = top - 4 * (args.size() + 1);
  if (esp < STACK + 0x1000)
    throw GuestError("stack overflow");
  w32(esp, TRAPS);
  for (size_t i = 0; i < args.size(); ++i)
    w32(esp + 4 + 4 * i, args[i]);
  set(ESP, esp);
  set(EBP, 0);
  error_.clear();
  run(address);
  if (!error_.empty()) {
    const std::string error = error_;
    error_.clear();
    throw GuestError(error);
  }
  return reg(EAX);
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
  uint64_t hash = 0xcbf29ce484222325;
  for (unsigned char byte : data)
    hash = (hash ^ byte) * 0x100000001b3;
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

  // Last, as nothing writes to the code from here on but the guest.
  for (uint32_t i = 0; i < aot_module_count; ++i)
    if (aot_modules[i].hash == hash)
      use_translated(aot_modules[i], base, preferred);
  return module;
}
