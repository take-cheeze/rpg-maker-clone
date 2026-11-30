- `RPG2k::Window` makes its cursor layer (a sprite and a window-sized bitmap) when a cursor is first drawn and its pause
  arrow when the window first pauses, instead of for every window. Most windows never show either, so a menu screen
  holds about 4 KB less in total on the 192 KB Wio board. Frames are unchanged.
