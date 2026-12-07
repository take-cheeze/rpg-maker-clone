/* The SL6806 game firmware: code and constants run in place from the SPI flash's XIP window (flash offset 0x10000,
 * over the vendor's FIRM partition), and the boot ROM loads only the small RAM payload: _start and .data, which have to
 * fit the 64 KiB window at 0x00820000 (3rd/sl6806/ld/sl6806_payload.ld). The game image goes into the flash right after
 * the code (__wio_game_rom_base). .bss and the heap take the rest of the SRAM below the top 64 KiB, which the
 * payload script leaves to the ROM. */

OUTPUT_FORMAT("elf32-littlearm")
OUTPUT_ARCH(arm)
ENTRY(sl6806_xip_open)

MEMORY
{
    FLASH (rx)  : ORIGIN = 0x00C10000, LENGTH = 0x003E9000  /* flash 0x10000..0x3F9000: TONE and PSMP stay */
    RAM   (rwx) : ORIGIN = 0x00820000, LENGTH = 0x000D0000  /* to 0x008F0000 */
}

SECTIONS
{
    .payload : ALIGN(4)
    {
        __image_start = .;
        KEEP(*(.text._xip_open))    /* must be first: the entry is 0x00820000|1 (src/sl6806_xip_open.c) */
        KEEP(*(.text._xip_open.*))
        KEEP(*(.text._start))
    } > RAM

    .data : ALIGN(4)
    {
        __data_start__ = .;
        *(.data .data.*)
        *(.gnu.linkonce.d.*)
        . = ALIGN(4);
        __data_end__ = .;
    } > RAM
    __image_load_end = .;

    /* HOT_RAM: the functions app/wio/qspi_xip_hot.txt names (the game's hot paths, ramtext.ld is generated from it)
     * run from SRAM: XIP has no cache, so every fetch from flash is a whole SPI read. Their image follows the rest in
     * flash, and src/sl6806_xip_open.c copies it here before _start. */
    .ramtext : ALIGN(4)
    {
        __ramtext_start = .;
        INCLUDE ramtext.ld
        . = ALIGN(4);
        __ramtext_end = .;
    } > RAM AT> FLASH
    __ramtext_load = LOADADDR(.ramtext);

    .bss (NOLOAD) : ALIGN(8)
    {
        __bss_start__ = .;
        *(.bss .bss.*)
        *(.gnu.linkonce.b.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end__ = .;
    } > RAM

    .heap (NOLOAD) : ALIGN(8)
    {
        __heap_start__ = .;
        . = ORIGIN(RAM) + LENGTH(RAM);
        __heap_end__ = .;
    } > RAM

    .text : ALIGN(4)
    {
        __xip_start = .;
        *(.text .text.*)
        *(.rodata .rodata.*)
        *(.gnu.linkonce.t.*)
        *(.gnu.linkonce.r.*)
        . = ALIGN(4);
        __preinit_array_start = .;
        KEEP(*(.preinit_array))
        __preinit_array_end = .;
        . = ALIGN(4);
        __init_array_start = .;
        KEEP(*(SORT(.init_array.*)))
        KEEP(*(.init_array))
        __init_array_end = .;
        . = ALIGN(4);
        __fini_array_start = .;
        KEEP(*(SORT(.fini_array.*)))
        KEEP(*(.fini_array))
        __fini_array_end = .;
    } > FLASH

    .ARM.extab : { *(.ARM.extab* .gnu.linkonce.armextab.*) } > FLASH
    .ARM.exidx : ALIGN(4)
    {
        __exidx_start = .;
        *(.ARM.exidx* .gnu.linkonce.armexidx.*)
        __exidx_end = .;
    } > FLASH

    .xip_end : ALIGN(4096)
    {
        __xip_end = .;
        __wio_game_rom_base = .;
    } > FLASH

    ASSERT(__image_load_end - __image_start <= 0x10000, "the RAM payload (_start and .data) overflows its 64 KiB window")
    ASSERT(__heap_end__ - __heap_start__ >= 0x40000, "less than 256 KiB left for the heap")

    /DISCARD/ : { *(.comment) *(.note.*) }
}
