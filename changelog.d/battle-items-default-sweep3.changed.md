- **Default-battle Item menu swept again, third pass.** Pinned a special /
  `use_skill` item invoking a Switch-type skill: `battle_usable?` defers to
  the skill's battle occasion and the free cast carries only the switch id.
  Added scene pins for such an item queueing self-scope, flipping its switch
  and consuming the item when it lands, and for a switch item's
  used-it-only battle message. No behaviour change.
