- RPG2000/2003: the database and the map tree are read from the platform's mapped bytes when it has them
  (`LCF.source`), as maps already were, so the Wio mrbbc build no longer reads `RPG_RT.ldb` into the heap at boot.
