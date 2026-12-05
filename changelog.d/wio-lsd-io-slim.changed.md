- **RPG2000 save I/O**: `Game::State#to_lsd`/`.from_lsd` write and read a
  chunk 110 teleport/escape target through one helper each, read the title
  chunk's faces by field number, and write the vehicles and the picture slots
  without a block. The save bytes are unchanged; the Wio firmware shrinks by
  about 1.5 KB.
