// IMAGE_CACHE and FILE_CACHE glue (app/wio/src/wio_image_cache.h) over the
// "cache" flash partition, mapped whole. The card is read through /rom.

#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <new>

#include <mruby.h>

#include "cardputer_sd.h"
#include "esp_log.h"
#include "esp_partition.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "lcf_file_map.h"
#include "picture_pack.h"
#include "wio.hxx"
#include "wio_game_rom.h"
#include "wio_image_cache.h"

namespace {

constexpr const char* kTag = "[Cardputer]";
// Items the cache tracks, 16 bytes of heap each; a full table drops the oldest.
constexpr uint32_t kItems = 96;
constexpr const char* kPack = WIO_GAME_ROOT "/wio_bitmaps.bin";

const esp_partition_t* g_part = nullptr;
WicCache* g_cache = nullptr;
mrb_state* g_mrb = nullptr;
int g_pack = -1;
int g_file = -1;
bool g_cache_ldb = WIO_FILE_CACHE_LDB;

void flash_erase(void*, uint32_t off) {
  const esp_err_t err = esp_partition_erase_range(g_part, off, kWicSector);
  if (err != ESP_OK)
    ESP_LOGE(kTag, "cache erase at 0x%x: %s", static_cast<unsigned>(off),
             esp_err_to_name(err));
}

void flash_program(void*, uint32_t off, const uint8_t* data, uint32_t len) {
  const esp_err_t err = esp_partition_write(g_part, off, data, len);
  if (err != ESP_OK)
    ESP_LOGE(kTag, "cache write at 0x%x: %s", static_cast<unsigned>(off),
             esp_err_to_name(err));
}

bool read_all(int fd, uint8_t* buf, uint32_t len) {
  while (len) {
    const ssize_t n = read(fd, buf, len);
    if (n <= 0)
      return false;
    buf += n;
    len -= n;
  }
  return true;
}

bool pack_read(void*, uint32_t off, uint8_t* buf, uint32_t len) {
  return lseek(g_pack, off, SEEK_SET) == static_cast<off_t>(off) &&
         read_all(g_pack, buf, len);
}

bool file_open(void*, const char* rel, uint32_t* size) {
  char path[sizeof(WIO_GAME_ROOT) + kWicMaxPath + 1];
  snprintf(path, sizeof(path), WIO_GAME_ROOT "/%s", rel);
  struct stat st;
  if (stat(path, &st) != 0 || (g_file = open(path, O_RDONLY)) < 0) {
    ESP_LOGW(kTag, "cache: cannot open %s", path);
    return false;
  }
  *size = st.st_size;
  return true;
}

bool file_read(void*, uint8_t* buf, uint32_t len) {
  return read_all(g_file, buf, len);
}

void file_close(void*) {
  close(g_file);
  g_file = -1;
}

// mruby-lcf answers for what the VM still holds.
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

void log_line(const char* line) {
  ESP_LOGI(kTag, "%s", line);
}

uint32_t micros_now() {
  return static_cast<uint32_t>(esp_timer_get_time());
}

void show_progress(int done, int total) {
  char text[48];
  snprintf(text, sizeof(text), "Converting pictures %d/%d", done + 1, total);
  wio_display_text(160, 144, 0xFFFF, 320, text);
  if (done % 50 == 0)
    ESP_LOGI(kTag, "%s", text);
}

// The partition as one run of memory, mapped a 64 KB page at a time:
// ESP-IDF 5.3 refreshes the cache after a write only for a mapping's first page
// (esp_mmu_paddr_find_caps matches start addresses), and serves stale bytes
// from the rest.
const uint8_t* map_by_page(const esp_partition_t* part) {
  constexpr uint32_t kPage = 0x10000;
  const uint8_t* base = nullptr;
  for (uint32_t off = 0; off < part->size; off += kPage) {
    const void* page = nullptr;
    esp_partition_mmap_handle_t handle;
    const esp_err_t err = esp_partition_mmap(
        part, off, kPage, ESP_PARTITION_MMAP_DATA, &page, &handle);
    if (err != ESP_OK) {
      ESP_LOGE(kTag, "cache map at 0x%x: %s", static_cast<unsigned>(off),
               esp_err_to_name(err));
      return nullptr;
    }
    if (!off)
      base = static_cast<const uint8_t*>(page);
    else if (page != base + off) {
      ESP_LOGE(kTag, "cache map: page 0x%x is not contiguous",
               static_cast<unsigned>(off));
      return nullptr;
    }
  }
  return base;
}

}  // namespace

