// libc symbols libmruby.a references that pspsdk's newlib does not provide.
//
// mrbgems/hal-posix-dir's mrb_hal_dir_chroot gates the platforms without a
// chroot(2) on __ANDROID__ / __MSDOS__ but not PSP, so declaring mruby-dir in
// build_config.rb's rpg_maker_gems pulls dir_hal.o into the EBOOT link and
// the reference dangles ("undefined reference to `chroot'"). Until upstream
// mruby's gate learns __PSP__, provide the same ENOSYS answer here that the
// gate gives those other platforms.

#include <errno.h>
#include <sys/stat.h>

int chroot(const char *path) {
  (void)path;
  errno = ENOSYS;
  return -1;
}

// The mrbbc runtime's POSIX host layer (nfcxx's mrbrt_posix.c) sets file times
// with utimensat for File.utime and FileUtils.touch; pspsdk's newlib declares
// it but has none. The engine sets no file times.
int utimensat(int dirfd, const char *path, const struct timespec times[2],
              int flags) {
  (void)dirfd;
  (void)path;
  (void)times;
  (void)flags;
  errno = ENOSYS;
  return -1;
}
