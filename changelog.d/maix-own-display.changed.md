- **Maix Amigo:** the firmwares no longer link LVGL. The game draws through
  the engine's own compositor into the full-frame buffer, redrawn whole and
  pushed in bands as before; the boot smoke's red frame goes through the same
  flush (`maix_display_fill`).
