- **Fixed allies KO'd during a battle collecting victory EXP.** The
  result screen tested `Actor#dead?` on the live roster row, but battle HP
  lives on the `Combatant` until `#finish_battle`'s `#apply_to_party`
  writes it back — after the result screen — so a mid-fight KO still read
  as alive. EXP is now granted by iterating the fight's Combatants and
  skipping dead, hidden or out-of-party ones.
