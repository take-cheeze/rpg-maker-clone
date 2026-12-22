- **Fixed mid-battle equipment changes only resyncing atk/def/spi/agi.**
  `Game::Battle#sync_allies_from_party` refreshed just the four stats, leaving
  `hit_rate`, `crit_chance`, weapon attributes/states, `max_hp`/`max_mp` and
  the weapon flags pinned to the battle-start snapshot -- so a Change
  Equipment event mid-fight changed the actor's hit rate and the fight kept
  using the old one. Every gear-derived field `#from_actor` reads is now
  refreshed through the same helpers; HP/MP and battle-mutable state stay
  untouched.
