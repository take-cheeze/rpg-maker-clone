// The game's files: the card's /rpg2k folder, seen by the engine as /rom
// (WIO_GAME_ROOT, wio_game_rom.h) through a forwarding VFS, over ESP-IDF's FAT
// driver. FILE_CACHE: the database and maps are copied into the "cache" flash
// partition and mapped from there, as their bytes do not fit the heap; the Wio
// port's image cache has no counterpart.

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <mruby.h>

#include "cardputer_hw.h"
#include "cardputer_lcd.h"
#include "cardputer_sd.h"
#include "driver/sdspi_host.h"
#include "esp_log.h"
#include "esp_partition.h"
#include "esp_vfs.h"
#include "esp_vfs_fat.h"
#include "sdmmc_cmd.h"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_image_cache.h"

namespace {

constexpr const char* kTag = "[Cardputer]";
constexpr const char* kCardGameDir = "/sdcard/rpg2k";
constexpr int kMaxFiles = 8;

bool g_mounted = false;
bool g_game = false;
int g_fd[kMaxFiles];
bool g_used[kMaxFiles];

bool real_path(const char* path, char* out, size_t cap) {
  return snprintf(out, cap, "%s%s", kCardGameDir, path) < static_cast<int>(cap);
}

int fwd_open(const char* path, int flags, int mode) {
  char full[256];
  if (!real_path(path, full, sizeof(full))) {
    errno = ENAMETOOLONG;
    return -1;
  }
  for (int i = 0; i < kMaxFiles; ++i) {
    if (g_used[i])
      continue;
    const int fd = open(full, flags, mode);
    if (fd < 0)
      return -1;
    g_fd[i] = fd;
    g_used[i] = true;
    return i;
  }
  errno = EMFILE;
  return -1;
}

bool slot(int fd) {
  return fd >= 0 && fd < kMaxFiles && g_used[fd];
}

int fwd_close(int fd) {
  if (!slot(fd)) {
    errno = EBADF;
    return -1;
  }
  g_used[fd] = false;
  return close(g_fd[fd]);
}

ssize_t fwd_read(int fd, void* buf, size_t len) {
  if (!slot(fd)) {
    errno = EBADF;
    return -1;
  }
  return read(g_fd[fd], buf, len);
}

ssize_t fwd_write(int fd, const void* buf, size_t len) {
  if (!slot(fd)) {
    errno = EBADF;
    return -1;
  }
  return write(g_fd[fd], buf, len);
}

off_t fwd_lseek(int fd, off_t off, int whence) {
  if (!slot(fd)) {
    errno = EBADF;
    return -1;
  }
  return lseek(g_fd[fd], off, whence);
}

int fwd_fstat(int fd, struct stat* st) {
  if (!slot(fd)) {
    errno = EBADF;
    return -1;
  }
  return fstat(g_fd[fd], st);
}

int fwd_stat(const char* path, struct stat* st) {
  char full[256];
  if (!real_path(path, full, sizeof(full))) {
    errno = ENAMETOOLONG;
    return -1;
  }
  return stat(full, st);
}

int fwd_unlink(const char* path) {
  char full[256];
  if (!real_path(path, full, sizeof(full))) {
    errno = ENAMETOOLONG;
    return -1;
  }
  return unlink(full);
}

int fwd_rename(const char* from, const char* to) {
  char a[256], b[256];
  if (!real_path(from, a, sizeof(a)) || !real_path(to, b, sizeof(b))) {
    errno = ENAMETOOLONG;
    return -1;
  }
  return rename(a, b);
}

sdmmc_card_t* g_card = nullptr;

bool mount_card(bool format) {
  if (g_card)
    return true;
  if (!cardputer_spi2_begin())
    return false;
  sdmmc_host_t host = SDSPI_HOST_DEFAULT();
  host.slot = SPI2_HOST;
  sdspi_device_config_t slot_config = SDSPI_DEVICE_CONFIG_DEFAULT();
  slot_config.host_id = SPI2_HOST;
  slot_config.gpio_cs = static_cast<gpio_num_t>(kSdCs);
  esp_vfs_fat_mount_config_t mount_config;
  memset(&mount_config, 0, sizeof(mount_config));
  mount_config.max_files = kMaxFiles;
  mount_config.format_if_mount_failed = format;
  mount_config.allocation_unit_size = 32 * 1024;
  const esp_err_t err = esp_vfs_fat_sdspi_mount(kCardMount, &host, &slot_config,
                                                &mount_config, &g_card);
  if (err != ESP_OK) {
    g_card = nullptr;
    ESP_LOGE(kTag, "card: %s", esp_err_to_name(err));
    return false;
  }
  return true;
}

// Mapped files stay mapped for the run (wio_game_rom.h), so the partition only
// fills up. A boot asks for them in the same order, so a flash write is skipped
// where the last run left the same bytes.
struct Cached {
  char path[64];
  const void* data;
  size_t len;
};
constexpr int kMaxCached = 64;
constexpr size_t kSector = 4096;
Cached g_cached[kMaxCached];
int g_cached_n = 0;
size_t g_cache_used = 0;

bool fill_cache(const esp_partition_t* part, int fd, size_t at, size_t len) {
  static uint8_t file[kSector], flash[kSector];
  for (size_t done = 0; done < len; done += kSector) {
    const size_t n = len - done < kSector ? len - done : kSector;
    if (read(fd, file, n) != static_cast<ssize_t>(n))
      return false;
    if (esp_partition_read(part, at + done, flash, n) == ESP_OK &&
        memcmp(file, flash, n) == 0)
      continue;
    if (esp_partition_erase_range(part, at + done, kSector) != ESP_OK ||
        esp_partition_write(part, at + done, file, n) != ESP_OK)
      return false;
  }
  return true;
}

const void* cache_file(const char* path, size_t* len) {
  for (int i = 0; i < g_cached_n; ++i)
    if (strcmp(g_cached[i].path, path) == 0) {
      *len = g_cached[i].len;
      return g_cached[i].data;
    }
  static const esp_partition_t* part = esp_partition_find_first(
      ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_ANY, "cache");
  char full[256];
  struct stat st;
  if (!part || g_cached_n == kMaxCached ||
      strlen(path) >= sizeof(g_cached[0].path) ||
      strncmp(path, WIO_GAME_ROOT "/", sizeof(WIO_GAME_ROOT)) != 0 ||
      !real_path(path + sizeof(WIO_GAME_ROOT) - 1, full, sizeof(full)) ||
      stat(full, &st) != 0 || st.st_size <= 0)
    return nullptr;
  const size_t size = static_cast<size_t>(st.st_size);
  if (g_cache_used + size > part->size) {
    ESP_LOGW(kTag, "file cache full: %s stays on the card", path);
    return nullptr;
  }
  const int fd = open(full, O_RDONLY);
  if (fd < 0)
    return nullptr;
  const bool ok = fill_cache(part, fd, g_cache_used, size);
  close(fd);
  const void* data = nullptr;
  esp_partition_mmap_handle_t handle;
  const esp_err_t err =
      ok ? esp_partition_mmap(part, g_cache_used, size, ESP_PARTITION_MMAP_DATA,
                              &data, &handle)
         : ESP_FAIL;
  if (err != ESP_OK) {
    ESP_LOGE(kTag, "file cache: %s: %s", path, esp_err_to_name(err));
    return nullptr;
  }
  Cached& c = g_cached[g_cached_n++];
  strcpy(c.path, path);
  c.data = data;
  c.len = size;
  g_cache_used += (size + kSector - 1) / kSector * kSector;
  ESP_LOGI(kTag, "cached %s (%u bytes)", path, static_cast<unsigned>(size));
  *len = size;
  return data;
}

// The first four GPT entries: size, name and the filesystem each begins with.
void describe_gpt(sdmmc_card_t* card, unsigned mb, char* out, size_t cap) {
  static uint8_t table[512], head[1536];
  size_t n = snprintf(out, cap, "%u MB, GPT:", mb);
  if (sdmmc_read_sectors(card, table, 2, 1) != ESP_OK)
    return;
  for (int i = 0; i < 4 && n < cap; ++i) {
    const uint8_t* e = table + i * 128;
    uint64_t first = 0, last = 0;
    memcpy(&first, e + 32, 8);
    memcpy(&last, e + 40, 8);
    if (!first || sdmmc_read_sectors(card, head, first, 3) != ESP_OK)
      continue;
    char name[37] = {};
    for (int c = 0; c < 36; ++c)
      name[c] = static_cast<char>(e[56 + c * 2]);
    const char* fs = memcmp(head + 3, "EXFAT", 5) == 0          ? "exFAT"
                     : memcmp(head + 3, "NTFS", 4) == 0         ? "NTFS"
                     : memcmp(head + 82, "FAT32", 5) == 0       ? "FAT32"
                     : head[1080] == 0x53 && head[1081] == 0xEF ? "ext"
                                                                : "unknown";
    n += snprintf(out + n, cap - n, " [%d] %u MB %s \"%s\"", i + 1,
                  static_cast<unsigned>((last - first + 1) >> 11), fs, name);
  }
}

}  // namespace

