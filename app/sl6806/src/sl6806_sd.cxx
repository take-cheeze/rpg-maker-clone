// Game files from the TF card (wio_sd.h): the framework's driver for the slot's
// host, the card identified by the mask ROM (sl6806_sd_begin_rom), and its FAT
// reader, which finds long (Japanese) names. Read-only: a save is refused
// (EROFS), so a card game cannot save yet.

#include "wio_sd.h"

#include <Arduino.h>

#include <cerrno>
#include <cstring>

extern "C" {
#include "hal_gpio.h"
#include "sl6806_fat.h"
#include "sl6806_padctl.h"
#include "sl6806_sd.h"
}
#include "sl6806_stats.h"
#include "variant.h"
#include "wio_game.h"

namespace {

constexpr int kMaxFiles = 8;
// A file's place in its chain: the cluster holding byte `pos`, and its index
// in the chain, so a read after the last one walks no FAT entries.
struct File {
  uint32_t first, size, pos;
  uint32_t cl, cl_index;
  bool used;
};
File g_files[kMaxFiles];

sl6806_fat_t g_fs;
uint32_t g_game_dir;
WioSdState g_state = WIO_SD_NO_CARD;
bool g_begun = false;

// SECTOR_CACHE: the FAT's sectors and the partial ones a small read needs, so
// a chain walk or a byte-at-a-time reader does not go back to the card. Whole
// sectors read into the caller's buffer bypass it.
constexpr int kCache = 8;
struct Sector {
  uint32_t lba, used;
  alignas(4) uint8_t data[SL6806_FAT_SECTOR];
};
Sector g_cache[kCache];
uint32_t g_tick;

SdStats g_stats;

int read_block(uint32_t lba, void* buf) {
  const uint32_t t = millis();
  const int err = sl6806_sd_read_block(lba, buf);
  g_stats.ms += millis() - t;
  ++g_stats.blocks;
  return err;
}

const uint8_t* cached(uint32_t lba) {
  Sector* victim = &g_cache[0];
  for (Sector& s : g_cache) {
    if (s.used && s.lba == lba) {
      s.used = ++g_tick;
      ++g_stats.hits;
      return s.data;
    }
    if (s.used < victim->used)
      victim = &s;
  }
  const int err = read_block(lba, victim->data);
  if (err != SL6806_SD_OK) {
    victim->used = 0;
    wio_logf("[SL6806] SD: block %lu: %s\n", static_cast<unsigned long>(lba),
             sl6806_sd_strerror(err));
    return nullptr;
  }
  victim->lba = lba;
  victim->used = ++g_tick;
  return victim->data;
}

int block_read(uint32_t lba, void* buf, void*) {
  const uint8_t* p = cached(lba);
  if (!p)
    return -1;
  std::memcpy(buf, p, SL6806_FAT_SECTOR);
  return 0;
}

uint32_t cluster_bytes() {
  return static_cast<uint32_t>(g_fs.sectors_per_cluster) * SL6806_FAT_SECTOR;
}

// +rel+'s entry below the game folder, one component at a time. 0, -ENOENT, or
// -EIO.
int lookup(const char* rel, sl6806_fat_entry_t* out) {
  uint32_t dir = g_game_dir;
  char part[128];
  for (;;) {
    while (*rel == '/')
      ++rel;
    const char* slash = std::strchr(rel, '/');
    const size_t n =
        slash ? static_cast<size_t>(slash - rel) : std::strlen(rel);
    if (n == 0 || n >= sizeof(part))
      return -ENOENT;
    std::memcpy(part, rel, n);
    part[n] = '\0';
    const int r = sl6806_fat_find(&g_fs, dir, part, out);
    if (r == SL6806_FAT_ERR_END)
      return -ENOENT;
    if (r != SL6806_FAT_OK)
      return -EIO;
    if (!slash)
      return 0;
    if (!(out->attr & SL6806_FAT_ATTR_DIR))
      return -ENOENT;
    dir = out->cluster;
    rel = slash;
  }
}

WioSdState mount() {
  sl6806_gpio_vendor_register(sl6806_padctl_vendor());
  // The ROM's identification polls without a timeout: no card, no call.
  if (sl6806_pad_read(SL6806_TF_DETECT_PAD) != 0) {
    wio_logf("[SL6806] SD: the slot is empty\n");
    return WIO_SD_NO_CARD;
  }
  sl6806_sd_select_host(SL6806_TF_SD_HOST);
  sl6806_sd_card_t card;
  int err = sl6806_sd_begin_rom(&card);
  if (err != SL6806_SD_OK) {
    wio_logf("[SL6806] SD: the card did not answer: %s\n",
             sl6806_sd_strerror(err));
    return WIO_SD_NO_CARD;
  }
  wio_logf("[SL6806] SD: %s card, %lu MiB\n",
           card.type == SL6806_SD_TYPE_SDHC ? "SDHC" : "SDSC",
           static_cast<unsigned long>(card.block_count / 2048u));
  err = sl6806_fat_mount(&g_fs, block_read, nullptr);
  if (err != SL6806_FAT_OK) {
    wio_logf("[SL6806] SD: no FAT16/FAT32 volume (%d)\n", err);
    return WIO_SD_NO_FILESYSTEM;
  }
  sl6806_fat_entry_t e;
  err = sl6806_fat_find(&g_fs, sl6806_fat_root(&g_fs), WIO_SD_GAME_DIR + 1, &e);
  if (err != SL6806_FAT_OK || !(e.attr & SL6806_FAT_ATTR_DIR)) {
    wio_logf("[SL6806] SD: no %s folder on volume %s\n", WIO_SD_GAME_DIR,
             g_fs.label);
    return WIO_SD_NO_GAME;
  }
  g_game_dir = e.cluster;
  if (lookup("RPG_RT.ldb", &e) != 0) {
    wio_logf("[SL6806] SD: no %s/RPG_RT.ldb\n", WIO_SD_GAME_DIR);
    return WIO_SD_NO_GAME;
  }
  wio_logf("[SL6806] SD: FAT%u volume %s, %lu-byte clusters, game in %s\n",
           g_fs.type, g_fs.label, static_cast<unsigned long>(cluster_bytes()),
           WIO_SD_GAME_DIR);
  return WIO_SD_GAME;
}

File* file_of(int h) {
  return h >= 0 && h < kMaxFiles && g_files[h].used ? &g_files[h] : nullptr;
}

// Moves f->cl to the cluster holding f->pos. False when the chain ends first.
bool seek_cluster(File* f) {
  const uint32_t want = f->pos / cluster_bytes();
  if (want < f->cl_index) {
    f->cl = f->first;
    f->cl_index = 0;
  }
  while (f->cl_index < want) {
    const int32_t next = sl6806_fat_next_cluster(&g_fs, f->cl);
    if (next <= 0)
      return false;
    f->cl = static_cast<uint32_t>(next);
    ++f->cl_index;
  }
  return true;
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

const char* wio_sd_state_text(WioSdState state) {
  switch (state) {
    case WIO_SD_OFF:
      return "no card driver";
    case WIO_SD_NO_CARD:
      return "no TF card";
    case WIO_SD_NO_FILESYSTEM:
      return "TF card not FAT16/FAT32";
    case WIO_SD_NO_GAME:
      return "no /rpg2k/RPG_RT.ldb on the TF card";
    case WIO_SD_GAME:
      return "TF card";
  }
  return "?";
}

SdStats sl6806_sd_take_stats() {
  const SdStats s = g_stats;
  g_stats = SdStats{};
  return s;
}

int wio_sd_open(const char* rel) {
  if (wio_sd_state() != WIO_SD_GAME)
    return -ENOENT;
  int h = 0;
  while (h < kMaxFiles && g_files[h].used)
    ++h;
  if (h == kMaxFiles)
    return -EMFILE;
  sl6806_fat_entry_t e;
  const int r = lookup(rel, &e);
  if (r < 0) {
    if (r == -EIO)
      wio_logf("[SL6806] SD: %s: the card failed\n", rel);
    return r;
  }
  if (e.attr & SL6806_FAT_ATTR_DIR)
    return -ENOENT;
  g_files[h] = {e.cluster, e.size, 0, e.cluster, 0, true};
  ++g_stats.opens;
  return h;
}

int wio_sd_create(const char* rel) {
  wio_logf("[SL6806] SD: %s not saved: the card is read-only here\n", rel);
  return -EROFS;
}

int wio_sd_write(int, const void*, unsigned) {
  return -EBADF;
}

int wio_sd_close(int h) {
  File* f = file_of(h);
  if (!f)
    return -EBADF;
  f->used = false;
  return 0;
}

int wio_sd_read(int h, void* buf, unsigned len) {
  File* f = file_of(h);
  if (!f)
    return -EBADF;
  if (f->pos >= f->size)
    return 0;
  if (len > f->size - f->pos)
    len = f->size - f->pos;
  uint8_t* dst = static_cast<uint8_t*>(buf);
  unsigned done = 0;
  while (done < len) {
    if (!seek_cluster(f)) {
      wio_logf("[SL6806] SD: a file's chain ends before its size\n");
      return -EIO;
    }
    const uint32_t in_cluster = f->pos % cluster_bytes();
    const uint32_t lba = g_fs.data_lba +
                         (f->cl - 2u) * g_fs.sectors_per_cluster +
                         in_cluster / SL6806_FAT_SECTOR;
    const uint32_t off = in_cluster % SL6806_FAT_SECTOR;
    uint32_t chunk = SL6806_FAT_SECTOR - off;
    if (chunk > len - done)
      chunk = len - done;
    if (chunk == SL6806_FAT_SECTOR &&
        (reinterpret_cast<uintptr_t>(dst + done) & 3u) == 0) {
      const int err = read_block(lba, dst + done);
      if (err != SL6806_SD_OK) {
        wio_logf("[SL6806] SD: block %lu: %s\n",
                 static_cast<unsigned long>(lba), sl6806_sd_strerror(err));
        return -EIO;
      }
    } else {
      const uint8_t* s = cached(lba);
      if (!s)
        return -EIO;
      std::memcpy(dst + done, s + off, chunk);
    }
    done += chunk;
    f->pos += chunk;
  }
  return static_cast<int>(done);
}

int32_t wio_sd_seek(int h, uint32_t pos) {
  File* f = file_of(h);
  if (!f)
    return -EBADF;
  f->pos = pos < f->size ? pos : f->size;
  return static_cast<int32_t>(f->pos);
}

uint32_t wio_sd_tell(int h) {
  const File* f = file_of(h);
  return f ? f->pos : 0;
}

uint32_t wio_sd_size(int h) {
  const File* f = file_of(h);
  return f ? f->size : 0;
}
