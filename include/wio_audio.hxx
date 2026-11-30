// Wio Terminal passive-buzzer audio backend (mruby-rgss/src/wio_audio.cxx).
//
// Installs itself as RGSS::Audio's implementation; with no backend installed
// every Audio call is a silent no-op. Deliberately LVGL-free (unlike wio.hxx,
// which needs lvgl.h for the display types): the audio backend only needs
// Arduino tone()/noTone() plus the backend table, so firmwares that do not
// link LVGL can still beep.

#pragma once

// Install the buzzer backend. Safe to call once from setup().
extern "C" void wio_audio_install(void);

// Direct access to the installed backend table, for bare-metal tests that
// link wio_audio.cxx without the mruby gem (lets the test drive bgm_play /
// update without an interpreter).
struct RgssAudioBackend;
extern "C" const RgssAudioBackend* wio_audio_backend(void);
