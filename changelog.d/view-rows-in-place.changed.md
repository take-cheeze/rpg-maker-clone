- The screen compositor reads a deferred layer's composed rows where they
  are instead of copying them first; on the Wio Terminal that copy was a
  sixth of a slow map frame.
