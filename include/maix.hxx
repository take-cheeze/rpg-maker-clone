// Sipeed Maix Amigo (Kendryte K210) hardware backend for the RGSS runtime.
//
// This is the platform half of the Maix port: it stands up the own
// compositor's display (rgss_gfx_own.hxx) over the board's 320x480 TFT (SPI,
// driven through Maixduino's Sipeed_ST7789) with a millis()/delay() clock, and
// scans input (capacitive touch + user key) into a bitmask.
//
// It deliberately knows nothing about mruby so the display/input pieces can
// be compiled for a firmware without the interpreter ever being linked --
// and, unlike the Wio port, all of it lives on the PlatformIO side
// (app/wio/src/maix_*.cxx, one translation unit per piece): nothing here
// needs Arduino headers at mruby rake time, so there is no Arduino-include
// escape hatch to maintain. The mruby side -- translating the input bitmask
// into RGSS::Input press/release events -- is rgss_maix_poll below (same
// file, mruby.h only), mirroring the sdl_input.cxx (platform) /
// input_bridge.cxx (mruby) split used by the SDL backend.
//
// The whole translation units are compiled as ordinary PlatformIO sources;
// the MAIX_WITH_SD syscalls are the only part behind a macro (see
// maix_sd_syscalls.cxx).

#pragma once

#include <cstdint>

#include "rgss_gfx_own.hxx"

// Bit positions in the maix_input_scan() bitmask. They match the RGSS::Input
// key ids (mruby-rgss/mrblib/lib.rb): bit (1ull << id) is set while that key
// is held. Driven by the touch panel through the virtual gamepad overlay
// (maix_gamepad_create, maix_gamepad_layout.h) -- UP/DOWN/LEFT/RIGHT plus
// Confirm (C) and Cancel (B), the only keys any mruby-rpg2k scene actually
// reads. MAIX_INPUT_A exists for parity with RGSS::Input's own id space but
// nothing binds a touch region to it.
enum MaixKey {
  MAIX_INPUT_UP = 0,
  MAIX_INPUT_DOWN = 1,
  MAIX_INPUT_LEFT = 2,
  MAIX_INPUT_RIGHT = 3,
  MAIX_INPUT_A = 4,
  MAIX_INPUT_B = 5,
  MAIX_INPUT_C = 6,
  MAIX_INPUT_KEY_COUNT = 7,
};

// Create the display bound to the board's LCD (RGB565, a full-frame buffer
// from the newlib heap -- affordable on this board's 8 MB SRAM, unlike the Wio
// Terminal's strips -- redrawn whole on any change). Returns the display, or
// nullptr on failure (in particular when the framebuffer malloc fails).
RgssOwnDisplay* maix_display_create(int32_t hor_res, int32_t ver_res);

// Fills the frame with one RGB565 colour and pushes it to the panel through
// the same flush a drawn frame takes (the boot smoke's red frame).
void maix_display_fill(uint16_t rgb565);

// The framebuffer maix_display_create allocated (RGB565, hor_res*ver_res
// words), exposed so diagnostics can read back what was actually rendered --
// telling a render problem from a flush problem while this HAL is being
// brought up. Null when creation failed.
extern uint16_t* g_maix_framebuffer;

// Blits a small RGB565 buffer straight to panel coordinates, outside the game
// canvas -- see maix_display.cxx's own comment. Used by maix_gamepad.cxx to
// draw in the panel's margins.
void maix_panel_blit(int32_t x,
                     int32_t y,
                     int32_t w,
                     int32_t h,
                     const uint16_t* pixels);

// Start the touch controller. Call once from setup() before scanning.
void maix_input_init(void);

// Read the current input state as a bitmask of (1ull << MaixKey). A set bit
// means the key is currently held.
uint32_t maix_input_scan(void);

// One register of a device on the input bus (I2C1), after maix_input_init and
// from core 0 only. False when the device does not answer.
bool maix_i2c_write_reg(uint8_t addr, uint8_t reg, uint8_t value);
bool maix_i2c_read_reg(uint8_t addr, uint8_t reg, uint8_t* value);

#ifdef MAIX_WITH_SD
// Installs RGSS::Audio for the speaker (maix_audio.cxx): the game's WAV sound
// effects and, with a sound bank in flash, its MIDI music. After
// maix_input_init; `game_dir` holds the game's Sound folder.
void maix_audio_install(const char* game_dir);
#endif

// Draws the virtual D-pad + Confirm/Cancel buttons in the panel's margins
// (maix_gamepad.cxx), outside RPG2k's own 320x240 canvas entirely -- see
// maix_gamepad_layout.h for exactly where. Call once from setup(), after
// maix_display_create() (needs the panel already initialized). Drawn with
// maix_panel_blit, outside the game's canvas, so nothing the game itself ever
// draws can land on top of it -- no per-frame re-raising needed.
void maix_gamepad_create(void);

// Initialise the SD card (Maixduino SD over SPI1, TF slot). Returns true on
// success. Call once from setup() before any game file is opened; without
// it (or without a card) the maix_sd_syscalls.cxx layer answers ENOENT.
// Only defined when MAIX_WITH_SD is set (see that file).
#ifdef MAIX_WITH_SD
bool maix_sd_init(void);
#endif
