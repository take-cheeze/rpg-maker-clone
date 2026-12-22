- **Fixed `use_skill` equipment items invoking Escape/Teleport skills
  being offered in the battle Item menu.** `Game::Party#battle_usable?`'s
  `use_skill` branch deferred to the loose in-battle test (`sk && true`),
  unlike the Special-item branch's `#battle_skill?`, so such an item
  dispatched by scope and cast as an ordinary no-effect skill instead of
  being greyed out. The `use_skill` branch now uses `#battle_skill?` too;
  pure stat-buff skills stay usable, as before.
