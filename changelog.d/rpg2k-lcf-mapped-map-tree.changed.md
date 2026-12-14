- RPG2000/2003: a map tree read from mapped bytes keeps its rows there and reads each when it is used, so the
  Wio mrbbc build also caches `RPG_RT.lmt` in QSPI flash instead of reading it into the heap at boot.
