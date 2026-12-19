// STRETCH_FAST: stretch_direct (stretch_blt.hxx) must write exactly the bytes
// of the per-pixel loop it replaces (bmp_read, bmp_put, blend_over), over
// random sizes, rects (clipped on every side of either bitmap, up, down and
// 1:1), formats, palettes, alphas, opacities, row windows and self-stretches.
#include "stretch_blt.hxx"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {

struct Bmp {
  int w, h;
  unsigned bpp;  // 1: indexed
  std::vector<uint8_t> px, pal;
  void read(int64_t x, int64_t y, int& r, int& g, int& b, int& a) const {
    const uint8_t* p =
        bpp == 1 ? &pal[px[y * w + x] * 4u] : &px[(y * w + x) * bpp];
    b = p[0];
    g = p[1];
    r = p[2];
    a = bpp == 3 ? 255 : p[3];
  }
  void put(int64_t x, int64_t y, int r, int g, int b, int a) {
    uint8_t* p = &px[(y * w + x) * bpp];
    p[0] = static_cast<uint8_t>(b);
    p[1] = static_cast<uint8_t>(g);
    p[2] = static_cast<uint8_t>(r);
    if (bpp >= 4)
      p[3] = static_cast<uint8_t>(a);
  }
};

struct R {
  int64_t x, y, width, height;
};

// The loop as lib.cxx had it: every pixel read, mixed and written on its own.
void reference(Bmp& dst,
               int64_t dst_h,
               int64_t y_off,
               const Bmp& sb,
               const R& dr,
               const R& sr,
               int opacity) {
  for (int64_t j = 0; j < dr.height; ++j) {
    const int64_t dy_full = dr.y + j;
    if (dy_full < 0 || dy_full >= dst_h)
      continue;
    const int64_t dy = dy_full - y_off;
    if (dy < 0 || dy >= dst.h)
      continue;
    const int64_t sy = sr.y + j * sr.height / dr.height;
    for (int64_t i = 0; i < dr.width; ++i) {
      const int64_t dx = dr.x + i;
      if (dx < 0 || dx >= dst.w)
        continue;
      const int64_t sx = sr.x + i * sr.width / dr.width;
      if (sx < 0 || sy < 0 || sx >= sb.w || sy >= sb.h)
        continue;
      int r, g, b, a;
      sb.read(sx, sy, r, g, b, a);
      const int alpha = a * opacity / 255;
      if (alpha <= 0)
        continue;
      if (alpha >= 255) {
        dst.put(dx, dy, r, g, b, 255);
        continue;
      }
      int r2, g2, b2, a2;
      dst.read(dx, dy, r2, g2, b2, a2);
      const int dw = a2 * (255 - alpha) / 255;
      const int out_a = alpha + dw;
      if (out_a <= 0)
        continue;
      dst.put(dx, dy, (r * alpha + r2 * dw) / out_a,
              (g * alpha + g2 * dw) / out_a, (b * alpha + b2 * dw) / out_a,
              out_a);
    }
  }
}

std::mt19937 rng(20261218);
int pick(int lo, int hi) {
  return lo + static_cast<int>(rng() % static_cast<unsigned>(hi - lo + 1));
}

// Alphas in runs of the cases the fast paths split on: all clear, all opaque,
// or mixed.
uint8_t alpha_of(int style) {
  if (style == 0)
    return 255;
  if (style == 1)
    return 0;
  const int k = pick(0, 5);
  return static_cast<uint8_t>(k == 0 ? 0 : k < 3 ? 255 : pick(1, 254));
}

Bmp make(int w, int h, unsigned bpp) {
  Bmp b{w, h, bpp, std::vector<uint8_t>(static_cast<size_t>(w) * h * bpp), {}};
  for (auto& v : b.px)
    v = static_cast<uint8_t>(rng());
  const int style = pick(0, 4);
  if (bpp == 4)
    for (size_t i = 3; i < b.px.size(); i += 4)
      b.px[i] = alpha_of(style);
  if (bpp == 1) {
    b.pal.resize(256 * 4);
    for (auto& v : b.pal)
      v = static_cast<uint8_t>(rng());
    for (size_t i = 3; i < b.pal.size(); i += 4)
      b.pal[i] = alpha_of(style);
  }
  return b;
}

}  // namespace

int main(int argc, char** argv) {
  const long cases = argc > 1 ? std::atol(argv[1]) : 200000;
  for (long n = 0; n < cases; ++n) {
    const unsigned dbpp = pick(0, 7) == 0 ? 3 : 4;
    Bmp dst = make(pick(1, 40), pick(1, 20), dbpp);
    const bool self = pick(0, 19) == 0;
    const unsigned sbpps[] = {1, 4, 4, 3};
    const Bmp src =
        self ? Bmp{} : make(pick(1, 40), pick(1, 20), sbpps[pick(0, 3)]);
    const Bmp& sb = self ? dst : src;
    R dr{pick(-20, 40), pick(-10, 30), pick(1, 90), pick(1, 40)};
    R sr{pick(-8, 30), pick(-5, 15), pick(1, 60), pick(1, 30)};
    const int shape = pick(0, 7);
    if (shape == 0)  // 1:1
      sr.width = dr.width, sr.height = dr.height;
    if (shape == 1) {  // whole multiples
      dr.width = sr.width * pick(1, 8);
      dr.height = sr.height * pick(1, 8);
    }
    if (shape == 2)  // inside both
      dr.x = dr.y = sr.x = sr.y = 0;
    const int op = pick(0, 3);
    const int opacity = op < 2 ? 255 : op == 2 ? pick(0, 255) : 254;
    const bool window = pick(0, 2) == 0;
    const int y_off = window ? pick(0, 30) : 0;
    const int dst_h = window ? y_off + pick(0, dst.h + 5) : dst.h;

    Bmp want = dst;
    reference(want, dst_h, y_off, self ? want : sb, dr, sr, opacity);
    Bmp got = dst;
    const Bmp& s = self ? got : sb;
    const rgss::stretch::Source in{
        s.px.data(), s.bpp == 1 ? s.pal.data() : nullptr, s.w, s.h, s.bpp};
    const rgss::stretch::Target out{got.px.data(), got.w, got.h, got.bpp};
    const auto k = [](int64_t v) { return static_cast<int32_t>(v); };
    rgss::stretch::stretch_direct(out, dst_h, y_off, in, k(dr.x), k(dr.y),
                                  k(dr.width), k(dr.height), k(sr.x), k(sr.y),
                                  k(sr.width), k(sr.height), opacity);
    if (got.px != want.px) {
      std::fprintf(stderr,
                   "stretch_blt_test: case %ld differs: dst %dx%d/%u src "
                   "%dx%d/%u%s dr %d,%d %dx%d sr %d,%d %dx%d opacity %d "
                   "y_off %d dst_h %d\n",
                   n, dst.w, dst.h, dst.bpp, sb.w, sb.h, sb.bpp,
                   self ? " (self)" : "", int(dr.x), int(dr.y), int(dr.width),
                   int(dr.height), int(sr.x), int(sr.y), int(sr.width),
                   int(sr.height), opacity, y_off, dst_h);
      return 1;
    }
  }
  std::printf("stretch_blt_test: %ld cases match\n", cases);
  return 0;
}
