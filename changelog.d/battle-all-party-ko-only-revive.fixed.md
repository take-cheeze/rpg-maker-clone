- **Fixed all-party (scope 1) `ko_only` revive items never reviving anyone
  in battle.** `Scene::Battle#apply_pending_item_all` took the volley's one
  shared cure list from the first target — a living ally in normal roster
  order, for whom `Game::Party#battle_item_command` correctly returns no
  cures — so the whole volley was queued with an empty cure list and KO'd
  members stayed down. Volleys now carry each target's own cure list, and
  `Game::Battle#apply_command_all` honours a per-target list when present,
  falling back to the shared list for callers that pass none.
