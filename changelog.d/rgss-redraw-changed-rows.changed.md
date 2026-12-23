- Drawing: a bitmap drawn again with what it already showed (a window cleared and refilled each frame) is no longer
  redrawn, and one that changed is redrawn only in the 16-row bands that differ. Window skins and text go straight to the
  16-bit screen row, and map tiles skip blank chips. A Nepheshel map with a message open takes about a third less CPU
  time per frame.
