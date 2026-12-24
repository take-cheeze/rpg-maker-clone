- **Dark maps in RPG Maker XP games that use tktk_bitmap.dll are lit without
  Windows or Wine.** The engine stands in for the DLL's `InvertColor` and
  `BlendBlt`; without them the darkness covered the whole map in black.
