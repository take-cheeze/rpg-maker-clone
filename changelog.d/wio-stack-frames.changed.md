- The Wio Terminal's lowered Ruby needs less stack, which raises the heap's ceiling: a GC record is five words unless the
  frame has a heap frame, an open closure list or a rescue; a raise returns to its rescue through `__builtin_setjmp`; a
  plain rescue keeps one pointer of error on the stack instead of a 196-byte record; closures and block records keep
  `MRBBC_MAX_DEPTH` (4, the world needs 2) frames instead of 16. The deepest stack of the five device scenarios is about
  1 KB smaller.
