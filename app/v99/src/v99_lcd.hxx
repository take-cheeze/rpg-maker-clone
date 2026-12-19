// V99 (Taixin TXW81x, C-SKY CK803) board layer, on the stock firmware left
// running under our code.
#pragma once

#include <cstdint>

// Copy a rectangle of RGB565 rows into the firmware's framebuffer.
void v99_lcd_copy(int32_t x,
                  int32_t y,
                  int32_t w,
                  int32_t h,
                  const uint16_t* px);
// Send the framebuffer to the panel and wait for it.
void v99_lcd_present();
uint32_t v99_millis();
void v99_delay(uint32_t ms);
