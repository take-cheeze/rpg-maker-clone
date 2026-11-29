- **Desktop, browser, Android and terminal:** the game window no longer runs
  on LVGL. The engine's own compositor draws the picture and a small SDL
  window shows it (`src/sdl_display.cxx`), with the same frames, zoom, title,
  quit behaviour and frame-rate label as before. The Android pad is drawn with
  SDL. `--profile` reports `heap_used` (the C heap) instead of `lv_used`.
  `RGSS_FRAMEHASH=1` prints a hash of every drawn frame for
  `scripts/compare/framehash.rb`.
  The closed bc2cpp build always draws through the own compositor too, so
  `BC2CPP_CLOSED_GFX` is gone.
