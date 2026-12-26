- **RGSS / MVJS font rendering** now shares a single TrueType/WOFF font loader,
  measurement, glyph-bitmap cache, and rasterisation core (`include/rgss_font.hxx`,
  `mruby-rgss/src/font.cxx`). `RGSS::Font` gained a per-instance `#path`
  attribute, an explicit `RGSS::Font::SHINONOME` placeholder (`"builtin:shinonome"`),
  and optional `font` overrides on `Bitmap#draw_text` and `Bitmap#text_size`,
  removing global `RGSS::Font.default_path` mutations in `mruby-renpy` and
  `mruby-rpg2k`'s Maniac Patch string pictures.
