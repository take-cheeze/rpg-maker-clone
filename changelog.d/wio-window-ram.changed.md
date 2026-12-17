- **The Wio's field menu needs about 4-6 KB less heap to open, and its Item, Skill and Equip screens 3-6 KB less each.**
  A deferred bitmap's draw list indexes its draws by band only past 32 of them, as links in one array; a text run
  keeps its string instead of a pixel mask and is laid out again as its rows are drawn; a window's skin and contents
  give back the capacity their lists grew (`Bitmap#_pack`); a sprite's view keeps its colour effects only when it
  has some; windows share their scratch Rects; and a scene pushed over the menu is built after the menu has
  given up its layers and the heap has been collected. The frames drawn are the same.
