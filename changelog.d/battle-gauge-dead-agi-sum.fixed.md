- **Fixed dead battlers slowing the RPG2003 gauge battle.** `Game::Battle#advance_gauges`
  summed the AGI of every non-hidden battler, including dead (and not-a-member)
  ones, so a fallen high-AGI battler kept dragging down the whole field's charge
  rate for the rest of the fight. The sum now covers battlers in play only.
