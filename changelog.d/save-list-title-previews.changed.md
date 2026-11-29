- The save/load list reads each slot's file-select record (the save's title chunk, `LCF::SaveData.title`) instead of
  decoding all fifteen saves into game states, so it opens with a few hundred bytes per slot on the 192 KB Wio board. A
  save whose title chunk lacks a drawn field still goes through the full load. The boxes scrolled out of view are
  disposed, and a box is redrawn only when its slot changes.
