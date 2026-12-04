- Wio: the firmware has no symbol-name table (MRB_NO_PRESYM_NAMES, about 36 KB of QSPI): a name becomes a symbol only
  while compiling, and a symbol shown as text is its number (`S__1234`, `@s__12`), which
  `scripts/wio/presym_names.rb PRESYM_LIST LOG` turns back into names. `WIO_NO_PRESYM_NAMES=0` keeps the names.
- Wio: a `/rpg2k/wio_scenario.txt` `map` or `battle` line starts that map or battle again (at the map's centre).
