- **Fixed knockouts erasing a battler's base attribute-defence ranks.**
  `Game::Battle#apply_knockout_reset` wiped `attr_ranks` to `[]`, so after a KO
  every attribute fell back to rank 2 (C) in damage scaling instead of the
  battler's row ranks. The reset now restores the spawn-time base ranks,
  clearing only the shift a skill had applied.
