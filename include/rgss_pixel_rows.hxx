#pragma once

// PIXEL_ROWS: the format changes a whole frame goes through on its way to the
// window, a vector at a time (GCC's -O2 does not vectorize a loop by the
// pixel). The last pixels of a row go through a vector of their own.

#include <cstddef>
#include <cstdint>
#include <cstring>

namespace rgss {

// `n` four-byte pixels with their first and third bytes exchanged: RGBA to a
// Bitmap's B, G, R, A, or back.
inline void swap_red_blue(uint8_t* d, const uint8_t* s, int32_t n) {
  typedef uint32_t V4 __attribute__((vector_size(16)));
  const auto step = [](uint8_t* to, const uint8_t* from, size_t bytes) {
    V4 p = {};
    std::memcpy(&p, from, bytes);
    p = (p & 0xff00ff00u) | (p >> 16 & 0xffu) | (p & 0xffu) << 16;
    std::memcpy(to, &p, bytes);
  };
  for (; n >= 4; n -= 4, d += 16, s += 16)
    step(d, s, 16);
  if (n > 0)
    step(d, s, static_cast<size_t>(n) * 4);
}

// `n` RGB565 pixels as 0x00RRGGBB, each channel v * 255 / 31 (or / 63) rounded
// down; the products stay below 2^16.
inline void widen_565(uint32_t* d, const uint16_t* s, int32_t n) {
  typedef uint16_t V8 __attribute__((vector_size(16)));
  typedef uint16_t H4 __attribute__((vector_size(8)));
  typedef uint32_t V4 __attribute__((vector_size(16)));
  const auto step = [](uint32_t* to, const uint16_t* from, size_t count) {
    V8 p = {};
    std::memcpy(&p, from, count * 2);
    const V8 r = (p >> 11) * 1053 >> 7;
    const V8 gb =
        (((p >> 5 & 63) * 259 + 3) >> 6) << 8 | ((p & 31) * 1053 >> 7);
    H4 hr[2], hgb[2];
    std::memcpy(hr, &r, sizeof hr);
    std::memcpy(hgb, &gb, sizeof hgb);
    const V4 out[2] = {__builtin_convertvector(hr[0], V4) << 16 |
                           __builtin_convertvector(hgb[0], V4),
                       __builtin_convertvector(hr[1], V4) << 16 |
                           __builtin_convertvector(hgb[1], V4)};
    std::memcpy(to, out, count * 4);
  };
  for (; n >= 8; n -= 8, d += 8, s += 8)
    step(d, s, 8);
  if (n > 0)
    step(d, s, static_cast<size_t>(n));
}

}  // namespace rgss
