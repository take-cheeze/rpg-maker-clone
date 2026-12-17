// Game files from the TF card (wio_sd.h): the framework's driver for the slot's
// host, the card identified by the mask ROM (sl6806_sd_begin_rom), and its FAT
// reader, which finds long (Japanese) names. A save (wio_sd_create) is held in
// RAM until its close, then written whole by sl6806_fat_replace.

#include "wio_sd.h"

#include <Arduino.h>

#include <cerrno>
#include <cstdlib>
#include <cstring>

extern "C" {
#include "hal_gpio.h"
#include "sl6806_fat.h"
#include "sl6806_padctl.h"
#include "sl6806_sd.h"
}
#include "sl6806_sd_put.h"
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

// DIR_INDEX: a directory's names are read off the card once, into a list of
// hashes, so a lookup (the engine tries several extensions for each picture or
// sound) reads nothing. Each entry is there under its long name and its 8.3
// one, ASCII letters folded as FAT compares them. The least recently used
// directory gives way when kDirs are held.
struct Named {
  uint32_t hash, cluster, size;
  uint8_t attr;
};
struct DirIndex {
  uint32_t dir = 0, n = 0, cap = 0, used = 0;
  Named* e = nullptr;
};
constexpr int kDirs = 16;
DirIndex g_dirs[kDirs];
uint32_t g_dir_tick;

uint32_t name_hash(const char* s, size_t n) {
  uint32_t h = 2166136261u;
  for (size_t i = 0; i < n; ++i) {
    uint8_t c = static_cast<uint8_t>(s[i]);
    if (c >= 'a' && c <= 'z')
      c = static_cast<uint8_t>(c - 32);
    h = (h ^ c) * 16777619u;
  }
  return h;
}

bool add_named(DirIndex* d, uint32_t hash, const sl6806_fat_entry_t* e) {
  if (d->n == d->cap) {
    const uint32_t cap = d->cap ? d->cap * 2 : 32;
    Named* grown = static_cast<Named*>(std::realloc(d->e, cap * sizeof(Named)));
    if (!grown)
      return false;
    d->e = grown;
    d->cap = cap;
  }
  d->e[d->n++] = {hash, e->cluster, e->size, e->attr};
  return true;
}

int index_entry(const char* name, const sl6806_fat_entry_t* e, void* ctx) {
  DirIndex* d = static_cast<DirIndex*>(ctx);
  const uint32_t h = name_hash(name, std::strlen(name));
  if (!add_named(d, h, e))
    return 1;
  const uint32_t s = name_hash(e->name, std::strlen(e->name));
  return s != h && !add_named(d, s, e);
}

// The index of directory +dir+, read now if it is not held; nullptr when the
// card failed or there was no memory.
DirIndex* index_of(uint32_t dir) {
  DirIndex* victim = &g_dirs[0];
  for (DirIndex& d : g_dirs) {
    if (d.used && d.dir == dir) {
      d.used = ++g_dir_tick;
      return &d;
    }
    if (d.used < victim->used)
      victim = &d;
  }
  std::free(victim->e);
  *victim = DirIndex{};
  victim->dir = dir;
  const uint32_t t = millis();
  const int r = sl6806_fat_list(&g_fs, dir, index_entry, victim);
  if (r != SL6806_FAT_OK) {
    wio_logf("[SL6806] SD: listing a folder failed (%d)\n", r);
    std::free(victim->e);
    *victim = DirIndex{};
    return nullptr;
  }
  victim->used = ++g_dir_tick;
  wio_logf("[SL6806] SD: folder at cluster %lu: %lu names in %lu ms\n",
           static_cast<unsigned long>(dir),
           static_cast<unsigned long>(victim->n),
           static_cast<unsigned long>(millis() - t));
  return victim;
}

