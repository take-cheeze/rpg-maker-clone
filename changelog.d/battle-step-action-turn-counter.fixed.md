- **Fixed per-battler turn counters never advancing in round-driven
  battles.** `Game::Battle#step_action` (the scene path) never called
  `#next_battle_turn` — only the non-scene `#step` and the gauge battle's
  `#begin_gauge_turn` did — so `turn_enemy`/`turn_actor` battle-page
  conditions and turn-gated enemy actions never fired in a real fight.
  Gauge-primed queues skip the `step_action` bump: `#begin_gauge_turn`
  already took the turn's single bump at priming.
