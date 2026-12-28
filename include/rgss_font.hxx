// Shared TrueType/WOFF font loading, measurement, and glyph rasterisation.
//
// Backed by stb_truetype (compiled once in mruby-rgss/src/font.cxx) and used
// by both RGSS Bitmap#draw_text/#text_size (mruby-rgss/src/lib.cxx) and the
// MV/MZ Canvas2D text bridge (mruby-mvjs/src/mvcanvas.cxx).
//
// Compiled without TrueType on WIO_TERMINAL, where only the built-in shinonome
// bitmap font is available.
#pragma once

// The C function ::lround: the Maix toolchain's <cmath> has no std::lround.
#include <math.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

#if !defined(WIO_TERMINAL)
#include <stb_truetype.h>
#endif

namespace rgss {

// Explicit placeholder path that selects the built-in 12px shinonome bitmap
// font without scanning Fonts/ or consulting Font.default_path.
inline constexpr const char* kShinonomeFontPath = "builtin:shinonome";

inline bool is_shinonome_font_path(std::string_view p) {
  return p == kShinonomeFontPath;
}

// Decode the next UTF-8 code point from s[i..n), advancing i. Malformed bytes
// pass through as Latin-1 so ASCII text is exact.
inline uint32_t utf8_next(const unsigned char* s, size_t n, size_t& i) {
  uint32_t c = s[i++];
  if (c < 0x80)
    return c;
  int extra;
  uint32_t cp;
  if ((c & 0xE0) == 0xC0) {
    cp = c & 0x1F;
    extra = 1;
  } else if ((c & 0xF0) == 0xE0) {
    cp = c & 0x0F;
    extra = 2;
  } else if ((c & 0xF8) == 0xF0) {
    cp = c & 0x07;
    extra = 3;
  } else {
    return c;
  }
  for (int k = 0; k < extra && i < n; ++k) {
    const uint32_t cc = s[i];
    if ((cc & 0xC0) != 0x80)
      break;
    cp = (cp << 6) | (cc & 0x3F);
    ++i;
  }
  return cp;
}

#if !defined(WIO_TERMINAL)

struct GlyphKey {
  uint32_t cp;
  int sx_q;
  int sy_q;
  bool operator<(const GlyphKey& o) const {
    if (cp != o.cp)
      return cp < o.cp;
    if (sx_q != o.sx_q)
      return sx_q < o.sx_q;
    return sy_q < o.sy_q;
  }
};

struct CachedGlyph {
  int w = 0;
  int h = 0;
  int xoff = 0;
  int yoff = 0;
  std::vector<uint8_t> cov;
};

struct FontFace {
  std::vector<uint8_t> data;
  stbtt_fontinfo info{};
  bool ok = false;
  mutable std::map<GlyphKey, CachedGlyph> glyph_cache;
};

// Return the cached coverage bitmap for `cp` at (scale_x, scale_y),
// rasterising and caching it on first use.
const CachedGlyph& rasterize_glyph(const FontFace& f,
                                   uint32_t cp,
                                   float scale_x,
                                   float scale_y);

// Whether `name` has a supported font extension (.ttf/.otf/.ttc, plus .woff
// when include_woff is true).
bool has_font_ext(const std::string& name, bool include_woff = true);

// Unpack a WOFF 1.0 container into the bare sfnt it wraps. Returns false if
// `in` is not a valid WOFF 1.0 font.
bool woff_to_sfnt(const std::vector<uint8_t>& in, std::vector<uint8_t>& out);

// Unpack `in` if it is WOFF 1.0, reject WOFF2 with a diagnostic, or pass bare
// sfnt bytes through unchanged. Returns false on WOFF2 or malformed WOFF 1.0.
bool unpack_font_bytes(const std::vector<uint8_t>& in,
                       std::vector<uint8_t>& out,
                       const char* log_prefix = "[RGSS]",
                       const std::string& label = "");

// Parse a fresh FontFace from raw bytes (sfnt or WOFF 1.0), bypassing the
// file cache.
std::shared_ptr<FontFace> load_font_memory(const uint8_t* data,
                                           size_t len,
                                           const char* log_prefix = "[RGSS]",
                                           const std::string& label = "");

// Load a FontFace from `path` (sfnt or WOFF 1.0), cached by path. Returns an
// unloaded face (ok == false) for empty paths, kShinonomeFontPath, or load
// failures.
std::shared_ptr<FontFace> load_font_file(const std::string& path,
                                         const char* log_prefix = "[RGSS]");

// Scan `dir` for a usable font file. `preferred` (a bare filename, or "")
// wins outright; otherwise a bare sfnt (.ttf/.otf/.ttc) beats .woff. Returns
// "" when nothing usable is found.
std::string pick_font_in_dir(const std::string& dir,
                             const std::string& preferred);

// Scan `dirs[0..n_dirs)` for a font matching `family_name` leniently (exact
// alphanumeric stem, then substring, then first font file found). Returns ""
// when no font file exists.
std::string find_font_in_dirs(const std::string* dirs,
                              size_t n_dirs,
                              const std::string& family_name);

// How one character is placed at `px` em size (horizontal scale and shift
// differ from default only when MS PGothic width substitution is enabled).
struct GlyphPlace {
  double advance;
  float scale_x;
  double shift;
};

GlyphPlace glyph_place(const FontFace& f,
                       uint32_t c,
                       float scale,
                       double px,
                       bool pgothic);

// Vertical metrics for `f` at `px` em size, in pixels.
void font_vmetrics(const FontFace& f,
                   double px,
                   float& scale,
                   double& ascent,
                   double& descent);

// Exact advance width of `s` at `px` em size, in floating-point pixels, each
// glyph made `widen` pixels wider.
double measure_font_width(const FontFace& f,
                          std::string_view s,
                          double px,
                          bool pgothic = false,
                          int widen = 0);

// Rounded advance width and line height (ascent - descent) of `s` at `px`.
void measure_font_box(const FontFace& f,
                      std::string_view s,
                      double px,
                      int& width,
                      int& height,
                      bool pgothic = false,
                      int widen = 0);

// Rasterise `codepoint` at `pixel` em size from raw font bytes (sfnt or WOFF)
// through a fresh FontFace, setting *gw/*gh and *ink (non-zero coverage count).
bool smoke_test_font(const std::string& in,
                     int codepoint,
                     double pixel,
                     int* gw,
                     int* gh,
                     int* ink);

// Lay out `s` left-to-right from (penX, baseY) at `px` em size, invoking
// `on_glyph(cov, gw, gh, ox, oy)` for each rasterised glyph bitmap. `widen`
// makes each that many pixels wider, and the pen move on by as much
// (FreeType's FT_Bitmap_Embolden).
template <class OnGlyph>
void layout_font_glyphs(const FontFace& f,
                        std::string_view s,
                        double px,
                        double penX,
                        double baseY,
                        OnGlyph&& on_glyph,
                        bool pgothic = false,
                        int widen = 0) {
  std::vector<uint8_t> wide;
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(px));
  const auto* bytes = reinterpret_cast<const unsigned char*>(s.data());
  const size_t n = s.size();
  const int by = static_cast<int>(::lround(baseY));
  int prev = 0;
  for (size_t i = 0; i < n;) {
    const uint32_t cp = utf8_next(bytes, n, i);
    if (prev)
      penX += scale * stbtt_GetCodepointKernAdvance(&f.info, prev,
                                                    static_cast<int>(cp));
    const GlyphPlace place = glyph_place(f, cp, scale, px, pgothic);
    const CachedGlyph& g = rasterize_glyph(f, cp, place.scale_x, scale);
    if (!g.cov.empty()) {
      const int ox = static_cast<int>(::lround(penX + place.shift)) + g.xoff;
      const int oy = by + g.yoff;
      if (widen > 0) {
        const int w = g.w + widen;
        wide.assign(static_cast<size_t>(w) * g.h, 0);
        for (int y = 0; y < g.h; ++y) {
          for (int x = 0; x < w; ++x) {
            int sum = 0;
            for (int from = std::max(0, x - widen);
                 from <= std::min(x, g.w - 1); ++from)
              sum += g.cov[static_cast<size_t>(y) * g.w + from];
            wide[static_cast<size_t>(y) * w + x] =
                static_cast<uint8_t>(std::min(sum, 255));
          }
        }
        on_glyph(wide.data(), w, g.h, ox, oy);
      } else {
        on_glyph(g.cov.data(), g.w, g.h, ox, oy);
      }
    }
    penX += place.advance + widen;
    prev = static_cast<int>(cp);
  }
}

