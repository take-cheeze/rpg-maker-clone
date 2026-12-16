- Remove the mruby VM: the `3rd/mruby` and `3rd/mgem-list` submodules, `build_config.rb`, `cmake/build-mruby.cmake`, the
  bc2cpp C++ backend's checks, scripts, signatures and CI jobs, and the `RPGMAKER_MRBBC`, `MAIX_MRBBC`,
  `SL6806_MRBBC`, `WIO_MRBBC`, `RPG2K_PSP_MRBBC` and `-PrpgmakerMrbbc` opt-ins. Every engine runs on nfcxx's mrbbc on
  the desktop, in the browser and on Android, and the RPG2000/2003 world on Wio, SL6806, Maix and PSP (the PSP still
  reports an RPG Maker XP / VX project as unsupported). The browser page deployed to GitHub Pages and the Cloudflare
  preview is the mrbbc page, with its Asyncify fallback and XP / VX script compiler.
- `-DRENPY_NATIVE_PY=ON` (Ren'Py's `python:` blocks on nfcast-py) is gone with the VM build it configured.
