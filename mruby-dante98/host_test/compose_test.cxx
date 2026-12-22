// dante98_compose against core::Screen::compose over random screens, every
// combination of the display switches included.
#include "compose.hxx"

#include <cstdio>
#include <random>
#include <vector>

int main() {
  std::mt19937 rng(98);
  const auto any = [&](int n) { return static_cast<int>(rng() % n); };
  std::vector<uint8_t> rgb(core::kScreenW * core::kScreenH * 3);
  std::vector<uint16_t> got(core::kScreenW * core::kScreenH);
  static core::Screen s;
  for (int round = 0; round < 64; ++round) {
    for (auto& p : s.pix)
      p = static_cast<uint8_t>(rng());
    for (auto& c : s.pal)
      for (auto& v : c)
        v = static_cast<uint8_t>(any(16));
    for (auto& row : s.textAttr)
      for (auto& a : row)
        a = static_cast<uint8_t>(rng());
    for (auto& row : s.textGlyph)
      for (auto& cell : row)
        for (auto& g : cell)
          g = static_cast<uint8_t>(rng());
    s.textEnabled = round & 1;
    s.frameBorder = round & 2;
    s.graphicsOn = any(8) != 0;
    s.scrollLine = round & 4 ? any(420) - 10 : 0;
    s.hOffset = round & 8 ? any(200) - 100 : 0;

    s.compose(rgb.data());
    dante98_compose(s, got.data());
    for (size_t i = 0; i < got.size(); ++i) {
      const uint8_t* c = &rgb[i * 3];
      if (got[i] != dante98_rgb565(c[0], c[1], c[2])) {
        std::fprintf(stderr, "round %d: pixel (%d, %d) is %04x\n", round,
                     int(i % core::kScreenW), int(i / core::kScreenW), got[i]);
        return 1;
      }
    }
  }
  std::puts("ok");
  return 0;
}