bool cardputer_card_mount() {
  return mount_card(false);
}

bool cardputer_card_format() {
  if (mount_card(false))
    return esp_vfs_fat_sdcard_format(kCardMount, g_card) == ESP_OK;
  return mount_card(true);
}

void cardputer_card_describe(char* out, size_t cap) {
  sdmmc_host_t host = SDSPI_HOST_DEFAULT();
  host.slot = SPI2_HOST;
  sdspi_device_config_t slot_config = SDSPI_DEVICE_CONFIG_DEFAULT();
  slot_config.host_id = SPI2_HOST;
  slot_config.gpio_cs = static_cast<gpio_num_t>(kSdCs);
  static uint8_t sector[512];
  sdmmc_card_t card;
  sdspi_dev_handle_t dev;
  if (!cardputer_spi2_begin() || sdspi_host_init() != ESP_OK ||
      sdspi_host_init_device(&slot_config, &dev) != ESP_OK) {
    snprintf(out, cap, "error: the bus did not start");
    return;
  }
  host.slot = dev;
  auto name_at = [&](char* to) {
    for (int i = 0; i < 8; ++i) {
      const char c = static_cast<char>(sector[3 + i]);
      to[i] = c >= 0x20 && c < 0x7F ? c : '.';
    }
    to[8] = 0;
  };
  if (sdmmc_card_init(&host, &card) != ESP_OK ||
      sdmmc_read_sectors(&card, sector, 0, 1) != ESP_OK) {
    snprintf(out, cap, "error: no answering card");
  } else {
    const unsigned mb = static_cast<unsigned>(
        static_cast<uint64_t>(card.csd.capacity) * card.csd.sector_size >> 20);
    char oem[9];
    name_at(oem);
    const uint8_t type = sector[446 + 4];
    uint32_t lba = 0;
    memcpy(&lba, sector + 446 + 8, 4);
    const bool boot_sig = sector[510] == 0x55 && sector[511] == 0xAA;
    if (boot_sig && type == 0xEE) {
      describe_gpt(&card, mb, out, cap);
    } else if (boot_sig && sector[0] != 0xEB && type && lba &&
               sdmmc_read_sectors(&card, sector, lba, 1) == ESP_OK) {
      char volume[9];
      name_at(volume);
      snprintf(out, cap, "%u MB, partition type 0x%02x at %u, volume id \"%s\"",
               mb, type, static_cast<unsigned>(lba), volume);
    } else {
      snprintf(out, cap, "%u MB, %s, sector 0 id \"%s\"", mb,
               boot_sig ? "boot signature" : "no boot signature (blank?)", oem);
    }
  }
  sdspi_host_remove_device(dev);
}

