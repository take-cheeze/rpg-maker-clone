- `-DRPGMAKER_MRBBC=ON -DRPGMAKER_MRBBC_XP=ON` builds an RPG Maker XP engine without the mruby VM: the engine is
  compiled ahead of time and the game's scripts run in nfcxx's nfcast-rb. It needs no Ruby where it runs: copy
  `xp-tools/` along with the executable.
