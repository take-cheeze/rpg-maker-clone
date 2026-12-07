// The payload's first instructions (sl6806.ld puts them at 0x00820000, ahead of the framework's _start): USB
// bootloader mode leaves the SPI flash controller's XIP window at 128 KiB, and everything else the firmware runs is in
// flash past it. The window's size is 128 KiB << (code >> 4) in the controller's +0x24, which the boot loader sets on a
// normal boot; 0x50 maps the whole 4 MiB. Nothing from flash may run before this store.

#define SL6806_XIP_SIZE_REG 0x30000024u
#define SL6806_XIP_SIZE_4MIB 0x50u

__attribute__((naked, used, section(".text._xip_open"))) void sl6806_xip_open(void) {
  __asm__ volatile(
      "ldr r0, =%c0\n"
      "movs r1, %1\n"
      "str r1, [r0]\n"
      "dsb\n"
      "isb\n"
      "b _start\n"
      ".ltorg\n"
      :
      : "i"(SL6806_XIP_SIZE_REG), "i"(SL6806_XIP_SIZE_4MIB));
}
