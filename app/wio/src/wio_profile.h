// PROFILE: a sampling profiler for the board (WIO_PROFILE_HZ, a build flag).
// A timer interrupt records the interrupted PC and LR; the game loop prints
// them on the serial port, one "[PROF]" line per frame, and
// scripts/wio/profile_report.rb turns a log of them into a profile against
// the firmware's ELF. Without the flag both calls compile to nothing.
#pragma once

#ifdef WIO_PROFILE_HZ
void wio_profile_begin();
// Once a frame: prints the samples taken since the last call.
void wio_profile_drain();
#else
inline void wio_profile_begin() {}
inline void wio_profile_drain() {}
#endif
