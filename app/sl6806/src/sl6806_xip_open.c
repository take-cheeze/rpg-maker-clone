// The payload's first instructions (sl6806.ld puts them at 0x00820000, ahead of the framework's _start). Everything
// here runs from SRAM: until it is done, nothing past the first 128 KiB of flash is readable.
//
// XIP window: bootloader mode leaves it at 128 KiB. Its size is 128 KiB << (code >> 4) in the flash controller's
// +0x24, which the boot loader sets on a normal boot; 0x50 maps the whole 4 MiB.
//
// Flash clock: CRU +0xA0, source in [5:4], divider - 1 in [11:8]. Bootloader mode runs source 0 divided by 2; source
// 1 divided by 2 is 3.7 times as fast, and dividing source 1 by 1 reads wrong data.
//
// QUAD_READ: with the chip's QE bit (status register 2, bit 1) set, the vendor's quad I/O read (0xEB, controller
// +0x20 = 0x02A6BDEB, IO2/IO3 pads on function 2) is 1.9 times as fast again. QE is non-volatile and set once, outside
// this firmware (app/sl6806/README.md); a chip without it stays on single-line reads.
//
// Last, the hot code's flash image is copied to SRAM (sl6806.ld, HOT_RAM), and .lowbss, which _start does not know,
// is zeroed (SRAM_MAP).

#include <stdint.h>

#define REG(a) (*(volatile uint32_t*)(a))
#define XIP_SIZE 0x30000024u
#define XIP_SIZE_4MIB 0x50u
#define XIP_READ_CFG 0x30000020u
#define XIP_READ_QUAD_EB 0x02A6BDEBu
#define FLASH_CLK 0x400800A0u
#define FLASH_CLK_MASK 0xF30u
#define FLASH_CLK_SRC1_DIV2 0x110u
#define FLASH_PADS 0x40081000u
#define FLASH_PADS_QUAD 0x222222u

// The boot ROM's flash driver: its handle, and "run command-table entry `index`" (the vendor's first stage, 0x805740,
// calls it the same way: result at +0x40, length at +0x34, buffer pointer at +0x3C).
#define ROM_FLASH_HANDLE ((volatile uint32_t*)0x0080093Cu)
#define ROM_FLASH_CMD ((int (*)(volatile uint32_t*, uint32_t))(0x8850u | 1u))
#define ROM_CMD_READ_SR2 19u  // 0x35

// The controller as the boot ROM left it, for sl6806_flash_release. In .data: _start zeroes .bss after this runs.
static uint32_t g_rom_clk = 1, g_rom_read_cfg = 1, g_rom_pads = 1;

__attribute__((used, noinline, section(".text._xip_open.fast"))) void sl6806_flash_fast(void) {
  g_rom_clk = REG(FLASH_CLK);
  g_rom_read_cfg = REG(XIP_READ_CFG);
  g_rom_pads = REG(FLASH_PADS);
  REG(XIP_SIZE) = XIP_SIZE_4MIB;
  REG(FLASH_CLK) = (REG(FLASH_CLK) & ~FLASH_CLK_MASK) | FLASH_CLK_SRC1_DIV2;
  volatile uint32_t* h = ROM_FLASH_HANDLE;
  h[0x40 / 4] = 0;
  h[0x34 / 4] = 1;
  h[0x3C / 4] = (uint32_t)&h[0x40 / 4];
  ROM_FLASH_CMD(h, ROM_CMD_READ_SR2);
  if (h[0x40 / 4] & 0x02u) {
    REG(FLASH_PADS) = (REG(FLASH_PADS) & 0xFF000000u) | FLASH_PADS_QUAD;
    REG(XIP_READ_CFG) = XIP_READ_QUAD_EB;
  }
}

// HOT_SWAP (SL6806_DEV): back to the boot ROM's read mode and clock, so its own flash commands run as they do on a
// fresh boot; the window stays open, so the code that called this keeps running, slower.
__attribute__((used, noinline, section(".text._xip_open.fast"))) void sl6806_flash_release(void) {
  REG(XIP_READ_CFG) = g_rom_read_cfg;
  REG(FLASH_PADS) = g_rom_pads;
  REG(FLASH_CLK) = g_rom_clk;
  __asm__ volatile("dsb\nisb" ::: "memory");
}

__attribute__((naked, used, section(".text._xip_open"))) void sl6806_xip_open(void) {
  __asm__ volatile(
      "push {r4, lr}\n"
      "bl sl6806_flash_fast\n"
      "pop {r4, lr}\n"
      "ldr r0, =__ramtext_load\n"
      "ldr r1, =__ramtext_start\n"
      "ldr r2, =__ramtext_end\n"
      "1:\n"
      "cmp r1, r2\n"
      "bhs 2f\n"
      "ldr r3, [r0], #4\n"
      "str r3, [r1], #4\n"
      "b 1b\n"
      "2:\n"
      "ldr r1, =__lowbss_start__\n"
      "ldr r2, =__lowbss_end__\n"
      "movs r3, #0\n"
      "3:\n"
      "cmp r1, r2\n"
      "bhs 4f\n"
      "str r3, [r1], #4\n"
      "b 3b\n"
      "4:\n"
      "dsb\n"
      "isb\n"
      "b _start\n"
      ".ltorg\n");
}
