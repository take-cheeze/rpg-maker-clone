- **MV/MZ Canvas2D** now registers per-family `FontFace` entries via
  `__mv_fontRegister` (wired from MZ's `FontFace` constructor), so multiple
  named faces such as `rmmz-mainfont` and `rmmz-numberfont` resolve and render
  independently through the shared `rgss::FontFace` loader.
- **RPG2000/2003** boot now explicitly sets `RGSS::Font.default_path =
  RGSS::Font::SHINONOME` instead of relying on `nil`.