// Blend a glyph coverage bitmap (`cov`, gw x gh, 8-bit alpha) at (ox, oy)
// clipped to [0, dst_w) x [0, dst_h). `dilate` > 0 applies a max filter of
// that radius for outlines; `slant` shears rows horizontally about
// `baseline_y` for synthetic italic. Invokes `blend_pixel(tx, ty, m)` for each
// non-zero coverage pixel.
template <class BlendPixel>
void blit_glyph_coverage(const uint8_t* cov,
                         int gw,
                         int gh,
                         int ox,
                         int oy,
                         int baseline_y,
                         int dilate,
                         double slant,
                         int dst_w,
                         int dst_h,
                         BlendPixel&& blend_pixel) {
  for (int j = -dilate; j < gh + dilate; ++j) {
    const int ty = oy + j;
    if (ty < 0 || ty >= dst_h)
      continue;
    const int shear =
        slant != 0.0 ? static_cast<int>(::lround(slant * (baseline_y - ty)))
                     : 0;
    for (int i = -dilate; i < gw + dilate; ++i) {
      int m = 0;
      if (dilate <= 0) {
        m = cov[j * gw + i];
      } else {
        for (int dy = -dilate; dy <= dilate && m < 255; ++dy) {
          const int sy = j + dy;
          if (sy < 0 || sy >= gh)
            continue;
          for (int dx = -dilate; dx <= dilate; ++dx) {
            const int sx = i + dx;
            if (sx < 0 || sx >= gw)
              continue;
            if (cov[sy * gw + sx] > m)
              m = cov[sy * gw + sx];
          }
        }
      }
      if (m <= 0)
        continue;
      const int tx = ox + i + shear;
      if (tx < 0 || tx >= dst_w)
        continue;
      blend_pixel(tx, ty, m);
    }
  }
}

#endif  // !defined(WIO_TERMINAL)

}  // namespace rgss
