- **RPG2000/2003** An LCF record keeps the tables and lists it has decoded
  in a small Array of id/value pairs instead of a Hash, about 40 bytes less
  for each record that keeps one (a map's events each keep their pages
  table while the map loads).
