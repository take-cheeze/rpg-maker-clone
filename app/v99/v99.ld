/* One PSRAM blob past the stock game image (which ends at 0x3802f500); .bss is stored as zeros. */
ENTRY(v99_entry)
SECTIONS {
  . = 0x38030000;
  .blob : { *(.text.entry) *(.text*) *(.rodata*) *(.data*) *(.bss*) *(COMMON) . = ALIGN(4); }
  ASSERT(. < 0x38400000, "past the 4 MB of PSRAM")
}
