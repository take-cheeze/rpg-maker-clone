- **A Death-curing battle skill can now be aimed at a KO'd ally.** The
  battle model already let a skill whose `cured` list includes Death land
  on a downed target, but `Scene::Battle#battle_ally_targets` only ever
  offered living allies for skills, so a revive spell could never be
  targeted in play; the `:all_ally` volleys (manual and item-invoked) and
  auto-battle's scope-4 queue pre-filtered KO'd allies the same way.
  Death-curing skills now offer the whole roster, while plain heals still
  offer only the living, matching the resolution-time gate. Covered by new
  checks in `scripts/rpg2k/scene_check.rb` and
  `scripts/rpg2k/logic_check.rb`.
