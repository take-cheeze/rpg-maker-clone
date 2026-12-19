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

// 0..2 are the console.
constexpr int kFirst = 3, kFiles = 8;
struct File {
  bool used, writable, append;
  uint32_t position, size;
  char path[260];
};
File g_files[kFiles];

File* file_of(int fd) {
  File* f =
      fd >= kFirst && fd < kFirst + kFiles ? &g_files[fd - kFirst] : nullptr;
  if (!f || !f->used) {
    errno = EBADF;
    return nullptr;
  }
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

// The card driver transfers straight to the caller's memory, and the cache
// maintenance around that damages whatever else shares a cache line. So the
// firmware only ever sees this buffer.
alignas(32) uint8_t g_bounce[4096];

// Move n bytes at the file's position, one of `to` and `from` given.
ssize_t transfer(File& file, void* to, const void* from, size_t n) {
  if (!n)
    return 0;
  Fil* f = kOpen(file.path, 0, to ? kFaRead : kFaWrite);
  if (!f) {
    errno = EIO;
    return -1;
  }
  bool ok = kSeek(f, file.position) == 0;
  for (size_t done = 0, part; ok && done < n; done += part) {
    part = n - done < sizeof(g_bounce) ? n - done : sizeof(g_bounce);
    if (to) {
      ok = kRead(g_bounce, 1, part, f) == part;
      if (ok)
        std::memcpy(static_cast<uint8_t*>(to) + done, g_bounce, part);
    } else {
      std::memcpy(g_bounce, static_cast<const uint8_t*>(from) + done, part);
      ok = kWrite(g_bounce, 1, part, f) == part;
    }
  }
  const uint32_t size = size_of(f);
  if (kClose(f) != 0 || !ok) {
    errno = EIO;
    return -1;
  }
  file.size = size;
  file.position += static_cast<uint32_t>(n);
  return static_cast<ssize_t>(n);
}

}  // namespace

extern "C" int open(const char* path, int flags, ...) {
  int slot = 0;
  while (slot < kFiles && g_files[slot].used)
    ++slot;
  if (slot == kFiles) {
    errno = EMFILE;
    return -1;
  }
  File& file = g_files[slot];
  if (!card_path(path, file.path))
    return -1;
  const bool writable = (flags & O_ACCMODE) != O_RDONLY;
  int mode = writable ? kFaWrite : kFaRead;
  if (flags & O_CREAT)
    mode |= flags & O_EXCL    ? kFaCreateNew
            : flags & O_TRUNC ? kFaCreateAlways
                              : kFaOpenAlways;
  Fil* f = kOpen(file.path, 0, mode);
  if (!f) {
    errno = ENOENT;  // the firmware only logs which FatFs error it was
    return -1;
  }
  const uint32_t size = size_of(f);
  if (kClose(f) != 0) {
    errno = EIO;
    return -1;
  }
  file.used = true;
  file.writable = writable;
  file.append = (flags & O_APPEND) != 0;
  file.position = 0;
  file.size = size;
  return kFirst + slot;
}

extern "C" int close(int fd) {
  File* f = file_of(fd);
  if (!f)
    return -1;
  f->used = false;
  return 0;
}

extern "C" ssize_t read(int fd, void* buf, size_t n) {
  File* f = file_of(fd);
  if (!f)
    return -1;
  const uint32_t left = f->position < f->size ? f->size - f->position : 0;
  return transfer(*f, buf, nullptr, n < left ? n : left);
}

extern "C" ssize_t write(int fd, const void* buf, size_t n) {
  File* f = file_of(fd);
  if (!f)
    return -1;
  if (!f->writable) {
    errno = EBADF;
    return -1;
  }
  if (f->append)
    f->position = f->size;
  return transfer(*f, nullptr, buf, n);
}

extern "C" off_t lseek(int fd, off_t offset, int whence) {
  File* f = file_of(fd);
  if (!f)
    return -1;
  if (whence == SEEK_CUR)
    offset += static_cast<off_t>(f->position);
  else if (whence == SEEK_END)
    offset += static_cast<off_t>(f->size);
  if (offset < 0) {
    errno = EINVAL;
    return -1;
  }
  f->position = static_cast<uint32_t>(offset);
  return offset;
}

extern "C" int fstat(int fd, struct stat* st) {
  std::memset(st, 0, sizeof(*st));
  if (fd >= 0 && fd < kFirst) {
    st->st_mode = S_IFCHR;
    return 0;
  }
  File* f = file_of(fd);
  if (!f)
    return -1;
  st->st_mode = S_IFREG;
  st->st_size = static_cast<off_t>(f->size);
  return 0;
}

// The firmware's delete routine is not identified yet.
extern "C" int unlink(const char*) {
  errno = ENOSYS;
  return -1;
}
