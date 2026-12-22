// The Dante98 engines' screen (core::Screen) as RGB565: core::Screen::compose,
// but straight into the display's own picture.
#pragma once

#include <cstdint>
#include <cstring>

#include "core/screen.h"

inline uint16_t dante98_rgb565(int r, int g, int b) {
  return static_cast<uint16_t>((r >> 3) << 11 | (g >> 2) << 5 | b >> 3);
}

// `out` is core::kScreenW x core::kScreenH, with no padding.
inline void dante98_compose(const core::Screen& s, uint16_t* out) {
  constexpr int kW = core::kScreenW, kH = core::kScreenH;
  // The scroll wraps above the bottom row of text; the border is D1's.
  constexpr int kScrollH = 384, kBorder = 16, kBorderBottom = 368;
  uint16_t colour[16];
  for (int i = 0; i < 16; ++i)
    colour[i] =
        dante98_rgb565(s.pal[i][0] * 17, s.pal[i][1] * 17, s.pal[i][2] * 17);

  const int scroll =
      s.scrollLine >= 1 && s.scrollLine < kScrollH ? s.scrollLine : 0;
  constexpr long kTotal = long(kW) * kH;
  for (int y = 0; y < kH; ++y) {
    uint16_t* row = out + size_t(y) * kW;
    int x0 = 0, x1 = kW;
    if (s.frameBorder) {
      x0 = kBorder;
      x1 = y < kBorder || y >= kBorderBottom ? x0 : kW - kBorder;
    }
    if (!s.graphicsOn)
      x1 = x0;
    if (x1 - x0 < kW)
      std::memset(row, 0, kW * sizeof *row);
    const int sy = y < kScrollH ? (y + scroll) % kScrollH : y;
    long p = (long(sy) * kW + x0 + long(s.hOffset) * 16) % kTotal;
    if (p < 0)
      p += kTotal;
    for (int x = x0; x < x1; ++x) {
      row[x] = colour[s.pix[p] & 15];
      if (++p == kTotal)
        p = 0;
    }
  }

  if (!s.textEnabled)
    return;
  for (int r = 0; r < 25; ++r)
    for (int c = 0; c < 80; ++c) {
      const uint8_t a = s.textAttr[r][c];
      if (!(a & 1))
        continue;
      const uint8_t flip = a & 4 ? 0xff : 0;
      const uint16_t ink = dante98_rgb565(
          a & 0x40 ? 255 : 0, a & 0x80 ? 255 : 0, a & 0x20 ? 255 : 0);
      for (int y = 0; y < 16; ++y) {
        const uint8_t bits = s.textGlyph[r][c][y] ^ flip;
        uint16_t* px = out + size_t(r * 16 + y) * kW + c * 8;
        for (int k = 0; k < 8; ++k)
          if (bits >> (7 - k) & 1)
            px[k] = ink;
      }
    }
}
