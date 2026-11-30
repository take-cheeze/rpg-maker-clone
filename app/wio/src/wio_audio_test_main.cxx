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

#include <fcntl.h>
#include <sys/stat.h>

#include <cerrno>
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
bool g_sd_ok = false;
bool g_staged = false;

// The backend's SMF reader uses stdio; the game firmware retargets newlib's
// file calls in wio_game_rom.cxx, which this test does not link. One
// read-only SD file at a time is all the reader needs.
constexpr int kFd = 3;
File g_file;
bool g_file_open = false;

void check(bool ok, const char* what) {
  Serial.print(ok ? "ok: " : "FAIL: ");
  Serial.println(what);
}

}  // namespace

extern "C" {

int _open(const char* path, int flags, ...) {
  if (g_file_open || (flags & O_ACCMODE) != O_RDONLY) {
    errno = g_file_open ? EMFILE : EROFS;
    return -1;
  }
  g_file = SD.open(path, FILE_READ);
  if (!g_file) {
    errno = ENOENT;
    return -1;
  }
  g_file_open = true;
  return kFd;
}

int _close(int fd) {
  if (fd != kFd || !g_file_open) {
    errno = EBADF;
    return -1;
  }
  g_file.close();
  g_file_open = false;
  return 0;
}

int _read(int fd, char* buf, int len) {
  if (fd != kFd || !g_file_open || len < 0) {
    errno = EBADF;
    return -1;
  }
  return g_file.read(buf, static_cast<size_t>(len));
}

int _lseek(int fd, int offset, int whence) {
  if (fd != kFd || !g_file_open) {
    errno = EBADF;
    return -1;
  }
  int32_t pos = offset;
  if (whence == SEEK_CUR)
    pos += static_cast<int32_t>(g_file.position());
  else if (whence == SEEK_END)
    pos += static_cast<int32_t>(g_file.size());
  // Seeed FS 2.1.5's File::seek returns f_lseek()'s FRESULT as a bool (true
  // on failure), so the position is the only reliable result
  if (pos < 0) {
    errno = EINVAL;
    return -1;
  }
  g_file.seek(static_cast<uint32_t>(pos));
  if (g_file.position() != static_cast<uint32_t>(pos)) {
    errno = EINVAL;
    return -1;
  }
  return pos;
}

int _fstat(int fd, struct stat* st) {
  std::memset(st, 0, sizeof(*st));
  st->st_mode = fd == kFd ? S_IFREG : S_IFCHR;
  return 0;
}

int _isatty(int fd) {
  return fd != kFd;
}

}  // extern "C"

namespace {

void sd_report() {
  Serial.print("wio-audio-test: SD ");
  Serial.print(g_sd_ok ? "mounted" : "NOT mounted");
  Serial.print(", melody ");
  Serial.print(g_staged ? "staged" : "NOT staged");
#ifdef SDCARD_DET_PIN
  Serial.print(", card-detect pin ");
  Serial.print(digitalRead(SDCARD_DET_PIN) ? "HIGH" : "LOW");
#endif
  if (g_sd_ok) {
    Serial.print(", card type ");
    Serial.print(static_cast<int>(SD.cardType()));
  }
  Serial.println();
  if (!g_staged)
    return;
  // the stdio path the backend's SMF reader takes, step by step
  errno = 0;
  FILE* f = std::fopen("/mid/test.mid", "rb");
  Serial.print("stdio: fopen ");
  Serial.print(f ? "ok" : "FAILED");
  Serial.print(" errno=");
  Serial.println(errno);
  if (!f)
    return;
  unsigned char b[4] = {};
  size_t n = std::fread(b, 1, 4, f);
  Serial.print("stdio: fread ");
  Serial.print(static_cast<int>(n));
  Serial.print(" bytes ");
  for (unsigned char c : b) {
    Serial.print(c, HEX);
    Serial.print(' ');
  }
  Serial.print("ftell=");
  Serial.print(std::ftell(f));
  Serial.print(" fseek(22)=");
  Serial.print(std::fseek(f, 22, SEEK_SET));
  Serial.print(" ftell=");
  Serial.print(std::ftell(f));
  Serial.print(" errno=");
  Serial.println(errno);
  std::fclose(f);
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
#ifdef SDCARD_DET_PIN
  pinMode(SDCARD_DET_PIN, INPUT_PULLUP);
#endif
  bool sd_ok = SD.begin(SDCARD_SS_PIN, SDCARD_SPI);
  check(sd_ok, "SD mounted");
  bool wrote = false;
  if (sd_ok) {
    SD.mkdir("/mid");
    File f = SD.open("/mid/test.mid", FILE_WRITE);
    if (f) {
      wrote = f.write(kTestMelody, kTestMelodyLen) == kTestMelodyLen;
      f.close();
    }
  }
  check(wrote, "test melody staged to /mid/test.mid");
  g_sd_ok = sd_ok;
  g_staged = wrote;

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
  static int cycle = 0;
  uint32_t now = millis() - t0;
  if (g_audio && g_audio->update)
    g_audio->update();
  // after ~8 s of scale, fire the ME fanfare, then stop everything; after
  // 4 s of silence the whole demo repeats so there is always sound to
  // listen for (each cycle is announced with its number)
  if (phase == 0 && now > 8000) {
    phase = 1;
    if (g_audio && g_audio->me_play)
      g_audio->me_play("/mid/test.mid", 100, 120, 0);
    Serial.println("wio-audio-test: ME fired (scale once, a third higher)");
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
  } else if (phase == 2 && now > 24000) {
    phase = 0;
    t0 = millis();
    ++cycle;
    Serial.print("wio-audio-test: cycle ");
    Serial.print(cycle);
    Serial.println(" (scale loop again)");
    sd_report();
    if (g_audio && g_audio->bgm_play)
      g_audio->bgm_play("/mid/test.mid", 100, 100, 0, 0);
    if (g_audio && g_audio->se_play)
      g_audio->se_play("/se/cursor.wav", 100, 100, 50);
  } else if (phase == 0 && now > 1000 && now < 1006) {
    Serial.print("wio-audio-test: bgm_pos=");
    Serial.println(g_audio && g_audio->bgm_pos ? g_audio->bgm_pos() : -1);
  }
  delay(5);
}
