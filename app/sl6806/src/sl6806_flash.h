// The SPI flash written by this firmware, through the mask ROM's own flash
// driver (sl6806_flash.cxx): the uploads (sl6806_update.cxx) and the image and
// file cache (sl6806_image_cache.cxx). Offsets are the chip's; the XIP window
// shows the chip at kFlashXip, and it has no cache, so a write reads back at
// once.
#pragma once

#include <cstdint>

constexpr uintptr_t kFlashXip = 0x00C00000;
// What this firmware owns (sl6806.ld's FLASH): the boot loader, the partition
// table and the TONE/PSMP tail stay out of reach.
constexpr uint32_t kFlashBase = 0x10000, kFlashLimit = 0x3F9000;

// Whether the ROM's command table holds the opcodes the calls below assume.
bool sl6806_flash_driver_known();
bool sl6806_flash_in_range(uint32_t addr, uint32_t len);
// A 4 KiB sector, or (aligned, at least that long) a 64 KiB block.
void sl6806_flash_erase(uint32_t addr, bool block);
// `len` bytes from anywhere (copied through SRAM a page at a time); pages
// split at 256-byte boundaries.
void sl6806_flash_program(uint32_t addr, const uint8_t* data, uint32_t len);
void sl6806_flash_read(void* buf, uint32_t addr, uint32_t len);
