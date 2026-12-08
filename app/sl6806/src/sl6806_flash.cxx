// See sl6806_flash.h. Runs from SRAM (app/sl6806/Makefile, RAM_APP_OBJS): no
// code may be fetched from the flash while it is erased or programmed.

#include "sl6806_flash.h"

extern "C" void sl6806_flash_release(void);
extern "C" void sl6806_flash_fast(void);

namespace {

// The mask ROM's flash driver (maskrom 0x8850 runs command-table entry n
// against the handle at 0x0080093C). The table, at 0x8A4C, is 12-byte entries
// with the opcode in the first byte.
constexpr uintptr_t kRomTable = 0x8A4C;
constexpr uint32_t kCmdProgram = 2, kErase4K = 3, kErase64K = 5, kRead = 7;
using EraseFn = int (*)(uint32_t index, uint32_t addr, uint32_t wait);
using ProgramFn = int (*)(const void* buf,
                          uint32_t addr,
                          uint32_t len,
                          uint32_t wait);
using ReadFn = int (*)(void* buf, uint32_t addr, uint32_t len, uint32_t index);
const EraseFn rom_erase = reinterpret_cast<EraseFn>(0x89BCu | 1u);
const ProgramFn rom_program = reinterpret_cast<ProgramFn>(0x8988u | 1u);
const ReadFn rom_read = reinterpret_cast<ReadFn>(0x893Cu | 1u);

alignas(4) uint8_t g_page[256];

// The flash in the boot ROM's mode, with nothing to fetch from it, around
// each ROM call; the fast quad reads (sl6806_xip_open.c) after.
struct FlashOp {
  uint32_t primask;
  FlashOp() {
    __asm__ volatile("mrs %0, primask\ncpsid i" : "=r"(primask)::"memory");
    sl6806_flash_release();
  }
  ~FlashOp() {
    sl6806_flash_fast();
    __asm__ volatile("msr primask, %0" ::"r"(primask) : "memory");
  }
};

}  // namespace

bool sl6806_flash_driver_known() {
  const uint8_t* t = reinterpret_cast<const uint8_t*>(kRomTable);
  return t[kCmdProgram * 12] == 0x02 && t[kErase4K * 12] == 0x20 &&
         t[kErase64K * 12] == 0xD8 && t[kRead * 12] == 0x03;
}

bool sl6806_flash_in_range(uint32_t addr, uint32_t len) {
  return addr >= kFlashBase && len <= kFlashLimit - addr;
}

void sl6806_flash_erase(uint32_t addr, bool block) {
  FlashOp op;
  rom_erase(block ? kErase64K : kErase4K, addr, 1);
}

void sl6806_flash_program(uint32_t addr, const uint8_t* data, uint32_t len) {
  while (len) {
    uint32_t n = 256 - (addr & 255u);
    if (n > len)
      n = len;
    for (uint32_t i = 0; i < n; ++i)
      g_page[i] = data[i];
    {
      FlashOp op;
      rom_program(g_page, addr, n, 1);
    }
    addr += n;
    data += n;
    len -= n;
  }
}

void sl6806_flash_read(void* buf, uint32_t addr, uint32_t len) {
  FlashOp op;
  rom_read(buf, addr, len, kRead);
}
