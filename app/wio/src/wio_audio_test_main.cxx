// Wio buzzer audio bring-up test (no gem, no SD upload needed for the
// firmware itself): installs the wio_audio.cxx backend and plays a bundled
// scale melody plus the system-style SE beeps, reporting over Serial. The
// test MIDI bytes ride in flash (no SD card required); the full SD-file path
// is exercised separately once a card with game audio is present.
//
// Build and flash with the board connected:
//   pio run -e wio_audio_test -t upload
// then listen: a rising scale (BGM loop), two-tone beeps (SE), a one-shot
// fanfare (ME) followed by the resumed scale, and silence on stop.

#include <Arduino.h>
#include <SPI.h>
#include <Seeed_FS.h>

#include <cstdio>
#include <cstring>

#include "SD/Seeed_SD.h"
#include "rgss_audio.hxx"
#include "wio_audio.hxx"

namespace {

// The real rgss_audio_install_backend lives in the mruby gem (audio.cxx),
// which this bare-metal test does not link: stash the table pointer locally.
// wio_audio_install() calls it, so installing then driving the table below
// exercises the exact registration path the firmware uses.
const RgssAudioBackend* g_installed = nullptr;

extern "C" void rgss_audio_install_backend(const RgssAudioBackend* backend) {
  g_installed = backend;
}

// C-major scale, one octave up and down, 120 bpm quarter notes. Generated
// offline (scripts/wio/gen_test_melody.py writes these bytes); a single
// track, one tempo, no SysEx -- the same shape real game BGMs take.
const uint8_t kTestMelody[] = {
    0x4d, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x01,
    0x01, 0xe0, 0x4d, 0x54, 0x72, 0x6b, 0x00, 0x00, 0x00, 0x95, 0x00, 0xff,
    0x51, 0x03, 0x07, 0xa1, 0x20, 0x00, 0xc0, 0x00, 0x00, 0x90, 0x3c, 0x64,
    0x83, 0x60, 0x80, 0x3c, 0x40, 0x00, 0x90, 0x3e, 0x64, 0x83, 0x60, 0x80,
    0x3e, 0x40, 0x00, 0x90, 0x40, 0x64, 0x83, 0x60, 0x80, 0x40, 0x40, 0x00,
    0x90, 0x41, 0x64, 0x83, 0x60, 0x80, 0x41, 0x40, 0x00, 0x90, 0x43, 0x64,
    0x83, 0x60, 0x80, 0x43, 0x40, 0x00, 0x90, 0x45, 0x64, 0x83, 0x60, 0x80,
    0x45, 0x40, 0x00, 0x90, 0x47, 0x64, 0x83, 0x60, 0x80, 0x47, 0x40, 0x00,
    0x90, 0x48, 0x64, 0x83, 0x60, 0x80, 0x48, 0x40, 0x00, 0x90, 0x47, 0x64,
    0x83, 0x60, 0x80, 0x47, 0x40, 0x00, 0x90, 0x45, 0x64, 0x83, 0x60, 0x80,
    0x45, 0x40, 0x00, 0x90, 0x43, 0x64, 0x83, 0x60, 0x80, 0x43, 0x40, 0x00,
    0x90, 0x41, 0x64, 0x83, 0x60, 0x80, 0x41, 0x40, 0x00, 0x90, 0x40, 0x64,
    0x83, 0x60, 0x80, 0x40, 0x40, 0x00, 0x90, 0x3e, 0x64, 0x83, 0x60, 0x80,
    0x3e, 0x40, 0x00, 0x90, 0x3c, 0x64, 0x83, 0x60, 0x80, 0x3c, 0x40, 0x00,
    0xff, 0x2f, 0x00,
};
const unsigned kTestMelodyLen = 171;

const RgssAudioBackend* g_audio = nullptr;

void check(bool ok, const char* what) {
  Serial.print(ok ? "ok: " : "FAIL: ");
  Serial.println(what);
}

}  // namespace

void setup(void) {
  Serial.begin(115200);
  Serial.println("wio-audio-test: setup");

  wio_audio_install();
  g_audio = wio_audio_backend();
  check(g_audio != nullptr, "backend table installed");
  check(g_installed == g_audio, "install registered the table");
  check(g_audio->midi_available != nullptr && g_audio->midi_available() == 1,
        "midi_available reports audible MID");

  // BGM from embedded bytes via a temp SD file: the backend reads paths, so
  // the shortest honest path exercises the real fopen parse. Without a card
  // this fails gracefully (silence) and the Serial log says so.
#ifndef SDCARD_SS_PIN
#define SDCARD_SS_PIN 1
#endif
#ifndef SDCARD_SPI
#define SDCARD_SPI SPI
#endif
  bool sd_ok = SD.begin(SDCARD_SS_PIN, SDCARD_SPI);
  check(sd_ok, "SD mounted");
  bool wrote = false;
  if (sd_ok) {
    File f = SD.open("/mid/test.mid", FILE_WRITE);
    if (f) {
      wrote = f.write(kTestMelody, kTestMelodyLen) == kTestMelodyLen;
      f.close();
    }
  }
  check(wrote, "test melody staged to /mid/test.mid");

  if (wrote) {
    g_audio->bgm_play("/mid/test.mid", 100, 100, 0, 0);
    Serial.println("wio-audio-test: BGM playing (scale loop)");
  } else {
    Serial.println("wio-audio-test: no BGM (no SD); SE beeps still play");
  }
  g_audio->se_play("/se/cursor.wav", 100, 100, 50);
  Serial.println("wio-audio-test: SE beep fired");
}

void loop(void) {
  static uint32_t t0 = millis();
  static int phase = 0;
  uint32_t now = millis() - t0;
  if (g_audio && g_audio->update)
    g_audio->update();
  // after ~8 s of scale, fire the ME fanfare, then stop everything
  if (phase == 0 && now > 8000) {
    phase = 1;
    if (g_audio && g_audio->me_play)
      g_audio->me_play("/mid/test.mid", 100, 120, 0);
    Serial.println("wio-audio-test: ME fired (faster scale once)");
  } else if (phase == 1 && now > 20000) {
    phase = 2;
    if (g_audio) {
      if (g_audio->se_stop)
        g_audio->se_stop();
      if (g_audio->bgm_stop)
        g_audio->bgm_stop();
    }
    Serial.print("wio-audio-test: stopped; bgm_pos=");
    Serial.println(g_audio && g_audio->bgm_pos ? g_audio->bgm_pos() : -1);
  }
  delay(5);
}
