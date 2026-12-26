// The compositor's weighed blends (Ren'Py's additive, min and max) and nearest
// sampling, mruby-rgss/src/gfx_own_px.hxx, against the plain formulas.
#include "gfx_own_px.hxx"

#include <cmath>
#include <cstdio>
#include <cstdlib>

using namespace rgss;
using namespace rgss::gfx;

static int failures = 0;

static void near(const char* what, int got, double want, double slack) {
  if (std::fabs(got - want) <= slack)
    return;
  std::printf("FAIL %s: got %d, want %.2f\n", what, got, want);
  ++failures;
}

int main() {
  std::srand(1);
  const auto rnd = [] { return static_cast<uint8_t>(std::rand() >> 7); };
  for (int i = 0; i < 200000; ++i) {
    const uint8_t s[4] = {rnd(), rnd(), rnd(), rnd()};
    const px::C32 d{rnd(), rnd(), rnd(), 255};
    const uint8_t share = i % 8 == 0 ? 0 : (i % 8 == 1 ? 255 : rnd());
    const double a = s[3] / 255.0, k = share / 255.0;
    px::C32 out = d;
    px::row_to_8888(&out, s, 1, kPixelARGB8888, 255, Blend::kShare, share);
    near("share", out.g, std::min(255.0, d.g * (1 - a * (1 - k)) + s[1] * a),
         0.51);
    near("share alpha", out.a, 255, 0);
    out = d;
    px::row_to_8888(&out, s, 1, kPixelARGB8888, 255, Blend::kMin);
    near("min", out.r, s[3] ? std::min<double>(d.r, s[2] * a) : d.r, 0.51);
    out = d;
    px::row_to_8888(&out, s, 1, kPixelARGB8888, 255, Blend::kMax);
    near("max", out.b, std::max<double>(d.b, s[0] * a), 0.51);

    // RGB565 keeps the top bits of the same result.
    const uint16_t c = static_cast<uint16_t>(std::rand());
    uint16_t row = c;
    px::row_to_565(&row, s, 1, kPixelARGB8888, 255, Blend::kShare, share);
    const int g6 = c >> 5 & 63, g8 = g6 << 2 | g6 >> 4;
    near("share 565", (row >> 5 & 63) * 4,
         std::min(255.0, g8 * (1 - a * (1 - k)) + s[1] * a), 4.01);
    row = c;
    const uint8_t clear[4] = {200, 200, 200, 0};
    px::row_to_565(&row, clear, 1, kPixelARGB8888, 255, Blend::kMin);
    near("clear", row, c, 0);

    // Over a clear pixel: premultiplied sums, then straight again.
    px::C32 e{rnd(), rnd(), rnd(), rnd()};
    const double cover = a * (1 - k), ea = e.a / 255.0;
    const double oa = cover + ea * (1 - cover);
    out = e;
    px::row_to_8888(&out, s, 1, kPixelARGB8888, 255, Blend::kShare, share);
    near("share over alpha", out.a, oa * 255, 1.01);
    if (oa > 0.5)
      near("share over", out.g,
           std::min(255.0, (e.g * ea * (1 - cover) + s[1] * a) / oa), 3);
  }

  // A 2 x 1 picture four times as wide, about its middle: two even halves.
  const uint8_t two[8] = {0, 0, 255, 255, 255, 0, 0, 255};
  px::C32 out[8];
  px::transform_nearest(two, 2, 1, 8, kPixelARGB8888,
                        px::Xform{0, 4 * 256, 256, 1, 0}, -3, 0, 4, 0, out);
  for (int i = 0; i < 8; ++i) {
    near("nearest red", out[i].r, i < 4 ? 255 : 0, 0);
    near("nearest blue", out[i].b, i < 4 ? 0 : 255, 0);
    near("nearest alpha", out[i].a, 255, 0);
  }
  // Turned half round the halves swap.
  px::transform_nearest(two, 2, 1, 8, kPixelARGB8888,
                        px::Xform{1800, 4 * 256, 256, 1, 0}, -3, -1, 4, -1,
                        out);
  for (int i = 0; i < 8; ++i)
    near("turned red", out[i].r, i < 4 ? 0 : 255, 0);
  if (failures == 0)
    std::puts("blend_px_test: ok");
  return failures != 0;
}
