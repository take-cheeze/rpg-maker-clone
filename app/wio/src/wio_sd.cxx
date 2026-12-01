// Game files from the microSD card: FatFs over Seeed_Arduino_FS's SPI card
// driver, on the card slot's own SERCOM (SDCARD_SPI), not the LCD's. The
// FatFs build (app/wio/wio_sd.py) shares one sector window between every open
// file, so the RAM cost is that window plus a few dozen bytes a file; reads
// stream through it, and whole sectors go straight to the caller's buffer.
// The game's saves are written there too (SAVE_FILE, wio_sd_create).

#include "wio_sd.h"

#include <cstdio>

#if !WIO_SD

WioSdState wio_sd_begin() {
  return WIO_SD_OFF;
}
WioSdState wio_sd_state() {
  return WIO_SD_OFF;
}

#else

#include <Arduino.h>
#include <SPI.h>

#include <cerrno>
#include <cstring>

#include "fatfs/ff.h"

// Seeed_sdcard_hal.cpp: registers the card as a FatFs drive, the drive number
// or 0xFF. Declared here so the Arduino File classes' header stays out.
uint8_t sdcard_init(uint8_t cs, SPIClass* spi, int hz);

// The card's SPI clock. SPI-mode cards take 25 MHz; the SAMD51's SERCOM gives
// at most 24. A card that cannot keep up shows as SD read errors in the log:
// build with a lower WIO_SD_HZ for it.
#ifndef WIO_SD_HZ
#define WIO_SD_HZ 20000000
#endif

