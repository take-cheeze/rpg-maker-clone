- The field menu's command list, party-status panel and gold box free their window layers (viewport, sprites, skin and
  cursor bitmaps) while the Item, Skill, Equip or Status screen is on top of them, and draw them again from what they
  showed when it closes (`RPG2k::Window#hibernate` / `#wake`). The 192 KB Wio board gains the layers' heap for those
  screens. Frames are unchanged.
