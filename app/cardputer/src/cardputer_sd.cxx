// The game's files: the card's /rpg2k folder, seen by the engine as /rom
// (WIO_GAME_ROOT, wio_game_rom.h) through a forwarding VFS, over ESP-IDF's FAT
// driver. The QSPI image and file caches of the Wio port have no counterpart
// here.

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
#include "driver/sdspi_host.h"
#include "esp_log.h"
#include "esp_vfs.h"
#include "esp_vfs_fat.h"
#include "sdmmc_cmd.h"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_image_cache.h"

namespace {

constexpr const char* kTag = "[Cardputer]";
constexpr const char* kMount = "/sdcard";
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

bool mount_card() {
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
  sdmmc_card_t* card = nullptr;
  const esp_err_t err = esp_vfs_fat_sdspi_mount(kMount, &host, &slot_config,
                                                &mount_config, &card);
  if (err != ESP_OK) {
    ESP_LOGE(kTag, "card: %s", esp_err_to_name(err));
    return false;
  }
  return true;
}

}  // namespace

const char* wio_game_files_begin() {
  if (g_mounted)
    return g_game ? "Game: card /rpg2k" : "No game in /rpg2k on the card";
  g_mounted = mount_card();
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

const void* wio_game_lcf_map(const char*, size_t*) {
  return nullptr;
}

// No QSPI pack: pictures decode into the heap.
bool wio_image_cache_begin(const char*, mrb_state*) {
  return false;
}

void wio_file_cache_ldb(bool) {}

void wio_image_cache_report() {}
