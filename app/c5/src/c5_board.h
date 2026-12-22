// The ESP32-C5-Touch-LCD-2.8's parts that are not the panel's SPI: the CH32V003
// IO expander (LCD reset, touch reset, backlight PWM) and the CST3530 touch
// controller, both on I2C0. The pins follow the Waveshare demo
// (examples/esp-idf/*/components/esp32_c5_touch_lcd_2_8/bsp_board.c and
// Board_IO.cpp in its Arduino library).
#pragma once

#include <stdint.h>

// Brings up the I2C bus, the expander (LCD and touch reset released, backlight
// off) and the touch controller. Idempotent. Returns false when the bus or the
// expander does not answer.
bool c5_board_begin();
// EXIO1: the panel's reset line (active low).
void c5_board_set_lcd_reset(bool high);
// The backlight's PWM, 0..100 percent.
void c5_board_set_backlight(uint8_t percent);
// The first finger, in the landscape game view (0..319, 0..239); false when
// none is down. The mapping from the panel's portrait coordinates is in
// c5_board.cxx.
bool c5_board_touch_read(int32_t* x, int32_t* y);
// GPIO28, the BOOT key: active low.
bool c5_board_boot_pressed();

// EXIO3: the speaker's amplifier.
void c5_board_set_amp(bool on);
// Sets up the ES8311 for 22050 Hz mono playback clocked from BCLK, which must
// be running. Returns false when the codec does not answer.
bool c5_board_codec_begin();

// Blends the see-through touch buttons (c5_keys.cxx) into a rectangle of the
// game view, in the panel's byte order.
void c5_keys_overlay(int32_t x, int32_t y, int32_t w, int32_t h, uint16_t* px);
