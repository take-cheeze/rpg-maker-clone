// See maix_fs.h. Host-compilable: scripts/maix/fatfs_check.rb runs it against a
// disk image.
#ifdef MAIX_WITH_SD

#include "maix_fs.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>

#include <ff.h>

namespace {

constexpr int kMaxFiles = 8;
FATFS g_volume;
FIL g_files[kMaxFiles];
bool g_used[kMaxFiles];
bool g_append[kMaxFiles];

const char* card_path(const char* path) {
  if (strncmp(path, "/sd", 3) == 0 && (path[3] == '/' || path[3] == '\0'))
    return path + 3;
  return path;
}

int error_of(FRESULT r) {
  switch (r) {
    case FR_OK:
      return 0;
    case FR_NO_FILE:
    case FR_NO_PATH:
      return -ENOENT;
    case FR_INVALID_NAME:
      return -EINVAL;
    case FR_DENIED:
      return -EACCES;
    case FR_EXIST:
      return -EEXIST;
    case FR_WRITE_PROTECTED:
      return -EROFS;
    case FR_NOT_ENABLED:
    case FR_NO_FILESYSTEM:
    case FR_NOT_READY:
      return -ENODEV;
    default:
      return -EIO;
  }
}

FIL* file_of(int handle) {
  if (handle < 0 || handle >= kMaxFiles || !g_used[handle])
    return nullptr;
  return &g_files[handle];
}

}  // namespace

int maix_fs_mount(void) {
  return error_of(f_mount(&g_volume, "", 1));
}

int maix_fs_open(const char* path, int flags) {
  int h = 0;
  while (h < kMaxFiles && g_used[h])
    ++h;
  if (h == kMaxFiles)
    return -EMFILE;

  BYTE mode = FA_READ;
  const int acc = flags & O_ACCMODE;
  if (acc == O_WRONLY)
    mode = FA_WRITE;
  else if (acc == O_RDWR)
    mode = FA_READ | FA_WRITE;
  if (flags & O_CREAT) {
    if (flags & O_EXCL)
      mode |= FA_CREATE_NEW;
    else if (flags & O_TRUNC)
      mode |= FA_CREATE_ALWAYS;
    else
      mode |= FA_OPEN_ALWAYS;
  }

  FRESULT r = f_open(&g_files[h], card_path(path), mode);
  if (r != FR_OK)
    return error_of(r);
  // O_TRUNC without O_CREAT, which no FA_ mode says.
  if ((flags & O_TRUNC) && !(flags & O_CREAT) && (mode & FA_WRITE))
    r = f_truncate(&g_files[h]);
  if (r == FR_OK && (flags & O_APPEND))
    r = f_lseek(&g_files[h], f_size(&g_files[h]));
  if (r != FR_OK) {
    f_close(&g_files[h]);
    return error_of(r);
  }
  g_used[h] = true;
  g_append[h] = (flags & O_APPEND) != 0;
  return h;
}

int maix_fs_close(int handle) {
  FIL* f = file_of(handle);
  if (!f)
    return -EBADF;
  g_used[handle] = false;
  return error_of(f_close(f));
}

long maix_fs_read(int handle, void* buf, size_t len) {
  FIL* f = file_of(handle);
  if (!f)
    return -EBADF;
  UINT got = 0;
  const FRESULT r = f_read(f, buf, static_cast<UINT>(len), &got);
  return r == FR_OK ? static_cast<long>(got) : error_of(r);
}

long maix_fs_write(int handle, const void* buf, size_t len) {
  FIL* f = file_of(handle);
  if (!f)
    return -EBADF;
  FRESULT r = FR_OK;
  if (g_append[handle])
    r = f_lseek(f, f_size(f));
  UINT put = 0;
  if (r == FR_OK)
    r = f_write(f, buf, static_cast<UINT>(len), &put);
  if (r != FR_OK)
    return error_of(r);
  // FatFs reports a full volume as a short write.
  return put == 0 && len > 0 ? -ENOSPC : static_cast<long>(put);
}

long maix_fs_lseek(int handle, long offset, int whence) {
  FIL* f = file_of(handle);
  if (!f)
    return -EBADF;
  long base = 0;
  if (whence == SEEK_CUR)
    base = static_cast<long>(f_tell(f));
  else if (whence == SEEK_END)
    base = static_cast<long>(f_size(f));
  const long to = base + offset;
  if (to < 0)
    return -EINVAL;
  // A file open for reading only stops at its end.
  const FRESULT r = f_lseek(f, static_cast<FSIZE_t>(to));
  return r == FR_OK ? static_cast<long>(f_tell(f)) : error_of(r);
}

long maix_fs_size(int handle) {
  FIL* f = file_of(handle);
  return f ? static_cast<long>(f_size(f)) : -EBADF;
}

int maix_fs_stat(const char* path, uint32_t* size, bool* is_dir) {
  const char* p = card_path(path);
  // f_stat has no entry to report for the root.
  if (strcmp(p, "") == 0 || strcmp(p, "/") == 0) {
    *size = 0;
    *is_dir = true;
    return 0;
  }
  static FILINFO info;  // FF_LFN_BUF makes it too big for the stack
  const FRESULT r = f_stat(p, &info);
  if (r != FR_OK)
    return error_of(r);
  *size = static_cast<uint32_t>(info.fsize);
  *is_dir = (info.fattrib & AM_DIR) != 0;
  return 0;
}

int maix_fs_unlink(const char* path) {
  return error_of(f_unlink(card_path(path)));
}

int maix_fs_make_parents(const char* path) {
  static char dir[1024];
  const char* p = card_path(path);
  const size_t len = strlen(p);
  if (len >= sizeof(dir))
    return -ENAMETOOLONG;
  memcpy(dir, p, len + 1);
  for (size_t i = 1; i < len; ++i) {
    if (dir[i] != '/')
      continue;
    dir[i] = '\0';
    const FRESULT r = f_mkdir(dir);
    dir[i] = '/';
    if (r != FR_OK && r != FR_EXIST)
      return error_of(r);
  }
  return 0;
}

#endif  // MAIX_WITH_SD
