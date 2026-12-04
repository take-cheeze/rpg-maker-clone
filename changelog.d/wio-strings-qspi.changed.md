- Wio: libmruby's string literals (error and log messages) are read from the QSPI flash, freeing about 25 KB of
  internal flash; the strings of the functions pinned to internal flash stay with them.
