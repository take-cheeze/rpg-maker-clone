// IMAGE_CACHE and FILE_CACHE glue (app/wio/src/wio_image_cache.h) for the
// SL6806: the card's pack (/rpg2k/wio_bitmaps.bin, scripts/wio/sd_bitmaps.rb),
// read through sl6806_sd.cxx, and the SPI flash from the end of the game image
// to the end of this firmware's part of the chip, written through the mask
// ROM's driver (sl6806_flash.h) and read in place through the XIP window. The
// database and maps are read there too (MAPPED_LCF), so they need no heap and
// no parsing off the card after the first boot.
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>

#include <Arduino.h>

#include "lcf_file_map.h"
#include "sl6806_flash.h"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_image_cache.h"
#include "wio_sd.h"

// Items the cache keeps track of, 12 bytes of heap each.
#ifndef SL6806_IMAGE_CACHE_ITEMS
#define SL6806_IMAGE_CACHE_ITEMS 256
#endif
#define IMAGE_PACK "wio_bitmaps.bin"

namespace {

constexpr uint32_t kMinRegion = 64 * 1024;

uintptr_t g_region = 0;  // XIP address
int g_pack = -1;
WicCache* g_cache = nullptr;
uint32_t g_pos = 0;
int g_file = -1;
mrb_state* g_mrb = nullptr;
bool g_cache_ldb = WIO_FILE_CACHE_LDB;

void flash_erase(void*, uint32_t off) {
  sl6806_flash_erase(g_region - kFlashXip + off, false);
}

void flash_program(void*, uint32_t off, const uint8_t* data, uint32_t len) {
  sl6806_flash_program(g_region - kFlashXip + off, data, len);
}

bool pack_read(void*, uint32_t off, uint8_t* buf, uint32_t len) {
  if (g_pos != off) {
    if (wio_sd_seek(g_pack, off) != static_cast<int32_t>(off))
      return false;
    g_pos = off;
  }
  while (len) {
    const int n = wio_sd_read(g_pack, buf, len);
    if (n <= 0)
      return false;
    g_pos += n;
    buf += n;
    len -= n;
  }
  return true;
}

bool file_open(void*, const char* path, uint32_t* size) {
  g_file = wio_sd_open(path);
  if (g_file < 0) {
    if (g_file != -ENOENT)
      wio_logf("[SL6806] file cache: %s cannot be read\n", path);
    return false;
  }
  *size = wio_sd_size(g_file);
  return true;
}

bool file_read(void*, uint8_t* buf, uint32_t len) {
  while (len) {
    const int n = wio_sd_read(g_file, buf, len);
    if (n <= 0)
      return false;
    buf += n;
    len -= n;
  }
  return true;
}

void file_close(void*) {
  wio_sd_close(g_file);
  g_file = -1;
}

// mruby-lcf answers for what the VM still holds (lcf_mapped_in_use).
void file_in_use(void*, const WicRange* ranges, uint32_t n, bool* used) {
  lcf_mapped_range r[16];
  for (uint32_t done = 0; done < n;) {
    const uint32_t k = n - done < 16 ? n - done : 16;
    for (uint32_t i = 0; i < k; ++i)
      r[i] = {ranges[done + i].p, ranges[done + i].len};
    lcf_mapped_in_use(g_mrb, r, k, used + done);
    done += k;
  }
}

bool cached_file(const char* rel) {
  const size_t n = std::strlen(rel);
  if (n > 4 && std::strcmp(rel + n - 4, ".lmu") == 0)
    return true;
  return g_cache_ldb && std::strcmp(rel, "RPG_RT.ldb") == 0;
}

void log_line(const char* line) {
  wio_logf("[SL6806] %s\n", line);
}

uint32_t ticks() {
  return micros();
}

// RAM_COPY: the XIP window has no cache, so a picture drawn from the flash
// costs an SPI read per fetch (a map's redraw took seconds). A picture in use
// is copied into the heap - its whole cache item, the pointers moved over -
// while the copies stay under kRamBudget, and drawn from there; past that, or
// with the heap short, from the flash as before. The copy goes with the
// cache's last release of it.
constexpr uint32_t kRamBudget = 256 * 1024;
constexpr int kCopies = 32;
struct RamCopy {
  uint32_t index, bytes, refs;
  uint8_t* ram;
};
RamCopy g_copies[kCopies];
uint32_t g_ram_bytes = 0;

RamCopy* copy_of(uint32_t index) {
  for (RamCopy& r : g_copies)
    if (r.ram && r.index == index)
      return &r;
  return nullptr;
}

const uint8_t* rebase(const uint8_t* p, const uint8_t* from, uint8_t* to) {
  return p ? to + (p - from) : nullptr;
}

rgss_rom_fetch_result copy_fetch(void* ctx,
                                 uint32_t index,
                                 rgss_rom_bitmap_view* out) {
  WicCache* c = static_cast<WicCache*>(ctx);
  const rgss_rom_fetch_result r = wic_fetch(c, index, out);
  if (r != RGSS_ROM_FETCH_OK)
    return r;
  if (RamCopy* have = copy_of(index)) {
    ++have->refs;
    // Same item, same offsets: rebase against the item's first sector.
    for (uint32_t i = 0; i < c->nitems; ++i)
      if (c->items[i].index == index) {
        const uint8_t* item = c->flash.map + c->items[i].sector * kWicSector;
        out->px = rebase(out->px, item, have->ram);
        out->pal[0] = rebase(out->pal[0], item, have->ram);
        out->pal[1] = rebase(out->pal[1], item, have->ram);
        break;
      }
    return r;
  }
  for (uint32_t i = 0; i < c->nitems; ++i) {
    const WicItem& it = c->items[i];
    if (it.index != index)
      continue;
    const uint32_t bytes = it.nsect * kWicSector;
    RamCopy* slot = nullptr;
    for (RamCopy& rc : g_copies)
      if (!rc.ram) {
        slot = &rc;
        break;
      }
    if (!slot || g_ram_bytes + bytes > kRamBudget)
      return r;
    uint8_t* ram = static_cast<uint8_t*>(std::malloc(bytes));
    if (!ram)
      return r;
    const uint8_t* item = c->flash.map + it.sector * kWicSector;
    std::memcpy(ram, item, bytes);
    *slot = {index, bytes, 1, ram};
    g_ram_bytes += bytes;
    out->px = rebase(out->px, item, ram);
    out->pal[0] = rebase(out->pal[0], item, ram);
    out->pal[1] = rebase(out->pal[1], item, ram);
    return r;
  }
  return r;
}

void copy_release(void* ctx, uint32_t index) {
  if (RamCopy* have = copy_of(index)) {
    if (--have->refs == 0) {
      std::free(have->ram);
      g_ram_bytes -= have->bytes;
      have->ram = nullptr;
    }
  }
  wic_release(ctx, index);
}

rgss_rom_bitmap_source g_source;

}  // namespace

