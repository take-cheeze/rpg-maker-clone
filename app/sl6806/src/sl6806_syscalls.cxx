// newlib's bottom end for the SL6806 game firmware, beside wio_game_rom.cxx's
// file calls (the game image in the flash): the log, the heap, and the Wio card
// and image-cache calls a board without a card answers with "none".

#include <cerrno>
#include <cstddef>
#include <cstdint>

#include <sys/stat.h>

#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_image_cache.h"
#include "wio_sd.h"

extern "C" char __heap_start__, __heap_end__;

extern "C" {

// -nostartfiles: no crtbegin/crti. One image, never unloaded, so atexit's DSO
// handle is just a unique address and the destructors never run.
void* __dso_handle = &__dso_handle;
void _init(void) {}
void _fini(void) {}

int _write(int fd, const char* buf, int len) {
  if (fd == 1 || fd == 2) {
    wio_log_write(buf, static_cast<size_t>(len));
    return len;
  }
  return wio_game_file_write(fd, buf, len);
}

void* _sbrk(ptrdiff_t incr) {
  static char* brk = &__heap_start__;
  if (brk + incr > &__heap_end__ || brk + incr < &__heap_start__) {
    errno = ENOMEM;
    return reinterpret_cast<void*>(-1);
  }
  char* prev = brk;
  brk += incr;
  return prev;
}

void _exit(int) {
  for (;;) {
  }
}

int _kill(int, int) {
  errno = EINVAL;
  return -1;
}

int _getpid(void) {
  return 1;
}

int _gettimeofday(void*, void*) {
  errno = ENOSYS;
  return -1;
}

}  // extern "C"

WioSdState wio_sd_begin() {
  return WIO_SD_OFF;
}

WioSdState wio_sd_state() {
  return WIO_SD_OFF;
}

const char* wio_sd_state_text(WioSdState) {
  return "no card driver";
}

bool wio_image_cache_begin(const char*, mrb_state*) {
  return false;
}

void wio_file_cache_ldb(bool) {}
