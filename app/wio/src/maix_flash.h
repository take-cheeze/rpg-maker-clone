// Reads of the board's SPI flash (SPI3), where the MIDI sound bank lives.
#pragma once

#include <stddef.h>
#include <stdint.h>

// Starts SPI3 and returns the chip's JEDEC ID (0 or 0xFFFFFF: no answer). Call
// once, after the CPU clock is set.
uint32_t maix_flash_init(void);
// `n` bytes at `address`. Safe from both cores at once; false when the
// controller does not finish.
bool maix_flash_read(uint32_t address, void* out, size_t n);
