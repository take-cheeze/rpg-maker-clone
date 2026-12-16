- **Wio Terminal**: the QSPI_XIP hot lists (`app/wio/qspi_xip_hot.txt`, `app/wio/mrbbc_hot.txt`) are chosen again from
  Renode traces of the mrbbc firmware, so the compiled Ruby and runtime functions that cost the most QSPI cache misses
  run from internal flash; `mrbbc_names.rb` reads the current def-table format again, which had left the Ruby list
  matching nothing.
