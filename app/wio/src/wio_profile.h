// PROFILE: a sampling profiler for the board (WIO_PROFILE_HZ, a build flag).
// A timer interrupt records the interrupted PC and LR; the game loop prints
// them on the serial port, one "[PROF]" line per frame, and
// scripts/wio/profile_report.rb turns a log of them into a profile against
// the firmware's ELF. Without the flag both calls compile to nothing.
#pragma once

// The stdio slots the I/O counters below keep apart.
constexpr int kWioProfileFiles = 8;

#ifdef WIO_PROFILE_HZ
void wio_profile_begin();
// Once a frame: prints the samples taken since the last call, and an
// "[SDIO]" line for each card file the frame read or seeked.
void wio_profile_drain();
// The game's stdio shim (wio_game_rom.cxx) reports its card files here; `fd`
// is its slot, below kWioProfileFiles.
void wio_profile_open(int fd, const char* path);
void wio_profile_read(int fd, int bytes);
void wio_profile_seek(int fd);
#else
inline void wio_profile_begin() {}
inline void wio_profile_drain() {}
inline void wio_profile_open(int, const char*) {}
inline void wio_profile_read(int, int) {}
inline void wio_profile_seek(int) {}
#endif
