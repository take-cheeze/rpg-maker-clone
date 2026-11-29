- **Compact map events'** record store is allocated at its exact size once the
  records are sorted, instead of growing by doubling, so it no longer keeps up
  to twice its size for the rest of the visit.
