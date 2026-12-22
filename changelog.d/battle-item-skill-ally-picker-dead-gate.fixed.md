- **Fixed ally-scope skill-invoking items offering KO'd allies their
  invoked heal skill cannot revive.** The battle ally picker treated every
  `:item` pending as whole-roster (the rule that lets a `ko_only` revive
  *medicine* be aimed at a downed ally), so a heal cast through a special
  item was offered a corpse and fizzled at resolution. Skill-invoking
  items now use the same Death-cure dead gate as ordinary Skill casts,
  then the item's own `actor_set` filter.
