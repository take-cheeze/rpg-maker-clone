- **Wio: the per-map event position tables are one exact-size String.**
  `Game::State#map_event_positions` and `Scene::Map`'s last-known event
  positions are a `Game::EventPositions` (3 bytes an event id, sized once to
  the map's ids) instead of two Hashes of about 4 KB each on a big map, so
  the first frame no longer needs a 4 KB block that a fragmented 192 KB heap
  cannot give. Saves are unchanged.
