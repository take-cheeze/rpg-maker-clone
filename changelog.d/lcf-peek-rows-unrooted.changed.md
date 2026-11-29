- **RPG2000/2003** `LCF::Array2D#each_peek` no longer keeps every row it has
  read alive until the scan ends, so a map's event rows can be collected
  while the map is still loading its events.
