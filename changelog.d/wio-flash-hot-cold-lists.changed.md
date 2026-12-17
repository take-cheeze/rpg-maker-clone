- Wio firmware: the QSPI_XIP hot lists (`app/wio/qspi_xip_hot.txt`, `mrbbc_hot.txt`) are chosen again from fresh traces
  and keep about 135 KB instead of 64 KB of the code a map or battle frame runs in internal flash, and the new
  `app/wio/qspi_xip_cold.txt` moves the libmruby functions no traced frame runs, with libc's fclose, setvbuf, strerror
  and hex float parsing, to QSPI to make the room. The QSPI cache misses of a map or battle frame fall from 25-45k to
  about 200 per 50M instructions (modelled cycles -41 to -56%), with 20 KB or more of internal flash still free.
