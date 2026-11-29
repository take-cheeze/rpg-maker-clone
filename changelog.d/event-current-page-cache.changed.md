- **Map events** keep only the page record they are on: the pages an event
  left are no longer held for the rest of the visit, which on a map whose
  events keep switching pages was a large share of the Wio Terminal's heap.
