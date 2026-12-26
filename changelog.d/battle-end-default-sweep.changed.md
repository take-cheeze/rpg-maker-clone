- **Battle end & troop flee swept.** Pinned `Battle#flee_enemy` /
  `#flee_all_enemies` (out-of-range, dead and already-hidden members are
  refused; fleeing hides without killing), `#terminate` raising only a
  flag, `#end_round` settling victory/defeat without overwriting an
  escape, `#run` settling an already-decided battle, and the
  `MAX_ROUNDS` cap. No behaviour change.
