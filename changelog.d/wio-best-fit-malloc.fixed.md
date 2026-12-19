- Wio Terminal: large maps no longer run out of memory with tens of KB of the heap free in pieces; the firmware uses the
  best-fit `malloc` of the iPod nano build in place of newlib-nano's.