namespace {

constexpr int kMaxFiles = 8;
FATFS g_fs;
FIL g_files[kMaxFiles];
// FAST_SEEK: each read handle's cluster link map, so a seek finds its cluster
// without walking the FAT from the file's start (RPG_RT.lmt's reader seeks
// thousands of times). A file in more than (kClmt - 2) / 2 fragments seeks
// the slow way.
constexpr int kClmt = 16;
DWORD g_clmt[kMaxFiles][kClmt];
bool g_used[kMaxFiles];
// SAVE_FILE: the file being written (a handle, or -1), the name it goes to,
// and whether a write to it failed.
int g_writer = -1;
char g_writer_rel[48];
bool g_writer_failed = false;
bool g_begun = false;
WioSdState g_state = WIO_SD_NO_CARD;
uint8_t g_drive = 0;

const char* fr_name(FRESULT r) {
  static const char* const kNames[] = {"FR_OK",
                                       "FR_DISK_ERR",
                                       "FR_INT_ERR",
                                       "FR_NOT_READY",
                                       "FR_NO_FILE",
                                       "FR_NO_PATH",
                                       "FR_INVALID_NAME",
                                       "FR_DENIED",
                                       "FR_EXIST",
                                       "FR_INVALID_OBJECT",
                                       "FR_WRITE_PROTECTED",
                                       "FR_INVALID_DRIVE",
                                       "FR_NOT_ENABLED",
                                       "FR_NO_FILESYSTEM",
                                       "FR_MKFS_ABORTED",
                                       "FR_TIMEOUT",
                                       "FR_LOCKED",
                                       "FR_NOT_ENOUGH_CORE",
                                       "FR_TOO_MANY_OPEN_FILES",
                                       "FR_INVALID_PARAMETER"};
  const unsigned i = static_cast<unsigned>(r);
  return i < sizeof(kNames) / sizeof(kNames[0]) ? kNames[i] : "FR_?";
}

// A lookup that found nothing; anything else is the card failing.
bool not_found(FRESULT r) {
  return r == FR_NO_FILE || r == FR_NO_PATH || r == FR_INVALID_NAME;
}

// "<drive>:" WIO_SD_GAME_DIR "/" +rel+ as UTF-16, the API's encoding. False
// when it does not fit in +cap+ units or +rel+ is not UTF-8.
bool card_path(const char* rel, WCHAR* out, size_t cap) {
  size_t n = 0;
  auto put = [&](uint32_t u) {
    if (n + 1 >= cap)
      return false;
    out[n++] = static_cast<WCHAR>(u);
    return true;
  };
  if (!put('0' + g_drive) || !put(':'))
    return false;
  for (const char* p = WIO_SD_GAME_DIR "/"; *p; ++p)
    if (!put(static_cast<unsigned char>(*p)))
      return false;
  const unsigned char* s = reinterpret_cast<const unsigned char*>(rel);
  while (*s == '/')
    ++s;
  while (*s) {
    uint32_t c = *s++;
    int more = c < 0x80             ? 0
               : (c & 0xE0) == 0xC0 ? 1
               : (c & 0xF0) == 0xE0 ? 2
               : (c & 0xF8) == 0xF0 ? 3
                                    : -1;
    if (more < 0)
      return false;
    if (more)
      c &= 0x3F >> more;
    for (; more > 0; --more) {
      if ((*s & 0xC0) != 0x80)
        return false;
      c = (c << 6) | (*s++ & 0x3F);
    }
    if (c >= 0x10000) {  // the long name stores a surrogate pair
      c -= 0x10000;
      if (!put(0xD800 | (c >> 10)) || !put(0xDC00 | (c & 0x3FF)))
        return false;
    } else if (!put(c)) {
      return false;
    }
  }
  out[n] = 0;
  return true;
}

// SAVE_FILE: the names a save passes through, "0:/rpg2k/<rel><suffix>".
bool save_path(const char* rel, const char* suffix, WCHAR* out, size_t cap) {
  char name[sizeof(g_writer_rel) + 8];
  const int n = std::snprintf(name, sizeof(name), "%s%s", rel, suffix);
  return n > 0 && static_cast<size_t>(n) < sizeof(name) &&
         card_path(name, out, cap);
}

bool exists(const WCHAR* path) {
  return f_stat(path, nullptr) == FR_OK;
}

// SAVE_FILE: a power cut between the two renames of commit() leaves no <rel>
// but a <rel>.bak, and then <rel>.tmp is whole (it was closed before the first
// rename): put the newest whole one back.
void recover(const char* rel) {
  WCHAR target[64], tmp[64], bak[64];
  if (!save_path(rel, "", target, 64) || !save_path(rel, ".tmp", tmp, 64) ||
      !save_path(rel, ".bak", bak, 64) || !exists(bak))
    return;
  const bool use_tmp = exists(tmp);
  const FRESULT r = f_rename(use_tmp ? tmp : bak, target);
  std::fprintf(stderr, "[Wio] SD: %s was cut short; %s %s: %s\n", rel,
               use_tmp ? "finishing it from" : "restoring the old one from",
               use_tmp ? ".tmp" : ".bak", fr_name(r));
}

// SAVE_FILE: moves the closed <rel>.tmp over <rel>, the old <rel> going to
// <rel>.bak for the moment between the renames.
FRESULT commit(const char* rel) {
  WCHAR target[64], tmp[64], bak[64];
  if (!save_path(rel, "", target, 64) || !save_path(rel, ".tmp", tmp, 64) ||
      !save_path(rel, ".bak", bak, 64))
    return FR_INVALID_NAME;
  FRESULT r = f_rename(target, bak);
  if (r != FR_OK && r != FR_NO_FILE)
    return r;
  const bool had_old = r == FR_OK;
  r = f_rename(tmp, target);
  if (r != FR_OK) {
    if (had_old && f_rename(bak, target) != FR_OK)
      std::fprintf(stderr, "[Wio] SD: %s is left as %s.bak\n", rel, rel);
    return r;
  }
  if (had_old && (r = f_unlink(bak)) != FR_OK)
    std::fprintf(stderr, "[Wio] SD: %s.bak stays: %s\n", rel, fr_name(r));
  return FR_OK;
}

int free_handle(const char* rel) {
  int h = 0;
  while (h < kMaxFiles && g_used[h])
    ++h;
  if (h == kMaxFiles)
    std::fprintf(stderr, "[Wio] SD: %d files open, cannot open %s\n", kMaxFiles,
                 rel);
  return h;
}

FIL* file_of(int h) {
  return h >= 0 && h < kMaxFiles && g_used[h] ? &g_files[h] : nullptr;
}

WioSdState mount() {
  g_drive = sdcard_init(SDCARD_SS_PIN, &SDCARD_SPI, WIO_SD_HZ);
  if (g_drive == 0xFF) {
    std::fprintf(stderr, "[Wio] SD: the card driver did not start\n");
    return WIO_SD_NO_CARD;
  }
  SDCARD_SPI.begin();
  const WCHAR drive[] = {static_cast<WCHAR>('0' + g_drive), ':', 0};
  FRESULT r = f_mount(&g_fs, drive, 1);
  if (r == FR_NO_FILESYSTEM) {
    std::fprintf(stderr,
                 "[Wio] SD: no FAT volume on the card (FR_NO_FILESYSTEM; "
                 "exFAT is not read)\n");
    return WIO_SD_NO_FILESYSTEM;
  }
  if (r != FR_OK) {
    std::fprintf(stderr, "[Wio] SD: no card (mount: %s)\n", fr_name(r));
    return WIO_SD_NO_CARD;
  }
  WCHAR path[32];
  card_path("RPG_RT.ldb", path, sizeof(path) / sizeof(path[0]));
  FIL probe;
  r = f_open(&probe, path, FA_READ);
  if (r != FR_OK) {
    std::fprintf(stderr, "[Wio] SD: no %s/RPG_RT.ldb on the card (%s)\n",
                 WIO_SD_GAME_DIR, fr_name(r));
    return WIO_SD_NO_GAME;
  }
  f_close(&probe);
  std::fprintf(stderr, "[Wio] SD: game files from the card's %s\n",
               WIO_SD_GAME_DIR);
  return WIO_SD_GAME;
}

}  // namespace

