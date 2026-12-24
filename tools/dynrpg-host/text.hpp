// The font a plugin's text is drawn with. font.hpp is made by font.rb.
#pragma once
#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

#include "drawing.hpp"
#include "font.hpp"

const int GLYPH_ROWS = 12;

struct Glyph {
  uint16_t code;  // Windows-31J
  uint16_t rows[GLYPH_ROWS];
  int width() const { return code < 0x100 ? 6 : 12; }
};

// Null for a character the font lacks.
inline const Glyph* find_glyph(uint16_t code) {
  static const std::vector<Glyph> glyphs = [] {
    std::vector<Glyph> all(FONT_GLYPHS);
    std::string raw;
    if (!picture_file::inflated(
            std::string(reinterpret_cast<const char*>(FONT_DATA),
                        sizeof(FONT_DATA)),
            raw) ||
        raw.size() != all.size() * sizeof(Glyph))
      return std::vector<Glyph>();
    memcpy(all.data(), raw.data(), raw.size());
    return all;
  }();
  const auto at = std::lower_bound(
      glyphs.begin(), glyphs.end(), code,
      [](const Glyph& g, uint16_t wanted) { return g.code < wanted; });
  return at != glyphs.end() && at->code == code ? &*at : nullptr;
}

// RPG_RT's text on an 8-bit image that has the System graphic's palette: each
// pixel is one of that graphic's, from the 16x16 block of `color` (from y = 48,
// ten in a row) or, for the shadow a pixel down and right, from the one at
// 16, 32. `system` and `image` are pixels, top row first.
inline void draw_text(const std::vector<uint8_t>& system,
                      std::vector<uint8_t>& image,
                      int width,
                      int height,
                      int x,
                      int y,
                      const std::string& text,
                      int color) {
  const int SYSTEM_WIDTH = 160;
  if (color < 0 || color >= 20 || system.size() < size_t(SYSTEM_WIDTH) * 80)
    return;
  for (const bool shadow : {true, false}) {
    const int left = shadow ? 16 : color % 10 * 16,
              top = shadow ? 32 : 48 + color / 10 * 16, off = shadow ? 1 : 0;
    int pen = x + off;
    for (size_t i = 0; i < text.size(); ++i) {
      uint16_t code = uint8_t(text[i]);
      const bool lead =
          (code >= 0x81 && code <= 0x9F) || (code >= 0xE0 && code <= 0xFC);
      if (lead && i + 1 < text.size())
        code = code << 8 | uint8_t(text[++i]);
      const Glyph* glyph = find_glyph(code);
      if (!glyph)
        continue;
      for (int row = 0; row < GLYPH_ROWS; ++row) {
        // The engine's own text takes the block's middle column, its rows
        // spread over the glyph's (Bitmap#blend_text).
        const int from =
            (row * 15 + (GLYPH_ROWS - 1) / 2) / (GLYPH_ROWS - 1) + top;
        const uint8_t pixel = system[from * SYSTEM_WIDTH + left + 8];
        const int to = y + off + row;
        if (to < 0 || to >= height)
          continue;
        for (int column = 0; column < glyph->width(); ++column) {
          const int at = pen + column;
          if (at >= 0 && at < width && glyph->rows[row] << column & 0x8000)
            image[size_t(to) * width + at] = pixel;
        }
      }
      pen += glyph->width();
    }
  }
}
