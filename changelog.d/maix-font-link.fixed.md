- **Maix build**: link `mruby-rgss/src/font.cxx` into the cross-built mruby
  firmware. The mvjs/RGSS text bridge (`lib.cxx`) calls the TrueType font
  functions (`load_font_file`, `find_font_in_dirs`, `measure_font_box`,
  `font_vmetrics`, `glyph_place`, `rasterize_glyph`) and `stb_truetype`, whose
  implementation lives in `font.cxx`; the maix `CXX_SRCS` list had
  `default_font.cxx` but omitted it, so `maix_rgss_boot`/`maix_game` failed at
  the K210 firmware link with undefined references. Maix does not define
  `WIO_TERMINAL` (which empties that TU for the bitmap-font Wio target), so the
  full font stack is meant to build for maix; follows the `::lround` header fix.
