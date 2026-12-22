- **Fixed Death-curing skills and items fizzling on allies KO'd by damage.**
  `Game::Battle#apply_knockout_reset` cleared stat mods and attribute ranks
  on a knockout but never added the Death state (id 1), unlike
  `Actor#knock_out!` field-side. `#apply_skill_hit`'s cure step gates on
  `target.state?`, so a damage KO carried nothing to cure and every revive
  landed on a corpse. Knockouts now carry the Death state.
