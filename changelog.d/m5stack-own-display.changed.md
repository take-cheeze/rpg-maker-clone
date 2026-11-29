- **M5Stack:** the bring-up firmware no longer links LVGL. Its status screen is
  drawn with TFT_eSPI's built-in font, white and amber on black, and the
  display HAL exposes the strip push a game's own compositor will draw through
  (`m5stack_display_flush`).
