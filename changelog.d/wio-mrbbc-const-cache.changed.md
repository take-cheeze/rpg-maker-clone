- **Wio (mrbbc) runs about 30-40% fewer instructions on the map and battle
  scenarios** (Renode, the five CI scenarios): the constant cache is 2-way with
  128 entries (12 bytes each) and survives a collection
  (`MRBBC_STABLE_LOOKUP`), a miss asks the class registry for each lexical scope
  once, and the collector's per-frame record is nine 32-bit words instead of the
  64-bit 72 bytes (about 0.5 KB less stack at the deepest call). Static RAM
  grows by 0.8 KB.
