/* A program v99_boot loads from the card: one blob at APP_AT, .bss stored as zeros. */
ENTRY(v99_entry)
SECTIONS {
  . = 0x38040000;
  .blob : { *(.text.entry) *(.text*) *(.rodata*) *(.data*) *(.bss*) *(COMMON) . = ALIGN(4); }
  ASSERT(. < 0x38400000, "past the 4 MB of PSRAM")
}
