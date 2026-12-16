- **Wio: a closed menu gives its memory back.** A disposed window or sprite stayed in the z-order set (with its bitmaps)
  until something else changed a z, so each screen opened on top of the last one's leftovers; `dispose` now marks the set
  for purging. The Save screen's heap peak on the biggest maps drops by about 8 KB; the Skill and Equipment screens still
  run out of memory on the biggest maps.
