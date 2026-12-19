// The board's own scripts/wio/sd_bitmaps.rb: a game's palette images as an
// "RGSSRB01" pack (mruby-rgss/src/lib.cxx, ROM_BITMAP), decoded a row at a
// time because a whole chipset does not fit the heap. Plain C++ and POSIX, so
// it runs on a PC too.
#pragma once

#include <stdint.h>

// Changes when the game's pictures, database or maps do (names, sizes, times).
uint32_t picture_pack_signature(const char* game_dir);
// Whether the pack at `path` was built for `signature`.
bool picture_pack_current(const char* path, uint32_t signature);
// Writes the pack. `stamp` (not 0) tells the flash cache one build from the
// next. `progress` is called before each picture. False: logged to stderr.
bool picture_pack_build(const char* game_dir,
                        const char* path,
                        uint32_t signature,
                        uint32_t stamp,
                        void (*progress)(int done, int total));
