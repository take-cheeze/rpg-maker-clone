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
// As cardputer_lcd_write, for one strip, returning while it is sent: the buffer
// is the panel's until the next call here or cardputer_lcd_wait().
void cardputer_lcd_queue(const uint16_t* swapped, size_t count);
void cardputer_lcd_wait();
// The panel's sleep mode; its picture is kept. The backlight is the caller's.
void cardputer_lcd_sleep(bool on);
