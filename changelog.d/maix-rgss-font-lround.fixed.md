- **Maix build** now uses `::lround` (from `<math.h>`) in
  `include/rgss_font.hxx`, matching `mruby-rgss/src/trgssx_draw.hxx` and
  `mruby-rgss/src/lib.cxx`, since the Maix toolchain's `<cmath>` lacks
  `std::lround`.
