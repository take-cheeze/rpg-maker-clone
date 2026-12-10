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

// REMOTE_KEYS: presses from the USB serial port (sl6806_update.cxx 'Y'), held
// for `frames` input scans each, played back in order on top of the real keys.
struct RemoteKey {
  uint16_t keys;    // (1 << WioKey) bits, the buttons only; 0 waits
  uint16_t frames;  // input scans to hold them for
};
// False (nothing queued) when they do not all fit after what is still queued.
bool sl6806_remote_keys(const RemoteKey* keys, uint32_t n);
