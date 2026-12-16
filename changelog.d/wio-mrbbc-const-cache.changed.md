- **Wio (mrbbc) runs about a third fewer instructions on the map and battle
  scenarios** (Renode, same five scenarios): the constant cache is 2-way with
  128 entries (12 bytes each) and survives a collection
  (`MRBBC_STABLE_LOOKUP`), so a frame no longer re-walks the class registry for
  every constant it reads; the collector's per-frame record is nine 32-bit
  words instead of the 64-bit 72 bytes, about 0.5 KB less stack at the deepest
  call. Static RAM grows by 0.6 KB.
