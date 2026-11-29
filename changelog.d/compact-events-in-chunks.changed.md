- **Wio: the compact event records are kept in 512-byte chunks and sorted in
  place.** A big map's records were one String grown by doubling and then
  copied whole into their sorted order (map 114 needed 5,644 contiguous bytes
  at once); no block of the store is now bigger than a chunk.
