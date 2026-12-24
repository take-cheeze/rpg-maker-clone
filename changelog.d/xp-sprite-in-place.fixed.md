- **A sprite's `src_rect`, `tone` and `color` take effect when changed in
  place.** The battle target arrow of stock RPG Maker XP scripts, which only
  calls `src_rect.set`, showed the whole windowskin picture. `src_rect` also
  starts as the whole bitmap, as in RGSS, so battle animations are centred on
  their target; an empty one shows nothing, and `bitmap = nil` clears the sprite.
