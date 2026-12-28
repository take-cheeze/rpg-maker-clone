- **Default-battle Item menu swept again, eighth pass.** Pinned
  `battle_usable?` deferring any `use_skill` flag to `#battle_skill?`,
  `battle_item_command` honouring an RPG2003 `class_set` restriction,
  plain-item cancel paths, and `#battle_animation_id` preferring the
  skill row when an entry carries both ids. No behaviour change.
