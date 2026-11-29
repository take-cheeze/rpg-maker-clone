- **LVGL is gone.** Every port now draws through the engine's own compositor,
  so the `3rd/lvgl` submodule, `include/lv_conf.h`, the per-port `lv_conf.h`
  files and `mruby-rgss/src/gfx_lvgl.cxx` are removed. A checkout no longer
  fetches LVGL. The profiler's draw section is now `gfx.draw` (was
  `gfx.lvgl`), and its log line no longer prints `heap_frag`.
