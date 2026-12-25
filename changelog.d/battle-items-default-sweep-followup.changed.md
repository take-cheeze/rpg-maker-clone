- **Default-battle Item menu re-swept after the first sweep.** Pinned the
  `#battle_usable?` gates the type sweep had not reached (held copy,
  battle-occasion switch positive case, dangling invoked skill),
  `#skill_invoking_item?` by item type, the raw recovery a non-`ko_only`
  item reports for a downed target, the empty-bag Buzzer, and a
  `use_skill` weapon routing through enemy targeting. Corrected a stale
  comment claiming medicines are gated on `occasion_battle`. No behaviour
  change.
