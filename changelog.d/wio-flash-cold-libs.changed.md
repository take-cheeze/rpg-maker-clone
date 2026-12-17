- **Wio Terminal:** 36 KB of internal flash freed (479 KB to 443 KB of 496 KB) and the modelled load-phase cycles of
  a map and a fight down 9-30%, steady frames 3%. The hot lists are chosen again from traces that include the first
  seconds of a map and of a fight (the SD card's FAT driver and the database loaders ran from QSPI and thrashed its
  cache), the pins no trace executes are dropped (`qspi_xip_hot.rb --trim`), and libm's pow, fmod, sqrt and argument
  reduction, newlib's strtod and fseeko and the C++ exception personality run from the QSPI flash.
