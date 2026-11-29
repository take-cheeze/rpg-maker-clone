- **PSP:** the EBOOT no longer links LVGL. The game draws through the engine's
  own compositor into the panel, with the same frames; the idle status screen
  is pspdebug text. The `RPG2K_PSP_BRINGUP` heartbeat drops its
  `lvgl_used`/`lvgl_max` fields.
