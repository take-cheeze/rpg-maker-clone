- **RGSS display objects on the mrbbc engine** no longer corrupt their own
  instance variables when their node goes (dispose, or a parent's dispose): the
  node's owner is now the object's display record, not the object, whose memory
  is not an `RData` under mrbbc.