// +rel+'s entry below the game folder, one component at a time. 0, -ENOENT, or
// -EIO.
int lookup(const char* rel, sl6806_fat_entry_t* out) {
  uint32_t dir = g_game_dir;
  for (;;) {
    while (*rel == '/')
      ++rel;
    const char* slash = std::strchr(rel, '/');
    const size_t n =
        slash ? static_cast<size_t>(slash - rel) : std::strlen(rel);
    if (n == 0)
      return -ENOENT;
    const DirIndex* d = index_of(dir);
    if (!d)
      return -EIO;
    const uint32_t h = name_hash(rel, n);
    const Named* hit = nullptr;
    for (uint32_t i = 0; i < d->n && !hit; ++i)
      if (d->e[i].hash == h)
        hit = &d->e[i];
    if (!hit)
      return -ENOENT;
    out->cluster = hit->cluster;
    out->size = hit->size;
    out->attr = hit->attr;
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

// PUT: a new file in the game folder, written whole (sl6806_update.cxx 'F',
// 'D', 'K'); the framework's order (sl6806_fat.h, WRITING) keeps what is on
// the card safe if it stops part way.
namespace {
sl6806_fat_alloc_t g_put;
char g_put_name[128];
uint32_t g_put_written = 0;
bool g_putting = false;

// After a write, the game folder's index is brought up to date in place:
// re-reading it would move a block of up to 32 KiB, and a fragmented heap
// cannot give the title its 75 KiB picture back.
void note_written(const char* name) {
  DirIndex* d = nullptr;
  for (DirIndex& x : g_dirs)
    if (x.used && x.dir == g_game_dir)
      d = &x;
  if (!d)
    return;
  sl6806_fat_entry_t e;
  if (sl6806_fat_find(&g_fs, g_game_dir, name, &e) != SL6806_FAT_OK) {
    std::free(d->e);
    *d = DirIndex{};
    return;
  }
  const uint32_t hashes[2] = {name_hash(name, std::strlen(name)),
                              name_hash(e.name, std::strlen(e.name))};
  for (const uint32_t h : hashes) {
    bool found = false;
    for (uint32_t i = 0; i < d->n; ++i)
      if (d->e[i].hash == h) {
        d->e[i] = {h, e.cluster, e.size, e.attr};
        found = true;
      }
    if (!found && !add_named(d, h, &e)) {
      std::free(d->e);
      *d = DirIndex{};
      return;
    }
  }
}

int card_write(uint32_t lba, const void* buf, void*) {
  // The FAT and directory sectors pass through the cache: drop a stale copy.
  for (Sector& s : g_cache)
    if (s.used && s.lba == lba)
      s.used = 0;
  return sl6806_sd_write_block(lba, buf) == SL6806_SD_OK ? 0 : -1;
}
}  // namespace

int sl6806_sd_put_begin(const char* name, uint32_t size) {
  if (wio_sd_state() != WIO_SD_GAME)
    return -ENODEV;
  if (std::strlen(name) >= sizeof(g_put_name) || std::strchr(name, '/'))
    return -EINVAL;
  sl6806_fat_entry_t e;
  if (lookup(name, &e) == 0)
    return -EEXIST;
  const int r = sl6806_fat_alloc(&g_fs, size, &g_put);
  if (r != SL6806_FAT_OK)
    return r == SL6806_FAT_ERR_FULL ? -ENOSPC : -EIO;
  std::strcpy(g_put_name, name);
  g_put_written = 0;
  g_putting = true;
  wio_logf("[SL6806] SD: writing %s, %lu bytes from cluster %lu\n", name,
           static_cast<unsigned long>(size),
           static_cast<unsigned long>(g_put.first));
  return 0;
}

// The next `len` bytes (a whole number of sectors, but for the file's last).
int sl6806_sd_put_data(const uint8_t* data, uint32_t len) {
  alignas(4) static uint8_t block[SL6806_FAT_SECTOR];
  if (!g_putting || len > g_put.size - g_put_written)
    return -EINVAL;
  while (len) {
    const uint32_t n = len < SL6806_FAT_SECTOR ? len : SL6806_FAT_SECTOR;
    std::memcpy(block, data, n);
    std::memset(block + n, 0, SL6806_FAT_SECTOR - n);
    const int err = sl6806_sd_write_block(
        g_put.lba + g_put_written / SL6806_FAT_SECTOR, block);
    if (err != SL6806_SD_OK) {
      wio_logf("[SL6806] SD: writing block %lu: %s\n",
               static_cast<unsigned long>(g_put_written / SL6806_FAT_SECTOR),
               sl6806_sd_strerror(err));
      g_putting = false;
      return -EIO;
    }
    g_put_written += n;
    data += n;
    len -= n;
  }
  return 0;
}

int sl6806_sd_put_commit() {
  if (!g_putting || g_put_written != g_put.size)
    return -EINVAL;
  g_putting = false;
  const int r = sl6806_fat_commit(&g_fs, card_write, nullptr, g_game_dir,
                                  g_put_name, &g_put);
  note_written(g_put_name);
  wio_logf("[SL6806] SD: %s %s (%d)\n", g_put_name,
           r == SL6806_FAT_OK ? "written" : "not committed", r);
  return r == SL6806_FAT_OK ? 0 : r == SL6806_FAT_ERR_EXISTS ? -EEXIST : -EIO;
}

// SAVE_FILE: sl6806_fat_alloc needs the size first, so the bytes collect here
// and the close writes them: new clusters, then the entry switched over to
// them (sl6806_fat.h, REPLACING), so a power cut keeps the old save or the
// new one. A file in the game folder itself, one at a time.
namespace {
constexpr int kSaveHandle = kMaxFiles;
uint8_t* g_save = nullptr;
uint32_t g_save_len = 0, g_save_cap = 0;
char g_save_name[64];
bool g_saving = false, g_save_failed = false;

int save_commit() {
  const uint32_t t = millis();
  sl6806_fat_alloc_t a;
  int r = sl6806_fat_alloc(&g_fs, g_save_len, &a);
  if (r != SL6806_FAT_OK) {
    wio_logf("[SL6806] SD: %s not saved: %s\n", g_save_name,
             r == SL6806_FAT_ERR_FULL ? "the card is full" : "the card failed");
    return r == SL6806_FAT_ERR_FULL ? -ENOSPC : -EIO;
  }
  alignas(4) static uint8_t block[SL6806_FAT_SECTOR];
  for (uint32_t off = 0; off < g_save_len; off += SL6806_FAT_SECTOR) {
    const uint32_t n = g_save_len - off < SL6806_FAT_SECTOR ? g_save_len - off
                                                            : SL6806_FAT_SECTOR;
    std::memcpy(block, g_save + off, n);
    std::memset(block + n, 0, SL6806_FAT_SECTOR - n);
    const int err =
        sl6806_sd_write_block(a.lba + off / SL6806_FAT_SECTOR, block);
    if (err != SL6806_SD_OK) {
      wio_logf("[SL6806] SD: %s not saved: %s\n", g_save_name,
               sl6806_sd_strerror(err));
      return -EIO;
    }
  }
  r = sl6806_fat_replace(&g_fs, card_write, nullptr, g_game_dir, g_save_name,
                         &a);
  note_written(g_save_name);  // a failure part way may have switched it
  if (r != SL6806_FAT_OK) {
    wio_logf("[SL6806] SD: %s not saved (%d)\n", g_save_name, r);
    return -EIO;
  }
  wio_logf("[SL6806] SD: %s saved, %lu bytes in %lu ms\n", g_save_name,
           static_cast<unsigned long>(g_save_len),
           static_cast<unsigned long>(millis() - t));
  return 0;
}
}  // namespace

int wio_sd_create(const char* rel) {
  if (wio_sd_state() != WIO_SD_GAME)
    return -ENODEV;
  if (g_saving || g_putting)
    return -EBUSY;
  if (std::strchr(rel, '/') || std::strlen(rel) >= sizeof(g_save_name)) {
    wio_logf("[SL6806] SD: %s not saved: only files in %s are written\n", rel,
             WIO_SD_GAME_DIR);
    return -EROFS;
  }
  std::strcpy(g_save_name, rel);
  g_save_len = 0;
  g_saving = true;
  g_save_failed = false;
  return kSaveHandle;
}

// The FAT driver cannot unlink: the file is replaced by an empty one.
int wio_sd_remove(const char* rel) {
  const int h = wio_sd_create(rel);
  return h < 0 ? h : wio_sd_close(h);
}

int wio_sd_write(int h, const void* buf, unsigned len) {
  if (h != kSaveHandle || !g_saving)
    return -EBADF;
  if (g_save_failed)
    return -EIO;
  if (len > g_save_cap - g_save_len) {
    uint32_t cap = g_save_cap ? g_save_cap : 16384;
    while (cap - g_save_len < len)
      cap *= 2;
    uint8_t* grown = static_cast<uint8_t*>(std::realloc(g_save, cap));
    if (!grown) {
      wio_logf("[SL6806] SD: %s not saved: no memory for %lu bytes\n",
               g_save_name, static_cast<unsigned long>(cap));
      g_save_failed = true;
      return -EIO;
    }
    g_save = grown;
    g_save_cap = cap;
  }
  std::memcpy(g_save + g_save_len, buf, len);
  g_save_len += len;
  return static_cast<int>(len);
}

int wio_sd_close(int h) {
  if (h == kSaveHandle && g_saving) {
    g_saving = false;
    const int r = g_save_failed ? -EIO : save_commit();
    std::free(g_save);
    g_save = nullptr;
    g_save_cap = 0;
    return r;
  }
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
