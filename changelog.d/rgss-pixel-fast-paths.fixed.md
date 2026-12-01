- Pictures, translucent blits and sprites drawn from indexed or deferred
  bitmaps redraw faster: their per-pixel loops work on whole rows. On the Wio
  Terminal a map frame took about half the time it did.
