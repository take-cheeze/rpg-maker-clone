- **Wio Terminal: 4 to 7 KB more free heap on every map.** The game's object pool uses 8-byte cells (it wasted 8 bytes
  on half the objects), pooled objects stop at 256 bytes, and a small native allocation that malloc cannot serve takes a
  free pool cell after the full GC. Least free heap on the Nepheshel maps 532 / 530 / 255: 5.9 / 8.4 / 15.4 KB
  to 12.7 / 14.6 / 21.7 KB; map 449 no longer runs out of memory.
