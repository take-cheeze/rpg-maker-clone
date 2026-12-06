- **RPG2000/2003**: a map or battle frame that redraws nothing new no longer allocates: the hero's and vehicles'
  frame keys are compared in place, and the window cursor reuses two rectangles. On the Wio Terminal the GC then
  has nothing to collect during play.
