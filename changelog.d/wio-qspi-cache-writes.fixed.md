- **Wio Terminal**: a game on the microSD card no longer runs out of memory
  on its title screen. On real hardware the image and file caches never got
  written to the QSPI flash, so every image was decoded in RAM.
