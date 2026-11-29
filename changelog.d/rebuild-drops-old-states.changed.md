- **Wio: a page refresh no longer holds two generations of event states.**
  `Scene::Map#rebuild_events_preserving_positions` drops each old event state
  from its table as the rebuilt one takes it over, so the garbage collector can
  free it while the other events are built (a page refresh on a big map ran
  the 192 KB board out of memory with every old and new state live at once).
