// POSIX-shaped file calls over the FatFs volume, shared by the newlib hooks
// (maix_sd_syscalls.cxx) and the card loader (maix_sd_upload_main.cxx). Names
// are UTF-8 and match case-insensitively. A path may carry the "/sd" prefix
// GAME_DIR uses; the card's root is "/". Every call returns >= 0, or -errno.
//
// The block device under it is FatFs's diskio.h: maix_sd_disk.cxx on the board.
#pragma once

#include <stddef.h>
#include <stdint.h>

int maix_fs_mount(void);
// flags are <fcntl.h>'s; the result is a handle >= 0.
int maix_fs_open(const char* path, int flags);
int maix_fs_close(int handle);
long maix_fs_read(int handle, void* buf, size_t len);
long maix_fs_write(int handle, const void* buf, size_t len);
long maix_fs_lseek(int handle, long offset, int whence);
long maix_fs_size(int handle);
int maix_fs_stat(const char* path, uint32_t* size, bool* is_dir);
int maix_fs_unlink(const char* path);
// Creates every missing directory above the file `path`.
int maix_fs_make_parents(const char* path);