WioSdState wio_sd_begin() {
  if (!g_begun) {
    g_begun = true;
    g_state = mount();
  }
  return g_state;
}

WioSdState wio_sd_state() {
  return g_begun ? g_state : WIO_SD_NO_CARD;
}

int wio_sd_open(const char* rel) {
  if (wio_sd_state() != WIO_SD_GAME)
    return -ENOENT;
  WCHAR path[256];
  if (!card_path(rel, path, sizeof(path) / sizeof(path[0])))
    return -ENOENT;
  const int h = free_handle(rel);
  if (h == kMaxFiles)
    return -EMFILE;
  FRESULT r = f_open(&g_files[h], path, FA_READ);
  if (r == FR_NO_FILE && g_writer < 0) {
    recover(rel);
    r = f_open(&g_files[h], path, FA_READ);
  }
  if (r != FR_OK) {
    if (not_found(r))
      return -ENOENT;
    std::fprintf(stderr, "[Wio] SD: open %s: %s\n", rel, fr_name(r));
    return -EIO;
  }
  g_files[h].cltbl = g_clmt[h];
  g_clmt[h][0] = kClmt;
  r = f_lseek(&g_files[h], CREATE_LINKMAP);
  if (r != FR_OK) {
    g_files[h].cltbl = nullptr;
    // Too many fragments for the map is only slower; anything else is not.
    if (r != FR_NOT_ENOUGH_CORE) {
      std::fprintf(stderr, "[Wio] SD: link map of %s: %s\n", rel, fr_name(r));
      f_close(&g_files[h]);
      return -EIO;
    }
  }
  g_used[h] = true;
  return h;
}