void cardputer_pack_update() {
  const char* pack = CARD_GAME_DIR "/wio_bitmaps.bin";
  const uint32_t signature = picture_pack_signature(CARD_GAME_DIR);
  if (picture_pack_current(pack, signature))
    return;
  const int64_t start = esp_timer_get_time();
  if (picture_pack_build(CARD_GAME_DIR, pack, signature, esp_random() | 1,
                         show_progress))
    ESP_LOGI(kTag, "pictures converted in %d s",
             static_cast<int>((esp_timer_get_time() - start) / 1000000));
}

bool wio_image_cache_begin(const char* root, mrb_state* M) {
  g_part = esp_partition_find_first(ESP_PARTITION_TYPE_DATA,
                                    ESP_PARTITION_SUBTYPE_ANY, "cache");
  g_pack = open(kPack, O_RDONLY);
  struct stat st;
  if (!g_part || g_pack < 0 || stat(kPack, &st) != 0) {
    ESP_LOGE(kTag,
             "no picture cache: needs a cache partition and wio_bitmaps.bin "
             "on the card");
    return false;
  }
  const uint8_t* map = map_by_page(g_part);
  if (!map)
    return false;
  WicCache* c = new (std::nothrow) WicCache{};
  WicItem* items = new (std::nothrow) WicItem[kItems];
  if (!c || !items) {
    ESP_LOGE(kTag, "cache: out of memory");
    return false;
  }
  c->log = log_line;
  c->ticks = micros_now;
  c->ticks_per_us = 1;
  const WicFlash flash{map, static_cast<uint32_t>(g_part->size), flash_erase,
                       flash_program, nullptr};
  const WicPack pack{static_cast<uint32_t>(st.st_size), pack_read, nullptr};
  char why[96] = "a malformed directory";
  if (!wic_open(c, flash, pack, items, kItems, why, sizeof(why)) ||
      !rgss_set_rom_bitmap_source(wic_directory(c), c->dir_size, pack.size,
                                  root, &c->source)) {
    ESP_LOGE(kTag, "picture cache not used: %s", why);
    return false;
  }
  g_mrb = M;
  wic_set_files(c, {file_open, file_read, file_close, file_in_use, nullptr});
  g_cache = c;
  return true;
}

void wio_file_cache_ldb(bool on) {
  g_cache_ldb = on;
}

// The maps, and the database and map tree unless wio_file_cache_ldb(false).
const void* wio_file_cache_map(const char* path, size_t* len) {
  const size_t root = sizeof(WIO_GAME_ROOT) - 1;
  if (!g_cache || strncmp(path, WIO_GAME_ROOT "/", root + 1) != 0)
    return nullptr;
  const char* rel = path + root + 1;
  const size_t n = strlen(rel);
  const bool map = n > 4 && strcmp(rel + n - 4, ".lmu") == 0;
  const bool db = g_cache_ldb && (strcmp(rel, "RPG_RT.ldb") == 0 ||
                                  strcmp(rel, "RPG_RT.lmt") == 0);
  if (!map && !db)
    return nullptr;
  uint32_t size = 0;
  const uint8_t* p = wic_file(g_cache, rel, &size);
  if (p)
    *len = size;
  return p;
}

void wio_image_cache_report() {}
