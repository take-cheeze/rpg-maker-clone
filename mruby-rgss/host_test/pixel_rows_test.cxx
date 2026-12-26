// PIXEL_ROWS (include/rgss_pixel_rows.hxx) against the plain per-pixel sums:
// every RGB565 value, and every row length around a vector's, with the pixel
// after the row left alone.

#include "rgss_pixel_rows.hxx"

#include <cstdio>
#include <vector>

int main() {
  int failures = 0;
  const auto check = [&](bool ok, const char* what, int n) {
    if (!ok && ++failures <= 10)
      std::fprintf(stderr, "FAIL %s (%d)\n", what, n);
  };

  std::vector<uint16_t> all(0x10000);
  for (size_t i = 0; i < all.size(); ++i)
    all[i] = static_cast<uint16_t>(i);
  std::vector<uint32_t> wide(all.size());
  rgss::widen_565(wide.data(), all.data(), 0x10000);
  const auto widened = [](uint32_t p) {
    return ((p >> 11) * 255 / 31) << 16 | ((p >> 5 & 63) * 255 / 63) << 8 |
           (p & 31) * 255 / 31;
  };
  for (uint32_t p = 0; p < 0x10000; ++p)
    check(wide[p] == widened(p), "widen_565 value", static_cast<int>(p));

  for (int n = 0; n <= 35; ++n) {
    std::vector<uint32_t> d(static_cast<size_t>(n) + 1, 0xdeadbeef);
    rgss::widen_565(d.data(), &all[0x9a5b], n);
    for (int i = 0; i < n; ++i)
      check(d[i] == widened(all[0x9a5b + i]), "widen_565 row", n);
    check(d[n] == 0xdeadbeef, "widen_565 writes past the row", n);

    std::vector<uint8_t> from(static_cast<size_t>(n) * 4 + 4);
    for (size_t i = 0; i < from.size(); ++i)
      from[i] = static_cast<uint8_t>(i * 37 + 11);
    std::vector<uint8_t> to(from.size(), 0x5a);
    rgss::swap_red_blue(to.data(), from.data(), n);
    for (int i = 0; i < n * 4; ++i) {
      static const int kFrom[] = {2, 1, 0, 3};
      check(to[i] == from[(i & ~3) + kFrom[i & 3]], "swap_red_blue row", n);
    }
    for (int i = 0; i < 4; ++i)
      check(to[n * 4 + i] == 0x5a, "swap_red_blue writes past the row", n);
  }

  if (failures)
    return 1;
  std::puts("pixel rows OK");
  return 0;
}
