- Dead bc2cpp-era code is gone from the firmware tree: `include/bc2cpp_entry.hxx` (the hosts call the game by name or by
  its mrbbc entries), the ROM class graph tools (`scripts/wio/rom_graph*`, `app/wio/rom_graph.py`), `LCF_SCHEMA_TABLES`,
  the compiled-gem `BC2CPP_ROM_SCHEMA` branch of `mruby-lcf/mrbgem.rake`, and the QSPI placement patterns that matched no
  section of the mrbbc build.
