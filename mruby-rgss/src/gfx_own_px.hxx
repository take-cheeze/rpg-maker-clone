// LVGL_PIXELS: the pixel arithmetic of LVGL 9.5's software renderer that the
// own compositor (gfx_own.cxx) draws with, so its pictures are the ones LVGL
// drew: the image blends of lv_draw_sw_blend_to_rgb565.c and
// lv_draw_sw_blend_to_argb8888.c (normal, additive and subtractive, without
// masks), the colour mixes of lv_color.c and lv_color_op.c, lv_trigo_sin, the
// transformed area of lv_draw_image.c / lv_area.c and the bilinear sampling of
// lv_draw_sw_transform.c for RGB888 and ARGB8888 sources.
//
// Derived from LVGL (https://github.com/lvgl/lvgl), MIT License:
// Copyright (c) 2021 LVGL Kft
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to
// deal in the Software without restriction, including without limitation the
// rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
// sell copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
// FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
// IN THE SOFTWARE.
#pragma once

#include "gfx.hxx"
#include "word_px.hxx"

#include <algorithm>
#include <cstdint>
#include <cstring>

namespace rgss {
namespace gfx {
namespace px {

// LV_OPA_MIN / LV_OPA_MAX: at most MIN draws nothing, at least MAX covers.
constexpr uint8_t kOpaMin = 2;
constexpr uint8_t kOpaMax = 253;

// lv_color32_t: B, G, R, A in memory, a Bitmap's ARGB8888 layout.
struct C32 {
  uint8_t b, g, r, a;
};

inline bool eq(C32 x, C32 y) {
  return x.b == y.b && x.g == y.g && x.r == y.r && x.a == y.a;
}

// LV_OPA_MIX2.
inline uint8_t mix2(uint8_t a, uint8_t b) {
  return static_cast<uint8_t>((int32_t{a} * b) >> 8);
}

inline uint8_t udiv255(uint32_t x) {
  return static_cast<uint8_t>((x * 0x8081U) >> 0x17);
}

// lv_color_24_16_mix: B, G, R bytes over an RGB565 pixel at `mix`.
inline uint16_t mix24_16(const uint8_t* c1, uint16_t c2, uint8_t mix) {
  if (mix == 0)
    return c2;
  if (mix == 255)
    return static_cast<uint16_t>(((c1[2] & 0xF8) << 8) + ((c1[1] & 0xFC) << 3) +
                                 ((c1[0] & 0xF8) >> 3));
  const uint8_t inv = 255 - mix;
  return static_cast<uint16_t>(
      ((((c1[2] >> 3) * mix + ((c2 >> 11) & 0x1F) * inv) << 3) & 0xF800) +
      ((((c1[1] >> 2) * mix + ((c2 >> 5) & 0x3F) * inv) >> 3) & 0x07E0) +
      (((c1[0] >> 3) * mix + (c2 & 0x1F) * inv) >> 8));
}

// lv_color_16_16_mix.
inline uint16_t mix16(uint16_t c1, uint16_t c2, uint8_t mix) {
  if (mix == 255)
    return c1;
  if (mix == 0)
    return c2;
  if (c1 == c2)
    return c1;
  const uint32_t m = (uint32_t{mix} + 4) >> 3;
  const uint32_t bg = (c2 | (uint32_t{c2} << 16)) & 0x7E0F81F;
  const uint32_t fg = (c1 | (uint32_t{c1} << 16)) & 0x7E0F81F;
  const uint32_t res = ((((fg - bg) * m) >> 5) + bg) & 0x7E0F81F;
  return static_cast<uint16_t>((res >> 16) | res);
}

// lv_color_mix32.
inline C32 mix32(C32 fg, C32 bg) {
  if (fg.a >= kOpaMax) {
    fg.a = bg.a;
    return fg;
  }
  if (fg.a <= kOpaMin)
    return bg;
  const uint32_t a = fg.a, ia = 255 - fg.a;
  bg.r = udiv255(fg.r * a + bg.r * ia);
  bg.g = udiv255(fg.g * a + bg.g * ia);
  bg.b = udiv255(fg.b * a + bg.b * ia);
  return bg;
}

// lv_color_32_32_mix (its cache only remembers results).
inline C32 mix32_32(C32 fg, C32 bg) {
  if (fg.a >= kOpaMax || bg.a <= kOpaMin)
    return fg;
  if (fg.a <= kOpaMin)
    return bg;
  if (bg.a == 255)
    return mix32(fg, bg);
  const uint8_t res_a = 255 - mix2(255 - fg.a, 255 - bg.a);
  fg.a = static_cast<uint8_t>((uint32_t{fg.a} * 255) / res_a);
  C32 res = mix32(fg, bg);
  res.a = res_a;
  return res;
}

// One 8-bit channel of the two blends RGSS does not have (the Maniac Patch's
// pictures): `d` lies below `s`.
inline uint8_t blend_channel(Blend mode, int32_t d, int32_t s) {
  if (mode == Blend::kMultiply || d < 128)
    return static_cast<uint8_t>(
        (d * s * (mode == Blend::kMultiply ? 1 : 2) + 127) / 255);
  return static_cast<uint8_t>(255 - (2 * (255 - d) * (255 - s) + 127) / 255);
}

// The add / subtract of lv_draw_sw_blend_to_rgb565.c's rgb888 and argb8888
// image blends: the source's top bits onto the RGB565 channels.
inline uint16_t blend16(Blend mode, uint16_t d, const uint8_t* s) {
  const int32_t dr = (d >> 11) & 0x1F, dg = (d >> 5) & 0x3F, db = d & 0x1F;
  const int32_t sr = s[2] >> 3, sg = s[1] >> 2, sb = s[0] >> 3;
  if (mode == Blend::kAdd)
    return static_cast<uint16_t>((std::min<int32_t>(dr + sr, 31) << 11) +
                                 (std::min<int32_t>(dg + sg, 63) << 5) +
                                 std::min<int32_t>(db + sb, 31));
  if (mode != Blend::kSubtract)
    return static_cast<uint16_t>(
        ((blend_channel(mode, (dr << 3) | (dr >> 2), s[2]) >> 3) << 11) |
        ((blend_channel(mode, (dg << 2) | (dg >> 4), s[1]) >> 2) << 5) |
        (blend_channel(mode, (db << 3) | (db >> 2), s[0]) >> 3));
  return static_cast<uint16_t>((std::max<int32_t>(dr - sr, 0) << 11) +
                               (std::max<int32_t>(dg - sg, 0) << 5) +
                               std::max<int32_t>(db - sb, 0));
}

// blend_non_normal_pixel of lv_draw_sw_blend_to_argb8888.c.
inline C32 blend32(Blend mode, C32 d, C32 s) {
  C32 res;
  if (mode == Blend::kAdd) {
    res.r = static_cast<uint8_t>(std::min(d.r + s.r, 255));
    res.g = static_cast<uint8_t>(std::min(d.g + s.g, 255));
    res.b = static_cast<uint8_t>(std::min(d.b + s.b, 255));
  } else if (mode != Blend::kSubtract) {
    res.r = blend_channel(mode, d.r, s.r);
    res.g = blend_channel(mode, d.g, s.g);
    res.b = blend_channel(mode, d.b, s.b);
  } else {
    res.r = static_cast<uint8_t>(std::max(d.r - s.r, 0));
    res.g = static_cast<uint8_t>(std::max(d.g - s.g, 0));
    res.b = static_cast<uint8_t>(std::max(d.b - s.b, 0));
  }
  res.a = s.a;
  return mix32_32(res, d);
}

// The blends of Ren'Py's compositor, which weigh the picture's colour by its
// alpha first. One channel, `d` below `s`: kShare hides `d` by the part of the
// alpha that is not added.
inline uint8_t weighed_channel(Blend mode,
                               uint8_t share,
                               uint32_t d,
                               uint32_t s,
                               uint32_t a) {
  if (mode == Blend::kMin)
    return static_cast<uint8_t>(std::min<uint32_t>(d, udiv255(s * a + 127)));
  if (mode == Blend::kMax)
    return static_cast<uint8_t>(std::max<uint32_t>(d, udiv255(s * a + 127)));
  const uint32_t keep = 255 * 255 - a * (255 - share);
  return static_cast<uint8_t>(
      std::min<uint32_t>((d * keep + s * a * 255 + 32512) / 65025, 255));
}

inline bool weighed(Blend mode) {
  return mode >= Blend::kShare;
}

inline uint16_t weighed16(Blend mode,
                          uint8_t share,
                          uint16_t d,
                          const uint8_t* s,
                          uint32_t a) {
  if (a == 0)
    return d;
  const uint32_t dr = (d >> 11) & 0x1F, dg = (d >> 5) & 0x3F, db = d & 0x1F;
  return static_cast<uint16_t>(
      ((weighed_channel(mode, share, (dr << 3) | (dr >> 2), s[2], a) >> 3)
       << 11) |
      ((weighed_channel(mode, share, (dg << 2) | (dg >> 4), s[1], a) >> 2)
       << 5) |
      (weighed_channel(mode, share, (db << 3) | (db >> 2), s[0], a) >> 3));
}

inline C32 weighed32(Blend mode, uint8_t share, C32 d, C32 s) {
  if (s.a == 0)
    return d;
  if (d.a == 255) {
    d.r = weighed_channel(mode, share, d.r, s.r, s.a);
    d.g = weighed_channel(mode, share, d.g, s.g, s.a);
    d.b = weighed_channel(mode, share, d.b, s.b, s.a);
    return d;
  }
  // Nothing to be darker than, or lighter: the picture itself. What is added
  // to a clear pixel shows only by the share that covers.
  if (mode != Blend::kShare)
    return d.a == 0 ? (mode == Blend::kMin ? d : s) : mix32_32(s, d);
  const uint32_t cover = udiv255(s.a * (255U - share) + 127);
  const uint32_t under = udiv255(d.a * (255U - cover) + 127);
  const uint32_t a = cover + under;
  if (a == 0)
    return d;
  const auto channel = [&](uint32_t dc, uint32_t sc) {
    return static_cast<uint8_t>(
        std::min<uint32_t>((dc * under + sc * s.a + a / 2) / a, 255));
  };
  return C32{channel(d.b, s.b), channel(d.g, s.g), channel(d.r, s.r),
             static_cast<uint8_t>(a)};
}

// BLEND_WORDS: mix24_16 on a whole source pixel loaded as one word (B, G, R
// in bits 0-23). Red and blue share one multiply: each channel's
// s * mix + d * inv is below 2^13, so the halves never carry into each
// other, and the shifts pick the same bits mix24_16's masks keep.
__attribute__((always_inline)) inline uint16_t to565(uint32_t p) {
  return static_cast<uint16_t>(((p >> 8) & 0xF800) | ((p >> 5) & 0x07E0) |
                               ((p >> 3) & 0x001F));
}

__attribute__((always_inline)) inline uint16_t mix_word_565(uint32_t p,
                                                            uint16_t c2,
                                                            uint32_t mix) {
  const uint32_t inv = 255 - mix;
  const uint32_t rb = ((p >> 3) & 0x1F0000) | ((p >> 3) & 0x1F);
  const uint32_t drb = ((uint32_t{c2} << 5) & 0x1F0000) | (c2 & 0x1F);
  const uint32_t x = rb * mix + drb * inv;
  const uint32_t g = ((p >> 10) & 0x3F) * mix + ((c2 >> 5) & 0x3F) * inv;
  return static_cast<uint16_t>(((x >> 24) << 11) | ((g >> 8) << 5) |
                               ((x >> 8) & 0xFF));
}

// One source pixel at `mix` over `c2`, as mix24_16 gives it.
__attribute__((always_inline)) inline uint16_t over_565(uint32_t p,
                                                        uint16_t c2,
                                                        uint32_t mix) {
  if (mix == 0)
    return c2;
  if (mix == 255)
    return to565(p);
  return mix_word_565(p, c2, mix);
}

// `n` RGB565 pixels under one source pixel at `mix`, as over_565 gives each:
// every channel's sum is below 2^16, so eight pixels go at a time.
inline void fill_over_565(uint16_t* d, int32_t n, uint32_t p, uint32_t mix) {
  if (mix == 0)
    return;
  if (mix == 255) {
    std::fill_n(d, n, to565(p));
    return;
  }
  typedef uint16_t V8 __attribute__((vector_size(16)));
  const uint16_t inv = static_cast<uint16_t>(255 - mix);
  const uint16_t r = static_cast<uint16_t>(((p >> 19) & 0x1F) * mix);
  const uint16_t g = static_cast<uint16_t>(((p >> 10) & 0x3F) * mix);
  const uint16_t b = static_cast<uint16_t>(((p >> 3) & 0x1F) * mix);
  for (; n >= 8; n -= 8, d += 8) {
    V8 v;
    std::memcpy(&v, d, sizeof v);
    const V8 vr = ((v >> 11) * inv + r) >> 8;
    const V8 vg = (((v >> 5) & 0x3F) * inv + g) >> 8;
    const V8 vb = ((v & 0x1F) * inv + b) >> 8;
    v = (vr << 11) | (vg << 5) | vb;
    std::memcpy(d, &v, sizeof v);
  }
  for (; n > 0; --n, ++d)
    *d = mix_word_565(p, *d, mix);
}

// One row of `n` pixels of `f` (RGB888 or ARGB8888) at `opa` over RGB565 or
// ARGB8888 pixels: lv_draw_sw_blend_image_to_rgb565 / _to_argb8888 with no
// mask.
inline void row_to_565(uint16_t* d,
                       const uint8_t* s,
                       int32_t n,
                       PixelFormat f,
                       uint8_t opa,
                       Blend mode,
                       uint8_t share = 0) {
  if (mode == Blend::kNormal) {
    if (f == kPixelARGB8888) {
      if (opa >= kOpaMax) {
        for (int32_t i = 0; i < n; ++i, s += 4) {
          const uint32_t p = load32(s);
          d[i] = over_565(p, d[i], p >> 24);
        }
      } else {
        for (int32_t i = 0; i < n; ++i, s += 4) {
          const uint32_t p = load32(s);
          d[i] = over_565(p, d[i], mix2(static_cast<uint8_t>(p >> 24), opa));
        }
      }
    } else if (opa >= kOpaMax) {
      for (int32_t i = 0; i < n; ++i, s += 3)
        d[i] = static_cast<uint16_t>(
            ((s[2] & 0xF8) << 8) + ((s[1] & 0xFC) << 3) + ((s[0] & 0xF8) >> 3));
    } else {
      for (int32_t i = 0; i < n; ++i, s += 3) {
        const uint32_t p =
            s[0] | (uint32_t{s[1]} << 8) | (uint32_t{s[2]} << 16);
        d[i] = over_565(p, d[i], opa);
      }
    }
    return;
  }
  if (weighed(mode)) {
    const int32_t bpp = f == kPixelARGB8888 ? 4 : 3;
    for (int32_t i = 0; i < n; ++i, s += bpp)
      d[i] = weighed16(mode, share, d[i], s,
                       bpp == 3         ? opa
                       : opa >= kOpaMax ? s[3]
                                        : mix2(opa, s[3]));
    return;
  }
  if (f == kPixelARGB8888) {
    for (int32_t i = 0; i < n; ++i, s += 4)
      d[i] = mix16(blend16(mode, d[i], s), d[i],
                   opa >= kOpaMax ? s[3] : mix2(opa, s[3]));
  } else {
    for (int32_t i = 0; i < n; ++i, s += 3)
      d[i] = mix16(blend16(mode, d[i], s), d[i], opa);
  }
}

inline void row_to_8888(C32* d,
                        const uint8_t* s,
                        int32_t n,
                        PixelFormat f,
                        uint8_t opa,
                        Blend mode,
                        uint8_t share = 0) {
  if (weighed(mode)) {
    const int32_t bpp = f == kPixelARGB8888 ? 4 : 3;
    for (int32_t i = 0; i < n; ++i, s += bpp) {
      const uint8_t a = bpp == 3         ? opa
                        : opa >= kOpaMax ? s[3]
                                         : mix2(opa, s[3]);
      d[i] = weighed32(mode, share, d[i], C32{s[0], s[1], s[2], a});
    }
    return;
  }
  if (f == kPixelARGB8888) {
    for (int32_t i = 0; i < n; ++i, s += 4) {
      C32 c{s[0], s[1], s[2], s[3]};
      if (mode == Blend::kNormal) {
        if (opa < kOpaMax)
          c.a = mix2(c.a, opa);
        d[i] = mix32_32(c, d[i]);
      } else {
        c.a = mix2(c.a, opa);
        d[i] = blend32(mode, d[i], c);
      }
    }
    return;
  }
  for (int32_t i = 0; i < n; ++i, s += 3) {
    const C32 c{s[0], s[1], s[2],
                opa >= kOpaMax && mode == Blend::kNormal ? uint8_t{0xff} : opa};
    if (mode != Blend::kNormal)
      d[i] = blend32(mode, d[i], c);
    else if (opa >= kOpaMax)
      d[i] = c;
    else
      d[i] = mix32_32(c, d[i]);
  }
}

// ---- Transforms -------------------------------------------------------------

constexpr int32_t kTrigoShift = 15;

// lv_trigo_sin: 1 << 15 is 1.0.
inline int32_t trigo_sin(int16_t angle) {
  static const uint16_t kTable[] = {
      0,     572,   1144,  1715,  2286,  2856,  3425,  3993,  4560,  5126,
      5690,  6252,  6813,  7371,  7927,  8481,  9032,  9580,  10126, 10668,
      11207, 11743, 12275, 12803, 13328, 13848, 14365, 14876, 15384, 15886,
      16384, 16877, 17364, 17847, 18324, 18795, 19261, 19720, 20174, 20622,
      21063, 21498, 21926, 22348, 22763, 23170, 23571, 23965, 24351, 24730,
      25102, 25466, 25822, 26170, 26510, 26842, 27166, 27482, 27789, 28088,
      28378, 28660, 28932, 29197, 29452, 29698, 29935, 30163, 30382, 30592,
      30792, 30983, 31164, 31336, 31499, 31651, 31795, 31928, 32052, 32166,
      32270, 32365, 32449, 32524, 32588, 32643, 32688, 32723, 32748, 32763,
      32768};
  int32_t a = angle;
  while (a < 0)
    a += 360;
  while (a >= 360)
    a -= 360;
  int32_t ret;
  if (a < 90)
    ret = kTable[a];
  else if (a < 180)
    ret = kTable[180 - a];
  else if (a < 270)
    ret = -kTable[a - 180];
  else
    ret = -kTable[360 - a];
  if (ret == 32767)
    return 32768;
  if (ret == -32767)
    return -32768;
  return ret;
}

// The sine and cosine of `tenths` of a degree, interpolated and scaled to
// 1 << 10, as lv_point_array_transform and lv_draw_sw_transform take them.
inline void sin_cos(int32_t tenths, int32_t& sinma, int32_t& cosma) {
  const int32_t low = tenths / 10;
  const int32_t high = low + 1;
  const int32_t rem = tenths - low * 10;
  const int32_t s1 = trigo_sin(static_cast<int16_t>(low));
  const int32_t s2 = trigo_sin(static_cast<int16_t>(high));
  const int32_t c1 = trigo_sin(static_cast<int16_t>(low + 90));
  const int32_t c2 = trigo_sin(static_cast<int16_t>(high + 90));
  sinma = ((s1 * (10 - rem) + s2 * rem) / 10) >> (kTrigoShift - 10);
  cosma = ((c1 * (10 - rem) + c2 * rem) / 10) >> (kTrigoShift - 10);
}

struct Xform {
  int32_t rotation;  // tenths, 0..3599
  int32_t scale_x, scale_y;
  int32_t pivot_x, pivot_y;  // from the picture's origin
  bool none() const {
    return rotation == 0 && scale_x == kScaleOne && scale_y == kScaleOne;
  }
};

// lv_point_transform with zoom_first.
inline void point_transform(int32_t& x, int32_t& y, const Xform& t) {
  if (t.none())
    return;
  x -= t.pivot_x;
  y -= t.pivot_y;
  if (t.rotation == 0) {
    x = ((x * t.scale_x) >> 8) + t.pivot_x;
    y = ((y * t.scale_y) >> 8) + t.pivot_y;
    return;
  }
  int32_t angle = t.rotation;
  if (angle > 3600)
    angle -= 3600;
  if (angle < 0)
    angle += 3600;
  int32_t sinma, cosma;
  sin_cos(angle, sinma, cosma);
  if (t.scale_x == kScaleOne && t.scale_y == kScaleOne) {
    const int32_t nx = ((cosma * x - sinma * y) >> 10) + t.pivot_x;
    y = ((sinma * x + cosma * y) >> 10) + t.pivot_y;
    x = nx;
    return;
  }
  x *= t.scale_x;
  y *= t.scale_y;
  const int32_t nx = ((cosma * x - sinma * y) >> 18) + t.pivot_x;
  y = ((sinma * x + cosma * y) >> 18) + t.pivot_y;
  x = nx;
}

// lv_image_buf_get_transformed_area, relative to the picture's origin.
inline void transformed_area(int32_t w,
                             int32_t h,
                             const Xform& t,
                             int32_t& x1,
                             int32_t& y1,
                             int32_t& x2,
                             int32_t& y2) {
  if (t.none()) {
    x1 = 0;
    y1 = 0;
    x2 = w - 1;
    y2 = h - 1;
    return;
  }
  int32_t px[4] = {0, w, 0, w};
  int32_t py[4] = {0, 0, h, h};
  for (int i = 0; i < 4; ++i)
    point_transform(px[i], py[i], t);
  x1 = std::min(std::min(px[0], px[1]), std::min(px[2], px[3]));
  x2 = std::max(std::max(px[0], px[1]), std::max(px[2], px[3])) - 1;
  y1 = std::min(std::min(py[0], py[1]), std::min(py[2], py[3]));
  y2 = std::max(std::max(py[0], py[1]), std::max(py[2], py[3])) - 1;
}

// transform_point_upscaled: the source point of a destination pixel, in 1/256.
struct Sampler {
  int32_t angle, scale_x, scale_y, pivot_x, pivot_y, sinma, cosma;
  explicit Sampler(const Xform& t)
      : angle(-t.rotation),
        scale_x(t.scale_x),
        scale_y(t.scale_y),
        pivot_x(t.pivot_x),
        pivot_y(t.pivot_y) {
    sin_cos(angle, sinma, cosma);
  }
  void at(int32_t xin, int32_t yin, int32_t& xout, int32_t& yout) const {
    if (angle == 0 && scale_x == kScaleOne && scale_y == kScaleOne) {
      xout = xin * 256;
      yout = yin * 256;
      return;
    }
    xin -= pivot_x;
    yin -= pivot_y;
    if (angle == 0) {
      xout = xin * 256 * 256 / scale_x + pivot_x * 256;
      yout = yin * 256 * 256 / scale_y + pivot_y * 256;
    } else if (scale_x == kScaleOne && scale_y == kScaleOne) {
      xout = ((cosma * xin - sinma * yin) >> 2) + pivot_x * 256;
      yout = ((sinma * xin + cosma * yin) >> 2) + pivot_y * 256;
    } else {
      xout =
          (((cosma * xin - sinma * yin) * 256 / scale_x) >> 2) + pivot_x * 256;
      yout =
          (((sinma * xin + cosma * yin) * 256 / scale_y) >> 2) + pivot_y * 256;
    }
  }
};

// transform_rgb888 / transform_argb8888 with antialiasing: one destination row.
inline void sample_row(const uint8_t* src,
                       int32_t src_w,
                       int32_t src_h,
                       int32_t src_stride,
                       PixelFormat f,
                       int32_t xs_ups0,
                       int32_t ys_ups0,
                       int32_t xs_step,
                       int32_t ys_step,
                       int32_t n,
                       C32* out) {
  const int32_t bpp = f == kPixelARGB8888 ? 4 : 3;
  for (int32_t x = 0; x < n; ++x) {
    const int32_t xs_ups = xs_ups0 + ((xs_step * x) >> 8);
    const int32_t ys_ups = ys_ups0 + ((ys_step * x) >> 8);
    const int32_t xs_int = xs_ups >> 8;
    const int32_t ys_int = ys_ups >> 8;
    if (xs_int < 0 || xs_int >= src_w || ys_int < 0 || ys_int >= src_h) {
      if (bpp == 4)
        out[x] = C32{0, 0, 0, 0};
      else
        out[x].a = 0;
      continue;
    }
    int32_t xs_fract = xs_ups & 0xFF;
    int32_t ys_fract = ys_ups & 0xFF;
    int32_t x_next, y_next;
    if (xs_fract < 0x80) {
      x_next = -1;
      xs_fract = 0x7F - xs_fract;
    } else {
      x_next = 1;
      xs_fract = xs_fract - 0x80;
    }
    if (ys_fract < 0x80) {
      y_next = -1;
      ys_fract = 0x7F - ys_fract;
    } else {
      y_next = 1;
      ys_fract = ys_fract - 0x80;
    }
    const uint8_t* s = src + ys_int * src_stride + xs_int * bpp;
    const bool inside = xs_int + x_next >= 0 && xs_int + x_next <= src_w - 1 &&
                        ys_int + y_next >= 0 && ys_int + y_next <= src_h - 1;
    if (bpp == 3) {
      out[x] = C32{s[0], s[1], s[2], 0xff};
      if (inside) {
        const uint8_t* h = s + x_next * 3;
        const uint8_t* v = s + y_next * src_stride;
        C32 ph{h[0], h[1], h[2], 0xff};
        C32 pv{v[0], v[1], v[2], 0xff};
        if (!eq(out[x], pv)) {
          pv.a = static_cast<uint8_t>(ys_fract);
          out[x] = mix32(pv, out[x]);
        }
        if (!eq(out[x], ph)) {
          ph.a = static_cast<uint8_t>(xs_fract);
          out[x] = mix32(ph, out[x]);
        }
      } else if ((xs_int == 0 && x_next < 0) ||
                 (xs_int == src_w - 1 && x_next > 0)) {
        out[x].a = static_cast<uint8_t>((0xff * (0xFF - xs_fract)) >> 8);
      } else if ((ys_int == 0 && y_next < 0) ||
                 (ys_int == src_h - 1 && y_next > 0)) {
        out[x].a = static_cast<uint8_t>((0xff * (0xFF - ys_fract)) >> 8);
      }
      continue;
    }
    C32 c{s[0], s[1], s[2], s[3]};
    if (inside) {
      const uint8_t* h = s + x_next * 4;
      const uint8_t* v = s + y_next * src_stride;
      C32 ph{h[0], h[1], h[2], h[3]};
      C32 pv{v[0], v[1], v[2], v[3]};
      if (pv.a == 0) {
        c.a = static_cast<uint8_t>((c.a * (0xFF - ys_fract)) >> 8);
      } else if (!eq(c, pv)) {
        if (c.a)
          c.a = static_cast<uint8_t>(
              ((pv.a * ys_fract) + (c.a * (0xFF - ys_fract))) >> 8);
        pv.a = static_cast<uint8_t>(ys_fract);
        c = mix32(pv, c);
      }
      if (ph.a == 0) {
        c.a = static_cast<uint8_t>((c.a * (0xFF - xs_fract)) >> 8);
      } else if (!eq(c, ph)) {
        if (c.a)
          c.a = static_cast<uint8_t>(
              ((ph.a * xs_fract) + (c.a * (0xFF - xs_fract))) >> 8);
        ph.a = static_cast<uint8_t>(xs_fract);
        c = mix32(ph, c);
      }
    } else if ((xs_int == 0 && x_next < 0) ||
               (xs_int == src_w - 1 && x_next > 0)) {
      c.a = static_cast<uint8_t>((c.a * (0x7F - xs_fract)) >> 7);
    } else if ((ys_int == 0 && y_next < 0) ||
               (ys_int == src_h - 1 && y_next > 0)) {
      c.a = static_cast<uint8_t>((c.a * (0x7F - ys_fract)) >> 7);
    }
    out[x] = c;
  }
}

// As transform below, but each pixel is the source one its centre falls in,
// found exactly: a picture zoomed by n has squares of n x n.
inline void transform_nearest(const uint8_t* src,
                              int32_t src_w,
                              int32_t src_h,
                              int32_t src_stride,
                              PixelFormat f,
                              const Xform& t,
                              int32_t x1,
                              int32_t y1,
                              int32_t x2,
                              int32_t y2,
                              C32* out) {
  const int32_t bpp = f == kPixelARGB8888 ? 4 : 3;
  int32_t sinma, cosma;
  sin_cos(-t.rotation, sinma, cosma);
  const auto floor_div = [](int32_t a, int32_t b) {
    return a >= 0 ? a / b : -((-a + b - 1) / b);
  };
  // The centre is counted in half pixels, the sines in 1/1024 and the scale
  // in 1/256.
  const int32_t div_x = 8 * t.scale_x, div_y = 8 * t.scale_y;
  for (int32_t y = y1; y <= y2; ++y) {
    const int32_t dy = 2 * (y - t.pivot_y) + 1;
    const int32_t dx = 2 * (x1 - t.pivot_x) + 1;
    int32_t u = cosma * dx - sinma * dy, v = sinma * dx + cosma * dy;
    for (int32_t x = x1; x <= x2; ++x, u += 2 * cosma, v += 2 * sinma) {
      const int32_t sx = t.pivot_x + floor_div(u, div_x);
      const int32_t sy = t.pivot_y + floor_div(v, div_y);
      if (sx < 0 || sx >= src_w || sy < 0 || sy >= src_h) {
        *out++ = C32{0, 0, 0, 0};
        continue;
      }
      const uint8_t* s = src + sy * src_stride + sx * bpp;
      *out++ = C32{s[0], s[1], s[2], bpp == 4 ? s[3] : uint8_t{0xff}};
    }
  }
}

// lv_draw_sw_transform: the picture's pixels for destination rows
// [y1, y1 + rows) and columns x1..x2, relative to the picture's origin, into
// `out` (x2 - x1 + 1 apart).
inline void transform(const uint8_t* src,
                      int32_t src_w,
                      int32_t src_h,
                      int32_t src_stride,
                      PixelFormat f,
                      const Xform& t,
                      int32_t x1,
                      int32_t y1,
                      int32_t x2,
                      int32_t y2,
                      C32* out) {
  const Sampler s(t);
  const int32_t dest_w = x2 - x1 + 1;
  const int32_t dest_h = y2 - y1 + 1;
  const bool rotated = t.rotation != 0;
  int32_t xs_step = 0, ys_step_orig = 0, xs_ups = 0, ys_start = 0;
  if (!rotated) {
    const int32_t x_max =
        (((src_w - 1 - t.pivot_x) * t.scale_x) >> 8) + t.pivot_x;
    const int32_t y_max =
        (((src_h - 1 - t.pivot_y) * t.scale_y) >> 8) + t.pivot_y;
    int32_t xs1, ys1, xs2, ys2;
    s.at(std::min(x1, x_max), std::min(y1, y_max), xs1, ys1);
    s.at(std::min(x2, x_max), std::min(y2, y_max), xs2, ys2);
    if (dest_w > 1)
      xs_step = (256 * (xs2 - xs1)) / (dest_w - 1);
    if (dest_h > 1)
      ys_step_orig = (256 * (ys2 - ys1)) / (dest_h - 1);
    xs_ups = xs1 + 0x80;
    ys_start = ys1 + 0x80;
  }
  for (int32_t y = 0; y < dest_h; ++y, out += dest_w) {
    int32_t ys_ups, ys_step;
    if (!rotated) {
      ys_ups = ys_start + ((ys_step_orig * y) >> 8);
      ys_step = 0;
    } else {
      int32_t xs1, ys1, xs2, ys2;
      s.at(x1, y1 + y, xs1, ys1);
      s.at(x2, y1 + y, xs2, ys2);
      xs_step = 0;
      ys_step = 0;
      if (dest_w > 1) {
        xs_step = (256 * (xs2 - xs1)) / (dest_w - 1);
        ys_step = (256 * (ys2 - ys1)) / (dest_w - 1);
      }
      xs_ups = xs1 + 0x80;
      ys_ups = ys1 + 0x80;
    }
    sample_row(src, src_w, src_h, src_stride, f, xs_ups, ys_ups, xs_step,
               ys_step, dest_w, out);
  }
}

}  // namespace px
}  // namespace gfx
}  // namespace rgss
