- **Wio: the page-condition sharing tables are dropped after the first event
  pass.** `Scene::Map` keys every event's page conditions and condition lists
  by their bytes while it reads the map's events, to share equal ones; those
  Hashes and their key Strings stayed alive for the whole visit although only
  that pass reads them. They are emptied when the pass ends, freeing several KB
  on a map with hundreds of events.