bool wio_image_cache_begin(const char* root, mrb_state* M) {
  if (wio_sd_state() != WIO_SD_GAME || !sl6806_flash_driver_known())
    return false;
  g_pack = wio_sd_open(IMAGE_PACK);
  if (g_pack < 0) {
    wio_logf("[SL6806] image cache: no %s/" IMAGE_PACK
             " on the card (scripts/wio/sd_bitmaps.rb writes it): images "
             "decode from their files\n",
             WIO_SD_GAME_DIR);
    return false;
  }
  const uintptr_t from = game_rom_base() + wio_game_rom_size();
  g_region = (from + kWicSector - 1) & ~uintptr_t(kWicSector - 1);
  const uintptr_t end = kFlashXip + kFlashLimit;
  if (g_region + kMinRegion > end) {
    wio_logf("[SL6806] image cache: no room in the flash after 0x%lx\n",
             static_cast<unsigned long>(from));
    wio_sd_close(g_pack);
    return false;
  }
  WicCache* c = new (std::nothrow) WicCache{};
  WicItem* items = new (std::nothrow) WicItem[SL6806_IMAGE_CACHE_ITEMS];
  if (!c || !items) {
    wio_logf("[SL6806] image cache: no memory for it\n");
    delete c;
    delete[] items;
    wio_sd_close(g_pack);
    return false;
  }
  c->log = log_line;
  c->ticks = ticks;
  c->ticks_per_us = 1;
  const WicFlash flash{reinterpret_cast<const uint8_t*>(g_region),
                       static_cast<uint32_t>(end - g_region), flash_erase,
                       flash_program, nullptr};
  const WicPack pack{wio_sd_size(g_pack), pack_read, nullptr};
  char why[96] = "a malformed directory";
  if (!wic_open(c, flash, pack, items, SL6806_IMAGE_CACHE_ITEMS, why,
                sizeof(why)) ||
      !rgss_set_rom_bitmap_source(
          wic_directory(c), c->dir_size, pack.size, root,
          &(g_source = {copy_fetch, copy_release, c}))) {
    wio_logf("[SL6806] image cache: %s/" IMAGE_PACK
             " not used (%s): images decode from their files\n",
             WIO_SD_GAME_DIR, why);
    delete c;
    delete[] items;
    wio_sd_close(g_pack);
    return false;
  }
  wio_logf("[SL6806] image cache: %u KiB of flash at 0x%lx\n",
           static_cast<unsigned>(flash.size / 1024),
           static_cast<unsigned long>(g_region));
  g_mrb = M;
  wic_set_files(c, {file_open, file_read, file_close, file_in_use, nullptr});
  g_cache = c;
  return true;
}

void wio_file_cache_ldb(bool on) {
  g_cache_ldb = on;
}

const void* wio_file_cache_map(const char* path, size_t* len) {
  const size_t root = sizeof(WIO_GAME_ROOT) - 1;
  if (!g_cache || std::strncmp(path, WIO_GAME_ROOT, root) != 0 ||
      path[root] != '/' || !cached_file(path + root + 1))
    return nullptr;
  uint32_t n = 0;
  const uint8_t* p = wic_file(g_cache, path + root + 1, &n);
  if (p)
    *len = n;
  return p;
}
