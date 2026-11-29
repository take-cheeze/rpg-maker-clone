- **Wio Terminal: the `wio` firmware plays the game** on the board: title, New
  Game and maps from the microSD card (or the QSPI game image), with the 5-way
  switch and the top buttons, 60 frames a second, and the boot steps and any
  stop (no card or game, a bad QSPI image, out of memory) on the LCD and the USB
  serial log. The boot test is `wio_boot` now. See `app/wio/README.md`.
