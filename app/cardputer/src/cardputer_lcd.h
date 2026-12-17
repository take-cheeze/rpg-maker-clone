// A bare SPI driver for the two panels: window plus RGB565 pixels, nothing
// else.
#pragma once

#include <stddef.h>
#include <stdint.h>

// The shared SPI2 bus (card and TERM512's panel); idempotent.
bool cardputer_spi2_begin();
// Brings the screen up, landscape, black, backlight on.
bool cardputer_lcd_begin();
// Pixels are RGB565 already in the panel's byte order (big-endian).
void cardputer_lcd_window(int x, int y, int w, int h);
void cardputer_lcd_write(const uint16_t* swapped, size_t count);