const char* wio_game_files_begin() {
  if (g_mounted)
    return g_game ? "Game: card /rpg2k" : "No game in /rpg2k on the card";
  g_mounted = mount_card(false);
  if (!g_mounted)
    return "No card (FAT32 microSD)";
  esp_vfs_t vfs;
  memset(&vfs, 0, sizeof(vfs));
  vfs.flags = ESP_VFS_FLAG_DEFAULT;
  vfs.open = fwd_open;
  vfs.close = fwd_close;
  vfs.read = fwd_read;
  vfs.write = fwd_write;
  vfs.lseek = fwd_lseek;
  vfs.fstat = fwd_fstat;
  vfs.stat = fwd_stat;
  vfs.unlink = fwd_unlink;
  vfs.rename = fwd_rename;
  if (esp_vfs_register(WIO_GAME_ROOT, &vfs, nullptr) != ESP_OK)
    return "VFS: /rom did not register";
  char ldb[64];
  snprintf(ldb, sizeof(ldb), "%s/RPG_RT.ldb", kCardGameDir);
  g_game = access(ldb, R_OK) == 0;
  return g_game ? "Game: card /rpg2k" : "No game in /rpg2k on the card";
}

bool wio_game_rom_present() {
  return g_game;
}

size_t wio_game_rom_size() {
  return 0;
}

const char* wio_game_rom_config(const char*, char*, size_t) {
  return nullptr;
}

const void* wio_game_rom_file(const char*, size_t*) {
  return nullptr;
}

const void* wio_game_file_map(const char*, size_t*) {
  return nullptr;
}

const void* wio_game_lcf_map(const char* path, size_t* len) {
  return cache_file(path, len);
}

// No QSPI pack: pictures decode into the heap.
bool wio_image_cache_begin(const char*, mrb_state*) {
  return false;
}

void wio_file_cache_ldb(bool) {}

void wio_image_cache_report() {}
