/* /v99/engine.bin: loaded by v99_boot at APP_AT (v99_boot.cxx). PSRAM above the image is the heap, then the stack. */
ENTRY(v99_entry)
__psram_end = 0x38400000;
__stack_top = __psram_end;
__heap_end = __stack_top - 96K;
SECTIONS {
  . = 0x38040000;
  .text : { KEEP(*(.text.entry)) *(.text*) }
  .rodata : { *(.rodata*) }
  .init_array : {
    . = ALIGN(4);
    PROVIDE_HIDDEN(__init_array_start = .);
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) SORT_BY_INIT_PRIORITY(.ctors.*)))
    KEEP(*(.init_array .ctors))
    PROVIDE_HIDDEN(__init_array_end = .);
  }
  .fini_array : { PROVIDE_HIDDEN(__fini_array_start = .); KEEP(*(.fini_array .fini_array.* .dtors .dtors.*)) PROVIDE_HIDDEN(__fini_array_end = .); }
  .gcc_except_table : { *(.gcc_except_table*) }
  .eh_frame : {
    . = ALIGN(4);
    __eh_frame_start = .;
    KEEP(*(.eh_frame))
    LONG(0)
  }
  .data : { . = ALIGN(4); *(.data* .sdata*) . = ALIGN(4); }
  /* not stored in the file: v99_engine_start.S zeroes it */
  .bss : { . = ALIGN(8); __bss_start = .; *(.sbss* .scommon .bss* COMMON) . = ALIGN(8); __bss_end = .; }
  __end__ = .;
  PROVIDE(end = .);
  ASSERT(__end__ + 512K < __heap_end, "no room left for the heap in the 4 MB of PSRAM")
}