int wio_sd_create(const char* rel) {
  if (wio_sd_state() != WIO_SD_GAME)
    return -EROFS;
  if (g_writer >= 0) {
    std::fprintf(stderr, "[Wio] SD: %s is still being written, not %s\n",
                 g_writer_rel, rel);
    return -EBUSY;
  }
  WCHAR target[64], tmp[64], bak[64];
  if (std::strlen(rel) >= sizeof(g_writer_rel) ||
      !save_path(rel, "", target, 64) || !save_path(rel, ".tmp", tmp, 64) ||
      !save_path(rel, ".bak", bak, 64)) {
    std::fprintf(stderr, "[Wio] SD: cannot write %s: the name is too long\n",
                 rel);
    return -ENAMETOOLONG;
  }
  // With <rel> whole, an old .bak is a finished save's: drop it, so a .bak
  // only ever means a commit() in progress.
  if (exists(target))
    f_unlink(bak);
  const int h = free_handle(rel);
  if (h == kMaxFiles)
    return -EMFILE;
  const FRESULT r = f_open(&g_files[h], tmp, FA_WRITE | FA_CREATE_ALWAYS);
  if (r != FR_OK) {
    std::fprintf(stderr, "[Wio] SD: create %s.tmp: %s\n", rel, fr_name(r));
    return r == FR_WRITE_PROTECTED ? -EROFS : -EIO;
  }
  g_used[h] = true;
  g_writer = h;
  g_writer_failed = false;
  std::strcpy(g_writer_rel, rel);
  return h;
}

int wio_sd_write(int h, const void* buf, unsigned len) {
  FIL* f = file_of(h);
  if (!f || h != g_writer)
    return -EBADF;
  UINT n = 0;
  const FRESULT r = f_write(f, buf, len, &n);
  if (r != FR_OK || n != len) {
    std::fprintf(stderr, "[Wio] SD: write %s.tmp: %s%s\n", g_writer_rel,
                 fr_name(r), r == FR_OK ? " (the card is full)" : "");
    g_writer_failed = true;
    return -EIO;
  }
  return static_cast<int>(n);
}

int wio_sd_close(int h) {
  FIL* f = file_of(h);
  if (!f)
    return -EBADF;
  FRESULT r = f_close(f);
  g_used[h] = false;
  if (h != g_writer)
    return 0;
  g_writer = -1;
  if (r == FR_OK && !g_writer_failed)
    r = commit(g_writer_rel);
  if (r != FR_OK || g_writer_failed) {
    std::fprintf(stderr, "[Wio] SD: %s was not saved (%s); the old one stays\n",
                 g_writer_rel, g_writer_failed ? "a write failed" : fr_name(r));
    return -EIO;
  }
  std::fprintf(stderr, "[Wio] SD: saved %s\n", g_writer_rel);
  return 0;
}

int wio_sd_read(int h, void* buf, unsigned len) {
  FIL* f = file_of(h);
  if (!f)
    return -EBADF;
  UINT n = 0;
  const FRESULT r = f_read(f, buf, len, &n);
  if (r != FR_OK) {
    std::fprintf(stderr, "[Wio] SD: read: %s\n", fr_name(r));
    return -EIO;
  }
  return static_cast<int>(n);
}

int32_t wio_sd_seek(int h, uint32_t pos) {
  FIL* f = file_of(h);
  if (!f)
    return -EBADF;
  const FRESULT r = f_lseek(f, pos);
  if (r != FR_OK) {
    std::fprintf(stderr, "[Wio] SD: seek: %s\n", fr_name(r));
    return -EIO;
  }
  return static_cast<int32_t>(f_tell(f));
}

uint32_t wio_sd_tell(int h) {
  FIL* f = file_of(h);
  return f ? f_tell(f) : 0;
}

uint32_t wio_sd_size(int h) {
  FIL* f = file_of(h);
  return f ? f_size(f) : 0;
}

#endif  // WIO_SD

const char* wio_sd_state_text(WioSdState state) {
  switch (state) {
    case WIO_SD_OFF:
      return "SD: off (WIO_SD=0)";
    case WIO_SD_NO_CARD:
      return "SD: no card";
    case WIO_SD_NO_FILESYSTEM:
      return "SD: no FAT volume";
    case WIO_SD_NO_GAME:
      return "SD: no " WIO_SD_GAME_DIR "/RPG_RT.ldb";
    case WIO_SD_GAME:
      return "SD: game in " WIO_SD_GAME_DIR;
  }
  return "SD: ?";
}
