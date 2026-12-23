- **Default-battle Item menu coverage swept end to end.** Pinned that
  `Game::Party#battle_items` lists every held item in stored bag order and
  that `battle_usable?` refuses key items, skill books, seeds and plain
  equipment by type, and added scene checks that self / all-enemy /
  all-ally skill-invoking items queue through the same scope switch as
  ordinary Skills, free of SP. Stale comments claiming the battle list
  sorted or filtered by usability are corrected.
