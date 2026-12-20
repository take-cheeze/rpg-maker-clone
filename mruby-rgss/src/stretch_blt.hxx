// STRETCH_FAST: the pixel loop of Bitmap#stretch_blt onto a bitmap that holds
// direct pixels, free of mruby so scripts and CTest can run it on the host
// (mruby-rgss/host_test/stretch_blt_test.cxx compares it with the plain
// per-pixel loop). It draws what bmp_read, bmp_put and blend_over draw, per
// pixel.
#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <initializer_list>

namespace rgss {
namespace stretch {

// Four bytes as one word. A strict-alignment CPU (the V99's CK803) cannot take
// a byte pointer for a word one, so std::memcpy is a library call there; the
// pixel buffers are aligned in practice, and then this is one load or store.
__attribute__((always_inline)) inline uint32_t load32(const uint8_t* p) {
  uint32_t v;
  if ((reinterpret_cast<uintptr_t>(p) & 3) == 0)
    std::memcpy(&v, __builtin_assume_aligned(p, 4), 4);
  else
    std::memcpy(&v, p, 4);
  return v;
}
__attribute__((always_inline)) inline void store32(uint8_t* p, uint32_t v) {
  if ((reinterpret_cast<uintptr_t>(p) & 3) == 0)
    std::memcpy(__builtin_assume_aligned(p, 4), &v, 4);
  else
    std::memcpy(p, &v, 4);
}

// PIXEL_OVER: one source pixel (B, G, R, A bytes, A = 255 for a 3-byte
// format) drawn at `alpha` onto the destination's bytes: bmp_put at full
// alpha, blend_over below it, without their per-pixel checks and doubles.
// The destination holds direct pixels (`bpp` 3 or 4).
__attribute__((always_inline)) inline void over_px(uint8_t* d,
                                                   unsigned bpp,
                                                   const uint8_t* s,
                                                   int alpha) {
  if (alpha >= 255) {
    d[0] = s[0];
    d[1] = s[1];
    d[2] = s[2];
    if (bpp >= 4)
      d[3] = 255;
    return;
  }
  const int dw = (bpp >= 4 ? d[3] : 255) * (255 - alpha) / 255;
  const int out_a = alpha + dw;
  if (out_a <= 0)
    return;
  for (int c = 0; c < 3; ++c)
    d[c] = static_cast<uint8_t>((s[c] * alpha + d[c] * dw) / out_a);
  if (bpp >= 4)
    d[3] = static_cast<uint8_t>(out_a);
}

// over_px onto a 4-byte destination for 0 < alpha < 255, `p` the source pixel
// as a little-endian word (B in the low byte).
__attribute__((always_inline)) inline void blend_word(uint8_t* d,
                                                      uint32_t p,
                                                      uint32_t alpha) {
  uint32_t under = load32(d);
  const uint32_t da = under >> 24;
  if (da == 0) {
    // Nothing beneath: the weights reduce to the source colour at `alpha`.
    under = (p & 0x00FFFFFF) | (alpha << 24);
  } else if (da == 255) {
    // out_a is 255. Red and blue share the multiplies: a channel's sum is at
    // most 255 * 255, so (x + 1 + (x >> 8)) >> 8 is x / 255 and no half
    // carries into the other.
    const uint32_t inv = 255 - alpha;
    uint32_t rb = (p & 0x00FF00FF) * alpha + (under & 0x00FF00FF) * inv;
    rb = ((rb + 0x00010001 + ((rb >> 8) & 0x00FF00FF)) >> 8) & 0x00FF00FF;
    uint32_t g = ((p >> 8) & 0xFF) * alpha + ((under >> 8) & 0xFF) * inv;
    g = (g + 1 + (g >> 8)) >> 8;
    under = rb | (g << 8) | 0xFF000000;
  } else {
    uint8_t s[4];
    store32(s, p);
    over_px(d, 4, s, static_cast<int>(alpha));
    return;
  }
  store32(d, under);
}

// A bitmap's pixels: `px` rows of `width` pixels of `bpp` bytes. A source with
// a `pal` holds one index per pixel into its 256 B, G, R, A entries.
struct Source {
  const uint8_t* px;
  const uint8_t* pal;
  int32_t width, height;
  unsigned bpp;  // of a direct source
};
struct Target {
  uint8_t* px;
  int32_t width, height;
  unsigned bpp;
};

// Whether stretch_direct takes these arguments.
template <class T>
bool fits(std::initializer_list<T> values) {
  for (const T v : values)
    if (v < INT16_MIN || v > INT16_MAX)
      return false;
  return true;
}

// How a row's source column moves per destination pixel.
enum Step { kOne, kUp, kAny };

// The source pixel in column `col` of `row` as a word, and the alpha it is
// drawn at, which is also ANDed into `all`.
template <bool Indexed>
__attribute__((always_inline)) inline void load_px(const uint8_t* row,
                                                   const uint8_t* words,
                                                   int32_t col,
                                                   uint32_t opacity,
                                                   uint32_t& p,
                                                   uint32_t& alpha,
                                                   uint32_t& all) {
  const size_t at = Indexed ? row[col] : static_cast<size_t>(col);
  p = load32(words + at * 4);
  alpha = p >> 24;
  // Most alphas are 0 or 255, which need no division.
  if (opacity < 255 && alpha != 0)
    alpha = alpha == 255 ? opacity : alpha * opacity / 255;
  all &= alpha;
}

// One row of `n` pixels onto 4-byte pixels. `row` is the source row, `words`
// the 4-byte pixels its columns index (the palette, or `row` itself), the
// column starting at `q` and advancing as stretch_direct says. True when every
// pixel was opaque, so the row written does not depend on what was there.
template <bool Indexed, Step S>
__attribute__((always_inline)) inline bool row_4(uint8_t* d,
                                                 const uint8_t* row,
                                                 const uint8_t* words,
                                                 int32_t n,
                                                 int32_t q,
                                                 int32_t rem,
                                                 int32_t step_q,
                                                 int32_t step_r,
                                                 int32_t width,
                                                 uint32_t opacity) {
  uint32_t all = 255;
  uint32_t p = 0, alpha = 0;
  if (S == kUp)
    load_px<Indexed>(row, words, q, opacity, p, alpha, all);
  for (int32_t i = 0; i < n; ++i, d += 4) {
    if (S != kUp)
      load_px<Indexed>(row, words, q, opacity, p, alpha, all);
    if (alpha == 255) {
      const uint32_t out = p | 0xFF000000;
      store32(d, out);
    } else if (alpha != 0) {
      blend_word(d, p, alpha);
    }
    if (S == kOne) {
      ++q;
    } else {
      rem += step_r;
      if (S == kUp) {
        // step_q is 0: the column moves by one, or holds.
        if (rem >= width) {
          rem -= width;
          if (i + 1 < n)
            load_px<Indexed>(row, words, ++q, opacity, p, alpha, all);
        }
      } else {
        q += step_q;
        if (rem >= width) {
          ++q;
          rem -= width;
        }
      }
    }
  }
  return all == 255;
}

// The rows of the `dw` x `dh` rect at (`dx`, `dy`), scaled from the `sw` x
// `sh` rect at (`sx`, `sy`) of `src` with nearest-neighbour sampling, that land
// on rows [y_off, y_off + dst.height) of a picture `dst_h` rows tall, at
// `opacity` 0..255. `dw`, `dh`, `sw` and `sh` are positive, and every argument
// fits an int16_t (fits below), so no product overflows: 64-bit arithmetic
// would make each division a libgcc call on the Wio. Inlined into its caller,
// which the Wio keeps in internal flash.
__attribute__((always_inline)) inline void stretch_direct(const Target& dst,
                                                          int32_t dst_h,
                                                          int32_t y_off,
                                                          const Source& src,
                                                          int32_t dx,
                                                          int32_t dy,
                                                          int32_t dw,
                                                          int32_t dh,
                                                          int32_t sx,
                                                          int32_t sy,
                                                          int32_t sw,
                                                          int32_t sh,
                                                          int opacity) {
  // The rows that land in the window. It is one scanline when a sprite draws
  // a deferred picture, so the rest of a tall rect must cost nothing.
  const int32_t j0 = std::max(std::max<int32_t>(0, -dy), y_off - dy);
  const int32_t j1 =
      std::min(std::min(dh, dst_h - dy), y_off + dst.height - dy);
  if (j0 >= j1)
    return;
  // The columns that land in dst and read inside the source: the source column
  // only grows with i, so they are one run.
  int32_t i0 = std::max<int32_t>(0, -dx);
  int32_t i1 = std::min(dw, dst.width - dx);
  const auto in_src = [&](int32_t i) {
    const int32_t col = sx + i * sw / dw;
    return col >= 0 && col < src.width;
  };
  while (i0 < i1 && !in_src(i0))
    ++i0;
  while (i1 > i0 && !in_src(i1 - 1))
    --i1;
  if (i0 >= i1)
    return;
  const int32_t n = i1 - i0;
  const int32_t step_q = sw / dw, step_r = sw % dw;
  // column = sx + i * sw / dw, stepped rather than divided per pixel.
  const int32_t q0 = sx + i0 * sw / dw, rem0 = i0 * sw % dw;
  const unsigned bpp = dst.bpp;
  const unsigned src_bpp = src.pal ? 1 : src.bpp;
  const bool words = bpp == 4 && (src.pal || src.bpp == 4);
  // A stretch of a bitmap onto itself reads pixels it has just written, so it
  // may neither hold a loaded pixel (kUp) nor repeat a row.
  const bool apart = src.px != dst.px;
  const uint8_t* last = nullptr;  // an all-opaque row just drawn
  int32_t last_sy = 0;
  for (int32_t j = j0; j < j1; ++j) {
    const int32_t y = dy + j - y_off;
    const int32_t row_y = sy + j * sh / dh;
    if (row_y < 0 || row_y >= src.height)
      continue;
    uint8_t* d = dst.px + (static_cast<size_t>(y) * dst.width + dx + i0) * bpp;
    const uint8_t* row =
        src.px + static_cast<size_t>(row_y) * src.width * src_bpp;
    if (words) {
      if (last && row_y == last_sy) {
        std::memcpy(d, last, static_cast<size_t>(n) * 4);
        last = d;
        continue;
      }
      bool opaque;
#define RGSS_STRETCH_ROW(indexed, step)                                      \
  row_4<indexed, step>(d, row, indexed ? src.pal : row, n, q0, rem0, step_q, \
                       step_r, dw, static_cast<uint32_t>(opacity))
      // The palette sources (window skins, pictures) get their own loop for
      // each way the column moves; copies of canvases share one.
      if (!src.pal)
        opaque = RGSS_STRETCH_ROW(false, kAny);
      else if (sw == dw)
        opaque = RGSS_STRETCH_ROW(true, kOne);
      else if (step_q == 0)
        opaque = RGSS_STRETCH_ROW(true, kUp);
      else
        opaque = RGSS_STRETCH_ROW(true, kAny);
#undef RGSS_STRETCH_ROW
      last = opaque && apart ? d : nullptr;
      last_sy = row_y;
      continue;
    }
    // A 3-byte source or destination.
    int32_t q = q0, rem = rem0;
    for (int32_t i = 0; i < n; ++i, d += bpp) {
      const uint8_t* p = src.pal ? src.pal + row[q] * 4u
                                 : row + static_cast<size_t>(q) * src_bpp;
      const int alpha = (src.pal || src_bpp >= 4 ? p[3] : 255) * opacity / 255;
      if (alpha > 0)
        over_px(d, bpp, p, alpha);
      q += step_q;
      rem += step_r;
      if (rem >= dw) {
        ++q;
        rem -= dw;
      }
    }
  }
}

}  // namespace stretch
}  // namespace rgss
