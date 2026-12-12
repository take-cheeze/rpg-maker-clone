// newlib routes these calls to the ROM and microSD handles in wio_game_rom.cxx.
#include "mrbrt_uv.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int mrbbc_uv_open_flags(const char* path, int flags, int perm) {
  int fd = open(path, flags, perm);
  return fd < 0 ? -errno : fd;
}

int mrbbc_uv_open(const char* path, int writing) {
  return mrbbc_uv_open_flags(path, writing ? O_WRONLY | O_CREAT | O_TRUNC : O_RDONLY, 0666);
}

int mrbbc_uv_close(int fd) {
  return close(fd) < 0 ? -errno : 0;
}

long mrbbc_uv_read(int fd, char* data, unsigned int size) {
  ssize_t n = read(fd, data, size);
  return n < 0 ? -errno : n;
}

long mrbbc_uv_write(int fd, const char* data, unsigned int size) {
  ssize_t n = write(fd, data, size);
  return n < 0 ? -errno : n;
}

int mrbbc_uv_unlink(const char* path) {
  return unlink(path) < 0 ? -errno : 0;
}

int mrbbc_uv_stat(const char* path, int follow, long long* size, int* kind) {
  (void)follow; // Neither ROM nor FAT has symlinks.
  int fd = mrbbc_uv_open(path, 0);
  if (fd < 0) return fd;
  struct stat st;
  int result = fstat(fd, &st) < 0 ? -errno : 0;
  int closed = mrbbc_uv_close(fd);
  if (result < 0) return result;
  if (closed < 0) return closed;
  *size = st.st_size;
  *kind = S_ISREG(st.st_mode) ? MRBBC_UV_FILE : MRBBC_UV_OTHER;
  return 0;
}

int mrbbc_uv_test(const char* path, const char* method) {
  long long size;
  int kind;
  if (mrbbc_uv_stat(path, 1, &size, &kind) < 0) return 0;
  return kind == MRBBC_UV_FILE &&
         (!strcmp(method, "exist?") || !strcmp(method, "exists?") ||
          !strcmp(method, "file?") || !strcmp(method, "readable?"));
}
