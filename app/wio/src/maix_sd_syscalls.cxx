// SD-backed newlib syscalls for the Maix Amigo firmware.
//
// mruby-io and the bitmap loaders open game assets by path (File.open, fopen),
// which bottom out in newlib's _open/_read/_close/_lseek/_fstat. These route
// them to maix_fs.cxx (FatFs over the TF slot). Paths under GAME_DIR (e.g.
// "/sd/<game>") are served from the card, the same convention
// app/wio/src/sd_syscalls.cxx uses.
//
// Compiled only when MAIX_WITH_SD is defined (mirroring WIO_WITH_SD): the
// bring-up environments leave it off, and CI compiles it once with the flag
// on as a dedicated proof step. Renode models no SD controller, so runtime
// proof needs the board. Call maix_sd_init() once from setup() before opening
// anything.

#ifdef MAIX_WITH_SD

#include <cerrno>
#include <cstring>

#include <Arduino.h>

#include <fcntl.h>
#include <sys/stat.h>

#include "maix.hxx"
#include "maix_fs.h"

namespace {

// Card handles sit above the three stdio fds.
constexpr int kFdBase = 3;

int fail(long err) {
  errno = static_cast<int>(-err);
  return -1;
}

}  // namespace

bool maix_sd_init(void) {
  // False with no card or no FAT volume: every later open then fails.
  const int r = maix_fs_mount();
  if (r < 0) {
    Serial.print("maix-sd: mount failed, errno ");
    Serial.println(-r);
  }
  return r == 0;
}

extern "C" {

int _open(const char* path, int flags, ...) {
  const int h = maix_fs_open(path, flags);
  return h < 0 ? fail(h) : kFdBase + h;
}

int _close(int fd) {
  const int r = maix_fs_close(fd - kFdBase);
  return r < 0 ? fail(r) : 0;
}

int _read(int fd, char* buf, int len) {
  const long n = maix_fs_read(fd - kFdBase, buf, len);
  return n < 0 ? fail(n) : static_cast<int>(n);
}

int _write(int fd, const char* buf, int len) {
  if (fd == 1 || fd == 2) {  // stdout/stderr -> USB serial for diagnostics
    Serial.write(reinterpret_cast<const uint8_t*>(buf), len);
    return len;
  }
  const long n = maix_fs_write(fd - kFdBase, buf, len);
  return n < 0 ? fail(n) : static_cast<int>(n);
}

int _lseek(int fd, int offset, int whence) {
  const long pos = maix_fs_lseek(fd - kFdBase, offset, whence);
  return pos < 0 ? fail(pos) : static_cast<int>(pos);
}

int _fstat(int fd, struct stat* st) {
  // The serial console: IO objects for stdin/out/err ask at boot.
  if (fd >= 0 && fd < kFdBase) {
    std::memset(st, 0, sizeof(*st));
    st->st_mode = S_IFCHR;
    return 0;
  }
  const long size = maix_fs_size(fd - kFdBase);
  if (size < 0)
    return fail(size);
  std::memset(st, 0, sizeof(*st));
  st->st_mode = S_IFREG;
  st->st_size = size;
  return 0;
}

int _stat(const char* path, struct stat* st) {
  uint32_t size = 0;
  bool is_dir = false;
  const int r = maix_fs_stat(path, &size, &is_dir);
  if (r < 0)
    return fail(r);
  std::memset(st, 0, sizeof(*st));
  st->st_mode = is_dir ? S_IFDIR : S_IFREG;
  st->st_size = size;
  return 0;
}

// hal-wio-io's own mrb_hal_io_unlink backs File.delete with this directly --
// no open file descriptor involved.
int _unlink(const char* path) {
  const int r = maix_fs_unlink(path);
  return r < 0 ? fail(r) : 0;
}

}  // extern "C"

#endif  // MAIX_WITH_SD
