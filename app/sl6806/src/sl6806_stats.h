// The TF card's (sl6806_sd.cxx) and the panel's and keys' (sl6806_hal.cxx)
// work since the last call, for the game loop's periodic timing line.
#pragma once

#include <cstdint>

struct SdStats {
  uint32_t blocks;  // 512-byte blocks read off the card
  uint32_t hits;    // sector-cache hits
  uint32_t opens;   // files opened
  uint32_t ms;      // spent in block reads
};

SdStats sl6806_sd_take_stats();

struct HalStats {
  uint32_t draws;     // screens pushed to the panel (strips starting at row 0)
  uint32_t flush_ms;  // spent pushing pixels
  uint32_t draw_ms;   // first strip pushed to last: compositing and pushing
  uint32_t input_ms;  // spent reading the keys and the touch panel
};

HalStats sl6806_hal_take_stats();
