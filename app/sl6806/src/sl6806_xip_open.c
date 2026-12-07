// The payload's first instructions (sl6806.ld puts them at 0x00820000, ahead of the framework's _start): USB
// bootloader mode leaves the SPI flash controller's XIP window at 128 KiB, and everything else the firmware runs is in
// flash past it. The window's size is 128 KiB << (code >> 4) in the controller's +0x24, which the boot loader sets on a
// normal boot; 0x50 maps the whole 4 MiB. Nothing from flash may run before this store.
//
// The flash clock is CRU +0xA0: source in [5:4], divider - 1 in [11:8]. Bootloader mode runs it from source 0
// divided by 2; source 1 divided by 2 is 3.7 times as fast, and dividing source 1 by 1 reads wrong data.
//
// Then the hot code's flash image goes to SRAM (sl6806.ld, HOT_RAM), which needs the window open.

#define SL6806_XIP_SIZE_REG 0x30000024u
#define SL6806_XIP_SIZE_4MIB 0x50u
#define SL6806_FLASH_CLK_REG 0x400800A0u
#define SL6806_FLASH_CLK_MASK 0xF30u
#define SL6806_FLASH_CLK_SRC1_DIV2 0x110u

__attribute__((naked, used, section(".text._xip_open"))) void sl6806_xip_open(void) {
  __asm__ volatile(
      "ldr r0, =%c0\n"
      "movs r1, %1\n"
      "str r1, [r0]\n"
      "ldr r0, =%c2\n"
      "ldr r1, [r0]\n"
      "bic r1, r1, %3\n"
      "orr r1, r1, %4\n"
      "str r1, [r0]\n"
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
      "dsb\n"
      "isb\n"
      "b _start\n"
      ".ltorg\n"
      :
      : "i"(SL6806_XIP_SIZE_REG), "i"(SL6806_XIP_SIZE_4MIB), "i"(SL6806_FLASH_CLK_REG), "i"(SL6806_FLASH_CLK_MASK),
        "i"(SL6806_FLASH_CLK_SRC1_DIV2));
}
