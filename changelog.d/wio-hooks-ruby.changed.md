- The Wio PlatformIO hooks that patch files or process the link (`qspi_xip`, `exidx_merge` with `veneer_place`,
  `wio_sd`, `patch_tft_espi_fonts`) do their work in Ruby (`scripts/wio/*.rb`); the `app/wio/*.py` hooks are thin
  shims that call it. The firmware they build is unchanged.
