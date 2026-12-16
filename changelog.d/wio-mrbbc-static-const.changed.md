- **Wio (mrbbc) runs about 29-33% fewer instructions on the map scenarios**
  (Renode maps 371, 372 and 526; battles 2-5%) than with the constant cache
  alone: the 192 constants the five CI scenarios read most
  (`scripts/wio/static_const_hot.txt`) are read from a slot their definition
  writes (`--static-const-only`), `A::B` of a class too, and the constant cache
  is 64 entries for the rest. Static RAM is unchanged (192 slots of 4 bytes
  replace 64 cache entries of 12 bytes).
