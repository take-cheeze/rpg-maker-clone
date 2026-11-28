- **Graphics:** the own compositor (`RGSS_GFX_OWN`, the Wio backend) now draws
  zoomed, rotated and add/subtract sprites and answers
  `Graphics.snap_to_bitmap`, each with the pixels LVGL drew. `ctest -R
  gfx_diff` holds it to frames recorded from LVGL.
