- **Sprites of RPG Maker XP, VX and VX Ace games stand where they belong.**
  `Sprite#ox` and `#oy` place a sprite and are the point it is zoomed about.
  They were ignored: characters stood half a tile right of and a tile or more
  below their place, and battlers, damage numbers and animations were off by
  their own origins.
  A sprite zoomed about its corner also lost its last column and row.
