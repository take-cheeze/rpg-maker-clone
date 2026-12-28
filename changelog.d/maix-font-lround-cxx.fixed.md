- **Maix build**: `mruby-rgss/src/font.cxx` now calls `::lround` (from
  `<math.h>`, already included via `rgss_font.hxx`) instead of `std::lround`;
  the Kendryte Maix toolchain's `<cmath>` has no `std::lround`. Adding
  `font.cxx` to the maix link (#4270) exposed these four call sites — the
  header, `lib.cxx` and `trgssx_draw.hxx` were already ported to `::lround` in
  `maix-rgss-font-lround`; this completes the `maix_rgss_boot`/`maix_game`
  mruby-lib cross build.
