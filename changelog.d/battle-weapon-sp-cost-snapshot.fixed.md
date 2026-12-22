- **Fixed weapon SP cost vanishing at battle end.** `Game::Battle#pay_weapon_sp_cost`
  deducted from the live `Actor`, but battle MP lives on the Combatant
  snapshot and `#apply_to_party` writes it back over the actor — so a
  weapon's SP cost was never spent. It now deducts from the battler
  snapshot, like a skill's cost.
