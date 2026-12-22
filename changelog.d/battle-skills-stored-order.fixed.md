- **The battle skill menu now lists skills in the actor's stored order.**
  `Game::Party#battle_skills` re-sorted by skill id, unlike the field Skill
  screen (`#field_skills`, wine-measured to list a non-ascending stored
  list as-is), so a save carrying a non-ascending skill list read
  differently in battle than on the field. It now preserves `#skills` order.
- **Auto-battle no longer ranks a reversed Death skill as a revive.** The
  dead-target branch of `Game::Battle#auto_battle_heal_rank` keyed only on
  `state_effects[0]`, but with `reverse_state_effect` set that entry
  inflicts Death instead of curing it; such skills now score 0 against a
  KO'd ally. Covered by new checks in `scripts/rpg2k/logic_check.rb`.
