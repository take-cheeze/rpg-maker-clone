- The Wio firmware runs the VM's C code (`mrb_*`), the RGSS runtime and bc2cpp's runtime from the QSPI flash unless
  a profile keeps them internal, which frees about 52 KB of internal flash and cuts the modelled QSPI cache misses of
  a map or battle frame by two thirds or more.
