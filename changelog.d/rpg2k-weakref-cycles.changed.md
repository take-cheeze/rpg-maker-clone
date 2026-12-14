- rpg2k: an event interpreter holds its map scene (`map_info`) and battle screen weakly, and an LCF event command holds its
  list's bytes rather than the list, so none of them forms a reference cycle that reference counting would never free.
