- **Wio on Renode: map sweep.** `scripts/wio/renode_sweep.rb` plays a list (or all, or a sample) of a game's maps, optionally
  with the main menu and its screens opened, and reports each map's heap peak, least free room and any out-of-memory.
  `renode_game.bash --fast-flash` (also `renode_scenarios.rb --fast-flash`) takes the QSPI flash's erase and program time
  out of the emulated run, which makes a map about 20 s of wall time instead of minutes.
