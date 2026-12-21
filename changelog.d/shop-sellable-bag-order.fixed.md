- **The shop Sell list now keeps the bag's stored order.** `Game::Shop#sellable_items`
  re-sorted by item id, the last bag enumeration still doing so after the
  field and battle item lists kept stored order (cycle #252); a save
  carrying a non-ascending bag now lists the same on Sell as on the item
  screens. Covered by a rewritten check in `scripts/rpg2k/logic_check.rb`.
