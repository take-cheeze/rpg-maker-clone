// The C library's file calls on the stock firmware's FatFs (volume 0: is the
// card). Callers need a private stack: the game task's is too small for FatFs
// long file names.
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdarg>
#include <cstring>

namespace {

struct Fil;  // FatFs FIL, allocated and freed by the firmware

// Addresses in the stock CHESS game image; app/v99/pack.py refuses any other
// one.
Fil* (*const kOpen)(const char*, int, int) =
    reinterpret_cast<Fil* (*)(const char*, int, int)>(0x38020624);
size_t (*const kRead)(void*, size_t, size_t, Fil*) =
    reinterpret_cast<size_t (*)(void*, size_t, size_t, Fil*)>(0x380206ac);
size_t (*const kWrite)(const void*, size_t, size_t, Fil*) =
    reinterpret_cast<size_t (*)(const void*, size_t, size_t, Fil*)>(0x380206e0);
int (*const kClose)(Fil*) = reinterpret_cast<int (*)(Fil*)>(0x38020704);
int (*const kSeek)(Fil*, uint32_t) =
    reinterpret_cast<int (*)(Fil*, uint32_t)>(0x38020718);

// FatFs open modes.
constexpr int kFaRead = 1, kFaWrite = 2, kFaCreateNew = 4, kFaCreateAlways = 8,
              kFaOpenAlways = 0x10;

uint32_t size_of(const Fil* f) {
  return reinterpret_cast<const uint32_t*>(f)[3];  // obj.objsize
}
uint32_t position_of(const Fil* f) {
  return reinterpret_cast<const uint32_t*>(f)[5];  // fptr
}

// 0..2 are the console.
constexpr int kFirst = 3,
              kFiles =
                  4;  // each open file takes 4 KB of the firmware's small heap
Fil* g_files[kFiles];

Fil* file_of(int fd) {
  Fil* f =
      fd >= kFirst && fd < kFirst + kFiles ? g_files[fd - kFirst] : nullptr;
  if (!f)
    errno = EBADF;
  return f;
}

// "/rpg2k/x" and "rpg2k/x" are both on the card.
bool card_path(const char* path, char (&out)[260]) {
  const char* prefix = path[0] && path[1] == ':' ? ""
                       : path[0] == '/'          ? "0:"
                                                 : "0:/";
  if (std::strlen(prefix) + std::strlen(path) >= sizeof(out)) {
    errno = ENAMETOOLONG;
    return false;
  }
  std::strcpy(out, prefix);
  std::strcat(out, path);
  return true;
}

}  // namespace

extern "C" int open(const char* path, int flags, ...) {
  char full[260];
  if (!card_path(path, full))
    return -1;
  int slot = 0;
  while (slot < kFiles && g_files[slot])
    ++slot;
  if (slot == kFiles) {
    errno = EMFILE;
    return -1;
  }
  const int access = flags & O_ACCMODE;
  int mode = access == O_RDONLY   ? kFaRead
             : access == O_WRONLY ? kFaWrite
                                  : kFaRead | kFaWrite;
  if (flags & O_CREAT)
    mode |= flags & O_EXCL    ? kFaCreateNew
            : flags & O_TRUNC ? kFaCreateAlways
                              : kFaOpenAlways;
  Fil* f = kOpen(full, 0, mode);
  if (!f) {
    errno = ENOENT;  // the firmware only logs which FatFs error it was
    return -1;
  }
  if (flags & O_APPEND)
    kSeek(f, size_of(f));
  g_files[slot] = f;
  return kFirst + slot;
}

extern "C" int close(int fd) {
  Fil* f = file_of(fd);
  if (!f)
    return -1;
  g_files[fd - kFirst] = nullptr;
  if (kClose(f) != 0) {
    errno = EIO;
    return -1;
  }
  return 0;
}

extern "C" ssize_t read(int fd, void* buf, size_t n) {
  Fil* f = file_of(fd);
  if (!f)
    return -1;
  const uint32_t left = size_of(f) - position_of(f);
  if (n > left)
    n = left;
  if (n && kRead(buf, 1, n, f) != n) {
    errno = EIO;
    return -1;
  }
  return static_cast<ssize_t>(n);
}

extern "C" ssize_t write(int fd, const void* buf, size_t n) {
  Fil* f = file_of(fd);
  if (!f)
    return -1;
  if (n && kWrite(buf, 1, n, f) != n) {
    errno = EIO;
    return -1;
  }
  return static_cast<ssize_t>(n);
}

extern "C" off_t lseek(int fd, off_t offset, int whence) {
  Fil* f = file_of(fd);
  if (!f)
    return -1;
  if (whence == SEEK_CUR)
    offset += static_cast<off_t>(position_of(f));
  else if (whence == SEEK_END)
    offset += static_cast<off_t>(size_of(f));
  if (offset < 0 || kSeek(f, static_cast<uint32_t>(offset)) != 0) {
    errno = EINVAL;
    return -1;
  }
  return offset;
}

extern "C" int fstat(int fd, struct stat* st) {
  std::memset(st, 0, sizeof(*st));
  if (fd >= 0 && fd < kFirst) {
    st->st_mode = S_IFCHR;
    return 0;
  }
  Fil* f = file_of(fd);
  if (!f)
    return -1;
  st->st_mode = S_IFREG;
  st->st_size = static_cast<off_t>(size_of(f));
  return 0;
}

// The firmware's delete routine is not identified yet.
extern "C" int unlink(const char*) {
  errno = ENOSYS;
  return -1;
}
