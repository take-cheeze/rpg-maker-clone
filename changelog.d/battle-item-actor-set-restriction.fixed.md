- **Fixed all-party (scope 1) battle items ignoring 使用可能キャラ
  (`actor_set`) restrictions.** `Game::Party#battle_item_command` healed and
  cured every ally regardless of the item's actor restriction, while the
  field menu's `#use_medicine` skips restricted members of an all-party
  cast and the single-target battle picker filters them out. The battle
  formula now zeroes a restricted target (HP, SP and cures), so an
  all-party volley only affects the actors the item names.
